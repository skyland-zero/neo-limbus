//! Native enemy skill-frame detector (1:1 port of AALC `enemy_skill_detector.py` + `_skill_frame.py`).
//!
//! Uses pure Zig (Gaussian blur, Sobel, Canny hysteresis, Felzenszwalb-Huttenlocher exact L2
//! distance transform, Bresenham polygon frame matching, row completion, oriented refinement)
//! plus existing `automation_opencv_shim.dll` grayscale exports (`ocv_ccoeff_match_gray`,
//! `ocv_ccoeff_match_all_gray`, `ocv_resize_gray`, `ocv_rgba_to_gray`).

const std = @import("std");
const automation = @import("neo_automation");
const stb_mod = automation.stb;

pub const CvFns = struct {
    cc_match_gray: *const fn ([*]const u8, c_int, c_int, [*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, *f64, *c_int, *c_int) callconv(.c) c_int,
    cc_all_gray: *const fn ([*]const u8, c_int, c_int, [*]const u8, c_int, c_int, c_int, c_int, c_int, c_int, f64, f64, c_int, [*]f64, [*]c_int, [*]c_int, *c_int) callconv(.c) c_int,
    rgba_to_gray: *const fn ([*]const u8, c_int, c_int, [*]u8) callconv(.c) c_int,
    resize_gray: *const fn ([*]const u8, c_int, c_int, [*]u8, c_int, c_int) callconv(.c) c_int,
};

pub const Target = struct {
    cx: f32,
    cy: f32,
    bx: f32,
    by: f32,
    bw: f32,
    bh: f32,
    score: f32,
};

const PartTemplate = struct {
    gray: []u8,
    w: i32,
    h: i32,
};

const PartHit = struct {
    cx: f64,
    cy: f64,
    bw: f64,
    bh: f64,
    score: f64,
};

const FrameCand = struct {
    cx: f64,
    cy: f64,
    bx: f64,
    by: f64,
    bw: f64,
    bh: f64,
    frame_score: f64,
    oriented_score: f64 = 0,
    has_label: bool = false,
    label_cx: f64 = 0,
    label_cy: f64 = 0,
};

const PtI = struct { x: i32, y: i32 };

// 7-vertex reference skill frame outline normalized by 88.0 (_skill_frame.py).
const frame_outline = [7][2]f64{
    .{ 24.0 / 88.0, 2.0 / 88.0 },
    .{ 64.0 / 88.0, 2.0 / 88.0 },
    .{ 85.0 / 88.0, 31.0 / 88.0 },
    .{ 78.0 / 88.0, 68.0 / 88.0 },
    .{ 44.0 / 88.0, 86.0 / 88.0 },
    .{ 9.0 / 88.0, 68.0 / 88.0 },
    .{ 2.0 / 88.0, 31.0 / 88.0 },
};

const part_filenames = [_][]const u8{
    "back.png",
    "body.png",
    "head.png",
    "left_eye.png",
    "left_foot.png",
    "left_hand.png",
    "right_eye.png",
    "right_hand.png",
    "tail.png",
    "top_plate.png",
};

pub const Detector = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    stb: *const stb_mod.Api,
    cv: CvFns,
    parts: std.ArrayList(PartTemplate) = .empty,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, stb: *const stb_mod.Api, cv: CvFns, image_root: []const u8) ?*Detector {
        const self = allocator.create(Detector) catch return null;
        self.* = .{
            .allocator = allocator,
            .io = io,
            .stb = stb,
            .cv = cv,
        };
        const dir_path = std.fs.path.join(allocator, &.{ image_root, "default", "share", "battle", "creature_parts" }) catch {
            allocator.destroy(self);
            return null;
        };
        defer allocator.free(dir_path);

        for (part_filenames) |fname| {
            const full = std.fs.path.join(allocator, &.{ dir_path, fname }) catch continue;
            defer allocator.free(full);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full, allocator, .limited(8 << 20)) catch continue;
            defer allocator.free(bytes);
            var iw: c_int = 0;
            var ih: c_int = 0;
            var ic: c_int = 0;
            const rgba = stb.load_from_memory(bytes.ptr, @intCast(bytes.len), &iw, &ih, &ic, 4) orelse continue;
            defer stb.image_free(rgba);
            if (iw <= 0 or ih <= 0) continue;
            const gray = allocator.alloc(u8, @as(usize, @intCast(iw)) * @as(usize, @intCast(ih))) catch continue;
            if (cv.rgba_to_gray(rgba, iw, ih, gray.ptr) != 0) {
                allocator.free(gray);
                continue;
            }
            self.parts.append(allocator, .{ .gray = gray, .w = iw, .h = ih }) catch {
                allocator.free(gray);
                continue;
            };
        }

        if (self.parts.items.len == 0) {
            self.deinit();
            return null;
        }
        return self;
    }

    pub fn deinit(self: *Detector) void {
        for (self.parts.items) |p| {
            self.allocator.free(p.gray);
        }
        self.parts.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn resizeGrayAlloc(self: *Detector, src: []const u8, sw: i32, sh: i32, dw: i32, dh: i32) ?[]u8 {
        if (dw <= 0 or dh <= 0) return null;
        const dst = self.allocator.alloc(u8, @as(usize, @intCast(dw)) * @as(usize, @intCast(dh))) catch return null;
        if (self.cv.resize_gray(src.ptr, sw, sh, dst.ptr, dw, dh) != 0) {
            self.allocator.free(dst);
            return null;
        }
        return dst;
    }

    fn suppressParts(allocator: std.mem.Allocator, items: []PartHit, dist: f64) []PartHit {
        std.sort.block(PartHit, items, {}, struct {
            fn desc(_: void, a: PartHit, b: PartHit) bool {
                return a.score > b.score;
            }
        }.desc);
        var kept: std.ArrayList(PartHit) = .empty;
        const d2 = dist * dist;
        for (items) |it| {
            var ok = true;
            for (kept.items) |k| {
                const dx = it.cx - k.cx;
                const dy = it.cy - k.cy;
                if (dx * dx + dy * dy <= d2) {
                    ok = false;
                    break;
                }
            }
            if (ok) kept.append(allocator, it) catch break;
        }
        return kept.toOwnedSlice(allocator) catch &.{};
    }

    fn findParts(self: *Detector, gray: []const u8, w: i32, h: i32, scale: f64) []PartHit {
        const x0: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(w)) * 0.05));
        const y0: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(h)) * 0.03));
        const x1: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(w)) * 0.95));
        const y1: i32 = @intFromFloat(@round(@as(f64, @floatFromInt(h)) * 0.70));
        const roi_w = x1 - x0;
        const roi_h = y1 - y0;
        if (roi_w < 16 or roi_h < 16) return &.{};

        const shrink = @max(1.0, scale * 2.0);
        const sw: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(roi_w)) / shrink))));
        const sh: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(roi_h)) / shrink))));
        const sx = @as(f64, @floatFromInt(roi_w)) / @as(f64, @floatFromInt(sw));
        const sy = @as(f64, @floatFromInt(roi_h)) / @as(f64, @floatFromInt(sh));

        const roi_buf = self.allocator.alloc(u8, @as(usize, @intCast(roi_w)) * @as(usize, @intCast(roi_h))) catch return &.{};
        defer self.allocator.free(roi_buf);
        const fw_u: usize = @intCast(w);
        const rw_u: usize = @intCast(roi_w);
        for (0..@intCast(roi_h)) |yy| {
            const src_off = (@as(usize, @intCast(y0)) + yy) * fw_u + @as(usize, @intCast(x0));
            @memcpy(roi_buf[yy * rw_u .. (yy + 1) * rw_u], gray[src_off .. src_off + rw_u]);
        }

        const small = if (shrink != 1.0)
            (self.resizeGrayAlloc(roi_buf, roi_w, roi_h, sw, sh) orelse return &.{})
        else
            roi_buf;
        defer if (shrink != 1.0) self.allocator.free(small);

        const coarse_base = [_]f64{ 30, 34, 38, 42, 46 };
        const tol: i32 = @max(5, @as(i32, @intFromFloat(@round(8.0 * scale))));
        var found: std.ArrayList(PartHit) = .empty;
        defer found.deinit(self.allocator);

        var c_scores: [128]f64 = undefined;
        var c_xs: [128]c_int = undefined;
        var c_ys: [128]c_int = undefined;

        for (self.parts.items) |pt| {
            var proposals: std.ArrayList(PartHit) = .empty;
            defer proposals.deinit(self.allocator);

            for (coarse_base) |bw| {
                const tw: i32 = @max(4, @as(i32, @intFromFloat(@round(bw * scale / shrink))));
                const th: i32 = @max(4, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(pt.h)) * @as(f64, @floatFromInt(tw)) / @as(f64, @floatFromInt(pt.w))))));
                if (tw > sw or th > sh) continue;
                const t_small = self.resizeGrayAlloc(pt.gray, pt.w, pt.h, tw, th) orelse continue;
                defer self.allocator.free(t_small);
                var cnt: c_int = 0;
                const rc = self.cv.cc_all_gray(
                    small.ptr,
                    sw,
                    sh,
                    t_small.ptr,
                    tw,
                    th,
                    0,
                    0,
                    sw,
                    sh,
                    0.45,
                    @max(2.0, 14.0 * scale / shrink),
                    64,
                    &c_scores,
                    &c_xs,
                    &c_ys,
                    &cnt,
                );
                if (rc != 0 or cnt <= 0) continue;
                for (0..@intCast(cnt)) |i| {
                    const pcx = @as(f64, @floatFromInt(x0)) + (@as(f64, @floatFromInt(c_xs[i])) + @as(f64, @floatFromInt(tw)) * 0.5) * sx;
                    const pcy = @as(f64, @floatFromInt(y0)) + (@as(f64, @floatFromInt(c_ys[i])) + @as(f64, @floatFromInt(th)) * 0.5) * sy;
                    proposals.append(self.allocator, .{ .cx = pcx, .cy = pcy, .bw = 0, .bh = 0, .score = c_scores[i] }) catch break;
                }
            }

            if (proposals.items.len == 0) continue;
            const merged_props = suppressParts(self.allocator, proposals.items, 14.0 * scale);
            defer if (merged_props.len > 0) self.allocator.free(merged_props);

            for (merged_props) |prop| {
                const pcx: i32 = @intFromFloat(@round(prop.cx));
                const pcy: i32 = @intFromFloat(@round(prop.cy));
                var best: ?PartHit = null;
                var w_idx: i32 = 30;
                while (w_idx < 46) : (w_idx += 2) {
                    const tw: i32 = @max(10, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(w_idx)) * scale))));
                    const th: i32 = @max(4, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(pt.h)) * @as(f64, @floatFromInt(tw)) / @as(f64, @floatFromInt(pt.w))))));
                    const rx0 = @max(x0, pcx - @divTrunc(tw, 2) - tol);
                    const ry0 = @max(y0, pcy - @divTrunc(th, 2) - tol);
                    const rx1 = @min(x1, pcx - @divTrunc(tw, 2) + tol + tw);
                    const ry1 = @min(y1, pcy - @divTrunc(th, 2) + tol + th);
                    const prw = rx1 - rx0;
                    const prh = ry1 - ry0;
                    if (prw < tw or prh < th) continue;
                    const t_fine = self.resizeGrayAlloc(pt.gray, pt.w, pt.h, tw, th) orelse continue;
                    defer self.allocator.free(t_fine);
                    var score: f64 = -1;
                    var mx: c_int = 0;
                    var my: c_int = 0;
                    if (self.cv.cc_match_gray(gray.ptr, w, h, t_fine.ptr, tw, th, rx0, ry0, prw, prh, &score, &mx, &my) == 0 and score >= 0.60 and score <= 1.5) {
                        if (best == null or score > best.?.score) {
                            best = .{
                                .cx = @floatFromInt(mx + @divTrunc(tw, 2)),
                                .cy = @floatFromInt(my + @divTrunc(th, 2)),
                                .bw = @floatFromInt(tw),
                                .bh = @floatFromInt(th),
                                .score = score,
                            };
                        }
                    }
                }
                if (best) |bh| {
                    found.append(self.allocator, bh) catch break;
                }
            }
        }

        if (found.items.len == 0) return &.{};
        return suppressParts(self.allocator, found.items, 20.0 * scale);
    }

    pub fn detect(self: *Detector, gray: []const u8, w: i32, h: i32, out: []Target) usize {
        if (w < 16 or h < 16 or out.len == 0) return 0;
        if (gray.len < @as(usize, @intCast(w)) * @as(usize, @intCast(h))) return 0;
        const scale = @min(@as(f64, @floatFromInt(w)) / 2560.0, @as(f64, @floatFromInt(h)) / 1440.0);

        const parts = self.findParts(gray, w, h, scale);
        defer if (parts.len > 0) self.allocator.free(parts);
        if (parts.len == 0) return 0;

        const prox = buildProximityMap(self.allocator, gray, w, h, scale, 40.0, 100.0) orelse return 0;
        defer self.allocator.free(prox);

        var frames: std.ArrayList(FrameCand) = .empty;
        defer frames.deinit(self.allocator);
        locateFramesFromParts(self.allocator, parts, prox, w, h, 0.60, &frames);

        // Retry unmatched parts with weaker Canny thresholds (20, 50).
        var missing: std.ArrayList(PartHit) = .empty;
        defer missing.deinit(self.allocator);
        for (parts) |p| {
            var matched = false;
            for (frames.items) |f| {
                if (f.has_label and @abs(f.label_cx - p.cx) < 0.5 and @abs(f.label_cy - p.cy) < 0.5) {
                    matched = true;
                    break;
                }
            }
            if (!matched) missing.append(self.allocator, p) catch break;
        }
        if (missing.items.len > 0) {
            if (buildProximityMap(self.allocator, gray, w, h, scale, 20.0, 50.0)) |weak_prox| {
                defer self.allocator.free(weak_prox);
                var weak_frames: std.ArrayList(FrameCand) = .empty;
                defer weak_frames.deinit(self.allocator);
                locateFramesFromParts(self.allocator, missing.items, weak_prox, w, h, 0.65, &weak_frames);
                for (weak_frames.items) |wf| {
                    if (countStrongSides(weak_prox, w, h, wf.bx, wf.by, wf.bw, wf.bh, 0.50) >= 5 and isSeparate(wf, frames.items)) {
                        frames.append(self.allocator, wf) catch break;
                    }
                }
            }
        }

        // Complete gaps & row ends.
        completeRow(self.allocator, prox, w, h, false, &frames);
        completeRow(self.allocator, prox, w, h, true, &frames);

        // Distinct by frame_score, refine orientation.
        const unique = distinctFrames(self.allocator, frames.items, false);
        defer if (unique.len > 0) self.allocator.free(unique);

        var accepted: std.ArrayList(FrameCand) = .empty;
        defer accepted.deinit(self.allocator);
        var weak_cands: std.ArrayList(FrameCand) = .empty;
        defer weak_cands.deinit(self.allocator);

        for (unique) |cand| {
            if (refineOriented(self.allocator, gray, w, h, cand, scale, false)) |fitted| {
                if (fitted.oriented_score >= 0.65) {
                    accepted.append(self.allocator, fitted) catch break;
                } else {
                    var wc = cand;
                    wc.oriented_score = fitted.oriented_score;
                    weak_cands.append(self.allocator, wc) catch break;
                }
            }
        }
        var final_acc = distinctFrames(self.allocator, accepted.items, true);
        defer if (final_acc.len > 0) self.allocator.free(final_acc);

        if (final_acc.len < 3 and scale < 1.0 and weak_cands.items.len > 0) {
            std.sort.block(FrameCand, weak_cands.items, {}, struct {
                fn desc(_: void, a: FrameCand, b: FrameCand) bool {
                    return a.oriented_score > b.oriented_score;
                }
            }.desc);
            var combined: std.ArrayList(FrameCand) = .empty;
            defer combined.deinit(self.allocator);
            combined.appendSlice(self.allocator, final_acc) catch {};
            for (weak_cands.items) |wc| {
                if (refineOriented(self.allocator, gray, w, h, wc, scale, true)) |fitted| {
                    if (fitted.oriented_score >= 0.65) {
                        combined.append(self.allocator, fitted) catch break;
                    }
                }
            }
            const next_acc = distinctFrames(self.allocator, combined.items, true);
            if (final_acc.len > 0) self.allocator.free(final_acc);
            final_acc = next_acc;
        }

        const n_out = @min(@min(final_acc.len, 3), out.len);
        for (0..n_out) |i| {
            out[i] = .{
                .cx = @floatCast(final_acc[i].cx),
                .cy = @floatCast(final_acc[i].cy),
                .bx = @floatCast(final_acc[i].bx),
                .by = @floatCast(final_acc[i].by),
                .bw = @floatCast(final_acc[i].bw),
                .bh = @floatCast(final_acc[i].bh),
                .score = @floatCast(final_acc[i].oriented_score),
            };
        }
        return n_out;
    }
};

