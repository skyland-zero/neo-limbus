//! Lua -> Zig binding for the Limbus `Auto` host.
//!
//! Bootstrap runs before flow_lua sandboxing and exposes a pure-Lua `Auto` table
//! whose methods call our single Zig RPC entry point via LuaJIT FFI. Because all
//! functions live in closures created before `sandbox()`, Lua tasks never need
//! `ffi` or `require` to call them.

const std = @import("std");
const build_options = @import("build_options");
extern fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn GetSystemTimeAsFileTime(lpSystemTimeAsFileTime: *u64) callconv(.winapi) void;
const engine_mod = @import("limbus_engine.zig");
const yolo_mod = @import("yolo_nodes.zig");
const enemy_det_mod = @import("enemy_skill_detector.zig");
const sc_ops = @import("schemacraft_ops.zig");
const collection_store = @import("collection_store.zig");
const automation = @import("neo_automation");
const context_mod = automation.context;

fn dupeZ(a: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const buf = try a.allocSentinel(u8, s.len, 0);
    @memcpy(buf, s);
    return buf;
}

pub const TaskHost = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    engine: *engine_mod.Engine,
    ctx: *context_mod.Context,
    rpc_arena: std.heap.ArenaAllocator,
    opts_json: []u8 = &.{},
    model: []u8 = &.{},
    last_shot_ms: i64 = 0,
    // Opaque image refs for np.array/screenshot emulation: store last crop in engine frame.
    crop_valid: bool = false,
    crop_x: i32 = 0,
    crop_y: i32 = 0,
    crop_w: i32 = 0,
    crop_h: i32 = 0,
    yolo: ?*yolo_mod.Detector = null,
    yolo_tried: bool = false,
    yolo_last_try_ms: i64 = 0,
    yolo_last_used_ms: i64 = 0,
    enemy_det: ?*enemy_det_mod.Detector = null,
    enemy_det_tried: bool = false,
    interactions_suspended: std.atomic.Value(bool) = .init(false),
    retry_mon_stop: std.atomic.Value(bool) = .init(false),
    retry_mon_thread: ?std.Thread = null,
    retry_mon_last_click_ms: i64 = 0,
    retry_mon_handling: bool = false,
    retry_mon_clear_frames: u32 = 0,
    sc_ctx: ?*sc_ops.Ctx = null,
    game_dir: []u8 = &.{},
    debug_run_dir: []u8 = &.{},
    debug_seq: u32 = 0,
};

var debug_run_seq: std.atomic.Value(u32) = .init(0);
var g_runtime_state_mutex: std.Io.Mutex = .init;
const max_runtime_state_bytes: usize = 64 << 10;

pub fn createTaskHost(allocator: std.mem.Allocator, io: std.Io, engine: *engine_mod.Engine, ctx: *context_mod.Context, game_dir: []const u8) !*TaskHost {
    const th = try allocator.create(TaskHost);
    errdefer allocator.destroy(th);
    th.* = .{
        .allocator = allocator,
        .io = io,
        .engine = engine,
        .ctx = ctx,
        .rpc_arena = std.heap.ArenaAllocator.init(allocator),
        .game_dir = try allocator.dupe(u8, game_dir),
    };
    th.model = try allocator.dupe(u8, "clam");
    engine.cancel_token = ctx.deps.token;
    return th;
}

pub fn destroyTaskHost(th: *TaskHost) void {
    stopRetryMonitor(th);
    // Destroy YOLO/enemy detector before `releaseAllRefs()` so they finish using `eng`
    // before `trimIdle()` unloads the idle OrtOcr session.
    th.engine.mutex.lockUncancelable(th.io);
    th.engine.cancel_token = null;
    if (th.yolo) |y| {
        y.deinit();
        th.yolo = null;
    }
    if (th.enemy_det) |d| {
        d.deinit();
        th.enemy_det = null;
        th.enemy_det_tried = false;
    }
    if (th.sc_ctx) |c| {
        sc_ops.deinit(c);
        th.sc_ctx = null;
    }
    th.engine.releaseAllRefs();
    th.engine.mutex.unlock(th.io);
    th.rpc_arena.deinit();
    if (th.opts_json.len > 0) th.allocator.free(th.opts_json);
    if (th.model.len > 0) th.allocator.free(th.model);
    if (th.game_dir.len > 0) th.allocator.free(th.game_dir);
    if (th.debug_run_dir.len > 0) th.allocator.free(th.debug_run_dir);
    th.allocator.destroy(th);
}

fn sanitizeDebugToken(buf: []u8, raw: []const u8, fallback: []const u8) []const u8 {
    var len: usize = 0;
    for (raw) |ch| {
        if (len >= buf.len) break;
        if (std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-') {
            buf[len] = ch;
            len += 1;
        }
    }
    return if (len > 0) buf[0..len] else fallback;
}

fn ensureDebugRunDir(th: *TaskHost) ![]const u8 {
    if (th.debug_run_dir.len > 0) return th.debug_run_dir;
    const base = if (automation.env.getAlloc(th.allocator, "LIMBUS_DEBUG_DIR")) |env_dir|
        env_dir
    else if (th.game_dir.len > 0)
        try std.fs.path.join(th.allocator, &.{ th.game_dir, "debug", "captures" })
    else
        try th.allocator.dupe(u8, "debug/captures");
    defer th.allocator.free(base);

    std.Io.Dir.cwd().createDirPath(th.io, base) catch {};

    const keep_runs: usize = blk: {
        const raw = automation.env.getAlloc(th.allocator, "LIMBUS_DEBUG_KEEP_RUNS") orelse break :blk 5;
        defer th.allocator.free(raw);
        const parsed = std.fmt.parseInt(usize, std.mem.trim(u8, raw, " \t\r\n"), 10) catch break :blk 5;
        break :blk @max(1, @min(parsed, 50));
    };

    var st: SYSTEMTIME = undefined;
    GetLocalTime(&st);
    const run_idx = debug_run_seq.fetchAdd(1, .monotonic) + 1;
    const run_name = try std.fmt.allocPrint(
        th.allocator,
        "{d:0>4}-{d:0>2}-{d:0>2}_{d:0>2}-{d:0>2}-{d:0>2}_{d:0>3}_r{d}",
        .{ st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, st.wMilliseconds, run_idx },
    );
    defer th.allocator.free(run_name);

    const run_dir = try std.fs.path.join(th.allocator, &.{ base, run_name });
    errdefer th.allocator.free(run_dir);
    std.Io.Dir.cwd().createDirPath(th.io, run_dir) catch {};
    th.debug_run_dir = run_dir;

    pruneOldDebugRuns(th.io, th.allocator, base, keep_runs);
    return th.debug_run_dir;
}

fn isDebugRunDirName(name: []const u8) bool {
    if (name.len < 11) return false;
    // Matches "YYYY-MM-DD_..."
    const digit_pos = [_]usize{ 0, 1, 2, 3, 5, 6, 8, 9 };
    for (digit_pos) |idx| {
        if (!std.ascii.isDigit(name[idx])) return false;
    }
    return name[4] == '-' and name[7] == '-' and name[10] == '_';
}

fn pruneOldDebugRuns(io: std.Io, alloc: std.mem.Allocator, base: []const u8, keep: usize) void {
    var dir = (if (std.fs.path.isAbsolute(base))
        std.Io.Dir.openDirAbsolute(io, base, .{ .iterate = true })
    else
        std.Io.Dir.cwd().openDir(io, base, .{ .iterate = true })) catch return;
    defer dir.close(io);

    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |n| alloc.free(n);
        names.deinit(alloc);
    }

    var it = dir.iterate();
    while (it.next(io) catch null) |ent| {
        if (ent.kind != .directory) continue;
        if (!isDebugRunDirName(ent.name)) continue;
        const dup = alloc.dupe(u8, ent.name) catch continue;
        names.append(alloc, dup) catch {
            alloc.free(dup);
            continue;
        };
    }

    if (names.items.len <= keep) return;
    std.mem.sort([]u8, names.items, {}, struct {
        fn less(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);

    const drop_count = names.items.len - keep;
    for (names.items[0..drop_count]) |old_name| {
        dir.deleteTree(io, old_name) catch {};
    }
}

fn appendDebugIndex(
    th: *TaskHost,
    run_dir: []const u8,
    seq: u32,
    cat: []const u8,
    tag: []const u8,
    rel_file: []const u8,
    crop: ?[4]i32,
    floor_val: ?std.json.Value,
    meta_val: ?std.json.Value,
) void {
    const idx_path = std.fs.path.join(th.allocator, &.{ run_dir, "index.jsonl" }) catch return;
    defer th.allocator.free(idx_path);

    var aw = std.Io.Writer.Allocating.init(th.allocator);
    defer aw.deinit();
    const w = &aw.writer;

    w.print("{{\"seq\":{d},\"ts_ms\":{d},\"cat\":", .{ seq, unixWallMs() }) catch return;
    writeStr(w, cat) catch return;
    w.writeAll(",\"tag\":") catch return;
    writeStr(w, tag) catch return;
    if (floor_val) |fv| {
        if (fv == .integer or fv == .float) {
            w.writeAll(",\"floor\":") catch return;
            std.json.Stringify.value(fv, .{}, w) catch return;
        }
    }
    w.writeAll(",\"file\":") catch return;
    writeStr(w, rel_file) catch return;
    if (crop) |c| {
        w.print(",\"crop\":[{d},{d},{d},{d}]", .{ c[0], c[1], c[2], c[3] }) catch return;
    }
    if (meta_val) |mv| {
        w.writeAll(",\"meta\":") catch return;
        std.json.Stringify.value(mv, .{}, w) catch return;
    }
    w.writeAll("}\n") catch return;
    const line = aw.written();

    const cwd = std.Io.Dir.cwd();
    const file = cwd.openFile(th.io, idx_path, .{ .mode = .read_write }) catch |err| switch (err) {
        error.FileNotFound => cwd.createFile(th.io, idx_path, .{ .truncate = false }) catch return,
        else => return,
    };
    defer file.close(th.io);
    const end_pos = file.length(th.io) catch return;
    file.writePositionalAll(th.io, line, end_pos) catch return;
}

fn unixWallMs() i64 {
    var ft: u64 = 0;
    GetSystemTimeAsFileTime(&ft);
    const epoch_offset: u64 = 116444736000000000;
    if (ft < epoch_offset) return 0;
    return @intCast((ft - epoch_offset) / 10000);
}

const SYSTEMTIME = extern struct {
    wYear: u16,
    wMonth: u16,
    wDayOfWeek: u16,
    wDay: u16,
    wHour: u16,
    wMinute: u16,
    wSecond: u16,
    wMilliseconds: u16,
};
extern "kernel32" fn GetLocalTime(lpSystemTime: *SYSTEMTIME) callconv(.winapi) void;

fn localTimestamp(buf: *[15]u8) []const u8 {
    var st: SYSTEMTIME = undefined;
    GetLocalTime(&st);
    return std.fmt.bufPrint(buf, "{d:0>4}{d:0>2}{d:0>2}_{d:0>2}{d:0>2}{d:0>2}", .{
        st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond,
    }) catch "00000000_000000";
}

fn retryMonitorMain(th: *TaskHost) void {
    const eng = th.engine;
    while (!th.retry_mon_stop.load(.acquire) and !isCancelled(th)) {
        _ = th.ctx.sleepMs(500);
        if (th.retry_mon_stop.load(.acquire) or isCancelled(th)) break;
        var hit_pos: ?engine_mod.Pos = null;
        {
            // Keep the engine lock scoped to capture+match only; never hold it
            // across sleeps or humanized click waits so business RPCs stay responsive.
            eng.mutex.lockUncancelable(th.io);
            defer eng.mutex.unlock(th.io);
            if (eng.offline_frame) continue;
            const now = @as(i64, @intCast(GetTickCount64()));
            if (!eng.has_frame or now - eng.frame_ms >= 3000) {
                _ = eng.takeScreenshot();
            }
            if (!eng.has_frame) continue;
            hit_pos = eng.matchRetryTemplate(0.9);
            if (hit_pos == null) {
                if (th.retry_mon_handling) {
                    th.retry_mon_clear_frames += 1;
                    if (th.retry_mon_clear_frames >= 2) {
                        th.retry_mon_handling = false;
                        th.retry_mon_clear_frames = 0;
                        th.interactions_suspended.store(false, .release);
                        eng.restore_time_wall_ms = unixWallMs();
                        th.ctx.log("debug", "服务器错误弹窗已消失，恢复业务点击");
                    }
                }
                continue;
            }
            th.retry_mon_clear_frames = 0;
            if (!th.retry_mon_handling) {
                th.retry_mon_handling = true;
                th.interactions_suspended.store(true, .release);
                th.ctx.log("debug", "服务器错误弹窗处理中，暂时阻止业务点击");
            }
        }
        const hit = hit_pos orelse continue;
        const now_click = @as(i64, @intCast(GetTickCount64()));
        if (now_click - th.retry_mon_last_click_ms >= 2000) {
            {
                eng.mutex.lockUncancelable(th.io);
                defer eng.mutex.unlock(th.io);
                _ = eng.mouseClick(hit.x, hit.y, 1);
                eng.last_wgc_seq = 0;
            }
            th.retry_mon_last_click_ms = now_click;
            var buf: [96]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "检测到服务器错误弹窗，监控线程已点击重试: ({d},{d})", .{ hit.x, hit.y }) catch "检测到服务器错误弹窗，监控线程已点击重试";
            th.ctx.log("warn", msg);
        }
    }
    th.retry_mon_handling = false;
    th.retry_mon_clear_frames = 0;
    th.interactions_suspended.store(false, .release);
    eng.mutex.lockUncancelable(th.io);
    eng.restore_time_wall_ms = unixWallMs();
    eng.mutex.unlock(th.io);
}

