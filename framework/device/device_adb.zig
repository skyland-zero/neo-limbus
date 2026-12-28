//! ADB 设备实现（D1）。
//!
//! 截图  adb -s <serial> exec-out "screencap | gzip -1"，主机端用标准库
//!       flate 解 gzip，再按「总长 - 4*w*h」定位像素（对头部格式变化不敏感）；
//! 输入  shell input tap/swipe/keyevent/text（坐标 = 归一化值 × 截图实际宽高，
//!       只认截图尺寸，不用 wm size 做换算基准——旧版实测教训）；
//! 启停  monkey LAUNCHER / am force-stop。
//! 超时档位沿用旧版：截图/点击/按键 5s，滑动/文本 10s，启停 15s，枚举 10s。

const std = @import("std");
const device = @import("device.zig");
const vision = @import("../vision/vision.zig");
const env = @import("../env.zig");
const adb_helper = @import("adb_helper.zig");
const stb = @import("../vision/stb.zig");

const flate = std.compress.flate;

pub const timeout_screenshot: i64 = 5;
pub const timeout_tap: i64 = 5;
pub const timeout_swipe: i64 = 10;
pub const timeout_key: i64 = 5;
pub const timeout_text: i64 = 10;
pub const timeout_app: i64 = 15;
pub const timeout_devices: i64 = 10;
pub const timeout_wm_size: i64 = 5;

/// Io.Timeout 的绝对截止时间构造，避免 std.process.run 每次读块重置相对超时。
fn timeoutOf(io: std.Io, secs: i64) std.Io.Timeout {
    const now = std.Io.Timestamp.now(io, .awake);
    return .{ .deadline = .{ .raw = now.addDuration(.fromSeconds(secs)), .clock = .awake } };
}

const max_adb_stdout_bytes: usize = 64 << 20;
const max_adb_stderr_bytes: usize = 1 << 20;
const max_screencap_bytes: usize = 64 << 20;

pub const RawDevice = struct {
    serial: []const u8,
    state: []const u8,
};

