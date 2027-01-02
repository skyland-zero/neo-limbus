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
    const strip = b.option(bool, "strip", "Strip debug symbols") orelse false;
    const enable_debug_logs = b.option(bool, "debug-logs", "Include debug/timing logs (default: true; release packaging passes -Ddebug-logs=false)") orelse true;
    const build_options = b.addOptions();
    build_options.addOption(bool, "ort", false);
    build_options.addOption(bool, "opencv", enable_opencv);
    build_options.addOption(bool, "debug_logs", enable_debug_logs);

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

    const build_options_mod = build_options.createModule();
    const auto_mod = b.addModule("neo_automation", .{
        .root_source_file = b.path("framework/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    auto_mod.addImport("build_options", build_options_mod);
    auto_mod.addImport("websocket", ws_mod);


    const limbus_game_mod = b.addModule("neo_limbus_game", .{
        .root_source_file = b.path("games/limbus/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    limbus_game_mod.addImport("neo_automation", auto_mod);
    limbus_game_mod.addImport("build_options", build_options_mod);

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
        .strip = strip,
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
        .strip = strip,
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
        .strip = strip,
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
        .strip = strip,
        .link_libc = true,
    });
    viewer_mod.addCSourceFiles(.{
        .files = &.{ "tools/viewer/src/viewer.c", "tools/viewer/src/rdp_shim.c" },
        .flags = &.{ "-std=c11", "-DUNICODE", "-D_UNICODE", "-D_CRT_SECURE_NO_WARNINGS" },
    });
    viewer_mod.addWin32ResourceFile(.{ .file = b.path("tools/viewer/viewer.rc") });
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
    const bl_step = b.step("build-lua", "Build Limbus Lua task bundles into games/limbus/dist");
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

    // Pure-Zig catalog/preset generators (zero Python dependencies).
    const team_code_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/core/team_code.zig"),
        .target = target,
        .optimize = optimize,
    });

    const gen_cat_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/gen_ui_catalog.zig"),
        .target = target,
        .optimize = optimize,
    });
    const gen_cat_exe = b.addExecutable(.{ .name = "limbus-gen-ui-catalog", .root_module = gen_cat_mod });
    const gen_cat_run = b.addRunArtifact(gen_cat_exe);
    gen_cat_run.addPassthruArgs();
    const gen_cat_step = b.step("gen-ui-catalog", "Generate ui/src/catalog.generated.ts from games/limbus/tables/*.tsv");
    gen_cat_step.dependOn(&gen_cat_run.step);

    const gen_pre_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/gen_ui_presets.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "team_code", .module = team_code_mod }},
    });
    const gen_pre_exe = b.addExecutable(.{ .name = "limbus-gen-ui-presets", .root_module = gen_pre_mod });
    const gen_pre_run = b.addRunArtifact(gen_pre_exe);
    gen_pre_run.addPassthruArgs();
    const gen_pre_step = b.step("gen-ui-presets", "Validate team presets/routes JSON and generate ui/src/presets.generated.ts");
    gen_pre_step.dependOn(&gen_pre_run.step);

    const gen_routes_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/gen_routes_lua.zig"),
        .target = target,
        .optimize = optimize,
    });
    const gen_routes_exe = b.addExecutable(.{ .name = "limbus-gen-routes-lua", .root_module = gen_routes_mod });
    const gen_routes_run = b.addRunArtifact(gen_routes_exe);
    gen_routes_run.addPassthruArgs();
    const gen_routes_step = b.step("gen-routes-lua", "Generate games/limbus/shared/mirror/routes_data.lua from tables/mirror_routes.json");
    gen_routes_step.dependOn(&gen_routes_run.step);

    const gen_col_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/gen_collection_lua.zig"),
        .target = target,
        .optimize = optimize,
    });
    const gen_col_exe = b.addExecutable(.{ .name = "limbus-gen-collection-lua", .root_module = gen_col_mod });
    const gen_col_run = b.addRunArtifact(gen_col_exe);
    gen_col_run.addPassthruArgs();
    const gen_col_step = b.step("gen-collection-lua", "Generate games/limbus/shared/collection/catalog_data.lua from games/limbus/tables/*.tsv");
    gen_col_step.dependOn(&gen_col_run.step);

    const fetch_cat_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/fetch_catalog.zig"),
        .target = target,
        .optimize = optimize,
    });
    const fetch_cat_exe = b.addExecutable(.{ .name = "limbus-fetch-catalog", .root_module = fetch_cat_mod });
    const fetch_cat_run = b.addRunArtifact(fetch_cat_exe);
    fetch_cat_run.addPassthruArgs();
    const fetch_cat_step = b.step("fetch-catalog", "Fetch Limbus metadata TSV tables and WebP catalog assets via curl.exe");
    fetch_cat_step.dependOn(&fetch_cat_run.step);

    // Pure-Zig uncompressed indexed catalog pack (`limbus_catalog.bin`).
    const catalog_pack_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/core/catalog_pack.zig"),
        .target = target,
        .optimize = optimize,
    });
    const bcp_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/build_catalog_pack.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .imports = &.{.{ .name = "catalog_pack", .module = catalog_pack_mod }},
    });
    const bcp_exe = b.addExecutable(.{ .name = "limbus-build-catalog-pack", .root_module = bcp_mod });
    const bcp_run = b.addRunArtifact(bcp_exe);
    bcp_run.addPassthruArgs();
    const bcp_step = b.step("build-catalog-pack", "Pack games/limbus/assets/catalog WebP/PNG assets into limbus_catalog.bin");
    bcp_step.dependOn(&bcp_run.step);

    const cp_tests = b.addTest(.{ .root_module = catalog_pack_mod });
    const cp_test_run = b.addRunArtifact(cp_tests);
    const cp_test_step = b.step("test-catalog-pack", "Run unit tests for games/limbus/core/catalog_pack.zig");
    cp_test_step.dependOn(&cp_test_run.step);

    // Pure-Zig E.G.O Gift icon fetcher, packer (`limbus_gifts.bin` / NLGIFT01), and masked NCC tests.
    const fetch_gifts_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/fetch_gifts.zig"),
        .target = target,
        .optimize = optimize,
    });
    const fetch_gifts_exe = b.addExecutable(.{ .name = "limbus-fetch-gifts", .root_module = fetch_gifts_mod });
    const fetch_gifts_run = b.addRunArtifact(fetch_gifts_exe);
    fetch_gifts_run.addPassthruArgs();
    const fetch_gifts_step = b.step("fetch-gifts", "Fetch E.G.O Gift metadata TSV and transparent 256x256 WebP icons");
    fetch_gifts_step.dependOn(&fetch_gifts_run.step);

    const bgp_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/build_gifts_pack.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .imports = &.{.{ .name = "neo_automation", .module = auto_mod }},
    });
    const bgp_exe = b.addExecutable(.{ .name = "limbus-build-gifts-pack", .root_module = bgp_mod });
    const bgp_run = b.addRunArtifact(bgp_exe);
    bgp_run.step.dependOn(&install_stb.step);
    bgp_run.addPassthruArgs();
    const bgp_step = b.step("build-gifts-pack", "Pack E.G.O Gift WebP icons into limbus_gifts.bin (NLGIFT01)");
    bgp_step.dependOn(&bgp_run.step);

    const bpp_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/build_portraits_pack.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .imports = &.{.{ .name = "neo_automation", .module = auto_mod }},
    });
    const bpp_exe = b.addExecutable(.{ .name = "limbus-build-portraits-pack", .root_module = bpp_mod });
    const bpp_run = b.addRunArtifact(bpp_exe);
    bpp_run.step.dependOn(&install_stb.step);
    bpp_run.addPassthruArgs();
    const bpp_step = b.step("build-portraits-pack", "Pack identity/sinner WebP portraits into limbus_portraits.bin (NLGIFT01)");
    bpp_step.dependOn(&bpp_run.step);

    const gen_dict_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/gen_ocr_dict.zig"),
        .target = target,
        .optimize = optimize,
    });
    const gen_dict_exe = b.addExecutable(.{ .name = "limbus-gen-ocr-dict", .root_module = gen_dict_mod });
    const gen_dict_run = b.addRunArtifact(gen_dict_exe);
    gen_dict_run.addPassthruArgs();
    const gen_dict_step = b.step("gen-ocr-dict", "Generate games/limbus/shared/mirror/ocr_dict_data.lua from TSV metadata");
    gen_dict_step.dependOn(&gen_dict_run.step);

    const gen_rec_mod = b.createModule(.{
        .root_source_file = b.path("games/limbus/tools/gen_recipes_lua.zig"),
        .target = target,
        .optimize = optimize,
    });
    const gen_rec_exe = b.addExecutable(.{ .name = "limbus-gen-recipes-lua", .root_module = gen_rec_mod });
    const gen_rec_run = b.addRunArtifact(gen_rec_exe);
    gen_rec_run.addPassthruArgs();
    const gen_rec_step = b.step("gen-recipes-lua", "Generate games/limbus/shared/mirror/recipes_data.lua from tables/ego_gift_recipes.tsv");
    gen_rec_step.dependOn(&gen_rec_run.step);

    const gifts_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("framework/vision/gifts.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const gifts_test_run = b.addRunArtifact(gifts_tests);
    const gifts_test_step = b.step("test-gifts", "Run unit tests for framework/vision/gifts.zig");
    gifts_test_step.dependOn(&gifts_test_run.step);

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

    // NEOA ADB helper protocol/client unit tests
    const adb_helper_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("framework/adb_helper_test.zig"),
        }),
    });
    const run_adb_helper_tests = b.addRunArtifact(adb_helper_tests);
    run_adb_helper_tests.has_side_effects = true;
    const adb_helper_test_step = b.step("test-adb-helper", "Run NEOA ADB helper protocol/client unit tests");
    adb_helper_test_step.dependOn(&run_adb_helper_tests.step);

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

    // updater 核心模块（std-only，供后端更新服务与 Zig 安装/更新工具共享）。
    const updater_core_mod = b.addModule("updater_core", .{
        .root_source_file = b.path("framework/updater/core.zig"),
        .target = target,
        .optimize = optimize,
    });
    const updater_manifest_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("framework/updater/manifest.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const updater_patch_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("framework/updater/patch.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const updater_config_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("framework/updater/config.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_upd_manifest_tests = b.addRunArtifact(updater_manifest_tests);
    const run_upd_patch_tests = b.addRunArtifact(updater_patch_tests);
    const run_upd_config_tests = b.addRunArtifact(updater_config_tests);
    const updater_test_step = b.step("test-updater", "Run unit tests for updater config, manifest, and NFPCH01 patch engine");
    updater_test_step.dependOn(&run_upd_manifest_tests.step);
    updater_test_step.dependOn(&run_upd_patch_tests.step);
    updater_test_step.dependOn(&run_upd_config_tests.step);

    // release-tool：Ed25519 密钥/签名、NFPKG 打包、安装包载荷拼接、版本文件生成。
    const release_tool_mod = b.createModule(.{
        .root_source_file = b.path("tools/release_tool.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{.{ .name = "updater_core", .module = updater_core_mod }},
    });
    const release_tool_exe = b.addExecutable(.{
        .name = "automation-release-tool",
        .root_module = release_tool_mod,
    });
    const install_release_tool = b.addInstallArtifact(release_tool_exe, .{});
    const release_tool_step = b.step("release-tool", "Build automation-release-tool (installer/release helper)");
    release_tool_step.dependOn(&install_release_tool.step);

    // 安装器 / 更新助手 / 启动器共用 Win32 小工具模块（用户态 GUI，不依赖 libc）。
    const tool_common_mod = b.addModule("tool_common", .{
        .root_source_file = b.path("tools/common/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const updater_tool_mod = b.createModule(.{
        .root_source_file = b.path("tools/updater/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{.{ .name = "tool_common", .module = tool_common_mod }},
    });
    inline for (.{ "user32", "gdi32", "comctl32", "shell32", "ole32", "advapi32", "dwmapi", "gdiplus", "ntdll" }) |lib| {
        updater_tool_mod.linkSystemLibrary(lib, .{});
    }
    updater_tool_mod.addWin32ResourceFile(.{ .file = b.path("tools/common/app.rc") });
    const updater_tool_exe = b.addExecutable(.{
        .name = "automation-updater",
        .root_module = updater_tool_mod,
    });
    updater_tool_exe.subsystem = .windows;
    const install_updater_tool = b.addInstallArtifact(updater_tool_exe, .{});
    const updater_tool_step = b.step("updater-tool", "Build automation-updater.exe (Win32 updater/uninstaller helper)");
    updater_tool_step.dependOn(&install_updater_tool.step);

    const installer_tool_mod = b.createModule(.{
        .root_source_file = b.path("tools/installer/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{
            .{ .name = "tool_common", .module = tool_common_mod },
            .{ .name = "updater_core", .module = updater_core_mod },
        },
    });
    inline for (.{ "user32", "gdi32", "comctl32", "shell32", "ole32", "advapi32", "dwmapi", "gdiplus", "ntdll" }) |lib| {
        installer_tool_mod.linkSystemLibrary(lib, .{});
    }
    installer_tool_mod.addWin32ResourceFile(.{ .file = b.path("tools/common/app.rc") });
    const installer_tool_exe = b.addExecutable(.{
        .name = "automation-installer",
        .root_module = installer_tool_mod,
    });
    installer_tool_exe.subsystem = .windows;
    const install_installer_tool = b.addInstallArtifact(installer_tool_exe, .{});
    const installer_tool_step = b.step("installer-tool", "Build automation-installer.exe (Win32 self-extracting installer stub)");
    installer_tool_step.dependOn(&install_installer_tool.step);

    const installer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/installer/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "tool_common", .module = tool_common_mod },
                .{ .name = "updater_core", .module = updater_core_mod },
            },
        }),
    });
    inline for (.{ "user32", "gdi32", "comctl32", "shell32", "ole32", "advapi32", "dwmapi", "gdiplus", "ntdll" }) |lib| {
        installer_tests.root_module.linkSystemLibrary(lib, .{});
    }
    const run_installer_tests = b.addRunArtifact(installer_tests);
    const installer_test_step = b.step("test-installer", "Run unit tests for installer target validation, semver, CLI args, and footer parsing");
    installer_test_step.dependOn(&run_installer_tests.step);

    const launcher_mod = b.createModule(.{
        .root_source_file = b.path("tools/launcher/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{.{ .name = "tool_common", .module = tool_common_mod }},
    });
    inline for (.{ "user32", "gdi32", "comctl32", "shell32", "ole32", "advapi32", "ws2_32", "ntdll" }) |lib| {
        launcher_mod.linkSystemLibrary(lib, .{});
    }
    launcher_mod.addWin32ResourceFile(.{ .file = b.path("tools/common/app.rc") });
    const launcher_exe = b.addExecutable(.{
        .name = "automation-launcher",
        .root_module = launcher_mod,
    });
    launcher_exe.subsystem = .windows;
    const install_launcher = b.addInstallArtifact(launcher_exe, .{});
    const launcher_tool_step = b.step("launcher-tool", "Build automation-launcher.exe (starts backend + NSH UI)");
    launcher_tool_step.dependOn(&install_launcher.step);
}


