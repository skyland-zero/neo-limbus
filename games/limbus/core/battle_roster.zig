//! In-battle living Sinner portrait counter (ported from AALC `core/pseudo_solo.py`).
//!
//! Each surviving Sinner on the bottom command row displays a circular sanity/level
//! badge (blue circle on current UI, orange fallback on older UI). Dead Sinners are
//! removed from the row entirely, so counting validated badge components + checking
//! inner avatar contrast gives a locale-independent, OCR-free survivor count.

const std = @import("std");

pub const max_badges: usize = 12;

pub const Hsv = struct { h: u8, s: u8, v: u8 };

pub const HsvRange = struct {
    name: []const u8,
    h_lo: u8,
    s_lo: u8,
    v_lo: u8,
    h_hi: u8,
    s_hi: u8,
    v_hi: u8,
};

pub const anim_range = HsvRange{
    .name = "anim_blue",
    .h_lo = 90,
    .s_lo = 100,
    .v_lo = 120,
    .h_hi = 135,
    .s_hi = 255,
    .v_hi = 255,
};

pub const badge_ranges = [_]HsvRange{
    .{ .name = "blue", .h_lo = 100, .s_lo = 80, .v_lo = 40, .h_hi = 118, .s_hi = 255, .v_hi = 255 },
    .{ .name = "orange", .h_lo = 8, .s_lo = 120, .v_lo = 120, .h_hi = 22, .s_hi = 255, .v_hi = 255 },
};

pub const Result = struct {
    /// Confirmed living count, or null if frame is animated / obscured / invalid.
    live_count: ?u8 = null,
    /// Matched color range ("blue" | "orange" | "").
    color: []const u8 = "",
    /// Reason string ("ok" | "animation_overlay" | "no_badge" | "slot_unknown" | "more_than_selected" | ...).
    reason: []const u8 = "unknown",
    /// X centers of validated living badges (len == center_count).
    centers: [max_badges]f32 = @splat(0),
    center_count: u8 = 0,
    width: i32 = 0,
    height: i32 = 0,
    blue_ratio: f32 = 0,
};

/// OpenCV-compatible RGB -> HSV conversion (H in [0,179], S in [0,255], V in [0,255]).
pub fn rgbToHsv(r: u8, g: u8, b: u8) Hsv {
    const rf: f32 = @floatFromInt(r);
    const gf: f32 = @floatFromInt(g);
    const bf: f32 = @floatFromInt(b);
    const cmax = @max(rf, @max(gf, bf));
    const cmin = @min(rf, @min(gf, bf));
    const diff = cmax - cmin;

    const v: u8 = @intFromFloat(@round(cmax));
    if (cmax <= 0.0) return .{ .h = 0, .s = 0, .v = 0 };
    const s: u8 = @intFromFloat(@round((diff / cmax) * 255.0));
    if (diff <= 0.0) return .{ .h = 0, .s = s, .v = v };

    var h_deg: f32 = 0.0;
    if (cmax == rf) {
        h_deg = 60.0 * ((gf - bf) / diff);
    } else if (cmax == gf) {
        h_deg = 60.0 * ((bf - rf) / diff + 2.0);
    } else {
        h_deg = 60.0 * ((rf - gf) / diff + 4.0);
    }
    if (h_deg < 0.0) h_deg += 360.0;
    const h_half = @round(h_deg * 0.5);
    const h_int: i32 = @mod(@as(i32, @intFromFloat(h_half)), 180);
    return .{ .h = @intCast(h_int), .s = s, .v = v };
}

fn inRange(hsv: Hsv, range: HsvRange) bool {
    return hsv.h >= range.h_lo and hsv.h <= range.h_hi and
        hsv.s >= range.s_lo and hsv.s <= range.s_hi and
        hsv.v >= range.v_lo and hsv.v <= range.v_hi;
}

const Component = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    area: u32,
};