pub const AdbDevice = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    adb_path: []const u8,
    serial: []const u8,

    /// 显式 AUTOMATION_ADB_MODE=legacy，或 initNoHelper 的伴生 shell 设备。
    use_legacy: bool = false,
    helper: ?*adb_helper.HelperSession = null,
    /// legacy 路径下 keep_awake 前的 stay_on_while_plugged_in，用于恢复。
    legacy_stay_on: ?[]u8 = null,

    width: std.atomic.Value(i32) = .init(0),
    height: std.atomic.Value(i32) = .init(0),

    last_mu: std.Io.Mutex = .init,
    last_error: []const u8 = "",
    decomp_mu: std.Io.Mutex = .init,
    decomp_buf: std.ArrayList(u8) = .empty,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, adb_path: []const u8, serial: []const u8) !*AdbDevice {
        return initInternal(allocator, io, adb_path, serial, true);
    }

    /// 只使用 adb shell 的伴生设备（例如 MuMu Nemu 的启停/前台包查询）。
    /// 这条连接不属于用户选择的 ADB 入口，不需要启动截图/输入 helper。
    pub fn initNoHelper(allocator: std.mem.Allocator, io: std.Io, adb_path: []const u8, serial: []const u8) !*AdbDevice {
        return initInternal(allocator, io, adb_path, serial, false);
    }

    fn initInternal(
        allocator: std.mem.Allocator,
        io: std.Io,
        adb_path: []const u8,
        serial: []const u8,
        helper_enabled: bool,
    ) !*AdbDevice {
        const adb_copy = try allocator.dupe(u8, adb_path);
        errdefer allocator.free(adb_copy);
        const serial_copy = try allocator.dupe(u8, serial);
        errdefer allocator.free(serial_copy);
        const self = try allocator.create(AdbDevice);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .adb_path = adb_copy,
            .serial = serial_copy,
        };

        if (env.getAlloc(allocator, "AUTOMATION_ADB_MODE")) |mode| {
            defer allocator.free(mode);
            const trimmed = std.mem.trim(u8, mode, " \t\r\n");
            self.use_legacy = std.ascii.eqlIgnoreCase(trimmed, "legacy");
        }
        if (!helper_enabled) self.use_legacy = true;
        if (!self.use_legacy) {
            self.helper = try adb_helper.HelperSession.acquire(io, adb_path, serial);
        }
        return self;
    }

    pub fn deinit(self: *AdbDevice) void {
        const a = self.allocator;
        if (self.helper) |h| {
            h.release();
            self.helper = null;
        }
        a.free(self.adb_path);
        a.free(self.serial);
        if (self.legacy_stay_on) |v| a.free(v);
        if (self.last_error.len > 0) a.free(self.last_error);
        self.decomp_buf.deinit(a);
        a.destroy(self);
    }

    pub fn asDevice(self: *AdbDevice) device.Device {
        return .{ .ptr = self, .vtable = &vtable };
    }

    /// 最近一次失败的人类可读信息（调用方负责 free 返回的副本）。
    pub fn lastErrorDup(self: *AdbDevice, allocator: std.mem.Allocator) ![]u8 {
        self.last_mu.lockUncancelable(self.io);
        defer self.last_mu.unlock(self.io);
        return allocator.dupe(u8, self.last_error);
    }

    fn setLastError(self: *AdbDevice, msg: []const u8) void {
        self.last_mu.lockUncancelable(self.io);
        defer self.last_mu.unlock(self.io);
        if (self.last_error.len > 0) self.allocator.free(self.last_error);
        self.last_error = self.allocator.dupe(u8, msg) catch "";
    }

    const vtable: device.VTable = .{
        .screenshot = screenshotFn,
        .screenshot_into = screenshotIntoFn,
        .tap = tapFn,
        .swipe = swipeFn,
        .swipe_hold = swipeHoldFn,
        .drag_hold = dragHoldFn,
        .touch_down = touchDownFn,
        .touch_move = touchMoveFn,
        .touch_up = touchUpFn,
        .key = keyFn,
        .text = textFn,
        .launch_app = launchAppFn,
        .stop_app = stopAppFn,
        .wake = wakeFn,
        .keep_awake = keepAwakeFn,
        .trim_buffers = trimBuffersFn,
    };

    fn trimBuffersFn(ptr: *anyopaque) void {
        const self = selfOf(ptr);
        self.decomp_mu.lockUncancelable(self.io);
        defer self.decomp_mu.unlock(self.io);
        self.decomp_buf.clearAndFree(self.allocator);
    }

    fn selfOf(ptr: *anyopaque) *AdbDevice {
        return @ptrCast(@alignCast(ptr));
    }

    fn copyHelperError(self: *AdbDevice) void {
        const h = self.helper orelse return;
        const msg = h.lastErrorDup(self.allocator) catch return;
        defer self.allocator.free(msg);
        if (msg.len > 0) {
            self.setLastError(msg);
        } else {
            self.setLastError("ADB helper 操作失败");
        }
    }

    fn decodeJpegInto(self: *AdbDevice, allocator: std.mem.Allocator, jpeg: []const u8, dst: *vision.RgbaImage) device.CallError!void {
        const api = stb.get(self.allocator) orelse {
            self.setLastError("无法加载 automation_stb.dll（JPEG 解码不可用）");
            return error.JpegFailed;
        };
        var w: c_int = 0;
        var h: c_int = 0;
        var comp: c_int = 0;
        const ptr = api.load_from_memory(jpeg.ptr, @intCast(jpeg.len), &w, &h, &comp, 4) orelse {
            self.setLastError("helper JPEG 解码失败");
            return error.BadFrame;
        };
        defer api.image_free(@ptrCast(ptr));
        if (w <= 0 or h <= 0 or w > 8192 or h > 8192) {
            self.setLastError("helper JPEG 尺寸非法");
            return error.BadFrame;
        }
        const wu: usize = @intCast(w);
        const hu: usize = @intCast(h);
        const need = wu * hu * 4;
        if (dst.pix.len != need) {
            if (dst.pix.len > 0) allocator.free(dst.pix);
            dst.pix = &.{};
            dst.width = 0;
            dst.height = 0;
            dst.pix = allocator.alloc(u8, need) catch {
                self.setLastError("解码截图内存不足");
                return error.OutOfMemory;
            };
        }
        @memcpy(dst.pix, ptr[0..need]);
        dst.width = @intCast(w);
        dst.height = @intCast(h);
    }

    /// 跑一条 adb 命令并捕获 stdout/stderr；非零退出把 stderr 记进 last_error。
    /// 返回的 stdout 由调用方 free（失败时内部已释放并置 last_error）。
    fn runCapture(self: *AdbDevice, argv: []const []const u8, timeout_secs: i64) device.CallError![]u8 {
        const res = std.process.run(self.allocator, self.io, .{
            .argv = argv,
            .timeout = timeoutOf(self.io, timeout_secs),
            .stdout_limit = .limited(max_adb_stdout_bytes),
            .stderr_limit = .limited(max_adb_stderr_bytes),
        }) catch |err| {
            switch (err) {
                error.Timeout => {
                    var buf: [96]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "adb 命令超时（{d}s): {s}", .{ timeout_secs, argv[0] }) catch "adb 命令超时";
                    self.setLastError(msg);
                    return error.Timeout;
                },
                error.OutOfMemory => return error.OutOfMemory,
                error.FileNotFound => {
                    self.setLastError("找不到 adb 可执行文件（检查 PATH 或 -adb 参数）");
                    return error.DeviceUnavailable;
                },
                else => {
                    var buf: [128]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "启动 adb 失败: {s}", .{@errorName(err)}) catch "启动 adb 失败";
                    self.setLastError(msg);
                    return error.AdbFailed;
                },
            }
        };
        defer self.allocator.free(res.stderr);
        switch (res.term) {
            .exited => |code| if (code != 0) {
                const trimmed = std.mem.trim(u8, res.stderr, " \t\r\n");
                if (trimmed.len > 0) {
                    self.setLastError(trimmed);
                } else {
                    var buf: [64]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "adb 退出码 {d}（{s}）", .{ code, argv[0] }) catch "adb 命令失败";
                    self.setLastError(msg);
                }
                self.allocator.free(res.stdout);
                return error.AdbFailed;
            },
            else => {
                self.setLastError("adb 被信号终止");
                self.allocator.free(res.stdout);
                return error.AdbFailed;
            },
        }
        return res.stdout;
    }

    fn runCheck(self: *AdbDevice, argv: []const []const u8, timeout_secs: i64) device.CallError!void {
        const out = try self.runCapture(argv, timeout_secs);
        self.allocator.free(out);
    }

    /// 像素尺寸：优先用截图实际尺寸缓存，从未截过图时才查 wm size 兜底。
    fn sizePx(self: *AdbDevice) device.CallError!struct { w: i32, h: i32 } {
        const w0 = self.width.load(.monotonic);
        const h0 = self.height.load(.monotonic);
        if (w0 > 0 and h0 > 0) return .{ .w = w0, .h = h0 };

        const argv = [_][]const u8{ self.adb_path, "-s", self.serial, "shell", "wm", "size" };
        const out = try self.runCapture(&argv, timeout_wm_size);
        defer self.allocator.free(out);
        const parsed = parseWmSize(out) orelse {
            self.setLastError("无法解析 wm size 输出");
            return error.DeviceUnavailable;
        };
        self.width.store(parsed[0], .monotonic);
        self.height.store(parsed[1], .monotonic);
        return .{ .w = parsed[0], .h = parsed[1] };
    }

    fn storeSize(self: *AdbDevice, w: u32, h: u32) void {
        self.width.store(@intCast(w), .monotonic);
        self.height.store(@intCast(h), .monotonic);
    }

    fn decompressIntoBuf(self: *AdbDevice, gz: []const u8) device.CallError!ScreencapSlice {
        self.decomp_buf.clearRetainingCapacity();
        const w0 = self.width.load(.monotonic);
        const h0 = self.height.load(.monotonic);
        const cap_hint: usize = if (w0 > 0 and h0 > 0)
            @as(usize, @intCast(w0)) * @as(usize, @intCast(h0)) * 4 + 16
        else
            @max(@as(usize, 4096), gz.len * 4);
        self.decomp_buf.ensureTotalCapacity(self.allocator, @min(cap_hint, max_screencap_bytes)) catch return error.OutOfMemory;
        var aw: std.Io.Writer.Allocating = .fromArrayList(self.allocator, &self.decomp_buf);
        defer self.decomp_buf = aw.toArrayList();

        var reader = std.Io.Reader.fixed(gz);
        var window: [flate.max_window_len]u8 = undefined;
        var decomp = flate.Decompress.init(&reader, .gzip, &window);
        // 注意：带 window 的 Decompress 必须走 stream/streamRemaining；
        // 直接 readVec 会返回 0（数据缓存在 Decompress 内部）。
        var total: usize = 0;
        while (true) {
            if (total > max_screencap_bytes) return error.BadFrame;
            const remaining = max_screencap_bytes - total;
            if (remaining == 0) return error.BadFrame;
            const n = decomp.reader.stream(&aw.writer, .limited(remaining)) catch |err| switch (err) {
                error.EndOfStream => break,
                error.WriteFailed => return error.OutOfMemory,
                else => return error.BadFrame,
            };
            total += n;
        }
        return parseScreencapSlice(aw.written());
    }

    fn setFrameDecodeError(self: *AdbDevice, err: device.CallError) device.CallError {
        switch (err) {
            error.BadFrame => self.setLastError("截图解码失败（gzip 或帧头损坏）"),
            error.OutOfMemory => self.setLastError("解码截图内存不足"),
            else => {},
        }
        return err;
    }

    fn screenshotFn(ptr: *anyopaque, allocator: std.mem.Allocator) device.CallError!vision.RgbaImage {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            const cap = h.capture(allocator, @intCast(timeout_screenshot)) catch |err| {
                self.copyHelperError();
                return err;
            };
            defer allocator.free(cap.jpeg);
            var img = vision.RgbaImage{ .width = 0, .height = 0, .pix = &.{} };
            self.decodeJpegInto(allocator, cap.jpeg, &img) catch |err| {
                if (img.pix.len > 0) allocator.free(img.pix);
                return err;
            };
            self.storeSize(img.width, img.height);
            return img;
        }

        const argv = [_][]const u8{ self.adb_path, "-s", self.serial, "exec-out", "screencap | gzip -1" };
        const gz = try self.runCapture(&argv, timeout_screenshot);
        defer self.allocator.free(gz);

        self.decomp_mu.lockUncancelable(self.io);
        defer self.decomp_mu.unlock(self.io);
        const info = self.decompressIntoBuf(gz) catch |err| return self.setFrameDecodeError(err);
        const pix = allocator.dupe(u8, self.decomp_buf.items[info.off..][0..info.pix_len]) catch {
            return self.setFrameDecodeError(error.OutOfMemory);
        };
        self.storeSize(info.w, info.h);
        return .{ .width = info.w, .height = info.h, .pix = pix };
    }

    fn screenshotIntoFn(ptr: *anyopaque, allocator: std.mem.Allocator, dst: *vision.RgbaImage) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            const cap = h.capture(allocator, @intCast(timeout_screenshot)) catch |err| {
                self.copyHelperError();
                return err;
            };
            defer allocator.free(cap.jpeg);
            try self.decodeJpegInto(allocator, cap.jpeg, dst);
            self.storeSize(dst.width, dst.height);
            return;
        }

        const argv = [_][]const u8{ self.adb_path, "-s", self.serial, "exec-out", "screencap | gzip -1" };
        const gz = try self.runCapture(&argv, timeout_screenshot);
        defer self.allocator.free(gz);

        self.decomp_mu.lockUncancelable(self.io);
        defer self.decomp_mu.unlock(self.io);
        const info = self.decompressIntoBuf(gz) catch |err| return self.setFrameDecodeError(err);
        if (dst.pix.len != info.pix_len) {
            if (dst.pix.len > 0) allocator.free(dst.pix);
            dst.pix = &.{};
            dst.width = 0;
            dst.height = 0;
            dst.pix = allocator.alloc(u8, info.pix_len) catch return self.setFrameDecodeError(error.OutOfMemory);
        }
        @memcpy(dst.pix, self.decomp_buf.items[info.off..][0..info.pix_len]);
        dst.width = info.w;
        dst.height = info.h;
        self.storeSize(info.w, info.h);
    }

    fn tapFn(ptr: *anyopaque, x: f64, y: f64) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.tap(@floatCast(x), @floatCast(y)) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        const size = try self.sizePx();
        var px_buf: [24]u8 = undefined;
        var y_buf: [24]u8 = undefined;
        const px = std.fmt.bufPrint(&px_buf, "{d}", .{normToPx(x, size.w)}) catch unreachable;
        const ys = std.fmt.bufPrint(&y_buf, "{d}", .{normToPx(y, size.h)}) catch unreachable;
        try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "input", "tap", px, ys }, timeout_tap);
    }

    fn swipeFn(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, ms: i32) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.swipe(@floatCast(x1), @floatCast(y1), @floatCast(x2), @floatCast(y2), ms, 0, 0) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        const size = try self.sizePx();
        const dur: i32 = if (ms <= 0) 300 else ms;
        var b1: [24]u8 = undefined;
        var b2: [24]u8 = undefined;
        var b3: [24]u8 = undefined;
        var b4: [24]u8 = undefined;
        var b5: [24]u8 = undefined;
        const argv = [_][]const u8{
            self.adb_path,                                                           "-s",                                                                    self.serial,                                                             "shell",                                                                 "input",                                                "swipe",
            std.fmt.bufPrint(&b1, "{d}", .{normToPx(x1, size.w)}) catch unreachable, std.fmt.bufPrint(&b2, "{d}", .{normToPx(y1, size.h)}) catch unreachable, std.fmt.bufPrint(&b3, "{d}", .{normToPx(x2, size.w)}) catch unreachable, std.fmt.bufPrint(&b4, "{d}", .{normToPx(y2, size.h)}) catch unreachable, std.fmt.bufPrint(&b5, "{d}", .{dur}) catch unreachable,
        };
        try self.runCheck(&argv, timeout_swipe);
    }

    fn swipeHoldFn(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, ms: i32, hold_ms: i32) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.swipe(@floatCast(x1), @floatCast(y1), @floatCast(x2), @floatCast(y2), ms, 0, hold_ms) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        try swipeFn(ptr, x1, y1, x2, y2, ms);
        if (hold_ms > 0) {
            self.io.sleep(std.Io.Duration.fromMilliseconds(@intCast(hold_ms)), .awake) catch return error.Timeout;
        }
    }

    fn dragHoldFn(ptr: *anyopaque, x1: f64, y1: f64, x2: f64, y2: f64, hold_ms: i32, ms: i32) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.swipe(@floatCast(x1), @floatCast(y1), @floatCast(x2), @floatCast(y2), ms, hold_ms, 0) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        if (hold_ms > 0) {
            self.io.sleep(std.Io.Duration.fromMilliseconds(@intCast(hold_ms)), .awake) catch return error.Timeout;
        }
        try swipeFn(ptr, x1, y1, x2, y2, ms);
    }

    fn touchDownFn(ptr: *anyopaque, x: f64, y: f64) device.CallError!void {
        const self = selfOf(ptr);
        const h = self.helper orelse return error.NotImplemented;
        h.touchDown(@floatCast(x), @floatCast(y)) catch |err| {
            self.copyHelperError();
            return err;
        };
    }

    fn touchMoveFn(ptr: *anyopaque, x: f64, y: f64) device.CallError!void {
        const self = selfOf(ptr);
        const h = self.helper orelse return error.NotImplemented;
        h.touchMove(@floatCast(x), @floatCast(y)) catch |err| {
            self.copyHelperError();
            return err;
        };
    }

    fn touchUpFn(ptr: *anyopaque) device.CallError!void {
        const self = selfOf(ptr);
        const h = self.helper orelse return error.NotImplemented;
        h.touchUp() catch |err| {
            self.copyHelperError();
            return err;
        };
    }

    fn keyFn(ptr: *anyopaque, android_key: i32) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.key(android_key) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        var kb: [24]u8 = undefined;
        const ks = std.fmt.bufPrint(&kb, "{d}", .{android_key}) catch unreachable;
        try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "input", "keyevent", ks }, timeout_key);
    }

    fn textFn(ptr: *anyopaque, s: []const u8) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.text(s) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        const escaped = escapeInputText(self.allocator, s) catch return error.OutOfMemory;
        defer self.allocator.free(escaped);
        try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "input", "text", escaped }, timeout_text);
    }

    fn launchAppFn(ptr: *anyopaque, pkg: []const u8) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.launch(pkg) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "monkey", "-p", pkg, "-c", "android.intent.category.LAUNCHER", "1" }, timeout_app);
    }

    fn stopAppFn(ptr: *anyopaque, pkg: []const u8) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.stopApp(pkg) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "am", "force-stop", pkg }, timeout_app);
    }

    fn wakeFn(ptr: *anyopaque) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.wake() catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "input", "keyevent", "224" }, timeout_key);
        self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "wm", "dismiss-keyguard" }, timeout_key) catch {};
    }

    fn keepAwakeFn(ptr: *anyopaque, enable: bool) device.CallError!void {
        const self = selfOf(ptr);
        if (self.helper) |h| {
            h.keepAwake(enable) catch |err| {
                self.copyHelperError();
                return err;
            };
            return;
        }
        if (enable) {
            if (self.legacy_stay_on == null) {
                if (self.shellCapture(&.{ "settings", "get", "global", "stay_on_while_plugged_in" }, timeout_key)) |raw| {
                    defer self.allocator.free(raw);
                    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
                    self.legacy_stay_on = self.allocator.dupe(u8, trimmed) catch null;
                } else |_| {}
            }
            try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "settings", "put", "global", "stay_on_while_plugged_in", "7" }, timeout_key);
            return;
        }
        const previous = self.legacy_stay_on orelse return;
        if (previous.len == 0 or std.mem.eql(u8, previous, "null")) {
            try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "settings", "delete", "global", "stay_on_while_plugged_in" }, timeout_key);
        } else {
            try self.runCheck(&.{ self.adb_path, "-s", self.serial, "shell", "settings", "put", "global", "stay_on_while_plugged_in", previous }, timeout_key);
        }
        self.legacy_stay_on = null;
        self.allocator.free(previous);
    }

    /// Public app control helpers (also used by MuMuDevice fallback).
    pub fn startAppPkg(self: *AdbDevice, pkg: []const u8) device.CallError!void {
        try launchAppFn(self, pkg);
    }

    pub fn stopAppPkg(self: *AdbDevice, pkg: []const u8) device.CallError!void {
        try stopAppFn(self, pkg);
    }

    /// Run an arbitrary `adb shell <args...>` command and return stdout (caller frees).
    pub fn shellCapture(self: *AdbDevice, args: []const []const u8, timeout_secs: i64) device.CallError![]u8 {
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(self.allocator);
        try argv.append(self.allocator, self.adb_path);
        try argv.append(self.allocator, "-s");
        try argv.append(self.allocator, self.serial);
        try argv.append(self.allocator, "shell");
        for (args) |a| try argv.append(self.allocator, a);
        return self.runCapture(argv.items, timeout_secs);
    }

    /// Foreground package from `dumpsys activity activities` (falls back to dumpsys window).
    pub fn foregroundPackage(self: *AdbDevice) device.CallError![]u8 {
        if (self.helper) |h| {
            return h.foregroundPackage(self.allocator, @intCast(timeout_app)) catch |err| {
                self.copyHelperError();
                return err;
            };
        }
        const out = try self.shellCapture(&.{ "dumpsys", "activity", "activities" }, timeout_app);
        defer self.allocator.free(out);
        if (parseForegroundPackage(out)) |pkg| return self.allocator.dupe(u8, pkg) catch error.OutOfMemory;
        const win = self.shellCapture(&.{ "dumpsys", "window" }, timeout_app) catch return self.allocator.dupe(u8, "") catch error.OutOfMemory;
        defer self.allocator.free(win);
        if (parseForegroundPackage(win)) |pkg| return self.allocator.dupe(u8, pkg) catch error.OutOfMemory;
        return self.allocator.dupe(u8, "") catch error.OutOfMemory;
    }
};

