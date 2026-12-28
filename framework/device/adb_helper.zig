//! ADB helper client: pushes/launches the Kotlin app_process helper, forwards a
//! host TCP port to its LocalServerSocket, and speaks NEOA v3 over the socket.
//!
//! Sessions are shared per device serial because the framework engine and the
//! Limbus engine each create their own AdbDevice for the same serial.

const std = @import("std");
const device = @import("device.zig");
const protocol = @import("adb_helper_protocol.zig");
const env = @import("../env.zig");
const app_paths = @import("../app_paths.zig");

const allocator = std.heap.smp_allocator;

pub const socket_name = "neo_automation_adb_helper";
pub const dex_device_path = "/data/local/tmp/neo_automation_adb_helper.dex";
pub const main_class = "com.neo_automation.adbhelper.Main";
pub const dex_bytes: []const u8 = @embedFile("android_helper/prebuilt/neo_automation_adb_helper.dex");

fn embeddedDexHash() [protocol.dex_hash_len]u8 {
    var out: [protocol.dex_hash_len]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(dex_bytes, &out, .{});
    return out;
}

const connect_attempts: u32 = 120;
const connect_delay_ms: u64 = 150;

const Conn = struct {
    io: std.Io,
    stream: std.Io.net.Stream,

    fn close(self: *Conn) void {
        self.stream.close(self.io);
    }

    fn readExact(self: *Conn, buf: []u8, timeout: std.Io.Timeout) device.CallError!void {
        _ = timeout;
        var rest = buf;
        while (rest.len > 0) {
            var data = [_][]u8{rest};
            // Zig 0.17 Windows threaded backend does not implement timed net
            // operations; local helper reads block until bytes or socket close.
            const n = self.stream.read(self.io, &data) catch |err| return mapIoError(err);
            if (n == 0) return error.DeviceUnavailable;
            rest = rest[n..];
        }
    }

    fn writeAll(self: *Conn, bytes: []const u8, timeout: std.Io.Timeout) device.CallError!void {
        _ = timeout;
        var rest = bytes;
        while (rest.len > 0) {
            const data = [_][]const u8{rest};
            const result = self.io.operate(.{
                .net_write = .{ .socket_handle = self.stream.socket.handle, .data = &data },
            }) catch |err| return mapIoError(err);
            const n = result.net_write catch |err| return mapIoError(err);
            if (n == 0) return error.DeviceUnavailable;
            rest = rest[n..];
        }
    }
};

fn mapIoError(err: anyerror) device.CallError {
    return switch (err) {
        error.Timeout => error.Timeout,
        error.ConnectionRefused,
        error.ConnectionResetByPeer,
        error.ConnectionTimedOut,
        error.SocketUnconnected,
        error.NetworkDown,
        error.BrokenPipe,
        => error.DeviceUnavailable,
        error.OutOfMemory => error.OutOfMemory,
        else => error.AdbFailed,
    };
}

fn timeoutFromSeconds(secs: u64) std.Io.Timeout {
    return .{ .duration = .{ .raw = .fromSeconds(@intCast(secs)), .clock = .awake } };
}

pub const Capture = struct {
    width: u32,
    height: u32,
    seq: u64,
    jpeg: []u8,
};

