//! Offline smoke runner for Limbus Lua task bundles (requires flow_lua.dll and
//! automation_opencv_shim.dll in zig-out/bin; does not need a game running when
//! modules are pure / state machine checks only).

const std = @import("std");
const automation = @import("neo_automation");
const limbus = @import("neo_limbus_game");

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.page_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);
    var task_id: []const u8 = "battle_basic";
    var game_dir: []const u8 = "games/limbus";
    var opts_json: []const u8 = "{}";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--task") and i + 1 < args.len) {
            i += 1;
            task_id = args[i];
        } else if (std.mem.eql(u8, args[i], "--game") and i + 1 < args.len) {
            i += 1;
            game_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "--opts") and i + 1 < args.len) {
            i += 1;
            opts_json = args[i];
        }
    }

    var eng_v = automation.engine.Engine.init(alloc, io, "adb", game_dir);
    const eng = &eng_v;
    eng.initOcr("assets/ocr");
    const rt = try limbus.GameRuntime.init(alloc, io, game_dir, game_dir, "assets/ocr");
    var gh = automation.GameHost.init(eng);
    limbus.installWithRuntime(&gh, rt);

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

    const outcome = limbus.runner.runTask(alloc, io, &ctx, rt.limbus_engine, game_dir, game_dir, task_id, opts_json);
    std.debug.print("task={s} outcome={s}\n", .{ task_id, @tagName(outcome) });
}