fn findPackageInBraceSegment(text: []const u8, from: usize) ?[]const u8 {
    // Scan tokens in `text[from..]` until a closing brace; find a token
    // containing '/' and return the part before '/'.
    var i = from;
    var tok_start = from;
    while (i <= text.len) : (i += 1) {
        const at_end = i == text.len;
        const ch: u8 = if (at_end) 0 else text[i];
        if (at_end or ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n' or ch == '{' or ch == '}') {
            if (i > tok_start) {
                const tok = text[tok_start..i];
                if (std.mem.indexOfScalar(u8, tok, '/')) |slash| {
                    if (slash > 0) return tok[0..slash];
                }
            }
            if (!at_end and ch == '}') return null;
            tok_start = i + 1;
        }
    }
    return null;
}

/// Extract foreground package from Android `dumpsys activity activities` output.
pub fn parseForegroundPackage(activities: []const u8) ?[]const u8 {
    const markers = [_][]const u8{
        "ResumedActivity:",
        "topResumedActivity",
        "mCurrentFocus",
        "mFocusedApp",
    };
    for (markers) |marker| {
        var search: usize = 0;
        while (std.mem.indexOfPos(u8, activities, search, marker)) |mpos| {
            const line_end = std.mem.indexOfScalarPos(u8, activities, mpos, '\n') orelse activities.len;
            const seg_end = line_end;
            const after = mpos + marker.len;
            if (after < seg_end) {
                // Find the opening brace following the marker on this line.
                var scan = after;
                while (scan < seg_end) : (scan += 1) {
                    const ch = activities[scan];
                    if (ch == '{') {
                        if (findPackageInBraceSegment(activities[0..seg_end], scan + 1)) |pkg| {
                            if (pkg.len > 0) return pkg;
                        }
                        break;
                    }
                    if (ch != ' ' and ch != '\t' and ch != '=' and !std.ascii.isAlphanumeric(ch) and ch != '_') break;
                }
            }
            search = mpos + marker.len;
        }
    }
    return null;
}

