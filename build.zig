const std = @import("std");

// Neo Limbus workspace root (layout mirrors neo-fgo):
// - framework/: game-agnostic automation core ported from neo-fgo (Engine,
//   LuaJIT VM, OpenCV shim bindings, ONNXRuntime PP-OCRv4, HTTP REST/SSE, MCP).
// - games/limbus/: Limbus Company game package using AALC templates and tasks,
//   plus the in-session Win32 device (capture / IPC / frame ring / input).
// - tools/viewer/: standalone RDP child-session window (`neo-limbus-viewer.exe`).
// - ui/: NSH frontend (ui/native/neo-limbus-native hosts `neo-limbus.preview`).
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

    const win32_flags = [_][]const u8{
        "-std=c11",
        "-O2",
        "-DUNICODE",
        "-D_UNICODE",
        "-D_CRT_SECURE_NO_WARNINGS",
    };

    const addWin32Platform = struct {
        fn apply(mod: *std.Build.Module, include_ipc: bool, flags_ptr: []const []const u8) void {
            if (include_ipc) {
                mod.addCSourceFiles(.{
                    .files = &.{
                        "framework/platform/win32/capture.c",
                        "framework/platform/win32/ipc.c",
                        "framework/platform/win32/framering.c",
                        "framework/platform/win32/win_input.c",
                    },
                    .flags = flags_ptr,
                });
            } else {
                mod.addCSourceFiles(.{
                    .files = &.{
                        "framework/platform/win32/capture.c",
                        "framework/platform/win32/win_input.c",
                    },
                    .flags = flags_ptr,
                });
            }
            for ([_][]const u8{ "user32", "gdi32", "advapi32", "ole32", "wtsapi32", "shell32", "ws2_32", "winmm" }) |lib| {
                mod.linkSystemLibrary(lib, .{});
            }
        }
    }.apply;

    const agent_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("games/limbus/host/agent_main.zig"),
        .link_libc = true,
    });
    agent_mod.addImport("neo_automation", auto_mod);
    agent_mod.addImport("neo_limbus_game", limbus_game_mod);
    addWin32Platform(agent_mod, true, &win32_flags);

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
        .root_source_file = b.path("games/limbus/host/server_main.zig"),
        .link_libc = true,
    });
    srv_mod.addImport("neo_automation", auto_mod);
    srv_mod.addImport("neo_limbus_game", limbus_game_mod);
    addWin32Platform(srv_mod, false, &win32_flags);
    const srv = b.addExecutable(.{ .name = "limbus-automation-server", .root_module = srv_mod });
    srv.subsystem = .console;
    b.installArtifact(srv);

    // MCP server (stdio JSON-RPC, uses local session device)
    const mcp_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("games/limbus/host/mcp_main.zig"),
        .link_libc = true,
    });
    mcp_mod.addImport("neo_automation", auto_mod);
    mcp_mod.addImport("neo_limbus_game", limbus_game_mod);
    addWin32Platform(mcp_mod, false, &win32_flags);
    const mcp_exe = b.addExecutable(.{ .name = "limbus-automation-mcp", .root_module = mcp_mod });
    mcp_exe.subsystem = .console;
    b.installArtifact(mcp_exe);

    // Child-session viewer: plain Win32 top-level window hosting the Remote
    // Desktop ActiveX control (AtlAxWin) in child-session mode. Zig 0.17 has
    // no @cImport, so the viewer itself is C compiled by Zig's clang.
    const viewer_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    viewer_mod.addCSourceFiles(.{
        .files = &.{ "tools/viewer/src/viewer.c", "tools/viewer/src/rdp_shim.c" },
        .flags = &.{ "-std=c11", "-DUNICODE", "-D_UNICODE", "-D_CRT_SECURE_NO_WARNINGS" },
    });
    for ([_][]const u8{
        "user32",
        "gdi32",
        "ole32",
        "oleaut32",
        "advapi32",
        "crypt32",
        "bcrypt",
        "wtsapi32",
    }) |lib| {
        viewer_mod.linkSystemLibrary(lib, .{});
    }
    const viewer_exe = b.addExecutable(.{
        .name = "neo-limbus-viewer",
        .root_module = viewer_mod,
    });
    viewer_exe.subsystem = .windows;
    const install_viewer = b.addInstallArtifact(viewer_exe, .{});
    b.getInstallStep().dependOn(&install_viewer.step);
    const viewer_step = b.step("viewer", "Build only neo-limbus-viewer.exe");
    viewer_step.dependOn(&install_viewer.step);

    // Lua task bundler tool
    const bl_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .root_source_file = b.path("games/limbus/tools/build_lua.zig"),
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
        .root_source_file = b.path("games/limbus/tools/lua_smoke.zig"),
        .link_libc = true,
    });
    smoke_mod.addImport("neo_automation", auto_mod);
    smoke_mod.addImport("neo_limbus_game", limbus_game_mod);
    addWin32Platform(smoke_mod, false, &win32_flags);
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

    // Offline binary template pack builder (`limbus_templates.bin`)
    const bt_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .root_source_file = b.path("games/limbus/tools/build_templates.zig"),
        .link_libc = true,
    });
    bt_mod.addImport("neo_automation", auto_mod);
    bt_mod.addImport("neo_limbus_game", limbus_game_mod);
    const bt_exe = b.addExecutable(.{ .name = "automation-build-templates", .root_module = bt_mod });
    const install_bt = b.addInstallArtifact(bt_exe, .{});
    b.getInstallStep().dependOn(&install_bt.step);
    const bt_run = b.addRunArtifact(bt_exe);
    bt_run.step.dependOn(&install_stb.step);
    if (shim_dep_step) |s| bt_run.step.dependOn(s);
    const bt_step = b.step("build-templates", "Pack Limbus PNG templates into games/limbus/assets/limbus_templates.bin");
    bt_step.dependOn(&bt_run.step);
    bt_run.addPassthruArgs();

    // Offline AALC vision engine test
    const vt_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("games/limbus/tools/vision_test.zig"),
        .link_libc = true,
    });
    vt_mod.addImport("neo_automation", auto_mod);
    vt_mod.addImport("neo_limbus_game", limbus_game_mod);
    addWin32Platform(vt_mod, false, &win32_flags);
    const vt_exe = b.addExecutable(.{ .name = "limbus-vision-test", .root_module = vt_mod });
    b.installArtifact(vt_exe);
    const vt_run = b.addRunArtifact(vt_exe);
    vt_run.step.dependOn(&install_bl.step);
    vt_run.step.dependOn(&install_stb.step);
    if (shim_dep_step) |s| vt_run.step.dependOn(s);
    const vt_step = b.step("vision-test", "Run offline AALC template matching + OCR test");
    vt_step.dependOn(&vt_run.step);
    vt_run.addPassthruArgs();

    // Offline Lua module check (no device, no task runtime; dev/lua_check.zig).
    const lc_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("dev/lua_check.zig"),
        .link_libc = true,
    });
    lc_mod.addImport("neo_automation", auto_mod);
    const lc_exe = b.addExecutable(.{ .name = "limbus-lua-check", .root_module = lc_mod });
    b.installArtifact(lc_exe);
    const lc_run = b.addRunArtifact(lc_exe);
    lc_run.step.dependOn(&install_lua.step);
    const lc_step = b.step("lua-check", "Run the offline Lua module check (dev/lua_check.zig; args: --entry <lua>)");
    lc_step.dependOn(&lc_run.step);
    lc_run.addPassthruArgs();

    const run_step = b.step("run", "Run the agent");
    const run_cmd = b.addRunArtifact(agent);
    run_step.dependOn(&run_cmd.step);

    // Pure-Zig humanizer unit tests
    const hum_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("framework/input/humanizer.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_hum_tests = b.addRunArtifact(hum_tests);
    const hum_test_step = b.step("test-humanizer", "Run unit tests for framework/input/humanizer.zig");
    hum_test_step.dependOn(&run_hum_tests.step);

    // Offline trajectory visualization report generator
    const viz_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("tools/humanizer_viz.zig"),
        .link_libc = true,
    });
    viz_mod.addImport("neo_automation", auto_mod);
    addWin32Platform(viz_mod, false, &win32_flags);
    const viz_exe = b.addExecutable(.{ .name = "humanizer-viz", .root_module = viz_mod });
    b.installArtifact(viz_exe);
    const viz_run = b.addRunArtifact(viz_exe);
    const viz_step = b.step("humanizer-viz", "Generate offline HTML/SVG humanized trajectory report");
    viz_step.dependOn(&viz_run.step);
    viz_run.addPassthruArgs();
}