pub const HelperSession = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    adb_path: []u8,
    serial: []u8,

    mutex: std.Io.Mutex = .init,
    refs: u32 = 0,

    conn: ?Conn = null,
    forward_port: ?u16 = null,
    /// 只有协议失步/IO 失败才置位；helper 返回业务错误时连接仍可继续使用。
    conn_poisoned: bool = false,
    mode: u8 = protocol.mode_foreground,
    /// 设备画像查询成本较高（一次 getprop），每个 session 只判定一次。
    mode_cached: ?u8 = null,
    display_id: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    last_error: []u8 = &.{},

    pub fn acquire(io: std.Io, adb_path: []const u8, serial: []const u8) !*HelperSession {
        registry_mutex.lockUncancelable(io);
        defer registry_mutex.unlock(io);
        if (registry == null) {
            registry = std.StringHashMap(*HelperSession).init(allocator);
        }
        if (registry.?.get(serial)) |session| {
            session.refs += 1;
            return session;
        }

        const session = try allocator.create(HelperSession);
        errdefer allocator.destroy(session);
        session.* = .{
            .allocator = allocator,
            .io = io,
            .adb_path = try allocator.dupe(u8, adb_path),
            .serial = try allocator.dupe(u8, serial),
        };
        errdefer allocator.free(session.adb_path);
        errdefer allocator.free(session.serial);
        try registry.?.put(session.serial, session);
        session.refs = 1;
        return session;
    }

    pub fn release(self: *HelperSession) void {
        registry_mutex.lockUncancelable(self.io);
        std.debug.assert(self.refs > 0);
        self.refs -= 1;
        if (self.refs > 0) {
            registry_mutex.unlock(self.io);
            return;
        }
        _ = registry.?.remove(self.serial);
        // 持有 registry 锁直到 stop/销毁完成，避免同一 serial 在旧 helper
        // 尚未退出时被新 session 重新创建。
        self.stop();
        if (self.last_error.len > 0) self.allocator.free(self.last_error);
        self.allocator.free(self.adb_path);
        self.allocator.free(self.serial);
        registry_mutex.unlock(self.io);
        self.allocator.destroy(self);
    }

    fn stop(self: *HelperSession) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.conn) |*conn| {
            conn.writeAll(&.{protocol.op_shutdown}, timeoutFromSeconds(2)) catch {};
            conn.close();
            self.conn = null;
        }
        self.conn_poisoned = false;
        self.removeForwardLocked();
        // 连接已断（例如命令失败时主动 drop）也要确保旧 app_process 退出，
        // 否则下一次会连到旧 dex 进程而不是刚推送的新版本。
        self.runAdbIgnore(&.{ "shell", "pkill", "-f", "com.neo_automation.adbhelper.Main" }, 5);
    }

    pub fn lastErrorDup(self: *HelperSession, alloc: std.mem.Allocator) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return alloc.dupe(u8, self.last_error);
    }

    fn setError(self: *HelperSession, comptime fmt: []const u8, args: anytype) void {
        self.replaceErrorOwned(std.fmt.allocPrint(self.allocator, fmt, args) catch return);
    }

    fn replaceErrorOwned(self: *HelperSession, msg: []u8) void {
        if (msg.len == 0) {
            self.allocator.free(msg);
            return;
        }
        if (self.last_error.len > 0) self.allocator.free(self.last_error);
        self.last_error = msg;
    }

    fn clearError(self: *HelperSession) void {
        if (self.last_error.len > 0) self.allocator.free(self.last_error);
        self.last_error = &.{};
    }

    fn runAdb(self: *HelperSession, extra: []const []const u8, timeout_secs: u64) device.CallError![]u8 {
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(self.allocator);
        argv.append(self.allocator, self.adb_path) catch return error.OutOfMemory;
        argv.append(self.allocator, "-s") catch return error.OutOfMemory;
        argv.append(self.allocator, self.serial) catch return error.OutOfMemory;
        for (extra) |arg| argv.append(self.allocator, arg) catch return error.OutOfMemory;

        const result = std.process.run(self.allocator, self.io, .{
            .argv = argv.items,
            .timeout = timeoutFromSeconds(timeout_secs),
            .stdout_limit = .limited(8 << 20),
            .stderr_limit = .limited(1 << 20),
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileNotFound => {
                self.setError("找不到 adb 可执行文件（检查 PATH 或 AUTOMATION_ADB_PATH）", .{});
                return error.DeviceUnavailable;
            },
            error.Timeout => {
                self.setError("adb 命令超时（{d}s）", .{timeout_secs});
                return error.Timeout;
            },
            else => {
                self.setError("启动 adb 失败: {s}", .{@errorName(err)});
                return error.AdbFailed;
            },
        };
        defer self.allocator.free(result.stderr);

        switch (result.term) {
            .exited => |code| {
                if (code != 0) {
                    const trimmed = std.mem.trim(u8, result.stderr, " \t\r\n");
                    if (trimmed.len > 0) {
                        self.setError("{s}", .{trimmed});
                    } else {
                        self.setError("adb 退出码 {d}", .{code});
                    }
                    self.allocator.free(result.stdout);
                    return error.AdbFailed;
                }
            },
            else => {
                self.allocator.free(result.stdout);
                self.setError("adb 被信号终止", .{});
                return error.AdbFailed;
            },
        }
        return result.stdout;
    }

    fn runAdbIgnore(self: *HelperSession, extra: []const []const u8, timeout_secs: u64) void {
        const out = self.runAdb(extra, timeout_secs) catch return;
        self.allocator.free(out);
    }

    fn forwardPortLocked(self: *HelperSession) device.CallError!u16 {
        if (self.forward_port) |port| return port;
        const target = "localabstract:" ++ socket_name;
        const out = try self.runAdb(&.{ "forward", "tcp:0", target }, 10);
        defer self.allocator.free(out);
        const port = parseForwardPort(out) orelse {
            self.setError("adb forward tcp:0 未返回端口: {s}", .{std.mem.trim(u8, out, " \t\r\n")});
            return error.AdbFailed;
        };
        self.forward_port = port;
        return port;
    }

    fn removeForwardLocked(self: *HelperSession) void {
        const port = self.forward_port orelse return;
        self.forward_port = null;
        const arg = std.fmt.allocPrint(self.allocator, "tcp:{d}", .{port}) catch return;
        defer self.allocator.free(arg);
        self.runAdbIgnore(&.{ "forward", "--remove", arg }, 5);
    }

    fn parseForwardPort(out: []const u8) ?u16 {
        var lines = std.mem.splitScalar(u8, out, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0) continue;
            const port = std.fmt.parseInt(u16, line, 10) catch continue;
            if (port != 0) return port;
        }
        return null;
    }

    fn detectModeLocked(self: *HelperSession) u8 {
        if (env.getAlloc(self.allocator, "AUTOMATION_ADB_HELPER_MODE")) |value| {
            defer self.allocator.free(value);
            const v = std.mem.trim(u8, value, " \t\r\n");
            if (std.ascii.eqlIgnoreCase(v, "foreground")) return protocol.mode_foreground;
            if (std.ascii.eqlIgnoreCase(v, "offscreen")) return protocol.mode_offscreen;
        }
        if (self.mode_cached) |mode| return mode;

        // 一次 getprop 拉全量属性：MuMu 等模拟器不一定设置 ro.kernel.qemu，
        // 需要 ro.boot.qemu / ro.hardware / ro.product.board 共同判断；同时
        // 避免每次 helper 启动都跑 2~5 条 adb 命令。
        const props = self.runAdb(&.{ "shell", "getprop" }, 5) catch null;
        const mode = if (props) |out| blk: {
            defer self.allocator.free(out);
            break :blk classifyModeFromProps(out, self.serial);
        } else classifyModeFromProps("", self.serial);
        self.mode_cached = mode;
        return mode;
    }

    fn writeDexLocked(self: *HelperSession) device.CallError![]u8 {
        dex_mutex.lockUncancelable(self.io);
        defer dex_mutex.unlock(self.io);
        const path = app_paths.dataSubPathAlloc(self.io, self.allocator, &.{ "cache", "neo_automation_adb_helper.dex" }) catch return error.OutOfMemory;
        errdefer self.allocator.free(path);
        if (std.fs.path.dirname(path)) |dir_path| {
            std.Io.Dir.cwd().createDirPath(self.io, dir_path) catch {};
        }
        var file = std.Io.Dir.cwd().createFile(self.io, path, .{ .truncate = true }) catch |err| {
            self.setError("写入 helper dex 失败: {s}", .{@errorName(err)});
            return error.AdbFailed;
        };
        defer file.close(self.io);
        file.writeStreamingAll(self.io, dex_bytes) catch |err| {
            self.setError("写入 helper dex 失败: {s}", .{@errorName(err)});
            return error.AdbFailed;
        };
        return path;
    }

    fn pushDexLocked(self: *HelperSession) device.CallError!void {
        const local = try self.writeDexLocked();
        defer self.allocator.free(local);
        const out = try self.runAdb(&.{ "push", local, dex_device_path }, 20);
        self.allocator.free(out);
    }

    fn launchCommand(self: *HelperSession, use_nohup: bool) ![]u8 {
        return std.fmt.allocPrint(
            self.allocator,
            "CLASSPATH={s} {s}/system/bin/app_process /system/bin {s} --socket {s} --mode {s} --width 1920 --height 1080 --dpi 0 >/dev/null 2>&1 </dev/null &",
            .{
                dex_device_path,
                if (use_nohup) "nohup " else "",
                main_class,
                socket_name,
                if (self.mode == protocol.mode_offscreen) "offscreen" else "foreground",
            },
        );
    }

    fn launchHelperLocked(self: *HelperSession) void {
        const cmd = self.launchCommand(true) catch return;
        defer self.allocator.free(cmd);
        if (self.runAdb(&.{ "shell", cmd }, 10)) |out| {
            self.allocator.free(out);
            return;
        } else |_| {}
        // 某些 ROM 的 toybox 没有 nohup，再试一次普通后台启动。
        const cmd2 = self.launchCommand(false) catch return;
        defer self.allocator.free(cmd2);
        self.runAdbIgnore(&.{ "shell", cmd2 }, 10);
    }

    fn connectPortLocked(self: *HelperSession, port: u16) device.CallError!Conn {
        const addr = std.Io.net.IpAddress.parse("127.0.0.1", port) catch return error.AdbFailed;
        const stream = addr.connect(self.io, .{
            .mode = .stream,
            // Zig Windows threaded net backend TODO: timeout for connect is not
            // implemented; localhost adb forward refusal is immediate anyway.
            .timeout = .none,
        }) catch |err| return mapIoError(err);
        return .{ .io = self.io, .stream = stream };
    }

    fn readHelloLocked(self: *HelperSession, conn: *Conn) device.CallError!protocol.Hello {
        // 先读 v1/v2/v3 共有的 20 字节头，避免旧 helper（v1 只有 20 字节）
        // 让新 host 阻塞在等待 32 字节 dex hash 上。
        var raw: [protocol.hello_len]u8 = undefined;
        try conn.readExact(raw[0..20], timeoutFromSeconds(3));
        if (!std.mem.eql(u8, raw[0..4], protocol.magic)) {
            self.setError("helper 握手魔数不匹配", .{});
            return error.AdbFailed;
        }
        const ver = std.mem.readInt(u16, raw[4..6], .little);
        if (ver != protocol.version) {
            self.setError("helper 协议版本不匹配（旧进程未退出）", .{});
            return error.AdbFailed;
        }
        try conn.readExact(raw[20..], timeoutFromSeconds(3));
        const hello = protocol.parseHello(&raw) catch |err| {
            self.setError("helper 握手失败: {s}", .{@errorName(err)});
            return error.AdbFailed;
        };
        const zero_hash: [protocol.dex_hash_len]u8 = @splat(0);
        const expected_hash = embeddedDexHash();
        if (!std.mem.eql(u8, &hello.dex_hash, &zero_hash) and
            !std.mem.eql(u8, &hello.dex_hash, &expected_hash))
        {
            self.setError("helper dex 与 host 不一致（旧进程未退出）", .{});
            return error.AdbFailed;
        }
        return hello;
    }

    /// 尝试连接已经运行的 helper；失败返回 false（由调用方继续 push/launch）。
    fn probeExistingLocked(self: *HelperSession, desired_mode: u8) bool {
        const port = self.forwardPortLocked() catch return false;
        var conn = self.connectPortLocked(port) catch return false;
        const hello = self.readHelloLocked(&conn) catch {
            conn.close();
            return false;
        };
        if (hello.mode != desired_mode) {
            self.setError("已有 helper 模式不匹配（want {d}, got {d}）", .{ desired_mode, hello.mode });
            conn.writeAll(&.{protocol.op_shutdown}, timeoutFromSeconds(2)) catch {};
            conn.close();
            return false;
        }
        self.applyHello(hello);
        self.conn = conn;
        self.clearError();
        return true;
    }

    fn applyHello(self: *HelperSession, hello: protocol.Hello) void {
        self.mode = hello.mode;
        self.display_id = hello.display_id;
        self.width = hello.width;
        self.height = hello.height;
    }

    fn ensureStartedLocked(self: *HelperSession) device.CallError!void {
        if (self.conn != null and self.conn_poisoned) self.dropConnectionLocked();
        if (self.conn != null) return;

        const desired_mode = self.detectModeLocked();
        self.mode = desired_mode;
        if (self.probeExistingLocked(desired_mode)) return;

        // 旧 helper 可能处于错误模式/旧协议且仍占用 LocalServerSocket；尽量清掉再启动。
        self.runAdbIgnore(&.{ "shell", "pkill", "-f", "com.neo_automation.adbhelper.Main" }, 5);
        self.io.sleep(std.Io.Duration.fromMilliseconds(250), .awake) catch {};

        self.pushDexLocked() catch |err| return err;
        _ = self.forwardPortLocked() catch |err| return err;

        self.launchHelperLocked();
        var attempt: u32 = 0;
        while (attempt < connect_attempts) : (attempt += 1) {
            if (attempt > 0) {
                self.io.sleep(std.Io.Duration.fromMilliseconds(@intCast(connect_delay_ms)), .awake) catch {};
            }
            const port = self.forwardPortLocked() catch return error.AdbFailed;
            var conn = self.connectPortLocked(port) catch continue;
            const hello = self.readHelloLocked(&conn) catch {
                conn.close();
                continue;
            };
            if (hello.mode != desired_mode) {
                self.setError("helper 模式不匹配（want {d}, got {d}）", .{ desired_mode, hello.mode });
                conn.close();
                return error.AdbFailed;
            }
            self.applyHello(hello);
            self.conn = conn;
            self.clearError();
            return;
        }

        if (self.last_error.len == 0) {
            self.setError("helper 启动超时（socket {s} 无响应）", .{socket_name});
        }
        if (self.helperFailureLogLocked()) |line| {
            defer self.allocator.free(line);
            self.setError("helper 启动失败: {s}", .{line});
        }
        self.removeForwardLocked();
        return error.DeviceUnavailable;
    }

    /// 超时/启动失败时抓取设备端最后一条 fatal 日志，避免只报 socket 无响应。
    /// 失败时返回 null，不影响主错误。
    fn helperFailureLogLocked(self: *HelperSession) ?[]u8 {
        const argv = [_][]const u8{
            self.adb_path,
            "-s",
            self.serial,
            "logcat",
            "-d",
            "-t",
            "200",
            "-v",
            "brief",
            "-s",
            "neo_automation_helper:V",
        };
        const result = std.process.run(self.allocator, self.io, .{
            .argv = &argv,
            .timeout = timeoutFromSeconds(3),
            .stdout_limit = .limited(2 << 20),
            .stderr_limit = .limited(256 << 10),
        }) catch return null;
        defer self.allocator.free(result.stderr);
        const ok_exit = switch (result.term) {
            .exited => |code| code == 0,
            else => false,
        };
        if (!ok_exit) {
            self.allocator.free(result.stdout);
            return null;
        }
        defer self.allocator.free(result.stdout);

        var candidate: ?[]const u8 = null;
        var last_line: ?[]const u8 = null;
        var lines = std.mem.splitScalar(u8, result.stdout, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0) continue;
            last_line = line;
            if (std.mem.startsWith(u8, line, "E/") or
                std.mem.startsWith(u8, line, "F/") or
                std.mem.indexOf(u8, line, "helper fatal") != null or
                std.mem.indexOf(u8, line, "helper server failed") != null)
            {
                candidate = line;
            }
        }
        const chosen = candidate orelse last_line orelse return null;
        const limit = @min(chosen.len, 300);
        return self.allocator.dupe(u8, chosen[0..limit]) catch null;
    }

    fn dropConnectionLocked(self: *HelperSession) void {
        self.conn_poisoned = false;
        if (self.conn) |*conn| {
            conn.close();
            self.conn = null;
        }
        self.removeForwardLocked();
        if (self.last_error.len == 0) {
            self.setError("helper 连接断开", .{});
        }
    }

    /// helper 正常返回 STATUS_ERROR 时协议流仍然对齐，不能因为业务失败就杀掉
    /// 整个 session（offscreen 模式重启会丢虚拟屏）。只有 transport/protocol
    /// 失步才断开。
    fn dropIfPoisonedLocked(self: *HelperSession) void {
        if (self.conn_poisoned) self.dropConnectionLocked();
    }

    fn sendOp(self: *HelperSession, conn: *Conn, op: u8, timeout_secs: u64) device.CallError!void {
        _ = self;
        try conn.writeAll(&.{op}, timeoutFromSeconds(timeout_secs));
    }

    fn readHeader(self: *HelperSession, conn: *Conn, timeout_secs: u64) device.CallError!protocol.ResponseHeader {
        var raw: [protocol.response_header_len]u8 = undefined;
        conn.readExact(&raw, timeoutFromSeconds(timeout_secs)) catch |err| {
            self.conn_poisoned = true;
            return err;
        };
        const header = protocol.parseResponseHeader(&raw) catch {
            self.conn_poisoned = true;
            self.setError("helper 响应头损坏", .{});
            return error.AdbFailed;
        };
        return header;
    }

    fn readErrorLocked(self: *HelperSession, conn: *Conn, timeout_secs: u64) device.CallError {
        var lenbuf: [4]u8 = undefined;
        conn.readExact(&lenbuf, timeoutFromSeconds(timeout_secs)) catch |err| {
            self.conn_poisoned = true;
            return err;
        };
        const len = protocol.getU32(&lenbuf);
        if (len > 4096) {
            self.conn_poisoned = true;
            self.setError("helper 错误消息过长", .{});
            return error.AdbFailed;
        }
        const msg = self.allocator.alloc(u8, len) catch {
            self.conn_poisoned = true;
            return error.OutOfMemory;
        };
        conn.readExact(msg, timeoutFromSeconds(timeout_secs)) catch |err| {
            self.allocator.free(msg);
            self.conn_poisoned = true;
            return err;
        };
        self.replaceErrorOwned(msg);
        return error.AdbFailed;
    }

    fn expectOk(self: *HelperSession, conn: *Conn, op: u8, timeout_secs: u64) device.CallError!void {
        const header = try self.readHeader(conn, timeout_secs);
        // 业务错误是完整的一帧，读完 error payload 后连接仍然可用；不要在这里
        // 置 poisoned，交给 caller 的 dropIfPoisonedLocked 决定是否重连。
        if (header.status != protocol.status_ok) return self.readErrorLocked(conn, timeout_secs);
        if (header.opcode != op) {
            self.conn_poisoned = true;
            self.setError("helper 响应 opcode 不匹配（want {d}, got {d}）", .{ op, header.opcode });
            return error.AdbFailed;
        }
    }

    fn writeStringLocked(self: *HelperSession, conn: *Conn, op: u8, value: []const u8, max: u32, timeout_secs: u64) device.CallError!void {
        if (value.len > max) {
            self.setError("helper 参数过长（{d} > {d}）", .{ value.len, max });
            return error.AdbFailed;
        }
        self.sendOp(conn, op, timeout_secs) catch |err| {
            self.conn_poisoned = true;
            return err;
        };
        var lenbuf: [4]u8 = undefined;
        std.mem.writeInt(u32, &lenbuf, @intCast(value.len), .little);
        conn.writeAll(&lenbuf, timeoutFromSeconds(timeout_secs)) catch |err| {
            self.conn_poisoned = true;
            return err;
        };
        conn.writeAll(value, timeoutFromSeconds(timeout_secs)) catch |err| {
            self.conn_poisoned = true;
            return err;
        };
    }

    pub fn capture(self: *HelperSession, alloc: std.mem.Allocator, timeout_secs: u64) device.CallError!Capture {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;

        var attempt: u32 = 0;
        while (attempt < 3) : (attempt += 1) {
            self.sendOp(conn, protocol.op_capture, timeout_secs) catch |err| {
                self.dropConnectionLocked();
                return err;
            };
            const header = self.readHeader(conn, timeout_secs) catch |err| {
                self.dropConnectionLocked();
                return err;
            };
            if (header.status == protocol.status_no_frame) {
                self.io.sleep(std.Io.Duration.fromMilliseconds(250), .awake) catch {};
                continue;
            }
            if (header.status != protocol.status_ok) {
                const err = self.readErrorLocked(conn, timeout_secs);
                self.dropIfPoisonedLocked();
                return err;
            }
            if (header.opcode != protocol.op_capture) {
                self.conn_poisoned = true;
                self.dropConnectionLocked();
                self.setError("helper capture 响应 opcode 不匹配", .{});
                return error.AdbFailed;
            }

            var meta: [20]u8 = undefined;
            conn.readExact(&meta, timeoutFromSeconds(timeout_secs)) catch |err| {
                self.dropConnectionLocked();
                return err;
            };
            const width = protocol.getU32(meta[0..4]);
            const height = protocol.getU32(meta[4..8]);
            const seq = protocol.getU64(meta[8..16]);
            const jpeg_len = protocol.getU32(meta[16..20]);
            if (width == 0 or height == 0 or width > 8192 or height > 8192 or jpeg_len == 0 or jpeg_len > protocol.max_jpeg_bytes) {
                self.dropConnectionLocked();
                self.setError("helper 帧元数据非法（{d}x{d}, jpeg {d}）", .{ width, height, jpeg_len });
                return error.BadFrame;
            }
            const jpeg = alloc.alloc(u8, jpeg_len) catch {
                self.dropConnectionLocked();
                return error.OutOfMemory;
            };
            errdefer alloc.free(jpeg);
            conn.readExact(jpeg, timeoutFromSeconds(timeout_secs)) catch |err| {
                self.dropConnectionLocked();
                return err;
            };
            return .{ .width = width, .height = height, .seq = seq, .jpeg = jpeg };
        }
        self.setError("helper 暂无画面帧", .{});
        return error.BadFrame;
    }

    pub fn tap(self: *HelperSession, x: f32, y: f32) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, protocol.op_tap, 5) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        var buf: [12]u8 = undefined;
        std.mem.writeInt(u32, buf[0..4], @bitCast(x), .little);
        std.mem.writeInt(u32, buf[4..8], @bitCast(y), .little);
        std.mem.writeInt(i32, buf[8..12], 40, .little);
        conn.writeAll(&buf, timeoutFromSeconds(5)) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_tap, 5) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn swipe(
        self: *HelperSession,
        x1: f32,
        y1: f32,
        x2: f32,
        y2: f32,
        duration_ms: i32,
        start_hold_ms: i32,
        end_hold_ms: i32,
    ) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, protocol.op_swipe, 10) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        var buf: [28]u8 = undefined;
        std.mem.writeInt(u32, buf[0..4], @bitCast(x1), .little);
        std.mem.writeInt(u32, buf[4..8], @bitCast(y1), .little);
        std.mem.writeInt(u32, buf[8..12], @bitCast(x2), .little);
        std.mem.writeInt(u32, buf[12..16], @bitCast(y2), .little);
        std.mem.writeInt(i32, buf[16..20], duration_ms, .little);
        std.mem.writeInt(i32, buf[20..24], start_hold_ms, .little);
        std.mem.writeInt(i32, buf[24..28], end_hold_ms, .little);
        conn.writeAll(&buf, timeoutFromSeconds(10)) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_swipe, 10) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn touchDown(self: *HelperSession, x: f32, y: f32) device.CallError!void {
        try self.touchXY(protocol.op_touch_down, x, y);
    }

    pub fn touchMove(self: *HelperSession, x: f32, y: f32) device.CallError!void {
        try self.touchXY(protocol.op_touch_move, x, y);
    }

    pub fn touchUp(self: *HelperSession) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, protocol.op_touch_up, 5) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_touch_up, 5) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    fn touchXY(self: *HelperSession, op: u8, x: f32, y: f32) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, op, 5) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        var buf: [8]u8 = undefined;
        std.mem.writeInt(u32, buf[0..4], @bitCast(x), .little);
        std.mem.writeInt(u32, buf[4..8], @bitCast(y), .little);
        conn.writeAll(&buf, timeoutFromSeconds(5)) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        self.expectOk(conn, op, 5) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn key(self: *HelperSession, code: i32) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, protocol.op_key, 5) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        var buf: [4]u8 = undefined;
        std.mem.writeInt(i32, &buf, code, .little);
        conn.writeAll(&buf, timeoutFromSeconds(5)) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_key, 5) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn text(self: *HelperSession, value: []const u8) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.writeStringLocked(conn, protocol.op_text, value, protocol.max_text_bytes, 10) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_text, 10) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn launch(self: *HelperSession, pkg: []const u8) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.writeStringLocked(conn, protocol.op_launch, pkg, protocol.max_package_bytes, 20) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_launch, 20) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn stopApp(self: *HelperSession, pkg: []const u8) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.writeStringLocked(conn, protocol.op_stop, pkg, protocol.max_package_bytes, 20) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_stop, 20) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn foregroundPackage(self: *HelperSession, alloc: std.mem.Allocator, timeout_secs: u64) device.CallError![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, protocol.op_foreground, timeout_secs) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        const header = self.readHeader(conn, timeout_secs) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        if (header.status != protocol.status_ok) {
            const err = self.readErrorLocked(conn, timeout_secs);
            self.dropIfPoisonedLocked();
            return err;
        }
        if (header.opcode != protocol.op_foreground) {
            self.conn_poisoned = true;
            self.dropConnectionLocked();
            self.setError("helper 前台包响应 opcode 不匹配", .{});
            return error.AdbFailed;
        }
        var lenbuf: [4]u8 = undefined;
        conn.readExact(&lenbuf, timeoutFromSeconds(timeout_secs)) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        const len = protocol.getU32(&lenbuf);
        if (len > 4096) {
            self.conn_poisoned = true;
            self.dropConnectionLocked();
            self.setError("helper 前台包名过长", .{});
            return error.AdbFailed;
        }
        const out = alloc.alloc(u8, len) catch {
            self.dropConnectionLocked();
            return error.OutOfMemory;
        };
        errdefer alloc.free(out);
        conn.readExact(out, timeoutFromSeconds(timeout_secs)) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        return out;
    }

    pub fn wake(self: *HelperSession) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, protocol.op_wake, 10) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_wake, 10) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }

    pub fn keepAwake(self: *HelperSession, enable: bool) device.CallError!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.ensureStartedLocked();
        const conn = &self.conn.?;
        self.sendOp(conn, protocol.op_keep_awake, 10) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        var buf: [4]u8 = undefined;
        std.mem.writeInt(i32, &buf, @intFromBool(enable), .little);
        conn.writeAll(&buf, timeoutFromSeconds(10)) catch |err| {
            self.dropConnectionLocked();
            return err;
        };
        self.expectOk(conn, protocol.op_keep_awake, 10) catch |err| {
            self.dropIfPoisonedLocked();
            return err;
        };
    }
};

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