// -------------------- Image Processing Helpers --------------------

fn gaussianBlur3x3(allocator: std.mem.Allocator, gray: []const u8, w: i32, h: i32) ?[]f32 {
    const wu: usize = @intCast(w);
    const hu: usize = @intCast(h);
    const out = allocator.alloc(f32, wu * hu) catch return null;
    for (0..hu) |y| {
        const y0 = if (y > 0) y - 1 else 0;
        const y2 = if (y + 1 < hu) y + 1 else hu - 1;
        for (0..wu) |x| {
            const x0 = if (x > 0) x - 1 else 0;
            const x2 = if (x + 1 < wu) x + 1 else wu - 1;
            const sum: f32 =
                @as(f32, @floatFromInt(gray[y0 * wu + x0])) +
                2.0 * @as(f32, @floatFromInt(gray[y0 * wu + x])) +
                @as(f32, @floatFromInt(gray[y0 * wu + x2])) +
                2.0 * @as(f32, @floatFromInt(gray[y * wu + x0])) +
                4.0 * @as(f32, @floatFromInt(gray[y * wu + x])) +
                2.0 * @as(f32, @floatFromInt(gray[y * wu + x2])) +
                @as(f32, @floatFromInt(gray[y2 * wu + x0])) +
                2.0 * @as(f32, @floatFromInt(gray[y2 * wu + x])) +
                @as(f32, @floatFromInt(gray[y2 * wu + x2]));
            out[y * wu + x] = sum / 16.0;
        }
    }
    return out;
}

