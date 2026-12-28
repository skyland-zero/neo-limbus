//! Limbus Lua task runner on top of framework's LuaJIT VM (`flow_lua.dll`).
//!
//! Task bundles live at `<game_root>/dist/<task_id>.lua` (built by
//! `build-lua`) with metadata at `<game_root>/dist/<task_id>.json`.
//! Legacy `<game_root>/<task_id>/dist/<task_id>.lua|json` is also accepted as fallback.
//! Each task module is expected to return a table with:
//!   start(cfg_json) -> integer (0 = ok to run)
//!   step() -> integer (0 = running, 1 = done, 2 = failed, 3 = cancelled)
//! Or alternatively return a plain module table (function library) and a task
//! wrapper in `tasks/<group>/<task_id>/init.lua` handles lifecycle.

const std = @import("std");
const automation = @import("neo_automation");
const lua_vm_mod = automation.flow_lua;
const lua_lib = automation.flow_lua_lib;
const api = automation.api;
const context_mod = automation.context;
const engine_mod = @import("limbus_engine.zig");
const bindings = @import("lua_bindings.zig");

pub const Outcome = enum { done, failed, cancelled, fault };

const max_chunk_bytes: usize = 8 * 1024 * 1024;

fn writeJsonString(w: *std.Io.Writer, s: []const u8) !void {
    try api.writeJsonStringContent(w, s);
}

fn isSafeTaskId(id: []const u8) bool {
    if (id.len == 0 or id.len > 64) return false;
    for (id) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '_';
        if (!ok) return false;
    }
    return true;
}

fn parseOptions(alloc: std.mem.Allocator, raw_json: []const u8) []api.OptionDef {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw_json, .{}) catch return &.{};
    if (parsed.value != .array) return &.{};
    var list: std.ArrayList(api.OptionDef) = .empty;
    for (parsed.value.array.items) |item| {
        if (item != .object) continue;
        const o = item.object;
        const key = if (o.get("key")) |v| (if (v == .string) v.string else "") else "";
        if (key.len == 0) continue;
        const label = if (o.get("label")) |v| (if (v == .string) v.string else key) else key;
        const typ = if (o.get("type")) |v| (if (v == .string) v.string else "text") else "text";
        var def_val: []const u8 = "";
        if (o.get("default")) |dv| {
            switch (dv) {
                .string => |s| def_val = s,
                .integer => |n| def_val = std.fmt.allocPrint(alloc, "{}", .{n}) catch "",
                .float => |f| def_val = std.fmt.allocPrint(alloc, "{d}", .{f}) catch "",
                .bool => |b| def_val = if (b) "true" else "false",
                else => {},
            }
        }
        var choices: std.ArrayList([]const u8) = .empty;
        if (o.get("choices")) |cv| {
            if (cv == .array) {
                for (cv.array.items) |cvv| {
                    if (cvv == .string) choices.append(alloc, cvv.string) catch {};
                }
            }
        }
        const help = if (o.get("help")) |v| (if (v == .string) v.string else "") else "";
        list.append(alloc, .{
            .key = key,
            .label = label,
            .type = typ,
            .default = def_val,
            .choices = choices.toOwnedSlice(alloc) catch &.{},
            .help = help,
        }) catch {};
    }
    return list.toOwnedSlice(alloc) catch &.{};
}

