//! Lua -> Zig binding for the Limbus `Auto` host.
//!
//! Bootstrap runs before flow_lua sandboxing and exposes a pure-Lua `Auto` table
//! whose methods call our single Zig RPC entry point via LuaJIT FFI. Because all
//! functions live in closures created before `sandbox()`, Lua tasks never need
//! `ffi` or `require` to call them.

const std = @import("std");
extern fn GetTickCount64() callconv(.winapi) u64;
extern "kernel32" fn GetSystemTimeAsFileTime(lpSystemTimeAsFileTime: *u64) callconv(.winapi) void;
const aalc_mod = @import("aalc_engine.zig");
const yolo_mod = @import("yolo_nodes.zig");
const enemy_det_mod = @import("enemy_skill_detector.zig");
const automation = @import("neo_automation");
const context_mod = automation.context;

pub const TaskHost = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    engine: *aalc_mod.Engine,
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
    yolo_last_used_ms: i64 = 0,
    enemy_det: ?*enemy_det_mod.Detector = null,
    enemy_det_tried: bool = false,
    interactions_suspended: std.atomic.Value(bool) = .init(false),
    retry_mon_stop: std.atomic.Value(bool) = .init(false),
    retry_mon_thread: ?std.Thread = null,
    retry_mon_last_click_ms: i64 = 0,
    retry_mon_handling: bool = false,
    retry_mon_clear_frames: u32 = 0,
    game_dir: []u8 = &.{},
};

pub fn createTaskHost(allocator: std.mem.Allocator, io: std.Io, engine: *aalc_mod.Engine, ctx: *context_mod.Context, game_dir: []const u8) !*TaskHost {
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
    return th;
}

pub fn destroyTaskHost(th: *TaskHost) void {
    stopRetryMonitor(th);
    // Destroy YOLO/enemy detector before `releaseAllRefs()` so they finish using `eng`
    // before `trimIdle()` unloads the idle OrtOcr session.
    th.engine.mutex.lockUncancelable(th.io);
    if (th.yolo) |y| {
        y.deinit();
        th.yolo = null;
    }
    if (th.enemy_det) |d| {
        d.deinit();
        th.enemy_det = null;
    }
    th.engine.releaseAllRefs();
    th.engine.mutex.unlock(th.io);
    th.rpc_arena.deinit();
    if (th.opts_json.len > 0) th.allocator.free(th.opts_json);
    if (th.model.len > 0) th.allocator.free(th.model);
    if (th.game_dir.len > 0) th.allocator.free(th.game_dir);
    th.allocator.destroy(th);
}

fn unixWallMs() i64 {
    var ft: u64 = 0;
    GetSystemTimeAsFileTime(&ft);
    const epoch_offset: u64 = 116444736000000000;
    if (ft < epoch_offset) return 0;
    return @intCast((ft - epoch_offset) / 10000);
}