const GradEdges = struct {
    edges: []u8,
    gx: []f32,
    gy: []f32,
    mag: []f32,
};

fn computeCannyAndGrad(allocator: std.mem.Allocator, gray: []const u8, w: i32, h: i32, lo_th: f32, hi_th: f32) ?GradEdges {
    const wu: usize = @intCast(w);
    const hu: usize = @intCast(h);
    const n = wu * hu;
    const blur = gaussianBlur3x3(allocator, gray, w, h) orelse return null;
    defer allocator.free(blur);

    const gx = allocator.alloc(f32, n) catch return null;
    const gy = allocator.alloc(f32, n) catch {
        allocator.free(gx);
        return null;
    };
    const mag = allocator.alloc(f32, n) catch {
        allocator.free(gx);
        allocator.free(gy);
        return null;
    };
    const edges = allocator.alloc(u8, n) catch {
        allocator.free(gx);
        allocator.free(gy);
        allocator.free(mag);
        return null;
    };
    @memset(gx, 0);
    @memset(gy, 0);
    @memset(mag, 0);
    @memset(edges, 0);

    for (1..hu - 1) |y| {
        for (1..wu - 1) |x| {
            const idx = y * wu + x;
            const tl = blur[(y - 1) * wu + (x - 1)];
            const tc = blur[(y - 1) * wu + x];
            const tr = blur[(y - 1) * wu + (x + 1)];
            const ml = blur[y * wu + (x - 1)];
            const mr = blur[y * wu + (x + 1)];
            const bl = blur[(y + 1) * wu + (x - 1)];
            const bc = blur[(y + 1) * wu + x];
            const br = blur[(y + 1) * wu + (x + 1)];
            const dx = -tl + tr - 2.0 * ml + 2.0 * mr - bl + br;
            const dy = -tl - 2.0 * tc - tr + bl + 2.0 * bc + br;
            gx[idx] = dx;
            gy[idx] = dy;
            mag[idx] = @sqrt(dx * dx + dy * dy);
        }
    }

    // Non-maximum suppression + double threshold.
    var stack: std.ArrayList(usize) = .empty;
    defer stack.deinit(allocator);
    for (1..hu - 1) |y| {
        for (1..wu - 1) |x| {
            const idx = y * wu + x;
            const m = mag[idx];
            if (m < lo_th) continue;
            const ax = @abs(gx[idx]);
            const ay = @abs(gy[idx]);
            var m1: f32 = 0;
            var m2: f32 = 0;
            if (ax >= ay * 2.41421356) {
                m1 = mag[idx - 1];
                m2 = mag[idx + 1];
            } else if (ay >= ax * 2.41421356) {
                m1 = mag[idx - wu];
                m2 = mag[idx + wu];
            } else if ((gx[idx] * gy[idx]) > 0) {
                m1 = mag[idx - wu - 1];
                m2 = mag[idx + wu + 1];
            } else {
                m1 = mag[idx - wu + 1];
                m2 = mag[idx + wu - 1];
            }
            if (m >= m1 and m >= m2) {
                if (m >= hi_th) {
                    edges[idx] = 255;
                    stack.append(allocator, idx) catch {};
                } else {
                    edges[idx] = 128;
                }
            }
        }
    }
    // Hysteresis linking.
    while (stack.items.len > 0) {
        const cur = stack.pop().?;
        const cy = cur / wu;
        const cx = cur % wu;
        if (cy == 0 or cy + 1 >= hu or cx == 0 or cx + 1 >= wu) continue;
        inline for ([_]isize{ -1, 0, 1 }) |dy| {
            inline for ([_]isize{ -1, 0, 1 }) |dx| {
                if (dx == 0 and dy == 0) continue;
                const ny: usize = @intCast(@as(isize, @intCast(cy)) + dy);
                const nx: usize = @intCast(@as(isize, @intCast(cx)) + dx);
                const nidx = ny * wu + nx;
                if (edges[nidx] == 128) {
                    edges[nidx] = 255;
                    stack.append(allocator, nidx) catch {};
                }
            }
        }
    }
    for (edges) |*e| {
        if (e.* != 255) e.* = 0;
    }
    return .{ .edges = edges, .gx = gx, .gy = gy, .mag = mag };
}