fn propValue(props: []const u8, key: []const u8) ?[]const u8 {
    var search: usize = 0;
    while (std.mem.indexOfPos(u8, props, search, key)) |idx| {
        search = idx + key.len;
        if (idx == 0 or props[idx - 1] != '[') continue;
        const after = idx + key.len;
        if (after >= props.len or props[after] != ']') continue;
        const colon = std.mem.indexOfScalarPos(u8, props, after, ':') orelse return null;
        const open = std.mem.indexOfScalarPos(u8, props, colon, '[') orelse return null;
        const close = std.mem.indexOfScalarPos(u8, props, open + 1, ']') orelse return null;
        return std.mem.trim(u8, props[open + 1 .. close], " \t\r\n");
    }
    return null;
}

fn classifyModeFromProps(props: []const u8, serial: []const u8) u8 {
    const keys = [_][]const u8{ "ro.kernel.qemu", "ro.boot.qemu" };
    for (keys) |key| {
        if (propValue(props, key)) |value| {
            if (std.mem.eql(u8, value, "1") or std.ascii.eqlIgnoreCase(value, "true")) {
                return protocol.mode_foreground;
            }
        }
    }

    const emulator_markers = [_][]const u8{ "ranchu", "goldfish", "qemu" };
    const hardware_keys = [_][]const u8{ "ro.hardware", "ro.product.board", "ro.board.platform" };
    for (hardware_keys) |key| {
        const value = propValue(props, key) orelse continue;
        for (emulator_markers) |marker| {
            if (containsIgnoreCase(value, marker)) return protocol.mode_foreground;
        }
    }

    if (propValue(props, "ro.build.characteristics")) |chars| {
        if (containsIgnoreCase(chars, "emulator")) return protocol.mode_foreground;
    }

    // 属性缺失（或云真机）时才用 serial 兜底：127.0.0.1/emulator-* 都是
    // 本机 ADB 暴露出来的模拟器 endpoint。
    if (looksLikeEmulatorSerial(serial)) return protocol.mode_foreground;
    return protocol.mode_offscreen;
}