/// Scans `<root>/dist/*.json` (and falls back to legacy `<root>/*/dist/*.json`)
/// and returns `TaskDef`s for Engine registration.
pub fn scanTaskDefs(alloc: std.mem.Allocator, io: std.Io, root: []const u8) ![]api.TaskDef {
    var out: std.ArrayList(api.TaskDef) = .empty;
    const flat_dist = std.fs.path.join(alloc, &.{ root, "dist" }) catch return out.toOwnedSlice(alloc);
    defer alloc.free(flat_dist);
    if (std.Io.Dir.cwd().openDir(io, flat_dist, .{ .iterate = true })) |dir_val| {
        var dir = dir_val;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
            const id = entry.name[0 .. entry.name.len - 5];
            if (!isSafeTaskId(id)) continue;
            const meta_file = std.fs.path.join(alloc, &.{ flat_dist, entry.name }) catch continue;
            defer alloc.free(meta_file);
            const lua_name = std.fmt.allocPrint(alloc, "{s}.lua", .{id}) catch continue;
            defer alloc.free(lua_name);
            const lua_file = std.fs.path.join(alloc, &.{ flat_dist, lua_name }) catch continue;
            defer alloc.free(lua_file);
            const raw = std.Io.Dir.cwd().readFileAlloc(io, meta_file, alloc, .limited(512 * 1024)) catch continue;
            _ = std.Io.Dir.cwd().statFile(io, lua_file, .{}) catch {
                alloc.free(raw);
                continue;
            };
            const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch {
                alloc.free(raw);
                continue;
            };
            if (parsed.value != .object) continue;
            const o = parsed.value.object;
            const name = if (o.get("name")) |v| (if (v == .string) v.string else id) else id;
            const desc = if (o.get("description")) |v| (if (v == .string) v.string else "") else "";
            const group = if (o.get("group")) |v| (if (v == .string) v.string else "") else "";
            const phase = if (o.get("phase")) |v| (if (v == .string) v.string else "") else "Limbus";
            const hint = if (o.get("hint")) |v| (if (v == .string) v.string else "") else "";
            var opts_json: []const u8 = "[]";
            if (o.get("options")) |ov| {
                var aw = std.Io.Writer.Allocating.init(alloc);
                std.json.Stringify.value(ov, .{}, &aw.writer) catch {};
                opts_json = aw.toOwnedSlice() catch "[]";
            }
            out.append(alloc, .{
                .id = alloc.dupe(u8, id) catch continue,
                .name = alloc.dupe(u8, name) catch continue,
                .description = alloc.dupe(u8, desc) catch continue,
                .options = parseOptions(alloc, opts_json),
                .group = alloc.dupe(u8, group) catch "",
                .phase = alloc.dupe(u8, phase) catch "Limbus",
                .hint = alloc.dupe(u8, hint) catch "",
            }) catch continue;
        }
        return out.toOwnedSlice(alloc);
    } else |_| {}

    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return out.toOwnedSlice(alloc);
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (!isSafeTaskId(entry.name)) continue;
        const mp = std.fs.path.join(alloc, &.{ root, entry.name, "dist", entry.name }) catch continue;
        defer alloc.free(mp);
        const meta_file = std.fmt.allocPrint(alloc, "{s}.json", .{mp}) catch continue;
        defer alloc.free(meta_file);
        const lua_file = std.fmt.allocPrint(alloc, "{s}.lua", .{mp}) catch continue;
        defer alloc.free(lua_file);
        const raw = std.Io.Dir.cwd().readFileAlloc(io, meta_file, alloc, .limited(512 * 1024)) catch continue;
        _ = std.Io.Dir.cwd().statFile(io, lua_file, .{}) catch {
            alloc.free(raw);
            continue;
        };
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch {
            alloc.free(raw);
            continue;
        };
        if (parsed.value != .object) continue;
        const o = parsed.value.object;
        const name = if (o.get("name")) |v| (if (v == .string) v.string else entry.name) else entry.name;
        const desc = if (o.get("description")) |v| (if (v == .string) v.string else "") else "";
        const group = if (o.get("group")) |v| (if (v == .string) v.string else "") else "";
        const phase = if (o.get("phase")) |v| (if (v == .string) v.string else "") else "Limbus";
        const hint = if (o.get("hint")) |v| (if (v == .string) v.string else "") else "";
        var opts_json: []const u8 = "[]";
        if (o.get("options")) |ov| {
            var aw = std.Io.Writer.Allocating.init(alloc);
            std.json.Stringify.value(ov, .{}, &aw.writer) catch {};
            opts_json = aw.toOwnedSlice() catch "[]";
        }
        out.append(alloc, .{
            .id = alloc.dupe(u8, entry.name) catch continue,
            .name = alloc.dupe(u8, name) catch continue,
            .description = alloc.dupe(u8, desc) catch continue,
            .options = parseOptions(alloc, opts_json),
            .group = alloc.dupe(u8, group) catch "",
            .phase = alloc.dupe(u8, phase) catch "Limbus",
            .hint = alloc.dupe(u8, hint) catch "",
        }) catch continue;
    }
    return out.toOwnedSlice(alloc);
}

const CancelWatch = struct {
    ctx: *context_mod.Context,
    vm: *lua_vm_mod.Vm,
    done: *std.atomic.Value(u32),
};