// Felzenszwalb-Huttenlocher 1D squared Euclidean distance transform.
fn edt1d(f: []const f32, d: []f32, v: []i32, z: []f32, n: usize) void {
    const inf: f32 = 1e18;
    var k: usize = 0;
    v[0] = 0;
    z[0] = -inf;
    z[1] = inf;
    for (1..n) |q| {
        const qf: f32 = @floatFromInt(q);
        var s: f32 = 0;
        while (true) {
            const vk: usize = @intCast(v[k]);
            const vkf: f32 = @floatFromInt(vk);
            s = ((f[q] + qf * qf) - (f[vk] + vkf * vkf)) / (2.0 * (qf - vkf));
            if (s <= z[k] and k > 0) {
                k -= 1;
            } else {
                break;
            }
        }
        k += 1;
        v[k] = @intCast(q);
        z[k] = s;
        z[k + 1] = inf;
    }
    k = 0;
    for (0..n) |q| {
        const qf: f32 = @floatFromInt(q);
        while (z[k + 1] < qf) k += 1;
        const vk: usize = @intCast(v[k]);
        const diff = qf - @as(f32, @floatFromInt(vk));
        d[q] = diff * diff + f[vk];
    }
}

fn distanceToProximity(allocator: std.mem.Allocator, edges: []const u8, w: i32, h: i32, sigma: f32) ?[]f32 {
    const wu: usize = @intCast(w);
    const hu: usize = @intCast(h);
    const n = wu * hu;
    const inf: f32 = 1e12;
    const out = allocator.alloc(f32, n) catch return null;
    var any = false;
    for (0..n) |i| {
        if (edges[i] != 0) {
            out[i] = 0;
            any = true;
        } else {
            out[i] = inf;
        }
    }
    if (!any) {
        @memset(out, 0);
        return out;
    }
    const max_dim = @max(wu, hu);
    const fbuf = allocator.alloc(f32, max_dim) catch {
        allocator.free(out);
        return null;
    };
    defer allocator.free(fbuf);
    const dbuf = allocator.alloc(f32, max_dim) catch {
        allocator.free(out);
        return null;
    };
    defer allocator.free(dbuf);
    const vbuf = allocator.alloc(i32, max_dim) catch {
        allocator.free(out);
        return null;
    };
    defer allocator.free(vbuf);
    const zbuf = allocator.alloc(f32, max_dim + 1) catch {
        allocator.free(out);
        return null;
    };
    defer allocator.free(zbuf);

    // Transform columns.
    for (0..wu) |x| {
        for (0..hu) |y| fbuf[y] = out[y * wu + x];
        edt1d(fbuf[0..hu], dbuf[0..hu], vbuf[0..hu], zbuf[0 .. hu + 1], hu);
        for (0..hu) |y| out[y * wu + x] = dbuf[y];
    }
    // Transform rows.
    for (0..hu) |y| {
        const row = y * wu;
        @memcpy(fbuf[0..wu], out[row .. row + wu]);
        edt1d(fbuf[0..wu], dbuf[0..wu], vbuf[0..wu], zbuf[0 .. wu + 1], wu);
        for (0..wu) |x| {
            out[row + x] = @exp(-@sqrt(dbuf[x]) / sigma);
        }
    }
    return out;
}

