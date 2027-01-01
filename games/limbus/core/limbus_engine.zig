//! AALC-compatible template/OCR/color matching and input engine for Limbus Company.
//!
//! Implements the matching semantics of KIYI671/AhabAssistantLimbusCompany
//! (`module/automation/automation`, `utils/image_utils`, `utils/path_manager`):
//! - Template canvas is 2560x1440; gray-scaled by client_height/1440.
//! - `*_assets.png` templates carry their screen location as a black-canvas bbox:
//!   non-zero bbox is cropped and searched with +/-30px (`clam`) or +/-100px (`normal`)
//!   margin, or full screen (`aggressive`).
//! - Similarity is cv2.TM_CCOEFF_NORMED (higher is better; default threshold 0.8).
//! - Active path priority follows theme (`dark`/`default`) and language (`zh_cn`/`en`/`share`)
//!   with AALC's theme/language auto-detection and elimination.
//!
//! Performance optimizations:
//! - Stores native client BGRA directly from WGC/PrintWindow (no whole-frame BGRA->RGBA swizzle)
//!   and converts BGRA->GRAY in-place into `self.gray` (zero temp Mat / memcpy / bbox scan).
//! - Templates store only compact 1-channel grayscale (`CachedTmpl.gray`); `_assets.png` crops the
//!   non-black bbox BEFORE gray conversion & resizing.
//! - Single/multi template matching runs directly on 1-channel grayscale (`ocv_ccoeff_match*_gray`).
//! - Caches template path existence bitmasks (zero repeated filesystem `statFile` syscalls) and
//!   uses stack lookup keys (zero heap alloc on cache hits).
//! - Intra-frame single-match cache & intra-frame OCR cache keyed by `frame_seq`.
//! - Reusable `ocr_rgba_buf` converts only cropped OCR ROIs from BGRA->RGBA on demand.

const std = @import("std");
extern fn GetTickCount64() callconv(.winapi) u64;
const automation = @import("neo_automation");
const vision = automation.vision;
const stb_mod = automation.stb;
const ocr_mod = automation.ocr;
const ort_mod = automation.ort;
const win32 = automation.win32;
const humanizer_mod = automation.humanizer;
const template_pack = @import("template_pack.zig");
const device_mumu = automation.device_mumu;
const device_adb = automation.device_adb;
const device_mod = automation.device;
const feature_match = @import("feature_match.zig");
const battle_roster = @import("battle_roster.zig");

const window_class_hint: [*:0]const u8 = "UnityWndClass";
const window_title_hint: [*:0]const u8 = "LimbusCompany";
const game_package_name = "com.ProjectMoon.LimbusCompany";

var rng_state: u64 = 0x9E3779B97F4A7C15;
fn randBelow(bound: u32) u32 {
    rng_state ^= @as(u64, @intCast(GetTickCount64())) *% 0x9E3779B97F4A7C15;
    rng_state ^= rng_state << 13;
    rng_state ^= rng_state >> 7;
    rng_state ^= rng_state << 17;
    return @intCast((rng_state >> 32) % bound);
}

extern fn LoadLibraryExW(lpLibFileName: [*:0]const u16, hFile: ?*anyopaque, dwFlags: u32) ?*anyopaque;
extern fn GetModuleHandleW(lpModuleName: [*:0]const u16) ?*anyopaque;
extern fn GetProcAddress(hModule: *anyopaque, lpProcName: [*:0]const u8) usize;

