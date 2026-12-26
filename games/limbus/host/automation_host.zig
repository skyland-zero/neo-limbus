//! Hosts the ported automation framework inside `neo-limbus-agent.exe`.
//!
//! - Owns `automation.Engine` + Limbus `GameRuntime` (session window device +
//!   AALC vision engine).
//! - Runs HTTP REST/SSE server on 127.0.0.1:<port> (default 60815) inside the
//!   child session.
//! - Provides `apiCall` (loopback HTTP to our own server) for the named-pipe
//!   control loop so NSH can drive tasks without opening external ports.

const std = @import("std");
const automation = @import("neo_automation");
const limbus = @import("neo_limbus_game");
const win32 = automation.win32;

pub const AutomationHost = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    engine: *automation.engine.Engine,
    limbus_rt: *limbus.GameRuntime,
    updater: ?*automation.updater_service.Service = null,
    port: u16 = 60815,
    server: ?std.Io.net.Server = null,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, game_dir: []const u8, image_root: []const u8, ocr_dir: []const u8, templates_dir: []const u8, port: u16) !*AutomationHost {
        automation.host.shrinkStdIoStack(io);
        const self = try allocator.create(AutomationHost);
        errdefer allocator.destroy(self);

        const eng = try allocator.create(automation.engine.Engine);
        eng.* = automation.engine.Engine.init(allocator, io, "adb", templates_dir);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .engine = eng,
            .limbus_rt = undefined,
            .port = port,
        };
        eng.setPerfMonitorEnabled(false);
        eng.initOcr(ocr_dir);
        eng.setGameIdentity("limbus", "边狱公司 Limbus Company");

        const rt = try limbus.GameRuntime.init(allocator, io, game_dir, image_root, ocr_dir);
        self.limbus_rt = rt;
        var host = automation.GameHost.init(eng);
        limbus.installWithRuntime(&host, rt);

        self.updater = automation.updater_service.Service.init(allocator, io) catch null;

        var chosen: u16 = port;
        var i: u16 = 0;
        var found_srv: ?std.Io.net.Server = null;
        while (i < 10) : (i += 1) {
            chosen = port + i;
            const addr = std.Io.net.IpAddress{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = chosen } };
            if (addr.listen(io, .{ .reuse_address = true })) |srv| {
                found_srv = srv;
                self.port = chosen;
                break;
            } else |_| {}
        }
        self.server = found_srv;

        // Connect the session device asynchronously so agent startup never blocks.
        const cth = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, connectAsync, .{ self }) catch null;
        if (cth) |t| t.detach();

        if (found_srv != null) {
            const th = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, httpAcceptLoop, .{self}) catch null;
            if (th) |t| t.detach();
        }
        return self;
    }

    fn connectAsync(self: *AutomationHost) void {
        self.engine.connect("win:session") catch {};
    }

    pub fn portNumber(self: *const AutomationHost) u16 {
        return self.port;
    }

    pub fn apiCall(self: *AutomationHost, allocator: std.mem.Allocator, method: []const u8, path: []const u8, body: []const u8) ![]u8 {
        const m_z = try allocator.dupeSentinel(u8, method, 0);
        defer allocator.free(m_z);
        const p_z = try allocator.dupeSentinel(u8, path, 0);
        defer allocator.free(p_z);
        const b_z = try allocator.dupeSentinel(u8, body, 0);
        defer allocator.free(b_z);
        const out = try allocator.alloc(u8, 512 * 1024);
        errdefer allocator.free(out);
        const n = win32.wni_http_local(@intCast(self.port), m_z.ptr, p_z.ptr, b_z.ptr, out.ptr, @intCast(out.len));
        if (n < 0) {
            const err_json = try std.fmt.allocPrint(allocator, "{{\"error\":\"local http failed ({})\"}}", .{n});
            return err_json;
        }
        defer allocator.free(out);
        return allocator.dupe(u8, out[0..@intCast(n)]);
    }
};

const http_extensions = [_]automation.http_extension.Extension{
    automation.updater_http_routes.extension,
    limbus.http_routes.extension,
};

fn httpAcceptLoop(self: *AutomationHost) void {
    while (true) {
        var srv = self.server orelse return;
        const stream = srv.accept(self.io) catch continue;
        const ctx = self.allocator.create(automation.http_server.ConnectionContext) catch {
            stream.socket.close(self.io);
            continue;
        };
        ctx.* = .{
            .io = self.io,
            .stream = stream,
            .cfg = .{
                .engine = self.engine,
                .token = "",
                .updater = self.updater,
                .extensions = &http_extensions,
            },
        };
        const th = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, automation.http_server.handleConnection, .{ctx}) catch {
            self.allocator.destroy(ctx);
            stream.socket.close(self.io);
            continue;
        };
        th.detach();
    }
}
