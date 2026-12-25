//! MCP stdio server for Limbus Company (ported framework MCP tools).

const std = @import("std");
const automation = @import("neo_automation");
const limbus = @import("neo_limbus_game");

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.page_allocator;
    const io = init.io;
    automation.host.shrinkStdIoStack(io);

    const game_dir = "games/limbus";
    const image_root = "games/limbus/assets/images";
    const ocr_dir = "assets/ocr";

    var eng_v = automation.engine.Engine.init(alloc, io, "adb", image_root);
    const eng = &eng_v;
    eng.setPerfMonitorEnabled(false);
    eng.initOcr(ocr_dir);
    eng.setGameIdentity("limbus", "边狱公司 Limbus Company");
    defer eng.deinit();

    const rt = try limbus.GameRuntime.init(alloc, io, game_dir, image_root, ocr_dir);
    var gh = automation.GameHost.init(eng);
    limbus.installWithRuntime(&gh, rt);
    eng.connect("win:session") catch {};

    var hub = automation.notify.Hub.init(alloc, io, eng);
    eng.attachLogSource(&hub);
    hub.start();
    defer hub.deinit();

    try automation.mcp.run(eng, io, alloc, "debug/mcp", &hub, &.{});
}