fn looksLikeEmulatorSerial(serial: []const u8) bool {
    return std.mem.startsWith(u8, serial, "emulator-") or
        std.mem.startsWith(u8, serial, "127.0.0.1:") or
        std.mem.startsWith(u8, serial, "localhost:");
}

var registry_mutex: std.Io.Mutex = .init;
var dex_mutex: std.Io.Mutex = .init;
var registry: ?std.StringHashMap(*HelperSession) = null;

test "adb forward 端口解析" {
    try std.testing.expectEqual(@as(?u16, 41007), HelperSession.parseForwardPort("41007\n"));
    try std.testing.expectEqual(@as(?u16, 41008), HelperSession.parseForwardPort("* daemon started successfully\n41008\n"));
    try std.testing.expectEqual(@as(?u16, null), HelperSession.parseForwardPort("0\n"));
    try std.testing.expectEqual(@as(?u16, null), HelperSession.parseForwardPort(""));
}

test "模拟器序列号兜底" {
    try std.testing.expect(looksLikeEmulatorSerial("emulator-5554"));
    try std.testing.expect(looksLikeEmulatorSerial("127.0.0.1:16384"));
    try std.testing.expect(!looksLikeEmulatorSerial("192.168.1.5:5555"));
    try std.testing.expect(!looksLikeEmulatorSerial("R5CT1234567"));
}