fn buildProximityMap(allocator: std.mem.Allocator, gray: []const u8, w: i32, h: i32, scale: f64, lo_th: f32, hi_th: f32) ?[]f32 {
    const ge = computeCannyAndGrad(allocator, gray, w, h, lo_th, hi_th) orelse return null;
    defer allocator.free(ge.edges);
    defer allocator.free(ge.gx);
    defer allocator.free(ge.gy);
    defer allocator.free(ge.mag);
    const sigma: f32 = @floatCast(@max(0.75, 1.5 * scale));
    return distanceToProximity(allocator, ge.edges, w, h, sigma);
}

// -------------------- Frame Outline & Matching --------------------

fn sampleEdgeMean(prox: []const f32, w: i32, h: i32, ox: i32, oy: i32, size: i32, edge_idx: usize) f64 {
    const p0 = frame_outline[edge_idx];
    const p1 = frame_outline[(edge_idx + 1) % 7];
    const sf: f64 = @floatFromInt(size);
    var x0: i32 = @intFromFloat(@round(p0[0] * sf));
    var y0: i32 = @intFromFloat(@round(p0[1] * sf));
    const x1: i32 = @intFromFloat(@round(p1[0] * sf));
    const y1: i32 = @intFromFloat(@round(p1[1] * sf));
    const dx = @abs(x1 - x0);
    const dy = -@as(i32, @intCast(@abs(y1 - y0)));
    const sx: i32 = if (x0 < x1) 1 else -1;
    const sy: i32 = if (y0 < y1) 1 else -1;
    var err: i32 = @as(i32, @intCast(dx)) + dy;
    var sum: f64 = 0;
    var cnt: usize = 0;
    while (true) {
        const px = ox + x0;
        const py = oy + y0;
        if (px >= 0 and px < w and py >= 0 and py < h) {
            sum += prox[@as(usize, @intCast(py)) * @as(usize, @intCast(w)) + @as(usize, @intCast(px))];
            cnt += 1;
        }
        if (x0 == x1 and y0 == y1) break;
        const e2 = 2 * err;
        if (e2 >= dy) {
            err += dy;
            x0 += sx;
        }
        if (e2 <= @as(i32, @intCast(dx))) {
            err += @as(i32, @intCast(dx));
            y0 += sy;
        }
    }
    return if (cnt > 0) sum / @as(f64, @floatFromInt(cnt)) else 0;
}

fn scoreFrameAllSides(prox: []const f32, w: i32, h: i32, ox: i32, oy: i32, size: i32) f64 {
    var sum: f64 = 0;
    for (0..7) |ei| sum += sampleEdgeMean(prox, w, h, ox, oy, size, ei);
    return sum / 7.0;
}

fn countStrongSides(prox: []const f32, w: i32, h: i32, bx: f64, by: f64, bw: f64, _bh: f64, thresh: f64) usize {
    _ = _bh;
    const ox: i32 = @intFromFloat(@round(bx));
    const oy: i32 = @intFromFloat(@round(by));
    const sz: i32 = @intFromFloat(@round(bw));
    var cnt: usize = 0;
    for (0..7) |ei| {
        if (sampleEdgeMean(prox, w, h, ox, oy, sz, ei) >= thresh) cnt += 1;
    }
    return cnt;
}

fn isSeparate(frame: FrameCand, others: []const FrameCand) bool {
    for (others) |o| {
        const dx = frame.cx - o.cx;
        const dy = frame.cy - o.cy;
        const r = 0.45 * @min(frame.bw, o.bw);
        if (dx * dx + dy * dy <= r * r) return false;
    }
    return true;
}