fn startRetryMonitor(th: *TaskHost) void {
    if (th.retry_mon_thread != null) return;
    th.retry_mon_stop.store(false, .release);
    th.retry_mon_handling = false;
    th.retry_mon_clear_frames = 0;
    th.retry_mon_last_click_ms = 0;
    th.retry_mon_thread = std.Thread.spawn(.{ .stack_size = 512 * 1024 }, retryMonitorMain, .{th}) catch null;
}

fn stopRetryMonitor(th: *TaskHost) void {
    th.retry_mon_stop.store(true, .release);
    if (th.retry_mon_thread) |t| {
        t.join();
        th.retry_mon_thread = null;
    }
    th.retry_mon_handling = false;
    th.retry_mon_clear_frames = 0;
    th.interactions_suspended.store(false, .release);
}

fn waitIfSuspended(th: *TaskHost) !void {
    var was_suspended = false;
    while (th.interactions_suspended.load(.acquire)) {
        was_suspended = true;
        if (sleepUnlocked(th, 100)) return error.Cancelled;
        th.engine.restore_time_wall_ms = unixWallMs();
    }
    if (was_suspended) th.engine.restore_time_wall_ms = unixWallMs();
}

fn takeScreenshotWithInterval(th: *TaskHost, interval_ms: i32) !bool {
    const eng = th.engine;
    if (eng.offline_frame) return eng.has_frame;
    if (interval_ms > 0 and eng.has_frame) {
        const now = @as(i64, @intCast(GetTickCount64()));
        const elapsed = now - th.last_shot_ms;
        if (elapsed >= 0 and elapsed < interval_ms) {
            if (sleepUnlocked(th, @intCast(interval_ms - elapsed))) return error.Cancelled;
        }
    }
    const ok = eng.takeScreenshot();
    th.last_shot_ms = @as(i64, @intCast(GetTickCount64()));
    return ok;
}

/// AALC semantics: `while take_screenshot() is None: continue` — keep retrying
/// capture (yielding briefly) until a frame arrives or the task is cancelled.
fn captureUntilOk(th: *TaskHost, interval_ms: i32) !bool {
    while (true) {
        if (try takeScreenshotWithInterval(th, interval_ms)) return true;
        if (th.engine.offline_frame) return th.engine.has_frame;
        if (sleepUnlocked(th, 50)) return error.Cancelled;
    }
}

fn writeStr(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    try automation.api.writeJsonStringContent(w, s);
    try w.writeByte('"');
}

fn isCancelled(th: *TaskHost) bool {
    return th.ctx.isCancelled();
}

fn parseCrop(v: ?std.json.Value) ?[4]i32 {
    const val = v orelse return null;
    if (val != .array) return null;
    const arr = val.array.items;
    if (arr.len < 4) return null;
    var out: [4]i32 = undefined;
    for (0..4) |i| {
        out[i] = switch (arr[i]) {
            .integer => |n| @intCast(n),
            .float => |f| @intFromFloat(f),
            else => return null,
        };
    }
    return out;
}

fn getStr(obj: std.json.ObjectMap, key: []const u8, def: []const u8) []const u8 {
    const v = obj.get(key) orelse return def;
    if (v != .string) return def;
    return v.string;
}

fn getF64(obj: std.json.ObjectMap, key: []const u8, def: f64) f64 {
    const v = obj.get(key) orelse return def;
    return switch (v) {
        .integer => |n| @floatFromInt(n),
        .float => |f| f,
        else => def,
    };
}

fn getI32(obj: std.json.ObjectMap, key: []const u8, def: i32) i32 {
    return @intFromFloat(getF64(obj, key, @floatFromInt(def)));
}

fn getBool(obj: std.json.ObjectMap, key: []const u8, def: bool) bool {
    const v = obj.get(key) orelse return def;
    return switch (v) {
        .bool => |b| b,
        .integer => |n| n != 0,
        else => def,
    };
}

fn writePoint(w: *std.Io.Writer, x: i32, y: i32) !void {
    try w.writeAll("{\"x\":");
    try w.print("{}", .{x});
    try w.writeAll(",\"y\":");
    try w.print("{}", .{y});
    try w.writeAll("}");
}

fn writeKeyArray(alloc: std.mem.Allocator, target: std.json.Value) !struct { keys: [][]u8, weights: []f64 } {
    var keys: std.ArrayList([]u8) = .empty;
    var weights: std.ArrayList(f64) = .empty;
    switch (target) {
        .string => |s| {
            try keys.append(alloc, try alloc.dupe(u8, s));
            try weights.append(alloc, 0);
        },
        .array => |arr| {
            for (arr.items) |item| {
                if (item == .string) {
                    try keys.append(alloc, try alloc.dupe(u8, item.string));
                    try weights.append(alloc, 0);
                }
            }
        },
        .object => |obj| {
            var it = obj.iterator();
            while (it.next()) |entry| {
                try keys.append(alloc, try alloc.dupe(u8, entry.key_ptr.*));
                const wv: f64 = switch (entry.value_ptr.*) {
                    .integer => |n| @floatFromInt(n),
                    .float => |f| f,
                    else => 0,
                };
                try weights.append(alloc, wv);
            }
        },
        else => {},
    }
    return .{ .keys = try keys.toOwnedSlice(alloc), .weights = try weights.toOwnedSlice(alloc) };
}

