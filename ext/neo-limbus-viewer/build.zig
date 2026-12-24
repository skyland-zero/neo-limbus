const std = @import("std");

// Neo Limbus viewer: a plain Win32 top-level window hosting the Remote
// Desktop ActiveX control (AtlAxWin, WS_CHILD) in child-session mode.
//
// Zig 0.17 removed @cImport, and its std I/O APIs are still moving, so the
// viewer itself is C (compiled by Zig's bundled clang) with Zig driving the
// build. The RDP/COM part lives in rdp_shim.c; viewer.c owns the window,
// the stdin/stdout JSON protocol and the PrintWindow preview frames.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const flags = [_][]const u8{
        "-std=c11",
        "-DUNICODE",
        "-D_UNICODE",
        "-D_CRT_SECURE_NO_WARNINGS",
    };
    mod.addCSourceFiles(.{
        .files = &.{ "src/viewer.c", "src/rdp_shim.c" },
        .flags = &flags,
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
        mod.linkSystemLibrary(lib, .{});
    }

    const exe = b.addExecutable(.{
        .name = "neo-limbus-viewer",
        .root_module = mod,
    });
    // GUI subsystem: no console window when NSH starts the viewer.
    exe.subsystem = .windows;
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the viewer");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
}