fn scanComponents(
    alloc: std.mem.Allocator,
    mask: []const u8,
    mw: usize,
    mh: usize,
    out_largest: ?*Component,
    out_list: ?*std.ArrayList(Component),
) !u32 {
    if (mw == 0 or mh == 0) return 0;
    const visited = try alloc.alloc(u8, mw * mh);
    defer alloc.free(visited);
    @memset(visited, 0);

    var queue: std.ArrayList(u32) = .empty;
    defer queue.deinit(alloc);

    var largest_area: u32 = 0;
    var largest: Component = .{ .x = 0, .y = 0, .w = 0, .h = 0, .area = 0 };

    const dirs = [_][2]i32{
        .{ -1, -1 }, .{ 0, -1 }, .{ 1, -1 },
        .{ -1, 0 },  .{ 1, 0 },  .{ -1, 1 },
        .{ 0, 1 },   .{ 1, 1 },
    };

    for (0..mh) |sy| {
        for (0..mw) |sx| {
            const si = sy * mw + sx;
            if (mask[si] == 0 or visited[si] != 0) continue;
            visited[si] = 1;
            queue.clearRetainingCapacity();
            try queue.append(alloc, @intCast(si));

            var min_x: i32 = @intCast(sx);
            var max_x: i32 = @intCast(sx);
            var min_y: i32 = @intCast(sy);
            var max_y: i32 = @intCast(sy);
            var area: u32 = 0;
            var head: usize = 0;

            while (head < queue.items.len) : (head += 1) {
                const idx = queue.items[head];
                const cy: i32 = @intCast(idx / @as(u32, @intCast(mw)));
                const cx: i32 = @intCast(idx % @as(u32, @intCast(mw)));
                area += 1;
                if (cx < min_x) min_x = cx;
                if (cx > max_x) max_x = cx;
                if (cy < min_y) min_y = cy;
                if (cy > max_y) max_y = cy;

                for (dirs) |d| {
                    const nx = cx + d[0];
                    const ny = cy + d[1];
                    if (nx < 0 or ny < 0 or nx >= @as(i32, @intCast(mw)) or ny >= @as(i32, @intCast(mh))) continue;
                    const ni = @as(usize, @intCast(ny)) * mw + @as(usize, @intCast(nx));
                    if (mask[ni] != 0 and visited[ni] == 0) {
                        visited[ni] = 1;
                        try queue.append(alloc, @intCast(ni));
                    }
                }
            }

            const comp = Component{
                .x = min_x,
                .y = min_y,
                .w = max_x - min_x + 1,
                .h = max_y - min_y + 1,
                .area = area,
            };
            if (area > largest_area) {
                largest_area = area;
                largest = comp;
            }
            if (out_list) |list| {
                try list.append(alloc, comp);
            }
        }
    }

    if (out_largest) |dst| dst.* = largest;
    return largest_area;
}

fn clampRound(val: f64, lo: i32, hi: i32) i32 {
    const r: i32 = @intFromFloat(@round(val));
    return @max(lo, @min(hi, r));
}

pub fn detectAnimationOverlay(alloc: std.mem.Allocator, bgra: []const u8, w: i32, h: i32, out_ratio: *f32) !bool {
    const fw: usize = @intCast(w);
    const x1 = clampRound(@as(f64, @floatFromInt(w)) * 0.20, 0, w);
    const y1 = clampRound(@as(f64, @floatFromInt(h)) * 0.15, 0, h);
    const x2 = clampRound(@as(f64, @floatFromInt(w)) * 0.80, x1, w);
    const y2 = clampRound(@as(f64, @floatFromInt(h)) * 0.75, y1, h);
    const rw: usize = @intCast(x2 - x1);
    const rh: usize = @intCast(y2 - y1);
    if (rw == 0 or rh == 0) {
        out_ratio.* = 0;
        return false;
    }

    // Downsample by 2 for fast overlay scanning while keeping threshold identical in ratio.
    const sw: usize = (rw + 1) / 2;
    const sh: usize = (rh + 1) / 2;
    const mask = try alloc.alloc(u8, sw * sh);
    defer alloc.free(mask);
    @memset(mask, 0);

    var blue_pixels: usize = 0;
    for (0..sh) |dy| {
        const sy = @as(usize, @intCast(y1)) + dy * 2;
        const row = bgra[sy * fw * 4 ..];
        for (0..sw) |dx| {
            const sx = @as(usize, @intCast(x1)) + dx * 2;
            const o = sx * 4;
            const hsv = rgbToHsv(row[o + 2], row[o + 1], row[o]);
            if (inRange(hsv, anim_range)) {
                mask[dy * sw + dx] = 1;
                blue_pixels += 1;
            }
        }
    }
    const sampled_area = sw * sh;
    const ratio: f64 = @as(f64, @floatFromInt(blue_pixels)) / @as(f64, @floatFromInt(sampled_area));
    out_ratio.* = @floatCast(ratio);
    if (ratio < 0.05) return false;

    const largest_sub = try scanComponents(alloc, mask, sw, sh, null, null);
    const largest_est = largest_sub * 4;
    const roi_area = rw * rh;
    const min_comp = @max(@as(usize, 20_000), @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(roi_area)) * 0.05))));
    return largest_est >= min_comp;
}