fn retryMonitorMain(th: *TaskHost) void {
    while (!th.retry_mon_stop.load(.acquire) and !isCancelled(th)) {
        _ = th.ctx.sleepMs(500);
        if (th.retry_mon_stop.load(.acquire) or isCancelled(th)) break;
        const eng = th.engine;
        eng.mutex.lockUncancelable(th.io);
        defer eng.mutex.unlock(th.io);
        if (eng.offline_frame) continue;
        const now = @as(i64, @intCast(GetTickCount64()));
        if (!eng.has_frame or now - eng.frame_ms >= 3000) {
            _ = eng.takeScreenshot();
        }
        if (!eng.has_frame) continue;
        const hit = eng.matchRetryTemplate(0.9);
        if (hit == null) {
            if (th.retry_mon_handling) {
                th.retry_mon_clear_frames += 1;
                if (th.retry_mon_clear_frames >= 2) {
                    th.retry_mon_handling = false;
                    th.retry_mon_clear_frames = 0;
                    th.interactions_suspended.store(false, .release);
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
        if (now - th.retry_mon_last_click_ms >= 2000) {
            _ = eng.mouseClick(hit.?.x, hit.?.y, 1);
            eng.last_wgc_seq = 0;
            th.retry_mon_last_click_ms = now;
            var buf: [96]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "检测到服务器错误弹窗，监控线程已点击重试: ({d},{d})", .{ hit.?.x, hit.?.y }) catch "检测到服务器错误弹窗，监控线程已点击重试";
            th.ctx.log("warn", msg);
        }
    }
    th.retry_mon_handling = false;
    th.retry_mon_clear_frames = 0;
    th.interactions_suspended.store(false, .release);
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
    while (th.interactions_suspended.load(.acquire)) {
        if (sleepUnlocked(th, 100)) return error.Cancelled;
    }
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
        _ = try takeScreenshotWithInterval(th, if (take_ss) ss_iv_ms else 0);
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
    var r = aalc_mod.Engine.FindImageResult{};
    for (0..@intCast(loops)) |attempt| {
        if (attempt > 0) {
            if (sleepUnlocked(th, 1000)) return error.Cancelled;
            _ = try takeScreenshotWithInterval(th, 0);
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
        _ = try takeScreenshotWithInterval(th, if (take_ss) ss_iv_ms else 0);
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
            _ = try takeScreenshotWithInterval(th, 0);
        }
        const lines = eng.ocrLinesBorrowed(crop);
        if (lines.len == 0) continue;

        if (target_val == .object) {
            const wm = try writeKeyArray(a, target_val);
            for (wm.keys, 0..) |key, idx| {
                if (aalc_mod.Engine.findInOcrLines(lines, key)) |p| {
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
            const p = aalc_mod.Engine.findInOcrLines(lines, key);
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
            const p = aalc_mod.Engine.findInOcrLines(lines, wm.keys[0]).?;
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
        const msg = getStr(obj, "msg", "");
        const level = getStr(obj, "level", "info");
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
        try out.writeAll("{\"ok\":true}");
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
        if (!eng.has_frame) _ = eng.takeScreenshot();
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
        // Always sleep remaining interval and capture a fresh frame (matching AALC automation.py).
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
        eng.setInputMode(getBool(obj, "background", false));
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
        const interval = getF64(obj, "interval", 0.5);

        const loops: i32 = if (take_ss and max_retries > 1) max_retries else 1;
        var hits: [128]aalc_mod.Pos = undefined;
        var nhits: usize = 0;
        for (0..@intCast(loops)) |attempt| {
            if (attempt > 0) {
                if (sleepUnlocked(th, 1000)) return error.Cancelled;
                _ = try takeScreenshotWithInterval(th, 0);
            } else if (take_ss or !eng.has_frame) {
                _ = try takeScreenshotWithInterval(th, if (take_ss) ss_iv_ms else 0);
            }
            if (std.mem.eql(u8, ft, "image_with_multiple_targets")) {
                const target = obj.get("target") orelse break;
                if (target == .string) {
                    const r = eng.findImage(target.string, .{
                        .threshold = getF64(obj, "threshold", 0.8),
                        .model = getStr(obj, "model", eng.model),
                        .my_crop = parseCrop(obj.get("my_crop")),
                    }, true, getF64(obj, "min_dist", 10));
                    for (0..r.count) |i| hits[i] = r.positions[i];
                    nhits = r.count;
                }
            } else if (findPosOfTarget(th, a, obj)) |p| {
                hits[0] = .{ .x = p.x, .y = p.y };
                nhits = 1;
            }
            if (nhits > 0) break;
        }
        if (nhits == 0) {
            try out.writeAll("{\"ok\":true,\"clicked\":false}");
            return;
        }
        for (hits[0..nhits], 0..) |p, idx| {
            try waitIfSuspended(th);
            if (idx > 0 and interval > 0) {
                if (sleepUnlocked(th, @intCast(@max(0, @as(i64, @intFromFloat(interval * 1000)))))) return error.Cancelled;
            } else if (idx == 0 and interval > 0) {
                const wait = @as(i64, @intFromFloat(interval * 1000)) - (@as(i64, @intCast(GetTickCount64())) - eng.last_click_ms);
                if (wait > 0) {
                    if (sleepUnlocked(th, @intCast(wait))) return error.Cancelled;
                }
            }
            eng.mouseClickPos(p.x, p.y, offset, times, dx, dy, action, drag_ms);
        }
        try out.writeAll("{\"ok\":true,\"clicked\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_click")) {
        try waitIfSuspended(th);
        const x = getI32(obj, "x", 1);
        const y = getI32(obj, "y", 1);
        const times = getI32(obj, "times", 1);
        const ok = eng.mouseClick(x, y, times);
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
        eng.mouseClickPos(x, y, offset, times, dx, dy, action, drag_ms);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag")) {
        try waitIfSuspended(th);
        eng.mouseDrag(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "duration_ms", 100), getI32(obj, "dx", 0), getI32(obj, "dy", 0));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag_down")) {
        try waitIfSuspended(th);
        eng.mouseDragDown(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "reverse", 1));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_swipe_for_scroll")) {
        try waitIfSuspended(th);
        eng.mouseSwipeForScroll(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "duration_ms", 300), getI32(obj, "dx", 0), getI32(obj, "dy", 0));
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
        eng.mouseClickBlank(getI32(obj, "times", 1), coord);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_to_blank")) {
        const coord = parseOptPos(obj.get("coordinate"));
        eng.mouseToBlank(coord);
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_scroll")) {
        try waitIfSuspended(th);
        eng.mouseScroll(getI32(obj, "direction", -3));
        try out.writeAll("{\"ok\":true}");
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
                eng.mouseDragLink(flat[0..n]);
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
        if (!eng.has_frame) _ = eng.takeScreenshot();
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
        if (!eng.has_frame) _ = eng.takeScreenshot();
        const scale_opt = getF64(obj, "scale", 1.0);
        const invert = getBool(obj, "invert", false);
        var thresh_opt: ?u8 = null;
        if (obj.get("threshold")) |tv| {
            switch (tv) {
                .integer => |n| thresh_opt = @intCast(@max(0, @min(255, n))),
                .float => |f| thresh_opt = @intCast(@max(0, @min(255, @as(i64, @intFromFloat(@round(f)))))),
                else => {},
            }
        }
        const lines = eng.ocrLinesEx(crop, scale_opt, thresh_opt, invert);
        try out.writeAll("{\"ok\":true,\"items\":[");
        for (lines, 0..) |ln, i| {
            if (i > 0) try out.writeByte(',');
            try writeStr(out, ln.text);
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "ocr_rec_text")) {
        if (!eng.has_frame) _ = eng.takeScreenshot();
        const crop = parseCrop(obj.get("crop")) orelse [4]i32{ 0, 0, eng.w, eng.h };
        const invert = getBool(obj, "invert", false);
        var thresh_opt: ?u8 = null;
        if (obj.get("threshold")) |tv| {
            if (tv == .integer) thresh_opt = @intCast(@max(0, @min(255, @as(i64, @intCast(tv.integer)))));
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
    if (std.mem.eql(u8, op, "find_regions_by_color")) {
        const retry_ss = getBool(obj, "retry_screenshot", true);
        var captured = false;
        const max_ss: usize = if (retry_ss) 3 else 1;
        for (0..max_ss) |att| {
            if (att > 0) {
                if (sleepUnlocked(th, 200)) return error.Cancelled;
            }
            if (if (eng.offline_frame) eng.has_frame else eng.takeScreenshot()) {
                captured = true;
                break;
            }
        }
        if (!captured) {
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
        var regs: [64]aalc_mod.ColorRegion = undefined;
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
        if (std.mem.eql(u8, l, "zh_cn")) {
            eng.lang = .zh_cn;
            eng.is_zh_cn_elim = false;
        } else if (std.mem.eql(u8, l, "en")) {
            eng.lang = .en;
            eng.is_zh_cn_elim = true;
        }
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "reset_paths")) {
        eng.resetPaths();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "save_frame")) {
        const p = getStr(obj, "path", "");
        if (!eng.has_frame) _ = eng.takeScreenshot();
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
        eng.killGame();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "width")) {
        try out.print("{{\"ok\":true,\"w\":{},\"h\":{}}}", .{ eng.w, eng.h });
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

fn parseOptPos(v: ?std.json.Value) ?aalc_mod.Pos {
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

fn matchOcrTargetWrite(eng: *aalc_mod.Engine, lines: []const aalc_mod.Engine.OcrLine, target_opt: ?std.json.Value, all_text: bool, out: *std.Io.Writer, allocator: std.mem.Allocator, set_lang: []const u8) !bool {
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
            if (aalc_mod.Engine.findInOcrLines(lines, key)) |p| {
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
            if (aalc_mod.Engine.findInOcrLines(lines, key)) |p| {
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
            if (aalc_mod.Engine.findInOcrLines(lines, key) == null) all_ok = false;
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
        if (aalc_mod.Engine.findInOcrLines(lines, key)) |p| {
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

fn findPosOfTarget(th: *TaskHost, a: std.mem.Allocator, obj: std.json.ObjectMap) ?struct { x: i32, y: i32 } {
    const eng = th.engine;
    const ft = getStr(obj, "find_type", "image");
    const target = obj.get("target") orelse return null;
    const threshold = getF64(obj, "threshold", 0.8);
    const model = getStr(obj, "model", eng.model);
    const crop = parseCrop(obj.get("my_crop"));
    if (std.mem.eql(u8, ft, "image") and target == .string) {
        const r = eng.findImage(target.string, .{ .threshold = threshold, .model = model, .my_crop = crop }, false, 10);
        if (r.found) return .{ .x = r.x, .y = r.y };
        return null;
    }
    if (std.mem.eql(u8, ft, "text") and target == .string) {
        const lines = eng.ocrLinesBorrowed(crop);
        if (aalc_mod.Engine.findInOcrLines(lines, target.string)) |p| return .{ .x = p.x, .y = p.y };
    }
    if (std.mem.eql(u8, ft, "text") and target == .object) {
        const lines = eng.ocrLinesBorrowed(crop);
        const wm = writeKeyArray(a, target) catch return null;
        for (wm.keys) |key| {
            if (aalc_mod.Engine.findInOcrLines(lines, key)) |p| return .{ .x = p.x, .y = p.y };
        }
    }
    if (std.mem.eql(u8, ft, "text") and target == .array) {
        const lines = eng.ocrLinesBorrowed(crop);
        for (target.array.items) |it| {
            if (it == .string) {
                if (aalc_mod.Engine.findInOcrLines(lines, it.string)) |p| return .{ .x = p.x, .y = p.y };
            }
        }
    }
    if (std.mem.eql(u8, ft, "image_with_multiple_targets") and target == .string) {
        const r = eng.findImage(target.string, .{ .threshold = threshold, .model = model, .my_crop = crop }, true, getF64(obj, "min_dist", 10));
        if (r.count > 0) {
            return .{ .x = r.positions[0].x, .y = r.positions[0].y };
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
    // Always capture a fresh frame before YOLO detection (matching AALC search_road.py:432).
    if (!eng.offline_frame) {
        _ = eng.takeScreenshot();
    } else if (!eng.has_frame) {
        _ = eng.takeScreenshot();
    }
    if (eng.ocr == null) _ = eng.ensureOcrPub();
    const ocr = eng.ocr orelse {
        try out.writeAll("{\"ok\":true,\"nodes\":[]}");
        return;
    };
    if (!th.yolo_tried) {
        th.yolo_tried = true;
        const mp = try std.fs.path.join(th.allocator, &.{ th.game_dir, "assets", "model", "best.onnx" });
        defer th.allocator.free(mp);
        th.yolo = yolo_mod.Detector.init(th.allocator, ocr, mp);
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

