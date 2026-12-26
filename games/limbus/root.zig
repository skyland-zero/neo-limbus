//! Limbus Company game package entry point for the ported automation framework.

const std = @import("std");
const automation = @import("neo_automation");
const WinDevice = automation.device_win.WinDevice;
const limbus_engine_mod = @import("core/limbus_engine.zig");
const lua_engine = @import("core/lua_engine.zig");
pub const template_pack = @import("core/template_pack.zig");
pub const enemy_skill_detector = @import("core/enemy_skill_detector.zig");

pub const device_win = automation.device_win;
pub const engine = limbus_engine_mod;
pub const runner = lua_engine;

pub const default_exe: [*:0]const u8 = "LimbusCompany.exe";
pub const window_class_hint: [*:0]const u8 = "UnityWndClass";
pub const window_title_hint: [*:0]const u8 = "LimbusCompany";
/// Limbus Company (Unity) accepts SendInput mouse clicks and PostMessage keys,
/// while rejecting PostMessage clicks. Keep the policy in the game package.
pub const input_policy: automation.device_win.InputPolicy = .{
    .mouse = .send_input,
    .key = .post_message,
};

/// Resolves OCR directory for both deployed (`<game_dir>/assets/ocr`) and
/// workspace (`<repo>/assets/ocr`) layouts without duplicating OCR models.
pub fn resolveOcrDir(alloc: std.mem.Allocator, io: std.Io, game_dir: []const u8) ![]u8 {
    const cwd = std.Io.Dir.cwd();
    const local = try std.fs.path.join(alloc, &.{ game_dir, "assets", "ocr" });
    if (cwd.access(io, local, .{})) |_| return local else |_| alloc.free(local);
    const parent = try std.fs.path.join(alloc, &.{ game_dir, "..", "..", "assets", "ocr" });
    if (cwd.access(io, parent, .{})) |_| return parent else |_| alloc.free(parent);
    return alloc.dupe(u8, "assets/ocr");
}

pub const GameRuntime = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    device: *WinDevice,
    limbus_engine: *limbus_engine_mod.Engine,
    game_dir: []u8,
    lua_root: []u8,
    task_ctx: ?*automation.context.Context = null,
    task_token_ptr: *automation.context.CancelToken = undefined,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, game_dir: []const u8, image_root: []const u8, ocr_dir: []const u8) !*GameRuntime {
        const self = try allocator.create(GameRuntime);
        errdefer allocator.destroy(self);
        const dev = try allocator.create(WinDevice);
        errdefer allocator.destroy(dev);
        dev.* = .{
            .target_exe = default_exe,
            .window_class_hint = window_class_hint,
            .window_title_hint = window_title_hint,
            .input_policy = input_policy,
        };

        const lim_eng = try limbus_engine_mod.Engine.init(allocator, io, image_root, ocr_dir);
        errdefer lim_eng.deinit();

        self.* = .{
            .allocator = allocator,
            .io = io,
            .device = dev,
            .limbus_engine = lim_eng,
            .game_dir = try allocator.dupe(u8, game_dir),
            .lua_root = try allocator.dupe(u8, game_dir),
        };
        return self;
    }

    pub fn deinit(self: *GameRuntime) void {
        self.limbus_engine.deinit();
        self.allocator.free(self.game_dir);
        self.allocator.free(self.lua_root);
        self.allocator.destroy(self.device);
        self.allocator.destroy(self);
    }
};

var g_rt: ?*GameRuntime = null;
var g_cancel_token: automation.context.CancelToken = .{};

fn runLuaTask(entry_ptr: *anyopaque, ctx: *automation.context.Context, task_id: []const u8, opts_json: []const u8) void {
    _ = entry_ptr;
    const rt = g_rt orelse {
        ctx.log("error", "Limbus runtime not initialized");
        return;
    };
    const alloc = std.heap.smp_allocator;
    // Preload AALC mouse_action_interval into click interval.
    const outcome = lua_engine.runTask(alloc, rt.io, ctx, rt.limbus_engine, rt.lua_root, rt.game_dir, task_id, opts_json);
    const msg = std.fmt.allocPrint(alloc, "任务 {s} 结束: {s}", .{ task_id, @tagName(outcome) }) catch null;
    if (msg) |m| {
        defer alloc.free(m);
        ctx.log(if (outcome == .done) "info" else "warn", m);
    }
}

/// Registers custom device, scans Lua tasks from `<game_dir>/*/dist/*.json`.
pub fn installWithRuntime(host: *automation.GameHost, rt: *GameRuntime) void {
    g_rt = rt;
    const eng = host.engine;
    eng.custom_device = rt.device.asDevice();
    eng.setLuaTasksDir(rt.game_dir);
    rt.device.humanizer = eng.humanizer;
    rt.limbus_engine.setHumanizer(eng.humanizer);
    rt.device.applyInputPolicy();

    const defs = lua_engine.scanTaskDefs(rt.allocator, rt.io, rt.game_dir) catch return;
    for (defs) |d| {
        host.registerTask(.{
            .def = d,
            .phase = if (d.phase.len > 0) d.phase else "Limbus",
            .run = runLuaTask,
        });
    }
}

/// Minimal entry if called without prebuilt GameRuntime.
pub fn install(host: *automation.GameHost) void {
    _ = host;
}