fn validateAvatarContrast(bgra: []const u8, w: i32, h: i32, center_x: f32) bool {
    const fw: usize = @intCast(w);
    const scale: f64 = @as(f64, @floatFromInt(h)) / 1440.0;
    const inner_y1 = clampRound(@as(f64, @floatFromInt(h)) * 0.89, 0, h);
    const inner_y2 = clampRound(@as(f64, @floatFromInt(h)) * 0.94, inner_y1, h);
    const half_w: i32 = @max(10, clampRound(31.0 * scale, 10, 128));
    const cx: i32 = @intFromFloat(@round(center_x));
    const inner_x1 = @max(0, cx - half_w);
    const inner_x2 = @min(w, cx + half_w + 1);
    if (inner_x2 <= inner_x1 or inner_y2 <= inner_y1) return false;

    var count: usize = 0;
    var sum: f64 = 0;
    var sum_sq: f64 = 0;
    var seen_v: [256]bool = @splat(false);
    var unique_v: usize = 0;

    var y = inner_y1;
    while (y < inner_y2) : (y += 1) {
        const row = bgra[@as(usize, @intCast(y)) * fw * 4 ..];
        var x = inner_x1;
        while (x < inner_x2) : (x += 1) {
            const o = @as(usize, @intCast(x)) * 4;
            const v = @max(row[o + 2], @max(row[o + 1], row[o]));
            const vf: f64 = @floatFromInt(v);
            sum += vf;
            sum_sq += vf * vf;
            count += 1;
            if (!seen_v[v]) {
                seen_v[v] = true;
                unique_v += 1;
            }
        }
    }
    if (count == 0) return false;
    const mean = sum / @as(f64, @floatFromInt(count));
    const variance = @max(0.0, (sum_sq / @as(f64, @floatFromInt(count))) - mean * mean);
    const std_dev = @sqrt(variance);
    return std_dev >= 45.0 and unique_v >= 32;
}

fn scanColor(alloc: std.mem.Allocator, bgra: []const u8, w: i32, h: i32, range: HsvRange, max_allowed: usize) !Result {
    const fw: usize = @intCast(w);
    const y1 = clampRound(@as(f64, @floatFromInt(h)) * 0.90, 0, h);
    const y2 = clampRound(@as(f64, @floatFromInt(h)) * 0.995, y1, h);
    const x1 = clampRound(@as(f64, @floatFromInt(w)) * 0.18, 0, w);
    const x2 = clampRound(@as(f64, @floatFromInt(w)) * 0.90, x1, w);
    const rw: usize = @intCast(x2 - x1);
    const rh: usize = @intCast(y2 - y1);
    if (rw == 0 or rh == 0) {
        return .{ .reason = "empty_roi", .color = range.name, .width = w, .height = h };
    }

    const mask = try alloc.alloc(u8, rw * rh);
    defer alloc.free(mask);
    @memset(mask, 0);

    const col_proj = try alloc.alloc(u32, rw);
    defer alloc.free(col_proj);
    @memset(col_proj, 0);

    for (0..rh) |ry| {
        const sy = @as(usize, @intCast(y1)) + ry;
        const row = bgra[sy * fw * 4 ..];
        for (0..rw) |rx| {
            const sx = @as(usize, @intCast(x1)) + rx;
            const o = sx * 4;
            const hsv = rgbToHsv(row[o + 2], row[o + 1], row[o]);
            if (inRange(hsv, range)) {
                mask[ry * rw + rx] = 1;
                col_proj[rx] += 1;
            }
        }
    }

    const badge_scale: f64 = @as(f64, @floatFromInt(h)) / 1080.0;
    const min_h: i32 = @max(16, clampRound(30.0 * badge_scale, 16, 200));
    const min_w: i32 = @max(18, clampRound(28.0 * badge_scale, 18, 200));
    const min_area: u32 = @max(180, @as(u32, @intFromFloat(@round(500.0 * badge_scale * badge_scale))));
    const max_side: i32 = @max(32, clampRound(65.0 * badge_scale, 32, 300));

    var accepted_centers: [max_badges]f32 = @splat(0);
    var accepted_count: usize = 0;
    var comps: std.ArrayList(Component) = .empty;
    defer comps.deinit(alloc);

    var rx: usize = 0;
    while (rx < rw) {
        if (col_proj[rx] < 10) {
            rx += 1;
            continue;
        }
        const run_start = rx;
        while (rx < rw and col_proj[rx] >= 10) : (rx += 1) {}
        const run_w = rx - run_start;
        if (run_w == 0) continue;

        const run_mask = try alloc.alloc(u8, run_w * rh);
        defer alloc.free(run_mask);
        for (0..rh) |ry| {
            @memcpy(run_mask[ry * run_w ..][0..run_w], mask[ry * rw + run_start ..][0..run_w]);
        }

        comps.clearRetainingCapacity();
        _ = try scanComponents(alloc, run_mask, run_w, rh, null, &comps);
        for (comps.items) |c| {
            if (c.w < min_w or c.h < min_h) continue;
            if (c.area < min_area) continue;
            if (c.w > max_side or c.h > max_side) continue;
            const aspect: f64 = @as(f64, @floatFromInt(c.w)) / @as(f64, @floatFromInt(@max(c.h, 1)));
            if (aspect < 0.80 or aspect > 1.25) continue;

            const left: f32 = @floatFromInt(x1 + @as(i32, @intCast(run_start)) + c.x);
            const right: f32 = left + @as(f32, @floatFromInt(c.w));
            const cx = (left + right - 1.0) * 0.5;
            if (accepted_count >= max_badges) {
                return .{ .reason = "more_than_selected", .color = range.name, .width = w, .height = h };
            }
            accepted_centers[accepted_count] = cx;
            accepted_count += 1;
        }
    }

    if (accepted_count == 0) {
        return .{ .reason = "no_badge", .color = range.name, .width = w, .height = h };
    }
    if (accepted_count > max_allowed) {
        return .{ .reason = "more_than_selected", .color = range.name, .width = w, .height = h };
    }

    // Validate inner portrait contrast above each accepted badge center.
    for (0..accepted_count) |i| {
        if (!validateAvatarContrast(bgra, w, h, accepted_centers[i])) {
            return .{ .reason = "slot_unknown", .color = range.name, .width = w, .height = h };
        }
    }

    return .{
        .live_count = @intCast(accepted_count),
        .color = range.name,
        .reason = "ok",
        .centers = accepted_centers,
        .center_count = @intCast(accepted_count),
        .width = w,
        .height = h,
    };
}