/// `adb connect <endpoint>`; returns stdout (caller frees). Fails on non-zero exit/timeout.
pub fn connectEndpoint(allocator: std.mem.Allocator, io: std.Io, adb_path: []const u8, endpoint: []const u8) device.CallError![]u8 {
    const res = std.process.run(allocator, io, .{
        .argv = &.{ adb_path, "connect", endpoint },
        .timeout = timeoutOf(io, timeout_app),
    }) catch |err| return switch (err) {
        error.Timeout => error.Timeout,
        error.OutOfMemory => error.OutOfMemory,
        error.FileNotFound => error.DeviceUnavailable,
        else => error.AdbFailed,
    };
    defer allocator.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code != 0) {
            allocator.free(res.stdout);
            return error.AdbFailed;
        },
        else => {
            allocator.free(res.stdout);
            return error.AdbFailed;
        },
    }
    return res.stdout;
}

/// `adb disconnect <endpoint>` (best-effort).
pub fn disconnectEndpoint(allocator: std.mem.Allocator, io: std.Io, adb_path: []const u8, endpoint: []const u8) void {
    const res = std.process.run(allocator, io, .{
        .argv = &.{ adb_path, "disconnect", endpoint },
        .timeout = timeoutOf(io, timeout_devices),
    }) catch return;
    allocator.free(res.stdout);
    allocator.free(res.stderr);
}