fn distinctFrames(allocator: std.mem.Allocator, frames: []const FrameCand, use_oriented: bool) []FrameCand {
    if (frames.len == 0) return &.{};
    const copy = allocator.dupe(FrameCand, frames) catch return &.{};
    defer allocator.free(copy);
    if (use_oriented) {
        std.sort.block(FrameCand, copy, {}, struct {
            fn desc(_: void, a: FrameCand, b: FrameCand) bool {
                if (a.oriented_score != b.oriented_score) return a.oriented_score > b.oriented_score;
                if (a.cy != b.cy) return a.cy < b.cy;
                return a.cx < b.cx;
            }
        }.desc);
    } else {
        std.sort.block(FrameCand, copy, {}, struct {
            fn desc(_: void, a: FrameCand, b: FrameCand) bool {
                if (a.frame_score != b.frame_score) return a.frame_score > b.frame_score;
                if (a.cy != b.cy) return a.cy < b.cy;
                return a.cx < b.cx;
            }
        }.desc);
    }
    var out: std.ArrayList(FrameCand) = .empty;
    for (copy) |f| {
        if (isSeparate(f, out.items)) out.append(allocator, f) catch break;
    }
    return out.toOwnedSlice(allocator) catch &.{};
}

fn locateFramesFromParts(
    allocator: std.mem.Allocator,
    parts: []const PartHit,
    prox: []const f32,
    w: i32,
    h: i32,
    frame_threshold: f64,
    out: *std.ArrayList(FrameCand),
) void {
    for (parts) |p| {
        const x0 = @max(0, @as(i32, @intFromFloat(@round(p.cx - p.bw * 1.8))));
        const x1 = @min(w, @as(i32, @intFromFloat(@round(p.cx + p.bw * 1.8))));
        const y0 = @max(0, @as(i32, @intFromFloat(@round(p.cy + p.bh * 1.3))));
        const y1 = @min(h, @as(i32, @intFromFloat(@round(p.cy + p.bh * 5.0))));
        const tol_x = @max(2.0, @round(p.bw * 0.15));
        const sz_lo: i32 = @max(10, @as(i32, @intFromFloat(@round(p.bw * 2.15))));
        const sz_hi: i32 = @as(i32, @intFromFloat(@round(p.bw * 2.70)));
        var best: ?FrameCand = null;

        var sz: i32 = sz_lo;
        while (sz <= sz_hi) : (sz += 2) {
            if (sz > x1 - x0 or sz > y1 - y0) continue;
            const ox_min = @max(x0, @as(i32, @intFromFloat(@ceil(p.cx - tol_x - @as(f64, @floatFromInt(sz)) * 0.5))));
            const ox_max = @min(x1 - sz, @as(i32, @intFromFloat(@floor(p.cx + tol_x - @as(f64, @floatFromInt(sz)) * 0.5))));
            if (ox_min > ox_max) continue;
            var oy: i32 = y0;
            while (oy <= y1 - sz) : (oy += 2) {
                var ox: i32 = ox_min;
                while (ox <= ox_max) : (ox += 2) {
                    const score = scoreFrameAllSides(prox, w, h, ox, oy, sz);
                    if (best == null or score > best.?.frame_score) {
                        best = .{
                            .cx = @floatFromInt(ox + @divTrunc(sz, 2)),
                            .cy = @floatFromInt(oy + @divTrunc(sz, 2)),
                            .bx = @floatFromInt(ox),
                            .by = @floatFromInt(oy),
                            .bw = @floatFromInt(sz),
                            .bh = @floatFromInt(sz),
                            .frame_score = score,
                            .has_label = true,
                            .label_cx = p.cx,
                            .label_cy = p.cy,
                        };
                    }
                }
            }
        }
        if (best) |b| {
            if (b.frame_score >= frame_threshold) out.append(allocator, b) catch {};
        }
    }
}

fn matchFrameNear(prox: []const f32, w: i32, h: i32, cx: f64, cy: f64, width: f64, frame_threshold: f64) ?FrameCand {
    const r = 0.75 * width;
    const x0 = @max(0, @as(i32, @intFromFloat(@round(cx - r))));
    const x1 = @min(w, @as(i32, @intFromFloat(@round(cx + r))));
    const y0 = @max(0, @as(i32, @intFromFloat(@round(cy - r))));
    const y1 = @min(h, @as(i32, @intFromFloat(@round(cy + r))));
    if (x0 >= x1 or y0 >= y1) return null;

    const sz_lo: i32 = @max(3, @as(i32, @intFromFloat(@round(0.88 * width))));
    const sz_hi: i32 = @as(i32, @intFromFloat(@round(1.12 * width)));
    const rad = 0.18 * width;
    var best: ?FrameCand = null;

    var sz: i32 = sz_lo;
    while (sz <= sz_hi) : (sz += 2) {
        if (sz > x1 - x0 or sz > y1 - y0) continue;
        const ox_min = @max(x0, @as(i32, @intFromFloat(@ceil(cx - rad - @as(f64, @floatFromInt(sz)) * 0.5))));
        const ox_max = @min(x1 - sz, @as(i32, @intFromFloat(@floor(cx + rad - @as(f64, @floatFromInt(sz)) * 0.5))));
        const oy_min = @max(y0, @as(i32, @intFromFloat(@ceil(cy - rad - @as(f64, @floatFromInt(sz)) * 0.5))));
        const oy_max = @min(y1 - sz, @as(i32, @intFromFloat(@floor(cy + rad - @as(f64, @floatFromInt(sz)) * 0.5))));
        if (ox_min > ox_max or oy_min > oy_max) continue;
        var oy: i32 = oy_min;
        while (oy <= oy_max) : (oy += 2) {
            var ox: i32 = ox_min;
            while (ox <= ox_max) : (ox += 2) {
                const score = scoreFrameAllSides(prox, w, h, ox, oy, sz);
                if (score < frame_threshold) continue;
                if (countStrongSides(prox, w, h, @floatFromInt(ox), @floatFromInt(oy), @floatFromInt(sz), @floatFromInt(sz), 0.50) < 5) continue;
                if (best == null or score > best.?.frame_score) {
                    best = .{
                        .cx = @floatFromInt(ox + @divTrunc(sz, 2)),
                        .cy = @floatFromInt(oy + @divTrunc(sz, 2)),
                        .bx = @floatFromInt(ox),
                        .by = @floatFromInt(oy),
                        .bw = @floatFromInt(sz),
                        .bh = @floatFromInt(sz),
                        .frame_score = score,
                    };
                }
            }
        }
    }
    return best;
}