pub fn hostRpc(
    opaque_ptr: ?*anyopaque,
    op_ptr: [*]const u8,
    op_len: usize,
    args_ptr: [*]const u8,
    args_len: usize,
    out_ptr: [*]u8,
    out_cap: usize,
    out_len_ptr: *usize,
) callconv(.c) i32 {
    const th: *TaskHost = @ptrCast(@alignCast(opaque_ptr orelse return -1));
    const op = op_ptr[0..op_len];
    out_len_ptr.* = 0;
    if (out_cap < 64) return -2;

    if (std.mem.eql(u8, op, "now_ms")) {
        const s = std.fmt.bufPrint(out_ptr[0..out_cap], "{{\"ms\":{}}}", .{@as(i64, @intCast(GetTickCount64()))}) catch return -4;
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "wall_ms")) {
        const s = std.fmt.bufPrint(out_ptr[0..out_cap], "{{\"ms\":{}}}", .{unixWallMs()}) catch return -4;
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "local_timestamp")) {
        var ts_buf: [15]u8 = undefined;
        const ts = localTimestamp(&ts_buf);
        const s = std.fmt.bufPrint(out_ptr[0..out_cap], "{{\"ok\":true,\"text\":\"{s}\"}}", .{ts}) catch return -4;
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "retry_monitor_stop")) {
        // Must run without holding eng.mutex: the monitor thread may be waiting on
        // that mutex, and joining it while holding the lock would deadlock.
        stopRetryMonitor(th);
        const s = "{\"ok\":true}";
        @memcpy(out_ptr[0..s.len], s);
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "record_stat")) {
        // Runs outside eng.mutex; stats_store guards its own append-only file I/O.
        if (th.engine.stats_store) |ss| {
            const id = ss.recordJson(args_ptr[0..args_len]) catch {
                const s = "{\"ok\":false}";
                @memcpy(out_ptr[0..s.len], s);
                out_len_ptr.* = s.len;
                return 0;
            };
            const s = std.fmt.bufPrint(out_ptr[0..out_cap], "{{\"ok\":true,\"id\":{d}}}", .{id}) catch return -4;
            out_len_ptr.* = s.len;
            return 0;
        }
        const s = "{\"ok\":false,\"reason\":\"no_store\"}";
        @memcpy(out_ptr[0..s.len], s);
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "stat_progress")) {
        if (th.engine.stats_store) |ss| {
            ss.setLiveJson(args_ptr[0..args_len]);
        }
        const s = "{\"ok\":true}";
        @memcpy(out_ptr[0..s.len], s);
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "collection_save")) {
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        const alloc = arena.allocator();
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, args_ptr[0..args_len], .{}) catch {
            const s = "{\"ok\":false,\"error\":\"invalid_args\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        defer parsed.deinit();
        if (parsed.value != .object) {
            const s = "{\"ok\":false,\"error\":\"invalid_args\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        }
        const obj = parsed.value.object;
        var id_list: std.ArrayList([]const u8) = .empty;
        var ego_list: std.ArrayList([]const u8) = .empty;
        if (obj.get("identities")) |v| {
            if (v == .array) for (v.array.items) |it| {
                if (it == .string) id_list.append(alloc, it.string) catch {};
            };
        }
        if (obj.get("egos")) |v| {
            if (v == .array) for (v.array.items) |it| {
                if (it == .string) ego_list.append(alloc, it.string) catch {};
            };
        }
        const replace = getBool(obj, "replace", false);
        const path = std.fs.path.join(alloc, &.{ th.game_dir, "config", "collection.json" }) catch {
            const s = "{\"ok\":false,\"error\":\"path\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        const existing = std.Io.Dir.cwd().readFileAlloc(th.io, path, alloc, .limited(collection_store.max_collection_bytes)) catch null;
        const outcome = collection_store.mergeFromArrays(alloc, existing, id_list.items, ego_list.items, replace, unixWallMs()) catch {
            const s = "{\"ok\":false,\"error\":\"merge\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        collection_store.writeFileAtomic(th.io, path, outcome.json) catch {
            const s = "{\"ok\":false,\"error\":\"write\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        const s = std.fmt.bufPrint(out_ptr[0..out_cap], "{{\"ok\":true,\"identities\":{d},\"egos\":{d},\"added_identities\":{d},\"added_egos\":{d}}}", .{
            outcome.identities, outcome.egos, outcome.added_identities, outcome.added_egos,
        }) catch return -4;
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "runtime_state_get")) {
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        const alloc = arena.allocator();
        const path = std.fs.path.join(alloc, &.{ th.game_dir, "config", "runtime_state.json" }) catch {
            const s = "{\"ok\":false,\"error\":\"path\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        g_runtime_state_mutex.lockUncancelable(th.io);
        defer g_runtime_state_mutex.unlock(th.io);
        const raw = std.Io.Dir.cwd().readFileAlloc(th.io, path, alloc, .limited(max_runtime_state_bytes)) catch |err| switch (err) {
            error.FileNotFound => {
                const s = "{\"ok\":true,\"state\":{}}";
                @memcpy(out_ptr[0..s.len], s);
                out_len_ptr.* = s.len;
                return 0;
            },
            else => {
                const s = "{\"ok\":false,\"error\":\"read\"}";
                @memcpy(out_ptr[0..s.len], s);
                out_len_ptr.* = s.len;
                return 0;
            },
        };
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch {
            const s = "{\"ok\":true,\"state\":{}}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        defer parsed.deinit();
        const trimmed = if (parsed.value == .object) std.mem.trim(u8, raw, " \t\r\n") else "{}";
        const s = std.fmt.bufPrint(out_ptr[0..out_cap], "{{\"ok\":true,\"state\":{s}}}", .{trimmed}) catch return -4;
        out_len_ptr.* = s.len;
        return 0;
    }
    if (std.mem.eql(u8, op, "runtime_state_set")) {
        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        const alloc = arena.allocator();
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, args_ptr[0..args_len], .{}) catch {
            const s = "{\"ok\":false,\"error\":\"invalid_args\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        defer parsed.deinit();
        if (parsed.value != .object) {
            const s = "{\"ok\":false,\"error\":\"invalid_args\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        }
        const path = std.fs.path.join(alloc, &.{ th.game_dir, "config", "runtime_state.json" }) catch {
            const s = "{\"ok\":false,\"error\":\"path\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        g_runtime_state_mutex.lockUncancelable(th.io);
        defer g_runtime_state_mutex.unlock(th.io);
        var merged: std.json.ObjectMap = .empty;
        const existing_raw = std.Io.Dir.cwd().readFileAlloc(th.io, path, alloc, .limited(max_runtime_state_bytes)) catch null;
        if (existing_raw) |er| {
            if (std.json.parseFromSlice(std.json.Value, alloc, er, .{})) |ep| {
                if (ep.value == .object) {
                    var eit = ep.value.object.iterator();
                    while (eit.next()) |e| {
                        merged.put(alloc, e.key_ptr.*, e.value_ptr.*) catch {};
                    }
                }
            } else |_| {}
        }
        var pit = parsed.value.object.iterator();
        while (pit.next()) |e| {
            merged.put(alloc, e.key_ptr.*, e.value_ptr.*) catch {};
        }
        const encoded = std.json.Stringify.valueAlloc(alloc, std.json.Value{ .object = merged }, .{}) catch {
            const s = "{\"ok\":false,\"error\":\"encode\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        if (encoded.len > max_runtime_state_bytes) {
            const s = "{\"ok\":false,\"error\":\"too_large\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        }
        collection_store.writeFileAtomic(th.io, path, encoded) catch {
            const s = "{\"ok\":false,\"error\":\"write\"}";
            @memcpy(out_ptr[0..s.len], s);
            out_len_ptr.* = s.len;
            return 0;
        };
        const s = "{\"ok\":true}";
        @memcpy(out_ptr[0..s.len], s);
        out_len_ptr.* = s.len;
        return 0;
    }

    th.engine.mutex.lockUncancelable(th.io);
    defer th.engine.mutex.unlock(th.io);

    if (std.mem.eql(u8, op, "cancelled_check") or std.mem.eql(u8, op, "cancelled")) {
        if (isCancelled(th)) {
            @memcpy(out_ptr[0..18], "{\"cancelled\":true}");
            out_len_ptr.* = 18;
            return 0;
        }
        @memcpy(out_ptr[0..19], "{\"cancelled\":false}");
        out_len_ptr.* = 19;
        return 0;
    }

    if (isCancelled(th) and !std.mem.eql(u8, op, "now_ms") and !std.mem.eql(u8, op, "wall_ms") and !std.mem.eql(u8, op, "cancelled") and !std.mem.eql(u8, op, "set_model") and !std.mem.eql(u8, op, "retry_monitor_stop") and !std.mem.eql(u8, op, "resume_interactions")) {
        @memcpy(out_ptr[0..18], "{\"cancelled\":true}");
        out_len_ptr.* = 18;
        return -9;
    }

    // Unload idle YOLO session after 60s outside mirror-dungeon map screens to save ~30-90 MB RAM.
    if (th.yolo) |y| {
        const now_ms: i64 = @intCast(GetTickCount64());
        if (th.yolo_last_used_ms != 0 and now_ms - th.yolo_last_used_ms >= 60_000 and !std.mem.eql(u8, op, "identify_nodes")) {
            y.deinit();
            th.yolo = null;
            th.yolo_tried = false;
            th.yolo_last_used_ms = 0;
        }
    }

    _ = th.rpc_arena.reset(.retain_capacity);
    const a = th.rpc_arena.allocator();
    var obj: std.json.ObjectMap = .{};
    if (args_len > 0) {
        const parsed = std.json.parseFromSlice(std.json.Value, a, args_ptr[0..args_len], .{}) catch null;
        if (parsed) |p| {
            if (p.value == .object) obj = p.value.object;
        }
    }

    var out = std.Io.Writer.Allocating.init(a);
    dispatch(th, a, op, obj, &out.writer) catch |err| {
        if (err == error.Cancelled) {
            @memcpy(out_ptr[0..18], "{\"cancelled\":true}");
            out_len_ptr.* = 18;
            return -9;
        }
        return -3;
    };
    const slice = out.written();
    if (slice.len > out_cap) return -4;
    @memcpy(out_ptr[0..slice.len], slice);
    out_len_ptr.* = slice.len;
    return 0;
}

fn sleepUnlocked(th: *TaskHost, ms: u64) bool {
    th.engine.mutex.unlock(th.io);
    const cancelled = th.ctx.sleepMs(ms);
    th.engine.mutex.lockUncancelable(th.io);
    return cancelled or isCancelled(th);
}

fn findOneInner(th: *TaskHost, a: std.mem.Allocator, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;
    const take_ss = getBool(obj, "take_screenshot", false);
    const ss_iv_ms = getI32(obj, "screenshot_interval_ms", 0);
    if (take_ss or !eng.has_frame) {
        _ = try captureUntilOk(th, if (take_ss) ss_iv_ms else 0);
    }
    const target = obj.get("target") orelse std.json.Value{ .string = "" };
    const find_type = getStr(obj, "find_type", "image");
    const threshold = getF64(obj, "threshold", 0.8);
    const model = getStr(obj, "model", eng.model);
    const min_dist = getF64(obj, "min_dist", 10);
    const crop = parseCrop(obj.get("my_crop"));

    if (std.mem.eql(u8, find_type, "image_with_multiple_targets")) {
        const tname = if (target == .string) target.string else "";
        if (tname.len == 0) {
            try out.writeAll("{\"ok\":true,\"found\":false,\"multi\":true,\"items\":[]}");
            return;
        }
        const r = eng.findImage(tname, .{ .threshold = threshold, .model = model, .my_crop = crop }, true, min_dist);
        if (r.count == 0) {
            try out.writeAll("{\"ok\":true,\"found\":false,\"multi\":true,\"items\":[]}");
            return;
        }
        try out.writeAll("{\"ok\":true,\"found\":true,\"multi\":true,\"items\":[");
        for (0..r.count) |i| {
            if (i > 0) try out.writeByte(',');
            try writePoint(out, r.positions[i].x, r.positions[i].y);
        }
        try out.writeAll("]}");
        return;
    }

    if (std.mem.eql(u8, find_type, "text")) {
        try findTextInner(th, a, obj, out);
        return;
    }

    if (std.mem.eql(u8, find_type, "feature")) {
        if (target == .string) {
            if (eng.findFeatureElement(target.string, crop, getI32(obj, "min_matches", 8))) |p| {
                try out.writeAll("{\"ok\":true,\"found\":true,\"pos\":");
                try writePoint(out, p.x, p.y);
                try out.print(",\"x\":{},\"y\":{}}}", .{ p.x, p.y });
                return;
            }
        }
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }

    if (target != .string) {
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }
    const max_retries = getI32(obj, "max_retries", 1);
    const loops: i32 = if (take_ss and max_retries > 1) max_retries else 1;
    var r = engine_mod.Engine.FindImageResult{};
    for (0..@intCast(loops)) |attempt| {
        if (attempt > 0) {
            if (sleepUnlocked(th, 1000)) return error.Cancelled;
            _ = try captureUntilOk(th, 0);
        }
        r = eng.findImage(target.string, .{ .threshold = threshold, .model = model, .my_crop = crop }, false, min_dist);
        if (r.found) break;
    }
    if (r.found) {
        try out.writeAll("{\"ok\":true,\"found\":true,\"pos\":");
        try writePoint(out, r.x, r.y);
        try out.print(",\"x\":{},\"y\":{}}}", .{ r.x, r.y });
    } else {
        try out.writeAll("{\"ok\":true,\"found\":false}");
    }
}

fn findTextInner(th: *TaskHost, a: std.mem.Allocator, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;
    const take_ss = getBool(obj, "take_screenshot", false);
    const ss_iv_ms = getI32(obj, "screenshot_interval_ms", 0);
    if (take_ss or !eng.has_frame) {
        _ = try captureUntilOk(th, if (take_ss) ss_iv_ms else 0);
    }
    const crop = parseCrop(obj.get("my_crop"));
    const only_text = getBool(obj, "only_text", false);
    const all_text = getBool(obj, "all_text", false);

    if (only_text) {
        const lines = eng.ocrLinesBorrowed(crop);
        try out.writeAll("{\"ok\":true,\"only_text\":true,\"items\":[");
        for (lines, 0..) |ln, i| {
            if (i > 0) try out.writeByte(',');
            try writeStr(out, ln.text);
        }
        try out.writeAll("]}");
        return;
    }

    const target_val = obj.get("target") orelse std.json.Value{ .string = "" };
    if (target_val != .string and target_val != .array and target_val != .object) {
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }
    const max_retries = getI32(obj, "max_retries", 1);
    const loops: i32 = if (take_ss and max_retries > 1) max_retries else 1;
    var attempt: i32 = 0;
    while (attempt < loops) : (attempt += 1) {
        if (attempt > 0) {
            if (sleepUnlocked(th, 1000)) return error.Cancelled;
            _ = try captureUntilOk(th, 0);
        }
        const lines = eng.ocrLinesBorrowed(crop);
        if (lines.len == 0) continue;

        if (target_val == .object) {
            const wm = try writeKeyArray(a, target_val);
            for (wm.keys, 0..) |key, idx| {
                if (engine_mod.Engine.findInOcrLines(lines, key)) |p| {
                    try out.print("{{\"ok\":true,\"found\":true,\"text_match\":true,\"key\":", .{});
                    try writeStr(out, key);
                    try out.print(",\"idx\":{},\"weight\":{},\"pos\":", .{ idx, wm.weights[idx] });
                    try writePoint(out, p.x, p.y);
                    try out.writeAll("}");
                    return;
                }
            }
            continue;
        }
        const wm = try writeKeyArray(a, target_val);
        if (wm.keys.len == 0) {
            try out.writeAll("{\"ok\":true,\"found\":false}");
            return;
        }
        var all_ok = true;
        for (wm.keys) |key| {
            const p = engine_mod.Engine.findInOcrLines(lines, key);
            if (p == null) {
                all_ok = false;
                if (all_text) break;
            } else if (!all_text) {
                try out.writeAll("{\"ok\":true,\"found\":true,\"pos\":");
                try writePoint(out, p.?.x, p.?.y);
                try out.print(",\"x\":{},\"y\":{}}}", .{ p.?.x, p.?.y });
                return;
            }
        }
        if (all_text and all_ok) {
            const p = engine_mod.Engine.findInOcrLines(lines, wm.keys[0]).?;
            try out.writeAll("{\"ok\":true,\"found\":true,\"all_true\":true,\"pos\":");
            try writePoint(out, p.x, p.y);
            try out.print(",\"x\":{},\"y\":{}}}", .{ p.x, p.y });
            return;
        }
    }
    try out.writeAll("{\"ok\":true,\"found\":false,\"text_miss\":true}");
}

const win32 = automation.win32;

fn dispatch(th: *TaskHost, a: std.mem.Allocator, op: []const u8, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;
    if (try sc_ops.handle(th.allocator, th.io, eng, &th.sc_ctx, op, obj, out)) return;

    if (std.mem.eql(u8, op, "now_ms")) {
        try out.print("{{\"ok\":true,\"ms\":{}}}", .{@as(i64, @intCast(GetTickCount64()))});
        return;
    }
    if (std.mem.eql(u8, op, "sleep_ms")) {
        const ms = getI32(obj, "ms", 0);
        if (ms > 0) {
            if (sleepUnlocked(th, @intCast(@max(0, @min(ms, 600_000))))) return error.Cancelled;
        }
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "log")) {
        const level = getStr(obj, "level", "info");
        if (comptime !build_options.debug_logs) {
            if (std.mem.eql(u8, level, "debug")) {
                try out.writeAll("{\"ok\":true}");
                return;
            }
        }
        const msg = getStr(obj, "msg", "");
        th.ctx.log(level, msg);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "wall_ms")) {
        try out.print("{{\"ok\":true,\"ms\":{}}}", .{unixWallMs()});
        return;
    }
    if (std.mem.eql(u8, op, "get_hwnd")) {
        const h: usize = if (eng.hwnd) |ptr| @intFromPtr(ptr) else 0;
        try out.print("{{\"ok\":true,\"hwnd\":{}}}", .{h});
        return;
    }
    if (std.mem.eql(u8, op, "retry_monitor_start")) {
        startRetryMonitor(th);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "retry_monitor_stop")) {
        // Handled before the engine lock in hostRpc; kept for direct dispatch callers.
        stopRetryMonitor(th);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "suspend_interactions")) {
        th.interactions_suspended.store(true, .release);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "resume_interactions")) {
        th.interactions_suspended.store(false, .release);
        eng.restore_time_wall_ms = unixWallMs();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "restore_time")) {
        const t_ms = eng.restore_time_wall_ms;
        if (t_ms <= 0) {
            try out.writeAll("{\"ok\":true,\"t\":0}");
        } else {
            const secs: f64 = @as(f64, @floatFromInt(t_ms)) / 1000.0;
            try out.print("{{\"ok\":true,\"t\":{d:.3}}}", .{secs});
        }
        return;
    }
    if (std.mem.eql(u8, op, "clear_img_cache")) {
        eng.clearImageCache();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "black_out_red")) {
        eng.applyBlackOutRed(parseCrop(obj.get("bbox")));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "get_theme_pack_config")) {
        try getThemePackConfigOp(th, a, obj, out);
        return;
    }
    if (std.mem.eql(u8, op, "find_enemy_skills")) {
        try findEnemySkillsOp(th, out);
        return;
    }
    if (std.mem.eql(u8, op, "find_feature")) {
        if (!eng.has_frame) _ = try captureUntilOk(th, 0);
        const tname = getStr(obj, "target", "");
        const crop = parseCrop(obj.get("my_crop"));
        const min_matches = getI32(obj, "min_matches", 8);
        if (tname.len > 0) {
            if (eng.findFeatureElement(tname, crop, min_matches)) |p| {
                try out.writeAll("{\"ok\":true,\"found\":true,\"pos\":");
                try writePoint(out, p.x, p.y);
                try out.print(",\"x\":{},\"y\":{}}}", .{ p.x, p.y });
                return;
            }
        }
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }
    if (std.mem.eql(u8, op, "screenshot")) {
        // Always sleep remaining interval and capture a fresh frame (matching AALC automation).
        const interval_ms = getI32(obj, "interval_ms", 0);
        const ok = try takeScreenshotWithInterval(th, interval_ms);
        try out.print("{{\"ok\":{s},\"w\":{},\"h\":{}}}", .{ if (ok) "true" else "false", eng.w, eng.h });
        return;
    }
    if (std.mem.eql(u8, op, "load_frame")) {
        const ok = eng.loadFrameFile(getStr(obj, "path", ""));
        try out.print("{{\"ok\":{s},\"w\":{},\"h\":{}}}", .{ if (ok) "true" else "false", eng.w, eng.h });
        return;
    }
    if (std.mem.eql(u8, op, "set_model")) {
        const m = getStr(obj, "model", "clam");
        eng.setModel(m);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "get_model")) {
        try out.writeAll("{\"ok\":true,\"model\":");
        try writeStr(out, eng.model);
        try out.writeByte('}');
        return;
    }
    if (std.mem.eql(u8, op, "game_running")) {
        if (eng.sim.active) {
            const running = eng.simulatorGameAlive();
            try out.print("{{\"ok\":true,\"running\":{}}}", .{@intFromBool(running)});
            return;
        }
        // AALC `utils.utils.check_game_running` checks whether the game process
        // exists, not whether a window is visible or a capture succeeds. The
        // window-based check produced false negatives (Steam relaunch attempts)
        // while a perfectly healthy game had no visible top-level window yet.
        const running = win32.nlc_process_running(eng.exe_name.ptr) != 0;
        if (running) {
            var found_hwnd: ?*anyopaque = null;
            if (win32.nlc_find_process_window(eng.exe_name.ptr, &found_hwnd) != 0) {
                if (found_hwnd != null) eng.hwnd = found_hwnd;
            }
        }
        try out.print("{{\"ok\":true,\"running\":{}}}", .{@intFromBool(running)});
        return;
    }
    if (std.mem.eql(u8, op, "set_input_mode")) {
        eng.setInputType(getStr(obj, "mode", "background"));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "set_settings")) {
        if (obj.get("click_interval_s")) |v| {
            const s: f64 = switch (v) {
                .integer => |n| @floatFromInt(n),
                .float => |f| f,
                else => -1,
            };
            if (s >= 0) eng.click_interval_ms = @intFromFloat(s * 1000);
        }
        if (obj.get("input_type")) |v| {
            if (v == .string) eng.setInputType(v.string);
        }
        if (obj.get("background_click")) |v| {
            switch (v) {
                .bool => |b| eng.setBackgroundClick(b),
                .integer => |n| eng.setBackgroundClick(n != 0),
                else => {},
            }
        }
        if (obj.get("human_input_enabled")) |v| {
            if (v == .bool) eng.humanizer.setEnabled(v.bool);
        }
        if (obj.get("human_input_preset")) |v| {
            if (v == .string) {
                if (automation.humanizer.Preset.fromStr(v.string)) |p| eng.humanizer.setPreset(p);
            }
        }
        if (obj.get("mouse_down_duration_s")) |v| {
            const s: f64 = switch (v) {
                .integer => |n| @floatFromInt(n),
                .float => |f| f,
                else => -1,
            };
            if (s > 0) {
                const ms = std.math.clamp(s * 1000.0, 70.0, 250.0);
                eng.mouse_down_duration = @intFromFloat(@round(ms));
                eng.humanizer.setClickHoldOverrideMs(ms);
            } else if (s == 0) {
                eng.mouse_down_duration = 0;
                eng.humanizer.setClickHoldOverrideMs(null);
            }
        }
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "find_element")) {
        try findOneInner(th, a, obj, out);
        return;
    }
    if (std.mem.eql(u8, op, "click_element")) {
        try waitIfSuspended(th);
        const take_ss = getBool(obj, "take_screenshot", false);
        const ss_iv_ms = getI32(obj, "screenshot_interval_ms", 0);
        const max_retries = getI32(obj, "max_retries", 1);
        const ft = getStr(obj, "find_type", "image");
        const offset = getBool(obj, "offset", true);
        const times = getI32(obj, "times", 1);
        const dx = getI32(obj, "dx", 0);
        const dy = getI32(obj, "dy", 0);
        const drag_ms = getI32(obj, "drag_ms", 100);
        const action = getStr(obj, "action", "click");
        const interval_s = getF64(obj, "interval", 0.5);
        const interval_ms: i64 = blk: {
            if (interval_s == 0.5) break :blk eng.click_interval_ms;
            break :blk @intFromFloat(interval_s * 1000.0);
        };

        const TargetHit = struct { x: i32, y: i32, w: i32 = 0, h: i32 = 0 };
        const loops: i32 = if (take_ss and max_retries > 1) max_retries else 1;
        var hits: [128]TargetHit = undefined;
        var nhits: usize = 0;
        for (0..@intCast(loops)) |attempt| {
            if (attempt > 0) {
                if (sleepUnlocked(th, 1000)) return error.Cancelled;
                _ = try captureUntilOk(th, 0);
            } else if (take_ss or !eng.has_frame) {
                _ = try captureUntilOk(th, if (take_ss) ss_iv_ms else 0);
            }
            if (std.mem.eql(u8, ft, "image_with_multiple_targets")) {
                const target = obj.get("target") orelse break;
                if (target == .string) {
                    const r = eng.findImage(target.string, .{
                        .threshold = getF64(obj, "threshold", 0.8),
                        .model = getStr(obj, "model", eng.model),
                        .my_crop = parseCrop(obj.get("my_crop")),
                    }, true, getF64(obj, "min_dist", 10));
                    for (0..r.count) |i| hits[i] = .{ .x = r.positions[i].x, .y = r.positions[i].y, .w = r.w, .h = r.h };
                    nhits = r.count;
                }
            } else if (findPosOfTarget(th, a, obj)) |p| {
                hits[0] = .{ .x = p.x, .y = p.y, .w = p.w, .h = p.h };
                nhits = 1;
            }
            if (nhits > 0) break;
        }
        if (nhits == 0) {
            try out.writeAll("{\"ok\":true,\"clicked\":false}");
            return;
        }
        const is_multi = std.mem.eql(u8, ft, "image_with_multiple_targets");
        for (hits[0..nhits], 0..) |p, idx| {
            try waitIfSuspended(th);
            // Multi-target recursion in AALC passes interval=1 for every target.
            const use_iv: i64 = if (is_multi) 1000 else interval_ms;
            if (!eng.throttleClick(use_iv)) return error.Cancelled;
            eng.mouseClickPosEx(p.x, p.y, p.w, p.h, offset, times, dx, dy, action, drag_ms, null);
            _ = idx;
        }
        try out.writeAll("{\"ok\":true,\"clicked\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_click")) {
        try waitIfSuspended(th);
        const x = getI32(obj, "x", 1);
        const y = getI32(obj, "y", 1);
        const times = getI32(obj, "times", 1);
        const ok = eng.mouseClickEx(x, y, 0, 0, false, times, parseOptBool(obj, "move_back"));
        try out.print("{{\"ok\":{s},\"clicked\":{s}}}", .{ if (ok) "true" else "false", if (ok) "true" else "false" });
        return;
    }
    if (std.mem.eql(u8, op, "mouse_action_with_pos")) {
        try waitIfSuspended(th);
        const x = getI32(obj, "x", 1);
        const y = getI32(obj, "y", 1);
        const offset = getBool(obj, "offset", true);
        const action = getStr(obj, "action", "click");
        const times = getI32(obj, "times", 1);
        const dx = getI32(obj, "dx", 0);
        const dy = getI32(obj, "dy", 0);
        const drag_ms = getI32(obj, "drag_ms", 100);
        const interval_ms: i64 = getI32(obj, "interval_ms", 0);
        if (interval_ms > 0) {
            if (!eng.throttleClick(interval_ms)) return error.Cancelled;
        }
        eng.mouseClickPosEx(x, y, 0, 0, offset, times, dx, dy, action, drag_ms, parseOptBool(obj, "move_back"));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag")) {
        try waitIfSuspended(th);
        eng.mouseDrag(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "duration_ms", 100), getI32(obj, "dx", 0), getI32(obj, "dy", 0), parseOptBool(obj, "move_back"));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag_down")) {
        try waitIfSuspended(th);
        eng.mouseDragDown(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "reverse", 1), parseOptBool(obj, "move_back"));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_swipe_for_scroll")) {
        try waitIfSuspended(th);
        eng.mouseSwipeForScroll(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "duration_ms", 300), getI32(obj, "dx", 0), getI32(obj, "dy", 0), parseOptBool(obj, "move_back"), getBool(obj, "team_scroll", false));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_move")) {
        eng.mouseMove(getI32(obj, "x", 1), getI32(obj, "y", 1));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_click_blank")) {
        try waitIfSuspended(th);
        const coord = parseOptPos(obj.get("coordinate"));
        eng.mouseClickBlank(getI32(obj, "times", 1), coord, parseOptBool(obj, "move_back"));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_to_blank")) {
        const coord = parseOptPos(obj.get("coordinate"));
        eng.mouseToBlank(coord, parseOptBool(obj, "move_back"));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_scroll")) {
        try waitIfSuspended(th);
        const ok = eng.mouseScroll(getI32(obj, "direction", -3));
        try out.print("{{\"ok\":true,\"scrolled\":{s}}}", .{if (ok) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag_link")) {
        try waitIfSuspended(th);
        if (obj.get("points")) |pv| {
            if (pv == .array) {
                var flat: [128]i32 = undefined;
                var n: usize = 0;
                for (pv.array.items) |item| {
                    if (item == .array and item.array.items.len >= 2 and n + 1 < flat.len) {
                        flat[n] = jsonToRoundedI32(item.array.items[0]);
                        flat[n + 1] = jsonToRoundedI32(item.array.items[1]);
                        n += 2;
                    } else if ((item == .integer or item == .float) and n < flat.len) {
                        flat[n] = jsonToRoundedI32(item);
                        n += 1;
                    }
                }
                eng.mouseDragLink(flat[0..n], getI32(obj, "drag_ms", 100), parseOptBool(obj, "move_back"));
            }
        }
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "key_press")) {
        try waitIfSuspended(th);
        const k = getStr(obj, "key", "enter");
        const ok = eng.keyPress(k);
        try out.print("{{\"ok\":{s},\"pressed\":{s}}}", .{ if (ok) "true" else "false", if (ok) "true" else "false" });
        return;
    }
    if (std.mem.eql(u8, op, "input_text")) {
        try waitIfSuspended(th);
        eng.inputText(getStr(obj, "text", ""));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "paste_text")) {
        try waitIfSuspended(th);
        const ok = eng.pasteText(getStr(obj, "text", ""));
        try out.print("{{\"ok\":{s}}}", .{if (ok) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "template_position") or std.mem.eql(u8, op, "get_bbox")) {
        const path = getStr(obj, "path", "");
        if (std.mem.eql(u8, op, "get_bbox")) {
            if (eng.templateBbox(path)) |b| {
                try out.print("{{\"ok\":true,\"found\":true,\"bbox\":[{d},{d},{d},{d}],\"center\":[{d},{d}]}}", .{
                    b[0], b[1], b[2], b[3],
                    @divTrunc(b[0] + b[2], 2), @divTrunc(b[1] + b[3], 2),
                });
            } else {
                try out.writeAll("{\"ok\":true,\"found\":false}");
            }
        } else if (eng.getTemplatePosition(path)) |p| {
            const b = p.bbox;
            try out.print("{{\"ok\":true,\"found\":true,\"bbox\":[{d},{d},{d},{d}],\"center\":[{d},{d}]}}", .{
                b[0], b[1], b[2], b[3], p.x, p.y,
            });
        } else {
            try out.writeAll("{\"ok\":true,\"found\":false}");
        }
        return;
    }
    if (std.mem.eql(u8, op, "find_text")) {
        try findTextInner(th, a, obj, out);
        return;
    }
    if (std.mem.eql(u8, op, "find_language_text")) {
        const crop = parseCrop(obj.get("my_crop"));
        const all_text = getBool(obj, "all_text", false);
        if (!eng.has_frame) _ = try captureUntilOk(th, 0);
        const lines = eng.ocrLinesBorrowed(crop);

        const cur_lang = eng.lang;
        var try_zh = true;
        var try_en = true;
        if (cur_lang == .zh_cn) {
            try_en = false;
        } else if (cur_lang == .en) {
            try_zh = false;
        }

        if (try_zh) {
            const zh_src = obj.get("zh_pairs") orelse obj.get("zh");
            const r = try matchOcrTargetWrite(eng, lines, zh_src, all_text, out, a, "zh_cn");
            if (r) return;
        }
        if (try_en) {
            const en_src = obj.get("en_pairs") orelse obj.get("en");
            const r = try matchOcrTargetWrite(eng, lines, en_src, all_text, out, a, "en");
            if (r) return;
        }
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }
    if (std.mem.eql(u8, op, "get_text_from_screenshot")) {
        const crop = parseCrop(obj.get("my_crop"));
        if (!eng.has_frame) _ = try captureUntilOk(th, 0);
        const scale_opt = getF64(obj, "scale", 1.0);
        const invert = getBool(obj, "invert", false);
        var thresh_opt: ?f64 = null;
        if (obj.get("threshold")) |tv| {
            switch (tv) {
                .integer => |n| thresh_opt = @floatFromInt(n),
                .float => |f| thresh_opt = f,
                else => {},
            }
        }
        var in_range_opt: ?[2]u8 = null;
        if (obj.get("range_low")) |lv| {
            const lo: i64 = switch (lv) {
                .integer => |n| n,
                .float => |f| @intFromFloat(@round(f)),
                else => 0,
            };
            const hi: i64 = switch (obj.get("range_high") orelse std.json.Value{ .integer = 255 }) {
                .integer => |n| n,
                .float => |f| @intFromFloat(@round(f)),
                else => 255,
            };
            in_range_opt = .{
                @intCast(@max(0, @min(255, lo))),
                @intCast(@max(0, @min(255, hi))),
            };
        }
        const lines = eng.ocrLinesEx(crop, scale_opt, thresh_opt, invert, in_range_opt);
        try out.writeAll("{\"ok\":true,\"items\":[");
        for (lines, 0..) |ln, i| {
            if (i > 0) try out.writeByte(',');
            try writeStr(out, ln.text);
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "ocr_rec_text")) {
        if (!eng.has_frame) _ = try captureUntilOk(th, 0);
        const crop = parseCrop(obj.get("crop")) orelse [4]i32{ 0, 0, eng.w, eng.h };
        const invert = getBool(obj, "invert", false);
        var thresh_opt: ?f64 = null;
        if (obj.get("threshold")) |tv| {
            switch (tv) {
                .integer => |n| thresh_opt = @floatFromInt(n),
                .float => |f| thresh_opt = f,
                else => {},
            }
        }
        if (eng.recTextFullFrameGrayBinarize(crop, thresh_opt, invert, th.allocator)) |txt| {
            defer th.allocator.free(txt);
            try out.writeAll("{\"ok\":true,\"text\":");
            try writeStr(out, txt);
            try out.writeByte('}');
        } else {
            try out.writeAll("{\"ok\":true,\"text\":\"\"}");
        }
        return;
    }
    if (std.mem.eql(u8, op, "ocr_canvas")) {
        if (!eng.has_frame) _ = try captureUntilOk(th, 0);
        const crop = parseCrop(obj.get("crop"));
        var thresh_opt: ?f64 = null;
        if (obj.get("threshold")) |tv| {
            switch (tv) {
                .integer => |n| thresh_opt = @floatFromInt(n),
                .float => |f| thresh_opt = f,
                else => {},
            }
        }
        const invert = getBool(obj, "invert", false);
        const erode = getI32(obj, "erode_iters", 0);
        const dilate = getI32(obj, "dilate_iters", 0);
        const lines = eng.ocrCanvasLines(crop, thresh_opt, invert, erode, dilate);
        defer eng.freeOcrLines(lines, eng.allocator);
        try out.writeAll("{\"ok\":true,\"txts\":[");
        for (lines, 0..) |ln, i| {
            if (i > 0) try out.writeByte(',');
            try writeStr(out, ln.text);
        }
        try out.writeAll("],\"lines\":[");
        for (lines, 0..) |ln, i| {
            if (i > 0) try out.writeByte(',');
            try out.writeAll("{\"text\":");
            try writeStr(out, ln.text);
            try out.print(",\"x\":{},\"y\":{},\"w\":{},\"h\":{}}}", .{ ln.x, ln.y, ln.w, ln.h });
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "find_regions_by_color")) {
        const retry_ss = getBool(obj, "retry_screenshot", true);
        if (retry_ss) {
            _ = try captureUntilOk(th, 0);
        } else if (!eng.offline_frame) {
            if (!eng.takeScreenshot()) {
                try out.writeAll("{\"ok\":false,\"items\":[]}");
                return;
            }
        } else if (!eng.has_frame) {
            try out.writeAll("{\"ok\":false,\"items\":[]}");
            return;
        }
        const roi = parseCrop(obj.get("roi")) orelse [4]i32{ 0, 0, 2560, 1440 };
        const min_area = getF64(obj, "min_area", 500);
        const min_dist = getF64(obj, "min_dist", 80);
        const r_min: c_int = getI32(obj, "r_min", 110);
        const rg_diff_min: c_int = getI32(obj, "rg_diff_min", 100);
        const g_max: c_int = getI32(obj, "g_max", 30);
        const b_max: c_int = getI32(obj, "b_max", 30);
        const close_size: c_int = getI32(obj, "close_size", 3);
        const close_iter: c_int = getI32(obj, "close_iter", 2);
        var regs: [64]engine_mod.ColorRegion = undefined;
        const n_opt = eng.findColorRegions(roi, r_min, rg_diff_min, g_max, b_max, min_area, min_dist, close_size, close_iter, &regs);
        if (n_opt == null) {
            try out.writeAll("{\"ok\":false,\"items\":[]}");
            return;
        }
        const n = n_opt.?;
        try out.writeAll("{\"ok\":true,\"items\":[");
        for (0..n) |i| {
            if (i > 0) try out.writeByte(',');
            try out.print("[{},{},{d:.1}]", .{ regs[i].x, regs[i].y, regs[i].area });
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "identify_nodes")) {
        try identifyNodesOp(th, obj, out);
        return;
    }
    if (std.mem.eql(u8, op, "count_battle_live_portraits")) {
        const take_ss = getBool(obj, "take_screenshot", false);
        if (take_ss or !eng.has_frame) {
            if (!eng.offline_frame) _ = eng.takeScreenshot();
        }
        const mc: u8 = @intCast(std.math.clamp(getI32(obj, "max_count", 12), 1, 12));
        const r = eng.countBattleLivePortraits(mc);
        try out.writeAll("{\"ok\":true,\"live_count\":");
        if (r.live_count) |cnt| {
            try out.print("{d}", .{cnt});
        } else {
            try out.writeAll("null");
        }
        try out.print(",\"color\":\"{s}\",\"reason\":\"{s}\",\"width\":{d},\"height\":{d},\"blue_ratio\":{d:.4},\"centers\":[", .{
            r.color,
            r.reason,
            r.width,
            r.height,
            r.blue_ratio,
        });
        for (0..r.center_count) |i| {
            if (i > 0) try out.writeByte(',');
            try out.print("{d:.2}", .{r.centers[i]});
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "classify_battle_slots")) {
        const take_ss = getBool(obj, "take_screenshot", false);
        if (take_ss or !eng.has_frame) {
            if (!eng.offline_frame) _ = eng.takeScreenshot();
        }
        var centers: [12]f32 = @splat(0);
        var cnt: usize = 0;
        if (obj.get("centers")) |cv| {
            if (cv == .array) {
                for (cv.array.items) |it| {
                    if (cnt >= centers.len) break;
                    centers[cnt] = switch (it) {
                        .integer => |n| @floatFromInt(n),
                        .float => |f| @floatCast(f),
                        else => continue,
                    };
                    cnt += 1;
                }
            }
        }
        const center_y: f32 = @floatCast(getF64(obj, "center_y", 0.0));
        const mc: u8 = @intCast(std.math.clamp(getI32(obj, "max_count", 12), 1, 12));
        const r = eng.classifyBattleSlots(centers[0..cnt], center_y, mc);
        try out.writeAll("{\"ok\":true,\"live_count\":");
        if (r.live_count) |lc| {
            try out.print("{d}", .{lc});
        } else {
            try out.writeAll("null");
        }
        try out.writeAll(",\"unique_alive\":");
        if (r.unique_alive) |uc| {
            try out.print("{d}", .{uc});
        } else {
            try out.writeAll("null");
        }
        try out.print(",\"slot_count\":{d},\"extra_count\":{d},\"unknown_count\":{d},\"reason\":\"{s}\",\"width\":{d},\"height\":{d},\"slots\":[", .{
            r.slot_count,
            r.extra_count,
            r.unknown_count,
            r.reason,
            r.width,
            r.height,
        });
        for (0..r.slot_count) |i| {
            if (i > 0) try out.writeByte(',');
            const sl = r.slots[i];
            try out.print(
                "{{\"cx\":{d:.1},\"kind\":\"{s}\",\"hp_org\":{d},\"hp_hi\":{d},\"sp_wh\":{d},\"sat\":{d:.2},\"luma_std\":{d:.1}}}",
                .{ sl.cx, sl.kind.label(), sl.hp_org, sl.hp_hi, sl.sp_wh, sl.mean_sat, sl.luma_std },
            );
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "save_debug_crop")) {
        if (comptime !build_options.debug_logs) {
            try out.writeAll("{\"ok\":false,\"path\":\"\"}");
            return;
        }
        if (!eng.has_frame) {
            try out.writeAll("{\"ok\":false,\"path\":\"\"}");
            return;
        }
        var tag_buf: [48]u8 = undefined;
        const tag = sanitizeDebugToken(&tag_buf, getStr(obj, "tag", "debug"), "debug");
        var cat_buf: [24]u8 = undefined;
        const cat = sanitizeDebugToken(&cat_buf, getStr(obj, "category", "misc"), "misc");
        const crop = parseCrop(obj.get("crop"));

        const run_dir = ensureDebugRunDir(th) catch {
            try out.writeAll("{\"ok\":false,\"path\":\"\"}");
            return;
        };
        const cat_dir = try std.fs.path.join(th.allocator, &.{ run_dir, cat });
        defer th.allocator.free(cat_dir);
        std.Io.Dir.cwd().createDirPath(th.io, cat_dir) catch {};

        th.debug_seq += 1;
        const seq = th.debug_seq;
        const fname = try std.fmt.allocPrint(th.allocator, "{d:0>4}_{s}.png", .{ seq, tag });
        defer th.allocator.free(fname);
        const full_path = try std.fs.path.join(th.allocator, &.{ cat_dir, fname });
        defer th.allocator.free(full_path);

        const saved = eng.saveFrameCrop(full_path, crop);
        if (saved) {
            const rel_file = try std.fmt.allocPrint(th.allocator, "{s}/{s}", .{ cat, fname });
            defer th.allocator.free(rel_file);
            appendDebugIndex(th, run_dir, seq, cat, tag, rel_file, crop, obj.get("floor"), obj.get("meta"));
        }
        try out.print("{{\"ok\":{s},\"path\":", .{if (saved) "true" else "false"});
        try writeStr(out, full_path);
        try out.writeByte('}');
        return;
    }
    if (std.mem.eql(u8, op, "find_skill3")) {
        if (!eng.has_frame) _ = eng.takeScreenshot();
        const crop = parseCrop(obj.get("crop")) orelse [4]i32{ 0, 0, eng.w, eng.h };
        var bgr: [3]i32 = .{ 0, 0, 0 };
        if (obj.get("color")) |cv| {
            if (cv == .array and cv.array.items.len >= 3) {
                for (0..3) |i| {
                    bgr[i] = jsonToRoundedI32(cv.array.items[i]);
                }
            }
        }
        const threshold = getI32(obj, "threshold", 40);
        const min_pixels = getI32(obj, "min_pixels", 10);
        var centers: [64]i32 = undefined;
        const cnt = eng.findSkill3Centers(crop, bgr[0], bgr[1], bgr[2], threshold, min_pixels, &centers);
        try out.writeAll("{\"ok\":true,\"centers\":[");
        for (0..cnt) |i| {
            if (i > 0) try out.writeByte(',');
            try writePoint(out, centers[i * 2], centers[i * 2 + 1]);
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "match_gift") or std.mem.eql(u8, op, "match_portrait")) {
        const is_portrait = std.mem.eql(u8, op, "match_portrait");
        const take_ss = getBool(obj, "take_screenshot", false);
        if (take_ss or !eng.has_frame) {
            _ = try captureUntilOk(th, 0);
        }
        const crop = parseCrop(obj.get("crop"));
        var sizes_buf: [8]i32 = undefined;
        var sizes_len: usize = 0;
        if (obj.get("sizes")) |sv| {
            if (sv == .array) {
                for (sv.array.items) |it| {
                    if (sizes_len >= sizes_buf.len) break;
                    const v = jsonToRoundedI32(it);
                    if (v >= 16 and v <= 512) {
                        sizes_buf[sizes_len] = v;
                        sizes_len += 1;
                    }
                }
            }
        }
        const default_gift_sizes = [_]i32{ 84, 96, 160 };
        const default_portrait_sizes = [_]i32{ 72, 84, 96, 108 };
        const sizes: []const i32 = if (sizes_len > 0)
            sizes_buf[0..sizes_len]
        else if (is_portrait)
            &default_portrait_sizes
        else
            &default_gift_sizes;

        var cids: std.ArrayList([]const u8) = .empty;
        defer cids.deinit(a);
        if (obj.get("candidate_ids")) |cv| {
            if (cv == .array) {
                for (cv.array.items) |it| {
                    if (it == .string and it.string.len > 0) try cids.append(a, it.string);
                }
            }
        }
        const default_margin: f64 = if (is_portrait) 0.15 else 0.125;
        const default_min: f64 = if (is_portrait) 0.70 else 0.72;
        const margin: f32 = @floatCast(getF64(obj, "margin", default_margin));
        const min_score: f32 = @floatCast(getF64(obj, "min_score", default_min));
        const top_k: usize = @intCast(std.math.clamp(getI32(obj, "top_k", 5), 1, 16));
        var hits: [16]automation.gifts.MatchHit = undefined;
        const opts: automation.gifts.MatchOptions = .{
            .crop = crop,
            .sizes = sizes,
            .candidate_ids = if (cids.items.len > 0) cids.items else null,
            .margin_frac = margin,
            .min_score = min_score,
            .top_k = top_k,
        };
        const n = if (is_portrait) eng.matchPortrait(a, opts, &hits) else eng.matchGift(a, opts, &hits);
        try out.print("{{\"ok\":true,\"found\":{s},\"hits\":[", .{if (n > 0) "true" else "false"});
        for (hits[0..n], 0..) |h, i| {
            if (i > 0) try out.writeByte(',');
            try out.writeAll("{\"id\":");
            try writeStr(out, h.id);
            try out.print(",\"score\":{d:.4},\"x\":{d},\"y\":{d},\"size\":{d},\"tier\":{d}}}", .{
                h.score, h.x, h.y, h.size, h.tier,
            });
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "get_theme")) {
        // AALC PathManager keeps current_theme = None until a template match
        // identifies it; do not report "default" for the unknown state.
        const s: []const u8 = if (eng.theme) |t| switch (t) {
            .dark => "dark",
            .default => "default",
        } else "";
        try out.writeAll("{\"ok\":true,\"theme\":\"");
        try out.writeAll(s);
        try out.writeAll("\"}");
        return;
    }
    if (std.mem.eql(u8, op, "get_language")) {
        const s: []const u8 = if (eng.lang) |l| switch (l) {
            .zh_cn => "zh_cn",
            .en => "en",
        } else "";
        try out.writeAll("{\"ok\":true,\"lang\":\"");
        try out.writeAll(s);
        try out.writeAll("\"}");
        return;
    }
    if (std.mem.eql(u8, op, "set_language")) {
        const l = getStr(obj, "lang", "");
        _ = eng.setLanguage(l);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "set_theme")) {
        const t = getStr(obj, "theme", "");
        _ = eng.setTheme(t);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "eliminate_dark_paths")) {
        _ = eng.eliminateDarkPaths();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "eliminate_zh_cn_paths")) {
        _ = eng.eliminateZhCnPaths();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "get_path_state")) {
        const theme_s: []const u8 = if (eng.theme) |t| switch (t) {
            .dark => "dark",
            .default => "default",
        } else "";
        const lang_s: []const u8 = if (eng.lang) |l| switch (l) {
            .zh_cn => "zh_cn",
            .en => "en",
        } else "";
        try out.print("{{\"ok\":true,\"theme\":\"{s}\",\"lang\":\"{s}\",\"is_dark_elim\":{s},\"is_zh_cn_elim\":{s}}}", .{
            theme_s,
            lang_s,
            if (eng.is_dark_elim) "true" else "false",
            if (eng.is_zh_cn_elim) "true" else "false",
        });
        return;
    }
    if (std.mem.eql(u8, op, "reset_paths")) {
        eng.resetPaths();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "save_frame")) {
        const p = getStr(obj, "path", "");
        if (!eng.has_frame) _ = try captureUntilOk(th, 0);
        const ok = if (p.len > 0) eng.saveFullFrame(p) else false;
        try out.print("{{\"ok\":{s},\"saved\":{s}}}", .{ if (ok) "true" else "false", if (ok) "true" else "false" });
        return;
    }
    if (std.mem.eql(u8, op, "launch")) {
        const ok = eng.launch(getStr(obj, "url", ""));
        try out.print("{{\"ok\":{s},\"launched\":{s}}}", .{ if (ok) "true" else "false", if (ok) "true" else "false" });
        return;
    }
    if (std.mem.eql(u8, op, "kill_game")) {
        if (eng.sim.active) {
            _ = eng.simulatorCloseApp();
        } else {
            eng.killGame();
        }
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "simulator_connect")) {
        const kind = getI32(obj, "type", 0);
        const host = getStr(obj, "host", "127.0.0.1");
        const port = getI32(obj, "port", 0);
        const mumu_instance = getI32(obj, "mumu_instance", -1);
        const start_timeout = getI32(obj, "start_timeout", 120);
        const adb_path = getStr(obj, "adb_path", "");
        const serial = getStr(obj, "serial", "");
        const ok = if (serial.len > 0)
            eng.simulatorConnectSerial(serial, adb_path)
        else
            eng.simulatorConnect(kind, host, port, mumu_instance, start_timeout, adb_path);
        if (ok) {
            try out.writeAll("{\"ok\":true}");
        } else {
            try out.writeAll("{\"ok\":false,\"error\":");
            try writeStr(out, eng.simLastError());
            try out.writeByte('}');
        }
        return;
    }
    if (std.mem.eql(u8, op, "simulator_cleanup")) {
        eng.simDisconnect();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "simulator_alive")) {
        const alive = eng.simulatorConnected() and eng.simulatorGameAlive();
        try out.print("{{\"ok\":true,\"alive\":{s},\"connected\":{s}}}", .{
            if (alive) "true" else "false",
            if (eng.simulatorConnected()) "true" else "false",
        });
        return;
    }
    if (std.mem.eql(u8, op, "simulator_start_game")) {
        const ok = eng.simulatorStartGame();
        try out.print("{{\"ok\":{s},\"started\":{s}}}", .{ if (ok) "true" else "false", if (ok) "true" else "false" });
        return;
    }
    if (std.mem.eql(u8, op, "simulator_close_app")) {
        const ok = eng.simulatorCloseApp();
        try out.print("{{\"ok\":{s},\"closed\":{s}}}", .{ if (ok) "true" else "false", if (ok) "true" else "false" });
        return;
    }
    if (std.mem.eql(u8, op, "simulator_close_emulator")) {
        const ok = eng.simulatorShutdown();
        try out.print("{{\"ok\":{s},\"closed\":{s}}}", .{ if (ok) "true" else "false", if (ok) "true" else "false" });
        return;
    }
    if (std.mem.eql(u8, op, "list_processes")) {
        const filter = getStr(obj, "filter", "");
        const filter_z = try dupeZ(a, filter);
        var buf: [512 * 1024]u8 = undefined;
        const n = win32.wni_list_processes(filter_z.ptr, &buf, buf.len);
        if (n < 0) {
            try out.writeAll("{\"ok\":false,\"items\":[]}");
        } else {
            try out.writeAll("{\"ok\":true,\"items\":");
            try out.writeAll(buf[0..@intCast(n)]);
            try out.writeByte('}');
        }
        return;
    }
    if (std.mem.eql(u8, op, "process_alive")) {
        const pid = getI32(obj, "pid", 0);
        const alive = win32.wni_process_alive(pid) != 0;
        try out.print("{{\"ok\":true,\"alive\":{s}}}", .{if (alive) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "process_terminate")) {
        const pid = getI32(obj, "pid", 0);
        const ok = win32.wni_process_terminate(pid) != 0;
        try out.print("{{\"ok\":true,\"done\":{s}}}", .{if (ok) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "width")) {
        try out.print("{{\"ok\":true,\"w\":{},\"h\":{}}}", .{ eng.w, eng.h });
        return;
    }
    if (std.mem.eql(u8, op, "is_suspended")) {
        const s = th.interactions_suspended.load(.acquire);
        try out.print("{{\"ok\":true,\"suspended\":{s}}}", .{if (s) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "window_state")) {
        if (eng.hwnd == null) {
            var fh: ?*anyopaque = null;
            if (win32.wni_find_window(eng.exe_name.ptr, "UnityWndClass", "LimbusCompany", &fh) != 0 and fh != null) eng.hwnd = fh;
        }
        if (eng.hwnd) |h| {
            var minimized: c_int = 0;
            var active: c_int = 0;
            var ox: c_int = 0;
            var oy: c_int = 0;
            var cw: c_int = 0;
            var chh: c_int = 0;
            const ok = win32.wni_window_state(h, &minimized, &active, &ox, &oy, &cw, &chh) != 0;
            const valid = ok and win32.wni_window_is_valid(h) != 0;
            try out.print("{{\"ok\":true,\"valid\":{s},\"minimized\":{s},\"active\":{s},\"x\":{},\"y\":{},\"w\":{},\"h\":{}}}", .{
                if (valid) "true" else "false",
                if (minimized != 0) "true" else "false",
                if (active != 0) "true" else "false",
                ox,
                oy,
                cw,
                chh,
            });
        } else {
            try out.writeAll("{\"ok\":true,\"valid\":false,\"minimized\":false,\"active\":false,\"x\":0,\"y\":0,\"w\":0,\"h\":0}");
        }
        return;
    }
    if (std.mem.eql(u8, op, "window_restore")) {
        const rc = if (eng.hwnd) |h| win32.wni_window_restore(h) else 0;
        try out.print("{{\"ok\":true,\"done\":{s}}}", .{if (rc != 0) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "window_set_foreground")) {
        const rc = if (eng.hwnd) |h| win32.wni_window_set_foreground(h) else 0;
        try out.print("{{\"ok\":true,\"done\":{s}}}", .{if (rc != 0) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "init_handle")) {
        var hwnd: ?*anyopaque = null;
        if (win32.wni_find_window(eng.exe_name.ptr, "UnityWndClass", "LimbusCompany", &hwnd) != 0 and hwnd != null) {
            eng.hwnd = hwnd;
        }
        const h: usize = if (eng.hwnd) |ptr| @intFromPtr(ptr) else 0;
        try out.print("{{\"ok\":true,\"hwnd\":{}}}", .{h});
        return;
    }
    if (std.mem.eql(u8, op, "set_win")) {
        if (eng.hwnd == null) {
            var hwnd: ?*anyopaque = null;
            if (win32.wni_find_window(eng.exe_name.ptr, "UnityWndClass", "LimbusCompany", &hwnd) != 0 and hwnd != null) {
                eng.hwnd = hwnd;
            }
        }
        const win_size = getI32(obj, "win_size", 1080);
        const pos_style = try dupeZ(a, getStr(obj, "pos_style", "free"));
        const bg = getBool(obj, "background_click", true);
        const reduce = getBool(obj, "reduce_miscontact", true);
        const rc = win32.wni_window_set_win(eng.hwnd, win_size, pos_style.ptr, @intFromBool(bg), @intFromBool(reduce));
        if (rc == 2) {
            var sw: c_int = 0;
            var sh: c_int = 0;
            if (eng.hwnd) |h| _ = win32.wni_monitor_size(h, &sw, &sh, @intFromBool(!bg));
            th.ctx.log("error", "屏幕分辨率过低，请重新设定分辨率，或考虑使用后台增强模式");
            var dbg_buf: [128]u8 = undefined;
            const dbg = std.fmt.bufPrint(&dbg_buf, "窗口所在的屏幕分辨率: {d}x{d}", .{ sw, sh }) catch "窗口所在的屏幕分辨率不足";
            th.ctx.log("debug", dbg);
        }
        try out.print("{{\"ok\":true,\"applied\":{s},\"code\":{}}}", .{ if (rc == 1) "true" else "false", rc });
        return;
    }
    if (std.mem.eql(u8, op, "reset_win")) {
        const activate = getBool(obj, "activate", true);
        const rc = win32.wni_window_reset(eng.hwnd, @intFromBool(activate));
        try out.print("{{\"ok\":true,\"reset\":{s}}}", .{if (rc != 0) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "hdr_enabled")) {
        const rc = win32.wni_monitor_hdr_enabled(eng.hwnd);
        if (rc < 0) {
            try out.writeAll("{\"ok\":true,\"known\":false,\"enabled\":false}");
        } else {
            try out.print("{{\"ok\":true,\"known\":true,\"enabled\":{s}}}", .{if (rc != 0) "true" else "false"});
        }
        return;
    }
    if (std.mem.eql(u8, op, "rendering_scale")) {
        var buf: [65536]u8 = undefined;
        const n = win32.wni_reg_read_game_option(&buf, buf.len);
        if (n <= 0) {
            try out.writeAll("{\"ok\":true,\"found\":false}");
            return;
        }
        var found = false;
        var scale: i64 = 0;
        if (std.json.parseFromSlice(std.json.Value, a, buf[0..@intCast(n)], .{})) |parsed| {
            defer parsed.deinit();
            if (parsed.value == .object) {
                if (parsed.value.object.get("_renderingScale")) |sv| {
                    switch (sv) {
                        .integer => |iv| {
                            found = true;
                            scale = iv;
                        },
                        .float => |fv| {
                            found = true;
                            scale = @intFromFloat(fv);
                        },
                        else => {},
                    }
                }
            }
        } else |_| {}
        if (found) {
            try out.print("{{\"ok\":true,\"found\":true,\"scale\":{}}}", .{scale});
        } else {
            try out.writeAll("{\"ok\":true,\"found\":false}");
        }
        return;
    }
    if (std.mem.eql(u8, op, "power_action")) {
        const act = try dupeZ(a, getStr(obj, "action", "none"));
        const rc = win32.wni_power_action(act.ptr);
        try out.print("{{\"ok\":true,\"done\":{s}}}", .{if (rc != 0) "true" else "false"});
        return;
    }
    if (std.mem.eql(u8, op, "keep_awake")) {
        const enable = getBool(obj, "enable", true);
        if (eng.sim.active) {
            const applied = eng.simulatorKeepAwake(enable);
            try out.print("{{\"ok\":true,\"applied\":{s},\"device\":true}}", .{
                if (applied) "true" else "false",
            });
            return;
        }
        var prev: c_int = 0;
        var cur: c_int = 0;
        const rc = win32.wni_keep_awake(@intFromBool(enable), &prev, &cur);
        try out.print("{{\"ok\":true,\"applied\":{s},\"prev\":{},\"cur\":{}}}", .{
            if (rc != 0) "true" else "false", prev, cur,
        });
        return;
    }
    if (std.mem.eql(u8, op, "play_sound")) {
        const raw = getStr(obj, "path", "");
        const resolved: []const u8 = if (raw.len > 0 and !std.fs.path.isAbsolute(raw)) blk: {
            break :blk try std.fs.path.join(a, &.{ th.game_dir, raw });
        } else raw;
        const p = try dupeZ(a, resolved);
        const rc = win32.wni_play_sound(p.ptr);
        try out.print("{{\"ok\":true,\"played\":{s}}}", .{if (rc != 0) "true" else "false"});
        return;
    }
    try out.writeAll("{\"ok\":true}");
}

fn jsonToRoundedI32(v: std.json.Value) i32 {
    return switch (v) {
        .integer => |n| @intCast(n),
        .float => |f| @intFromFloat(@round(f)),
        else => 0,
    };
}

fn parseOptBool(obj: std.json.ObjectMap, key: []const u8) ?bool {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .bool => |b| b,
        .integer => |n| n != 0,
        else => null,
    };
}

fn parseOptPos(v: ?std.json.Value) ?engine_mod.Pos {
    const val = v orelse return null;
    if (val == .array and val.array.items.len >= 2) {
        return .{ .x = jsonToRoundedI32(val.array.items[0]), .y = jsonToRoundedI32(val.array.items[1]) };
    }
    if (val == .object) {
        const x = val.object.get("x") orelse return null;
        const y = val.object.get("y") orelse return null;
        return .{ .x = jsonToRoundedI32(x), .y = jsonToRoundedI32(y) };
    }
    return null;
}

fn isOrderedPairsArray(tv: std.json.Value) bool {
    if (tv != .array or tv.array.items.len == 0) return false;
    const first = tv.array.items[0];
    return first == .array and first.array.items.len >= 2 and first.array.items[0] == .string;
}

fn matchOcrTargetWrite(eng: *engine_mod.Engine, lines: []const engine_mod.Engine.OcrLine, target_opt: ?std.json.Value, all_text: bool, out: *std.Io.Writer, allocator: std.mem.Allocator, set_lang: []const u8) !bool {
    const prev_lang = eng.lang;
    const prev_zh_elim = eng.is_zh_cn_elim;
    const found = try matchOcrTargetWriteInner(eng, lines, target_opt, all_text, out, allocator, set_lang);
    if (found and (eng.lang != prev_lang or eng.is_zh_cn_elim != prev_zh_elim)) {
        eng.clearImageCache();
    }
    return found;
}

fn matchOcrTargetWriteInner(eng: *engine_mod.Engine, lines: []const engine_mod.Engine.OcrLine, target_opt: ?std.json.Value, all_text: bool, out: *std.Io.Writer, allocator: std.mem.Allocator, set_lang: []const u8) !bool {
    const tv = target_opt orelse return false;
    if (isOrderedPairsArray(tv)) {
        for (tv.array.items, 0..) |pair, idx| {
            if (pair != .array or pair.array.items.len < 2 or pair.array.items[0] != .string) continue;
            const key = pair.array.items[0].string;
            const wv: f64 = switch (pair.array.items[1]) {
                .integer => |n| @floatFromInt(n),
                .float => |f| f,
                else => 0,
            };
            if (engine_mod.Engine.findInOcrLines(lines, key)) |p| {
                if (std.mem.eql(u8, set_lang, "zh_cn")) {
                    eng.lang = .zh_cn;
                } else if (eng.lang == null) {
                    eng.lang = .en;
                    eng.is_zh_cn_elim = true;
                }
                const lang_s: []const u8 = if (eng.lang) |l| (if (l == .zh_cn) "zh_cn" else "en") else "";
                try out.print("{{\"ok\":true,\"found\":true,\"text_match\":true,\"lang\":\"{s}\",\"key\":", .{lang_s});
                try writeStr(out, key);
                try out.print(",\"idx\":{},\"weight\":{},\"pos\":", .{ idx, wv });
                try writePoint(out, p.x, p.y);
                try out.writeByte('}');
                return true;
            }
        }
        return false;
    }
    const wm = try writeKeyArray(allocator, tv);
    if (wm.keys.len == 0) return false;
    if (tv == .object) {
        for (wm.keys, 0..) |key, idx| {
            if (engine_mod.Engine.findInOcrLines(lines, key)) |p| {
                if (std.mem.eql(u8, set_lang, "zh_cn")) {
                    eng.lang = .zh_cn;
                } else if (eng.lang == null) {
                    eng.lang = .en;
                    eng.is_zh_cn_elim = true;
                }
                const lang_s: []const u8 = if (eng.lang) |l| (if (l == .zh_cn) "zh_cn" else "en") else "";
                try out.print("{{\"ok\":true,\"found\":true,\"text_match\":true,\"lang\":\"{s}\",\"key\":", .{lang_s});
                try writeStr(out, key);
                try out.print(",\"idx\":{},\"weight\":{},\"pos\":", .{ idx, wm.weights[idx] });
                try writePoint(out, p.x, p.y);
                try out.writeByte('}');
                return true;
            }
        }
        return false;
    }
    if (all_text) {
        var all_ok = true;
        for (wm.keys) |key| {
            if (engine_mod.Engine.findInOcrLines(lines, key) == null) all_ok = false;
        }
        if (!all_ok) return false;
        if (std.mem.eql(u8, set_lang, "zh_cn")) {
            eng.lang = .zh_cn;
        } else if (eng.lang == null) {
            eng.lang = .en;
            eng.is_zh_cn_elim = true;
        }
        const lang_s: []const u8 = if (eng.lang) |l| (if (l == .zh_cn) "zh_cn" else "en") else "";
        try out.print("{{\"ok\":true,\"found\":true,\"all_true\":true,\"lang\":\"{s}\",\"pos\":[1,1]}}", .{lang_s});
        return true;
    }
    for (wm.keys) |key| {
        if (engine_mod.Engine.findInOcrLines(lines, key)) |p| {
            if (std.mem.eql(u8, set_lang, "zh_cn")) {
                eng.lang = .zh_cn;
            } else if (eng.lang == null) {
                eng.lang = .en;
                eng.is_zh_cn_elim = true;
            }
            const lang_s: []const u8 = if (eng.lang) |l| (if (l == .zh_cn) "zh_cn" else "en") else "";
            try out.print("{{\"ok\":true,\"found\":true,\"lang\":\"{s}\",\"pos\":", .{lang_s});
            try writePoint(out, p.x, p.y);
            try out.print(",\"x\":{},\"y\":{}}}", .{ p.x, p.y });
            return true;
        }
    }
    return false;
}

const TargetHitPos = struct { x: i32, y: i32, w: i32, h: i32 };

fn findOcrHit(lines: []const engine_mod.Engine.OcrLine, target: []const u8) ?TargetHitPos {
    const p = engine_mod.Engine.findInOcrLines(lines, target) orelse return null;
    for (lines) |ln| {
        if (ln.x == p.x and ln.y == p.y) return .{ .x = ln.x, .y = ln.y, .w = ln.w, .h = ln.h };
    }
    return .{ .x = p.x, .y = p.y, .w = 0, .h = 0 };
}

fn findPosOfTarget(th: *TaskHost, a: std.mem.Allocator, obj: std.json.ObjectMap) ?TargetHitPos {
    const eng = th.engine;
    const ft = getStr(obj, "find_type", "image");
    const target = obj.get("target") orelse return null;
    const threshold = getF64(obj, "threshold", 0.8);
    const model = getStr(obj, "model", eng.model);
    const crop = parseCrop(obj.get("my_crop"));
    if (std.mem.eql(u8, ft, "image") and target == .string) {
        const r = eng.findImage(target.string, .{ .threshold = threshold, .model = model, .my_crop = crop }, false, 10);
        if (r.found) return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
        return null;
    }
    if (std.mem.eql(u8, ft, "text") and target == .string) {
        const lines = eng.ocrLinesBorrowed(crop);
        if (findOcrHit(lines, target.string)) |p| return p;
    }
    if (std.mem.eql(u8, ft, "text") and target == .object) {
        const lines = eng.ocrLinesBorrowed(crop);
        const wm = writeKeyArray(a, target) catch return null;
        for (wm.keys) |key| {
            if (findOcrHit(lines, key)) |p| return p;
        }
    }
    if (std.mem.eql(u8, ft, "text") and target == .array) {
        const lines = eng.ocrLinesBorrowed(crop);
        for (target.array.items) |it| {
            if (it == .string) {
                if (findOcrHit(lines, it.string)) |p| return p;
            }
        }
    }
    if (std.mem.eql(u8, ft, "image_with_multiple_targets") and target == .string) {
        const r = eng.findImage(target.string, .{ .threshold = threshold, .model = model, .my_crop = crop }, true, getF64(obj, "min_dist", 10));
        if (r.count > 0) {
            return .{ .x = r.positions[0].x, .y = r.positions[0].y, .w = r.w, .h = r.h };
        }
    }
    return null;
}

fn findEnemySkillsOp(th: *TaskHost, out: *std.Io.Writer) !void {
    const eng = th.engine;
    if (!eng.has_frame) _ = eng.takeScreenshot();
    if (!eng.has_frame or eng.gray.len == 0) {
        try out.writeAll("{\"ok\":true,\"targets\":[]}");
        return;
    }
    if (!th.enemy_det_tried) {
        th.enemy_det_tried = true;
        const cv_raw = eng.getCv();
        const cv_fns = enemy_det_mod.CvFns{
            .cc_match_gray = cv_raw.cc_match_gray,
            .cc_all_gray = cv_raw.cc_all_gray,
            .rgba_to_gray = cv_raw.rgba_to_gray,
            .resize_gray = cv_raw.resize_gray,
        };
        th.enemy_det = enemy_det_mod.Detector.init(th.allocator, th.io, eng.stb, cv_fns, eng.image_root);
    }
    const det = th.enemy_det orelse {
        try out.writeAll("{\"ok\":true,\"targets\":[]}");
        return;
    };
    var targets: [8]enemy_det_mod.Target = undefined;
    const n = det.detect(eng.gray, eng.w, eng.h, &targets);
    try out.writeAll("{\"ok\":true,\"targets\":[");
    for (0..n) |i| {
        if (i > 0) try out.writeByte(',');
        const t = targets[i];
        try out.print("{{\"center\":[{d:.1},{d:.1}],\"bbox\":[{d:.1},{d:.1},{d:.1},{d:.1}],\"score\":{d:.4}}}", .{
            t.cx, t.cy, t.bx, t.by, t.bw, t.bh, t.score,
        });
    }
    try out.writeAll("]}");
}

fn unquoteYamlScalar(raw: []const u8) []const u8 {
    var s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len >= 2 and ((s[0] == '"' and s[s.len - 1] == '"') or (s[0] == '\'' and s[s.len - 1] == '\''))) {
        s = s[1 .. s.len - 1];
    }
    return s;
}

fn stripYamlComment(line: []const u8) []const u8 {
    var in_single = false;
    var in_double = false;
    for (line, 0..) |ch, i| {
        if (ch == '\'' and !in_double) in_single = !in_single;
        if (ch == '"' and !in_single) in_double = !in_double;
        if (ch == '#' and !in_single and !in_double) {
            return line[0..i];
        }
    }
    return line;
}

fn writeYamlSectionPairs(out: *std.Io.Writer, yaml_text: []const u8, section_name: []const u8) !void {
    try out.writeByte('[');
    var in_sec = false;
    var first = true;
    var lines = std.mem.splitScalar(u8, yaml_text, '\n');
    while (lines.next()) |raw_line| {
        const clean = stripYamlComment(raw_line);
        const trimmed = std.mem.trim(u8, clean, " \t\r");
        if (trimmed.len == 0) continue;
        const is_top = clean.len > 0 and clean[0] != ' ' and clean[0] != '\t';
        if (is_top) {
            if (std.mem.indexOfScalar(u8, trimmed, ':')) |colon| {
                const key = std.mem.trim(u8, trimmed[0..colon], " \t");
                in_sec = std.mem.eql(u8, key, section_name);
            } else {
                in_sec = false;
            }
            continue;
        }
        if (!in_sec) continue;
        const colon = std.mem.lastIndexOfScalar(u8, trimmed, ':') orelse continue;
        const key_raw = std.mem.trim(u8, trimmed[0..colon], " \t");
        const val_raw = std.mem.trim(u8, trimmed[colon + 1 ..], " \t");
        if (key_raw.len == 0 or val_raw.len == 0) continue;
        const key = unquoteYamlScalar(key_raw);
        const wv = std.fmt.parseFloat(f64, val_raw) catch continue;
        if (!first) try out.writeByte(',');
        first = false;
        try out.writeByte('[');
        try writeStr(out, key);
        try out.print(",{d}]", .{wv});
    }
    try out.writeByte(']');
}

fn readYamlThreshold(yaml_text: []const u8) ?i32 {
    var lines = std.mem.splitScalar(u8, yaml_text, '\n');
    while (lines.next()) |raw_line| {
        const clean = stripYamlComment(raw_line);
        if (clean.len == 0 or clean[0] == ' ' or clean[0] == '\t') continue;
        const trimmed = std.mem.trim(u8, clean, " \t\r");
        const colon = std.mem.indexOfScalar(u8, trimmed, ':') orelse continue;
        const key = std.mem.trim(u8, trimmed[0..colon], " \t");
        if (std.mem.eql(u8, key, "preferred_thresholds")) {
            const val = std.mem.trim(u8, trimmed[colon + 1 ..], " \t");
            return std.fmt.parseInt(i32, val, 10) catch null;
        }
    }
    return null;
}

fn getThemePackConfigOp(th: *TaskHost, a: std.mem.Allocator, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const team_num = getI32(obj, "team_num", 0);
    const use_custom = getBool(obj, "use_custom", false);
    const default_path = try std.fs.path.join(a, &.{ th.game_dir, "assets", "theme_pack_list.yaml" });
    var chosen_path = default_path;
    if (use_custom and team_num >= 1) {
        const fname = try std.fmt.allocPrint(a, "theme_pack_weight_team_{d}.yaml", .{team_num});
        const custom_path = try std.fs.path.join(a, &.{ th.game_dir, "assets", fname });
        if (std.Io.Dir.cwd().access(th.io, custom_path, .{})) |_| {
            chosen_path = custom_path;
        } else |_| {}
    }
    const yaml_text = std.Io.Dir.cwd().readFileAlloc(th.io, chosen_path, a, .limited(2 << 20)) catch {
        try out.writeAll("{\"ok\":false}");
        return;
    };
    const pref = readYamlThreshold(yaml_text) orelse 0;
    try out.print("{{\"ok\":true,\"preferred_thresholds\":{},", .{pref});
    const sections = [_][]const u8{
        "theme_pack_list_cn",
        "theme_pack_list_hard_cn",
        "theme_pack_list",
        "theme_pack_list_hard",
    };
    for (sections, 0..) |sec, i| {
        if (i > 0) try out.writeByte(',');
        try writeStr(out, sec);
        try out.writeByte(':');
        try writeYamlSectionPairs(out, yaml_text, sec);
    }
    try out.writeByte('}');
}

fn identifyNodesOp(th: *TaskHost, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;
    // Always capture a fresh frame before YOLO detection (matching AALC search_road:432).
    if (!eng.offline_frame) {
        _ = eng.takeScreenshot();
    } else if (!eng.has_frame) {
        _ = eng.takeScreenshot();
    }
    if (!eng.has_frame) {
        try out.writeAll("{\"ok\":true,\"nodes\":[]}");
        return;
    }
    // YOLO owns its own ORT environment/session (independent of the OCR session,
    // which may be unloaded while idle or unavailable); failed loads are retried
    // after a short backoff instead of disabling detection forever.
    if (th.yolo == null) {
        const now_ms: i64 = @intCast(GetTickCount64());
        if (th.yolo_last_try_ms == 0 or now_ms - th.yolo_last_try_ms >= 5000) {
            th.yolo_last_try_ms = now_ms;
            const mp = try std.fs.path.join(th.allocator, &.{ th.game_dir, "assets", "model", "best.onnx" });
            defer th.allocator.free(mp);
            th.yolo = yolo_mod.Detector.init(th.allocator, th.io, eng.ocr_dir, mp);
        }
    }
    const det = th.yolo orelse {
        try out.writeAll("{\"ok\":true,\"nodes\":[]}");
        return;
    };
    var nodes: [512]yolo_mod.Node = undefined;
    const bus_x = getI32(obj, "bus_x", 100);
    const n = det.detectBgra(eng.bgra, eng.w, eng.h, bus_x, &nodes);
    th.yolo_last_used_ms = @intCast(GetTickCount64());
    try out.writeAll("{\"ok\":true,\"nodes\":[");
    for (0..n) |i| {
        if (i > 0) try out.writeByte(',');
        try out.writeByte('[');
        try writeStr(out, nodes[i].class_name);
        try out.print(",[{},{}]]", .{ nodes[i].cx, nodes[i].cy });
    }
    try out.writeAll("]}");
}