const FnCcMatchGray = *const fn ([*]const u8, c_int, c_int, [*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, *f64, *c_int, *c_int) callconv(.c) c_int;
const FnCcMatchAllGray = *const fn ([*]const u8, c_int, c_int, [*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, f64, f64, c_int, [*]f64, [*]c_int, [*]c_int, *c_int) callconv(.c) c_int;
const FnCcMatchGrayF32 = *const fn ([*]const f32, c_int, c_int, [*]const f32, c_int, c_int, c_int, c_int, c_int, c_int, *f64, *c_int, *c_int) callconv(.c) c_int;
const FnCcMatchAllGrayF32 = *const fn ([*]const f32, c_int, c_int, [*]const f32, c_int, c_int, c_int, c_int, c_int, c_int, f64, f64, c_int, [*]f64, [*]c_int, [*]c_int, *c_int) callconv(.c) c_int;
const FnGaussianBlurF32 = *const fn ([*]const f32, c_int, c_int, [*]f32, c_int, f64) callconv(.c) c_int;
const FnResizeF32Area = *const fn ([*]const f32, c_int, c_int, [*]f32, c_int, c_int) callconv(.c) c_int;
const FnRedRegionsBgra = *const fn ([*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_int, f64, f64, c_int, c_int, c_int, [*]f64, [*]f64, [*]f64, *c_int) callconv(.c) c_int;
const FnToGray = *const fn ([*]const u8, c_int, c_int, [*]u8) callconv(.c) c_int;
const FnResizeGray = *const fn ([*]const u8, c_int, c_int, [*]u8, c_int, c_int) callconv(.c) c_int;

pub const ExtraCv = struct {
    cc_match_gray: FnCcMatchGray,
    cc_all_gray: FnCcMatchAllGray,
    red_regions_bgra: FnRedRegionsBgra,
    bgra_to_gray: FnToGray,
    rgba_to_gray: FnToGray,
    resize_gray: FnResizeGray,
    cc_match_gray_f32: ?FnCcMatchGrayF32 = null,
    cc_all_gray_f32: ?FnCcMatchAllGrayF32 = null,
    gaussian_blur_f32: ?FnGaussianBlurF32 = null,
    resize_f32_area: ?FnResizeF32Area = null,
};

const Theme = enum { dark, default };
const Lang = enum { zh_cn, en };

const CachedTmpl = struct {
    gray: []u8, // compact scaled 1-channel grayscale
    tw: i32,
    th: i32,
    coarse: []u8 = &.{}, // 1/4-scale grayscale for coarse-to-fine aggressive/multi search
    coarse_w: i32 = 0,
    coarse_h: i32 = 0,
    bbox: ?[4]i32 = null, // scaled full-canvas non-black bbox (x1,y1,x2,y2) for single-target search ROI
    orig_bbox: ?[4]i32 = null, // 1440-base non-black bbox (x1,y1,x2,y2)
    path_kind: u8 = 0, // bit0: dark, bit1: zh_cn (else en), bit2: share
    last_used: u64 = 0,
};

const max_cached_templates: usize = 96;
const max_cached_template_bytes: usize = 3 * 1024 * 1024;

const FrameMatchEntry = struct {
    tmpl: *const CachedTmpl,
    win: [4]i32,
    valid: bool,
    used_pyramid: bool,
    threshold: f64,
    x: i32,
    y: i32,
    score: f64,
};

const FrameOcrEntry = struct {
    rect: vision.Rect,
    scale_x100: u16,
    bin_thresh: f32,
    invert: bool,
    in_range: bool,
    range_low: u8,
    range_high: u8,
    lines: []Engine.OcrLine,
};

pub const Pos = struct { x: i32, y: i32 };
pub const ColorRegion = struct { x: i32, y: i32, area: f64 };
pub const InputType = enum { background, foreground, window_move };
pub const TargetMode = enum { pc, mumu, adb };

const SimState = struct {
    active: bool = false,
    connected: bool = false,
    kind: i32 = 0, // 0 = MuMu, 1 = host:port ADB, 2 = USB serial ADB
    adb_path: []u8 = &.{},
    host: []u8 = &.{},
    port: i32 = 0,
    mumu_index: i32 = 0,
    adb_serial: []u8 = &.{},
    paths: ?device_mumu.Paths = null,
    mumu: ?*device_mumu.MuMuDevice = null,
    adb: ?*device_adb.AdbDevice = null,
    img: vision.RgbaImage = .{ .width = 0, .height = 0, .pix = &.{} },
};

pub const Engine = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    exe_name: [:0]const u8 = "LimbusCompany.exe",
    image_root: []u8,
    pack_path: []u8 = &.{},
    pack: ?template_pack.LoadedPack = null,
    gifts_pack_path: []u8 = &.{},
    gifts_pack: ?automation.gifts.LoadedPack = null,
    gifts_pack_tried: bool = false,
    portraits_pack_path: []u8 = &.{},
    portraits_pack: ?automation.gifts.LoadedPack = null,
    portraits_pack_tried: bool = false,
    ocr_dir: []u8,
    stb: *const stb_mod.Api,
    cv: ExtraCv,
    ocr: ?*ort_mod.OrtOcr = null,
    ocr_disabled: bool = false,

    hwnd: ?*anyopaque = null,
    target_mode: TargetMode = .pc,
    target_mumu_index: i32 = 0,
    target_host_buf: [128]u8 = @splat(0),
    target_host_len: usize = 0,
    target_serial_buf: [160]u8 = @splat(0),
    target_serial_len: usize = 0,
    target_port: i32 = 0,
    sim: SimState = .{},
    bgra: []u8 = &.{}, // tightly packed top-down BGRA8
    gray: []u8 = &.{}, // tightly packed top-down 1-channel GRAY8
    quarter_gray: []u8 = &.{}, // lazily built 1/4-scale GRAY8 for coarse-to-fine pyramid search
    quarter_w: i32 = 0,
    quarter_h: i32 = 0,
    quarter_seq: u64 = 0,
    ocr_rgba_buf: []u8 = &.{}, // reusable RGBA scratch for cropped/full OCR
    w: i32 = 0,
    h: i32 = 0,
    has_frame: bool = false,
    offline_frame: bool = false,
    frame_seq: u64 = 0,
    last_wgc_seq: u64 = 0,
    last_wgc_new_ms: i64 = 0,
    last_stale_probe_ms: i64 = 0,
    wgc_probe_buf: []u8 = &.{},
    frame_ms: i64 = 0,

    // PathManager state
    is_dark_elim: bool = false,
    is_zh_cn_elim: bool = false,
    theme: ?Theme = null,
    lang: ?Lang = null,

    model: []u8,
    mutex: std.Io.Mutex = .init,
    last_click_ms: i64 = 0,
    click_interval_ms: i64 = 180,
    default_screenshot_interval_ms: ?i32 = null,
    default_mouse_action_interval_ms: ?i32 = null,
    default_mouse_down_duration_ms: ?i32 = null,
    input_type: InputType = .background,
    background_click: bool = true,
    restore_time_wall_ms: i64 = 0,
    mouse_down_duration: u32 = 0,
    owned_humanizer: *humanizer_mod.SharedHumanizer,
    humanizer: *humanizer_mod.SharedHumanizer,
    stats_store: ?*automation.stats_store.Store = null,
    cancel_token: ?*const automation.context.CancelToken = null,
    sim_err_buf: [512]u8 = undefined,
    sim_err_len: usize = 0,

    // Heap-allocated CachedTmpl pointers stay stable across map rehashes (safe as cache keys).
    templates: std.StringHashMap(*CachedTmpl),
    templates_bytes: usize = 0,
    template_clock: u64 = 0,
    // target -> 6-bit bitmask of which (theme, lang) asset files exist on disk.
    path_mask_cache: std.StringHashMap(u8),
    // target -> raw 1440-base non-black bbox (avoids loading duplicate 1440p templates at 1080p).
    bbox_cache: std.StringHashMap([4]i32),

    // Intra-frame single-match cache (keyed by stable *CachedTmpl + search window; reset on frame_seq change).
    match_cache: [128]FrameMatchEntry = undefined,
    match_cache_count: usize = 0,
    match_cache_seq: u64 = 0,

    // Intra-frame OCR cache (keyed by clamped crop Rect; cleared on frame_seq change or trimIdle).
    ocr_cache: [16]FrameOcrEntry = undefined,
    ocr_cache_count: usize = 0,
    ocr_cache_seq: u64 = 0,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, image_root: []const u8, ocr_dir: []const u8) !*Engine {
        const stb = stb_mod.get(allocator) orelse return error.StbUnavailable;
        // Ensure framework opencv_shim is loaded (also sets OpenCV threads = 1).
        _ = automation.opencv_shim.load(io, allocator, null) catch return error.OpenCvUnavailable;
        const shim_name16 = try std.unicode.utf8ToUtf16LeAllocZ(allocator, "automation_opencv_shim.dll");
        defer allocator.free(shim_name16);
        var lib = GetModuleHandleW(shim_name16.ptr);
        if (lib == null) {
            lib = LoadLibraryExW(shim_name16.ptr, null, 0);
        }
        const hm = lib orelse return error.OpenCvUnavailable;
        const f_cc_gray = GetProcAddress(hm, "ocv_ccoeff_match_gray");
        const f_cc_all_gray = GetProcAddress(hm, "ocv_ccoeff_match_all_gray");
        const f_red_bgra = GetProcAddress(hm, "ocv_red_dot_regions_bgra");
        const f_bgra_gray = GetProcAddress(hm, "ocv_bgra_to_gray");
        const f_rgba_gray = GetProcAddress(hm, "ocv_rgba_to_gray");
        const f_rg = GetProcAddress(hm, "ocv_resize_gray");
        if (f_cc_gray == 0 or f_cc_all_gray == 0 or f_red_bgra == 0 or f_bgra_gray == 0 or f_rgba_gray == 0 or f_rg == 0) {
            return error.OpenCvExtrasMissing;
        }
        const f_cc_gray_f32 = GetProcAddress(hm, "ocv_ccoeff_match_gray_f32");
        const f_cc_all_gray_f32 = GetProcAddress(hm, "ocv_ccoeff_match_all_gray_f32");
        const f_gblur_f32 = GetProcAddress(hm, "ocv_gaussian_blur_f32");
        const f_resize_f32_area = GetProcAddress(hm, "ocv_resize_f32_area");

        const self = try allocator.create(Engine);
        errdefer allocator.destroy(self);
        const owned_hum = try allocator.create(humanizer_mod.SharedHumanizer);
        errdefer allocator.destroy(owned_hum);
        owned_hum.* = humanizer_mod.SharedHumanizer.initRandom(io, humanizer_mod.Config.fromEnv(allocator));
        self.* = .{
            .allocator = allocator,
            .io = io,
            .image_root = try allocator.dupe(u8, image_root),
            .ocr_dir = try allocator.dupe(u8, ocr_dir),
            .stb = stb,
            .cv = .{
                .cc_match_gray = @ptrFromInt(f_cc_gray),
                .cc_all_gray = @ptrFromInt(f_cc_all_gray),
                .red_regions_bgra = @ptrFromInt(f_red_bgra),
                .bgra_to_gray = @ptrFromInt(f_bgra_gray),
                .rgba_to_gray = @ptrFromInt(f_rgba_gray),
                .resize_gray = @ptrFromInt(f_rg),
                .cc_match_gray_f32 = if (f_cc_gray_f32 != 0) @as(?FnCcMatchGrayF32, @ptrFromInt(f_cc_gray_f32)) else null,
                .cc_all_gray_f32 = if (f_cc_all_gray_f32 != 0) @as(?FnCcMatchAllGrayF32, @ptrFromInt(f_cc_all_gray_f32)) else null,
                .gaussian_blur_f32 = if (f_gblur_f32 != 0) @as(?FnGaussianBlurF32, @ptrFromInt(f_gblur_f32)) else null,
                .resize_f32_area = if (f_resize_f32_area != 0) @as(?FnResizeF32Area, @ptrFromInt(f_resize_f32_area)) else null,
            },
            .owned_humanizer = owned_hum,
            .humanizer = owned_hum,
            .templates = std.StringHashMap(*CachedTmpl).init(allocator),
            .path_mask_cache = std.StringHashMap(u8).init(allocator),
            .bbox_cache = std.StringHashMap([4]i32).init(allocator),
            .model = try allocator.dupe(u8, "clam"),
        };
        if (!isRawTemplatesEnv(allocator)) {
            if (template_pack.resolvePackPath(allocator, image_root)) |pp| {
                self.pack_path = pp;
                self.pack = template_pack.LoadedPack.openFile(allocator, io, pp) catch null;
            } else |_| {}
        }
        return self;
    }

    pub fn usingTemplatePack(self: *const Engine) bool {
        return self.pack != null;
    }

    pub fn deinit(self: *Engine) void {
        self.simDisconnect();
        self.clearOcrCache();
        self.clearTemplateCaches();
        self.templates.deinit();
        self.path_mask_cache.deinit();
        self.bbox_cache.deinit();
        if (self.pack) |*p| p.deinit(self.allocator);
        if (self.pack_path.len > 0) self.allocator.free(self.pack_path);
        if (self.gifts_pack) |*gp| gp.deinit(self.allocator);
        if (self.gifts_pack_path.len > 0) self.allocator.free(self.gifts_pack_path);
        if (self.portraits_pack) |*pp| pp.deinit(self.allocator);
        if (self.portraits_pack_path.len > 0) self.allocator.free(self.portraits_pack_path);
        self.allocator.free(self.image_root);
        self.allocator.free(self.ocr_dir);
        if (self.bgra.len > 0) self.allocator.free(self.bgra);
        if (self.gray.len > 0) self.allocator.free(self.gray);
        if (self.wgc_probe_buf.len > 0) self.allocator.free(self.wgc_probe_buf);
        if (self.quarter_gray.len > 0) self.allocator.free(self.quarter_gray);
        if (self.ocr_rgba_buf.len > 0) self.allocator.free(self.ocr_rgba_buf);
        if (self.ocr) |o| o.deinit();
        self.allocator.free(self.model);
        self.allocator.destroy(self.owned_humanizer);
        self.allocator.destroy(self);
    }

    pub fn setHumanizer(self: *Engine, h: *humanizer_mod.SharedHumanizer) void {
        self.humanizer = h;
        if (self.sim.mumu) |m| m.setHumanizer(h);
    }

    pub fn targetHost(self: *const Engine) []const u8 {
        if (self.target_host_len == 0) return "127.0.0.1";
        return self.target_host_buf[0..self.target_host_len];
    }

    pub fn targetSerial(self: *const Engine) []const u8 {
        return self.target_serial_buf[0..self.target_serial_len];
    }

    pub fn setTargetPc(self: *Engine) void {
        self.target_mode = .pc;
        self.target_mumu_index = 0;
        self.target_host_len = 0;
        self.target_serial_len = 0;
        self.target_port = 0;
        self.simDisconnect();
    }

    pub fn setTargetMumu(self: *Engine, idx: i32) void {
        self.target_mode = .mumu;
        self.target_mumu_index = idx;
        self.target_host_len = 0;
        self.target_serial_len = 0;
        self.target_port = 0;
        _ = self.simulatorConnect(0, "127.0.0.1", 0, idx, 120, "");
    }

    pub fn setTargetAdb(self: *Engine, host: []const u8, port: i32) void {
        self.target_mode = .adb;
        self.target_mumu_index = -1;
        const n = @min(host.len, self.target_host_buf.len);
        @memcpy(self.target_host_buf[0..n], host[0..n]);
        self.target_host_len = n;
        self.target_serial_len = 0;
        self.target_port = port;
        _ = self.simulatorConnect(1, host, port, -1, 120, "");
    }

    /// 真机 USB serial（以及按 serial 直接指定的 ADB 设备）；不走 adb connect。
    pub fn setTargetAdbSerial(self: *Engine, serial: []const u8) void {
        self.target_mode = .adb;
        self.target_mumu_index = -1;
        self.target_host_len = 0;
        self.target_port = 0;
        const n = @min(serial.len, self.target_serial_buf.len);
        @memcpy(self.target_serial_buf[0..n], serial[0..n]);
        self.target_serial_len = n;
        _ = self.simulatorConnectSerial(serial, "");
    }

    fn freeCachedTmpl(self: *Engine, t: *CachedTmpl) void {
        if (t.gray.len > 0) self.allocator.free(t.gray);
        if (t.coarse.len > 0) self.allocator.free(t.coarse);
        self.allocator.destroy(t);
    }

    fn clearLoadedTemplates(self: *Engine) void {
        self.match_cache_count = 0;
        var it = self.templates.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.freeCachedTmpl(entry.value_ptr.*);
        }
        self.templates.clearRetainingCapacity();
        self.templates_bytes = 0;
    }

    fn clearTemplateCaches(self: *Engine) void {
        self.clearLoadedTemplates();
        var pit = self.path_mask_cache.iterator();
        while (pit.next()) |entry| self.allocator.free(entry.key_ptr.*);
        self.path_mask_cache.clearRetainingCapacity();
        var bit = self.bbox_cache.iterator();
        while (bit.next()) |entry| self.allocator.free(entry.key_ptr.*);
        self.bbox_cache.clearRetainingCapacity();
    }

    fn evictTemplatesIfNeeded(self: *Engine) void {
        if (self.templates.count() < max_cached_templates and self.templates_bytes < max_cached_template_bytes) {
            return;
        }
        // Evict least-recently-used entries until comfortably under cap; reset match_cache
        // because match_cache references *const CachedTmpl pointers.
        self.match_cache_count = 0;
        const target_count = (max_cached_templates * 3) / 4;
        const target_bytes = (max_cached_template_bytes * 3) / 4;
        while (self.templates.count() > target_count or self.templates_bytes > target_bytes) {
            var oldest_key: ?[]const u8 = null;
            var oldest_used: u64 = std.math.maxInt(u64);
            var it = self.templates.iterator();
            while (it.next()) |entry| {
                const u = entry.value_ptr.*.last_used;
                if (u < oldest_used) {
                    oldest_used = u;
                    oldest_key = entry.key_ptr.*;
                }
            }
            const k = oldest_key orelse break;
            if (self.templates.fetchRemove(k)) |kv| {
                const sz = kv.value.gray.len + kv.value.coarse.len;
                self.templates_bytes -|= sz;
                self.allocator.free(kv.key);
                self.freeCachedTmpl(kv.value);
            } else break;
        }
    }

    fn reloadPack(self: *Engine) bool {
        self.clearTemplateCaches();
        if (self.pack) |*old| {
            old.deinit(self.allocator);
            self.pack = null;
        }
        if (self.pack_path.len == 0) return false;
        self.pack = template_pack.LoadedPack.openFile(self.allocator, self.io, self.pack_path) catch return false;
        return true;
    }

    fn clearOcrCache(self: *Engine) void {
        for (0..self.ocr_cache_count) |i| {
            self.freeOcrLines(self.ocr_cache[i].lines, self.allocator);
        }
        self.ocr_cache_count = 0;
        self.ocr_cache_seq = 0;
    }

    fn invalidateFrameCaches(self: *Engine) void {
        self.match_cache_count = 0;
        self.match_cache_seq = self.frame_seq;
        self.clearOcrCache();
        self.ocr_cache_seq = self.frame_seq;
    }

    pub fn setModel(self: *Engine, m: []const u8) void {
        if (std.mem.eql(u8, self.model, m)) return;
        const copy = self.allocator.dupe(u8, m) catch return;
        self.allocator.free(self.model);
        self.model = copy;
    }

    pub fn releaseAllRefs(self: *Engine) void {
        self.trimIdle();
    }

    /// Release frame buffers, template cache, OCR session, capture DIB/WGC, and working set when idle.
    pub fn trimIdle(self: *Engine) void {
        self.match_cache_count = 0;
        self.clearOcrCache();
        if (self.ocr_rgba_buf.len > 0) {
            self.allocator.free(self.ocr_rgba_buf);
            self.ocr_rgba_buf = &.{};
        }
        if (self.bgra.len > 0) {
            self.allocator.free(self.bgra);
            self.bgra = &.{};
        }
        if (self.gray.len > 0) {
            self.allocator.free(self.gray);
            self.gray = &.{};
        }
        if (self.quarter_gray.len > 0) {
            self.allocator.free(self.quarter_gray);
            self.quarter_gray = &.{};
            self.quarter_w = 0;
            self.quarter_h = 0;
            self.quarter_seq = 0;
        }
        self.has_frame = false;
        self.last_wgc_seq = 0;
        if (self.pack != null) {
            // Reloading from `.bin` is sub-millisecond; free cached template pixels while idle.
            self.clearLoadedTemplates();
        }
        if (self.ocr) |o| {
            // Unload idle ORT sessions (~45-60 MB) + worker threads; lazily recreated on next OCR call.
            o.deinit();
            self.ocr = null;
        }
        automation.opencv_shim.trimThreadScratch();
        win32.nlc_capture_trim_idle();
    }

    pub fn ensureOcrPub(self: *Engine) ?*ort_mod.OrtOcr {
        return self.ensureOcr();
    }

    fn ensureOcr(self: *Engine) ?*ort_mod.OrtOcr {
        if (self.ocr) |o| return o;
        if (self.ocr_disabled) return null;
        const o = ort_mod.OrtOcr.init(self.allocator, self.io, self.ocr_dir) catch {
            self.ocr_disabled = true;
            return null;
        };
        self.ocr = o;
        return o;
    }

    pub fn setInputType(self: *Engine, mode: []const u8) void {
        if (std.mem.eql(u8, mode, "foreground")) {
            self.input_type = .foreground;
        } else if (std.mem.eql(u8, mode, "window_move")) {
            self.input_type = .window_move;
        } else {
            self.input_type = .background;
        }
    }

    pub fn setBackgroundClick(self: *Engine, v: bool) void {
        self.background_click = v;
        if (!v) {
            // Upstream set_window_transparent forces transparent=False when background_click is off.
            if (self.hwnd) |h| _ = win32.wni_window_set_transparent(h, 0);
        }
    }

    fn clearBboxCache(self: *Engine) void {
        var bit = self.bbox_cache.iterator();
        while (bit.next()) |entry| self.allocator.free(entry.key_ptr.*);
        self.bbox_cache.clearRetainingCapacity();
    }

    pub fn clearImageCache(self: *Engine) void {
        self.clearBboxCache();
        self.match_cache_count = 0;
        self.clearOcrCache();
    }

    pub fn resetPaths(self: *Engine) void {
        self.is_dark_elim = false;
        self.is_zh_cn_elim = false;
        self.theme = null;
        self.lang = null;
        self.clearImageCache();
    }

    pub fn setTheme(self: *Engine, theme_s: []const u8) bool {
        const next: ?Theme = if (std.mem.eql(u8, theme_s, "dark")) .dark else if (std.mem.eql(u8, theme_s, "default")) .default else null;
        if (next == null or next == self.theme) return false;
        self.theme = next;
        self.clearImageCache();
        return true;
    }

    pub fn setLanguage(self: *Engine, lang_s: []const u8) bool {
        const next: ?Lang = if (std.mem.eql(u8, lang_s, "zh_cn")) .zh_cn else if (std.mem.eql(u8, lang_s, "en")) .en else null;
        if (next == null or next == self.lang) return false;
        self.lang = next;
        self.clearImageCache();
        return true;
    }

    pub fn eliminateDarkPaths(self: *Engine) bool {
        if (self.is_dark_elim) return false;
        self.is_dark_elim = true;
        self.clearImageCache();
        return true;
    }

    pub fn eliminateZhCnPaths(self: *Engine) bool {
        if (self.is_zh_cn_elim) return false;
        self.is_zh_cn_elim = true;
        if (self.lang == null or self.lang == .zh_cn) self.lang = .en;
        self.clearImageCache();
        return true;
    }

    // ---------------- Simulator (MuMu / generic ADB) ----------------

    fn setSimError(self: *Engine, comptime fmt: []const u8, args: anytype) void {
        if (std.fmt.bufPrint(&self.sim_err_buf, fmt, args)) |s| {
            self.sim_err_len = s.len;
        } else |_| {
            self.sim_err_len = 0;
        }
    }

    pub fn simLastError(self: *const Engine) []const u8 {
        return self.sim_err_buf[0..self.sim_err_len];
    }

    pub fn simDisconnect(self: *Engine) void {
        const s = &self.sim;
        if (s.mumu) |m| {
            m.deinit();
            s.mumu = null;
        }
        if (s.adb) |a| {
            a.deinit();
            s.adb = null;
        }
        if (s.adb_path.len > 0 and s.adb_serial.len > 0 and s.kind != 2) {
            device_adb.disconnectEndpoint(self.allocator, self.io, s.adb_path, s.adb_serial);
        }
        if (s.adb_path.len > 0) {
            self.allocator.free(s.adb_path);
            s.adb_path = &.{};
        }
        if (s.host.len > 0) {
            self.allocator.free(s.host);
            s.host = &.{};
        }
        if (s.adb_serial.len > 0) {
            self.allocator.free(s.adb_serial);
            s.adb_serial = &.{};
        }
        if (s.paths) |*p| {
            p.deinit(self.allocator);
            s.paths = null;
        }
        if (s.img.pix.len > 0) {
            self.allocator.free(s.img.pix);
            s.img = .{ .width = 0, .height = 0, .pix = &.{} };
        }
        s.connected = false;
        s.active = false;
    }

    fn simDevice(self: *Engine) ?device_mod.Device {
        const s = &self.sim;
        if (!s.active) return null;
        if (s.kind == 0) {
            if (s.mumu) |m| return m.asDevice();
        }
        if (s.adb) |a| return a.asDevice();
        if (s.mumu) |m| return m.asDevice();
        return null;
    }

    fn adbConnectOk(out: []const u8) bool {
        // adb prints "connected to ..." / "already connected to ..." on success,
        // "failed to connect" / "cannot connect" on failure.
        if (std.mem.indexOf(u8, out, "failed") != null) return false;
        if (std.mem.indexOf(u8, out, "cannot") != null) return false;
        return containsIgnoreCase(out, "connected");
    }

    pub fn simulatorConnect(self: *Engine, kind: i32, host_in: []const u8, port_in: i32, mumu_instance: i32, start_timeout: i32, adb_path_in: []const u8) bool {
        if (kind != 2) self.target_serial_len = 0;
        // Already connected with the same settings: avoid relaunching/waiting again.
        if (self.sim.active and self.sim.connected and self.sim.kind == kind) {
            var same = false;
            if (kind == 0) {
                var idx: i32 = 0;
                if (port_in == 0 and mumu_instance == -1) {
                    idx = 0;
                } else if (port_in != 0) {
                    if (port_in == 16384) {
                        idx = 0;
                    } else if (@mod(port_in - 16384, 32) == 0) {
                        idx = @divTrunc(port_in - 16384, 32);
                    } else {
                        idx = 0;
                    }
                } else if (mumu_instance != -1) {
                    idx = mumu_instance;
                }
                same = self.sim.mumu_index == idx;
            } else {
                const host = if (host_in.len > 0) host_in else "127.0.0.1";
                same = self.sim.port == port_in and std.mem.eql(u8, self.sim.host, host);
            }
            if (same and (adb_path_in.len == 0 or std.mem.eql(u8, self.sim.adb_path, adb_path_in))) return true;
        }
        self.simDisconnect();
        self.sim_err_len = 0;
        const alloc = self.allocator;
        const io = self.io;
        var adb_buf: []u8 = &.{};
        if (adb_path_in.len > 0) {
            adb_buf = alloc.dupe(u8, adb_path_in) catch {
                self.setSimError("内存不足", .{});
                return false;
            };
        } else if (automation.env.getAlloc(alloc, "AUTOMATION_ADB_PATH")) |env_v| {
            if (env_v.len > 0) {
                adb_buf = alloc.dupe(u8, env_v) catch {
                    alloc.free(env_v);
                    self.setSimError("内存不足", .{});
                    return false;
                };
            } else {
                adb_buf = alloc.dupe(u8, "adb") catch {
                    alloc.free(env_v);
                    self.setSimError("内存不足", .{});
                    return false;
                };
            }
            alloc.free(env_v);
        } else {
            adb_buf = alloc.dupe(u8, "adb") catch {
                self.setSimError("内存不足", .{});
                return false;
            };
        }

        if (kind == 0) {
            // MuMu: instance index derived from simulator_port first, then mumu_instance_number.
            var idx: i32 = 0;
            if (port_in == 0 and mumu_instance == -1) {
                idx = 0;
            } else if (port_in != 0) {
                if (port_in == 16384) {
                    idx = 0;
                } else if (@mod(port_in - 16384, 32) == 0) {
                    idx = @divTrunc(port_in - 16384, 32);
                } else {
                    idx = 0;
                }
            } else if (mumu_instance != -1) {
                idx = mumu_instance;
            }

            const paths_opt = device_mumu.findMuMuPaths(alloc, io) catch null;
            var paths = paths_opt orelse {
                alloc.free(adb_buf);
                self.setSimError("未找到 MuMu 模拟器安装路径（external_renderer_ipc.dll）", .{});
                return false;
            };

            device_mumu.launchInstance(alloc, io, paths.manager_exe, idx) catch {};
            const timeout_s: i32 = if (start_timeout > 0) @min(start_timeout, 600) else 120;
            var adb_port: i32 = 16384 + idx * 32;
            var waited: i32 = 0;
            while (waited <= timeout_s) : (waited += 1) {
                var is_running = false;
                if (device_mumu.listInstances(alloc, io, &paths)) |list| {
                    defer device_mumu.freeInstances(alloc, list);
                    for (list) |inst| {
                        if (inst.index == idx) {
                            if (inst.adb_port > 0) adb_port = inst.adb_port;
                            is_running = inst.running;
                            break;
                        }
                    }
                } else |_| {}
                if (is_running) break;
                if (waited < timeout_s) win32.nlc_sleep_ms(1000);
            }

            // external_renderer_ipc.dll may still be warming up right after `running` flips true.
            var mumu_opt: ?*device_mumu.MuMuDevice = null;
            var last_mumu_err: ?anyerror = null;
            var init_try: usize = 0;
            while (init_try < 10) : (init_try += 1) {
                if (device_mumu.MuMuDevice.init(alloc, io, &paths, idx)) |dev| {
                    mumu_opt = dev;
                    break;
                } else |err| {
                    last_mumu_err = err;
                    if (init_try + 1 < 10) win32.nlc_sleep_ms(1000);
                }
            }
            const mumu = mumu_opt orelse {
                paths.deinit(alloc);
                alloc.free(adb_buf);
                self.setSimError("无法连接 MuMu 实例 {d}: {s}", .{ idx, @errorName(last_mumu_err orelse error.DeviceUnavailable) });
                return false;
            };
            mumu.setHumanizer(self.humanizer);

            var serial_buf: [64]u8 = undefined;
            const serial = std.fmt.bufPrint(&serial_buf, "127.0.0.1:{d}", .{adb_port}) catch "127.0.0.1:16384";
            var adb_dev: ?*device_adb.AdbDevice = null;
            var attempt: usize = 0;
            while (attempt < 3) : (attempt += 1) {
                if (device_adb.connectEndpoint(alloc, io, adb_buf, serial)) |out| {
                    defer alloc.free(out);
                    if (adbConnectOk(out)) {
                        adb_dev = device_adb.AdbDevice.initNoHelper(alloc, io, adb_buf, serial) catch null;
                        break;
                    }
                } else |_| {}
                win32.nlc_sleep_ms(1000);
            }
            mumu.setAdb(adb_dev);

            const host_copy: []u8 = alloc.dupe(u8, "127.0.0.1") catch alloc.alloc(u8, 0) catch unreachable;
            const serial_copy: []u8 = alloc.dupe(u8, serial) catch alloc.alloc(u8, 0) catch unreachable;
            self.sim = .{
                .active = true,
                .connected = true,
                .kind = 0,
                .adb_path = adb_buf,
                .host = host_copy,
                .port = adb_port,
                .mumu_index = idx,
                .adb_serial = serial_copy,
                .paths = paths,
                .mumu = mumu,
                .adb = adb_dev,
            };
            return true;
        }

        const host = if (host_in.len > 0) host_in else "127.0.0.1";
        if (port_in <= 0 or port_in > 65535) {
            alloc.free(adb_buf);
            self.setSimError("模拟器端口无效: {d}", .{port_in});
            return false;
        }
        var endpoint_buf: [320]u8 = undefined;
        const endpoint = std.fmt.bufPrint(&endpoint_buf, "{s}:{d}", .{ host, port_in }) catch {
            alloc.free(adb_buf);
            self.setSimError("模拟器地址过长", .{});
            return false;
        };
        var connected = false;
        var attempt: usize = 0;
        while (attempt < 3) : (attempt += 1) {
            if (device_adb.connectEndpoint(alloc, io, adb_buf, endpoint)) |out| {
                defer alloc.free(out);
                if (adbConnectOk(out)) {
                    connected = true;
                    break;
                }
            } else |_| {}
            win32.nlc_sleep_ms(1000);
        }
        if (!connected) {
            alloc.free(adb_buf);
            self.setSimError("无法通过 ADB 连接模拟器 {s}", .{endpoint});
            return false;
        }
        const adb_dev = device_adb.AdbDevice.init(alloc, io, adb_buf, endpoint) catch {
            alloc.free(adb_buf);
            self.setSimError("内存不足", .{});
            return false;
        };
        const host_copy: []u8 = alloc.dupe(u8, host) catch alloc.alloc(u8, 0) catch unreachable;
        const serial_copy: []u8 = alloc.dupe(u8, endpoint) catch alloc.alloc(u8, 0) catch unreachable;
        self.sim = .{
            .active = true,
            .connected = true,
            .kind = kind,
            .adb_path = adb_buf,
            .host = host_copy,
            .port = port_in,
            .adb_serial = serial_copy,
            .adb = adb_dev,
        };
        return true;
    }

    /// 按 USB serial 直接连接 ADB 设备（不执行 adb connect）。
    pub fn simulatorConnectSerial(self: *Engine, serial: []const u8, adb_path_in: []const u8) bool {
        if (self.sim.active and self.sim.connected and self.sim.kind == 2) {
            const same = std.mem.eql(u8, self.sim.adb_serial, serial) and
                (adb_path_in.len == 0 or std.mem.eql(u8, self.sim.adb_path, adb_path_in));
            if (same) return true;
        }
        if (serial.len == 0) {
            self.setSimError("ADB 设备 serial 为空", .{});
            return false;
        }
        self.simDisconnect();
        self.sim_err_len = 0;
        const alloc = self.allocator;
        const io = self.io;

        var adb_buf: []u8 = &.{};
        if (adb_path_in.len > 0) {
            adb_buf = alloc.dupe(u8, adb_path_in) catch {
                self.setSimError("内存不足", .{});
                return false;
            };
        } else if (automation.env.getAlloc(alloc, "AUTOMATION_ADB_PATH")) |env_v| {
            if (env_v.len > 0) {
                adb_buf = alloc.dupe(u8, env_v) catch {
                    alloc.free(env_v);
                    self.setSimError("内存不足", .{});
                    return false;
                };
            } else {
                adb_buf = alloc.dupe(u8, "adb") catch {
                    alloc.free(env_v);
                    self.setSimError("内存不足", .{});
                    return false;
                };
            }
            alloc.free(env_v);
        } else {
            adb_buf = alloc.dupe(u8, "adb") catch {
                self.setSimError("内存不足", .{});
                return false;
            };
        }

        const adb_dev = device_adb.AdbDevice.init(alloc, io, adb_buf, serial) catch {
            alloc.free(adb_buf);
            self.setSimError("无法初始化 ADB 设备 {s}", .{serial});
            return false;
        };
        const host_copy: []u8 = alloc.dupe(u8, "") catch {
            adb_dev.deinit();
            alloc.free(adb_buf);
            self.setSimError("内存不足", .{});
            return false;
        };
        const serial_copy: []u8 = alloc.dupe(u8, serial) catch {
            adb_dev.deinit();
            alloc.free(adb_buf);
            alloc.free(host_copy);
            self.setSimError("内存不足", .{});
            return false;
        };
        self.sim = .{
            .active = true,
            .connected = true,
            .kind = 2,
            .adb_path = adb_buf,
            .host = host_copy,
            .port = 0,
            .mumu_index = -1,
            .adb_serial = serial_copy,
            .adb = adb_dev,
        };
        return true;
    }

    pub fn simulatorConnected(self: *const Engine) bool {
        return self.sim.active and self.sim.connected;
    }

    pub fn simulatorGameAlive(self: *Engine) bool {
        const adb = self.sim.adb orelse return false;
        const pkg = adb.foregroundPackage() catch return false;
        defer self.allocator.free(pkg);
        return std.mem.eql(u8, pkg, game_package_name);
    }

    pub fn simulatorWake(self: *Engine) bool {
        const dev = self.simDevice() orelse return false;
        return dev.wake() catch false;
    }

    pub fn simulatorKeepAwake(self: *Engine, enable: bool) bool {
        const dev = self.simDevice() orelse return false;
        return dev.keepAwake(enable) catch false;
    }

    pub fn simulatorStartGame(self: *Engine) bool {
        const adb = self.sim.adb orelse return false;
        if (self.simulatorGameAlive()) return true;
        _ = self.simulatorWake();
        adb.startAppPkg(game_package_name) catch return false;
        return true;
    }

    pub fn simulatorCloseApp(self: *Engine) bool {
        const adb = self.sim.adb orelse return false;
        adb.stopAppPkg(game_package_name) catch return false;
        return true;
    }

    pub fn simulatorShutdown(self: *Engine) bool {
        const s = &self.sim;
        if (s.kind == 2) return false;
        if (s.kind == 0) {
            if (s.paths) |*p| {
                device_mumu.shutdownInstance(self.allocator, self.io, p.manager_exe, s.mumu_index) catch return false;
                return true;
            }
            return false;
        }
        // BlueStacks / generic local emulator: close HD-Player.exe.
        const host = s.host;
        const local = host.len == 0 or std.mem.eql(u8, host, "127.0.0.1") or std.mem.eql(u8, host, "localhost") or std.mem.eql(u8, host, "::1");
        if (!local) return false;
        _ = win32.wni_kill_process("HD-Player.exe");
        return true;
    }

    fn takeScreenshotSim(self: *Engine) bool {
        const dev = self.simDevice() orelse return false;
        const alloc = self.allocator;
        _ = dev.screenshotInto(alloc, &self.sim.img) catch return false;
        const w: i32 = @intCast(self.sim.img.width);
        const h: i32 = @intCast(self.sim.img.height);
        if (w <= 0 or h <= 0) return false;
        const wu: usize = @intCast(w);
        const hu: usize = @intCast(h);
        const need_bgra = wu * hu * 4;
        const need_gray = wu * hu;
        if (self.sim.img.pix.len < need_bgra) return false;
        if (self.bgra.len != need_bgra) {
            const nb = alloc.alloc(u8, need_bgra) catch return false;
            if (self.bgra.len > 0) alloc.free(self.bgra);
            self.bgra = nb;
        }
        if (self.gray.len != need_gray) {
            const ng = alloc.alloc(u8, need_gray) catch return false;
            if (self.gray.len > 0) alloc.free(self.gray);
            self.gray = ng;
        }
        swizzleCopyRgbaToBgra(self.bgra, self.sim.img.pix[0..need_bgra]);
        _ = self.cv.bgra_to_gray(self.bgra.ptr, w, h, self.gray.ptr);
        self.w = w;
        self.h = h;
        self.has_frame = true;
        self.frame_seq += 1;
        self.invalidateFrameCaches();
        self.frame_ms = @as(i64, @intCast(GetTickCount64()));
        return true;
    }

    pub fn takeScreenshot(self: *Engine) bool {
        if (self.offline_frame and self.has_frame) return true;
        if (self.sim.active) return self.takeScreenshotSim();
        var h: ?*anyopaque = null;
        if (self.hwnd) |ch| {
            if (win32.wni_is_window(ch) != 0) {
                h = ch;
            } else {
                self.hwnd = null;
                self.last_wgc_seq = 0;
            }
        }
        if (h == null) {
            if (win32.wni_find_window(self.exe_name.ptr, window_class_hint, window_title_hint, &h) == 0) {
                self.has_frame = false;
                self.last_wgc_seq = 0;
                return false;
            }
            self.hwnd = h;
            self.last_wgc_seq = 0;
        }
        var w: c_int = 0;
        var hh: c_int = 0;
        if (win32.wni_client_size(h, &w, &hh) == 0 or w <= 0 or hh <= 0) {
            self.hwnd = null;
            self.last_wgc_seq = 0;
            return false;
        }
        const wu: usize = @intCast(w);
        const hu: usize = @intCast(hh);
        const need_bgra = wu * hu * 4;
        const need_gray = wu * hu;
        const same_buf = self.has_frame and self.bgra.len == need_bgra and self.gray.len == need_gray;
        if (self.bgra.len != need_bgra) {
            const r_new = self.allocator.alloc(u8, need_bgra) catch return false;
            if (self.bgra.len > 0) self.allocator.free(self.bgra);
            self.bgra = r_new;
            self.last_wgc_seq = 0;
        }
        if (self.gray.len != need_gray) {
            const g_new = self.allocator.alloc(u8, need_gray) catch return false;
            if (self.gray.len > 0) self.allocator.free(self.gray);
            self.gray = g_new;
            self.last_wgc_seq = 0;
        }
        var out_w: c_int = w;
        var out_h: c_int = hh;
        var new_seq: u64 = 0;
        const known_seq: u64 = if (same_buf) self.last_wgc_seq else 0;
        // Capture directly as native BGRA8: eliminates whole-frame BGRA->RGBA swizzle.
        const now_ms: i64 = @as(i64, @intCast(GetTickCount64()));
        const rc = win32.nlc_capture_window_client_bgra_ex(h, self.bgra.ptr, self.bgra.len, known_seq, &out_w, &out_h, null, &new_seq);
        if (rc == 2) {
            // Periodically cross-check with PrintWindow(3) if WGC reports no change for >= 4s.
            // Static screens keep WGC untouched; stalled WGC triggers shutdown + fresh PW frame.
            const stale_ms = now_ms - self.last_wgc_new_ms;
            if (self.has_frame and self.last_wgc_new_ms > 0 and stale_ms >= 4000 and (now_ms - self.last_stale_probe_ms) >= 4000) {
                self.last_stale_probe_ms = now_ms;
                if (self.wgc_probe_buf.len != need_bgra) {
                    const pb = self.allocator.alloc(u8, need_bgra) catch null;
                    if (pb) |pbuf| {
                        if (self.wgc_probe_buf.len > 0) self.allocator.free(self.wgc_probe_buf);
                        self.wgc_probe_buf = pbuf;
                    }
                }
                if (self.wgc_probe_buf.len == need_bgra) {
                    var pw_w: c_int = w;
                    var pw_h: c_int = hh;
                    if (win32.nlc_capture_window_client_bgra_pw(h, self.wgc_probe_buf.ptr, self.wgc_probe_buf.len, &pw_w, &pw_h) == 1 and pw_w == w and pw_h == hh) {
                        var diff_px: usize = 0;
                        const step_px: usize = @max(1, (wu * hu) / 1024);
                        var pi: usize = 0;
                        while (pi < wu * hu) : (pi += step_px) {
                            const o = pi * 4;
                            const db = @abs(@as(i32, self.bgra[o]) - @as(i32, self.wgc_probe_buf[o]));
                            const dg = @abs(@as(i32, self.bgra[o + 1]) - @as(i32, self.wgc_probe_buf[o + 1]));
                            const dr = @abs(@as(i32, self.bgra[o + 2]) - @as(i32, self.wgc_probe_buf[o + 2]));
                            if (db + dg + dr > 24) diff_px += 1;
                        }
                        if (diff_px >= 12) {
                            win32.nlc_wgc_shutdown();
                            @memcpy(self.bgra, self.wgc_probe_buf);
                            _ = self.cv.bgra_to_gray(self.bgra.ptr, w, hh, self.gray.ptr);
                            self.w = w;
                            self.h = hh;
                            self.last_wgc_seq = 0;
                            self.last_wgc_new_ms = now_ms;
                            self.frame_seq += 1;
                            self.invalidateFrameCaches();
                            self.frame_ms = now_ms;
                            win32.nlc_logf("[warn] wgc stale >=%lldms (diff_px=%zu), reset WGC & fell back to PrintWindow", @as(c_longlong, stale_ms), diff_px);
                            return true;
                        }
                    }
                }
            }
            // WGC frame unchanged since last capture: skip copy, gray conversion, and keep intra-frame caches warm.
            self.frame_ms = now_ms;
            return true;
        }
        if (rc != 1) {
            self.hwnd = null;
            self.last_wgc_seq = 0;
            return false;
        }
        if (out_w != w or out_h != hh) {
            // Captured pixels occupy only the prefix out_w * out_h * 4; resize buffers to match.
            const owu: usize = @intCast(out_w);
            const ohu: usize = @intCast(out_h);
            const r2 = self.allocator.alloc(u8, owu * ohu * 4) catch return false;
            const g2 = self.allocator.alloc(u8, owu * ohu) catch {
                self.allocator.free(r2);
                return false;
            };
            @memcpy(r2, self.bgra[0 .. owu * ohu * 4]);
            self.allocator.free(self.bgra);
            self.allocator.free(self.gray);
            self.bgra = r2;
            self.gray = g2;
            w = out_w;
            hh = out_h;
        }
        // Zero-copy BGRA -> GRAY directly into self.gray (no temp Mat, no memcpy, no bbox scan).
        _ = self.cv.bgra_to_gray(self.bgra.ptr, w, hh, self.gray.ptr);
        self.w = w;
        self.h = hh;
        self.has_frame = true;
        self.last_wgc_seq = new_seq;
        self.last_wgc_new_ms = now_ms;
        self.frame_seq += 1;
        self.invalidateFrameCaches();
        self.frame_ms = now_ms;
        return true;
    }

    fn swizzleCopyRgbaToBgra(dst_bgra: []u8, src_rgba: []const u8) void {
        const npix = @min(dst_bgra.len, src_rgba.len) / 4;
        var i: usize = 0;
        while (i < npix) : (i += 1) {
            const o = i * 4;
            dst_bgra[o] = src_rgba[o + 2];
            dst_bgra[o + 1] = src_rgba[o + 1];
            dst_bgra[o + 2] = src_rgba[o];
            dst_bgra[o + 3] = 255;
        }
    }

    /// Offline/testing helper: inject an RGBA pixel slice as the current frame,
    /// converting to native BGRA + GRAY and invalidating intra-frame caches.
    pub fn setOfflineRgbaFrame(self: *Engine, rgba_src: []const u8, w: i32, h: i32) bool {
        if (w <= 0 or h <= 0) return false;
        const wu: usize = @intCast(w);
        const hu: usize = @intCast(h);
        const need_bgra = wu * hu * 4;
        const need_gray = wu * hu;
        if (rgba_src.len < need_bgra) return false;
        if (self.bgra.len != need_bgra) {
            const b_new = self.allocator.alloc(u8, need_bgra) catch return false;
            if (self.bgra.len > 0) self.allocator.free(self.bgra);
            self.bgra = b_new;
        }
        if (self.gray.len != need_gray) {
            const g_new = self.allocator.alloc(u8, need_gray) catch return false;
            if (self.gray.len > 0) self.allocator.free(self.gray);
            self.gray = g_new;
        }
        swizzleCopyRgbaToBgra(self.bgra, rgba_src[0..need_bgra]);
        _ = self.cv.bgra_to_gray(self.bgra.ptr, w, h, self.gray.ptr);
        self.w = w;
        self.h = h;
        self.hwnd = null;
        self.has_frame = true;
        self.offline_frame = true;
        self.last_wgc_seq = 0;
        self.frame_seq += 1;
        self.invalidateFrameCaches();
        self.frame_ms = @as(i64, @intCast(GetTickCount64()));
        return true;
    }

    /// Offline/testing helper: load an image file from disk as the current frame.
    pub fn loadFrameFile(self: *Engine, path_utf8: []const u8) bool {
        const f = std.Io.Dir.cwd().openFile(self.io, path_utf8, .{}) catch return false;
        defer f.close(self.io);
        const st = f.stat(self.io) catch return false;
        const bytes = self.allocator.alloc(u8, @intCast(st.size)) catch return false;
        defer self.allocator.free(bytes);
        const n = f.readPositionalAll(self.io, bytes, 0) catch return false;
        if (n == 0) return false;
        var iw: c_int = 0;
        var ih: c_int = 0;
        var ic: c_int = 0;
        const ptr = self.stb.load_from_memory(bytes.ptr, @intCast(n), &iw, &ih, &ic, 4) orelse return false;
        defer self.stb.image_free(ptr);
        if (iw <= 0 or ih <= 0) return false;
        const total = @as(usize, @intCast(iw)) * @as(usize, @intCast(ih)) * 4;
        return self.setOfflineRgbaFrame(ptr[0..total], iw, ih);
    }

    pub fn applyBlackOutRed(self: *Engine, bbox: ?[4]i32) void {
        if (!self.has_frame or self.bgra.len == 0 or self.gray.len == 0) return;
        const x1: i32 = if (bbox) |b| @max(0, @min(self.w, b[0])) else 0;
        const y1: i32 = if (bbox) |b| @max(0, @min(self.h, b[1])) else 0;
        const x2: i32 = if (bbox) |b| @max(x1, @min(self.w, b[2])) else self.w;
        const y2: i32 = if (bbox) |b| @max(y1, @min(self.h, b[3])) else self.h;
        if (x2 <= x1 or y2 <= y1) return;
        const fw: usize = @intCast(self.w);
        var y: i32 = y1;
        while (y < y2) : (y += 1) {
            const yu: usize = @intCast(y);
            var x: i32 = x1;
            while (x < x2) : (x += 1) {
                const idx = yu * fw + @as(usize, @intCast(x));
                const o = idx * 4;
                const b: i32 = self.bgra[o];
                const g: i32 = self.bgra[o + 1];
                const r: i32 = self.bgra[o + 2];
                const mx = @max(r, @max(g, b));
                const mn = @min(r, @min(g, b));
                const diff = mx - mn;
                if (mx == 0 or diff == 0) continue;
                const sat = @divTrunc(diff * 255, mx);
                if (sat < 90) continue;
                var h_deg: f32 = 0;
                const df: f32 = @floatFromInt(diff);
                if (mx == r) {
                    h_deg = 60.0 * @as(f32, @floatFromInt(g - b)) / df;
                    if (h_deg < 0) h_deg += 360.0;
                } else if (mx == g) {
                    h_deg = 120.0 + 60.0 * @as(f32, @floatFromInt(b - r)) / df;
                } else {
                    h_deg = 240.0 + 60.0 * @as(f32, @floatFromInt(r - g)) / df;
                }
                const h_cv = h_deg * 0.5;
                if (h_cv <= 4.0 or h_cv >= 175.0) {
                    self.gray[idx] = 0;
                }
            }
        }
        // Force next takeScreenshot() to refresh self.gray even if WGC frame is unchanged.
        self.last_wgc_seq = 0;
        self.frame_seq += 1;
        self.invalidateFrameCaches();
    }

    pub fn setGrayRegionBlackout(self: *Engine, x1: i32, y1: i32, x2: i32, y2: i32) void {
        self.applyBlackOutRed(.{ x1, y1, x2, y2 });
    }

    fn isCancelled(self: *const Engine) bool {
        if (self.cancel_token) |t| return t.isCancelled();
        return false;
    }

    fn sleepUsCancelable(self: *const Engine, us: u64) bool {
        var rem = us;
        while (rem > 0) {
            if (self.isCancelled()) return true;
            const slice: u64 = @min(rem, 25_000);
            win32.wni_sleep_us(@intCast(slice));
            rem -= slice;
        }
        return self.isCancelled();
    }

    fn scale(self: *Engine) f64 {
        return @as(f64, @floatFromInt(self.h)) / 1440.0;
    }

    fn sleepMs(self: *Engine, ms: i64) void {
        _ = self;
        if (ms <= 0) return;
        win32.nlc_sleep_ms(@intCast(@min(ms, 600_000)));
    }

    // ---------------- Template loading & AALC path selection ----------------

    fn formatRelKey(buf: *[512]u8, theme_s: []const u8, lang_s: []const u8, target: []const u8) ?[]const u8 {
        const s = std.fmt.bufPrint(buf, "{s}/{s}/{s}", .{ theme_s, lang_s, target }) catch return null;
        for (s) |*c| {
            if (c.* == '\\') c.* = '/';
        }
        return s;
    }

    fn formatAssetPath(self: *Engine, buf: *[512]u8, theme_s: []const u8, lang_s: []const u8, target: []const u8) ?[]const u8 {
        return std.fmt.bufPrint(buf, "{s}/{s}/{s}/{s}", .{ self.image_root, theme_s, lang_s, target }) catch null;
    }

    fn loadTemplateFromPack(self: *Engine, theme_s: []const u8, lang_s: []const u8, target: []const u8, kind: u8, ch: i32) ?*CachedTmpl {
        var key_buf: [512]u8 = undefined;
        var heap_key: ?[]u8 = null;
        defer if (heap_key) |hk| self.allocator.free(hk);
        const rel_key: []const u8 = formatRelKey(&key_buf, theme_s, lang_s, target) orelse blk: {
            const hk = std.fmt.allocPrint(self.allocator, "{s}/{s}/{s}", .{ theme_s, lang_s, target }) catch return null;
            for (hk) |*c| {
                if (c.* == '\\') c.* = '/';
            }
            heap_key = hk;
            break :blk hk;
        };

        var attempt: usize = 0;
        while (attempt < 2) : (attempt += 1) {
            const p = &(self.pack orelse return null);
            const entry = p.find(rel_key) orelse return null;
            const orig_bbox = entry.bboxI32();

            if (entry.isBboxOnly()) {
                const tmpl = self.allocator.create(CachedTmpl) catch return null;
                tmpl.* = .{
                    .gray = &.{},
                    .tw = 0,
                    .th = 0,
                    .bbox = null,
                    .orig_bbox = orig_bbox,
                    .path_kind = kind,
                };
                return tmpl;
            }

            const gw: i32 = @intCast(entry.gray_w);
            const gh: i32 = @intCast(entry.gray_h);
            if (gw <= 0 or gh <= 0) return null;

            var raw_gray: []u8 = &.{};
            var prebaked_coarse: []u8 = &.{};
            var prebaked_cw: i32 = 0;
            var prebaked_ch: i32 = 0;
            if (ch == 1440 and entry.hasCoarse()) {
                const both = p.readEntryAndCoarseOwned(self.allocator, self.io, entry) catch |err| {
                    if (err == error.PackModified and attempt == 0) {
                        if (self.reloadPack()) continue;
                    }
                    return null;
                };
                raw_gray = both.gray;
                prebaked_coarse = both.coarse;
                prebaked_cw = @intCast(entry.coarse_w);
                prebaked_ch = @intCast(entry.coarse_h);
            } else {
                raw_gray = p.readEntryOwned(self.allocator, self.io, entry) catch |err| {
                    if (err == error.PackModified and attempt == 0) {
                        if (self.reloadPack()) continue;
                    }
                    return null;
                };
            }

            const ratio = @as(f64, @floatFromInt(ch)) / 1440.0;
            var ntw: i32 = gw;
            var nth: i32 = gh;
            var scaled_bbox: ?[4]i32 = null;

            if (ch == 1440) {
                if (entry.hasBbox()) scaled_bbox = orig_bbox;
            } else {
                ntw = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(gw)) * ratio))));
                nth = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(gh)) * ratio))));
                if (entry.hasBbox()) {
                    const tw_full: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(entry.orig_w)) * ratio))));
                    const th_full: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(entry.orig_h)) * ratio))));
                    const sx1 = @max(0, @min(tw_full - 1, @as(i32, @intFromFloat(@floor(@as(f64, @floatFromInt(orig_bbox[0])) * ratio)))));
                    const sy1 = @max(0, @min(th_full - 1, @as(i32, @intFromFloat(@floor(@as(f64, @floatFromInt(orig_bbox[1])) * ratio)))));
                    const sx2 = @max(sx1 + 1, @min(tw_full, @as(i32, @intFromFloat(@ceil(@as(f64, @floatFromInt(orig_bbox[2])) * ratio)))));
                    const sy2 = @max(sy1 + 1, @min(th_full, @as(i32, @intFromFloat(@ceil(@as(f64, @floatFromInt(orig_bbox[3])) * ratio)))));
                    scaled_bbox = .{ sx1, sy1, sx2, sy2 };
                }
            }

            var final_gray = raw_gray;
            if (ntw != gw or nth != gh) {
                const scaled = self.allocator.alloc(u8, @as(usize, @intCast(ntw)) * @as(usize, @intCast(nth))) catch {
                    self.allocator.free(raw_gray);
                    if (prebaked_coarse.len > 0) self.allocator.free(prebaked_coarse);
                    return null;
                };
                if (self.cv.resize_gray(raw_gray.ptr, gw, gh, scaled.ptr, ntw, nth) != 0) {
                    self.allocator.free(scaled);
                    self.allocator.free(raw_gray);
                    if (prebaked_coarse.len > 0) self.allocator.free(prebaked_coarse);
                    return null;
                }
                self.allocator.free(raw_gray);
                final_gray = scaled;
            }

            const tmpl = self.allocator.create(CachedTmpl) catch {
                self.allocator.free(final_gray);
                if (prebaked_coarse.len > 0) self.allocator.free(prebaked_coarse);
                return null;
            };
            tmpl.* = .{
                .gray = final_gray,
                .tw = ntw,
                .th = nth,
                .coarse = prebaked_coarse,
                .coarse_w = prebaked_cw,
                .coarse_h = prebaked_ch,
                .bbox = scaled_bbox,
                .orig_bbox = orig_bbox,
                .path_kind = kind,
            };
            return tmpl;
        }
        return null;
    }

    fn loadTemplateAt(self: *Engine, theme_s: []const u8, lang_s: []const u8, target: []const u8, kind: u8, ch: i32) ?*CachedTmpl {
        if (self.pack != null) {
            if (self.loadTemplateFromPack(theme_s, lang_s, target, kind, ch)) |t| return t;
            // If pack is still loaded, entry does not exist; only fall through if reload cleared pack.
            if (self.pack != null) return null;
        }

        var path_buf: [512]u8 = undefined;
        var heap_path: ?[]u8 = null;
        defer if (heap_path) |hp| self.allocator.free(hp);
        const full: []const u8 = self.formatAssetPath(&path_buf, theme_s, lang_s, target) orelse blk: {
            heap_path = std.fmt.allocPrint(self.allocator, "{s}/{s}/{s}/{s}", .{ self.image_root, theme_s, lang_s, target }) catch return null;
            break :blk heap_path.?;
        };
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, full, self.allocator, .limited(64 << 20)) catch return null;
        defer self.allocator.free(bytes);

        var iw: c_int = 0;
        var ih: c_int = 0;
        var ic: c_int = 0;
        const ptr = self.stb.load_from_memory(bytes.ptr, @intCast(bytes.len), &iw, &ih, &ic, 4) orelse return null;
        defer self.stb.image_free(ptr);
        if (iw <= 0 or ih <= 0) return null;

        const iwu: usize = @intCast(iw);
        const ihu: usize = @intCast(ih);
        const raw_ob = template_pack.computeRgbaNonBlackBbox(ptr, iwu, ihu);
        const has_sub = raw_ob[2] > raw_ob[0] and raw_ob[3] > raw_ob[1];
        const orig_bbox: [4]i32 = if (has_sub) raw_ob else .{ 0, 0, iw, ih };

        // `*_bbox.png` masks are only queried for their 1440-base bbox (never template-matched).
        if (std.mem.endsWith(u8, target, "_bbox.png")) {
            const tmpl = self.allocator.create(CachedTmpl) catch return null;
            tmpl.* = .{
                .gray = &.{},
                .tw = 0,
                .th = 0,
                .bbox = null,
                .orig_bbox = orig_bbox,
                .path_kind = kind,
            };
            return tmpl;
        }

        const ratio = @as(f64, @floatFromInt(ch)) / 1440.0;
        const tw_full: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(iw)) * ratio))));
        const th_full: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(ih)) * ratio))));
        const is_assets = std.mem.endsWith(u8, target, "assets.png");

        // For `*_assets.png` with a tight non-black sub-region, crop RGBA before gray/resize
        // (matches the offline `.bin` packer bit-for-bit and avoids 2560x1440 full-canvas work).
        if (is_assets and has_sub and (orig_bbox[2] - orig_bbox[0] < iw or orig_bbox[3] - orig_bbox[1] < ih)) {
            const bw: usize = @intCast(orig_bbox[2] - orig_bbox[0]);
            const bh: usize = @intCast(orig_bbox[3] - orig_bbox[1]);
            const crop_rgba = self.allocator.alloc(u8, bw * bh * 4) catch return null;
            defer self.allocator.free(crop_rgba);
            const ox1u: usize = @intCast(orig_bbox[0]);
            const oy1u: usize = @intCast(orig_bbox[1]);
            for (0..bh) |yy| {
                const src_off = ((oy1u + yy) * iwu + ox1u) * 4;
                const dst_off = yy * bw * 4;
                @memcpy(crop_rgba[dst_off .. dst_off + bw * 4], ptr[src_off .. src_off + bw * 4]);
            }
            const gray_orig = self.allocator.alloc(u8, bw * bh) catch return null;
            if (self.cv.rgba_to_gray(crop_rgba.ptr, @intCast(bw), @intCast(bh), gray_orig.ptr) != 0) {
                self.allocator.free(gray_orig);
                return null;
            }
            const ntw: i32 = if (ch == 1440) @intCast(bw) else @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(bw)) * ratio))));
            const nth: i32 = if (ch == 1440) @intCast(bh) else @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(bh)) * ratio))));
            var final_gray = gray_orig;
            if (ntw != @as(i32, @intCast(bw)) or nth != @as(i32, @intCast(bh))) {
                const gscaled = self.allocator.alloc(u8, @as(usize, @intCast(ntw)) * @as(usize, @intCast(nth))) catch {
                    self.allocator.free(gray_orig);
                    return null;
                };
                if (self.cv.resize_gray(gray_orig.ptr, @intCast(bw), @intCast(bh), gscaled.ptr, ntw, nth) != 0) {
                    self.allocator.free(gscaled);
                    self.allocator.free(gray_orig);
                    return null;
                }
                self.allocator.free(gray_orig);
                final_gray = gscaled;
            }
            const scaled_bbox: [4]i32 = if (ch == 1440) orig_bbox else blk: {
                const sx1 = @max(0, @min(tw_full - 1, @as(i32, @intFromFloat(@floor(@as(f64, @floatFromInt(orig_bbox[0])) * ratio)))));
                const sy1 = @max(0, @min(th_full - 1, @as(i32, @intFromFloat(@floor(@as(f64, @floatFromInt(orig_bbox[1])) * ratio)))));
                const sx2 = @max(sx1 + 1, @min(tw_full, @as(i32, @intFromFloat(@ceil(@as(f64, @floatFromInt(orig_bbox[2])) * ratio)))));
                const sy2 = @max(sy1 + 1, @min(th_full, @as(i32, @intFromFloat(@ceil(@as(f64, @floatFromInt(orig_bbox[3])) * ratio)))));
                break :blk .{ sx1, sy1, sx2, sy2 };
            };
            const tmpl = self.allocator.create(CachedTmpl) catch {
                self.allocator.free(final_gray);
                return null;
            };
            tmpl.* = .{
                .gray = final_gray,
                .tw = ntw,
                .th = nth,
                .bbox = scaled_bbox,
                .orig_bbox = orig_bbox,
                .path_kind = kind,
            };
            return tmpl;
        }

        const gray_orig = self.allocator.alloc(u8, iwu * ihu) catch return null;
        if (self.cv.rgba_to_gray(ptr, iw, ih, gray_orig.ptr) != 0) {
            self.allocator.free(gray_orig);
            return null;
        }
        var full_gray = gray_orig;
        if (tw_full != iw or th_full != ih) {
            const gscaled = self.allocator.alloc(u8, @as(usize, @intCast(tw_full)) * @as(usize, @intCast(th_full))) catch {
                self.allocator.free(gray_orig);
                return null;
            };
            if (self.cv.resize_gray(gray_orig.ptr, iw, ih, gscaled.ptr, tw_full, th_full) != 0) {
                self.allocator.free(gscaled);
                self.allocator.free(gray_orig);
                return null;
            }
            self.allocator.free(gray_orig);
            full_gray = gscaled;
        }

        const tmpl = self.allocator.create(CachedTmpl) catch {
            self.allocator.free(full_gray);
            return null;
        };
        tmpl.* = .{
            .gray = full_gray,
            .tw = tw_full,
            .th = th_full,
            .bbox = null,
            .orig_bbox = orig_bbox,
            .path_kind = kind,
        };
        return tmpl;
    }

    fn getTemplateFor(self: *Engine, target: []const u8, theme_s: []const u8, lang_s: []const u8, ch: i32) ?*CachedTmpl {
        // Stack key lookup avoids heap allocation on every cache hit.
        var key_buf: [512]u8 = undefined;
        var heap_key: ?[]u8 = null;
        defer if (heap_key) |hk| self.allocator.free(hk);
        const key: []const u8 = std.fmt.bufPrint(&key_buf, "{s}|{s}|{s}|{}", .{ theme_s, lang_s, target, ch }) catch blk: {
            heap_key = std.fmt.allocPrint(self.allocator, "{s}|{s}|{s}|{}", .{ theme_s, lang_s, target, ch }) catch return null;
            break :blk heap_key.?;
        };
        if (self.templates.get(key)) |ptr| {
            self.template_clock += 1;
            ptr.last_used = self.template_clock;
            return ptr;
        }

        var k: u8 = 0;
        if (std.mem.eql(u8, theme_s, "dark")) k |= 1;
        if (std.mem.eql(u8, lang_s, "zh_cn")) k |= 2;
        if (std.mem.eql(u8, lang_s, "share")) k |= 4;
        const t = self.loadTemplateAt(theme_s, lang_s, target, k, ch) orelse return null;
        self.evictTemplatesIfNeeded();
        self.template_clock += 1;
        t.last_used = self.template_clock;
        const owned_key = self.allocator.dupe(u8, key) catch {
            self.freeCachedTmpl(t);
            return null;
        };
        self.templates.put(owned_key, t) catch {
            self.allocator.free(owned_key);
            self.freeCachedTmpl(t);
            return null;
        };
        self.templates_bytes += t.gray.len + t.coarse.len;
        if (t.orig_bbox) |ob| {
            if (!self.bbox_cache.contains(target)) {
                if (self.allocator.dupe(u8, target)) |bkey| {
                    self.bbox_cache.put(bkey, ob) catch self.allocator.free(bkey);
                } else |_| {}
            }
        }
        return t;
    }

    const PathInfo = struct {
        theme_s: []const u8,
        lang_s: []const u8,
        kind: u8,
    };

    const all_asset_paths = [_]struct { t: []const u8, l: []const u8, k: u8 }{
        .{ .t = "dark", .l = "zh_cn", .k = 1 | 2 },
        .{ .t = "dark", .l = "en", .k = 1 },
        .{ .t = "dark", .l = "share", .k = 1 | 4 },
        .{ .t = "default", .l = "zh_cn", .k = 2 },
        .{ .t = "default", .l = "en", .k = 0 },
        .{ .t = "default", .l = "share", .k = 4 },
    };

    fn getPathExistMask(self: *Engine, target: []const u8) u8 {
        if (self.path_mask_cache.get(target)) |m| return m;
        var mask: u8 = 0;
        var path_buf: [512]u8 = undefined;
        if (self.pack) |*p| {
            for (all_asset_paths, 0..) |a, idx| {
                var heap_key: ?[]u8 = null;
                defer if (heap_key) |hk| self.allocator.free(hk);
                const rel_key: []const u8 = formatRelKey(&path_buf, a.t, a.l, target) orelse blk: {
                    const hk = std.fmt.allocPrint(self.allocator, "{s}/{s}/{s}", .{ a.t, a.l, target }) catch continue;
                    for (hk) |*c| {
                        if (c.* == '\\') c.* = '/';
                    }
                    heap_key = hk;
                    break :blk hk;
                };
                if (p.findIndex(rel_key) != null) {
                    mask |= (@as(u8, 1) << @intCast(idx));
                }
            }
        } else {
            for (all_asset_paths, 0..) |a, idx| {
                var heap_path: ?[]u8 = null;
                defer if (heap_path) |hp| self.allocator.free(hp);
                const full: []const u8 = self.formatAssetPath(&path_buf, a.t, a.l, target) orelse blk: {
                    heap_path = std.fmt.allocPrint(self.allocator, "{s}/{s}/{s}/{s}", .{ self.image_root, a.t, a.l, target }) catch continue;
                    break :blk heap_path.?;
                };
                _ = std.Io.Dir.cwd().statFile(self.io, full, .{}) catch continue;
                mask |= (@as(u8, 1) << @intCast(idx));
            }
        }
        if (self.allocator.dupe(u8, target)) |key| {
            self.path_mask_cache.put(key, mask) catch self.allocator.free(key);
        } else |_| {}
        return mask;
    }

    /// AALC `ImageUtils.existing_image_paths`: apply eliminations, then theme filter,
    /// then language filter. Note AALC only applies the dark filter when at least
    /// one dark asset exists (otherwise it keeps all paths); the default filter is
    /// unconditional. English falls back to `share` when no `/en` asset exists.
    fn existingPaths(self: *Engine, target: []const u8, out: *[6]PathInfo) usize {
        const mask = self.getPathExistMask(target);
        if (mask == 0) return 0;

        var filtered: [6]PathInfo = undefined;
        var nf: usize = 0;
        for (all_asset_paths, 0..) |a, idx| {
            if ((mask & (@as(u8, 1) << @intCast(idx))) == 0) continue;
            if (self.is_dark_elim and (a.k & 1) != 0) continue;
            if (self.is_zh_cn_elim and (a.k & 2) != 0) continue;
            filtered[nf] = .{ .theme_s = a.t, .lang_s = a.l, .kind = a.k };
            nf += 1;
        }

        var n: usize = 0;
        if (self.theme) |th| {
            if (th == .dark) {
                // AALC keeps all paths when no dark asset exists for this target.
                for (filtered[0..nf]) |p| {
                    if ((p.kind & 1) != 0) {
                        out[n] = p;
                        n += 1;
                    }
                }
                if (n == 0) {
                    for (filtered[0..nf]) |p| {
                        out[n] = p;
                        n += 1;
                    }
                }
            } else {
                for (filtered[0..nf]) |p| {
                    if ((p.kind & 1) == 0) {
                        out[n] = p;
                        n += 1;
                    }
                }
            }
        } else {
            for (filtered[0..nf]) |p| {
                out[n] = p;
                n += 1;
            }
        }

        if (self.lang) |lg| {
            var n2: usize = 0;
            for (out[0..n]) |p| {
                const is_zh = (p.kind & 2) != 0;
                const is_en = (p.kind & 2) == 0 and (p.kind & 4) == 0;
                if ((lg == .zh_cn and is_zh) or (lg == .en and is_en)) {
                    out[n2] = p;
                    n2 += 1;
                }
            }
            if (n2 > 0) return n2;
            // en fallback to share when no en images exist
            if (lg == .en) {
                for (out[0..n]) |p| {
                    if ((p.kind & 4) != 0) {
                        out[n2] = p;
                        n2 += 1;
                    }
                }
                if (n2 > 0) return n2;
            }
        }
        return n;
    }

    pub const SearchOpts = struct {
        threshold: f64 = 0.8,
        model: ?[]const u8 = null,
        my_crop: ?[4]i32 = null, // x1, y1, x2, y2 in client pixels
    };

    fn modelCropBox(self: *Engine, bbox: ?[4]i32, model: []const u8, bound: [4]i32) ?[4]i32 {
        _ = self;
        // Returns search window (rx, ry, rw, rh) inside bound.
        if (bbox) |b| {
            // AALC match_template applies raw pixel margins (-100/+100 normal, -30/+30 clam) on screenshot coords.
            const m: i32 = if (std.mem.eql(u8, model, "normal")) 100 else 30;
            if (!std.mem.eql(u8, model, "aggressive")) {
                const rx = @max(b[0] - m, bound[0]);
                const ry = @max(b[1] - m, bound[1]);
                const ex = @min(b[2] + m, bound[2]);
                const ey = @min(b[3] + m, bound[3]);
                if (ex - rx <= 0 or ey - ry <= 0) return .{ rx, ry, 1, 1 };
                return .{ rx, ry, ex - rx, ey - ry };
            }
        }
        if (bound[2] - bound[0] <= 0 or bound[3] - bound[1] <= 0) return null;
        return .{ bound[0], bound[1], bound[2] - bound[0], bound[3] - bound[1] };
    }

    fn ensureQuarterGray(self: *Engine) bool {
        if (!self.has_frame or self.w < 320 or self.h < 180 or self.gray.len == 0) return false;
        if (self.quarter_seq == self.frame_seq and self.quarter_gray.len > 0) return true;
        const qw: i32 = @divTrunc(self.w, 4);
        const qh: i32 = @divTrunc(self.h, 4);
        if (qw < 64 or qh < 36) return false;
        const need: usize = @as(usize, @intCast(qw)) * @as(usize, @intCast(qh));
        if (self.quarter_gray.len != need) {
            const nb = self.allocator.alloc(u8, need) catch return false;
            if (self.quarter_gray.len > 0) self.allocator.free(self.quarter_gray);
            self.quarter_gray = nb;
        }
        if (self.cv.resize_gray(self.gray.ptr, self.w, self.h, self.quarter_gray.ptr, qw, qh) != 0) {
            return false;
        }
        self.quarter_w = qw;
        self.quarter_h = qh;
        self.quarter_seq = self.frame_seq;
        return true;
    }

    fn ensureTemplateCoarse(self: *Engine, t: *CachedTmpl) bool {
        if (t.coarse.len > 0 and t.coarse_w >= 6 and t.coarse_h >= 6) return true;
        if (t.tw < template_pack.min_coarse_src_dim or t.th < template_pack.min_coarse_src_dim or t.gray.len == 0) {
            return false;
        }
        const cw: i32 = @max(6, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(t.tw)) * 0.25))));
        const chh: i32 = @max(6, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(t.th)) * 0.25))));
        const buf = self.allocator.alloc(u8, @as(usize, @intCast(cw)) * @as(usize, @intCast(chh))) catch return false;
        if (self.cv.resize_gray(t.gray.ptr, t.tw, t.th, buf.ptr, cw, chh) != 0) {
            self.allocator.free(buf);
            return false;
        }
        t.coarse = buf;
        t.coarse_w = cw;
        t.coarse_h = chh;
        self.templates_bytes += buf.len;
        return true;
    }

    fn refineSingleAt(self: *Engine, t: *const CachedTmpl, win: [4]i32, qx: i32, qy: i32) ?struct { x: i32, y: i32, score: f64 } {
        const pad: i32 = 8;
        const win_x2 = win[0] + win[2];
        const win_y2 = win[1] + win[3];
        const rx = @max(win[0], qx * 4 - pad);
        const ry = @max(win[1], qy * 4 - pad);
        const ex = @min(win_x2, qx * 4 + t.tw + pad);
        const ey = @min(win_y2, qy * 4 + t.th + pad);
        const rw = ex - rx;
        const rh = ey - ry;
        if (rw < t.tw or rh < t.th) return null;
        var score: f64 = -1;
        var mx: c_int = 0;
        var my: c_int = 0;
        const rc = self.cv.cc_match_gray(self.gray.ptr, self.w, self.h, t.gray.ptr, t.tw, t.th, rx, ry, rw, rh, &score, &mx, &my);
        if (rc != 0 or score > 1.5 or std.math.isInf(score)) return null;
        return .{ .x = mx, .y = my, .score = score };
    }

    fn matchSingle(self: *Engine, t: *CachedTmpl, bbox: ?[4]i32, opts: SearchOpts) ?struct { x: i32, y: i32, score: f64 } {
        const model = opts.model orelse self.model;
        const bound: [4]i32 = if (opts.my_crop) |c| blk: {
            const x1 = @max(0, @min(self.w - 1, c[0]));
            const y1 = @max(0, @min(self.h - 1, c[1]));
            const x2 = @max(x1 + 1, @min(self.w, c[2]));
            const y2 = @max(y1 + 1, @min(self.h, c[3]));
            break :blk .{ x1, y1, x2, y2 };
        } else .{ 0, 0, self.w, self.h };
        // When my_crop is given, clamp bbox into that crop's local frame like AALC's cropped screenshot.
        var local_bbox: ?[4]i32 = bbox;
        if (opts.my_crop != null and bbox != null) local_bbox = null;
        const win = self.modelCropBox(local_bbox, model, bound) orelse return null;
        const rw = win[2];
        const rh = win[3];
        if (t.tw <= 0 or t.th <= 0 or t.tw > rw or t.th > rh) return null;

        // Intra-frame match cache: reuse score/position on identical (frame_seq, template, ROI).
        // A pyramid cache entry may only be reused when opts.threshold >= e.threshold so a
        // high-threshold coarse-filter miss cannot poison a subsequent lower-threshold retry.
        if (self.match_cache_seq != self.frame_seq) {
            self.match_cache_count = 0;
            self.match_cache_seq = self.frame_seq;
        }
        var existing_slot: ?usize = null;
        for (self.match_cache[0..self.match_cache_count], 0..) |e, ei| {
            if (e.tmpl == t and e.win[0] == win[0] and e.win[1] == win[1] and e.win[2] == win[2] and e.win[3] == win[3]) {
                existing_slot = ei;
                if (!e.used_pyramid or opts.threshold >= e.threshold) {
                    if (!e.valid) return null;
                    return .{ .x = e.x, .y = e.y, .score = e.score };
                }
                break;
            }
        }

        var score: f64 = -1;
        var mx: c_int = 0;
        var my: c_int = 0;
        var valid = false;
        var used_pyramid = false;

        // Coarse-to-fine 1/4 pyramid acceleration for large search windows (e.g. aggressive / compact full-screen).
        if (rw >= 512 and rh >= 320 and opts.threshold >= 0.45 and self.ensureQuarterGray() and self.ensureTemplateCoarse(t)) {
            const qrx = @max(0, @divTrunc(win[0], 4));
            const qry = @max(0, @divTrunc(win[1], 4));
            const qex = @min(self.quarter_w, @divTrunc(win[0] + rw + 3, 4));
            const qey = @min(self.quarter_h, @divTrunc(win[1] + rh + 3, 4));
            const qrw = qex - qrx;
            const qrh = qey - qry;
            if (t.coarse_w <= qrw and t.coarse_h <= qrh) {
                used_pyramid = true;
                const coarse_thresh = @max(0.35, opts.threshold - 0.25);
                var c_scores: [32]f64 = undefined;
                var c_xs: [32]c_int = undefined;
                var c_ys: [32]c_int = undefined;
                var c_cnt: c_int = 0;
                const crc = self.cv.cc_all_gray(
                    self.quarter_gray.ptr,
                    self.quarter_w,
                    self.quarter_h,
                    t.coarse.ptr,
                    t.coarse_w,
                    t.coarse_h,
                    qrx,
                    qry,
                    qrw,
                    qrh,
                    coarse_thresh,
                    2.0,
                    16,
                    &c_scores,
                    &c_xs,
                    &c_ys,
                    &c_cnt,
                );
                if (crc == 0) {
                    valid = true;
                    score = 0.0;
                    const nc: usize = @intCast(@max(0, c_cnt));
                    for (0..nc) |i| {
                        if (self.refineSingleAt(t, win, c_xs[i], c_ys[i])) |ref| {
                            if (ref.score > score) {
                                score = ref.score;
                                mx = ref.x;
                                my = ref.y;
                            }
                            // Short-circuit once a strong exact peak is confirmed.
                            if (score >= @min(0.95, opts.threshold + 0.12)) break;
                        }
                    }
                } else {
                    used_pyramid = false;
                }
            }
        }

        if (!used_pyramid) {
            const rc = self.cv.cc_match_gray(self.gray.ptr, self.w, self.h, t.gray.ptr, t.tw, t.th, win[0], win[1], rw, rh, &score, &mx, &my);
            valid = (rc == 0 and score <= 1.5);
        }

        const cx = mx + @divTrunc(t.tw, 2);
        const cy = my + @divTrunc(t.th, 2);
        const new_entry = FrameMatchEntry{
            .tmpl = t,
            .win = win,
            .valid = valid,
            .used_pyramid = used_pyramid,
            .threshold = opts.threshold,
            .x = cx,
            .y = cy,
            .score = score,
        };
        if (existing_slot) |slot| {
            self.match_cache[slot] = new_entry;
        } else if (self.match_cache_count < self.match_cache.len) {
            self.match_cache[self.match_cache_count] = new_entry;
            self.match_cache_count += 1;
        }
        if (!valid) return null;
        return .{ .x = cx, .y = cy, .score = score };
    }

    const RefinedHit = struct { score: f64, x: i32, y: i32 };

    fn refinedHitDesc(_: void, a: RefinedHit, b: RefinedHit) bool {
        return a.score > b.score;
    }

    fn matchMultiple(self: *Engine, t: *CachedTmpl, threshold: f64, min_dist: f64, my_crop: ?[4]i32, out: []Pos) usize {
        const bound: [4]i32 = if (my_crop) |c| blk: {
            const x1 = @max(0, @min(self.w - 1, c[0]));
            const y1 = @max(0, @min(self.h - 1, c[1]));
            const x2 = @max(x1 + 1, @min(self.w, c[2]));
            const y2 = @max(y1 + 1, @min(self.h, c[3]));
            break :blk .{ x1, y1, x2, y2 };
        } else .{ 0, 0, self.w, self.h };
        const rw = bound[2] - bound[0];
        const rh = bound[3] - bound[1];
        if (t.tw <= 0 or t.th <= 0 or t.tw > rw or t.th > rh or out.len == 0) return 0;

        // Coarse-to-fine 1/4 pyramid multi-target search for large windows.
        if (rw >= 512 and rh >= 320 and threshold >= 0.45 and self.ensureQuarterGray() and self.ensureTemplateCoarse(t)) {
            const qrx = @max(0, @divTrunc(bound[0], 4));
            const qry = @max(0, @divTrunc(bound[1], 4));
            const qex = @min(self.quarter_w, @divTrunc(bound[2] + 3, 4));
            const qey = @min(self.quarter_h, @divTrunc(bound[3] + 3, 4));
            const qrw = qex - qrx;
            const qrh = qey - qry;
            if (t.coarse_w <= qrw and t.coarse_h <= qrh) {
                const coarse_thresh = @max(0.35, threshold - 0.25);
                const q_md = @max(1.5, min_dist * 0.25 - 1.5);
                var c_scores: [256]f64 = undefined;
                var c_xs: [256]c_int = undefined;
                var c_ys: [256]c_int = undefined;
                var c_cnt: c_int = 0;
                const crc = self.cv.cc_all_gray(
                    self.quarter_gray.ptr,
                    self.quarter_w,
                    self.quarter_h,
                    t.coarse.ptr,
                    t.coarse_w,
                    t.coarse_h,
                    qrx,
                    qry,
                    qrw,
                    qrh,
                    coarse_thresh,
                    q_md,
                    256,
                    &c_scores,
                    &c_xs,
                    &c_ys,
                    &c_cnt,
                );
                if (crc == 0) {
                    const win: [4]i32 = .{ bound[0], bound[1], rw, rh };
                    var hits: [256]RefinedHit = undefined;
                    var nhits: usize = 0;
                    const nc: usize = @intCast(@max(0, c_cnt));
                    for (0..nc) |i| {
                        if (self.refineSingleAt(t, win, c_xs[i], c_ys[i])) |ref| {
                            if (ref.score >= threshold and nhits < hits.len) {
                                hits[nhits] = .{ .score = ref.score, .x = ref.x, .y = ref.y };
                                nhits += 1;
                            }
                        }
                    }
                    std.sort.block(RefinedHit, hits[0..nhits], {}, refinedHitDesc);
                    const md2 = min_dist * min_dist;
                    var chosen: [256]RefinedHit = undefined;
                    var nchosen: usize = 0;
                    const max_out = @min(out.len, 256);
                    for (hits[0..nhits]) |h| {
                        var ok = true;
                        for (chosen[0..nchosen]) |s| {
                            const dx: f64 = @floatFromInt(h.x - s.x);
                            const dy: f64 = @floatFromInt(h.y - s.y);
                            if (dx * dx + dy * dy <= md2) {
                                ok = false;
                                break;
                            }
                        }
                        if (!ok) continue;
                        chosen[nchosen] = h;
                        out[nchosen] = .{ .x = h.x + @divTrunc(t.tw, 2), .y = h.y + @divTrunc(t.th, 2) };
                        nchosen += 1;
                        if (nchosen >= max_out) break;
                    }
                    return nchosen;
                }
            }
        }

        var scores: [256]f64 = undefined;
        var xs: [256]c_int = undefined;
        var ys: [256]c_int = undefined;
        var cnt: c_int = 0;
        const cap: i32 = @intCast(@min(out.len, 256));
        // AALC `match_template_with_multiple_targets` NMS distance is raw screenshot
        // pixels (unlike `match_color_regions`, which scales by height/1440).
        const rc = self.cv.cc_all_gray(self.gray.ptr, self.w, self.h, t.gray.ptr, t.tw, t.th, bound[0], bound[1], rw, rh, threshold, min_dist, cap, &scores, &xs, &ys, &cnt);
        if (rc != 0 or cnt <= 0) return 0;
        const n: usize = @intCast(cnt);
        for (0..n) |i| {
            out[i] = .{ .x = xs[i] + @divTrunc(t.tw, 2), .y = ys[i] + @divTrunc(t.th, 2) };
        }
        return n;
    }

    pub const FindImageResult = struct {
        found: bool = false,
        multi: bool = false,
        count: usize = 0,
        x: i32 = 0,
        y: i32 = 0,
        w: i32 = 0,
        h: i32 = 0,
        score: f64 = 0,
        positions: [128]Pos = undefined,
    };

    pub fn findImage(self: *Engine, target: []const u8, opts: SearchOpts, find_multi: bool, min_dist: f64) FindImageResult {
        var res = FindImageResult{};
        if (!self.has_frame) return res;
        const ch = self.h;
        var paths: [6]PathInfo = undefined;
        var np = self.existingPaths(target, &paths);
        if (np == 0) return res;

        if (find_multi) {
            // AALC `find_image_with_multiple_targets` first runs a single-target
            // match to identify the theme while the path state is still unknown,
            // then `load_image` picks the now-correct theme template.
            if (self.theme == null) {
                _ = self.findImage(target, opts, false, min_dist);
                np = self.existingPaths(target, &paths);
                if (np == 0) return res;
            }
            const p = paths[0];
            if (self.getTemplateFor(target, p.theme_s, p.lang_s, ch)) |t| {
                var positions: [128]Pos = undefined;
                const cnt = self.matchMultiple(t, opts.threshold, min_dist, opts.my_crop, &positions);
                res.multi = true;
                res.count = cnt;
                for (0..cnt) |i| res.positions[i] = positions[i];
                if (cnt > 0) {
                    res.found = true;
                    res.x = positions[0].x;
                    res.y = positions[0].y;
                    res.w = t.tw;
                    res.h = t.th;
                }
            }
            return res;
        }

        const is_known = self.theme != null and self.lang != null;
        const MatchResult = struct {
            kind: u8,
            score: f64,
            x: i32,
            y: i32,
            w: i32,
            h: i32,
            matched: bool,
        };
        var results: [6]MatchResult = undefined;
        var nres: usize = 0;
        var dark_results: usize = 0;
        var dark_matched = false;
        var default_matched = false;
        var best_dark: f64 = 0;
        var best_default: f64 = 0;
        var zh_matched = false;
        var en_matched = false;
        var share_matched = false;
        var best_zh: f64 = 0;
        var best_en: f64 = 0;

        for (paths[0..np]) |p| {
            const t = self.getTemplateFor(target, p.theme_s, p.lang_s, ch) orelse continue;
            if (self.matchSingle(t, t.bbox, opts)) |m| {
                const ok = !std.math.isInf(m.score) and m.score >= opts.threshold;
                const is_dark = (p.kind & 1) != 0;
                const is_zh = (p.kind & 2) != 0;
                const is_share = (p.kind & 4) != 0;
                if (nres < results.len) {
                    results[nres] = .{ .kind = p.kind, .score = m.score, .x = m.x, .y = m.y, .w = t.tw, .h = t.th, .matched = ok };
                    nres += 1;
                }
                if (is_dark) {
                    dark_results += 1;
                    if (ok) {
                        dark_matched = true;
                        if (m.score > best_dark) best_dark = m.score;
                    }
                } else {
                    if (ok) {
                        default_matched = true;
                        if (m.score > best_default) best_default = m.score;
                    }
                }
                if (ok) {
                    if (is_zh) {
                        zh_matched = true;
                        if (m.score > best_zh) best_zh = m.score;
                    } else if (is_share) {
                        share_matched = true;
                    } else {
                        en_matched = true;
                        if (m.score > best_en) best_en = m.score;
                    }
                    if (is_known) {
                        res.found = true;
                        res.x = m.x;
                        res.y = m.y;
                        res.w = t.tw;
                        res.h = t.th;
                        res.score = m.score;
                        return res;
                    }
                }
            }
        }
        if (nres == 0) return res;

        // AALC `_update_path_state_from_match_results` (MATCH_GAP = 0.15).
        const prev_theme = self.theme;
        const prev_lang = self.lang;
        const prev_dark_elim = self.is_dark_elim;
        const prev_zh_elim = self.is_zh_cn_elim;
        const gap = 0.15;
        if (dark_matched and !default_matched) {
            self.theme = .dark;
        } else if (default_matched and dark_results > 0 and !dark_matched) {
            self.theme = .default;
            self.is_dark_elim = true;
        } else if (dark_matched and default_matched) {
            if (best_default - best_dark > gap) {
                self.theme = .default;
                self.is_dark_elim = true;
            } else if (best_dark - best_default > gap) {
                self.theme = .dark;
            }
        }
        // share-only matches leave the language unknown, like AALC.
        if (zh_matched and !en_matched) {
            self.lang = .zh_cn;
        } else if (en_matched and !zh_matched) {
            self.lang = .en;
            self.is_zh_cn_elim = true;
        } else if (zh_matched and en_matched) {
            if (best_en - best_zh > gap) {
                self.lang = .en;
                self.is_zh_cn_elim = true;
            } else if (best_zh - best_en > gap) {
                self.lang = .zh_cn;
            }
        } else if (share_matched) {}
        if (self.theme != prev_theme or self.lang != prev_lang or
            self.is_dark_elim != prev_dark_elim or self.is_zh_cn_elim != prev_zh_elim)
        {
            self.clearImageCache();
        }

        // AALC returns the first matched path in theme/language priority order.
        for (results[0..nres]) |r| {
            if (r.matched) {
                res.found = true;
                res.x = r.x;
                res.y = r.y;
                res.w = r.w;
                res.h = r.h;
                res.score = r.score;
                return res;
            }
        }
        return res;
    }

    pub fn getTemplatePosition(self: *Engine, target: []const u8) ?struct { x: i32, y: i32, bbox: [4]i32 } {
        const b1440 = self.templateBbox(target) orelse return null;
        const ch: i32 = if (self.h > 0) self.h else 1440;
        const sc: f64 = @as(f64, @floatFromInt(ch)) / 1440.0;
        const lb: [4]i32 = .{
            @intFromFloat(@floor(@as(f64, @floatFromInt(b1440[0])) * sc)),
            @intFromFloat(@floor(@as(f64, @floatFromInt(b1440[1])) * sc)),
            @intFromFloat(@ceil(@as(f64, @floatFromInt(b1440[2])) * sc)),
            @intFromFloat(@ceil(@as(f64, @floatFromInt(b1440[3])) * sc)),
        };
        return .{
            .x = @divTrunc(lb[0] + lb[2], 2),
            .y = @divTrunc(lb[1] + lb[3], 2),
            .bbox = lb,
        };
    }

    pub fn templateBbox(self: *Engine, target: []const u8) ?[4]i32 {
        // ImageUtils.get_template_bbox: raw 1440-base non-zero bbox (unscaled).
        if (self.bbox_cache.get(target)) |b| return b;
        var paths: [6]PathInfo = undefined;
        const np = self.existingPaths(target, &paths);
        if (np == 0) return null;
        if (self.pack) |*p| {
            var key_buf: [512]u8 = undefined;
            var heap_key: ?[]u8 = null;
            defer if (heap_key) |hk| self.allocator.free(hk);
            const rel_key: []const u8 = formatRelKey(&key_buf, paths[0].theme_s, paths[0].lang_s, target) orelse blk: {
                const hk = std.fmt.allocPrint(self.allocator, "{s}/{s}/{s}", .{ paths[0].theme_s, paths[0].lang_s, target }) catch return null;
                for (hk) |*c| {
                    if (c.* == '\\') c.* = '/';
                }
                heap_key = hk;
                break :blk hk;
            };
            if (p.find(rel_key)) |entry| {
                const ob = entry.bboxI32();
                if (self.allocator.dupe(u8, target)) |key| {
                    self.bbox_cache.put(key, ob) catch self.allocator.free(key);
                } else |_| {}
                return ob;
            }
        }
        // Loose PNG fallback: load at current client height so the cached template is reused
        // for matching without creating a redundant 1440p copy; orig_bbox records 1440-base coords.
        const ch: i32 = if (self.h > 0) self.h else 1440;
        const t = self.getTemplateFor(target, paths[0].theme_s, paths[0].lang_s, ch) orelse return null;
        const ob: [4]i32 = t.orig_bbox orelse .{ 0, 0, t.tw, t.th };
        if (self.allocator.dupe(u8, target)) |key| {
            self.bbox_cache.put(key, ob) catch self.allocator.free(key);
        } else |_| {}
        return ob;
    }

    // ---------------- OCR text helpers ----------------

    pub const OcrLine = struct { text: []const u8, x: i32, y: i32, w: i32, h: i32 };

    fn ensureOcrRgbaBuf(self: *Engine, needed: usize) ?[]u8 {
        if (self.ocr_rgba_buf.len < needed) {
            const nb = self.allocator.alloc(u8, needed) catch return null;
            if (self.ocr_rgba_buf.len > 0) self.allocator.free(self.ocr_rgba_buf);
            self.ocr_rgba_buf = nb;
        }
        return self.ocr_rgba_buf[0..needed];
    }

    /// Swizzle only `rect` from native `self.bgra` into reusable `self.ocr_rgba_buf`.
    fn fillOcrRgbaRect(self: *Engine, rect: vision.Rect) ?vision.RgbaImage {
        const cw: usize = @intCast(rect.w);
        const chh: usize = @intCast(rect.h);
        const buf = self.ensureOcrRgbaBuf(cw * chh * 4) orelse return null;
        const fw: usize = @intCast(self.w);
        const rx: usize = @intCast(rect.x);
        const ry: usize = @intCast(rect.y);
        for (0..chh) |y| {
            const src_row = self.bgra[((ry + y) * fw + rx) * 4 ..];
            const dst_row = buf[y * cw * 4 ..];
            for (0..cw) |x| {
                const o = x * 4;
                dst_row[o] = src_row[o + 2];
                dst_row[o + 1] = src_row[o + 1];
                dst_row[o + 2] = src_row[o];
                dst_row[o + 3] = 255;
            }
        }
        return .{ .width = @intCast(cw), .height = @intCast(chh), .pix = buf };
    }

    /// AALC-aligned feature matching: normalize screenshot to 1440 height, apply
    /// `pic_crop` scaling, 2x bilinear resize both images, then ORB-like binary
    /// feature matching with ratio test + RANSAC inlier ratio (>= 0.3).
    pub fn findFeatureElement(self: *Engine, target: []const u8, my_crop: ?[4]i32, min_matches: i32) ?Pos {
        if (!self.has_frame or self.gray.len == 0 or self.w <= 0 or self.h <= 0) return null;
        var paths: [6]PathInfo = undefined;
        const np = self.existingPaths(target, &paths);
        if (np == 0) return null;
        const p = paths[0];
        const t = self.getTemplateFor(target, p.theme_s, p.lang_s, 1440) orelse return null;
        if (t.tw <= 0 or t.th <= 0 or t.gray.len == 0) return null;

        const src_h: usize = @intCast(self.h);
        const src_w: usize = @intCast(self.w);
        var norm_buf: ?[]u8 = null;
        defer if (norm_buf) |b| self.allocator.free(b);
        var shot: []const u8 = self.gray;
        var sw: usize = src_w;
        var sh: usize = src_h;
        if (src_h != 1440) {
            const nw: usize = @max(1, @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(src_w)) * 1440.0 / @as(f64, @floatFromInt(src_h))))));
            const nh: usize = 1440;
            const buf = self.allocator.alloc(u8, nw * nh) catch return null;
            if (self.cv.resize_gray(self.gray.ptr, @intCast(src_w), @intCast(src_h), buf.ptr, @intCast(nw), @intCast(nh)) != 0) {
                self.allocator.free(buf);
                return null;
            }
            norm_buf = buf;
            shot = buf;
            sw = nw;
            sh = nh;
        }

        var crop_x: i32 = 0;
        var crop_y: i32 = 0;
        var crop_w: usize = sw;
        var crop_h: usize = sh;
        if (my_crop) |c| {
            const sc: f64 = 1440.0 / @as(f64, @floatFromInt(src_h));
            const x1: i32 = @intFromFloat(@as(f64, @floatFromInt(c[0])) * sc);
            const y1: i32 = @intFromFloat(@as(f64, @floatFromInt(c[1])) * sc);
            const x2: i32 = @intFromFloat(@as(f64, @floatFromInt(c[2])) * sc);
            const y2: i32 = @intFromFloat(@as(f64, @floatFromInt(c[3])) * sc);
            const cx1 = std.math.clamp(x1, 0, @as(i32, @intCast(sw)));
            const cy1 = std.math.clamp(y1, 0, @as(i32, @intCast(sh)));
            const cx2 = std.math.clamp(x2, cx1, @as(i32, @intCast(sw)));
            const cy2 = std.math.clamp(y2, cy1, @as(i32, @intCast(sh)));
            if (cx2 <= cx1 or cy2 <= cy1) return null;
            crop_x = cx1;
            crop_y = cy1;
            crop_w = @intCast(cx2 - cx1);
            crop_h = @intCast(cy2 - cy1);
        }

        const crop_buf = self.allocator.alloc(u8, crop_w * crop_h) catch return null;
        defer self.allocator.free(crop_buf);
        for (0..crop_h) |yy| {
            const src_off = (@as(usize, @intCast(crop_y)) + yy) * sw + @as(usize, @intCast(crop_x));
            @memcpy(crop_buf[yy * crop_w .. (yy + 1) * crop_w], shot[src_off .. src_off + crop_w]);
        }

        // Upstream: cv2.resize(template, None, fx=2, fy=2, INTER_LINEAR) and same for target.
        const t2w: usize = @as(usize, @intCast(t.tw)) * 2;
        const t2h: usize = @as(usize, @intCast(t.th)) * 2;
        const s2w: usize = crop_w * 2;
        const s2h: usize = crop_h * 2;
        const t2 = self.allocator.alloc(u8, t2w * t2h) catch return null;
        defer self.allocator.free(t2);
        if (self.cv.resize_gray(t.gray.ptr, t.tw, t.th, t2.ptr, @intCast(t2w), @intCast(t2h)) != 0) return null;
        const s2 = self.allocator.alloc(u8, s2w * s2h) catch return null;
        defer self.allocator.free(s2);
        if (self.cv.resize_gray(crop_buf.ptr, @intCast(crop_w), @intCast(crop_h), s2.ptr, @intCast(s2w), @intCast(s2h)) != 0) return null;

        const mr = feature_match.matchGray(self.allocator, t2, t2w, t2h, s2, s2w, s2h, min_matches);
        if (!mr.matched) return null;
        const fx: f64 = @as(f64, mr.cx) / 2.0 + @as(f64, @floatFromInt(crop_x));
        const fy: f64 = @as(f64, mr.cy) / 2.0 + @as(f64, @floatFromInt(crop_y));
        const back: f64 = @as(f64, @floatFromInt(src_h)) / 1440.0;
        const ox: i32 = @intFromFloat(@round(fx * back));
        const oy: i32 = @intFromFloat(@round(fy * back));
        return .{ .x = std.math.clamp(ox, 0, @max(0, self.w - 1)), .y = std.math.clamp(oy, 0, @max(0, self.h - 1)) };
    }

    /// Exposes single-template lookup/matching for RetryMonitor without allocating extra sessions.
    pub fn getCv(self: *const Engine) ExtraCv {
        return self.cv;
    }

    pub fn matchRetryTemplate(self: *Engine, threshold: f64) ?Pos {
        if (!self.has_frame) return null;
        const langs = [_][]const u8{ "en", "zh_cn" };
        var best_score: f64 = threshold;
        var best_pos: ?Pos = null;
        for (langs) |lg| {
            const t = self.getTemplateFor("base/retry.png", "default", lg, self.h) orelse continue;
            if (self.matchSingle(t, t.bbox, .{ .threshold = threshold, .model = "clam" })) |m| {
                if (!std.math.isInf(m.score) and m.score >= best_score) {
                    best_score = m.score;
                    best_pos = .{ .x = m.x, .y = m.y };
                }
            }
        }
        return best_pos;
    }

    /// Exact port of AALC `module/ocr/ocr:_pad_text_crop`.
    pub fn padTextCropAlloc(self: *Engine, gray: []const u8, w: usize, h: usize) ?struct { buf: []u8, pw: usize, ph: usize, pad: usize } {
        if (h > 128 or w > 512 or w == 0 or h == 0) {
            const copy = self.allocator.dupe(u8, gray[0 .. w * h]) catch return null;
            return .{ .buf = copy, .pw = w, .ph = h, .pad = 0 };
        }
        var sum: f64 = 0;
        var sum_sq: f64 = 0;
        const n_border: usize = 2 * w + 2 * h;
        for (0..w) |x| {
            const t: f64 = @floatFromInt(gray[x]);
            const b: f64 = @floatFromInt(gray[(h - 1) * w + x]);
            sum += t + b;
            sum_sq += t * t + b * b;
        }
        for (0..h) |y| {
            const l: f64 = @floatFromInt(gray[y * w]);
            const r: f64 = @floatFromInt(gray[y * w + w - 1]);
            sum += l + r;
            sum_sq += l * l + r * r;
        }
        const mean = sum / @as(f64, @floatFromInt(n_border));
        const variance = @max(0.0, sum_sq / @as(f64, @floatFromInt(n_border)) - mean * mean);
        const std_dev = @sqrt(variance);
        const pad: usize = if (h < 30) 2 else if (std_dev < 2.0) 1 else 16;
        const fill_val: u8 = @intFromFloat(std.math.clamp(mean, 0.0, 255.0));
        const pw = w + 2 * pad;
        const ph = h + 2 * pad;
        const out = self.allocator.alloc(u8, pw * ph) catch return null;
        @memset(out, fill_val);
        for (0..h) |y| {
            const src_row = gray[y * w .. (y + 1) * w];
            const dst_off = (y + pad) * pw + pad;
            @memcpy(out[dst_off .. dst_off + w], src_row);
        }
        return .{ .buf = out, .pw = pw, .ph = ph, .pad = pad };
    }

    /// CLAHE (clipLimit=2.0, tileGridSize=(8,8)) matching AALC `module/ocr/ocr`.
    pub fn applyClaheGrayInPlace(self: *Engine, gray: []u8, w: usize, h: usize) void {
        if (w == 0 or h == 0) return;
        const tx: usize = @min(@as(usize, 8), w);
        const ty: usize = @min(@as(usize, 8), h);
        const out = self.allocator.alloc(u8, w * h) catch return;
        defer self.allocator.free(out);
        var luts: [64][256]u8 = undefined;
        var hist: [256]u32 = undefined;

        for (0..ty) |gy| {
            const y0 = (gy * h) / ty;
            const y1 = ((gy + 1) * h) / ty;
            for (0..tx) |gx| {
                const x0 = (gx * w) / tx;
                const x1 = ((gx + 1) * w) / tx;
                @memset(&hist, 0);
                var tile_px: u32 = 0;
                for (y0..y1) |y| {
                    const row = y * w;
                    for (x0..x1) |x| {
                        hist[gray[row + x]] += 1;
                        tile_px += 1;
                    }
                }
                if (tile_px == 0) {
                    for (0..256) |i| luts[gy * tx + gx][i] = @intCast(i);
                    continue;
                }
                const clip_limit: u32 = @max(1, @as(u32, @intFromFloat(@round(2.0 * @as(f64, @floatFromInt(tile_px)) / 256.0))));
                var excess: u32 = 0;
                for (&hist) |*hv| {
                    if (hv.* > clip_limit) {
                        excess += hv.* - clip_limit;
                        hv.* = clip_limit;
                    }
                }
                const avg_inc = excess / 256;
                const rem = excess % 256;
                for (0..256) |i| {
                    hist[i] += avg_inc + (if (i < rem) @as(u32, 1) else 0);
                }
                var cdf: u32 = 0;
                const scale_f = 255.0 / @as(f64, @floatFromInt(tile_px));
                for (0..256) |i| {
                    cdf += hist[i];
                    luts[gy * tx + gx][i] = @intFromFloat(std.math.clamp(@round(@as(f64, @floatFromInt(cdf)) * scale_f), 0.0, 255.0));
                }
            }
        }

        const tw_f: f64 = @as(f64, @floatFromInt(w)) / @as(f64, @floatFromInt(tx));
        const th_f: f64 = @as(f64, @floatFromInt(h)) / @as(f64, @floatFromInt(ty));
        for (0..h) |y| {
            const yf = (@as(f64, @floatFromInt(y)) + 0.5) / th_f - 0.5;
            const cy0: i32 = @intFromFloat(@floor(yf));
            const wy = std.math.clamp(yf - @floor(yf), 0.0, 1.0);
            const gy0: usize = @intCast(std.math.clamp(cy0, 0, @as(i32, @intCast(ty - 1))));
            const gy1: usize = @intCast(std.math.clamp(cy0 + 1, 0, @as(i32, @intCast(ty - 1))));
            const row = y * w;
            for (0..w) |x| {
                const xf = (@as(f64, @floatFromInt(x)) + 0.5) / tw_f - 0.5;
                const cx0: i32 = @intFromFloat(@floor(xf));
                const wx = std.math.clamp(xf - @floor(xf), 0.0, 1.0);
                const gx0: usize = @intCast(std.math.clamp(cx0, 0, @as(i32, @intCast(tx - 1))));
                const gx1: usize = @intCast(std.math.clamp(cx0 + 1, 0, @as(i32, @intCast(tx - 1))));
                const pv = gray[row + x];
                const v00: f64 = @floatFromInt(luts[gy0 * tx + gx0][pv]);
                const v10: f64 = @floatFromInt(luts[gy0 * tx + gx1][pv]);
                const v01: f64 = @floatFromInt(luts[gy1 * tx + gx0][pv]);
                const v11: f64 = @floatFromInt(luts[gy1 * tx + gx1][pv]);
                const top = v00 * (1.0 - wx) + v10 * wx;
                const bot = v01 * (1.0 - wx) + v11 * wx;
                out[row + x] = @intFromFloat(std.math.clamp(@round(top * (1.0 - wy) + bot * wy), 0.0, 255.0));
            }
        }
        @memcpy(gray[0 .. w * h], out);
    }

    const PreparedOcr = struct { lines: []OcrLine, pad: usize };

    /// Core det+rec pipeline on an already-prepared grayscale buffer:
    /// pad (AALC _pad_text_crop) -> CLAHE (always, matching ocr.run) -> areaLines.
    /// Returned lines are in padded-image coordinates; free with freeOcrLines(self.allocator).
    fn ocrGrayPrepared(self: *Engine, proc_gray: []const u8, pw_s: usize, ph_s: usize) ?PreparedOcr {
        const o = self.ensureOcr() orelse return null;
        const padded = self.padTextCropAlloc(proc_gray, pw_s, ph_s) orelse return null;
        defer self.allocator.free(padded.buf);
        self.applyClaheGrayInPlace(padded.buf, padded.pw, padded.ph);

        const rgba = self.ensureOcrRgbaBuf(padded.pw * padded.ph * 4) orelse return null;
        for (0..padded.pw * padded.ph) |i| {
            const v = padded.buf[i];
            const off = i * 4;
            rgba[off] = v;
            rgba[off + 1] = v;
            rgba[off + 2] = v;
            rgba[off + 3] = 255;
        }
        const img = vision.RgbaImage{ .width = @intCast(padded.pw), .height = @intCast(padded.ph), .pix = rgba };
        const raw_lines = o.asOcr().areaLines(self.allocator, &img, .{
            .det_max_side = 1600,
            .det_min_side = 96,
            .box_thresh = 0.5,
            .unclip_ratio = 1.6,
            .use_dilation = true,
            .min_text_score = 0.5,
        }) catch return null;
        defer ocr_mod.freeLines(self.allocator, raw_lines);
        const out = self.allocator.alloc(OcrLine, raw_lines.len) catch return null;
        for (raw_lines, 0..) |ln, i| {
            out[i] = .{
                .text = self.allocator.dupe(u8, ln.text) catch "",
                .x = ln.rect.x,
                .y = ln.rect.y,
                .w = ln.rect.w,
                .h = ln.rect.h,
            };
        }
        return .{ .lines = out, .pad = padded.pad };
    }

    fn morph3x3(self: *Engine, src: []const u8, w: usize, h: usize, erode: bool) []u8 {
        const dst = self.allocator.alloc(u8, w * h) catch return &.{};
        for (0..h) |y| {
            const y0 = if (y > 0) y - 1 else 0;
            const y1 = if (y + 1 < h) y + 1 else h - 1;
            for (0..w) |x| {
                const x0 = if (x > 0) x - 1 else 0;
                const x1 = if (x + 1 < w) x + 1 else w - 1;
                var best: u8 = if (erode) 255 else 0;
                var yy = y0;
                while (yy <= y1) : (yy += 1) {
                    var xx = x0;
                    while (xx <= x1) : (xx += 1) {
                        const v = src[yy * w + xx];
                        if (erode) {
                            if (v < best) best = v;
                        } else {
                            if (v > best) best = v;
                        }
                    }
                }
                dst[y * w + x] = best;
            }
        }
        return dst;
    }

    /// AALC team_formation.deal_with_spills OCR helper: crop gray, optional strict
    /// threshold (invert → THRESH_BINARY_INV), optional 3x3 erode/dilate, then paste
    /// centered into a 300x300 black canvas and run pad+CLAHE+det+rec OCR.
    /// Returned lines are in canvas coordinates; caller frees via freeOcrLines(eng.allocator).
    pub fn ocrCanvasLines(self: *Engine, crop: ?[4]i32, threshold: ?f64, invert: bool, erode_iters: i32, dilate_iters: i32) []OcrLine {
        if (!self.has_frame or self.gray.len == 0) return &.{};
        var rect: vision.Rect = .{ .x = 0, .y = 0, .w = self.w, .h = self.h };
        if (crop) |c| {
            const x1 = @max(0, @min(self.w - 1, c[0]));
            const y1 = @max(0, @min(self.h - 1, c[1]));
            const x2 = @max(x1 + 1, @min(self.w, c[2]));
            const y2 = @max(y1 + 1, @min(self.h, c[3]));
            rect = .{ .x = x1, .y = y1, .w = x2 - x1, .h = y2 - y1 };
        }
        const cw: usize = @intCast(rect.w);
        const chh: usize = @intCast(rect.h);
        if (cw == 0 or chh == 0) return &.{};
        var cur = self.allocator.alloc(u8, cw * chh) catch return &.{};
        defer self.allocator.free(cur);
        const fw: usize = @intCast(self.w);
        const rx: usize = @intCast(rect.x);
        const ry: usize = @intCast(rect.y);
        for (0..chh) |yy| {
            const grow = self.gray[(ry + yy) * fw + rx ..];
            const drow = cur[yy * cw .. (yy + 1) * cw];
            if (threshold) |t| {
                for (0..cw) |xx| {
                    const gf: f64 = @floatFromInt(grow[xx]);
                    if (invert) {
                        drow[xx] = if (gf <= t) 255 else 0;
                    } else {
                        drow[xx] = if (gf > t) 255 else 0;
                    }
                }
            } else {
                @memcpy(drow, grow[0..cw]);
            }
        }
        var iter: i32 = 0;
        while (iter < @max(0, erode_iters)) : (iter += 1) {
            const next = self.morph3x3(cur, cw, chh, true);
            if (next.len == 0) break;
            self.allocator.free(cur);
            cur = next;
        }
        iter = 0;
        while (iter < @max(0, dilate_iters)) : (iter += 1) {
            const next = self.morph3x3(cur, cw, chh, false);
            if (next.len == 0) break;
            self.allocator.free(cur);
            cur = next;
        }

        const canvas: usize = 300;
        const canvas_buf = self.allocator.alloc(u8, canvas * canvas) catch return &.{};
        defer self.allocator.free(canvas_buf);
        @memset(canvas_buf, 0);
        const x_off: i32 = @divTrunc(@as(i32, @intCast(canvas)) - @as(i32, @intCast(cw)), 2);
        const y_off: i32 = @divTrunc(@as(i32, @intCast(canvas)) - @as(i32, @intCast(chh)), 2);
        for (0..chh) |yy| {
            const dy = y_off + @as(i32, @intCast(yy));
            if (dy < 0 or dy >= @as(i32, @intCast(canvas))) continue;
            for (0..cw) |xx| {
                const dx = x_off + @as(i32, @intCast(xx));
                if (dx < 0 or dx >= @as(i32, @intCast(canvas))) continue;
                canvas_buf[@as(usize, @intCast(dy)) * canvas + @as(usize, @intCast(dx))] = cur[yy * cw + xx];
            }
        }
        const prep = self.ocrGrayPrepared(canvas_buf, canvas, canvas) orelse return &.{};
        const pad_i: i32 = @intCast(prep.pad);
        for (prep.lines) |*ln| {
            ln.x -= pad_i;
            ln.y -= pad_i;
        }
        return prep.lines;
    }

    /// Runs AALC-aligned det+rec OCR on grayscale crop (with CLAHE, small-crop padding,
    /// optional scale upscaling and binarization/inRange, det_max_side=1600, min_side=96,
    /// box_thresh=0.5, unclip_ratio=1.6, use_dilation=true, min_text_score=0.5).
    /// `bin_thresh`: cv2.threshold strict `>` (THRESH_BINARY; invert → THRESH_BINARY_INV).
    /// `in_range`: cv2.inRange inclusive [low, high].
    pub fn ocrLinesEx(self: *Engine, my_crop: ?[4]i32, scale_opt: f64, bin_thresh: ?f64, invert: bool, in_range: ?[2]u8) []const OcrLine {
        if (!self.has_frame or self.gray.len == 0) return &.{};
        var rect: vision.Rect = .{ .x = 0, .y = 0, .w = self.w, .h = self.h };
        if (my_crop) |c| {
            const x1 = @max(0, @min(self.w - 1, c[0]));
            const y1 = @max(0, @min(self.h - 1, c[1]));
            const x2 = @max(x1 + 1, @min(self.w, c[2]));
            const y2 = @max(y1 + 1, @min(self.h, c[3]));
            rect = .{ .x = x1, .y = y1, .w = x2 - x1, .h = y2 - y1 };
        }
        const scale_eff = if (scale_opt > 0.25 and scale_opt <= 4.0) scale_opt else 1.0;
        const scale_x100: u16 = @intFromFloat(@round(scale_eff * 100.0));
        const th_key: f32 = if (bin_thresh) |t| @floatCast(t) else -1.0;
        const has_range = in_range != null;
        const range_low: u8 = if (in_range) |r| r[0] else 0;
        const range_high: u8 = if (in_range) |r| r[1] else 0;
        if (self.ocr_cache_seq != self.frame_seq) {
            self.clearOcrCache();
            self.ocr_cache_seq = self.frame_seq;
        }
        for (self.ocr_cache[0..self.ocr_cache_count]) |e| {
            if (e.rect.x == rect.x and e.rect.y == rect.y and e.rect.w == rect.w and e.rect.h == rect.h and
                e.scale_x100 == scale_x100 and e.bin_thresh == th_key and e.invert == invert and
                e.in_range == has_range and e.range_low == range_low and e.range_high == range_high)
            {
                return e.lines;
            }
        }

        const cw0: usize = @intCast(rect.w);
        const ch0: usize = @intCast(rect.h);
        const base_gray = self.allocator.alloc(u8, cw0 * ch0) catch return &.{};
        defer self.allocator.free(base_gray);
        const fw: usize = @intCast(self.w);
        const rx: usize = @intCast(rect.x);
        const ry: usize = @intCast(rect.y);
        for (0..ch0) |yy| {
            const grow = self.gray[(ry + yy) * fw + rx ..];
            const drow = base_gray[yy * cw0 .. (yy + 1) * cw0];
            if (in_range) |rng| {
                for (0..cw0) |xx| {
                    const g = grow[xx];
                    drow[xx] = if (g >= rng[0] and g <= rng[1]) 255 else 0;
                }
            } else if (bin_thresh) |bt| {
                for (0..cw0) |xx| {
                    const gf: f64 = @floatFromInt(grow[xx]);
                    if (invert) {
                        drow[xx] = if (gf <= bt) 255 else 0;
                    } else {
                        drow[xx] = if (gf > bt) 255 else 0;
                    }
                }
            } else if (invert) {
                for (0..cw0) |xx| drow[xx] = 255 - grow[xx];
            } else {
                @memcpy(drow, grow[0..cw0]);
            }
        }

        var proc_gray = base_gray;
        var owned_scaled: ?[]u8 = null;
        defer if (owned_scaled) |s| self.allocator.free(s);
        var pw_s: usize = cw0;
        var ph_s: usize = ch0;
        if (scale_x100 != 100) {
            const nw: usize = @max(4, @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(cw0)) * scale_eff))));
            const nh: usize = @max(4, @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(ch0)) * scale_eff))));
            const scaled = self.allocator.alloc(u8, nw * nh) catch return &.{};
            if (self.cv.resize_gray(base_gray.ptr, @intCast(cw0), @intCast(ch0), scaled.ptr, @intCast(nw), @intCast(nh)) == 0) {
                owned_scaled = scaled;
                proc_gray = scaled;
                pw_s = nw;
                ph_s = nh;
            } else {
                self.allocator.free(scaled);
            }
        }

        const prep = self.ocrGrayPrepared(proc_gray, pw_s, ph_s) orelse return &.{};
        defer self.freeOcrLines(prep.lines, self.allocator);
        const raw_lines = prep.lines;
        const out = self.allocator.alloc(OcrLine, raw_lines.len) catch return &.{};
        const pad_f: f64 = @floatFromInt(prep.pad);
        for (raw_lines, 0..) |ln, i| {
            const txt = self.allocator.dupe(u8, ln.text) catch "";
            const bx0 = std.math.clamp((@as(f64, @floatFromInt(ln.x)) - pad_f) / scale_eff, 0.0, @as(f64, @floatFromInt(rect.w - 1)));
            const by0 = std.math.clamp((@as(f64, @floatFromInt(ln.y)) - pad_f) / scale_eff, 0.0, @as(f64, @floatFromInt(rect.h - 1)));
            const bx1 = std.math.clamp((@as(f64, @floatFromInt(ln.x + ln.w)) - pad_f) / scale_eff, bx0, @as(f64, @floatFromInt(rect.w)));
            const by1 = std.math.clamp((@as(f64, @floatFromInt(ln.y + ln.h)) - pad_f) / scale_eff, by0, @as(f64, @floatFromInt(rect.h)));
            const lw = @max(1, @as(i32, @intFromFloat(@round(bx1 - bx0))));
            const lh = @max(1, @as(i32, @intFromFloat(@round(by1 - by0))));
            out[i] = .{
                .text = txt,
                .x = rect.x + @as(i32, @intFromFloat(@round((bx0 + bx1) * 0.5))),
                .y = rect.y + @as(i32, @intFromFloat(@round((by0 + by1) * 0.5))),
                .w = lw,
                .h = lh,
            };
        }
        if (self.ocr_cache_count >= self.ocr_cache.len) {
            self.freeOcrLines(self.ocr_cache[0].lines, self.allocator);
            var i: usize = 1;
            while (i < self.ocr_cache_count) : (i += 1) {
                self.ocr_cache[i - 1] = self.ocr_cache[i];
            }
            self.ocr_cache_count -= 1;
        }
        self.ocr_cache[self.ocr_cache_count] = .{
            .rect = rect,
            .scale_x100 = scale_x100,
            .bin_thresh = th_key,
            .invert = invert,
            .in_range = has_range,
            .range_low = range_low,
            .range_high = range_high,
            .lines = out,
        };
        self.ocr_cache_count += 1;
        return out;
    }

    /// Runs det+rec on my_crop (or full frame) with intra-frame caching.
    /// Returned slice is borrowed from the engine's intra-frame OCR cache (valid until next frame).
    pub fn ocrLinesBorrowed(self: *Engine, my_crop: ?[4]i32) []const OcrLine {
        return self.ocrLinesEx(my_crop, 1.0, null, false, null);
    }

    /// Runs det+rec on my_crop (or full frame). Returns caller-owned list of lines (freed via freeOcrLines).
    pub fn ocrLines(self: *Engine, my_crop: ?[4]i32, allocator: std.mem.Allocator) []OcrLine {
        const cached = self.ocrLinesBorrowed(my_crop);
        if (cached.len == 0) return &.{};
        const out = allocator.alloc(OcrLine, cached.len) catch return &.{};
        for (cached, 0..) |ln, i| {
            out[i] = .{
                .text = if (ln.text.len > 0) (allocator.dupe(u8, ln.text) catch "") else "",
                .x = ln.x,
                .y = ln.y,
                .w = ln.w,
                .h = ln.h,
            };
        }
        return out;
    }

    pub fn freeOcrLines(self: *Engine, lines: []OcrLine, allocator: std.mem.Allocator) void {
        _ = self;
        for (lines) |ln| {
            if (ln.text.len > 0) allocator.free(ln.text);
        }
        if (lines.len > 0) allocator.free(lines);
    }

    pub fn findInOcrLines(lines: []const OcrLine, target: []const u8) ?Pos {
        if (target.len == 0) return null;
        // Pass 1: lowercase substring; Pass 2: lowercase without spaces (AALC find_str_in_text).
        for (lines) |ln| {
            if (containsIgnoreCase(ln.text, target)) return .{ .x = ln.x, .y = ln.y };
        }
        for (lines) |ln| {
            if (containsIgnoreSpace(ln.text, target)) return .{ .x = ln.x, .y = ln.y };
        }
        return null;
    }

    pub const TextMatch = struct {
        kind: enum { none, point, dict_entry } = .none,
        pos: Pos = .{ .x = 0, .y = 0 },
        matched_key: []const u8 = "",
        dict_index: usize = 0,
        all_ok: bool = true,
    };

    pub fn matchOcrTarget(self: *Engine, lines: []const OcrLine, target_keys: []const []const u8, is_dict: bool, all_text: bool) TextMatch {
        _ = self;
        var res = TextMatch{};
        if (target_keys.len == 0) return res;
        if (is_dict) {
            for (target_keys, 0..) |key, idx| {
                if (findInOcrLines(lines, key)) |p| {
                    res.kind = .dict_entry;
                    res.pos = p;
                    res.matched_key = key;
                    res.dict_index = idx;
                    return res;
                }
            }
            return res;
        }
        if (all_text) {
            for (target_keys) |key| {
                if (findInOcrLines(lines, key) == null) {
                    res.all_ok = false;
                    return res;
                }
            }
            res.kind = .point;
            res.all_ok = true;
            return res;
        }
        for (target_keys) |key| {
            if (findInOcrLines(lines, key)) |p| {
                res.kind = .point;
                res.pos = p;
                res.matched_key = key;
                return res;
            }
        }
        return res;
    }

    pub fn recTextCrop(self: *Engine, crop: [4]i32, allocator: std.mem.Allocator) ?[]const u8 {
        const o = self.ensureOcr() orelse return null;
        if (!self.has_frame) return null;
        const x1 = @max(0, @min(self.w - 1, crop[0]));
        const y1 = @max(0, @min(self.h - 1, crop[1]));
        const x2 = @max(x1 + 1, @min(self.w, crop[2]));
        const y2 = @max(y1 + 1, @min(self.h, crop[3]));
        const rect = vision.Rect{ .x = x1, .y = y1, .w = x2 - x1, .h = y2 - y1 };
        const img = self.fillOcrRgbaRect(rect) orelse return null;
        const res = o.asOcr().text(allocator, &img, .{ .x = 0, .y = 0, .w = rect.w, .h = rect.h }) catch return null;
        return res.text;
    }

    pub fn recTextFullFrameGrayBinarize(self: *Engine, crop: [4]i32, threshold_gray: ?f64, invert: bool, allocator: std.mem.Allocator) ?[]const u8 {
        // Used by AALC turn_ocr / enkephalin OCR: threshold on gray crop before rec-only OCR.
        // cv2.threshold(THRESH_BINARY) is strict `>`; THRESH_BINARY_INV = (g>t?255:0) inverted;
        // without a threshold, invert is a plain 255-g.
        const o = self.ensureOcr() orelse return null;
        if (!self.has_frame) return null;
        const x1 = @max(0, @min(self.w - 1, crop[0]));
        const y1 = @max(0, @min(self.h - 1, crop[1]));
        const x2 = @max(x1 + 1, @min(self.w, crop[2]));
        const y2 = @max(y1 + 1, @min(self.h, crop[3]));
        const cw: usize = @intCast(x2 - x1);
        const chh: usize = @intCast(y2 - y1);
        const rgba = self.ensureOcrRgbaBuf(cw * chh * 4) orelse return null;
        const fw: usize = @intCast(self.w);
        const rx: usize = @intCast(x1);
        const ry: usize = @intCast(y1);
        for (0..chh) |yy| {
            const grow = self.gray[(ry + yy) * fw + rx ..];
            const drow = rgba[yy * cw * 4 ..];
            for (0..cw) |xx| {
                var g = grow[xx];
                if (threshold_gray) |t| {
                    const b: u8 = if (@as(f64, @floatFromInt(g)) > t) 255 else 0;
                    g = if (invert) 255 - b else b;
                } else if (invert) {
                    g = 255 - g;
                }
                const off = xx * 4;
                drow[off] = g;
                drow[off + 1] = g;
                drow[off + 2] = g;
                drow[off + 3] = 255;
            }
        }
        const img = vision.RgbaImage{ .width = @intCast(cw), .height = @intCast(chh), .pix = rgba };
        const res = o.asOcr().text(allocator, &img, .{ .x = 0, .y = 0, .w = @intCast(cw), .h = @intCast(chh) }) catch return null;
        return res.text;
    }

    // ---------------- Color red-dot regions (AALC) ----------------

    pub fn findColorRegions(
        self: *Engine,
        roi1440: [4]i32,
        r_min: c_int,
        rg_diff_min: c_int,
        g_max: c_int,
        b_max: c_int,
        min_area_1440: f64,
        min_dist_1440: f64,
        close_size: c_int,
        close_iter: c_int,
        out: []ColorRegion,
    ) ?usize {
        if (!self.has_frame or out.len == 0) return null;
        const s = self.scale();
        const x1: i32 = @max(0, @min(self.w, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[0])) * s)))));
        const y1: i32 = @max(0, @min(self.h, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[1])) * s)))));
        const x2: i32 = @max(0, @min(self.w, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[2])) * s)))));
        const y2: i32 = @max(0, @min(self.h, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[3])) * s)))));
        if (x2 <= x1 or y2 <= y1) return 0;
        var cx: [64]f64 = undefined;
        var cy: [64]f64 = undefined;
        var ca: [64]f64 = undefined;
        var cnt: c_int = 0;
        const rc = self.cv.red_regions_bgra(self.bgra.ptr, self.w, self.h, x1, y1, x2, y2, r_min, rg_diff_min, g_max, b_max, min_area_1440 * s * s, min_dist_1440 * s, close_size, close_iter, 64, &cx, &cy, &ca, &cnt);
        if (rc != 0) return null;
        if (cnt <= 0) return 0;
        const n: usize = @min(out.len, @as(usize, @intCast(cnt)));
        for (0..n) |i| out[i] = .{ .x = @intFromFloat(cx[i]), .y = @intFromFloat(cy[i]), .area = ca[i] };
        return n;
    }

    pub fn findRedDotRegions(self: *Engine, roi1440: [4]i32, min_area_1440: f64, min_dist_1440: f64, out: []Pos) usize {
        var regs: [64]ColorRegion = undefined;
        const cap = @min(out.len, regs.len);
        const n = self.findColorRegions(roi1440, 110, 100, 30, 30, min_area_1440, min_dist_1440, 3, 2, regs[0..cap]) orelse return 0;
        for (0..n) |i| out[i] = .{ .x = regs[i].x, .y = regs[i].y };
        return n;
    }

    // ---------------- Mouse / Keyboard (AALC Input) ----------------

    fn clientH(self: *Engine) i32 {
        return if (self.h > 0) self.h else 1080;
    }

    fn ensureHwnd(self: *Engine) bool {
        if (self.hwnd != null and win32.wni_is_window(self.hwnd) != 0) return true;
        var h: ?*anyopaque = null;
        if (win32.wni_find_window(self.exe_name.ptr, window_class_hint, window_title_hint, &h) == 0) return false;
        self.hwnd = h;
        self.last_wgc_seq = 0;
        return true;
    }

    fn clientW(self: *Engine) i32 {
        return if (self.w > 0) self.w else 1920;
    }

    fn clientScale1080(self: *Engine) f64 {
        return @as(f64, @floatFromInt(self.clientH())) / 1080.0;
    }

    fn offsetPoint(self: *Engine, x: i32, y: i32, offset: bool) Pos {
        if (!offset) return .{ .x = x, .y = y };
        const w = self.clientW();
        const h = self.clientH();
        const dx: i32 = @intCast(randBelow(21));
        const dy: i32 = @intCast(randBelow(21));
        var nx = x + dx - 10;
        var ny = y + dy - 10;
        if (nx < 0) nx = 0;
        if (nx > w) nx = w;
        if (ny < 0) ny = 0;
        if (ny > h) ny = h;
        return .{ .x = nx, .y = ny };
    }

    fn saveCursor(self: *Engine) ?Pos {
        if (self.sim.active) return null;
        var cx: c_int = 0;
        var cy: c_int = 0;
        if (win32.wni_cursor_screen(&cx, &cy) == 0) return null;
        return .{ .x = cx, .y = cy };
    }

    fn restoreCursor(self: *Engine, p: ?Pos) void {
        if (self.sim.active) return;
        if (p) |pt| _ = win32.wni_set_cursor_screen(pt.x, pt.y);
    }

    fn simNorm(self: *Engine, x: i32, y: i32) struct { x: f64, y: f64 } {
        const w: f64 = @floatFromInt(@max(1, self.clientW()));
        const h: f64 = @floatFromInt(@max(1, self.clientH()));
        return .{ .x = @as(f64, @floatFromInt(x)) / w, .y = @as(f64, @floatFromInt(y)) / h };
    }

    fn resolveMoveBack(self: *Engine, override: ?bool, default_bg: bool, default_fg: bool, default_wm: bool) bool {
        if (override) |b| return b;
        return switch (self.input_type) {
            .background => default_bg,
            .foreground => default_fg,
            .window_move => default_wm,
        };
    }

    fn simTap(self: *Engine, x: i32, y: i32, times: i32) bool {
        const dev = self.simDevice() orelse return false;
        const n = self.simNorm(x, y);
        const cnt: i32 = @max(1, @min(times, 20));
        var i: i32 = 0;
        while (i < cnt) : (i += 1) {
            dev.tap(n.x, n.y) catch return false;
            if (i + 1 < cnt) self.sleepMs(60);
        }
        return true;
    }

    fn simSwipe(self: *Engine, x0: i32, y0: i32, x1: i32, y1: i32, dur_ms: i32, hold_ms: i32) bool {
        const dev = self.simDevice() orelse return false;
        const a = self.simNorm(x0, y0);
        const b = self.simNorm(x1, y1);
        const duration: i32 = @max(1, dur_ms);
        if (hold_ms > 0) {
            // end_hold 交给设备端 helper 本地执行，避免主机先抬手再等待。
            const handled = dev.swipeHold(a.x, a.y, b.x, b.y, duration, hold_ms) catch return false;
            if (handled) return true;
        }
        dev.swipe(a.x, a.y, b.x, b.y, duration) catch return false;
        if (hold_ms > 0) self.sleepMs(hold_ms);
        return true;
    }

    /// Click-interval throttle (AALC automation.mouse_action_with_pos / click_element).
    pub fn throttleClick(self: *Engine, interval_ms: i64) bool {
        if (interval_ms <= 0) return true;
        const now = @as(i64, @intCast(GetTickCount64()));
        if (self.last_click_ms == 0) self.last_click_ms = now;
        const eff = if (self.humanizer.isEnabled()) self.humanizer.jitterIntervalMs(interval_ms) else interval_ms;
        const wait = eff - (now - self.last_click_ms);
        if (wait > 0) {
            if (self.sleepUsCancelable(@intCast(@min(wait, 60_000) * 1000))) return false;
        }
        return true;
    }

    pub fn markClickNow(self: *Engine) void {
        self.last_click_ms = @as(i64, @intCast(GetTickCount64()));
    }

    fn execMoveCursor(self: *Engine, to_x: i32, to_y: i32, target_w: f64, left_down: bool) bool {
        const win_w = self.clientW();
        const win_h = self.clientH();
        var cur_x: c_int = 0;
        var cur_y: c_int = 0;
        const in_client = win32.wni_get_cursor_client(self.hwnd, &cur_x, &cur_y) != 0;
        const start = if (in_client) blk: {
            self.humanizer.syncCursor(cur_x, cur_y);
            break :blk humanizer_mod.Point{ .x = cur_x, .y = cur_y };
        } else if (self.humanizer.lastCursor()) |lc| lc else self.humanizer.pickBlankPoint(win_w, win_h, self.clientScale1080());

        const plan = self.humanizer.planMove(start.x, start.y, to_x, to_y, target_w, win_w, win_h);
        const ld: c_int = if (left_down) 1 else 0;
        for (plan.slice()) |s| {
            if (self.isCancelled()) return false;
            _ = win32.wni_mouse_move_raw(self.hwnd, s.x, s.y, ld);
            self.humanizer.recordCursor(s.x, s.y);
            if (self.sleepUsCancelable(s.dt_us)) return false;
        }
        self.humanizer.recordCursor(to_x, to_y);
        return true;
    }

    fn execHumanSwipePlan(self: *Engine, plan: *const humanizer_mod.SwipePlan, target_w: f64) void {
        if (win32.wni_activate_window(self.hwnd) == 0) return;
        if (!self.execMoveCursor(plan.start_x, plan.start_y, target_w, false)) return;
        if (win32.wni_mouse_down_raw(self.hwnd, plan.start_x, plan.start_y) == 0) return;
        var last_x = plan.start_x;
        var last_y = plan.start_y;
        // Always release left button even if cancelled mid-gesture.
        defer {
            _ = win32.wni_mouse_up_raw(self.hwnd, last_x, last_y);
            self.humanizer.recordCursor(last_x, last_y);
        }
        if (plan.pre_hold_us > 0) {
            if (self.sleepUsCancelable(plan.pre_hold_us)) return;
        }
        for (plan.steps.slice()) |s| {
            if (self.isCancelled()) return;
            _ = win32.wni_mouse_move_raw(self.hwnd, s.x, s.y, 1);
            last_x = s.x;
            last_y = s.y;
            if (self.sleepUsCancelable(s.dt_us)) return;
        }
        if (plan.end_hold_us > 0) {
            _ = self.sleepUsCancelable(plan.end_hold_us);
        }
    }

    pub fn mouseClickEx(self: *Engine, x: i32, y: i32, box_w: i32, box_h: i32, allow_offset: bool, times: i32, move_back: ?bool) bool {
        const mb = self.resolveMoveBack(move_back, false, false, false);
        if (self.sim.active) {
            const tgt = self.offsetPoint(x, y, allow_offset);
            const ok = self.simTap(tgt.x, tgt.y, times);
            if (ok) self.markClickNow();
            return ok;
        }
        if (!self.ensureHwnd()) return false;
        const saved = if (mb) self.saveCursor() else null;
        defer self.restoreCursor(saved);
        if (self.humanizer.isEnabled()) {
            const pause = self.humanizer.maybeMicroPauseUs();
            if (pause > 0 and self.sleepUsCancelable(pause)) return false;

            const win_w = self.clientW();
            const win_h = self.clientH();
            const sc = self.clientScale1080();
            const tgt = self.humanizer.sampleTargetPoint(x, y, box_w, box_h, sc, allow_offset, win_w, win_h);
            const eff_w: f64 = if (box_w > 0) @floatFromInt(box_w) else 64.0 * sc;
            if (win32.wni_activate_window(self.hwnd) == 0) return false;
            if (!self.execMoveCursor(tgt.x, tgt.y, eff_w, false)) return false;
            const cp = self.humanizer.planClick(false, times, sc, tgt.x, tgt.y, box_w, box_h, win_w, win_h);
            for (cp.slice()) |a| {
                if (self.isCancelled()) return false;
                if (a.pre_us > 0 and self.sleepUsCancelable(a.pre_us)) return false;
                if (win32.wni_mouse_down_raw(self.hwnd, a.down_x, a.down_y) == 0) return false;
                win32.wni_sleep_us(a.hold_us);
                if (a.up_x != a.down_x or a.up_y != a.down_y) {
                    _ = win32.wni_mouse_move_raw(self.hwnd, a.up_x, a.up_y, 1);
                    // Avoid same-tick coalescing between drift move and LEFTUP in Unity/RDP.
                    win32.wni_sleep_us(10_000);
                }
                _ = win32.wni_mouse_up_raw(self.hwnd, a.up_x, a.up_y);
                self.humanizer.recordCursor(a.up_x, a.up_y);
                if (a.post_us > 0 and self.sleepUsCancelable(a.post_us)) return false;
            }
            self.markClickNow();
            return true;
        }
        const tgt = self.offsetPoint(x, y, allow_offset);
        const ok = win32.wni_tap(self.hwnd, tgt.x, tgt.y, times) != 0;
        if (ok) self.markClickNow();
        return ok;
    }

    pub fn mouseClick(self: *Engine, x: i32, y: i32, times: i32) bool {
        return self.mouseClickEx(x, y, 0, 0, false, times, null);
    }

    pub fn mouseClickPosEx(self: *Engine, x: i32, y: i32, box_w: i32, box_h: i32, offset: bool, times: i32, dx: i32, dy: i32, action: []const u8, drag_ms: i32, move_back: ?bool) void {
        if (std.mem.eql(u8, action, "drag")) {
            const dt = if (drag_ms > 0) drag_ms else 100;
            const hold = @max(@as(i32, 500), @divTrunc(dt * 3, 10));
            const mb = self.resolveMoveBack(move_back, false, false, false);
            if (self.sim.active) {
                const p = self.offsetPoint(x, y, offset);
                _ = self.simSwipe(p.x, p.y, p.x + dx, p.y + dy, dt, hold);
                self.markClickNow();
                return;
            }
            if (!self.ensureHwnd()) return;
            const saved = if (mb) self.saveCursor() else null;
            defer self.restoreCursor(saved);
            if (self.humanizer.isEnabled()) {
                const win_w = self.clientW();
                const win_h = self.clientH();
                const sc = self.clientScale1080();
                const p = self.humanizer.sampleTargetPoint(x, y, box_w, box_h, sc, offset, win_w, win_h);
                const plan = self.humanizer.planSwipe(p.x, p.y, p.x + dx, p.y + dy, .drag_map, dt, hold, sc, win_w, win_h);
                self.execHumanSwipePlan(&plan, 56.0 * sc);
                self.markClickNow();
                return;
            }
            const p = self.offsetPoint(x, y, offset);
            self.sleepMs(200);
            _ = win32.wni_drag(self.hwnd, p.x, p.y, p.x + dx, p.y + dy, dt, hold);
            self.markClickNow();
        } else if (std.mem.eql(u8, action, "drag_down")) {
            const dist: i32 = @intFromFloat(300.0 * self.clientScale1080());
            const mb = self.resolveMoveBack(move_back, false, false, false);
            if (self.sim.active) {
                const p = self.offsetPoint(x, y, offset);
                _ = self.simSwipe(p.x, p.y, p.x, p.y + dist, 400, 0);
                self.markClickNow();
                return;
            }
            if (!self.ensureHwnd()) return;
            const saved = if (mb) self.saveCursor() else null;
            defer self.restoreCursor(saved);
            if (self.humanizer.isEnabled()) {
                const win_w = self.clientW();
                const win_h = self.clientH();
                const sc = self.clientScale1080();
                const p = self.humanizer.sampleTargetPoint(x, y, box_w, box_h, sc, offset, win_w, win_h);
                const plan = self.humanizer.planSwipe(p.x, p.y, p.x, p.y + dist, .drag_card, 400, 0, sc, win_w, win_h);
                self.execHumanSwipePlan(&plan, 80.0 * sc);
                self.markClickNow();
                return;
            }
            const p = self.offsetPoint(x, y, offset);
            _ = win32.wni_drag(self.hwnd, p.x, p.y, p.x, p.y + dist, 400, 0);
            self.markClickNow();
        } else if (std.mem.eql(u8, action, "scroll")) {
            const dir = if (dx != 0) dx else -3;
            if (self.sim.active) return;
            if (!self.ensureHwnd()) return;
            if (self.humanizer.isEnabled()) {
                const win_w = self.clientW();
                const win_h = self.clientH();
                const sc = self.clientScale1080();
                const p = self.humanizer.sampleTargetPoint(x, y, box_w, box_h, sc, offset, win_w, win_h);
                if (win32.wni_activate_window(self.hwnd) == 0) return;
                if (!self.execMoveCursor(p.x, p.y, 64.0 * sc, false)) return;
                const sp = self.humanizer.planScroll(dir);
                for (0..sp.len) |i| {
                    if (self.isCancelled()) return;
                    _ = win32.wni_wheel_raw(self.hwnd, p.x, p.y, sp.deltas[i]);
                    if (i + 1 < sp.len and self.sleepUsCancelable(sp.gaps_us[i])) return;
                }
                self.markClickNow();
                return;
            }
            const p = self.offsetPoint(x, y, offset);
            _ = win32.wni_scroll(self.hwnd, p.x, p.y, dir * 120);
            self.markClickNow();
        } else {
            _ = self.mouseClickEx(x, y, box_w, box_h, offset, times, move_back);
        }
    }

    pub fn mouseClickPos(self: *Engine, x: i32, y: i32, offset: bool, times: i32, dx: i32, dy: i32, action: []const u8, drag_ms: i32, move_back: ?bool) void {
        self.mouseClickPosEx(x, y, 0, 0, offset, times, dx, dy, action, drag_ms, move_back);
    }

    pub fn mouseDrag(self: *Engine, x: i32, y: i32, drag_time_ms: i32, dx: i32, dy: i32, move_back: ?bool) void {
        const mb = self.resolveMoveBack(move_back, false, false, false);
        const dt = if (drag_time_ms >= 0) drag_time_ms else 100;
        const hold = @max(@as(i32, 500), @divTrunc(dt * 3, 10));
        if (self.sim.active) {
            _ = self.simSwipe(x, y, x + dx, y + dy, dt, hold);
            self.markClickNow();
            return;
        }
        if (!self.ensureHwnd()) return;
        const saved = if (mb) self.saveCursor() else null;
        defer self.restoreCursor(saved);
        if (self.humanizer.isEnabled()) {
            const sc = self.clientScale1080();
            const plan = self.humanizer.planSwipe(x, y, x + dx, y + dy, .drag_map, dt, hold, sc, self.clientW(), self.clientH());
            self.execHumanSwipePlan(&plan, 56.0 * sc);
            self.markClickNow();
            return;
        }
        self.sleepMs(200);
        _ = win32.wni_drag(self.hwnd, x, y, x + dx, y + dy, dt, hold);
        self.markClickNow();
    }

    pub fn mouseDragDown(self: *Engine, x: i32, y: i32, reverse: i32, move_back: ?bool) void {
        const mb = self.resolveMoveBack(move_back, false, false, false);
        const s = self.clientScale1080();
        const dist: i32 = @intFromFloat(@round(300.0 * s * @as(f64, @floatFromInt(reverse))));
        if (self.sim.active) {
            _ = self.simSwipe(x, y, x, y + dist, 400, 0);
            self.markClickNow();
            return;
        }
        if (!self.ensureHwnd()) return;
        const saved = if (mb) self.saveCursor() else null;
        defer self.restoreCursor(saved);
        if (self.humanizer.isEnabled()) {
            const plan = self.humanizer.planSwipe(x, y, x, y + dist, .drag_card, 400, 0, s, self.clientW(), self.clientH());
            self.execHumanSwipePlan(&plan, 80.0 * s);
            self.markClickNow();
            return;
        }
        self.sleepMs(100);
        _ = win32.wni_drag(self.hwnd, x, y, x, y + dist, 400, 0);
        self.markClickNow();
    }

    fn dragLinearSteps(self: *Engine, x0: i32, y0: i32, x1: i32, y1: i32, dur_ms: i32) void {
        if (dur_ms <= 0) {
            _ = win32.wni_move(self.hwnd, x1, y1);
            return;
        }
        const steps: i32 = @max(1, @min(40, @divTrunc(dur_ms, 20)));
        const t0 = @as(i64, @intCast(GetTickCount64()));
        var i: i32 = 1;
        while (i <= steps) : (i += 1) {
            const cx = x0 + @divTrunc((x1 - x0) * i, steps);
            const cy = y0 + @divTrunc((y1 - y0) * i, steps);
            _ = win32.wni_move(self.hwnd, cx, cy);
            const target = t0 + @divTrunc(@as(i64, dur_ms) * i, steps);
            const now = @as(i64, @intCast(GetTickCount64()));
            if (target > now) self.sleepMs(target - now);
        }
    }

    /// 1:1 port of AALC `build_windows_scroll_swipe_plan` (`scroll_swipe`).
    pub fn mouseSwipeForScroll(self: *Engine, x: i32, y: i32, duration_ms: i32, dx: i32, dy: i32, move_back: ?bool, team_scroll: bool) void {
        _ = team_scroll;
        const mb = self.resolveMoveBack(move_back, false, false, false);
        if (self.sim.active) {
            const dur = @max(1, duration_ms);
            _ = self.simSwipe(x, y, x + dx, y + dy, dur, 0);
            self.markClickNow();
            return;
        }
        if (!self.ensureHwnd()) return;
        const saved = if (mb) self.saveCursor() else null;
        defer self.restoreCursor(saved);
        const fdx: f64 = @floatFromInt(dx);
        const fdy: f64 = @floatFromInt(dy);
        const dist = @sqrt(fdx * fdx + fdy * fdy);
        if (dist <= 0.0) return;
        const dur = @max(0, duration_ms);
        if (self.humanizer.isEnabled()) {
            const sc = self.clientScale1080();
            const hold_ms: i32 = if (dist > 60.0) 140 else 0;
            const plan = self.humanizer.planSwipe(x, y, x + dx, y + dy, .scroll_list, dur, hold_ms, sc, self.clientW(), self.clientH());
            self.execHumanSwipePlan(&plan, 64.0 * sc);
            self.markClickNow();
            return;
        }
        _ = win32.wni_move(self.hwnd, x, y);
        self.sleepMs(40);
        _ = win32.wni_down(self.hwnd, x, y);
        self.sleepMs(20);
        const ex = x + dx;
        const ey = y + dy;
        const esc_dist: f64 = 30.0;
        const brake_dist: f64 = 30.0;
        if (dist <= esc_dist) {
            self.dragLinearSteps(x, y, ex, ey, dur);
        } else {
            const esc_ratio = esc_dist / dist;
            const ix = x + @as(i32, @intFromFloat(@round(fdx * esc_ratio)));
            const iy = y + @as(i32, @intFromFloat(@round(fdy * esc_ratio)));
            const esc_dur = @min(10, dur);
            self.dragLinearSteps(x, y, ix, iy, esc_dur);
            const move_dur = @max(0, dur - esc_dur);
            const rem_dx = ex - ix;
            const rem_dy = ey - iy;
            const rem_dist = @sqrt(@as(f64, @floatFromInt(rem_dx * rem_dx + rem_dy * rem_dy)));
            if (rem_dist > brake_dist) {
                const br = brake_dist / rem_dist;
                const bx = ex - @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(rem_dx)) * br)));
                const by = ey - @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(rem_dy)) * br)));
                self.dragLinearSteps(ix, iy, bx, by, move_dur);
                self.dragLinearSteps(bx, by, ex, ey, 500);
                self.sleepMs(300);
            } else {
                self.dragLinearSteps(ix, iy, ex, ey, move_dur);
            }
        }
        _ = win32.wni_up(self.hwnd, ex, ey);
        self.markClickNow();
    }

    pub fn mouseMove(self: *Engine, x: i32, y: i32) void {
        if (self.sim.active) return;
        if (!self.ensureHwnd()) return;
        if (self.humanizer.isEnabled()) {
            if (win32.wni_activate_window(self.hwnd) == 0) return;
            const sc = self.clientScale1080();
            _ = self.execMoveCursor(x, y, 64.0 * sc, false);
            _ = self.sleepUsCancelable(@intCast(self.humanizer.jitterIntervalMs(90) * 1000));
            return;
        }
        _ = win32.wni_move(self.hwnd, x, y);
        self.sleepMs(150);
    }

    pub fn mouseClickBlank(self: *Engine, times: i32, coord_opt: ?Pos, move_back: ?bool) void {
        const mb = self.resolveMoveBack(move_back, false, false, false);
        var x: i32 = 1;
        var y: i32 = 1;
        if (coord_opt) |c| {
            x = c.x;
            y = c.y;
        } else if (!self.sim.active and self.humanizer.isEnabled()) {
            const pt = self.humanizer.pickBlankPoint(self.clientW(), self.clientH(), self.clientScale1080());
            _ = self.mouseClickEx(pt.x, pt.y, 0, 0, false, times, mb);
            return;
        }
        // MuMu mouse_click_blank does not add jitter; PC inputs / SimulatorControl do.
        if (!(self.sim.active and self.sim.kind == 0)) {
            x += @intCast(randBelow(11));
            y += @intCast(randBelow(11));
        }
        _ = self.mouseClickEx(x, y, 0, 0, false, times, mb);
    }

    pub fn mouseToBlank(self: *Engine, coord_opt: ?Pos, move_back: ?bool) void {
        if (self.sim.active) return; // MuMu / SimulatorControl mouse_to_blank placeholder
        if (!self.ensureHwnd()) return;
        const mb = self.resolveMoveBack(move_back, false, false, false);
        if (coord_opt == null) {
            // Keep the cursor near the last click in Windows/child sessions instead of
            // yanking it back to the top-left corner; apply a tiny humanized jitter when enabled.
            if (!self.humanizer.isEnabled()) return;
            var cur_x: c_int = 0;
            var cur_y: c_int = 0;
            const anchor: Pos = if (win32.wni_get_cursor_client(self.hwnd, &cur_x, &cur_y) != 0)
                .{ .x = cur_x, .y = cur_y }
            else if (self.humanizer.lastCursor()) |lc|
                .{ .x = lc.x, .y = lc.y }
            else
                return;
            const pt = self.humanizer.pickLocalJitterPoint(anchor.x, anchor.y, self.clientW(), self.clientH(), self.clientScale1080());
            self.mouseMove(pt.x, pt.y);
            return;
        }
        const c = coord_opt.?;
        const x = c.x;
        const y = c.y;
        switch (self.input_type) {
            .background => {
                if (mb and win32.wni_cursor_in_window(self.hwnd) == 0) return;
                self.mouseMove(x, y);
            },
            .foreground => {
                const saved = if (mb) self.saveCursor() else null;
                defer self.restoreCursor(saved);
                self.mouseMove(x, y);
            },
            .window_move => {
                var minimized: c_int = 0;
                var active: c_int = 0;
                var ox: c_int = 0;
                var oy: c_int = 0;
                var cw: c_int = 0;
                var chh: c_int = 0;
                if (win32.wni_window_state(self.hwnd, &minimized, &active, &ox, &oy, &cw, &chh) == 0 or active == 0) return;
                if (win32.wni_cursor_in_window(self.hwnd) == 0) return;
                var cx: c_int = 0;
                var cy: c_int = 0;
                if (win32.wni_get_cursor_client(self.hwnd, &cx, &cy) != 0 and cx == x and cy == y) return;
                _ = win32.wni_set_cursor_client(self.hwnd, x, y);
            },
        }
    }

    pub fn mouseScroll(self: *Engine, direction: i32) bool {
        if (self.sim.active) return true; // simulator placeholder returns True
        if (self.input_type != .foreground) return false;
        if (!self.ensureHwnd()) return false;
        const win_w = self.clientW();
        const win_h = self.clientH();
        const cx = @divTrunc(win_w, 2);
        const cy = @divTrunc(win_h, 2);
        if (self.humanizer.isEnabled()) {
            const sc = self.clientScale1080();
            const pt = self.humanizer.sampleTargetPoint(cx, cy, @divTrunc(win_w, 4), @divTrunc(win_h, 4), sc, true, win_w, win_h);
            if (win32.wni_activate_window(self.hwnd) == 0) return true;
            if (!self.execMoveCursor(pt.x, pt.y, 120.0 * sc, false)) return true;
            const sp = self.humanizer.planScroll(direction);
            for (0..sp.len) |i| {
                if (self.isCancelled()) return true;
                _ = win32.wni_wheel_raw(self.hwnd, pt.x, pt.y, sp.deltas[i]);
                if (i + 1 < sp.len and self.sleepUsCancelable(sp.gaps_us[i])) return true;
            }
            return true;
        }
        _ = win32.wni_scroll(self.hwnd, cx, cy, direction * 120);
        return true;
    }

    /// Mouse drag connecting multiple waypoints (skill chain in battle).
    pub fn mouseDragLink(self: *Engine, pts: []const i32, drag_ms: i32, move_back: ?bool) void {
        if (pts.len < 4) return;
        const mb = self.resolveMoveBack(move_back, false, false, false);
        if (self.sim.active) {
            const dev = self.simDevice() orelse return;
            const dt = if (drag_ms > 0) drag_ms else 100;
            if (self.sim.kind != 0) {
                var i: usize = 2;
                while (i + 1 < pts.len) : (i += 2) {
                    const a = self.simNorm(pts[i - 2], pts[i - 1]);
                    const b = self.simNorm(pts[i], pts[i + 1]);
                    dev.swipe(a.x, a.y, b.x, b.y, @max(1, dt)) catch return;
                }
                self.markClickNow();
                return;
            }
            const p0 = self.simNorm(pts[0], pts[1]);
            _ = dev.touchDown(p0.x, p0.y) catch return;
            defer {
                _ = dev.touchUp() catch {};
            }
            var i: usize = 2;
            while (i + 1 < pts.len) : (i += 2) {
                const n = self.simNorm(pts[i], pts[i + 1]);
                _ = dev.touchMove(n.x, n.y) catch {};
                self.sleepMs(@max(10, @divTrunc(dt, 4)));
            }
            self.sleepMs(120);
            self.markClickNow();
            return;
        }
        if (!self.ensureHwnd()) return;
        const saved = if (mb) self.saveCursor() else null;
        defer self.restoreCursor(saved);
        if (self.humanizer.isEnabled()) {
            const sc = self.clientScale1080();
            const plan = self.humanizer.planDragLink(pts, sc, self.clientW(), self.clientH());
            self.execHumanSwipePlan(&plan, 48.0 * sc);
            self.markClickNow();
            return;
        }
        self.sleepMs(200);
        _ = win32.wni_down(self.hwnd, pts[0], pts[1]);
        var i: usize = 2;
        while (i + 1 < pts.len) : (i += 2) {
            const x0 = pts[i - 2];
            const y0 = pts[i - 1];
            const x1 = pts[i];
            const y1 = pts[i + 1];
            for (1..6) |k| {
                const cx = x0 + @divTrunc((x1 - x0) * @as(i32, @intCast(k)), 5);
                const cy = y0 + @divTrunc((y1 - y0) * @as(i32, @intCast(k)), 5);
                _ = win32.wni_move(self.hwnd, cx, cy);
                self.sleepMs(30);
            }
        }
        self.sleepMs(120);
        _ = win32.wni_up(self.hwnd, pts[pts.len - 2], pts[pts.len - 1]);
        self.markClickNow();
    }

    /// Exact port of AALC `utils/utils:find_skill3`.
    /// Note: `mirror_const.sins` is BGR and `self.bgra` is BGRA (`[0]=B, [1]=G, [2]=R`).
    pub fn findSkill3Centers(self: *Engine, box: [4]i32, b0: i32, g0: i32, r0: i32, threshold: i32, min_pixels: i32, out: []i32) usize {
        if (!self.has_frame or self.bgra.len == 0 or out.len < 2) return 0;
        const x1 = @max(0, @min(self.w - 1, box[0]));
        const y1 = @max(0, @min(self.h - 1, box[1]));
        const x2 = @max(x1 + 1, @min(self.w, box[2]));
        const y2 = @max(y1 + 1, @min(self.h, box[3]));
        const cw: usize = @intCast(x2 - x1);
        const chh: usize = @intCast(y2 - y1);
        const n = cw * chh;
        const fw: usize = @intCast(self.w);

        var hist: [3][256]u32 = .{ @splat(0), @splat(0), @splat(0) };
        for (0..chh) |y| {
            const row = self.bgra[((@as(usize, @intCast(y1)) + y) * fw + @as(usize, @intCast(x1))) * 4 ..];
            for (0..cw) |x| {
                const o = x * 4;
                hist[0][row[o]] += 1;
                hist[1][row[o + 1]] += 1;
                hist[2][row[o + 2]] += 1;
            }
        }
        const half = n / 2;
        var med: [3]i32 = .{ 0, 0, 0 };
        for (0..3) |c| {
            var acc: usize = 0;
            for (0..256) |v| {
                acc += hist[c][v];
                if (acc > half) {
                    med[c] = @intCast(v);
                    break;
                }
            }
        }
        const known = [3]i32{ b0, g0, r0 };
        var lo: [3]u8 = undefined;
        var hi: [3]u8 = undefined;
        for (0..3) |c| {
            const blended = @as(i32, @intFromFloat(@as(f64, @floatFromInt(med[c])) * 0.45 + @as(f64, @floatFromInt(known[c])) * 0.55));
            lo[c] = @intCast(std.math.clamp(blended - threshold, 0, 255));
            hi[c] = @intCast(std.math.clamp(blended + threshold, 0, 255));
        }

        const mask = self.allocator.alloc(u8, n) catch return 0;
        defer self.allocator.free(mask);
        const tmp = self.allocator.alloc(u8, n) catch return 0;
        defer self.allocator.free(tmp);

        for (0..chh) |y| {
            const row = self.bgra[((@as(usize, @intCast(y1)) + y) * fw + @as(usize, @intCast(x1))) * 4 ..];
            for (0..cw) |x| {
                const o = x * 4;
                const vb = row[o];
                const vg = row[o + 1];
                const vr = row[o + 2];
                mask[y * cw + x] = if (vb >= lo[0] and vb <= hi[0] and vg >= lo[1] and vg <= hi[1] and vr >= lo[2] and vr <= hi[2]) 255 else 0;
            }
        }

        // 1x 3x3 erode
        for (0..chh) |y| {
            for (0..cw) |x| {
                var all_on = true;
                var dy: isize = -1;
                while (dy <= 1 and all_on) : (dy += 1) {
                    const ny = @as(isize, @intCast(y)) + dy;
                    if (ny < 0 or ny >= @as(isize, @intCast(chh))) {
                        all_on = false;
                        break;
                    }
                    var dx: isize = -1;
                    while (dx <= 1) : (dx += 1) {
                        const nx = @as(isize, @intCast(x)) + dx;
                        if (nx < 0 or nx >= @as(isize, @intCast(cw)) or mask[@as(usize, @intCast(ny)) * cw + @as(usize, @intCast(nx))] == 0) {
                            all_on = false;
                            break;
                        }
                    }
                }
                tmp[y * cw + x] = if (all_on) 255 else 0;
            }
        }
        @memcpy(mask, tmp);

        // 3x 3x3 dilate
        for (0..3) |_| {
            for (0..chh) |y| {
                for (0..cw) |x| {
                    var any_on = false;
                    var dy: isize = -1;
                    while (dy <= 1 and !any_on) : (dy += 1) {
                        const ny = @as(isize, @intCast(y)) + dy;
                        if (ny < 0 or ny >= @as(isize, @intCast(chh))) continue;
                        var dx: isize = -1;
                        while (dx <= 1) : (dx += 1) {
                            const nx = @as(isize, @intCast(x)) + dx;
                            if (nx >= 0 and nx < @as(isize, @intCast(cw)) and mask[@as(usize, @intCast(ny)) * cw + @as(usize, @intCast(nx))] != 0) {
                                any_on = true;
                                break;
                            }
                        }
                    }
                    tmp[y * cw + x] = if (any_on) 255 else 0;
                }
            }
            @memcpy(mask, tmp);
        }

        // 8-connected components
        const seen = tmp;
        @memset(seen, 0);
        var queue: std.ArrayList(usize) = .empty;
        defer queue.deinit(self.allocator);
        const PtF = struct { x: f64, y: f64 };
        var clusters: std.ArrayList(PtF) = .empty;
        defer clusters.deinit(self.allocator);

        for (0..n) |i| {
            if (mask[i] == 0 or seen[i] != 0) continue;
            seen[i] = 1;
            queue.clearRetainingCapacity();
            queue.append(self.allocator, i) catch continue;
            var qi: usize = 0;
            var area: i32 = 0;
            var sx: f64 = 0;
            var sy: f64 = 0;
            while (qi < queue.items.len) : (qi += 1) {
                const cur = queue.items[qi];
                const cy = cur / cw;
                const cx = cur % cw;
                area += 1;
                sx += @floatFromInt(cx);
                sy += @floatFromInt(cy);
                var dy: isize = -1;
                while (dy <= 1) : (dy += 1) {
                    const ny = @as(isize, @intCast(cy)) + dy;
                    if (ny < 0 or ny >= @as(isize, @intCast(chh))) continue;
                    var dx: isize = -1;
                    while (dx <= 1) : (dx += 1) {
                        if (dx == 0 and dy == 0) continue;
                        const nx = @as(isize, @intCast(cx)) + dx;
                        if (nx < 0 or nx >= @as(isize, @intCast(cw))) continue;
                        const ni = @as(usize, @intCast(ny)) * cw + @as(usize, @intCast(nx));
                        if (mask[ni] != 0 and seen[ni] == 0) {
                            seen[ni] = 1;
                            queue.append(self.allocator, ni) catch {};
                        }
                    }
                }
            }
            if (area >= min_pixels) {
                const mcx = sx / @as(f64, @floatFromInt(area));
                const mcy = sy / @as(f64, @floatFromInt(area));
                const rx_lo: usize = @intCast(@max(0, @as(i32, @intFromFloat(@round(@max(0.0, mcx - 33.0))))));
                const rx_hi: usize = @intCast(@min(@as(i32, @intCast(cw)), @as(i32, @intFromFloat(@round(@min(@as(f64, @floatFromInt(cw)), mcx + 33.0))))));
                const ry_hi: usize = @min(chh, 13);
                var top_cnt: i32 = 0;
                for (0..ry_hi) |ry| {
                    const ro = ry * cw;
                    for (rx_lo..rx_hi) |rx| {
                        if (mask[ro + rx] != 0) top_cnt += 1;
                    }
                }
                if (top_cnt >= 26) {
                    clusters.append(self.allocator, .{ .x = mcx, .y = mcy }) catch {};
                }
            }
        }

        // Merge neighboring clusters (<= 67px).
        var count: usize = 0;
        const max_out = out.len / 2;
        while (clusters.items.len > 0 and count < max_out) {
            const cur = clusters.pop().?;
            var gx: f64 = cur.x;
            var gy: f64 = cur.y;
            var gn: f64 = 1.0;
            var j: usize = 0;
            while (j < clusters.items.len) {
                const d = @sqrt((cur.x - clusters.items[j].x) * (cur.x - clusters.items[j].x) + (cur.y - clusters.items[j].y) * (cur.y - clusters.items[j].y));
                if (d <= 67.0) {
                    gx += clusters.items[j].x;
                    gy += clusters.items[j].y;
                    gn += 1.0;
                    _ = clusters.swapRemove(j);
                } else {
                    j += 1;
                }
            }
            out[count * 2] = @intFromFloat(@round(gx / gn));
            out[count * 2 + 1] = @intFromFloat(@round(gy / gn));
            count += 1;
        }
        return count;
    }

    pub fn saveFullFrame(self: *Engine, path_utf8: []const u8) bool {
        if (!self.has_frame) return false;
        const w: usize = @intCast(self.w);
        const h: usize = @intCast(self.h);
        if (std.ascii.endsWithIgnoreCase(path_utf8, ".png")) {
            // Write a real PNG (stb_image_write) from native BGRA.
            const rgb = self.allocator.alloc(u8, w * h * 3) catch return false;
            defer self.allocator.free(rgb);
            for (0..w * h) |i| {
                rgb[i * 3] = self.bgra[i * 4 + 2];
                rgb[i * 3 + 1] = self.bgra[i * 4 + 1];
                rgb[i * 3 + 2] = self.bgra[i * 4];
            }
            var sink = stb_mod.WriteSink{ .allocator = self.allocator };
            defer sink.deinit();
            if (self.stb.write_png_to_func(stb_mod.writeCallback, &sink, @intCast(w), @intCast(h), 3, rgb.ptr, @intCast(w * 3)) == 0 or sink.failed) return false;
            const f = std.Io.Dir.cwd().createFile(self.io, path_utf8, .{}) catch return false;
            defer f.close(self.io);
            f.writeStreamingAll(self.io, sink.buf.items) catch return false;
            return true;
        }
        // Write uncompressed 24-bit BMP directly from native BGRA (already BGR order).
        const row_size = ((w * 3 + 3) / 4) * 4;
        const file_size: u32 = @intCast(54 + row_size * h);
        var hdr: [54]u8 = @splat(0);
        hdr[0] = 'B';
        hdr[1] = 'M';
        std.mem.writeInt(u32, hdr[2..6], file_size, .little);
        std.mem.writeInt(u32, hdr[10..14], 54, .little);
        std.mem.writeInt(u32, hdr[14..18], 40, .little);
        std.mem.writeInt(i32, hdr[18..22], @intCast(w), .little);
        std.mem.writeInt(i32, hdr[22..26], @intCast(h), .little);
        std.mem.writeInt(u16, hdr[26..28], 1, .little);
        std.mem.writeInt(u16, hdr[28..30], 24, .little);
        const f = std.Io.Dir.cwd().createFile(self.io, path_utf8, .{}) catch return false;
        defer f.close(self.io);
        f.writeStreamingAll(self.io, &hdr) catch return false;
        const row = self.allocator.alloc(u8, row_size) catch return false;
        defer self.allocator.free(row);
        @memset(row, 0);
        var y: usize = h;
        while (y > 0) {
            y -= 1;
            for (0..w) |x| {
                const s = (y * w + x) * 4;
                row[x * 3] = self.bgra[s];
                row[x * 3 + 1] = self.bgra[s + 1];
                row[x * 3 + 2] = self.bgra[s + 2];
            }
            f.writeStreamingAll(self.io, row) catch return false;
        }
        return true;
    }

    pub fn keyPress(self: *Engine, key_name: []const u8) bool {
        if (self.sim.active) {
            const dev = self.simDevice() orelse return false;
            const code = androidKeyFromName(key_name) orelse return false;
            dev.key(code) catch return false;
            return true;
        }
        if (!self.ensureHwnd()) return false;
        const vk = vkFromName(key_name) orelse return false;
        if (self.humanizer.isEnabled()) {
            const hold_ms: c_int = @intCast(@max(@as(u32, 20), self.humanizer.planKeyHoldUs() / 1000));
            const ok = win32.wni_key_press(self.hwnd, vk, hold_ms) != 0;
            _ = self.sleepUsCancelable(self.humanizer.planKeyPostUs());
            return ok;
        }
        const ok = win32.wni_key_press(self.hwnd, vk, 35) != 0;
        self.sleepMs(80);
        return ok;
    }

    pub fn inputText(self: *Engine, text: []const u8) void {
        if (self.sim.active) {
            if (self.simDevice()) |dev| {
                dev.text(text) catch {};
            }
            return;
        }
        if (!self.ensureHwnd()) return;
        const z = self.allocator.dupeSentinel(u8, text, 0) catch return;
        defer self.allocator.free(z);
        _ = win32.wni_text(self.hwnd, z.ptr);
    }

    pub fn pasteText(self: *Engine, text: []const u8) bool {
        if (self.sim.active) {
            if (self.simDevice()) |dev| {
                dev.text(text) catch return false;
                return true;
            }
            return false;
        }
        if (!self.ensureHwnd()) return false;
        const z = self.allocator.dupeSentinel(u8, text, 0) catch return false;
        defer self.allocator.free(z);
        return win32.wni_paste_text(self.hwnd, z.ptr) != 0;
    }

    pub fn countBattleLivePortraits(self: *Engine, max_count: u8) battle_roster.Result {
        if (!self.has_frame or self.bgra.len == 0) {
            return .{ .reason = "no_frame", .width = self.w, .height = self.h };
        }
        return battle_roster.detectLivePortraits(self.allocator, self.bgra, self.w, self.h, max_count) catch .{
            .reason = "alloc_failed",
            .width = self.w,
            .height = self.h,
        };
    }

    pub fn classifyBattleSlots(self: *Engine, centers: []const f32, center_y: f32, max_count: u8) battle_roster.SlotResult {
        if (!self.has_frame or self.bgra.len == 0) {
            return .{ .reason = "no_frame", .width = self.w, .height = self.h };
        }
        return battle_roster.classifySlots(self.bgra, self.w, self.h, centers, center_y, max_count);
    }

    pub fn ensureGiftsPack(self: *Engine) ?*const automation.gifts.LoadedPack {
        if (self.gifts_pack) |*gp| return gp;
        if (self.gifts_pack_tried) return null;
        self.gifts_pack_tried = true;
        const pp = automation.gifts.resolvePackPath(self.allocator, self.image_root) catch return null;
        const gp = automation.gifts.LoadedPack.openFile(self.allocator, self.io, pp) catch {
            self.allocator.free(pp);
            return null;
        };
        self.gifts_pack_path = pp;
        self.gifts_pack = gp;
        return &self.gifts_pack.?;
    }

    pub fn matchGift(
        self: *Engine,
        alloc: std.mem.Allocator,
        opts: automation.gifts.MatchOptions,
        out_hits: []automation.gifts.MatchHit,
    ) usize {
        if (!self.has_frame or self.bgra.len == 0 or self.w <= 0 or self.h <= 0) return 0;
        const gp = self.ensureGiftsPack() orelse return 0;
        return gp.matchRegion(alloc, self.bgra, self.w, self.h, true, opts, out_hits) catch 0;
    }

    pub fn ensurePortraitsPack(self: *Engine) ?*const automation.gifts.LoadedPack {
        if (self.portraits_pack) |*pp| return pp;
        if (self.portraits_pack_tried) return null;
        self.portraits_pack_tried = true;
        const pp = (if (std.fs.path.dirname(self.image_root)) |parent|
            std.fs.path.join(self.allocator, &.{ parent, "limbus_portraits.bin" })
        else
            self.allocator.dupe(u8, "limbus_portraits.bin")) catch return null;
        const loaded = automation.gifts.LoadedPack.openFile(self.allocator, self.io, pp) catch {
            self.allocator.free(pp);
            return null;
        };
        self.portraits_pack_path = pp;
        self.portraits_pack = loaded;
        return &self.portraits_pack.?;
    }

    pub fn matchPortrait(
        self: *Engine,
        alloc: std.mem.Allocator,
        opts: automation.gifts.MatchOptions,
        out_hits: []automation.gifts.MatchHit,
    ) usize {
        if (!self.has_frame or self.bgra.len == 0 or self.w <= 0 or self.h <= 0) return 0;
        const pp = self.ensurePortraitsPack() orelse return 0;
        return pp.matchRegion(alloc, self.bgra, self.w, self.h, true, opts, out_hits) catch 0;
    }

    pub fn saveFrameCrop(self: *Engine, path_utf8: []const u8, crop_opt: ?[4]i32) bool {
        if (!self.has_frame or self.bgra.len == 0 or self.w <= 0 or self.h <= 0) return false;
        const c = crop_opt orelse [4]i32{ 0, 0, self.w, self.h };
        const x1: usize = @intCast(std.math.clamp(c[0], 0, self.w));
        const y1: usize = @intCast(std.math.clamp(c[1], 0, self.h));
        const x2: usize = @intCast(std.math.clamp(c[2], @as(i32, @intCast(x1)), self.w));
        const y2: usize = @intCast(std.math.clamp(c[3], @as(i32, @intCast(y1)), self.h));
        const cw = x2 - x1;
        const ch = y2 - y1;
        if (cw == 0 or ch == 0) return false;
        const fw: usize = @intCast(self.w);
        const rgb = self.allocator.alloc(u8, cw * ch * 3) catch return false;
        defer self.allocator.free(rgb);
        for (0..ch) |ry| {
            const sy = y1 + ry;
            for (0..cw) |rx| {
                const s = (sy * fw + (x1 + rx)) * 4;
                const d = (ry * cw + rx) * 3;
                rgb[d] = self.bgra[s + 2];
                rgb[d + 1] = self.bgra[s + 1];
                rgb[d + 2] = self.bgra[s];
            }
        }
        var sink = stb_mod.WriteSink{ .allocator = self.allocator };
        defer sink.deinit();
        if (self.stb.write_png_to_func(stb_mod.writeCallback, &sink, @intCast(cw), @intCast(ch), 3, rgb.ptr, @intCast(cw * 3)) == 0 or sink.failed) return false;
        const f = std.Io.Dir.cwd().createFile(self.io, path_utf8, .{}) catch return false;
        defer f.close(self.io);
        f.writeStreamingAll(self.io, sink.buf.items) catch return false;
        return true;
    }

    pub fn launch(self: *Engine, path_or_url: []const u8) bool {
        const z = self.allocator.dupeSentinel(u8, path_or_url, 0) catch return false;
        defer self.allocator.free(z);
        return win32.wni_launch(z.ptr) != 0;
    }

    pub fn killGame(self: *Engine) void {
        // Stop the WGC session while the window is still alive. Letting the
        // capture thread observe the HWND being destroyed can crash inside
        // nlc_wgc.dll's frame callback.
        win32.nlc_wgc_shutdown();
        self.hwnd = null;
        self.last_wgc_seq = 0;
        self.has_frame = false;
        _ = win32.wni_kill_process(self.exe_name.ptr);
        self.sleepMs(2000);
        var waited_ms: i64 = 0;
        while (waited_ms < 30_000 and win32.nlc_process_running(self.exe_name.ptr) != 0) {
            self.sleepMs(500);
            waited_ms += 500;
        }
    }
};

