//! Standalone Limbus automation HTTP server (loopback only), for development
//! and direct HTTP/MCP debugging without running the RDP agent pipe service.

const std = @import("std");
const automation = @import("neo_automation");
const limbus = @import("neo_limbus_game");

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.smp_allocator;
    const io = init.io;
    automation.host.shrinkStdIoStack(io);
    const args = try init.minimal.args.toSlice(alloc);

    var port: u16 = 60815;
    var game_dir: []const u8 = "games/limbus";
    var image_root: []const u8 = "games/limbus/assets/images";
    var ocr_dir: []const u8 = "assets/ocr";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--port") and i + 1 < args.len) {
            i += 1;
            port = std.fmt.parseInt(u16, args[i], 10) catch 60815;
        } else if (std.mem.eql(u8, args[i], "--game") and i + 1 < args.len) {
            i += 1;
            game_dir = args[i];
            image_root = try std.fs.path.join(alloc, &.{ args[i], "assets", "images" });
            ocr_dir = try limbus.resolveOcrDir(alloc, io, args[i]);
        }
    }

    var eng_v = automation.engine.Engine.init(alloc, io, "adb", image_root);
    const eng = &eng_v;
    eng.setPerfMonitorEnabled(false);
    eng.initOcr(ocr_dir);
    eng.setGameIdentity("limbus", "边狱公司 Limbus Company");

    const rt = try limbus.GameRuntime.init(alloc, io, game_dir, image_root, ocr_dir);
    var gh = automation.GameHost.init(eng);
    limbus.installWithRuntime(&gh, rt);

    var chosen = port;
    var server_opt: ?std.Io.net.Server = null;
    var attempt: u16 = 0;
    while (attempt < 10) : (attempt += 1) {
        const p = port + attempt;
        const addr = std.Io.net.IpAddress{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = p } };
        if (addr.listen(io, .{ .reuse_address = true })) |s| {
            server_opt = s;
            chosen = p;
            break;
        } else |_| {}
    }
    var server = server_opt orelse return error.BindFailed;
    defer server.deinit(io);
    std.debug.print("[limbus-automation] listening http://127.0.0.1:{d}/api/status\n", .{chosen});

    const updater_svc: ?*automation.updater_service.Service = blk: {
        const svc = automation.updater_service.Service.init(alloc, io) catch |err| {
            std.debug.print("[warn] updater init failed: {s}\n", .{@errorName(err)});
            break :blk null;
        };
        if (!svc.versionSnapshot().installed) {
            std.debug.print("[info] updater disabled: no version.json under {s}\n", .{svc.root_dir});
        }
        break :blk svc;
    };
    const extensions = [_]automation.http_extension.Extension{
        automation.updater_http_routes.extension,
        limbus.http_routes.extension,
    };
    const cfg = automation.http_server.Config{
        .engine = eng,
        .token = "",
        .updater = updater_svc,
        .extensions = &extensions,
    };
    while (true) {
        const stream = server.accept(io) catch continue;
        const ctx = alloc.create(automation.http_server.ConnectionContext) catch {
            stream.socket.close(io);
            continue;
        };
        ctx.* = .{ .io = io, .stream = stream, .cfg = cfg };
        const th = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, automation.http_server.handleConnection, .{ctx}) catch {
            alloc.destroy(ctx);
            stream.socket.close(io);
            continue;
        };
        th.detach();
    }
}