/// Main entry point: inspect a tightly-packed BGRA frame for living Sinner portraits.
pub fn detectLivePortraits(alloc: std.mem.Allocator, bgra: []const u8, w: i32, h: i32, max_count: u8) !Result {
    if (w < 64 or h < 64 or bgra.len < @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4) {
        return .{ .reason = "invalid_frame", .width = w, .height = h };
    }
    const max_allowed: usize = @min(@as(usize, max_count), max_badges);
    if (max_allowed == 0) {
        return .{ .reason = "invalid_max_count", .width = w, .height = h };
    }

    var blue_ratio: f32 = 0;
    if (try detectAnimationOverlay(alloc, bgra, w, h, &blue_ratio)) {
        return .{
            .reason = "animation_overlay",
            .width = w,
            .height = h,
            .blue_ratio = blue_ratio,
        };
    }

    var first_failure: ?Result = null;
    for (badge_ranges) |range| {
        var r = try scanColor(alloc, bgra, w, h, range, max_allowed);
        r.blue_ratio = blue_ratio;
        if (r.live_count != null) return r;
        if (first_failure == null) first_failure = r;
    }
    return first_failure orelse .{ .reason = "unknown", .width = w, .height = h, .blue_ratio = blue_ratio };
}

pub const SlotKind = enum(u8) {
    alive,
    empty_extra,
    unknown,

    pub fn label(self: SlotKind) []const u8 {
        return switch (self) {
            .alive => "alive",
            .empty_extra => "empty_extra",
            .unknown => "unknown",
        };
    }

    pub fn shortTag(self: SlotKind) u8 {
        return switch (self) {
            .alive => 'A',
            .empty_extra => 'E',
            .unknown => 'U',
        };
    }
};

pub const SlotDiag = struct {
    cx: f32 = 0,
    kind: SlotKind = .unknown,
    hp_org: u32 = 0,
    hp_hi: u32 = 0,
    sp_wh: u32 = 0,
    mean_sat: f32 = 0,
    luma_std: f32 = 0,
    avatar_sig: [16]u8 = @splat(0),
    sig_valid: bool = false,
};

pub const SlotResult = struct {
    /// Number of living action slots (a sinner with extra slots appears multiple times).
    live_count: ?u8 = null,
    /// Number of unique living sinners after merging duplicate action slots.
    unique_alive: ?u8 = null,
    slot_count: u8 = 0,
    extra_count: u8 = 0,
    unknown_count: u8 = 0,
    reason: []const u8 = "unknown",
    width: i32 = 0,
    height: i32 = 0,
    slots: [max_badges]SlotDiag = @splat(.{}),
};

fn countDiff(a: u32, b: u32) u32 {
    return if (a > b) a - b else b - a;
}

fn countsNear(a: u32, b: u32) bool {
    const mx = @max(a, b);
    const tol = @max(@as(u32, 24), mx / 8);
    return countDiff(a, b) <= tol;
}

fn sameSinnerSlot(a: SlotDiag, b: SlotDiag) bool {
    if (!a.sig_valid or !b.sig_valid) return false;
    if (!countsNear(a.hp_org, b.hp_org) or !countsNear(a.hp_hi, b.hp_hi) or !countsNear(a.sp_wh, b.sp_wh)) return false;
    var total_diff: u32 = 0;
    for (a.avatar_sig, b.avatar_sig) |pa, pb| {
        total_diff += @as(u32, @intCast(if (pa > pb) pa - pb else pb - pa));
    }
    return total_diff <= 16 * 14;
}

