//! Lua -> Zig binding for the Limbus `Auto` host.
//!
//! Bootstrap runs before flow_lua sandboxing and exposes a pure-Lua `Auto` table
//! whose methods call our single Zig RPC entry point via LuaJIT FFI. Because all
//! functions live in closures created before `sandbox()`, Lua tasks never need
//! `ffi` or `require` to call them.

const std = @import("std");
extern fn GetTickCount64() callconv(.winapi) u64;
const aalc_mod = @import("aalc_engine.zig");
const yolo_mod = @import("yolo_nodes.zig");
const automation = @import("neo_automation");
const context_mod = automation.context;

pub const TaskHost = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    engine: *aalc_mod.Engine,
    ctx: *context_mod.Context,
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
        .game_dir = try allocator.dupe(u8, game_dir),
    };
    th.model = try allocator.dupe(u8, "clam");
    return th;
}

pub fn destroyTaskHost(th: *TaskHost) void {
    th.engine.mutex.lockUncancelable(th.io);
    defer th.engine.mutex.unlock(th.io);
    th.engine.releaseAllRefs();
    if (th.opts_json.len > 0) th.allocator.free(th.opts_json);
    if (th.model.len > 0) th.allocator.free(th.model);
    if (th.yolo) |y| y.deinit();
    if (th.game_dir.len > 0) th.allocator.free(th.game_dir);
    th.allocator.destroy(th);
}

fn writeStr(w: *std.Io.Writer, s: []const u8) !void {
    try automation.api.writeJsonStringContent(w, s);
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

    if (isCancelled(th) and !std.mem.eql(u8, op, "now_ms") and !std.mem.eql(u8, op, "cancelled") and !std.mem.eql(u8, op, "set_model")) {
        @memcpy(out_ptr[0..18], "{\"cancelled\":true}");
        out_len_ptr.* = 18;
        return -9;
    }

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var obj: std.json.ObjectMap = .{};
    if (args_len > 0) {
        const parsed = std.json.parseFromSlice(std.json.Value, a, args_ptr[0..args_len], .{}) catch null;
        if (parsed) |p| {
            if (p.value == .object) obj = p.value.object;
        }
    }

    var out = std.Io.Writer.Allocating.init(a);
    dispatch(th, op, obj, &out.writer) catch return -3;
    const slice = out.written();
    if (slice.len > out_cap) return -4;
    @memcpy(out_ptr[0..slice.len], slice);
    out_len_ptr.* = slice.len;
    return 0;
}

