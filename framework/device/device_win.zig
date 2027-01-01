//! Generic in-session Windows desktop window device.
//!
//! Implements `framework.device.Device` for any Windows GUI/game process:
//! - Window discovery by executable name, with optional class/title fallback hints.
//! - Screenshots via WGC -> PrintWindow(3) -> foreground BitBlt (BGRA -> RGBA).
//! - Independent mouse and keyboard backends (`SendInput` or `PostMessage`)
//!   configured per game via `InputPolicy`.

const std = @import("std");
const dev_mod = @import("device.zig");
const vision = @import("../vision/vision.zig");
const win32 = @import("../platform/win32.zig");
const humanizer_mod = @import("../input/humanizer.zig");

pub const supported = win32.supported;
pub const InputBackend = win32.InputBackend;
pub const InputPolicy = win32.InputPolicy;

pub const WinDevice = struct {
    target_exe: [*:0]const u8,
    window_class_hint: ?[*:0]const u8 = null,
    window_title_hint: ?[*:0]const u8 = null,
    input_policy: InputPolicy = .{},
    cached_hwnd: ?*anyopaque = null,
    humanizer: ?*humanizer_mod.SharedHumanizer = null,

    pub fn applyInputPolicy(self: *const WinDevice) void {
        if (!supported) return;
        win32.applyInputPolicy(self.input_policy);
    }

    pub fn asDevice(self: *WinDevice) dev_mod.Device {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    pub fn findWindow(self: *WinDevice) ?*anyopaque {
        if (!supported) return null;
        if (self.cached_hwnd) |ch| {
            if (win32.wni_is_window(ch) != 0) return ch;
            self.cached_hwnd = null;
        }
        var h: ?*anyopaque = null;
        if (win32.wni_find_window(self.target_exe, self.window_class_hint, self.window_title_hint, &h) == 0) return null;
        self.cached_hwnd = h;
        return h;
    }

    fn captureIntoBufEx(self: *WinDevice, allocator: std.mem.Allocator, dst: *vision.RgbaImage, seq_ptr: ?*u64) dev_mod.CallError!dev_mod.ScreenshotStatus {
        if (!supported) return error.NotImplemented;
        const h = self.findWindow() orelse {
            if (seq_ptr) |sp| sp.* = 0;
            return error.DeviceUnavailable;
        };
        _ = win32.wni_ensure_not_minimized(h);
        var w: c_int = 0;
        var hgt: c_int = 0;
        if (win32.wni_client_size(h, &w, &hgt) == 0 or w <= 0 or hgt <= 0) {
            self.cached_hwnd = null;
            if (seq_ptr) |sp| sp.* = 0;
            return error.BadFrame;
        }
        const need: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(hgt)) * 4;
        if (dst.pix.len != need) {
            const new_pix = allocator.alloc(u8, need) catch return error.OutOfMemory;
            if (dst.pix.len > 0) allocator.free(dst.pix);
            dst.pix = new_pix;
        }
        var out_w: c_int = w;
        var out_h: c_int = hgt;
        var new_seq: u64 = 0;
        const known_seq: u64 = if (seq_ptr) |sp| sp.* else 0;
        const rc = win32.wni_capture_client_rgba_ex(h, dst.pix.ptr, dst.pix.len, known_seq, &out_w, &out_h, &new_seq);
        if (rc == 2) {
            if (seq_ptr) |sp| {
                if (new_seq != 0) sp.* = new_seq;
            }
            return .unchanged;
        }
        if (rc != 1) {
            self.cached_hwnd = null;
            if (seq_ptr) |sp| sp.* = 0;
            return error.DeviceUnavailable;
        }
        dst.width = @intCast(out_w);
        dst.height = @intCast(out_h);
        if (seq_ptr) |sp| sp.* = new_seq;
        return .updated;
    }

    fn captureIntoBuf(self: *WinDevice, allocator: std.mem.Allocator, dst: *vision.RgbaImage) dev_mod.CallError!void {
        _ = try self.captureIntoBufEx(allocator, dst, null);
    }

    fn screenshotImpl(ptr: *anyopaque, allocator: std.mem.Allocator) dev_mod.CallError!vision.RgbaImage {
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        var img: vision.RgbaImage = .{ .width = 0, .height = 0, .pix = &.{} };
        errdefer if (img.pix.len > 0) allocator.free(img.pix);
        try self.captureIntoBuf(allocator, &img);
        return img;
    }

    fn screenshotIntoImpl(ptr: *anyopaque, allocator: std.mem.Allocator, dst: *vision.RgbaImage) dev_mod.CallError!void {
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        return self.captureIntoBuf(allocator, dst);
    }

    fn screenshotIfNewerImpl(ptr: *anyopaque, allocator: std.mem.Allocator, dst: *vision.RgbaImage, seq_ptr: *u64) dev_mod.CallError!dev_mod.ScreenshotStatus {
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        return self.captureIntoBufEx(allocator, dst, seq_ptr);
    }

    fn normToClient(h_win: ?*anyopaque, x: f64, y: f64) struct { x: i32, y: i32 } {
        var w: c_int = 1920;
        var h: c_int = 1080;
        _ = win32.wni_client_size(h_win, &w, &h);
        const cx = @max(0.0, @min(1.0, x)) * @as(f64, @floatFromInt(w));
        const cy = @max(0.0, @min(1.0, y)) * @as(f64, @floatFromInt(h));
        return .{ .x = @intFromFloat(cx), .y = @intFromFloat(cy) };
    }

    fn clientSizeOrDefault(h_win: ?*anyopaque) struct { w: i32, h: i32 } {
        var w: c_int = 1920;
        var h: c_int = 1080;
        _ = win32.wni_client_size(h_win, &w, &h);
        if (w <= 0) w = 1920;
        if (h <= 0) h = 1080;
        return .{ .w = w, .h = h };
    }

    fn execWinMove(h: ?*anyopaque, hum: *humanizer_mod.SharedHumanizer, to_x: i32, to_y: i32, target_w: f64, win_w: i32, win_h: i32, left_down: bool) void {
        var cur_x: c_int = 0;
        var cur_y: c_int = 0;
        const in_client = win32.wni_get_cursor_client(h, &cur_x, &cur_y) != 0;
        const start = if (in_client) blk: {
            hum.syncCursor(cur_x, cur_y);
            break :blk humanizer_mod.Point{ .x = cur_x, .y = cur_y };
        } else if (hum.lastCursor()) |lc| lc else blk: {
            const p = hum.pickBlankPoint(win_w, win_h, @as(f64, @floatFromInt(win_h)) / 1080.0);
            break :blk p;
        };
        const plan = hum.planMove(start.x, start.y, to_x, to_y, target_w, win_w, win_h);
        const ld: c_int = if (left_down) 1 else 0;
        for (plan.slice()) |s| {
            _ = win32.wni_mouse_move_raw(h, s.x, s.y, ld);
            win32.wni_sleep_us(s.dt_us);
        }
        hum.recordCursor(to_x, to_y);
    }

    fn tapImpl(ptr: *anyopaque, x: f64, y: f64) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        const p = normToClient(h, x, y);
        if (self.humanizer) |hum| {
            if (hum.isEnabled()) {
                const sz = clientSizeOrDefault(h);
                const sc = @as(f64, @floatFromInt(sz.h)) / 1080.0;
                const tgt = hum.sampleTargetPoint(p.x, p.y, 0, 0, sc, true, sz.w, sz.h);
                if (win32.wni_activate_window(h) == 0) return error.DeviceUnavailable;
                const pause = hum.maybeMicroPauseUs();
                if (pause > 0) win32.wni_sleep_us(pause);
                execWinMove(h, hum, tgt.x, tgt.y, 64.0 * sc, sz.w, sz.h, false);
                const cp = hum.planClick(false, 1, sc, tgt.x, tgt.y, 0, 0, sz.w, sz.h);
                for (cp.slice()) |a| {
                    if (a.pre_us > 0) win32.wni_sleep_us(a.pre_us);
                    if (win32.wni_mouse_down_raw(h, a.down_x, a.down_y) == 0) return error.DeviceUnavailable;
                    win32.wni_sleep_us(a.hold_us);
                    if (a.up_x != a.down_x or a.up_y != a.down_y) {
                        _ = win32.wni_mouse_move_raw(h, a.up_x, a.up_y, 1);
                        win32.wni_sleep_us(10_000);
                    }
                    _ = win32.wni_mouse_up_raw(h, a.up_x, a.up_y);
                    hum.recordCursor(a.up_x, a.up_y);
                }
                return;
            }
        }
        if (win32.wni_tap(h, p.x, p.y, 1) == 0) return error.DeviceUnavailable;
    }

    fn execWinSwipe(h: ?*anyopaque, hum: *humanizer_mod.SharedHumanizer, x0: i32, y0: i32, x1: i32, y1: i32, ms: i32, pre_hold_override_ms: i32, end_hold_ms: i32) dev_mod.CallError!void {
        const sz = clientSizeOrDefault(h);
        const sc = @as(f64, @floatFromInt(sz.h)) / 1080.0;
        const plan = hum.planSwipe(x0, y0, x1, y1, .drag_map, ms, end_hold_ms, sc, sz.w, sz.h);
        if (win32.wni_activate_window(h) == 0) return error.DeviceUnavailable;
        execWinMove(h, hum, plan.start_x, plan.start_y, 56.0 * sc, sz.w, sz.h, false);
        if (win32.wni_mouse_down_raw(h, plan.start_x, plan.start_y) == 0) return error.DeviceUnavailable;
        var last_x = plan.start_x;
        var last_y = plan.start_y;
        defer {
            _ = win32.wni_mouse_up_raw(h, last_x, last_y);
            hum.recordCursor(last_x, last_y);
        }
        if (pre_hold_override_ms > 0) {
            win32.wni_sleep_us(@as(i64, pre_hold_override_ms) * 1000);
        } else if (plan.pre_hold_us > 0) {
            win32.wni_sleep_us(plan.pre_hold_us);
        }
        for (plan.steps.slice()) |s| {
            _ = win32.wni_mouse_move_raw(h, s.x, s.y, 1);
            last_x = s.x;
            last_y = s.y;
            win32.wni_sleep_us(s.dt_us);
        }
        if (plan.end_hold_us > 0) win32.wni_sleep_us(plan.end_hold_us);
    }

    fn swipeImpl(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, ms: i32) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        const p0 = normToClient(h, x1, y1);
        const p1 = normToClient(h, x2, y2);
        if (self.humanizer) |hum| {
            if (hum.isEnabled()) {
                return execWinSwipe(h, hum, p0.x, p0.y, p1.x, p1.y, @max(0, ms), 0, 0);
            }
        }
        if (win32.wni_drag(h, p0.x, p0.y, p1.x, p1.y, @intCast(@max(0, ms)), 0) == 0) return error.DeviceUnavailable;
    }

    fn swipeHoldImpl(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, ms: i32, hold_ms: i32) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        const p0 = normToClient(h, x1, y1);
        const p1 = normToClient(h, x2, y2);
        if (self.humanizer) |hum| {
            if (hum.isEnabled()) {
                return execWinSwipe(h, hum, p0.x, p0.y, p1.x, p1.y, @max(0, ms), 0, @max(0, hold_ms));
            }
        }
        _ = win32.wni_drag(h, p0.x, p0.y, p1.x, p1.y, @intCast(@max(0, ms)), @intCast(@max(0, hold_ms)));
    }

    fn dragHoldImpl(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, hold_ms: i32, ms: i32) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        const p0 = normToClient(h, x1, y1);
        const p1 = normToClient(h, x2, y2);
        if (self.humanizer) |hum| {
            if (hum.isEnabled()) {
                return execWinSwipe(h, hum, p0.x, p0.y, p1.x, p1.y, @max(0, ms), @max(0, hold_ms), 0);
            }
        }
        _ = win32.wni_drag(h, p0.x, p0.y, p1.x, p1.y, @intCast(@max(0, ms)), @intCast(@max(0, hold_ms)));
    }

    fn downImpl(ptr: *anyopaque, x: f64, y: f64) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        const p = normToClient(h, x, y);
        if (win32.wni_down(h, p.x, p.y) == 0) return error.DeviceUnavailable;
    }

    fn moveImpl(ptr: *anyopaque, x: f64, y: f64) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        const p = normToClient(h, x, y);
        _ = win32.wni_move(h, p.x, p.y);
    }

    fn upImpl(ptr: *anyopaque) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        _ = win32.wni_up(h, 0, 0);
    }

    fn keyImpl(ptr: *anyopaque, keycode: i32) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        // Android keycodes used by framework constants; map to Windows VK.
        const vk: i32 = switch (keycode) {
            4 => 0x1B, // back -> ESC
            3 => 0x1B, // home -> ESC
            66 => 0x0D, // enter
            111 => 0x1B, // escape
            67 => 0x08, // backspace
            else => if (keycode >= 29 and keycode <= 54) (keycode - 29) + 'A' else keycode,
        };
        const hold_ms: c_int = if (self.humanizer) |hum| blk: {
            if (hum.isEnabled()) {
                break :blk @intCast(@max(@as(u32, 20), hum.planKeyHoldUs() / 1000));
            }
            break :blk 30;
        } else 30;
        if (win32.wni_key_press(h, vk, hold_ms) == 0) return error.DeviceUnavailable;
    }

    fn textImpl(ptr: *anyopaque, s: []const u8) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        const h = self.findWindow() orelse return error.DeviceUnavailable;
        const alloc = std.heap.smp_allocator;
        const z = alloc.dupeSentinel(u8, s, 0) catch return error.OutOfMemory;
        defer alloc.free(z);
        _ = win32.wni_text(h, z.ptr);
    }

    fn launchImpl(_: *anyopaque, url_or_path: []const u8) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        if (url_or_path.len == 0) return;
        const alloc = std.heap.smp_allocator;
        const z = alloc.dupeSentinel(u8, url_or_path, 0) catch return error.OutOfMemory;
        defer alloc.free(z);
        if (win32.wni_launch(z.ptr) == 0) return error.DeviceUnavailable;
    }

    fn stopImpl(ptr: *anyopaque, exe: []const u8) dev_mod.CallError!void {
        if (!supported) return error.NotImplemented;
        const self: *WinDevice = @ptrCast(@alignCast(ptr));
        if (exe.len == 0) {
            _ = win32.wni_kill_process(self.target_exe);
            return;
        }
        const alloc = std.heap.smp_allocator;
        const z = alloc.dupeSentinel(u8, exe, 0) catch return error.OutOfMemory;
        defer alloc.free(z);
        _ = win32.wni_kill_process(z.ptr);
    }

    const vtable: dev_mod.VTable = .{
        .screenshot = screenshotImpl,
        .screenshot_into = screenshotIntoImpl,
        .screenshot_if_newer = screenshotIfNewerImpl,
        .tap = tapImpl,
        .swipe = swipeImpl,
        .swipe_hold = swipeHoldImpl,
        .drag_hold = dragHoldImpl,
        .touch_down = downImpl,
        .touch_move = moveImpl,
        .touch_up = upImpl,
        .key = keyImpl,
        .text = textImpl,
        .launch_app = launchImpl,
        .stop_app = stopImpl,
    };
};

pub const raw = struct {
    pub const findWindow = win32.wni_find_window;
    pub const findGameWindow = win32.wni_find_game_window;
    pub const clientSize = win32.wni_client_size;
    pub const captureClientRgba = win32.wni_capture_client_rgba;
    pub const tap = win32.wni_tap;
    pub const down = win32.wni_down;
    pub const move = win32.wni_move;
    pub const up = win32.wni_up;
    pub const drag = win32.wni_drag;
    pub const scroll = win32.wni_scroll;
    pub const keyPress = win32.wni_key_press;
    pub const text = win32.wni_text;
    pub const launch = win32.wni_launch;
    pub const killProcess = win32.wni_kill_process;
    pub const setMouseBackend = win32.setMouseBackend;
    pub const getMouseBackend = win32.getMouseBackend;
    pub const setKeyBackend = win32.setKeyBackend;
    pub const getKeyBackend = win32.getKeyBackend;
    pub const applyInputPolicy = win32.applyInputPolicy;
};