/// Anchor-relative per-slot classifier (sanity-color independent).
/// Classifies each bottom command-row hexagon at `centers[i]` (`cy = center_y`, or `0.922 * h` if <= 0)
/// into `alive` (has HP digits / white SP digits), `empty_extra` (dead-ally extra action slot), or `unknown`.
pub fn classifySlots(bgra: []const u8, w: i32, h: i32, centers: []const f32, center_y: f32, max_count: u8) SlotResult {
    if (w < 64 or h < 64 or bgra.len < @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4) {
        return .{ .reason = "invalid_frame", .width = w, .height = h };
    }
    if (centers.len == 0 or centers.len > max_badges) {
        return .{ .reason = "invalid_slot_count", .width = w, .height = h };
    }
    const max_allowed: usize = @min(@as(usize, max_count), max_badges);
    if (max_allowed == 0) {
        return .{ .reason = "invalid_max_count", .width = w, .height = h };
    }

    const fw: usize = @intCast(w);
    const s: f64 = @as(f64, @floatFromInt(h)) / 1080.0;
    const area_s: f64 = s * s;
    const cy_f: f64 = if (center_y > 0) @as(f64, center_y) else @as(f64, @floatFromInt(h)) * 0.922;

    const thr_hp_org_alive: u32 = @intFromFloat(@max(1.0, @round(220.0 * area_s)));
    const thr_hp_hi_alive: u32 = @intFromFloat(@max(1.0, @round(300.0 * area_s)));
    const thr_hp_hi_solo_override: u32 = @intFromFloat(@max(1.0, @round(360.0 * area_s)));
    const thr_hp_hi_min_with_sp: u32 = @intFromFloat(@max(1.0, @round(120.0 * area_s)));
    const thr_sp_wh_alive: u32 = @intFromFloat(@max(1.0, @round(40.0 * area_s)));
    const thr_sp_wh_strong: u32 = @intFromFloat(@max(1.0, @round(70.0 * area_s)));
    const thr_hp_org_empty: u32 = @intFromFloat(@max(1.0, @round(180.0 * area_s)));
    const thr_hp_hi_empty: u32 = @intFromFloat(@max(1.0, @round(240.0 * area_s)));
    const thr_sp_wh_empty: u32 = @intFromFloat(@max(1.0, @round(12.0 * area_s)));

    var out: SlotResult = .{
        .slot_count = @intCast(centers.len),
        .width = w,
        .height = h,
    };

    var alive_n: usize = 0;
    var extra_n: usize = 0;
    var unknown_n: usize = 0;

    for (centers, 0..) |cx_raw, i| {
        const cx_f: f64 = @floatCast(cx_raw);
        var diag: SlotDiag = .{ .cx = cx_raw };

        // Bottom-left HP digits box: [cx - 46s, cx - 4s], [cy + 18s, cy + 54s]
        // Inset from outer hexagon edge so glowing orange borders on empty extra slots stay well under empty thresholds.
        const hx1 = clampRound(cx_f - 46.0 * s, 0, w);
        const hx2 = clampRound(cx_f - 4.0 * s, hx1, w);
        const hy1 = clampRound(cy_f + 18.0 * s, 0, h);
        const hy2 = clampRound(cy_f + 54.0 * s, hy1, h);
        var y = hy1;
        while (y < hy2) : (y += 1) {
            const row = bgra[@as(usize, @intCast(y)) * fw * 4 ..];
            var x = hx1;
            while (x < hx2) : (x += 1) {
                const o = @as(usize, @intCast(x)) * 4;
                const b: i32 = row[o];
                const g: i32 = row[o + 1];
                const r: i32 = row[o + 2];
                if (r >= 170 and g >= 40 and g <= 190 and b <= 90 and (r - b) >= 100) {
                    diag.hp_org += 1;
                }
                if (r >= 150 or g >= 150 or b >= 150) {
                    diag.hp_hi += 1;
                }
            }
        }

        // Bottom-right SP digits box: [cx + 4s, cx + 48s], [cy + 15s, cy + 55s]
        // Neutral white pixels match +45 (blue), 0 (grey), and -45 (purple/red) sanity orbs alike.
        const sx1 = clampRound(cx_f + 4.0 * s, 0, w);
        const sx2 = clampRound(cx_f + 48.0 * s, sx1, w);
        const sy1 = clampRound(cy_f + 15.0 * s, 0, h);
        const sy2 = clampRound(cy_f + 55.0 * s, sy1, h);
        y = sy1;
        while (y < sy2) : (y += 1) {
            const row = bgra[@as(usize, @intCast(y)) * fw * 4 ..];
            var x = sx1;
            while (x < sx2) : (x += 1) {
                const o = @as(usize, @intCast(x)) * 4;
                const b: i32 = row[o];
                const g: i32 = row[o + 1];
                const r: i32 = row[o + 2];
                const mx = @max(r, @max(g, b));
                const mn = @min(r, @min(g, b));
                if (r >= 180 and g >= 180 and b >= 180 and (mx - mn) <= 45) {
                    diag.sp_wh += 1;
                }
            }
        }

        // Inner portrait diagnostics box: [cx - 28s, cx + 28s], [cy - 25s, cy + 35s]
        const px1 = clampRound(cx_f - 28.0 * s, 0, w);
        const px2 = clampRound(cx_f + 28.0 * s, px1, w);
        const py1 = clampRound(cy_f - 25.0 * s, 0, h);
        const py2 = clampRound(cy_f + 35.0 * s, py1, h);
        var p_cnt: usize = 0;
        var sum_sat: f64 = 0;
        var sum_l: f64 = 0;
        var sum_l2: f64 = 0;
        var grid_sum: [16]f64 = @splat(0);
        var grid_cnt: [16]u32 = @splat(0);
        const pw: usize = @intCast(@max(1, px2 - px1));
        const ph: usize = @intCast(@max(1, py2 - py1));
        y = py1;
        while (y < py2) : (y += 1) {
            const row = bgra[@as(usize, @intCast(y)) * fw * 4 ..];
            const gy: usize = @min(3, @as(usize, @intCast(y - py1)) * 4 / ph);
            var x = px1;
            while (x < px2) : (x += 1) {
                const o = @as(usize, @intCast(x)) * 4;
                const bf: f64 = @floatFromInt(row[o]);
                const gf: f64 = @floatFromInt(row[o + 1]);
                const rf: f64 = @floatFromInt(row[o + 2]);
                const mx = @max(rf, @max(gf, bf));
                const mn = @min(rf, @min(gf, bf));
                const luma = 0.299 * rf + 0.587 * gf + 0.114 * bf;
                sum_sat += if (mx > 0.0) (mx - mn) / mx else 0.0;
                sum_l += luma;
                sum_l2 += luma * luma;
                p_cnt += 1;
                const gx: usize = @min(3, @as(usize, @intCast(x - px1)) * 4 / pw);
                grid_sum[gy * 4 + gx] += luma;
                grid_cnt[gy * 4 + gx] += 1;
            }
        }
        if (p_cnt > 0) {
            const n: f64 = @floatFromInt(p_cnt);
            const ml = sum_l / n;
            diag.mean_sat = @floatCast(sum_sat / n);
            diag.luma_std = @floatCast(@sqrt(@max(0.0, (sum_l2 / n) - ml * ml)));
            for (0..16) |k| {
                if (grid_cnt[k] > 0) {
                    const avg = grid_sum[k] / @as(f64, @floatFromInt(grid_cnt[k]));
                    diag.avatar_sig[k] = @intFromFloat(std.math.clamp(@round(avg), 0.0, 255.0));
                }
            }
            // Uniform frames (e.g. synthetic tests / fade overlays) must not merge different sinners.
            diag.sig_valid = diag.luma_std >= 10.0;
        }

        const alive_hp_strong = (diag.hp_org >= thr_hp_org_alive) or (diag.hp_hi >= thr_hp_hi_alive);
        const alive_sp_strong = (diag.sp_wh >= thr_sp_wh_alive);
        const empty_hp_weak = (diag.hp_org <= thr_hp_org_empty) and (diag.hp_hi <= thr_hp_hi_empty);
        const empty_sp_weak = (diag.sp_wh <= thr_sp_wh_empty);

        if ((alive_hp_strong and alive_sp_strong) or
            (diag.hp_hi >= thr_hp_hi_solo_override) or
            (diag.sp_wh >= thr_sp_wh_strong and diag.hp_hi >= thr_hp_hi_min_with_sp))
        {
            diag.kind = .alive;
            alive_n += 1;
        } else if (empty_hp_weak and empty_sp_weak) {
            diag.kind = .empty_extra;
            extra_n += 1;
        } else {
            diag.kind = .unknown;
            unknown_n += 1;
        }
        out.slots[i] = diag;
    }

    out.extra_count = @intCast(extra_n);
    out.unknown_count = @intCast(unknown_n);
    if (unknown_n > 0) {
        out.reason = "slot_unknown";
        return out;
    }
    if (alive_n == 0) {
        out.reason = "no_alive_slot";
        return out;
    }
    if (alive_n > max_allowed) {
        out.reason = "more_than_selected";
        return out;
    }
    var reps: [max_badges]SlotDiag = undefined;
    var rep_n: usize = 0;
    for (out.slots[0..centers.len]) |sl| {
        if (sl.kind != .alive) continue;
        var duplicate = false;
        for (reps[0..rep_n]) |rep| {
            if (sameSinnerSlot(sl, rep)) {
                duplicate = true;
                break;
            }
        }
        if (!duplicate) {
            reps[rep_n] = sl;
            rep_n += 1;
        }
    }
    out.live_count = @intCast(alive_n);
    out.unique_alive = @intCast(@max(@as(usize, 1), rep_n));
    out.reason = "ok";
    return out;
}