fn findOneInner(th: *TaskHost, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;
    if (getBool(obj, "take_screenshot", false) or !eng.has_frame) {
        _ = eng.takeScreenshot();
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
        // AALC find_image_with_multiple_targets returns [] (empty list) on miss.
        if (r.count == 0) {
            try out.writeAll("{\"ok\":true,\"found\":false,\"multi\":true,\"items\":[]}");
            return;
        }
        // Sort results by (x, y) ascending like callers that sort further expect a list.
        try out.writeAll("{\"ok\":true,\"found\":true,\"multi\":true,\"items\":[");
        for (0..r.count) |i| {
            if (i > 0) try out.writeByte(',');
            try writePoint(out, r.positions[i].x, r.positions[i].y);
        }
        try out.writeAll("]}");
        return;
    }

    if (std.mem.eql(u8, find_type, "text")) {
        try findTextInner(th, obj, out);
        return;
    }

    if (target != .string) {
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }
    const max_retries = getI32(obj, "max_retries", 1);
    const loops: i32 = if (getBool(obj, "take_screenshot", false) and max_retries > 1) max_retries else 1;
    var r = aalc_mod.Engine.FindImageResult{};
    for (0..@intCast(loops)) |attempt| {
        if (attempt > 0) nlc_sleep_ms(1000);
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

fn findTextInner(th: *TaskHost, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;
    if (getBool(obj, "take_screenshot", false) or !eng.has_frame) {
        _ = eng.takeScreenshot();
    }
    const crop = parseCrop(obj.get("my_crop"));
    const only_text = getBool(obj, "only_text", false);
    const all_text = getBool(obj, "all_text", false);

    if (only_text) {
        const lines = eng.ocrLines(crop, th.allocator);
        defer eng.freeOcrLines(lines, th.allocator);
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
    const target_empty_str = (target_val == .string and target_val.string.len == 0);
    const lines = eng.ocrLines(crop, th.allocator);
    defer eng.freeOcrLines(lines, th.allocator);
    if (lines.len == 0) {
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }

    // String or list or dict matching (AALC _find_target_in_ocr_dict)
    if (target_val == .object) {
        const wm = try writeKeyArray(a2(th.allocator), target_val);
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
        try out.writeAll("{\"ok\":true,\"found\":false,\"text_miss\":true}");
        return;
    }
    // string or array of strings
    const wm = try writeKeyArray(a2(th.allocator), target_val);
    if (wm.keys.len == 0) {
        // AALC find_text_element(None, only_text=True) handled above; find_text_element("", ...)
        if (target_empty_str) {
            try out.writeAll("{\"ok\":true,\"found\":false}");
            return;
        }
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }
    var all_ok = true;
    for (wm.keys) |key| {
        const p = aalc_mod.Engine.findInOcrLines(lines, key);
        if (p == null) {
            all_ok = false;
            if (all_text) {
                try out.writeAll("{\"ok\":true,\"found\":false}");
                return;
            }
        } else if (!all_text) {
            try out.writeAll("{\"ok\":true,\"found\":true,\"pos\":");
            try writePoint(out, p.?.x, p.?.y);
            try out.print(",\"x\":{},\"y\":{}}}", .{ p.?.x, p.?.y });
            return;
        }
    }
    if (all_text and all_ok) {
        // When all_text matched a single key list, return its position like AALC (`True`).
        const p = aalc_mod.Engine.findInOcrLines(lines, wm.keys[0]).?;
        try out.writeAll("{\"ok\":true,\"found\":true,\"all_true\":true,\"pos\":");
        try writePoint(out, p.x, p.y);
        try out.print(",\"x\":{},\"y\":{}}}", .{ p.x, p.y });
        return;
    }
    try out.writeAll("{\"ok\":true,\"found\":false,\"text_miss\":true}");
}

extern fn nlc_sleep_ms(ms: u32) void;

fn a2(a: std.mem.Allocator) std.mem.Allocator {
    return a;
}

fn dispatch(th: *TaskHost, op: []const u8, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;

    if (std.mem.eql(u8, op, "now_ms")) {
        try out.print("{{\"ok\":true,\"ms\":{}}}", .{@as(i64, @intCast(GetTickCount64()))});
        return;
    }
    if (std.mem.eql(u8, op, "sleep_ms")) {
        const ms = getI32(obj, "ms", 0);
        if (ms > 0) {
            _ = th.ctx.sleepMs(@intCast(@max(0, @min(ms, 600_000))));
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
    if (std.mem.eql(u8, op, "screenshot")) {
        // AALC take_screenshot(interval=...) throttles captures by minimum interval.
        const interval_ms = getI32(obj, "interval_ms", 0);
        const now = @as(i64, @intCast(GetTickCount64()));
        if (interval_ms > 0 and eng.has_frame and now - th.last_shot_ms < interval_ms) {
            try out.print("{{\"ok\":true,\"w\":{},\"h\":{},\"skipped\":true}}", .{ eng.w, eng.h });
            return;
        }
        const ok = if (eng.offline_frame) eng.has_frame else eng.takeScreenshot();
        th.last_shot_ms = now;
        try out.print("{{\"ok\":{},\"w\":{},\"h\":{}}}", .{ if (ok) @as(u32, 1) else 0, eng.w, eng.h });
        return;
    }
    if (std.mem.eql(u8, op, "load_frame")) {
        const ok = eng.loadFrameFile(getStr(obj, "path", ""));
        try out.print("{{\"ok\":{},\"w\":{},\"h\":{}}}", .{ @intFromBool(ok), eng.w, eng.h });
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
        try findOneInner(th, obj, out);
        return;
    }
    if (std.mem.eql(u8, op, "click_element")) {
        // Take screenshot if requested (or click_element needs fresh frame when take_screenshot)
        const take_ss = getBool(obj, "take_screenshot", false);
        const max_retries = getI32(obj, "max_retries", 1);
        var found = false;
        var fx: i32 = 0;
        var fy: i32 = 0;
        const loops: i32 = if (take_ss and max_retries > 1) max_retries else 1;
        for (0..@intCast(loops)) |attempt| {
            if (attempt > 0) nlc_sleep_ms(1000);
            var buf: [512]u8 = undefined;
            // Build find_element args by reusing obj with take_screenshot=true on first iter
            var copy_obj = obj;
            copy_obj.put(th.allocator, "take_screenshot", .{ .bool = take_ss or !eng.has_frame }) catch {};
            const fptr = findPosOfTarget(th, copy_obj, &buf);
            if (fptr) |p| {
                found = true;
                fx = p.x;
                fy = p.y;
                break;
            }
        }
        if (!found) {
            try out.writeAll("{\"ok\":true,\"clicked\":false}");
            return;
        }
        const offset = getBool(obj, "offset", true);
        const times = getI32(obj, "times", 1);
        const dx = getI32(obj, "dx", 0);
        const dy = getI32(obj, "dy", 0);
        const action = getStr(obj, "action", "click");
        const interval = getF64(obj, "interval", 0.5);
        if (interval > 0) {
            const wait = @as(i64, @intFromFloat(interval * 1000)) - (@as(i64, @intCast(GetTickCount64())) - eng.last_click_ms);
            if (wait > 0) _ = th.ctx.sleepMs(@intCast(wait));
        }
        eng.mouseClickPos(fx, fy, offset, times, dx, dy, action);
        try out.writeAll("{\"ok\":true,\"clicked\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_click")) {
        const x = getI32(obj, "x", 1);
        const y = getI32(obj, "y", 1);
        const times = getI32(obj, "times", 1);
        const ok = eng.mouseClick(x, y, times);
        try out.print("{{\"ok\":{},\"clicked\":{}}}", .{ @intFromBool(ok), @intFromBool(ok) });
        return;
    }
    if (std.mem.eql(u8, op, "mouse_action_with_pos")) {
        const x = getI32(obj, "x", 1);
        const y = getI32(obj, "y", 1);
        const offset = getBool(obj, "offset", true);
        const action = getStr(obj, "action", "click");
        const times = getI32(obj, "times", 1);
        const dx = getI32(obj, "dx", 0);
        const dy = getI32(obj, "dy", 0);
        const drag_ms = getI32(obj, "drag_ms", 100);
        if (std.mem.eql(u8, action, "drag") and dx != 0) {
            eng.mouseDrag(x, y, drag_ms, dx, dy);
        } else {
            eng.mouseClickPos(x, y, offset, times, dx, dy, action);
        }
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag")) {
        eng.mouseDrag(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "duration_ms", 100), getI32(obj, "dx", 0), getI32(obj, "dy", 0));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag_down")) {
        eng.mouseDragDown(getI32(obj, "x", 0), getI32(obj, "y", 0), getI32(obj, "reverse", 1));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_swipe_for_scroll")) {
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
        eng.mouseClickBlank(getI32(obj, "times", 1));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_to_blank")) {
        eng.mouseToBlank();
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_scroll")) {
        eng.mouseScroll(getI32(obj, "direction", -3));
        try out.writeAll("{\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, op, "mouse_drag_link")) {
        if (obj.get("points")) |pv| {
            if (pv == .array) {
                var flat: [128]i32 = undefined;
                var n: usize = 0;
                for (pv.array.items) |item| {
                    if (item == .array and item.array.items.len >= 2 and n + 1 < flat.len) {
                        flat[n] = switch (item.array.items[0]) {
                            .integer => |v| @intCast(v),
                            else => 0,
                        };
                        flat[n + 1] = switch (item.array.items[1]) {
                            .integer => |v| @intCast(v),
                            else => 0,
                        };
                        n += 2;
                    } else if (item == .integer and n < flat.len) {
                        flat[n] = @intCast(item.integer);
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
        const k = getStr(obj, "key", "enter");
        const ok = eng.keyPress(k);
        try out.print("{{\"ok\":{},\"pressed\":{}}}", .{ @intFromBool(ok), @intFromBool(ok) });
        return;
    }
    if (std.mem.eql(u8, op, "input_text")) {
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
        try findTextInner(th, obj, out);
        return;
    }
    if (std.mem.eql(u8, op, "find_language_text")) {
        const crop = parseCrop(obj.get("my_crop"));
        const all_text = getBool(obj, "all_text", false);
        _ = eng.takeScreenshot();
        const lines = eng.ocrLines(crop, th.allocator);
        defer eng.freeOcrLines(lines, th.allocator);

        const cur_lang = eng.lang;
        var try_zh = true;
        var try_en = true;
        if (cur_lang == .zh_cn) {
            try_en = false;
        } else if (cur_lang == .en) {
            try_zh = false;
        }

        if (try_zh) {
            const r = try matchOcrTargetWrite(eng, lines, obj.get("zh"), all_text, out, th.allocator, "zh_cn");
            if (r) return;
        }
        if (try_en) {
            const r = try matchOcrTargetWrite(eng, lines, obj.get("en"), all_text, out, th.allocator, "en");
            if (r) return;
        }
        try out.writeAll("{\"ok\":true,\"found\":false}");
        return;
    }
    if (std.mem.eql(u8, op, "get_text_from_screenshot")) {
        const crop = parseCrop(obj.get("my_crop"));
        if (!eng.has_frame) _ = eng.takeScreenshot();
        const lines = eng.ocrLines(crop, th.allocator);
        defer eng.freeOcrLines(lines, th.allocator);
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
        if (!eng.has_frame) _ = eng.takeScreenshot();
        const roi = parseCrop(obj.get("roi")) orelse [4]i32{ 0, 0, 2560, 1440 };
        const min_area = getF64(obj, "min_area", 500);
        const min_dist = getF64(obj, "min_dist", 80);
        var pos: [64]aalc_mod.Pos = undefined;
        const n = eng.findRedDotRegions(roi, min_area, min_dist, &pos);
        try out.writeAll("{\"ok\":true,\"items\":[");
        for (0..n) |i| {
            if (i > 0) try out.writeByte(',');
            try writePoint(out, pos[i].x, pos[i].y);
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
        var rgb: [3]i32 = .{ 0, 0, 0 };
        if (obj.get("color")) |cv| {
            if (cv == .array and cv.array.items.len >= 3) {
                for (0..3) |i| {
                    rgb[i] = switch (cv.array.items[i]) {
                        .integer => |v| @intCast(v),
                        else => 0,
                    };
                }
            }
        }
        var centers: [64]i32 = undefined;
        const cnt = eng.findSkill3Centers(crop, rgb[0], rgb[1], rgb[2], &centers);
        try out.writeAll("{\"ok\":true,\"centers\":[");
        for (0..cnt) |i| {
            if (i > 0) try out.writeByte(',');
            try writePoint(out, centers[i * 2], centers[i * 2 + 1]);
        }
        try out.writeAll("]}");
        return;
    }
    if (std.mem.eql(u8, op, "get_theme")) {
        const s = switch (eng.theme orelse .default) {
            .dark => "dark",
            .default => "default",
        };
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
        try out.print("{{\"ok\":{},\"saved\":{}}}", .{ @intFromBool(ok), @intFromBool(ok) });
        return;
    }
    if (std.mem.eql(u8, op, "launch")) {
        const ok = eng.launch(getStr(obj, "url", ""));
        try out.print("{{\"ok\":{},\"launched\":{}}}", .{ @intFromBool(ok), @intFromBool(ok) });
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

fn matchOcrTargetWrite(eng: *aalc_mod.Engine, lines: []const aalc_mod.Engine.OcrLine, target_opt: ?std.json.Value, all_text: bool, out: *std.Io.Writer, allocator: std.mem.Allocator, set_lang: []const u8) !bool {
    const tv = target_opt orelse return false;
    const wm = try writeKeyArray(a2(allocator), tv);
    defer {
        for (wm.keys) |k| allocator.free(k);
        allocator.free(wm.keys);
        allocator.free(wm.weights);
    }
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
                try out.print("{{\"ok\":true,\"found\":true,\"text_match\":true,\"key\":", .{});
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
        try out.writeAll("{\"ok\":true,\"found\":true,\"all_true\":true,\"pos\":[1,1]}");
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
            try out.writeAll("{\"ok\":true,\"found\":true,\"pos\":");
            try writePoint(out, p.x, p.y);
            try out.print(",\"x\":{},\"y\":{}}}", .{ p.x, p.y });
            return true;
        }
    }
    return false;
}

fn findPosOfTarget(th: *TaskHost, obj: std.json.ObjectMap, buf: *[512]u8) ?struct { x: i32, y: i32 } {
    _ = buf;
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
    // For text or multi click, do single-shot text match
    if (std.mem.eql(u8, ft, "text") and target == .string) {
        const lines = eng.ocrLines(crop, th.allocator);
        defer eng.freeOcrLines(lines, th.allocator);
        if (aalc_mod.Engine.findInOcrLines(lines, target.string)) |p| return .{ .x = p.x, .y = p.y };
    }
    if (std.mem.eql(u8, ft, "text") and target == .object) {
        const lines = eng.ocrLines(crop, th.allocator);
        defer eng.freeOcrLines(lines, th.allocator);
        const wm = writeKeyArray(a2(th.allocator), target) catch return null;
        defer {
            for (wm.keys) |k| th.allocator.free(k);
            th.allocator.free(wm.keys);
            th.allocator.free(wm.weights);
        }
        for (wm.keys) |key| {
            if (aalc_mod.Engine.findInOcrLines(lines, key)) |p| return .{ .x = p.x, .y = p.y };
        }
    }
    if (std.mem.eql(u8, ft, "text") and target == .array) {
        const lines = eng.ocrLines(crop, th.allocator);
        defer eng.freeOcrLines(lines, th.allocator);
        for (target.array.items) |it| {
            if (it == .string) {
                if (aalc_mod.Engine.findInOcrLines(lines, it.string)) |p| return .{ .x = p.x, .y = p.y };
            }
        }
    }
    if (std.mem.eql(u8, ft, "image_with_multiple_targets") and target == .string) {
        const r = eng.findImage(target.string, .{ .threshold = threshold, .model = model, .my_crop = crop }, true, getF64(obj, "min_dist", 10));
        if (r.count > 0) {
            // Click the first found position.
            return .{ .x = r.positions[0].x, .y = r.positions[0].y };
        }
    }
    return null;
}

fn identifyNodesOp(th: *TaskHost, obj: std.json.ObjectMap, out: *std.Io.Writer) !void {
    const eng = th.engine;
    if (!eng.has_frame) _ = eng.takeScreenshot();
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
    const n = det.detect(eng.rgba, eng.w, eng.h, bus_x, &nodes);
    try out.writeAll("{\"ok\":true,\"nodes\":[");
    for (0..n) |i| {
        if (i > 0) try out.writeByte(',');
        try out.writeByte('[');
        try writeStr(out, nodes[i].class_name);
        try out.print(",[{},{}]]", .{ nodes[i].cx, nodes[i].cy });
    }
    try out.writeAll("]}");
}