fn completeRow(allocator: std.mem.Allocator, prox: []const f32, w: i32, h: i32, ends: bool, frames: *std.ArrayList(FrameCand)) void {
    const ordered = allocator.dupe(FrameCand, frames.items) catch return;
    defer allocator.free(ordered);
    std.sort.block(FrameCand, ordered, {}, struct {
        fn asc(_: void, a: FrameCand, b: FrameCand) bool {
            return a.cx < b.cx;
        }
    }.asc);
    const row_tol: f64 = if (ends) 0.2 else 0.25;

    for (ordered, 0..) |left, idx| {
        var right_opt: ?FrameCand = null;
        for (ordered[idx + 1 ..]) |cand| {
            if (!ends and cand.cx <= left.cx) continue;
            if (@abs(cand.cy - left.cy) <= row_tol * (left.bw + cand.bw) * 0.5) {
                right_opt = cand;
                break;
            }
        }
        const right = right_opt orelse continue;
        const width = (left.bw + right.bw) * 0.5;
        const pitch = right.cx - left.cx;
        if (@min(left.bw, right.bw) / @max(left.bw, right.bw) < 0.8) continue;

        if (!ends) {
            if (pitch > 1.6 * width and pitch < 2.6 * width) {
                if (matchFrameNear(prox, w, h, (left.cx + right.cx) * 0.5, (left.cy + right.cy) * 0.5, width, 0.65)) |nf| {
                    if (isSeparate(nf, frames.items)) frames.append(allocator, nf) catch {};
                }
            }
        } else if (pitch >= 0.85 * width and pitch <= 1.35 * width) {
            const dirs = [_]struct { dir: f64, ep: FrameCand }{
                .{ .dir = -1.0, .ep = left },
                .{ .dir = 1.0, .ep = right },
            };
            for (dirs) |d| {
                var blocked = false;
                for (ordered) |f| {
                    if (d.dir * (f.cx - d.ep.cx) > 0 and @abs(f.cy - d.ep.cy) <= 0.2 * (d.ep.bw + f.bw) * 0.5) {
                        blocked = true;
                        break;
                    }
                }
                if (!blocked) {
                    if (matchFrameNear(prox, w, h, d.ep.cx + d.dir * pitch, d.ep.cy, width, 0.65)) |nf| {
                        if (isSeparate(nf, frames.items)) frames.append(allocator, nf) catch {};
                    }
                }
            }
        }
    }
}