test "rgbToHsv matches OpenCV hue/sat/val scale" {
    const pure_red = rgbToHsv(255, 0, 0);
    try std.testing.expectEqual(@as(u8, 0), pure_red.h);
    try std.testing.expectEqual(@as(u8, 255), pure_red.s);
    try std.testing.expectEqual(@as(u8, 255), pure_red.v);

    const sanity_blue = rgbToHsv(40, 120, 220);
    try std.testing.expect(sanity_blue.h >= 100 and sanity_blue.h <= 118);
    try std.testing.expect(sanity_blue.s >= 80);
}

test "detectLivePortraits counts two synthetic blue badges with textured avatars" {
    const testing = std.testing;
    const w: i32 = 1920;
    const h: i32 = 1080;
    const fw: usize = @intCast(w);
    const bgra = try testing.allocator.alloc(u8, fw * @as(usize, @intCast(h)) * 4);
    defer testing.allocator.free(bgra);
    @memset(bgra, 0);

    // Draw two circular blue sanity badges (diameter 40px) at x=620 and x=1060, y=1010..1050.
    const centers = [_]i32{ 620, 1060 };
    for (centers) |cx| {
        var y: i32 = 1010;
        while (y < 1050) : (y += 1) {
            var x: i32 = cx - 20;
            while (x < cx + 20) : (x += 1) {
                const dx = x - cx;
                const dy = y - 1030;
                if (dx * dx + dy * dy <= 20 * 20) {
                    const o = (@as(usize, @intCast(y)) * fw + @as(usize, @intCast(x))) * 4;
                    bgra[o] = 220;
                    bgra[o + 1] = 120;
                    bgra[o + 2] = 40;
                    bgra[o + 3] = 255;
                }
            }
        }
        // Fill textured inner portrait region above badge (y=961..1015) so v_std >= 45 & unique >= 32.
        var ay: i32 = 961;
        while (ay < 1015) : (ay += 1) {
            var ax: i32 = cx - 24;
            while (ax < cx + 24) : (ax += 1) {
                const o = (@as(usize, @intCast(ay)) * fw + @as(usize, @intCast(ax))) * 4;
                const v: u8 = @intCast(@mod((ax * 7 + ay * 13), 255));
                bgra[o] = v;
                bgra[o + 1] = v;
                bgra[o + 2] = v;
                bgra[o + 3] = 255;
            }
        }
    }

    const res = try detectLivePortraits(testing.allocator, bgra, w, h, 7);
    try testing.expectEqual(@as(?u8, 2), res.live_count);
    try testing.expectEqualStrings("blue", res.color);
    try testing.expectEqualStrings("ok", res.reason);
    try testing.expectEqual(@as(u8, 2), res.center_count);
}