fn isRawTemplatesEnv(allocator: std.mem.Allocator) bool {
    const v = automation.env.getAlloc(allocator, "LIMBUS_TEMPLATES_RAW") orelse return false;
    defer allocator.free(v);
    return !std.mem.eql(u8, v, "0") and !std.mem.eql(u8, v, "false");
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return false;
    if (needle.len > haystack.len) return false;
    const n = haystack.len - needle.len + 1;
    for (0..n) |i| {
        var ok = true;
        for (needle, 0..) |c, j| {
            if (std.ascii.toLower(haystack[i + j]) != std.ascii.toLower(c)) {
                ok = false;
                break;
            }
        }
        if (ok) return true;
    }
    return false;
}

fn containsIgnoreSpace(haystack: []const u8, needle: []const u8) bool {
    var buf1: [2048]u8 = undefined;
    var buf2: [512]u8 = undefined;
    var n1: usize = 0;
    for (haystack) |c| {
        if (c == ' ' or c == '\t') continue;
        if (n1 < buf1.len) {
            buf1[n1] = std.ascii.toLower(c);
            n1 += 1;
        }
    }
    var n2: usize = 0;
    for (needle) |c| {
        if (c == ' ' or c == '\t') continue;
        if (n2 < buf2.len) {
            buf2[n2] = std.ascii.toLower(c);
            n2 += 1;
        }
    }
    if (n2 == 0 or n2 > n1) return false;
    return std.mem.indexOf(u8, buf1[0..n1], buf2[0..n2]) != null;
}