fn cancelWatchMain(w: CancelWatch) void {
    while (w.done.load(.acquire) == 0) {
        if (w.ctx.isCancelled()) {
            // Keep re-cancelling every 50ms until the runner exits, in case
            // another call_entry started after the first cancellation.
            while (w.done.load(.acquire) == 0) {
                w.vm.cancel();
                _ = w.ctx.sleepMs(50);
            }
            return;
        }
        _ = w.ctx.sleepMs(50);
    }
}

pub const RunContext = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    engine: *engine_mod.Engine,
    game_dir: []const u8,
};

var g_run_ctx: ?*RunContext = null;

pub fn setRunContext(rc: *RunContext) void {
    g_run_ctx = rc;
}

fn readOptionalFirstFile(alloc: std.mem.Allocator, io: std.Io, paths: []const []const u8) []u8 {
    for (paths) |p| {
        if (std.Io.Dir.cwd().readFileAlloc(io, p, alloc, .limited(max_chunk_bytes))) |bytes| {
            return bytes;
        } else |_| {}
    }
    return &.{};
}

fn writeLuaStringLit(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |ch| {
        switch (ch) {
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            else => try w.writeByte(ch),
        }
    }
    try w.writeByte('"');
}

fn writeRpcPrelude(alloc: std.mem.Allocator, io: std.Io, game_dir: []const u8, limbus_engine: *engine_mod.Engine) ![]u8 {
    const rpc_addr = @intFromPtr(&bindings.hostRpc);
    const json_new = try std.fs.path.join(alloc, &.{ game_dir, "shared", "runtime", "json.lua" });
    defer alloc.free(json_new);
    const json_old = try std.fs.path.join(alloc, &.{ game_dir, "shared", "json.lua" });
    defer alloc.free(json_old);
    const json_src = readOptionalFirstFile(alloc, io, &.{ json_new, json_old });
    defer if (json_src.len > 0) alloc.free(json_src);
    const cfg_new = try std.fs.path.join(alloc, &.{ game_dir, "shared", "runtime", "cfg_defaults.lua" });
    defer alloc.free(cfg_new);
    const cfg_old = try std.fs.path.join(alloc, &.{ game_dir, "shared", "cfg_defaults.lua" });
    defer alloc.free(cfg_old);
    const cfg_src = readOptionalFirstFile(alloc, io, &.{ cfg_new, cfg_old });
    defer if (cfg_src.len > 0) alloc.free(cfg_src);
    var aw = std.Io.Writer.Allocating.init(alloc);
    errdefer aw.deinit();
    const bw = &aw.writer;
    try bw.print(
        "-- Neo Limbus trusted bootstrap (pre-sandbox)\n" ++
        "local host_tbl, bind_lanes, text_slice, HOST = ...\n" ++
        "local ffi = require('ffi')\n" ++
        "local rpc_fn = ffi.cast('int32_t (*)(void *, const char *, size_t, const char *, size_t, char *, size_t, size_t *)', 0x{x})\n" ++
        "local rpc_out = ffi.new('char[262144]')\n" ++
        "local rpc_len = ffi.new('size_t[1]')\n",
        .{rpc_addr},
    );
    if (json_src.len > 0) {
        try bw.print("package.preload['json'] = (function()\n{s}\nend)\n", .{json_src});
    }
    if (cfg_src.len > 0) {
        try bw.print("package.preload['cfg_defaults'] = (function()\n{s}\nend)\n", .{cfg_src});
    }
    try bw.writeAll(
        "local json_lib = nil\n" ++
        "if package and package.preload and package.preload['json'] then\n" ++
        "  local ok, jmod = pcall(require, 'json')\n" ++
        "  if ok then json_lib = jmod; __JSON_LIB = jmod end\n" ++
        "end\n" ++
        "local function __rpc_raw(op, args)\n" ++
        "  args = args or '{}'\n" ++
        "  if type(args) ~= 'string' then args = json_lib.encode(args) end\n" ++
        "  local rc = rpc_fn(HOST, op, #op, args, #args, rpc_out, 262144, rpc_len)\n" ++
        "  return rc, ffi.string(rpc_out, rpc_len[0])\n" ++
        "end\n" ++
        "local function __rpc(...)\n" ++
        "  local n = select('#', ...)\n" ++
        "  local op, args = ...\n" ++
        "  local rc, s = __rpc_raw(op, args)\n" ++
        "  if n >= 2 and type(args) == 'string' then return rc, s end\n" ++
        "  if s and #s > 0 and json_lib then\n" ++
        "    local ok, val = pcall(json_lib.decode, s)\n" ++
        "    if ok and val ~= nil then\n" ++
        "      if type(val) == 'table' and val.cancelled == true and op ~= 'cancelled' and op ~= 'cancelled_check' then error('__neo_cancelled__', 0) end\n" ++
        "      return val\n" ++
        "    end\n" ++
        "  end\n" ++
        "  if rc == 0 then return true end\n" ++
        "  return { ok = false, code = rc }\n" ++
        "end\n" ++
        "__LIMBUS_RPC = __rpc\n" ++
        "__LIMBUS_RPC_RAW = __rpc_raw\n" ++
        "Auto = { _rpc = __rpc, _rpc_raw = __rpc_raw }\n" ++
        "function Auto.cancelled()\n" ++
        "  local ok, r = pcall(__rpc, 'cancelled', {})\n" ++
        "  if ok and type(r) == 'table' and r.cancelled then return true end\n" ++
        "  return false\n" ++
        "end\n" ++
        "function Auto.now_ms()\n" ++
        "  local r = __rpc('now_ms', {})\n" ++
        "  if type(r) == 'table' and r.ms then return tonumber(r.ms) or 0 end\n" ++
        "  return 0\n" ++
        "end\n" ++
        "function Auto.now_s() return Auto.now_ms() / 1000.0 end\n" ++
        "function Auto.wall_ms()\n" ++
        "  local r = __rpc('wall_ms', {})\n" ++
        "  if type(r) == 'table' and r.ms then return tonumber(r.ms) or 0 end\n" ++
        "  return 0\n" ++
        "end\n" ++
        "function Auto.wall_s() return Auto.wall_ms() / 1000.0 end\n" ++
        "function Auto.sleep(seconds)\n" ++
        "  local ms = math.floor((tonumber(seconds) or 0) * 1000)\n" ++
        "  if ms > 0 then __rpc_raw('sleep_ms', '{\"ms\":' .. tostring(ms) .. '}') end\n" ++
        "  return 0\n" ++
        "end\n" ++
        "if package and package.preload and package.preload['cfg_defaults'] then\n" ++
        "  local ok, c = pcall(require, 'cfg_defaults')\n" ++
        "  if ok and type(c) == 'table' then\n" ++
        "    local base = c.cfg or c\n" ++
        "    cfg = base\n" ++
        "  end\n" ++
        "end\n" ++
        "if type(cfg) ~= 'table' then cfg = {} end\n" ++
        "local function __cfg_get(a, b, c) local k, d; if type(a) == 'table' then k, d = b, c else k, d = a, b end; local v = rawget(cfg, k); if v == nil then return d end; return v end\n" ++
        "local function __cfg_set(a, b, c) local k, v; if type(a) == 'table' then k, v = b, c else k, v = a, b end; rawset(cfg, k, v); return true end\n" ++
        "if not cfg.get_value then cfg.get_value = __cfg_get end\n" ++
        "if not cfg.get_value_or_default then cfg.get_value_or_default = __cfg_get end\n" ++
        "if not cfg.set_value then cfg.set_value = __cfg_set end\n",
    );
    if (limbus_engine.default_screenshot_interval_ms) |ms| {
        try bw.print("rawset(cfg, 'screenshot_interval', {d:.3})\n", .{@as(f64, @floatFromInt(ms)) / 1000.0});
    }
    if (limbus_engine.default_mouse_action_interval_ms) |ms| {
        try bw.print("rawset(cfg, 'mouse_action_interval', {d:.3})\n", .{@as(f64, @floatFromInt(ms)) / 1000.0});
    }
    if (limbus_engine.default_mouse_down_duration_ms) |ms| {
        try bw.print("rawset(cfg, 'mouse_down_duration', {d:.3})\n", .{@as(f64, @floatFromInt(ms)) / 1000.0});
    }
    switch (limbus_engine.target_mode) {
        .pc => try bw.writeAll(
            "rawset(cfg, 'simulator', false)\n" ++
                "rawset(cfg, 'simulator_serial', '')\n",
        ),
        .mumu => try bw.print(
            "rawset(cfg, 'simulator', true)\n" ++
                "rawset(cfg, 'simulator_type', 0)\n" ++
                "rawset(cfg, 'mumu_instance_number', {d})\n" ++
                "rawset(cfg, 'simulator_host', '127.0.0.1')\n" ++
                "rawset(cfg, 'simulator_port', 0)\n" ++
                "rawset(cfg, 'simulator_serial', '')\n",
            .{limbus_engine.target_mumu_index},
        ),
        .adb => {
            try bw.writeAll(
                "rawset(cfg, 'simulator', true)\n" ++
                    "rawset(cfg, 'simulator_type', 1)\n" ++
                    "rawset(cfg, 'simulator_host', ",
            );
            try writeLuaStringLit(bw, limbus_engine.targetHost());
            try bw.print(")\nrawset(cfg, 'simulator_port', {d})\n", .{limbus_engine.target_port});
            try bw.writeAll("rawset(cfg, 'simulator_serial', ");
            try writeLuaStringLit(bw, limbus_engine.targetSerial());
            try bw.writeAll(")\n");
        },
    }
    return aw.toOwnedSlice();
}