test "detectLivePortraits rejects animation veil overlay" {
    const testing = std.testing;
    const w: i32 = 640;
    const h: i32 = 360;
    const fw: usize = @intCast(w);
    const bgra = try testing.allocator.alloc(u8, fw * @as(usize, @intCast(h)) * 4);
    defer testing.allocator.free(bgra);
    @memset(bgra, 0);

    // Paint bright blue veil across center ROI (x=128..512, y=54..270).
    var y: i32 = 54;
    while (y < 270) : (y += 1) {
        var x: i32 = 128;
        while (x < 512) : (x += 1) {
            const o = (@as(usize, @intCast(y)) * fw + @as(usize, @intCast(x))) * 4;
            bgra[o] = 240;
            bgra[o + 1] = 140;
            bgra[o + 2] = 20;
            bgra[o + 3] = 255;
        }
    }

    const res = try detectLivePortraits(testing.allocator, bgra, w, h, 7);
    try testing.expectEqual(@as(?u8, null), res.live_count);
    try testing.expectEqualStrings("animation_overlay", res.reason);
}

fn fillRectBgra(bgra: []u8, fw: usize, x1: usize, y1: usize, x2: usize, y2: usize, r: u8, g: u8, b: u8) void {
    var y = y1;
    while (y < y2) : (y += 1) {
        var x = x1;
        while (x < x2) : (x += 1) {
            const o = (y * fw + x) * 4;
            bgra[o] = b;
            bgra[o + 1] = g;
            bgra[o + 2] = r;
            bgra[o + 3] = 255;
        }
    }
}

test "classifySlots counts alive Sinners independent of SP orb color" {
    const testing = std.testing;
    const w: i32 = 1920;
    const h: i32 = 1080;
    const fw: usize = @intCast(w);
    const bgra = try testing.allocator.alloc(u8, fw * @as(usize, @intCast(h)) * 4);
    defer testing.allocator.free(bgra);
    @memset(bgra, 30);

    // Slot 1 (cx=668): alive with blue +45 SP orb + orange HP digits
    fillRectBgra(bgra, fw, 668 - 40, 1020, 668 - 10, 1040, 240, 110, 20); // hp_org = 600
    fillRectBgra(bgra, fw, 668 + 8, 1015, 668 + 40, 1045, 40, 110, 220); // blue orb
    fillRectBgra(bgra, fw, 668 + 16, 1022, 668 + 30, 1036, 240, 240, 240); // white digits = 196

    // Slot 2 & 3 (cx=790, 911): dark brown empty extra slots (no white digits)
    fillRectBgra(bgra, fw, 790 - 30, 975, 790 + 30, 1040, 100, 60, 30);
    fillRectBgra(bgra, fw, 911 - 30, 975, 911 + 30, 1040, 100, 60, 30);

    // Slot 4 (cx=1033): alive with PURPLE -45 negative SP orb + orange HP digits
    fillRectBgra(bgra, fw, 1033 - 40, 1020, 1033 - 12, 1040, 240, 110, 20); // hp_org = 560
    fillRectBgra(bgra, fw, 1033 + 8, 1015, 1033 + 40, 1045, 140, 40, 190); // purple orb
    fillRectBgra(bgra, fw, 1033 + 16, 1022, 1033 + 30, 1036, 235, 230, 240); // white digits = 196

    // Slot 5 (cx=1154): shadowed empty extra slot
    fillRectBgra(bgra, fw, 1154 - 30, 975, 1154 + 30, 1040, 70, 50, 35);

    const centers = [_]f32{ 668, 790, 911, 1033, 1154 };
    const res = classifySlots(bgra, w, h, &centers, 995.5, 7);
    try testing.expectEqual(@as(?u8, 2), res.live_count);
    try testing.expectEqual(@as(u8, 5), res.slot_count);
    try testing.expectEqual(@as(u8, 3), res.extra_count);
    try testing.expectEqual(@as(u8, 0), res.unknown_count);
    try testing.expectEqualStrings("ok", res.reason);
    try testing.expectEqual(SlotKind.alive, res.slots[0].kind);
    try testing.expectEqual(SlotKind.empty_extra, res.slots[1].kind);
    try testing.expectEqual(SlotKind.empty_extra, res.slots[2].kind);
    try testing.expectEqual(SlotKind.alive, res.slots[3].kind);
    try testing.expectEqual(SlotKind.empty_extra, res.slots[4].kind);
}