/// `adb devices` 枚举（10s 超时）。返回的 slice 与每项字符串归调用方（freeRawDevices 释放）。
pub fn listDevices(allocator: std.mem.Allocator, io: std.Io, adb_path: []const u8) device.CallError![]RawDevice {
    const res = std.process.run(allocator, io, .{
        .argv = &.{ adb_path, "devices" },
        .timeout = timeoutOf(io, timeout_devices),
    }) catch |err| {
        return switch (err) {
            error.Timeout => error.Timeout,
            error.OutOfMemory => error.OutOfMemory,
            error.FileNotFound => error.DeviceUnavailable,
            else => error.AdbFailed,
        };
    };
    defer allocator.free(res.stderr);
    defer allocator.free(res.stdout);
    switch (res.term) {
        .exited => |code| if (code != 0) return error.AdbFailed,
        else => return error.AdbFailed,
    }
    return parseDevices(allocator, res.stdout) catch return error.OutOfMemory;
}

pub fn freeRawDevices(allocator: std.mem.Allocator, list: []RawDevice) void {
    for (list) |d| {
        allocator.free(d.serial);
        allocator.free(d.state);
    }
    allocator.free(list);
}

/// 解析 `adb devices` 输出（含 unauthorized/offline 状态、* 提示行）。
pub fn parseDevices(allocator: std.mem.Allocator, output: []const u8) ![]RawDevice {
    var list: std.ArrayList(RawDevice) = .empty;
    errdefer {
        for (list.items) |d| {
            allocator.free(d.serial);
            allocator.free(d.state);
        }
        list.deinit(allocator);
    }
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "List of devices")) continue;
        if (std.mem.startsWith(u8, line, "*")) continue;
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const serial = fields.next() orelse continue;
        const state = fields.next() orelse continue;
        try list.append(allocator, .{
            .serial = try allocator.dupe(u8, serial),
            .state = try allocator.dupe(u8, state),
        });
    }
    return list.toOwnedSlice(allocator);
}