/// Runs one Lua task synchronously on the current (task) thread.
pub fn runTask(
    allocator: std.mem.Allocator,
    io: std.Io,
    ctx: *context_mod.Context,
    limbus_engine: *engine_mod.Engine,
    lua_root: []const u8,
    game_dir: []const u8,
    task_id: []const u8,
    opts_json: []const u8,
) Outcome {
    if (!isSafeTaskId(task_id)) return .fault;
    const th = bindings.createTaskHost(allocator, io, limbus_engine, ctx, game_dir) catch return .fault;
    defer bindings.destroyTaskHost(th);

    const flat_lua = std.fs.path.join(allocator, &.{ lua_root, "dist", std.fmt.allocPrint(allocator, "{s}.lua", .{task_id}) catch return .fault }) catch return .fault;
    defer allocator.free(flat_lua);
    const legacy_base = std.fs.path.join(allocator, &.{ lua_root, task_id, "dist", task_id }) catch return .fault;
    defer allocator.free(legacy_base);
    const legacy_lua = std.fmt.allocPrint(allocator, "{s}.lua", .{legacy_base}) catch return .fault;
    defer allocator.free(legacy_lua);
    const lua_file = if (std.Io.Dir.cwd().statFile(io, flat_lua, .{})) |_| flat_lua else |_| legacy_lua;

    const src = std.Io.Dir.cwd().readFileAlloc(io, lua_file, allocator, .limited(max_chunk_bytes)) catch |err| {
        ctx.log("error", std.fmt.allocPrint(allocator, "读取 Lua 任务失败 {s}: {s}", .{ lua_file, @errorName(err) }) catch "Lua file missing");
        return .fault;
    };
    defer allocator.free(src);

    const boot = writeRpcPrelude(allocator, io, game_dir, limbus_engine) catch return .fault;
    defer allocator.free(boot);

    // Pass host opaque = TaskHost for call_fn, and also via VM_HOST for bootstrap HOST.
    var host_cb = lua_lib.Host{
        .@"opaque" = @ptrCast(th),
        .call_fn = @ptrCast(&bindings.hostRpc),
        .cancelled_fn = null,
    };

    const limits = lua_vm_mod.Limits{
        .memory_bytes = 64 * 1024 * 1024,
        .run_timeout_ms = 24 * 3600 * 1000, // cooperative cancellation via ctx.isCancelled
    };
    // Prepend TaskHost pointer through host opaque: bootstrap receives `host->opaque` as 4th arg = th.
    // Our writeRpcPrelude uses `HOST` for rpc_fn's first arg, which matches bindings.hostRpc(th, ...). 
    var vm = lua_vm_mod.Vm.initWithOptions(allocator, &host_cb, limits, boot) catch |err| {
        ctx.log("error", std.fmt.allocPrint(allocator, "Lua VM 初始化失败: {s}", .{@errorName(err)}) catch "Lua VM init failed");
        return .fault;
    };
    defer vm.deinit();

    // Cooperative cancel watchdog: ctx.isCancelled() may flip while Lua is stuck
    // inside a long-running step() call; vm.cancel() installs an async hook that
    // raises from the Lua VM even in tight loops.
    var watch_done = std.atomic.Value(u32).init(0);
    const watch = CancelWatch{ .ctx = ctx, .vm = &vm, .done = &watch_done };
    const watch_th = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, cancelWatchMain, .{watch}) catch null;
    defer {
        watch_done.store(1, .release);
        if (watch_th) |t| t.join();
    }

    // Bind dummy lanes so out_ret works cleanly.
    var out_i: [16]i32 = @splat(0);
    var out_f: [16]f64 = @splat(0);
    var out_cnt: i32 = 0;
    var out_ret: i32 = 0;
    var in_i: [16]i32 = @splat(0);
    var in_f: [16]f64 = @splat(0);
    var in_b: [64]u8 = @splat(0);
    const lanes = lua_lib.LanesView{
        .in_i = &in_i,
        .in_f = &in_f,
        .in_b = &in_b,
        .out_i = &out_i,
        .out_f = &out_f,
        .out_count = &out_cnt,
        .out_ret = &out_ret,
        .in_i_cap = in_i.len,
        .in_f_cap = in_f.len,
        .in_b_cap = in_b.len,
        .out_i_cap = out_i.len,
        .out_f_cap = out_f.len,
    };
    _ = vm.bind(&lanes);

    const chunk_name: [:0]const u8 = "limbus_task";
    const rc0 = vm.eval(src, chunk_name);
    if (rc0 != lua_lib.status.ok) {
        ctx.log("error", std.fmt.allocPrint(allocator, "Lua 任务加载失败: {s}", .{vm.lastError()}) catch "Lua load failed");
        return .fault;
    }

    out_ret = 0;
    const start_rc = vm.callStr("start", opts_json);
    if (start_rc == lua_lib.status.cancelled or ctx.isCancelled()) return .cancelled;
    if (start_rc != lua_lib.status.ok) {
        ctx.log("error", std.fmt.allocPrint(allocator, "Lua start 异常: {s}", .{vm.lastError()}) catch "Lua start failed");
        return .fault;
    }
    if (out_ret != 0) return .failed;

    var last_mtime: i128 = 0;
    var last_size: usize = 0;
    if (std.Io.Dir.cwd().statFile(io, lua_file, .{})) |st| {
        last_mtime = st.mtime.nanoseconds;
        last_size = st.size;
    } else |_| {}

    var last_reload_check_ns: i96 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    var reload_notified = false;
    while (true) {
        if (ctx.isCancelled()) {
            _ = vm.call("stop");
            return .cancelled;
        }
        // Throttle dist change check to 1 Hz. Do not call vm.reload mid-task because
        // neo_task_runner holds the active coroutine in a closure (reloading replaces
        // step() with a fresh co=nil closure and stalls the running task).
        const now_ns = std.Io.Timestamp.now(io, .awake).toNanoseconds();
        if (!reload_notified and now_ns - last_reload_check_ns >= 1_000_000_000) {
            last_reload_check_ns = now_ns;
            if (std.Io.Dir.cwd().statFile(io, lua_file, .{})) |st| {
                if (st.mtime.nanoseconds != last_mtime or st.size != last_size) {
                    reload_notified = true;
                    ctx.log("info", "检测到 Lua 任务已更新，将于下次启动任务时生效");
                }
            } else |_| {}
        }

        vm.resetDeadline();
        out_ret = 0;
        const step_rc = vm.callStr("step", "");
        if (step_rc == lua_lib.status.cancelled or ctx.isCancelled()) {
            _ = vm.call("stop");
            return .cancelled;
        }
        if (step_rc != lua_lib.status.ok) {
            ctx.log("error", std.fmt.allocPrint(allocator, "Lua step 异常: {s}", .{vm.lastError()}) catch "Lua step failed");
            _ = vm.call("stop");
            return .fault;
        }
        switch (out_ret) {
            0 => {},
            1 => {
                _ = vm.call("stop");
                return .done;
            },
            3 => {
                _ = vm.call("stop");
                return .cancelled;
            },
            else => {
                _ = vm.call("stop");
                return .failed;
            },
        }
        // Yield a small slice so CPU isn't pegged if step() returns immediately.
        _ = ctx.sleepMs(20);
    }
}

