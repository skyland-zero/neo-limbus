//! In-session Windows device for Limbus Company (Steam PC).
//!
//! Implements framework `device.Device` over the child session's own window:
//! screenshots via WGC / PrintWindow / BitBlt (BGRA -> RGBA), mouse events
//! via foreground SendInput, and keyboard/text events via PostMessage. Runs
//! inside the child session so no cross-session screen capture is needed.

const std = @import("std");
const dev_mod = @import("neo_automation").device;
const vision = @import("neo_automation").vision;

const exe_name: [*:0]const u8 = "LimbusCompany.exe";

extern fn wni_find_game_window(exe_utf8: [*:0]const u8, hwnd_out: *?*anyopaque) c_int;
extern fn wni_client_size(hwnd: ?*anyopaque, w_out: *c_int, h_out: *c_int) c_int;
extern fn wni_ensure_not_minimized(hwnd: ?*anyopaque) c_int;
extern fn wni_capture_client_rgba(hwnd: ?*anyopaque, dst_rgba: [*]u8, w_out: *c_int, h_out: *c_int) c_int;
extern fn wni_tap(hwnd: ?*anyopaque, x: c_int, y: c_int, times: c_int) c_int;
extern fn wni_down(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
extern fn wni_move(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
extern fn wni_up(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
extern fn wni_drag(hwnd: ?*anyopaque, x0: c_int, y0: c_int, x1: c_int, y1: c_int, duration_ms: c_int, hold_ms: c_int) c_int;
extern fn wni_key_press(hwnd: ?*anyopaque, vk: c_int, hold_ms: c_int) c_int;
extern fn wni_text(hwnd: ?*anyopaque, s: [*:0]const u8) c_int;

pub const SessionDevice = struct {
    target_exe: [*:0]const u8 = exe_name,

    pub fn asDevice(self: *SessionDevice) dev_mod.Device {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn hwnd(self: *SessionDevice) ?*anyopaque {
        var h: ?*anyopaque = null;
        if (wni_find_game_window(self.target_exe, &h) == 0) return null;
        return h;
    }

    fn screenshotImpl(ptr: *anyopaque, allocator: std.mem.Allocator) dev_mod.CallError!vision.RgbaImage {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        _ = wni_ensure_not_minimized(h);
        var w: c_int = 0;
        var hgt: c_int = 0;
        if (wni_client_size(h, &w, &hgt) == 0 or w <= 0 or hgt <= 0) return error.BadFrame;
        const area: usize = @intCast(@as(usize, @intCast(w)) * @as(usize, @intCast(hgt)));
        const pix = allocator.alloc(u8, area * 4) catch return error.OutOfMemory;
        errdefer allocator.free(pix);
        if (wni_capture_client_rgba(h, pix.ptr, &w, &hgt) == 0) return error.DeviceUnavailable;
        return .{ .width = @intCast(w), .height = @intCast(hgt), .pix = pix };
    }

    fn screenshotIntoImpl(ptr: *anyopaque, allocator: std.mem.Allocator, dst: *vision.RgbaImage) dev_mod.CallError!void {
        const img = try screenshotImpl(ptr, allocator);
        if (dst.pix.len == img.pix.len) {
            dst.width = img.width;
            dst.height = img.height;
            @memcpy(dst.pix, img.pix);
            allocator.free(img.pix);
            return;
        }
        allocator.free(dst.pix);
        dst.* = img;
    }

    fn normToClient(h_win: ?*anyopaque, x: f64, y: f64) struct { x: i32, y: i32 } {
        var w: c_int = 1920;
        var h: c_int = 1080;
        _ = wni_client_size(h_win, &w, &h);
        const cx = @max(0.0, @min(1.0, x)) * @as(f64, @floatFromInt(w));
        const cy = @max(0.0, @min(1.0, y)) * @as(f64, @floatFromInt(h));
        return .{ .x = @intFromFloat(cx), .y = @intFromFloat(cy) };
    }

    fn tapImpl(ptr: *anyopaque, x: f64, y: f64) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        const p = normToClient(h, x, y);
        if (wni_tap(h, p.x, p.y, 1) == 0) return error.DeviceUnavailable;
    }

    fn swipeImpl(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, ms: i32) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        const p0 = normToClient(h, x1, y1);
        const p1 = normToClient(h, x2, y2);
        if (wni_drag(h, p0.x, p0.y, p1.x, p1.y, @intCast(@max(0, ms)), 0) == 0) return error.DeviceUnavailable;
    }

    fn swipeHoldImpl(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, ms: i32, hold_ms: i32) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        const p0 = normToClient(h, x1, y1);
        const p1 = normToClient(h, x2, y2);
        _ = wni_drag(h, p0.x, p0.y, p1.x, p1.y, @intCast(@max(0, ms)), @intCast(@max(0, hold_ms)));
    }

    fn downImpl(ptr: *anyopaque, x: f64, y: f64) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        const p = normToClient(h, x, y);
        if (wni_down(h, p.x, p.y) == 0) return error.DeviceUnavailable;
    }

    fn moveImpl(ptr: *anyopaque, x: f64, y: f64) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        const p = normToClient(h, x, y);
        _ = wni_move(h, p.x, p.y);
    }

    fn upImpl(ptr: *anyopaque) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        _ = wni_up(h, 0, 0);
    }

    fn keyImpl(ptr: *anyopaque, keycode: i32) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        // Android keycodes used by framework constants; map to Windows VK.
        const vk: i32 = switch (keycode) {
            4 => 0x1B, // back -> ESC
            3 => 0x1B, // home -> ESC
            66 => 0x0D, // enter
            111 => 0x1B, // escape
            67 => 0x08, // backspace
            else => if (keycode >= 29 and keycode <= 54) (keycode - 29) + 'A' else keycode,
        };
        if (wni_key_press(h, vk, 30) == 0) return error.DeviceUnavailable;
    }

    fn textImpl(ptr: *anyopaque, s: []const u8) dev_mod.CallError!void {
        const self: *SessionDevice = @ptrCast(@alignCast(ptr));
        const h = self.hwnd() orelse return error.DeviceUnavailable;
        const alloc = std.heap.page_allocator;
        const z = alloc.dupeSentinel(u8, s, 0) catch return error.OutOfMemory;
        defer alloc.free(z);
        _ = wni_text(h, z.ptr);
    }

    fn launchImpl(_: *anyopaque, pkg: []const u8) dev_mod.CallError!void {
        _ = pkg;
        return;
    }

    fn stopImpl(_: *anyopaque, pkg: []const u8) dev_mod.CallError!void {
        _ = pkg;
    }

    const vtable: dev_mod.VTable = .{
        .screenshot = screenshotImpl,
        .screenshot_into = screenshotIntoImpl,
        .tap = tapImpl,
        .swipe = swipeImpl,
        .swipe_hold = swipeHoldImpl,
        .drag_hold = swipeHoldImpl,
        .touch_down = downImpl,
        .touch_move = moveImpl,
        .touch_up = upImpl,
        .key = keyImpl,
        .text = textImpl,
        .launch_app = launchImpl,
        .stop_app = stopImpl,
    };
};

// Expose direct Win32 input helpers for the Limbus Lua `Auto` host.
pub const raw = struct {
    pub const findGameWindow = wni_find_game_window;
    pub const clientSize = wni_client_size;
    pub const tap = wni_tap;
    pub const down = wni_down;
    pub const move = wni_move;
    pub const up = wni_up;
    pub const drag = wni_drag;
    pub const keyPress = wni_key_press;
};