/// 是否为模拟器序列号（emulator-* / 本机回环端口，经 adb 暴露的模拟器都长这样）。
pub fn isEmulator(serial: []const u8) bool {
    return std.mem.startsWith(u8, serial, "emulator-") or
        std.mem.startsWith(u8, serial, "127.0.0.1:") or
        std.mem.startsWith(u8, serial, "localhost:");
}

/// 解析 `wm size` 输出（"Physical size: 720x1280"），多行时取最后一个冒号后的首个 WxH。
pub fn parseWmSize(output: []const u8) ?[2]i32 {
    const colon = std.mem.lastIndexOfScalar(u8, output, ':') orelse return null;
    var it = std.mem.tokenizeAny(u8, output[colon + 1 ..], " \t\r\n");
    while (it.next()) |tok| {
        const x = std.mem.indexOfScalar(u8, tok, 'x') orelse continue;
        if (x == 0 or x + 1 >= tok.len) continue;
        const w = std.fmt.parseInt(i32, tok[0..x], 10) catch continue;
        const h = std.fmt.parseInt(i32, tok[x + 1 ..], 10) catch continue;
        if (w > 0 and h > 0) return .{ w, h };
    }
    return null;
}

/// adb input text 把空格当分隔符，并经 Android /system/bin/sh 执行：
/// 空格替换为 %s，再整体用 POSIX 单引号包裹转义（避免 & ; | $ ` 等触发 shell 注入）。
pub fn escapeInputText(allocator: std.mem.Allocator, s: []const u8) ![]u8 {
    var aw = std.Io.Writer.Allocating.init(allocator);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeByte('\'');
    for (s) |ch| {
        if (ch == ' ') {
            try w.writeAll("%s");
        } else if (ch == '\'') {
            try w.writeAll("'\\''");
        } else if (ch == '\r' or ch == '\n' or ch == 0) {
            continue;
        } else {
            try w.writeByte(ch);
        }
    }
    try w.writeByte('\'');
    return aw.toOwnedSlice();
}

/// 归一化坐标 → 像素（非有限数/NaN 钳回 0；有效范围 0..dim-1）。
pub fn normToPx(v: f64, dim: i32) i32 {
    if (dim <= 0 or !std.math.isFinite(v)) return 0;
    const clamped = std.math.clamp(v, 0.0, 1.0);
    const max_px: i32 = dim - 1;
    const px: i32 = @intFromFloat(clamped * @as(f64, @floatFromInt(dim)));
    return @min(px, max_px);
}

const ScreencapSlice = struct {
    w: u32,
    h: u32,
    off: usize,
    pix_len: usize,
};

fn parseScreencapSlice(raw: []const u8) device.CallError!ScreencapSlice {
    if (raw.len < 12) return error.BadFrame;
    const w = std.mem.readInt(u32, raw[0..4], .little);
    const h = std.mem.readInt(u32, raw[4..8], .little);
    if (w == 0 or h == 0 or w > 20000 or h > 20000) return error.BadFrame;
    const pix_len: usize = @intCast(@as(u64, w) * h * 4);
    // 必须至少包含 12 字节帧头 + 全部像素，防止截断帧把帧头字节混入首行像素。
    if (pix_len > raw.len - 12) return error.BadFrame;
    return .{ .w = w, .h = h, .off = raw.len - pix_len, .pix_len = pix_len };
}