test "设备画像判定 helper 模式" {
    const mumu_props =
        \\[ro.kernel.qemu]: []
        \\[ro.boot.qemu]: []
        \\[ro.hardware]: []
        \\[ro.product.board]: []
        \\[ro.build.characteristics]: [default]
    ;
    try std.testing.expectEqual(protocol.mode_foreground, classifyModeFromProps(mumu_props, "127.0.0.1:16384"));
    try std.testing.expectEqual(protocol.mode_offscreen, classifyModeFromProps(mumu_props, "R5CT1234567"));

    const lan_emulator_props =
        \\[ro.kernel.qemu]: []
        \\[ro.boot.qemu]: []
        \\[ro.hardware]: [ranchu]
        \\[ro.product.board]: [goldfish]
        \\[ro.build.characteristics]: [default]
    ;
    try std.testing.expectEqual(protocol.mode_foreground, classifyModeFromProps(lan_emulator_props, "192.168.1.5:5555"));

    const qemu_props =
        \\[ro.kernel.qemu]: [1]
        \\[ro.boot.qemu]: [0]
    ;
    try std.testing.expectEqual(protocol.mode_foreground, classifyModeFromProps(qemu_props, "R5CT1234567"));
}

test "getprop 值解析" {
    const props =
        \\[ro.hardware]: [ranchu]
        \\[ro.build.characteristics]: [emulator, nosdcard]
    ;
    try std.testing.expectEqualStrings("ranchu", propValue(props, "ro.hardware").?);
    try std.testing.expectEqualStrings("emulator, nosdcard", propValue(props, "ro.build.characteristics").?);
    try std.testing.expect(propValue(props, "ro.missing") == null);
}

