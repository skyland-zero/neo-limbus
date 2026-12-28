//! Limbus Company game package entry point for the ported automation framework.

const std = @import("std");
const automation = @import("neo_automation");
const WinDevice = automation.device_win.WinDevice;
const limbus_engine_mod = @import("core/limbus_engine.zig");
const lua_engine = @import("core/lua_engine.zig");
pub const template_pack = @import("core/template_pack.zig");
pub const catalog_pack = @import("core/catalog_pack.zig");
pub const enemy_skill_detector = @import("core/enemy_skill_detector.zig");
pub const team_code = @import("core/team_code.zig");
pub const http_routes = @import("core/limbus_http_routes.zig");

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
    ui_settings: ?*automation.ui_settings.Store = null,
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

fn parseOptInt(val: std.json.Value) ?i32 {
    return switch (val) {
        .integer => |n| @intCast(std.math.clamp(n, -1_000_000, 1_000_000)),
        .float => |f| @intFromFloat(std.math.clamp(@round(f), -1_000_000.0, 1_000_000.0)),
        .string => |s| std.fmt.parseInt(i32, std.mem.trim(u8, s, " \t\r\n"), 10) catch null,
        else => null,
    };
}

fn loadTimingOverrides(rt: *GameRuntime, alloc: std.mem.Allocator) void {
    rt.limbus_engine.default_screenshot_interval_ms = null;
    rt.limbus_engine.default_mouse_action_interval_ms = null;
    rt.limbus_engine.default_mouse_down_duration_ms = null;
    const store = rt.ui_settings orelse return;
    const raw = store.readJson(alloc) catch return;
    defer alloc.free(raw);
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch return;
    defer parsed.deinit();
    if (parsed.value != .object) return;
    const o = parsed.value.object;
    if (o.get("screenshotIntervalMs")) |v| {
        if (parseOptInt(v)) |ms| {
            rt.limbus_engine.default_screenshot_interval_ms = std.math.clamp(ms, 50, 5000);
        }
    }
    if (o.get("mouseActionIntervalMs")) |v| {
        if (parseOptInt(v)) |ms| {
            const clamped = std.math.clamp(ms, 0, 5000);
            rt.limbus_engine.default_mouse_action_interval_ms = clamped;
            rt.limbus_engine.click_interval_ms = clamped;
        }
    }
    if (o.get("mouseDownDurationMs")) |v| {
        if (parseOptInt(v)) |ms| {
            if (ms > 0) {
                const clamped = std.math.clamp(ms, 70, 250);
                rt.limbus_engine.default_mouse_down_duration_ms = clamped;
                rt.limbus_engine.mouse_down_duration = @intCast(clamped);
                rt.limbus_engine.humanizer.setClickHoldOverrideMs(@floatFromInt(clamped));
                return;
            }
        }
    }
    rt.limbus_engine.mouse_down_duration = 0;
    rt.limbus_engine.humanizer.setClickHoldOverrideMs(null);
}

fn runLuaTask(entry_ptr: *anyopaque, ctx: *automation.context.Context, task_id: []const u8, opts_json: []const u8) void {
    _ = entry_ptr;
    const rt = g_rt orelse {
        ctx.log("error", "Limbus runtime not initialized");
        return;
    };
    const alloc = std.heap.smp_allocator;
    // Preload AALC-style intervals from ui_settings.json before starting Lua.
    loadTimingOverrides(rt, alloc);
    defer if (rt.limbus_engine.stats_store) |ss| ss.clearLive();
    const outcome = lua_engine.runTask(alloc, rt.io, ctx, rt.limbus_engine, rt.lua_root, rt.game_dir, task_id, opts_json);
    const msg = std.fmt.allocPrint(alloc, "任务 {s} 结束: {s}", .{ task_id, @tagName(outcome) }) catch null;
    if (msg) |m| {
        defer alloc.free(m);
        ctx.log(if (outcome == .done) "info" else "warn", m);
    }
}

fn onDeviceSelected(ptr: *anyopaque, serial: []const u8) void {
    const rt: *GameRuntime = @ptrCast(@alignCast(ptr));
    if (std.mem.eql(u8, serial, "win:session")) {
        rt.limbus_engine.setTargetPc();
        return;
    }
    if (std.mem.startsWith(u8, serial, "mumu:")) {
        const idx = automation.device_mumu.parseInstanceSerial(serial) orelse 0;
        rt.limbus_engine.setTargetMumu(idx);
        return;
    }
    if (std.mem.lastIndexOfScalar(u8, serial, ':')) |colon| {
        const host_part = serial[0..colon];
        const port_part = serial[colon + 1 ..];
        if (std.fmt.parseInt(i32, port_part, 10)) |port| {
            if (port > 0 and port <= 65535) {
                rt.limbus_engine.setTargetAdb(if (host_part.len > 0) host_part else "127.0.0.1", port);
                return;
            }
        } else |_| {}
    }
    // USB serial（例如 R5CT...）不能按 host:port 解析，必须单独分流到真机 ADB。
    rt.limbus_engine.setTargetAdbSerial(serial);
}

/// Registers custom device, scans Lua tasks from `<game_dir>/*/dist/*.json`.
pub fn installWithRuntime(host: *automation.GameHost, rt: *GameRuntime) void {
    g_rt = rt;
    http_routes.setGameDir(rt.game_dir);
    const eng = host.engine;
    eng.custom_device = rt.device.asDevice();
    eng.setLuaTasksDir(rt.game_dir);
    rt.device.humanizer = eng.humanizer;
    rt.limbus_engine.setHumanizer(eng.humanizer);
    rt.limbus_engine.stats_store = &eng.stats_store;
    rt.ui_settings = &eng.ui_settings;
    rt.device.applyInputPolicy();
    host.setLifecycle(.{
        .ptr = @ptrCast(rt),
        .on_device_selected = onDeviceSelected,
    });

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