/// 解 screencap|gzip：gzip 解压后头 12 字节为 w/h/format，
/// 像素从「总长 - 4*w*h」处取（对头部格式变化不敏感，MAA 同款做法）。
pub fn decodeScreencap(allocator: std.mem.Allocator, gz: []const u8) device.CallError!vision.RgbaImage {
    var reader = std.Io.Reader.fixed(gz);
    var window: [flate.max_window_len]u8 = undefined;
    var decomp = flate.Decompress.init(&reader, .gzip, &window);
    const raw = decomp.reader.allocRemaining(allocator, .limited(max_screencap_bytes)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadFrame,
    };

    const info = parseScreencapSlice(raw) catch |err| {
        allocator.free(raw);
        return err;
    };
    if (info.off == 0) return .{ .width = info.w, .height = info.h, .pix = raw };
    std.mem.copyForwards(u8, raw[0..info.pix_len], raw[info.off..][0..info.pix_len]);
    const pix = allocator.realloc(raw, info.pix_len) catch {
        const copy = allocator.dupe(u8, raw[0..info.pix_len]) catch {
            allocator.free(raw);
            return error.OutOfMemory;
        };
        allocator.free(raw);
        return .{ .width = info.w, .height = info.h, .pix = copy };
    };
    return .{ .width = info.w, .height = info.h, .pix = pix };
}

test "解析 adb devices 输出" {
    const testing = std.testing;
    const sample =
        "List of devices attached\n" ++
        "127.0.0.1:16384\tdevice\n" ++
        "emulator-5554\tunauthorized\n" ++
        "192.168.1.5:5555\toffline\n" ++
        "* daemon not running; starting now\n" ++
        "\n";
    const list = try parseDevices(testing.allocator, sample);
    defer freeRawDevices(testing.allocator, list);
    try testing.expectEqual(@as(usize, 3), list.len);
    try testing.expectEqualStrings("127.0.0.1:16384", list[0].serial);
    try testing.expectEqualStrings("device", list[0].state);
    try testing.expectEqualStrings("emulator-5554", list[1].serial);
    try testing.expectEqualStrings("unauthorized", list[1].state);
    try testing.expectEqualStrings("offline", list[2].state);
}

test "模拟器序列号判定" {
    try std.testing.expect(isEmulator("emulator-5554"));
    try std.testing.expect(isEmulator("127.0.0.1:16384"));
    try std.testing.expect(isEmulator("localhost:7555"));
    try std.testing.expect(!isEmulator("R5CT1234567"));
    try std.testing.expect(!isEmulator("192.168.1.5:5555"));
}

test "initNoHelper 不创建 helper session" {
    const testing = std.testing;
    const dev = try AdbDevice.initNoHelper(testing.allocator, testing.io, "adb", "R5CT1234567");
    defer dev.deinit();
    try testing.expect(dev.helper == null);
    try testing.expect(dev.use_legacy);
}

test "解析 wm size 输出" {
    try std.testing.expectEqual([2]i32{ 720, 1280 }, parseWmSize("Physical size: 720x1280\r\n").?);
    try std.testing.expectEqual([2]i32{ 1080, 1920 }, parseWmSize("Physical size: 1440x2560\nOverride size: 1080x1920\n").?);
    try std.testing.expectEqual(@as(?[2]i32, null), parseWmSize("garbage"));
}

test "input text 空格与 shell 元字符转义" {
    const testing = std.testing;
    const out = try escapeInputText(testing.allocator, "hello brave world");
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("'hello%sbrave%sworld'", out);

    const injected = try escapeInputText(testing.allocator, "a';id;$(x)\n\x00b");
    defer testing.allocator.free(injected);
    try testing.expectEqualStrings("'a'\\'';id;$(x)b'", injected);
}

test "归一化坐标换算" {
    try std.testing.expectEqual(@as(i32, 360), normToPx(0.5, 720));
    try std.testing.expectEqual(@as(i32, 0), normToPx(0.0, 720));
    try std.testing.expectEqual(@as(i32, 719), normToPx(1.0, 720));
    try std.testing.expectEqual(@as(i32, 0), normToPx(-0.5, 720));
    try std.testing.expectEqual(@as(i32, 719), normToPx(1.5, 720));
    try std.testing.expectEqual(@as(i32, 0), normToPx(std.math.nan(f64), 720));
    try std.testing.expectEqual(@as(i32, 0), normToPx(std.math.inf(f64), 720));
    try std.testing.expectEqual(@as(i32, 640), normToPx(0.5, 1280));
}

test "parseScreencapSlice 拒绝截断帧头泄漏进像素" {
    var truncated: [16]u8 = @splat(0);
    std.mem.writeInt(u32, truncated[0..4], 2, .little);
    std.mem.writeInt(u32, truncated[4..8], 2, .little);
    try std.testing.expectError(error.BadFrame, parseScreencapSlice(&truncated));

    var valid: [28]u8 = @splat(0);
    std.mem.writeInt(u32, valid[0..4], 2, .little);
    std.mem.writeInt(u32, valid[4..8], 2, .little);
    const info = try parseScreencapSlice(&valid);
    try std.testing.expectEqual(@as(usize, 12), info.off);
    try std.testing.expectEqual(@as(usize, 16), info.pix_len);
}

fn gzipCompressForTest(allocator: std.mem.Allocator, data: []const u8) ![]u8 {
    const out_buf = try allocator.alloc(u8, 1 << 16);
    defer allocator.free(out_buf);
    var w: std.Io.Writer = .fixed(out_buf);
    var win: [flate.max_window_len]u8 = undefined;
    var comp = try flate.Compress.init(&w, &win, .gzip, .level_1);
    try comp.writer.writeAll(data);
    try comp.finish();
    return allocator.dupe(u8, w.buffered());
}