fn fakeBusinessErrorReply(io: std.Io, server: *std.Io.net.Server) void {
    const stream = server.accept(io) catch return;
    var conn = Conn{ .io = io, .stream = stream };
    defer conn.close();

    var buf: [16]u8 = @splat(0);
    buf[0] = protocol.status_error;
    buf[1] = protocol.op_tap;
    std.mem.writeInt(u32, buf[4..8], 4, .little);
    @memcpy(buf[8..12], "boom");
    // 同一个连接上的下一帧必须是 OK：证明业务错误没有被 host 当成断线。
    buf[12] = protocol.status_ok;
    buf[13] = protocol.op_tap;
    conn.writeAll(buf[0..16], timeoutFromSeconds(2)) catch {};
}

test "helper 业务错误保持连接" {
    const testing = std.testing;
    var server: ?std.Io.net.Server = null;
    var chosen: u16 = 0;
    for (0..10) |i| {
        const port: u16 = @intCast(45791 + i);
        const addr = std.Io.net.IpAddress{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = port } };
        if (addr.listen(testing.io, .{ .reuse_address = true })) |s| {
            server = s;
            chosen = port;
            break;
        } else |_| {}
    }
    var srv = server orelse return error.SkipZigTest;
    const th = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, fakeBusinessErrorReply, .{ testing.io, &srv });
    defer {
        srv.deinit(testing.io);
        th.join();
    }

    const addr = std.Io.net.IpAddress.parse("127.0.0.1", chosen) catch unreachable;
    const stream = try addr.connect(testing.io, .{ .mode = .stream, .timeout = .none });
    var conn = Conn{ .io = testing.io, .stream = stream };
    defer conn.close();

    var session = HelperSession{
        .allocator = testing.allocator,
        .io = testing.io,
        .adb_path = try testing.allocator.dupe(u8, "adb"),
        .serial = try testing.allocator.dupe(u8, "test"),
    };
    defer {
        if (session.last_error.len > 0) testing.allocator.free(session.last_error);
        testing.allocator.free(session.adb_path);
        testing.allocator.free(session.serial);
    }

    try testing.expectError(error.AdbFailed, session.expectOk(&conn, protocol.op_tap, 2));
    try testing.expect(!session.conn_poisoned);
    try session.expectOk(&conn, protocol.op_tap, 2);
    try testing.expect(!session.conn_poisoned);
}
