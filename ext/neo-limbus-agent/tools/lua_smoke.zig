//! Offline smoke runner for Limbus Lua task bundles. Requires flow_lua.dll and
//! automation_opencv_shim.dll / automation_stb.dll next to the exe.
//!
//! Usage:
//!   limbus-lua-smoke --task back_init_menu [--frame shot.png] [--max-seconds 10]

const std = @import("std");
const automation = @import("neo_automation");
const limbus = @import("neo_limbus_game");

const SmokeArgs = struct {
    task_id: []const u8 = "back_init_menu",
    game_dir: []const u8 = "games/limbus",
    opts_json: []const u8 = "{}",
    frame: ?[]const u8 = null,
    max_seconds: f64 = 10,
};

fn cancelThread(io: std.Io, token: *automation.context.CancelToken, seconds: f64) void {
    io.sleep(std.Io.Duration.fromMilliseconds(@intFromFloat(seconds * 1000)), .awake) catch {};
    std.debug.print("[lua-smoke] timeout {d}s -> cancel\n", .{seconds});
    token.cancel(io);
}

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.page_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);
    var a = SmokeArgs{};
    var gi: usize = 1;
    while (gi < args.len) : (gi += 1) {
        if (std.mem.eql(u8, args[gi], "--task") and gi + 1 < args.len) {
            gi += 1;
            a.task_id = args[gi];
        } else if (std.mem.eql(u8, args[gi], "--game") and gi + 1 < args.len) {
            gi += 1;
            a.game_dir = args[gi];
        } else if (std.mem.eql(u8, args[gi], "--opts") and gi + 1 < args.len) {
            gi += 1;
            a.opts_json = args[gi];
        } else if (std.mem.eql(u8, args[gi], "--frame") and gi + 1 < args.len) {
            gi += 1;
            a.frame = args[gi];
        } else if (std.mem.eql(u8, args[gi], "--max-seconds") and gi + 1 < args.len) {
            gi += 1;
            a.max_seconds = std.fmt.parseFloat(f64, args[gi]) catch 10;
        }
    }

    const game_dir_abs = std.Io.Dir.cwd().realPathFileAlloc(io, a.game_dir, alloc) catch a.game_dir;
    const image_root = try std.fs.path.join(alloc, &.{ game_dir_abs, "assets", "images" });
    const ocr_dir = try std.fs.path.join(alloc, &.{ game_dir_abs, "assets", "ocr" });

    const rt = try limbus.GameRuntime.init(alloc, io, game_dir_abs, image_root, ocr_dir);
    const eng = rt.limbus_engine;

    // Inject an offline frame so Lua tasks exercise real vision paths without the game.
    if (a.frame) |fpath| {
        if (eng.loadFrameFile(fpath)) {
            std.debug.print("[lua-smoke] injected frame {s} ({d}x{d})\n", .{ fpath, eng.w, eng.h });
        } else {
            std.debug.print("[lua-smoke] FAILED to load frame {s}\n", .{fpath});
            return error.FrameLoadFailed;
        }
    }

    var token: automation.context.CancelToken = .{};
    var ctx = automation.context.Context.init(.{
        .allocator = alloc,
        .io = io,
        .token = &token,
        .log_fn = struct {
            fn f(_: *anyopaque, level: []const u8, msg: []const u8) void {
                std.debug.print("[lua-smoke {s}] {s}\n", .{ level, msg });
            }
        }.f,
        .log_ptr = undefined,
    });
    defer ctx.deinit();

    const th = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, cancelThread, .{ io, &token, a.max_seconds }) catch null;
    if (th) |t| t.detach();

    const outcome = limbus.runner.runTask(alloc, io, &ctx, eng, game_dir_abs, game_dir_abs, a.task_id, a.opts_json);
    std.debug.print("task={s} outcome={s}\n", .{ a.task_id, @tagName(outcome) });
    if (outcome == .fault or outcome == .failed) std.process.exit(1);
}