test "screencap gzip 解码回环" {
    const testing = std.testing;
    // 2x2 帧：12 字节头 + 16 字节像素
    var raw: [28]u8 = undefined;
    @memset(&raw, 0);
    std.mem.writeInt(u32, raw[0..4], 2, .little);
    std.mem.writeInt(u32, raw[4..8], 2, .little);
    std.mem.writeInt(u32, raw[8..12], 1, .little);
    for (0..16) |i| raw[12 + i] = @intCast(i * 7 + 1);

    const gz = try gzipCompressForTest(testing.allocator, &raw);
    defer testing.allocator.free(gz);

    var img = try decodeScreencap(testing.allocator, gz);
    defer img.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 2), img.width);
    try testing.expectEqual(@as(u32, 2), img.height);
    try testing.expectEqualSlices(u8, raw[12..], img.pix);
}

test "screencap 头长变化时按尾部定位像素" {
    const testing = std.testing;
    // 16 字节头（多了 4 字节填充）：像素仍应从总长尾部取
    var raw: [32]u8 = undefined;
    @memset(&raw, 0xAB);
    std.mem.writeInt(u32, raw[0..4], 2, .little);
    std.mem.writeInt(u32, raw[4..8], 2, .little);
    for (0..16) |i| raw[16 + i] = @intCast(200 - i);

    const gz = try gzipCompressForTest(testing.allocator, &raw);
    defer testing.allocator.free(gz);

    var img = try decodeScreencap(testing.allocator, gz);
    defer img.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, raw[16..], img.pix);
}

test "screencap 坏数据被拒" {
    const testing = std.testing;
    // 非 gzip
    try testing.expectError(error.BadFrame, decodeScreencap(testing.allocator, "not gzip at all...."));
    // 宽为 0
    var raw: [12]u8 = @splat(0);
    const gz = try gzipCompressForTest(testing.allocator, &raw);
    defer testing.allocator.free(gz);
    try testing.expectError(error.BadFrame, decodeScreencap(testing.allocator, gz));
    // 像素不够长
    var short: [20]u8 = undefined;
    @memset(&short, 0);
    std.mem.writeInt(u32, short[0..4], 100, .little);
    std.mem.writeInt(u32, short[4..8], 100, .little);
    const gz2 = try gzipCompressForTest(testing.allocator, &short);
    defer testing.allocator.free(gz2);
    try testing.expectError(error.BadFrame, decodeScreencap(testing.allocator, gz2));
}

// 真机集成（默认跳过，需本机有 adb 设备）：
//   AUTOMATION_ADB_TEST=auto zig build test        # 自动选第一个 device 状态设备
//   AUTOMATION_ADB_TEST=127.0.0.1:16384 zig build test
// 注意：auto/指定序列号都会对设备点一次屏幕中央。
test "ADB 真机冒烟（AUTOMATION_ADB_TEST 门控）" {
    const testing = std.testing;
    const pick = env.getAlloc(testing.allocator, "AUTOMATION_ADB_TEST") orelse return;
    defer testing.allocator.free(pick);

    var serial_buf: []const u8 = pick;
    var owned_serial: ?[]u8 = null;
    defer if (owned_serial) |os| testing.allocator.free(os);
    if (std.mem.eql(u8, pick, "auto")) {
        const list = try listDevices(testing.allocator, testing.io, "adb");
        defer freeRawDevices(testing.allocator, list);
        var found: ?[]const u8 = null;
        for (list) |d| {
            if (std.mem.eql(u8, d.state, "device")) {
                found = d.serial;
                break;
            }
        }
        const s = found orelse return error.SkipZigTest;
        // 必须拷贝：list 在 if 块结束时释放，悬空指针会让 argv 带上垃圾字节。
        serial_buf = try testing.allocator.dupe(u8, s);
        owned_serial = @constCast(serial_buf);
    }

    const dev = try AdbDevice.init(testing.allocator, testing.io, "adb", serial_buf);
    defer dev.deinit();
    const api_dev = dev.asDevice();

    var img = api_dev.screenshot(testing.allocator) catch |err| {
        if (dev.lastErrorDup(testing.allocator)) |le| {
            defer testing.allocator.free(le);
            if (le.len > 0) std.debug.print("ADB 冒烟失败: {s}\n", .{le});
        } else |_| {}
        return err;
    };
    defer img.deinit(testing.allocator);
    try testing.expect(img.width > 0 and img.height > 0);
    try testing.expectEqual(@as(usize, @intCast(@as(u64, img.width) * img.height * 4)), img.pix.len);

    try api_dev.tap(0.5, 0.5);
    try api_dev.swipe(0.5, 0.5, 0.55, 0.5, 300);
    try api_dev.key(device.key_back);
    try api_dev.text("hi");
    try testing.expect(try api_dev.wake());
    try testing.expect(try api_dev.keepAwake(true));
    try testing.expect(try api_dev.keepAwake(false));

    if (env.getAlloc(testing.allocator, "AUTOMATION_ADB_TEST_PKG")) |pkg| {
        defer testing.allocator.free(pkg);
        if (pkg.len > 0) {
            try api_dev.launchApp(pkg);
            var ready = false;
            var attempt: usize = 0;
            while (attempt < 12 and !ready) : (attempt += 1) {
                testing.io.sleep(std.Io.Duration.fromMilliseconds(1000), .awake) catch {};
                const fg = try dev.foregroundPackage();
                defer testing.allocator.free(fg);
                ready = std.mem.eql(u8, fg, pkg);
            }
            try testing.expect(ready);
            // 虚拟屏在游戏窗口出现前没有可注入焦点的窗口；按住/拖动只在
            // 游戏已启动后验证，空白屏由 tap/swipe 的 input 兜底覆盖。
            try testing.expect(try api_dev.touchDown(0.5, 0.5));
            testing.io.sleep(std.Io.Duration.fromMilliseconds(60), .awake) catch {};
            try testing.expect(try api_dev.touchMove(0.5, 0.52));
            try testing.expect(try api_dev.touchUp());
            try api_dev.stopApp(pkg);
        }
    }
}
