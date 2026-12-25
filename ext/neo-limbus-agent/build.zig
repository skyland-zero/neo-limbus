const std = @import("std");

// Neo Limbus in-session agent:
// - Win32 capture / IPC / preview frame ring / in-session input (C modules).
// - Embedded automation engine (ported from neo-fgo framework: Engine, LuaJIT
//   VM, OpenCV shim bindings, ONNXRuntime PP-OCRv4, HTTP REST/SSE, MCP tools).
// - Limbus game package using AALC templates and tasks.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const enable_opencv = b.option(bool, "opencv", "Install trimmed OpenCV shim DLL next to agent") orelse true;
    const build_options = b.addOptions();
    build_options.addOption(bool, "ort", false);
    build_options.addOption(bool, "opencv", enable_opencv);

    // stb DLL (PNG decode / JPEG,PNG encode)
    const stb_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .strip = true,
        .link_libc = true,
    });
    stb_mod.addIncludePath(b.path("third_party"));
    stb_mod.addCSourceFile(.{ .file = b.path("third_party/automation_stb.c"), .flags = &.{} });
    const stb_dll = b.addLibrary(.{
        .name = "automation_stb",
        .linkage = .dynamic,
        .root_module = stb_mod,
    });
    const install_stb = b.addInstallArtifact(stb_dll, .{});
    b.getInstallStep().dependOn(&install_stb.step);

    // LuaJIT bridge DLL (flow_lua.dll)
    const zlua_dep = b.dependency("zlua", .{
        .target = target,
        .optimize = .ReleaseFast,
        .lang = .luajit,
        .shared = false,
    });
    const lua_core = zlua_dep.artifact("lua");
    lua_core.root_module.addCMacro("LUAJIT_ENABLE_CHECKHOOK", "1");
    const lua_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .strip = true,
        .link_libc = true,
    });
    lua_mod.addIncludePath(lua_core.getEmittedIncludeTree());
    lua_mod.addCSourceFile(.{
        .file = b.path("framework/flow/lua_bridge.c"),
        .flags = &.{"-D_CRT_SECURE_NO_WARNINGS"},
    });
    lua_mod.linkLibrary(lua_core);
    const lua_dll = b.addLibrary(.{
        .name = "flow_lua",
        .linkage = .dynamic,
        .root_module = lua_mod,
    });
    const install_lua = b.addInstallArtifact(lua_dll, .{});
    b.getInstallStep().dependOn(&install_lua.step);

    // vendored websocket.zig
    const ws_options = b.addOptions();
    ws_options.addOption(bool, "websocket_blocking", false);
    const ws_mod = b.addModule("websocket", .{
        .root_source_file = b.path("third_party/websocket/src/websocket.zig"),
        .target = target,
        .optimize = optimize,
    });
    ws_mod.addOptions("build", ws_options);

    const auto_mod = b.addModule("neo_automation", .{
        .root_source_file = b.path("framework/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    auto_mod.addOptions("build_options", build_options);
    auto_mod.addImport("websocket", ws_mod);


    const limbus_game_mod = b.addModule("neo_limbus_game", .{
        .root_source_file = b.path("games/limbus/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    limbus_game_mod.addImport("neo_automation", auto_mod);

    const flags = [_][]const u8{
        "-std=c11",
        "-DUNICODE",
        "-D_UNICODE",
        "-D_CRT_SECURE_NO_WARNINGS",
        "-D_WIN32_WINNT=0x0A00",
    };

    const agent_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/main.zig"),
        .link_libc = true,
    });
    agent_mod.addImport("neo_automation", auto_mod);
    agent_mod.addImport("neo_limbus_game", limbus_game_mod);
    agent_mod.addCSourceFiles(.{
        .files = &.{ "src/capture.c", "src/ipc.c", "src/framering.c", "src/win_input.c" },
        .flags = &flags,
    });
    for ([_][]const u8{ "user32", "gdi32", "advapi32", "ole32", "wtsapi32", "shell32", "ws2_32" }) |lib| {
        agent_mod.linkSystemLibrary(lib, .{});
    }

    const agent = b.addExecutable(.{
        .name = "neo-limbus-agent",
        .root_module = agent_mod,
    });
    agent.subsystem = .windows;
    b.installArtifact(agent);

    // Standalone HTTP automation server (useful for debugging outside agent)
    const srv_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/server_main.zig"),
        .link_libc = true,
    });
    srv_mod.addImport("neo_automation", auto_mod);
    srv_mod.addImport("neo_limbus_game", limbus_game_mod);
    srv_mod.addCSourceFiles(.{
        .files = &.{ "src/capture.c", "src/win_input.c" },
        .flags = &flags,
    });
    for ([_][]const u8{ "user32", "gdi32", "advapi32", "ole32", "wtsapi32", "shell32", "ws2_32" }) |lib| {
        srv_mod.linkSystemLibrary(lib, .{});
    }
    const srv = b.addExecutable(.{ .name = "limbus-automation-server", .root_module = srv_mod });
    srv.subsystem = .console;
    b.installArtifact(srv);

    // MCP server (stdio JSON-RPC, uses local session device)
    const mcp_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/mcp_main.zig"),
        .link_libc = true,
    });
    mcp_mod.addImport("neo_automation", auto_mod);
    mcp_mod.addImport("neo_limbus_game", limbus_game_mod);
    mcp_mod.addCSourceFiles(.{
        .files = &.{ "src/capture.c", "src/win_input.c" },
        .flags = &flags,
    });
    for ([_][]const u8{ "user32", "gdi32", "advapi32", "ole32", "wtsapi32", "shell32", "ws2_32" }) |lib| {
        mcp_mod.linkSystemLibrary(lib, .{});
    }
    const mcp_exe = b.addExecutable(.{ .name = "limbus-automation-mcp", .root_module = mcp_mod });
    mcp_exe.subsystem = .console;
    b.installArtifact(mcp_exe);

    // Lua task bundler tool
    const bl_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .root_source_file = b.path("tools/build_lua.zig"),
    });
    const bl_exe = b.addExecutable(.{ .name = "automation-build-lua", .root_module = bl_mod });
    const install_bl = b.addInstallArtifact(bl_exe, .{});
    b.getInstallStep().dependOn(&install_bl.step);

    const bl_run = b.addRunArtifact(bl_exe);
    bl_run.addArgs(&.{ "--game-root", "games/limbus" });
    const bl_step = b.step("build-lua", "Build Limbus Lua task bundles into games/limbus/<task>/dist");
    bl_step.dependOn(&bl_run.step);
    bl_run.addPassthruArgs();

    // Offline Lua smoke runner for Limbus tasks (no real game needed if mock frame dir used)
    const smoke_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("tools/lua_smoke.zig"),
        .link_libc = true,
    });
    smoke_mod.addImport("neo_automation", auto_mod);
    smoke_mod.addImport("neo_limbus_game", limbus_game_mod);
    smoke_mod.addCSourceFiles(.{
        .files = &.{ "src/capture.c", "src/win_input.c" },
        .flags = &flags,
    });
    for ([_][]const u8{ "user32", "gdi32", "advapi32", "ole32", "wtsapi32", "shell32", "ws2_32" }) |lib| {
        smoke_mod.linkSystemLibrary(lib, .{});
    }
    const smoke_exe = b.addExecutable(.{ .name = "limbus-lua-smoke", .root_module = smoke_mod });
    b.installArtifact(smoke_exe);
    // OpenCV shim prebuilt install (extended with TM_CCOEFF_NORMED + red-dot regions)
    var shim_dep_step: ?*std.Build.Step = null;
    if (enable_opencv) {
        const shim_install = b.addInstallBinFile(
            b.path("third_party/opencv-shim/prebuilt/automation_opencv_shim.dll"),
            "automation_opencv_shim.dll",
        );
        b.getInstallStep().dependOn(&shim_install.step);
        shim_dep_step = &shim_install.step;
    }

    const smoke_run = b.addRunArtifact(smoke_exe);
    smoke_run.step.dependOn(&install_bl.step);
    smoke_run.step.dependOn(&install_stb.step);
    smoke_run.step.dependOn(&install_lua.step);
    if (shim_dep_step) |s| smoke_run.step.dependOn(s);
    const smoke_step = b.step("lua-smoke", "Run an offline Limbus Lua task bundle");
    smoke_step.dependOn(&smoke_run.step);
    smoke_run.addPassthruArgs();

    // Offline AALC vision engine test
    const vt_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("tools/vision_test.zig"),
        .link_libc = true,
    });
    vt_mod.addImport("neo_automation", auto_mod);
    vt_mod.addImport("neo_limbus_game", limbus_game_mod);
    vt_mod.addCSourceFiles(.{
        .files = &.{ "src/capture.c", "src/win_input.c" },
        .flags = &flags,
    });
    for ([_][]const u8{ "user32", "gdi32", "advapi32", "ole32", "wtsapi32", "shell32", "ws2_32" }) |lib| {
        vt_mod.linkSystemLibrary(lib, .{});
    }
    const vt_exe = b.addExecutable(.{ .name = "limbus-vision-test", .root_module = vt_mod });
    b.installArtifact(vt_exe);
    const vt_run = b.addRunArtifact(vt_exe);
    vt_run.step.dependOn(&install_bl.step);
    vt_run.step.dependOn(&install_stb.step);
    if (shim_dep_step) |s| vt_run.step.dependOn(s);
    const vt_step = b.step("vision-test", "Run offline AALC template matching + OCR test");
    vt_step.dependOn(&vt_run.step);
    vt_run.addPassthruArgs();

    const run_step = b.step("run", "Run the agent");
    const run_cmd = b.addRunArtifact(agent);
    run_step.dependOn(&run_cmd.step);
}