test "classifySlots merges duplicate action slots for one living Sinner" {
    const testing = std.testing;
    const w: i32 = 1920;
    const h: i32 = 1080;
    const fw: usize = @intCast(w);
    const bgra = try testing.allocator.alloc(u8, fw * @as(usize, @intCast(h)) * 4);
    defer testing.allocator.free(bgra);
    @memset(bgra, 25);

    const centers = [_]f32{ 668, 790, 911 };
    // Slots 0 and 1 are duplicate action slots of the same portrait; slot 2 is another sinner.
    const seeds = [_]i32{ 11, 11, 47 };
    for (centers, seeds) |cx_f, seed| {
        const cx: i32 = @intFromFloat(cx_f);
        // Textured portrait box (cy≈995.5 -> y 971..1031).
        var y: i32 = 971;
        while (y < 1031) : (y += 1) {
            var x: i32 = cx - 28;
            while (x < cx + 28) : (x += 1) {
                const dx: i32 = x - cx + 28;
                const dy: i32 = y - 971;
                const v: u8 = if (seed == 11)
                    @intCast(20 + @mod(dx * 6 + dy * 2, 210))
                else
                    @intCast(235 - @mod(dx * 2 + dy * 5, 190));
                const o = (@as(usize, @intCast(y)) * fw + @as(usize, @intCast(x))) * 4;
                bgra[o] = v;
                bgra[o + 1] = v;
                bgra[o + 2] = v;
                bgra[o + 3] = 255;
            }
        }
        // Same HP digits + SP digits on all slots.
        fillRectBgra(bgra, fw, @intCast(cx - 40), 1020, @intCast(cx - 10), 1040, 240, 110, 20);
        fillRectBgra(bgra, fw, @intCast(cx + 16), 1022, @intCast(cx + 30), 1036, 240, 240, 240);
    }

    const res = classifySlots(bgra, w, h, &centers, 995.5, 7);
    try testing.expectEqual(@as(?u8, 3), res.live_count);
    try testing.expectEqual(@as(?u8, 2), res.unique_alive);
    try testing.expectEqualStrings("ok", res.reason);
}

test "classifySlots detects low-HP alive Sinner and rejects ambiguous slot" {
    const testing = std.testing;
    const w: i32 = 1920;
    const h: i32 = 1080;
    const fw: usize = @intCast(w);
    const bgra = try testing.allocator.alloc(u8, fw * @as(usize, @intCast(h)) * 4);
    defer testing.allocator.free(bgra);
    @memset(bgra, 25);

    // Slot 1: minimal 1-digit HP (hp_hi = 140) + crisp white SP digits (sp_wh = 120) -> still alive
    fillRectBgra(bgra, fw, 668 - 22, 1020, 668 - 8, 1030, 230, 100, 20);
    fillRectBgra(bgra, fw, 668 + 16, 1020, 668 + 28, 1030, 240, 240, 240);
    // Slot 2: empty extra
    const c_solo = [_]f32{ 668, 790 };
    const r_solo = classifySlots(bgra, w, h, &c_solo, 995.5, 7);
    try testing.expectEqual(@as(?u8, 1), r_solo.live_count);
    try testing.expectEqual(@as(u8, 1), r_solo.extra_count);

    // Slot 2 becomes ambiguous (half-bright glow: hp_org=0, hp_hi=260, sp_wh=20)
    fillRectBgra(bgra, fw, 790 - 26, 1020, 790 - 10, 1037, 160, 160, 160);
    fillRectBgra(bgra, fw, 790 + 16, 1020, 790 + 21, 1024, 230, 230, 230);
    const r_amb = classifySlots(bgra, w, h, &c_solo, 995.5, 7);
    try testing.expectEqual(@as(?u8, null), r_amb.live_count);
    try testing.expectEqual(@as(u8, 1), r_amb.unknown_count);
    try testing.expectEqualStrings("slot_unknown", r_amb.reason);
}