fn refineOriented(
    allocator: std.mem.Allocator,
    gray: []const u8,
    w: i32,
    h: i32,
    det: FrameCand,
    scale: f64,
    upscale: bool,
) ?FrameCand {
    const cx = det.cx;
    const cy = det.cy;
    const width = det.bw;
    if (width < 3.0) return null;
    const x0 = @max(0, @as(i32, @intFromFloat(@round(cx - width))));
    const y0 = @max(0, @as(i32, @intFromFloat(@round(cy - width))));
    const x1 = @min(w, @as(i32, @intFromFloat(@round(cx + width))));
    const y1 = @min(h, @as(i32, @intFromFloat(@round(cy + width))));
    const pw0 = x1 - x0;
    const ph0 = y1 - y0;
    if (pw0 < 6 or ph0 < 6) return null;

    const factor: f64 = if (upscale and scale > 0.05) 1.0 / scale else 1.0;
    const pw: i32 = if (upscale) @max(6, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(pw0)) * factor)))) else pw0;
    const ph: i32 = if (upscale) @max(6, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(ph0)) * factor)))) else ph0;

    const patch = allocator.alloc(u8, @as(usize, @intCast(pw)) * @as(usize, @intCast(ph))) catch return null;
    defer allocator.free(patch);
    if (!upscale) {
        for (0..@intCast(ph0)) |yy| {
            const src_off = (@as(usize, @intCast(y0)) + yy) * @as(usize, @intCast(w)) + @as(usize, @intCast(x0));
            @memcpy(patch[yy * @as(usize, @intCast(pw0)) .. (yy + 1) * @as(usize, @intCast(pw0))], gray[src_off .. src_off + @as(usize, @intCast(pw0))]);
        }
    } else {
        // Bilinear upscale of local patch.
        const max_x: f64 = @floatFromInt(pw0 - 1);
        const max_y: f64 = @floatFromInt(ph0 - 1);
        const rx = @as(f64, @floatFromInt(pw0)) / @as(f64, @floatFromInt(pw));
        const ry = @as(f64, @floatFromInt(ph0)) / @as(f64, @floatFromInt(ph));
        for (0..@intCast(ph)) |yy| {
            const sy = @max(0.0, @min(max_y, (@as(f64, @floatFromInt(yy)) + 0.5) * ry - 0.5));
            const sy0: i32 = @intFromFloat(@floor(sy));
            const sy1 = @min(ph0 - 1, sy0 + 1);
            const wy = sy - @floor(sy);
            for (0..@intCast(pw)) |xx| {
                const sx = @max(0.0, @min(max_x, (@as(f64, @floatFromInt(xx)) + 0.5) * rx - 0.5));
                const sx0: i32 = @intFromFloat(@floor(sx));
                const sx1 = @min(pw0 - 1, sx0 + 1);
                const wx = sx - @floor(sx);
                const c00: f64 = @floatFromInt(gray[@as(usize, @intCast(y0 + sy0)) * @as(usize, @intCast(w)) + @as(usize, @intCast(x0 + sx0))]);
                const c10: f64 = @floatFromInt(gray[@as(usize, @intCast(y0 + sy0)) * @as(usize, @intCast(w)) + @as(usize, @intCast(x0 + sx1))]);
                const c01: f64 = @floatFromInt(gray[@as(usize, @intCast(y0 + sy1)) * @as(usize, @intCast(w)) + @as(usize, @intCast(x0 + sx0))]);
                const c11: f64 = @floatFromInt(gray[@as(usize, @intCast(y0 + sy1)) * @as(usize, @intCast(w)) + @as(usize, @intCast(x0 + sx1))]);
                const top = c00 * (1.0 - wx) + c10 * wx;
                const bot = c01 * (1.0 - wx) + c11 * wx;
                patch[yy * @as(usize, @intCast(pw)) + xx] = @intFromFloat(std.math.clamp(top * (1.0 - wy) + bot * wy, 0.0, 255.0));
            }
        }
    }

    const sx_scale = @as(f64, @floatFromInt(pw)) / @as(f64, @floatFromInt(pw0));
    const sy_scale = @as(f64, @floatFromInt(ph)) / @as(f64, @floatFromInt(ph0));
    const sigma: f32 = @floatCast(@max(0.75, 1.5 * scale * factor));

    const ge = computeCannyAndGrad(allocator, patch, pw, ph, 20.0, 50.0) orelse return null;
    defer allocator.free(ge.edges);
    defer allocator.free(ge.gx);
    defer allocator.free(ge.gy);
    defer allocator.free(ge.mag);

    const n = @as(usize, @intCast(pw)) * @as(usize, @intCast(ph));
    const aligned = allocator.alloc(u8, n) catch return null;
    defer allocator.free(aligned);

    var prox_maps: [7]?[]f32 = .{ null, null, null, null, null, null, null };
    defer for (prox_maps) |pm| if (pm) |m| allocator.free(m);

    for (0..7) |ei| {
        const a = frame_outline[ei];
        const b = frame_outline[(ei + 1) % 7];
        const dx: f32 = @floatCast(b[0] - a[0]);
        const dy: f32 = @floatCast(b[1] - a[1]);
        const dlen: f32 = @sqrt(dx * dx + dy * dy);
        for (0..n) |i| {
            if (ge.edges[i] != 0 and @abs(ge.gx[i] * dy - ge.gy[i] * dx) >= 0.75 * dlen * ge.mag[i]) {
                aligned[i] = 255;
            } else {
                aligned[i] = 0;
            }
        }
        prox_maps[ei] = distanceToProximity(allocator, aligned, pw, ph, sigma);
    }
    for (prox_maps) |pm| if (pm == null) return null;

    const local_cy = (cy - @as(f64, @floatFromInt(y0))) * sy_scale;
    const label_x = ((if (det.has_label) det.label_cx else cx) - @as(f64, @floatFromInt(x0))) * sx_scale;

    const sz_lo: i32 = @max(3, @as(i32, @intFromFloat(@round(0.85 * width * factor))));
    const sz_hi: i32 = @as(i32, @intFromFloat(@round(1.15 * width * factor)));
    var best: ?FrameCand = null;

    var sz: i32 = sz_lo;
    while (sz <= sz_hi) : (sz += 2) {
        if (sz > @min(pw, ph)) continue;
        const rx0 = @max(0, @as(i32, @intFromFloat(@ceil(label_x - 0.10 * width * factor - @as(f64, @floatFromInt(sz)) * 0.5))));
        const rx1 = @min(pw - sz, @as(i32, @intFromFloat(@floor(label_x + 0.10 * width * factor - @as(f64, @floatFromInt(sz)) * 0.5))));
        const ry0 = @max(0, @as(i32, @intFromFloat(@ceil(local_cy - 0.30 * width * factor - @as(f64, @floatFromInt(sz)) * 0.5))));
        const ry1 = @min(ph - sz, @as(i32, @intFromFloat(@floor(local_cy + 0.30 * width * factor - @as(f64, @floatFromInt(sz)) * 0.5))));
        if (rx0 > rx1 or ry0 > ry1) continue;
        var oy: i32 = ry0;
        while (oy <= ry1) : (oy += 2) {
            var ox: i32 = rx0;
            while (ox <= rx1) : (ox += 2) {
                var vals: [7]f64 = undefined;
                var sum7: f64 = 0;
                for (0..7) |ei| {
                    vals[ei] = sampleEdgeMean(prox_maps[ei].?, pw, ph, ox, oy, sz, ei);
                    sum7 += vals[ei];
                }
                std.sort.block(f64, &vals, {}, std.sort.asc(f64));
                const mean7 = sum7 / 7.0;
                const mean5 = (vals[2] + vals[3] + vals[4] + vals[5] + vals[6]) / 5.0;
                const score = 0.7 * mean7 + 0.3 * mean5;
                if (best == null or score > best.?.oriented_score) {
                    var cand = det;
                    cand.cx = @as(f64, @floatFromInt(x0)) + (@as(f64, @floatFromInt(ox)) + @as(f64, @floatFromInt(sz)) * 0.5) / sx_scale;
                    cand.cy = @as(f64, @floatFromInt(y0)) + (@as(f64, @floatFromInt(oy)) + @as(f64, @floatFromInt(sz)) * 0.5) / sy_scale;
                    cand.bx = @as(f64, @floatFromInt(x0)) + @as(f64, @floatFromInt(ox)) / sx_scale;
                    cand.by = @as(f64, @floatFromInt(y0)) + @as(f64, @floatFromInt(oy)) / sy_scale;
                    cand.bw = @as(f64, @floatFromInt(sz)) / sx_scale;
                    cand.bh = @as(f64, @floatFromInt(sz)) / sy_scale;
                    cand.oriented_score = score;
                    best = cand;
                }
            }
        }
    }
    return best;
}
