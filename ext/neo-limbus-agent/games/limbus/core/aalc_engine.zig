//! AALC-compatible template/OCR/color matching and input engine for Limbus Company.
//!
//! Implements the matching semantics of KIYI671/AhabAssistantLimbusCompany
//! (`module/automation/automation.py`, `utils/image_utils.py`, `utils/path_manager.py`):
//! - Template canvas is 2560x1440; gray-scaled by client_height/1440.
//! - `*_assets.png` templates carry their screen location as a black-canvas bbox:
//!   non-zero bbox is cropped and searched with +/-30px (`clam`) or +/-100px (`normal`)
//!   margin, or full screen (`aggressive`).
//! - Similarity is cv2.TM_CCOEFF_NORMED (higher is better; default threshold 0.8).
//! - Active path priority follows theme (`dark`/`default`) and language (`zh_cn`/`en`/`share`)
//!   with AALC's theme/language auto-detection and elimination.

const std = @import("std");
extern fn GetTickCount64() callconv(.winapi) u64;
const automation = @import("neo_automation");
const vision = automation.vision;
const stb_mod = automation.stb;
const ocr_mod = automation.ocr;
const ort_mod = automation.ort;

extern fn LoadLibraryExW(lpLibFileName: [*:0]const u16, hFile: ?*anyopaque, dwFlags: u32) ?*anyopaque;
extern fn GetModuleHandleW(lpModuleName: [*:0]const u16) ?*anyopaque;
extern fn GetProcAddress(hModule: *anyopaque, lpProcName: [*:0]const u8) usize;
extern fn wni_find_game_window(exe_utf8: [*:0]const u8, hwnd_out: *?*anyopaque) c_int;
extern fn wni_client_size(hwnd: ?*anyopaque, w_out: *c_int, h_out: *c_int) c_int;
extern fn wni_capture_client_rgba(hwnd: ?*anyopaque, dst_rgba: [*]u8, w_out: *c_int, h_out: *c_int) c_int;
extern fn wni_tap(hwnd: ?*anyopaque, x: c_int, y: c_int, times: c_int) c_int;
extern fn wni_down(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
extern fn wni_move(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
extern fn wni_up(hwnd: ?*anyopaque, x: c_int, y: c_int) c_int;
extern fn wni_drag(hwnd: ?*anyopaque, x0: c_int, y0: c_int, x1: c_int, y1: c_int, duration_ms: c_int, hold_ms: c_int) c_int;
extern fn wni_scroll(hwnd: ?*anyopaque, x: c_int, y: c_int, delta: c_int) c_int;
extern fn wni_key_press(hwnd: ?*anyopaque, vk: c_int, hold_ms: c_int) c_int;
extern fn wni_text(hwnd: ?*anyopaque, s: [*:0]const u8) c_int;
extern fn wni_launch(path_or_url: [*:0]const u8) c_int;
extern fn wni_kill_process(exe_name: [*:0]const u8) c_int;
extern fn wni_set_input_mode(bg_mode: c_int) c_int;
extern fn nlc_sleep_ms(ms: u32) void;

const FnCcMatch = *const fn ([*]const u8, c_int, c_int, [*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, c_int, *f64, *c_int, *c_int) callconv(.c) c_int;
const FnCcMatchAll = *const fn ([*]const u8, c_int, c_int, [*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, f64, f64, c_int, [*]f64, [*]c_int, [*]c_int, *c_int) callconv(.c) c_int;
const FnRedRegions = *const fn ([*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_int, c_int, f64, f64, c_int, c_int, c_int, [*]f64, [*]f64, [*]f64, *c_int) callconv(.c) c_int;
const FnGrayBBox = *const fn ([*]const u8, c_int, c_int, [*]u8, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int;
const FnResizeGray = *const fn ([*]const u8, c_int, c_int, [*]u8, c_int, c_int) callconv(.c) c_int;
const FnSetThreads = *const fn (c_int) callconv(.c) c_int;

const ExtraCv = struct {
    cc_match: FnCcMatch,
    cc_all: FnCcMatchAll,
    red_regions: FnRedRegions,
    gray_bbox: FnGrayBBox,
    resize_gray: FnResizeGray,
};

const Theme = enum { dark, default };
const Lang = enum { zh_cn, en };

const CachedTmpl = struct {
    rgba: []u8, // scaled template RGBA (compact region for _assets, full gray otherwise)
    gray: []u8, // compact gray
    tw: i32,
    th: i32,
    bbox: ?[4]i32 = null, // scaled full-canvas non-black bbox (x1,y1,x2,y2) for single-target search ROI
    path_kind: u8 = 0, // bit0: dark, bit1: zh_cn (else en), bit2: share
};

pub const Pos = struct { x: i32, y: i32 };

pub const Engine = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    exe_name: [:0]const u8 = "LimbusCompany.exe",
    image_root: []u8,
    ocr_dir: []u8,
    stb: *const stb_mod.Api,
    cv: ExtraCv,
    ocr: ?*ort_mod.OrtOcr = null,
    ocr_disabled: bool = false,

    hwnd: ?*anyopaque = null,
    rgba: []u8 = &.{},
    gray: []u8 = &.{},
    w: i32 = 0,
    h: i32 = 0,
    has_frame: bool = false,
    offline_frame: bool = false,
    frame_seq: u64 = 0,
    frame_ms: i64 = 0,

    // PathManager state
    is_dark_elim: bool = false,
    is_zh_cn_elim: bool = false,
    theme: ?Theme = null,
    lang: ?Lang = null,

    model: []u8,
    mutex: std.Io.Mutex = .init,
    last_click_ms: i64 = 0,
    click_interval_ms: i64 = 500,
    mouse_down_duration: u32 = 0,
    rand_state: u64 = 0x123456789abcdef0,
    templates: std.StringHashMap(CachedTmpl),

    pub fn init(allocator: std.mem.Allocator, io: std.Io, image_root: []const u8, ocr_dir: []const u8) !*Engine {
        const stb = stb_mod.get(allocator) orelse return error.StbUnavailable;
        // Ensure framework opencv_shim is loaded (also sets OpenCV threads = 1).
        _ = automation.opencv_shim.load(io, allocator, null) catch return error.OpenCvUnavailable;
        const shim_name16 = try std.unicode.utf8ToUtf16LeAllocZ(allocator, "automation_opencv_shim.dll");
        defer allocator.free(shim_name16);
        var lib = GetModuleHandleW(shim_name16.ptr);
        if (lib == null) {
            const p16 = try std.unicode.utf8ToUtf16LeAllocZ(allocator, "automation_opencv_shim.dll");
            defer allocator.free(p16);
            lib = LoadLibraryExW(p16.ptr, null, 0);
        }
        const hm = lib orelse return error.OpenCvUnavailable;
        const f_cc = GetProcAddress(hm, "ocv_ccoeff_match");
        const f_cc_all = GetProcAddress(hm, "ocv_ccoeff_match_all");
        const f_red = GetProcAddress(hm, "ocv_red_dot_regions");
        const f_gb = GetProcAddress(hm, "ocv_rgba_to_gray_bbox");
        const f_rg = GetProcAddress(hm, "ocv_resize_gray");
        if (f_cc == 0 or f_cc_all == 0 or f_red == 0 or f_gb == 0 or f_rg == 0) return error.OpenCvExtrasMissing;

        const self = try allocator.create(Engine);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .image_root = try allocator.dupe(u8, image_root),
            .ocr_dir = try allocator.dupe(u8, ocr_dir),
            .stb = stb,
            .cv = .{
                .cc_match = @ptrFromInt(f_cc),
                .cc_all = @ptrFromInt(f_cc_all),
                .red_regions = @ptrFromInt(f_red),
                .gray_bbox = @ptrFromInt(f_gb),
                .resize_gray = @ptrFromInt(f_rg),
            },
            .templates = std.StringHashMap(CachedTmpl).init(allocator),
            .model = try allocator.dupe(u8, "clam"),
        };
        return self;
    }

    pub fn deinit(self: *Engine) void {
        var it = self.templates.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.rgba);
            self.allocator.free(entry.value_ptr.gray);
        }
        self.templates.deinit();
        self.allocator.free(self.image_root);
        self.allocator.free(self.ocr_dir);
        if (self.rgba.len > 0) self.allocator.free(self.rgba);
        if (self.gray.len > 0) self.allocator.free(self.gray);
        if (self.ocr) |o| o.deinit();
        self.allocator.free(self.model);
        self.allocator.destroy(self);
    }

    pub fn setModel(self: *Engine, m: []const u8) void {
        const copy = self.allocator.dupe(u8, m) catch return;
        self.allocator.free(self.model);
        self.model = copy;
    }

    pub fn releaseAllRefs(self: *Engine) void {
        _ = self;
        // Per-task hooks (nothing cached with borrowed pointers currently).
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

    pub fn setInputMode(self: *Engine, bg: bool) void {
        _ = self;
        _ = wni_set_input_mode(if (bg) 1 else 0);
    }

    pub fn resetPaths(self: *Engine) void {
        self.is_dark_elim = false;
        self.is_zh_cn_elim = false;
        self.theme = null;
        self.lang = null;
    }

    pub fn takeScreenshot(self: *Engine) bool {
        if (self.offline_frame and self.has_frame) return true;
        var h: ?*anyopaque = null;
        if (wni_find_game_window(self.exe_name.ptr, &h) == 0) {
            self.has_frame = false;
            return false;
        }
        self.hwnd = h;
        var w: c_int = 0;
        var hh: c_int = 0;
        if (wni_client_size(h, &w, &hh) == 0 or w <= 0 or hh <= 0) return false;
        const wu: usize = @intCast(w);
        const hu: usize = @intCast(hh);
        const need_rgba = wu * hu * 4;
        const need_gray = wu * hu;
        if (self.rgba.len != need_rgba) {
            if (self.rgba.len > 0) self.allocator.free(self.rgba);
            self.rgba = self.allocator.alloc(u8, need_rgba) catch return false;
        }
        if (self.gray.len != need_gray) {
            if (self.gray.len > 0) self.allocator.free(self.gray);
            self.gray = self.allocator.alloc(u8, need_gray) catch return false;
        }
        var out_w: c_int = w;
        var out_h: c_int = hh;
        if (wni_capture_client_rgba(h, self.rgba.ptr, &out_w, &out_h) == 0) return false;
        if (out_w != w or out_h != hh) {
            const r2 = self.allocator.alloc(u8, @intCast(out_w * out_h * 4)) catch return false;
            const g2 = self.allocator.alloc(u8, @intCast(out_w * out_h)) catch {
                self.allocator.free(r2);
                return false;
            };
            self.allocator.free(self.rgba);
            self.allocator.free(self.gray);
            self.rgba = r2;
            self.gray = g2;
            w = out_w;
            hh = out_h;
        }
        // Gray conversion via shim helper (discard bbox).
        var bx1: c_int = 0;
        var by1: c_int = 0;
        var bx2: c_int = 0;
        var by2: c_int = 0;
        _ = self.cv.gray_bbox(self.rgba.ptr, w, hh, self.gray.ptr, &bx1, &by1, &bx2, &by2);
        self.w = w;
        self.h = hh;
        self.has_frame = true;
        self.frame_seq += 1;
        self.frame_ms = @as(i64, @intCast(GetTickCount64()));
        return true;
    }

    /// Offline/testing helper: load an image file from disk as the current frame.
    pub fn loadFrameFile(self: *Engine, path_utf8: []const u8) bool {
        const path_w = std.unicode.utf8ToUtf16LeAllocZ(self.allocator, path_utf8) catch return false;
        defer self.allocator.free(path_w);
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
        const wu: usize = @intCast(iw);
        const hu: usize = @intCast(ih);
        const rgba = self.allocator.alloc(u8, wu * hu * 4) catch return false;
        const gray = self.allocator.alloc(u8, wu * hu) catch {
            self.allocator.free(rgba);
            return false;
        };
        @memcpy(rgba, ptr[0 .. wu * hu * 4]);
        if (self.rgba.len > 0) self.allocator.free(self.rgba);
        if (self.gray.len > 0) self.allocator.free(self.gray);
        self.rgba = rgba;
        self.gray = gray;
        self.w = iw;
        self.h = ih;
        self.hwnd = null;
        var bx1: c_int = 0;
        var by1: c_int = 0;
        var bx2: c_int = 0;
        var by2: c_int = 0;
        _ = self.cv.gray_bbox(self.rgba.ptr, iw, ih, self.gray.ptr, &bx1, &by1, &bx2, &by2);
        self.has_frame = true;
        self.offline_frame = true;
        self.frame_seq += 1;
        self.frame_ms = @as(i64, @intCast(GetTickCount64()));
        return true;
    }

    pub fn setGrayRegionBlackout(self: *Engine, x1: i32, y1: i32, x2: i32, y2: i32) void {
        _ = self;
        _ = x1;
        _ = y1;
        _ = x2;
        _ = y2;
    }

    fn randInt(self: *Engine, lo: i32, hi: i32) i32 {
        if (hi <= lo) return lo;
        self.rand_state ^= self.rand_state << 13;
        self.rand_state ^= self.rand_state >> 7;
        self.rand_state ^= self.rand_state << 17;
        const span: u64 = @intCast(hi - lo + 1);
        return lo + @as(i32, @intCast(self.rand_state % span));
    }

    fn scale(self: *Engine) f64 {
        return @as(f64, @floatFromInt(self.h)) / 1440.0;
    }

    fn sleepMs(self: *Engine, ms: i64) void {
        _ = self;
        if (ms <= 0) return;
        nlc_sleep_ms(@intCast(@min(ms, 600_000)));
    }

    // ---------------- Template loading & AALC path selection ----------------

    fn pathKindFromRel(self: *Engine, rel: []const u8) ?u8 {
        _ = self;
        // rel = "<theme>/<lang_or_share>/<image_path>"
        var parts = std.mem.splitScalar(u8, rel, '/');
        const theme_s = parts.next() orelse return null;
        const lang_s = parts.next() orelse return null;
        var kind: u8 = 0;
        if (std.mem.eql(u8, theme_s, "dark")) {
            kind |= 1;
        } else if (!std.mem.eql(u8, theme_s, "default")) {
            return null;
        }
        if (std.mem.eql(u8, lang_s, "zh_cn")) {
            kind |= 2;
        } else if (std.mem.eql(u8, lang_s, "en")) {
            // en
        } else if (std.mem.eql(u8, lang_s, "share")) {
            kind |= 4;
        } else return null;
        return kind;
    }

    fn loadTemplateAt(self: *Engine, theme_s: []const u8, lang_s: []const u8, target: []const u8, kind: u8, ch: i32) ?CachedTmpl {
        const rel = std.fmt.allocPrint(self.allocator, "{s}/{s}/{s}", .{ theme_s, lang_s, target }) catch return null;
        defer self.allocator.free(rel);
        const full = std.fs.path.join(self.allocator, &.{ self.image_root, rel }) catch return null;
        defer self.allocator.free(full);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, full, self.allocator, .limited(64 << 20)) catch return null;
        defer self.allocator.free(bytes);
        var iw: c_int = 0;
        var ih: c_int = 0;
        var ic: c_int = 0;
        const ptr = self.stb.load_from_memory(bytes.ptr, @intCast(bytes.len), &iw, &ih, &ic, 4) orelse return null;
        defer self.stb.image_free(ptr);
        if (iw <= 0 or ih <= 0) return null;

        // Convert RGBA to gray first, then scale gray with AALC interpolation rule.
        const gray_orig = self.allocator.alloc(u8, @intCast(iw * ih)) catch return null;
        defer self.allocator.free(gray_orig);
        var bx1: c_int = 0;
        var by1: c_int = 0;
        var bx2: c_int = 0;
        var by2: c_int = 0;
        _ = self.cv.gray_bbox(ptr, iw, ih, gray_orig.ptr, &bx1, &by1, &bx2, &by2);

        const ratio = @as(f64, @floatFromInt(ch)) / 1440.0;
        const tw: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(iw)) * ratio))));
        const th: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(ih)) * ratio))));
        const gscaled = self.allocator.alloc(u8, @intCast(tw * th)) catch return null;
        errdefer self.allocator.free(gscaled);
        if (self.cv.resize_gray(gray_orig.ptr, iw, ih, gscaled.ptr, tw, th) != 0) {
            self.allocator.free(gscaled);
            return null;
        }
        const rgba_t = self.allocator.alloc(u8, @intCast(tw * th * 4)) catch {
            self.allocator.free(gscaled);
            return null;
        };
        for (gscaled, 0..) |g, idx| {
            rgba_t[idx * 4] = g;
            rgba_t[idx * 4 + 1] = g;
            rgba_t[idx * 4 + 2] = g;
            rgba_t[idx * 4 + 3] = 255;
        }

        var out_bbox: ?[4]i32 = null;
        var final_rgba = rgba_t;
        var final_gray = gscaled;
        var final_tw = tw;
        var final_th = th;
        const is_assets = std.mem.endsWith(u8, target, "_assets.png") or std.mem.eql(u8, target, "assets.png");
        if (is_assets) {
            // AALC get_bbox uses per-pixel max(R,G,B) > 0. Compute bbox on original RGB
            // then scale to template size (AALC resizes first then get_bbox; margin +-30/100 absorbs 1px diff).
            var minx: i32 = 0;
            var miny: i32 = 0;
            var maxx: i32 = 0;
            var maxy: i32 = 0;
            const orig_bbox = blk: {
                var ox1: i32 = iw;
                var oy1: i32 = ih;
                var ox2: i32 = -1;
                var oy2: i32 = -1;
                for (0..@intCast(ih)) |yy| {
                    for (0..@intCast(iw)) |xx| {
                        const pidx = (yy * @as(usize, @intCast(iw)) + xx) * 4;
                        if (ptr[pidx] > 0 or ptr[pidx + 1] > 0 or ptr[pidx + 2] > 0) {
                            if (@as(i32, @intCast(xx)) < ox1) ox1 = @intCast(xx);
                            if (@as(i32, @intCast(xx)) > ox2) ox2 = @intCast(xx);
                            if (@as(i32, @intCast(yy)) < oy1) oy1 = @intCast(yy);
                            if (@as(i32, @intCast(yy)) > oy2) oy2 = @intCast(yy);
                        }
                    }
                }
                if (ox2 < 0) break :blk .{ 0, 0, 0, 0 };
                break :blk .{ ox1, oy1, ox2 + 1, oy2 + 1 };
            };
            if (orig_bbox[2] > orig_bbox[0] and orig_bbox[3] > orig_bbox[1]) {
                minx = @intFromFloat(@floor(@as(f64, @floatFromInt(orig_bbox[0])) * ratio));
                miny = @intFromFloat(@floor(@as(f64, @floatFromInt(orig_bbox[1])) * ratio));
                maxx = @as(i32, @intFromFloat(@ceil(@as(f64, @floatFromInt(orig_bbox[2])) * ratio))) - 1;
                maxy = @as(i32, @intFromFloat(@ceil(@as(f64, @floatFromInt(orig_bbox[3])) * ratio))) - 1;
            }
            if (maxx >= 0 and (maxx - minx + 1 < tw or maxy - miny + 1 < th)) {
                const ubx1 = if (maxx >= 0) minx else 0;
                const uby1 = if (maxy >= 0) miny else 0;
                const ubx2 = if (maxx >= 0) maxx + 1 else tw;
                const uby2 = if (maxy >= 0) maxy + 1 else th;
                out_bbox = .{ ubx1, uby1, ubx2, uby2 };
                // Crop template to tight non-black region (AALC: crop(template, bbox)).
                const ntw: i32 = ubx2 - ubx1;
                const nth: i32 = uby2 - uby1;
                if (ntw > 0 and nth > 0 and (ntw != tw or nth != th)) {
                    const cr_rgba = self.allocator.alloc(u8, @intCast(ntw * nth * 4)) catch return null;
                    const cr_gray = self.allocator.alloc(u8, @intCast(ntw * nth)) catch {
                        self.allocator.free(cr_rgba);
                        return null;
                    };
                    for (0..@intCast(nth)) |yy| {
                        const sy = @as(usize, @intCast(uby1)) + yy;
                        for (0..@intCast(ntw)) |xx| {
                            const sx = @as(usize, @intCast(ubx1)) + xx;
                            const src = sy * @as(usize, @intCast(tw)) + sx;
                            const dst = yy * @as(usize, @intCast(ntw)) + xx;
                            cr_gray[dst] = gscaled[src];
                            cr_rgba[dst * 4] = gscaled[src];
                            cr_rgba[dst * 4 + 1] = gscaled[src];
                            cr_rgba[dst * 4 + 2] = gscaled[src];
                            cr_rgba[dst * 4 + 3] = 255;
                        }
                    }
                    self.allocator.free(final_rgba);
                    self.allocator.free(final_gray);
                    final_rgba = cr_rgba;
                    final_gray = cr_gray;
                    final_tw = ntw;
                    final_th = nth;
                }
            }
        }

        return .{
            .rgba = final_rgba,
            .gray = final_gray,
            .tw = final_tw,
            .th = final_th,
            .bbox = out_bbox,
            .path_kind = kind,
        };
    }

    fn getTemplateFor(self: *Engine, target: []const u8, theme_s: []const u8, lang_s: []const u8, ch: i32) ?*const CachedTmpl {
        const key = std.fmt.allocPrint(self.allocator, "{s}|{s}|{s}|{}", .{ theme_s, lang_s, target, ch }) catch return null;
        if (self.templates.getPtr(key)) |ptr| {
            self.allocator.free(key);
            return ptr;
        }
        const kind = self.pathKindFromRel("default/zh_cn/x.png");
        _ = kind;
        var k: u8 = 0;
        if (std.mem.eql(u8, theme_s, "dark")) k |= 1;
        if (std.mem.eql(u8, lang_s, "zh_cn")) k |= 2;
        if (std.mem.eql(u8, lang_s, "share")) k |= 4;
        const t = self.loadTemplateAt(theme_s, lang_s, target, k, ch) orelse {
            self.allocator.free(key);
            return null;
        };
        self.templates.put(key, t) catch {
            self.allocator.free(t.rgba);
            self.allocator.free(t.gray);
            self.allocator.free(key);
            return null;
        };
        return self.templates.getPtr(key);
    }

    const PathInfo = struct {
        theme_s: []const u8,
        lang_s: []const u8,
        kind: u8,
    };

    fn existingPaths(self: *Engine, target: []const u8, out: *[6]PathInfo) usize {
        const all = [_]struct { t: []const u8, l: []const u8, k: u8 }{
            .{ .t = "dark", .l = "zh_cn", .k = 1 | 2 },
            .{ .t = "dark", .l = "en", .k = 1 },
            .{ .t = "dark", .l = "share", .k = 1 | 4 },
            .{ .t = "default", .l = "zh_cn", .k = 2 },
            .{ .t = "default", .l = "en", .k = 0 },
            .{ .t = "default", .l = "share", .k = 4 },
        };
        var filtered: [6]PathInfo = undefined;
        var nf: usize = 0;
        for (all) |a| {
            if (self.is_dark_elim and (a.k & 1) != 0) continue;
            if (self.is_zh_cn_elim and (a.k & 2) != 0) continue;
            // existence check (cheap stat)
            const full = std.fs.path.join(self.allocator, &.{ self.image_root, a.t, a.l, target }) catch continue;
            defer self.allocator.free(full);
            _ = std.Io.Dir.cwd().statFile(self.io, full, .{}) catch continue;
            filtered[nf] = .{ .theme_s = a.t, .lang_s = a.l, .kind = a.k };
            nf += 1;
        }
        var n: usize = 0;
        if (self.theme) |th| {
            for (filtered[0..nf]) |p| {
                const is_dark = (p.kind & 1) != 0;
                if ((th == .dark and is_dark) or (th == .default and !is_dark)) {
                    out[n] = p;
                    n += 1;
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
                for (filtered[0..nf]) |p| {
                    if ((p.kind & 4) != 0 and (self.theme == null or (self.theme.? == .dark) == ((p.kind & 1) != 0))) {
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

    fn matchSingle(self: *Engine, t: *const CachedTmpl, bbox: ?[4]i32, opts: SearchOpts) ?struct { x: i32, y: i32, score: f64 } {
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
        var score: f64 = -1;
        var mx: c_int = 0;
        var my: c_int = 0;
        const rc = self.cv.cc_match(self.rgba.ptr, self.w, self.h, t.rgba.ptr, t.tw, t.th, win[0], win[1], rw, rh, 0, &score, &mx, &my);
        if (rc != 0 or score > 1.5) return null;
        return .{ .x = mx + @divTrunc(t.tw, 2), .y = my + @divTrunc(t.th, 2), .score = score };
    }

    fn matchMultiple(self: *Engine, t: *const CachedTmpl, threshold: f64, min_dist: f64, my_crop: ?[4]i32, out: []Pos) usize {
        const bound: [4]i32 = if (my_crop) |c| blk: {
            const x1 = @max(0, @min(self.w - 1, c[0]));
            const y1 = @max(0, @min(self.h - 1, c[1]));
            const x2 = @max(x1 + 1, @min(self.w, c[2]));
            const y2 = @max(y1 + 1, @min(self.h, c[3]));
            break :blk .{ x1, y1, x2, y2 };
        } else .{ 0, 0, self.w, self.h };
        const rw = bound[2] - bound[0];
        const rh = bound[3] - bound[1];
        if (t.tw > rw or t.th > rh or out.len == 0) return 0;
        var scores: [256]f64 = undefined;
        var xs: [256]c_int = undefined;
        var ys: [256]c_int = undefined;
        var cnt: c_int = 0;
        const cap: i32 = @intCast(@min(out.len, 256));
        const rc = self.cv.cc_all(self.rgba.ptr, self.w, self.h, t.rgba.ptr, t.tw, t.th, bound[0], bound[1], rw, rh, threshold, min_dist * self.scale(), cap, &scores, &xs, &ys, &cnt);
        if (rc != 0 or cnt <= 0) return 0;
        const n: usize = @intCast(cnt);
        for (0..n) |i| {
            out[i] = .{ .x = xs[i] + @divTrunc(t.tw, 2), .y = ys[i] + @divTrunc(t.th, 2) };
        }
        return n;
    }

    fn cropTmplToTight(self: *Engine, t: *const CachedTmpl) *const CachedTmpl {
        _ = self;
        return t;
    }

    pub const FindImageResult = struct {
        found: bool = false,
        multi: bool = false,
        count: usize = 0,
        x: i32 = 0,
        y: i32 = 0,
        positions: [128]Pos = undefined,
    };

    pub fn findImage(self: *Engine, target: []const u8, opts: SearchOpts, find_multi: bool, min_dist: f64) FindImageResult {
        var res = FindImageResult{};
        if (!self.has_frame) return res;
        const ch = self.h;
        var paths: [6]PathInfo = undefined;
        const np = self.existingPaths(target, &paths);
        if (np == 0) return res;

        if (find_multi) {
            // Use best-ranked path for multi-target, like AALC's load_image.
            const p = paths[0];
            if (self.getTemplateFor(target, p.theme_s, p.lang_s, ch)) |t| {
                var positions: [128]Pos = undefined;
                const cnt = self.matchMultiple(t, opts.threshold, min_dist, opts.my_crop, &positions);
                // Sort descending x like AALC caller expectations are left to caller.
                res.multi = true;
                res.count = cnt;
                for (0..cnt) |i| res.positions[i] = positions[i];
                if (cnt > 0) {
                    res.found = true;
                    res.x = positions[0].x;
                    res.y = positions[0].y;
                }
            }
            return res;
        }

        const is_known = self.theme != null and self.lang != null;
        var best_score: f64 = -2;
        var best_x: i32 = 0;
        var best_y: i32 = 0;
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
                if (ok) {
                    if (is_dark) {
                        dark_matched = true;
                        if (m.score > best_dark) best_dark = m.score;
                    } else {
                        default_matched = true;
                        if (m.score > best_default) best_default = m.score;
                    }
                    if (is_zh) {
                        zh_matched = true;
                        if (m.score > best_zh) best_zh = m.score;
                    } else if (is_share) {
                        share_matched = true;
                    } else {
                        en_matched = true;
                        if (m.score > best_en) best_en = m.score;
                    }
                }
                if (ok and m.score > best_score) {
                    best_score = m.score;
                    best_x = m.x;
                    best_y = m.y;
                }
                if (ok and is_known) {
                    res.found = true;
                    res.x = m.x;
                    res.y = m.y;
                    return res;
                }
            }
        }

        if (best_score > -1.9) {
            // _update_path_state_from_match_results
            const gap = 0.15;
            if (dark_matched and !default_matched) {
                self.theme = .dark;
            } else if (default_matched and dark_matched == false) {
                if (self.theme != .default and self.theme == null) {
                    self.theme = .default;
                    self.is_dark_elim = true;
                } else if (self.theme != .default) {
                    self.theme = .default;
                }
            } else if (dark_matched and default_matched) {
                if (best_default - best_dark > gap) {
                    self.theme = .default;
                    self.is_dark_elim = true;
                } else if (best_dark - best_default > gap) {
                    self.theme = .dark;
                }
            }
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
            _ = (zh_matched or share_matched);
            res.found = true;
            res.x = best_x;
            res.y = best_y;
        }
        return res;
    }

    pub fn getTemplatePosition(self: *Engine, target: []const u8) ?struct { x: i32, y: i32, bbox: [4]i32 } {
        var paths: [6]PathInfo = undefined;
        const np = self.existingPaths(target, &paths);
        if (np == 0) return null;
        const ch: i32 = if (self.h > 0) self.h else 1440;
        var t_opt: ?*const CachedTmpl = null;
        if (self.theme != null and self.lang != null) {
            const theme_s = if (self.theme.? == .dark) "dark" else "default";
            const lang_s = if (self.lang.? == .zh_cn) "zh_cn" else "en";
            t_opt = self.getTemplateFor(target, theme_s, lang_s, ch);
        }
        if (t_opt == null) t_opt = self.getTemplateFor(target, paths[0].theme_s, paths[0].lang_s, ch);
        const t = t_opt orelse return null;
        const tb: [4]i32 = t.bbox orelse .{ 0, 0, t.tw, t.th };
        // Convert t.bbox back to 1440-base then apply AALC floor/ceil scaling to current resolution.
        const to1440: f64 = 1440.0 / @as(f64, @floatFromInt(ch));
        const b1440: [4]i32 = .{
            @intFromFloat(@round(@as(f64, @floatFromInt(tb[0])) * to1440)),
            @intFromFloat(@round(@as(f64, @floatFromInt(tb[1])) * to1440)),
            @intFromFloat(@round(@as(f64, @floatFromInt(tb[2])) * to1440)),
            @intFromFloat(@round(@as(f64, @floatFromInt(tb[3])) * to1440)),
        };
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
        var paths: [6]PathInfo = undefined;
        const np = self.existingPaths(target, &paths);
        if (np == 0) return null;
        const t = self.getTemplateFor(target, paths[0].theme_s, paths[0].lang_s, 1440) orelse return null;
        return t.bbox orelse .{ 0, 0, t.tw, t.th };
    }

    // ---------------- OCR text helpers ----------------

    pub const OcrLine = struct { text: []const u8, x: i32, y: i32, w: i32, h: i32 };

    /// Runs det+rec on my_crop (or full frame). Returns list of lines (caller frees via freeOcrLines).
    pub fn ocrLines(self: *Engine, my_crop: ?[4]i32, allocator: std.mem.Allocator) []OcrLine {
        const o = self.ensureOcr() orelse return &.{};
        if (!self.has_frame) return &.{};
        var rect: vision.Rect = .{ .x = 0, .y = 0, .w = self.w, .h = self.h };
        if (my_crop) |c| {
            const x1 = @max(0, @min(self.w - 1, c[0]));
            const y1 = @max(0, @min(self.h - 1, c[1]));
            const x2 = @max(x1 + 1, @min(self.w, c[2]));
            const y2 = @max(y1 + 1, @min(self.h, c[3]));
            rect = .{ .x = x1, .y = y1, .w = x2 - x1, .h = y2 - y1 };
        }
        // Crop RGBA into contiguous buffer (ort text/area clamp to img bounds).
        const cw: usize = @intCast(rect.w);
        const chh: usize = @intCast(rect.h);
        const buf = allocator.alloc(u8, cw * chh * 4) catch return &.{};
        defer allocator.free(buf);
        for (0..chh) |y| {
            const src_off = ((@as(usize, @intCast(rect.y)) + y) * @as(usize, @intCast(self.w)) + @as(usize, @intCast(rect.x))) * 4;
            const dst_off = y * cw * 4;
            @memcpy(buf[dst_off .. dst_off + cw * 4], self.rgba[src_off .. src_off + cw * 4]);
        }
        const img = vision.RgbaImage{ .width = @intCast(cw), .height = @intCast(chh), .pix = buf };
        const raw_lines = o.asOcr().areaLines(allocator, &img, .{}) catch return &.{};
        defer ocr_mod.freeLines(allocator, raw_lines);
        var out = allocator.alloc(OcrLine, raw_lines.len) catch return &.{};
        for (raw_lines, 0..) |ln, i| {
            const txt = allocator.dupe(u8, ln.text) catch "";
            out[i] = .{
                .text = txt,
                .x = ln.rect.x + rect.x + @divTrunc(ln.rect.w, 2),
                .y = ln.rect.y + rect.y + @divTrunc(ln.rect.h, 2),
                .w = ln.rect.w,
                .h = ln.rect.h,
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

    /// Pure Zig OCR dict matcher used by text find helpers: matches targets[0..] in order
    /// against `lines`; for_map -> returns index of matching target entry and sets value_idx.
    pub const TextMatch = struct {
        kind: enum { none, point, dict_entry } = .none,
        pos: Pos = .{ .x = 0, .y = 0 },
        matched_key: []const u8 = "",
        dict_index: usize = 0, // index into target_keys slice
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
        // list or single string (target_keys[0])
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

    pub fn recTextCrop(self: *Engine, crop: [4]i32, allocator: std.mem.Allocator) ?[]u8 {
        const o = self.ensureOcr() orelse return null;
        if (!self.has_frame) return null;
        const x1 = @max(0, @min(self.w - 1, crop[0]));
        const y1 = @max(0, @min(self.h - 1, crop[1]));
        const x2 = @max(x1 + 1, @min(self.w, crop[2]));
        const y2 = @max(y1 + 1, @min(self.h, crop[3]));
        const cw: usize = @intCast(x2 - x1);
        const chh: usize = @intCast(y2 - y1);
        const buf = allocator.alloc(u8, cw * chh * 4) catch return null;
        defer allocator.free(buf);
        for (0..chh) |y| {
            const src_off = ((@as(usize, @intCast(y1)) + y) * @as(usize, @intCast(self.w)) + @as(usize, @intCast(x1))) * 4;
            @memcpy(buf[y * cw * 4 .. y * cw * 4 + cw * 4], self.rgba[src_off .. src_off + cw * 4]);
        }
        const img = vision.RgbaImage{ .width = @intCast(cw), .height = @intCast(chh), .pix = buf };
        const res = o.asOcr().text(allocator, &img, .{ .x = 0, .y = 0, .w = @intCast(cw), .h = @intCast(chh) }) catch return null;
        return res.text;
    }

    pub fn recTextFullFrameGrayBinarize(self: *Engine, crop: [4]i32, threshold_gray: ?u8, invert: bool, allocator: std.mem.Allocator) ?[]const u8 {
        // Used by AALC turn_ocr / enkephalin OCR: threshold on gray crop before rec-only OCR.
        const o = self.ensureOcr() orelse return null;
        const x1 = @max(0, @min(self.w - 1, crop[0]));
        const y1 = @max(0, @min(self.h - 1, crop[1]));
        const x2 = @max(x1 + 1, @min(self.w, crop[2]));
        const y2 = @max(y1 + 1, @min(self.h, crop[3]));
        const cw: usize = @intCast(x2 - x1);
        const chh: usize = @intCast(y2 - y1);
        const rgba = allocator.alloc(u8, cw * chh * 4) catch return null;
        defer allocator.free(rgba);
        for (0..chh) |yy| {
            for (0..cw) |xx| {
                var g = self.gray[(@as(usize, @intCast(y1)) + yy) * @as(usize, @intCast(self.w)) + (@as(usize, @intCast(x1)) + xx)];
                if (invert) g = 255 - g;
                if (threshold_gray) |t| g = if (g > t) 255 else 0;
                const off = (yy * cw + xx) * 4;
                rgba[off] = g;
                rgba[off + 1] = g;
                rgba[off + 2] = g;
                rgba[off + 3] = 255;
            }
        }
        const img = vision.RgbaImage{ .width = @intCast(cw), .height = @intCast(chh), .pix = rgba };
        const res = o.asOcr().text(allocator, &img, .{ .x = 0, .y = 0, .w = @intCast(cw), .h = @intCast(chh) }) catch return null;
        return res.text;
    }

    // ---------------- Color red-dot regions (AALC) ----------------

    pub fn findRedDotRegions(self: *Engine, roi1440: [4]i32, min_area_1440: f64, min_dist_1440: f64, out: []Pos) usize {
        if (!self.has_frame or out.len == 0) return 0;
        const s = self.scale();
        const x1: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[0])) * s));
        const y1: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[1])) * s));
        const x2: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[2])) * s));
        const y2: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(roi1440[3])) * s));
        var cx: [64]f64 = undefined;
        var cy: [64]f64 = undefined;
        var ca: [64]f64 = undefined;
        var cnt: c_int = 0;
        const rc = self.cv.red_regions(self.rgba.ptr, self.w, self.h, x1, y1, x2, y2, 110, 100, 30, 30, min_area_1440 * s * s, min_dist_1440 * s, 3, 2, 64, &cx, &cy, &ca, &cnt);
        if (rc != 0 or cnt <= 0) return 0;
        const n: usize = @min(out.len, @as(usize, @intCast(cnt)));
        for (0..n) |i| out[i] = .{ .x = @intFromFloat(cx[i]), .y = @intFromFloat(cy[i]) };
        return n;
    }

    // ---------------- Mouse / Keyboard (AALC Input) ----------------

    fn clientH(self: *Engine) i32 {
        return if (self.h > 0) self.h else 1080;
    }

    pub fn mouseClick(self: *Engine, x: i32, y: i32, times: i32) bool {
        if (self.hwnd == null) {
            var h: ?*anyopaque = null;
            if (wni_find_game_window(self.exe_name.ptr, &h) == 0) return false;
            self.hwnd = h;
        }
        const now = @as(i64, @intCast(GetTickCount64()));
        if (self.last_click_ms != 0) {
            const wait = self.click_interval_ms - (now - self.last_click_ms);
            if (wait > 0) self.sleepMs(wait);
        }
        self.last_click_ms = @as(i64, @intCast(GetTickCount64()));
        const ok = wni_tap(self.hwnd, x, y, times) != 0;
        return ok;
    }

    pub fn mouseClickPos(self: *Engine, x: i32, y: i32, offset: bool, times: i32, dx: i32, dy: i32, action: []const u8) void {
        const ox = if (offset) x + self.randInt(-10, 10) else x;
        const oy = if (offset) y + self.randInt(-10, 10) else y;
        if (std.mem.eql(u8, action, "drag")) {
            self.sleepMs(200);
            _ = wni_drag(self.hwnd, ox, oy, ox + dx, oy + dy, 100, 500);
        } else if (std.mem.eql(u8, action, "drag_down")) {
            _ = wni_drag(self.hwnd, ox, oy, ox, oy + @as(i32, @intFromFloat(300.0 * (@as(f64, @floatFromInt(self.clientH())) / 1080.0))), 400, 0);
        } else if (std.mem.eql(u8, action, "scroll")) {
            _ = wni_scroll(self.hwnd, ox, oy, dx);
        } else {
            _ = self.mouseClick(ox, oy, times);
        }
    }

    pub fn mouseDrag(self: *Engine, x: i32, y: i32, drag_time_ms: i32, dx: i32, dy: i32) void {
        self.sleepMs(200);
        _ = wni_drag(self.hwnd, x, y, x + dx, y + dy, drag_time_ms, 500);
    }

    pub fn mouseDragDown(self: *Engine, x: i32, y: i32, reverse: i32) void {
        const s = @as(f64, @floatFromInt(self.clientH())) / 1080.0;
        const dist: i32 = @intFromFloat(@round(300.0 * s * @as(f64, @floatFromInt(reverse))));
        self.sleepMs(100);
        _ = wni_drag(self.hwnd, x, y, x, y + dist, 400, 0);
    }

    pub fn mouseSwipeForScroll(self: *Engine, x: i32, y: i32, duration_ms: i32, dx: i32, dy: i32) void {
        self.sleepMs(100);
        _ = wni_drag(self.hwnd, x, y, x + dx, y + dy, @max(100, duration_ms), 100);
    }

    pub fn mouseMove(self: *Engine, x: i32, y: i32) void {
        _ = wni_move(self.hwnd, x, y);
        self.sleepMs(150);
    }

    pub fn mouseClickBlank(self: *Engine, times: i32) void {
        _ = self.mouseClick(self.randInt(1, 11), self.randInt(1, 11), times);
    }

    pub fn mouseToBlank(self: *Engine) void {
        self.mouseMove(1, 1);
    }

    pub fn mouseScroll(self: *Engine, direction: i32) void {
        _ = wni_scroll(self.hwnd, self.clientH(), self.clientH(), direction * 120);
    }

    /// Mouse drag connecting multiple waypoints (skill chain in battle).
    pub fn mouseDragLink(self: *Engine, pts: []const i32) void {
        if (pts.len < 4) return;
        self.sleepMs(200);
        _ = wni_down(self.hwnd, pts[0], pts[1]);
        var i: usize = 2;
        while (i + 1 < pts.len) : (i += 2) {
            const x0 = pts[i - 2];
            const y0 = pts[i - 1];
            const x1 = pts[i];
            const y1 = pts[i + 1];
            for (1..6) |k| {
                const cx = x0 + @divTrunc((x1 - x0) * @as(i32, @intCast(k)), 5);
                const cy = y0 + @divTrunc((y1 - y0) * @as(i32, @intCast(k)), 5);
                _ = wni_move(self.hwnd, cx, cy);
                self.sleepMs(30);
            }
        }
        self.sleepMs(120);
        _ = wni_up(self.hwnd, pts[pts.len - 2], pts[pts.len - 1]);
    }

    /// AALC `find_skill3` helper: finds x centers of skill-3 color clusters in a crop.
    /// Returns up to `max_out` x coordinates (client pixel coords).
    pub fn findSkill3Centers(self: *Engine, box: [4]i32, r0: i32, g0: i32, b0: i32, out: []i32) usize {
        _ = self;
        _ = box;
        _ = r0;
        _ = g0;
        _ = b0;
        _ = out;
        // Skill-3 highlight selection via skill-chain UI is optional in v1:
        // P (Win Rate) battle mode does not need 3-skill clustering.
        return 0;
    }

    pub fn saveFullFrame(self: *Engine, path_utf8: []const u8) bool {
        if (!self.has_frame) return false;
        // Write uncompressed 24-bit BMP manually (no external deps).
        const w: usize = @intCast(self.w);
        const h: usize = @intCast(self.h);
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
                row[x * 3] = self.rgba[s + 2];
                row[x * 3 + 1] = self.rgba[s + 1];
                row[x * 3 + 2] = self.rgba[s];
            }
            f.writeStreamingAll(self.io, row) catch return false;
        }
        return true;
    }

    pub fn keyPress(self: *Engine, key_name: []const u8) bool {
        const vk = vkFromName(key_name) orelse return false;
        const ok = wni_key_press(self.hwnd, vk, 35) != 0;
        self.sleepMs(80);
        return ok;
    }

    pub fn inputText(self: *Engine, text: []const u8) void {
        const z = self.allocator.dupeSentinel(u8, text, 0) catch return;
        defer self.allocator.free(z);
        _ = wni_text(self.hwnd, z.ptr);
    }

    pub fn launch(self: *Engine, path_or_url: []const u8) bool {
        const z = self.allocator.dupeSentinel(u8, path_or_url, 0) catch return false;
        defer self.allocator.free(z);
        return wni_launch(z.ptr) != 0;
    }

    pub fn killGame(self: *Engine) void {
        _ = wni_kill_process("LimbusCompany.exe");
        self.sleepMs(5000);
    }
};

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
    // Build space-stripped lowercase copies on stack (bounded) or simple two-pointer skip-space match.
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
        if (std.mem.eql(u8, name, kv[0])) return kv[1];
    }
    return null;
}