pub fn vkFromName(name: []const u8) ?i32 {
    if (name.len == 1) {
        const c = std.ascii.toUpper(name[0]);
        if (c >= 'A' and c <= 'Z') return c;
        if (c >= '0' and c <= '9') return c;
    }
    const map = .{
        .{ "enter", 0x0D },       .{ "esc", 0x1B },          .{ "escape", 0x1B },
        .{ "space", 0x20 },       .{ "tab", 0x09 },          .{ "shift", 0x10 },
        .{ "ctrl", 0x11 },        .{ "control", 0x11 },      .{ "alt", 0x12 },
        .{ "up", 0x26 },          .{ "down", 0x28 },         .{ "left", 0x25 },
        .{ "right", 0x27 },       .{ "backspace", 0x08 },    .{ "delete", 0x2E },
        .{ "p", 0x50 },
    };
    inline for (map) |kv| {
        if (std.ascii.eqlIgnoreCase(name, kv[0])) return kv[1];
    }
    return null;
}

pub fn androidKeyFromName(name: []const u8) ?i32 {
    if (name.len == 1) {
        const c = std.ascii.toLower(name[0]);
        if (c >= 'a' and c <= 'z') return 29 + @as(i32, c - 'a');
        if (c >= '0' and c <= '9') return 7 + @as(i32, c - '0');
    }
    const map = .{
        .{ "enter", 66 },     .{ "esc", 111 },      .{ "escape", 111 },
        .{ "up", 19 },        .{ "down", 20 },      .{ "left", 21 },
        .{ "right", 22 },     .{ "space", 62 },     .{ "tab", 61 },
        .{ "shift", 59 },     .{ "ctrl", 113 },     .{ "control", 113 },
        .{ "alt", 57 },
    };
    inline for (map) |kv| {
        if (std.ascii.eqlIgnoreCase(name, kv[0])) return kv[1];
    }
    return null;
}
