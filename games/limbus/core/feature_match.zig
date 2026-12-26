//! Lightweight ORB-like binary feature matcher for AALC `ImageUtils.feature_matching`.
//!
//! Upstream uses OpenCV ORB (nfeatures=1000, scaleFactor=1.2, edgeThreshold=10) +
//! FLANN LSH kNN ratio test (0.7) + findHomography RANSAC (5.0 px, inlier ratio >= 0.3).
//! Our trimmed OpenCV shim only links core+imgproc, so this module implements the
//! same pipeline shape natively: FAST-9 corners with high-speed rejection, rotated-
//! invariant-free BRIEF descriptors (UI templates are never rotated), brute-force
//! Hamming 2-NN ratio test, and translation-model RANSAC inliers within 5 px.

const std = @import("std");

pub const Desc = [4]u64; // 256-bit BRIEF descriptor

const Keypoint = struct {
    x: f32,
    y: f32,
    desc: Desc,
};

pub const MatchResult = struct {
    matched: bool = false,
    good_matches: usize = 0,
    inliers: usize = 0,
    cx: f32 = 0,
    cy: f32 = 0,
};

const brief_pairs: [256][4]i8 = blk: {
    @setEvalBranchQuota(20000);
    var pairs: [256][4]i8 = undefined;
    var seed: u32 = 0x9E3779B9;
    var i: usize = 0;
    while (i < 256) : (i += 1) {
        var k: usize = 0;
        while (k < 4) : (k += 1) {
            seed = seed *% 1664525 +% 1013904223;
            const r: i32 = @intCast((seed >> 16) & 31);
            pairs[i][k] = @intCast(r - 15);
        }
    }
    break :blk pairs;
};

fn hasFastArc(mask: u32) bool {
    if (mask == 0) return false;
    const m = mask | (mask << 16);
    var run: u8 = 0;
    var i: u5 = 0;
    while (i < 24) : (i += 1) {
        if (((m >> i) & 1) != 0) {
            run += 1;
            if (run >= 9) return true;
        } else {
            run = 0;
        }
    }
    return false;
}

const circle = [16][2]i32{
    .{ 0, -3 }, .{ 1, -3 }, .{ 2, -2 }, .{ 3, -1 }, .{ 3, 0 }, .{ 3, 1 }, .{ 2, 2 }, .{ 1, 3 },
    .{ 0, 3 },  .{ -1, 3 }, .{ -2, 2 }, .{ -3, 1 }, .{ -3, 0 }, .{ -3, -1 }, .{ -2, -2 }, .{ -1, -3 },
};

fn fastCornerScore(img: []const u8, w: usize, h: usize, x: usize, y: usize, threshold: i32) ?f32 {
    _ = h;
    const c: i32 = img[y * w + x];
    const row = y * w;
    // High-speed rejection: at least 3 of the 4 compass points must agree.
    const p0: i32 = img[(y - 3) * w + x];
    const p4: i32 = img[row + x + 3];
    const p8: i32 = img[(y + 3) * w + x];
    const p12: i32 = img[row + x - 3];
    var nb: u8 = 0;
    var nd: u8 = 0;
    if (p0 > c + threshold) nb += 1 else if (p0 < c - threshold) nd += 1;
    if (p4 > c + threshold) nb += 1 else if (p4 < c - threshold) nd += 1;
    if (p8 > c + threshold) nb += 1 else if (p8 < c - threshold) nd += 1;
    if (p12 > c + threshold) nb += 1 else if (p12 < c - threshold) nd += 1;
    if (nb < 3 and nd < 3) return null;

    var bmask: u32 = 0;
    var dmask: u32 = 0;
    var score: i32 = 0;
    for (circle, 0..) |off, idx| {
        const px: usize = @intCast(@as(i32, @intCast(x)) + off[0]);
        const py: usize = @intCast(@as(i32, @intCast(y)) + off[1]);
        const v: i32 = img[py * w + px];
        const d = v - c;
        if (d > threshold) {
            bmask |= (@as(u32, 1) << @intCast(idx));
            score += d;
        } else if (d < -threshold) {
            dmask |= (@as(u32, 1) << @intCast(idx));
            score -= d;
        }
    }
    if (!hasFastArc(bmask) and !hasFastArc(dmask)) return null;
    return @floatFromInt(score);
}

fn blur3x3(allocator: std.mem.Allocator, src: []const u8, w: usize, h: usize) ![]u8 {
    const dst = try allocator.alloc(u8, w * h);
    for (0..h) |y| {
        const y0 = if (y > 0) y - 1 else 0;
        const y1 = if (y + 1 < h) y + 1 else h - 1;
        for (0..w) |x| {
            const x0 = if (x > 0) x - 1 else 0;
            const x1 = if (x + 1 < w) x + 1 else w - 1;
            var sum: u32 = 0;
            var cnt: u32 = 0;
            var yy = y0;
            while (yy <= y1) : (yy += 1) {
                var xx = x0;
                while (xx <= x1) : (xx += 1) {
                    sum += src[yy * w + xx];
                    cnt += 1;
                }
            }
            dst[y * w + x] = @intCast(sum / cnt);
        }
    }
    return dst;
}

fn buildDesc(blur: []const u8, w: usize, x: usize, y: usize) Desc {
    var desc: Desc = .{ 0, 0, 0, 0 };
    for (brief_pairs, 0..) |p, i| {
        const ax: usize = @intCast(@as(i32, @intCast(x)) + p[0]);
        const ay: usize = @intCast(@as(i32, @intCast(y)) + p[1]);
        const bx: usize = @intCast(@as(i32, @intCast(x)) + p[2]);
        const by: usize = @intCast(@as(i32, @intCast(y)) + p[3]);
        if (blur[ay * w + ax] < blur[by * w + bx]) {
            desc[i >> 6] |= (@as(u64, 1) << @intCast(i & 63));
        }
    }
    return desc;
}

fn hamming(a: Desc, b: Desc) u32 {
    return @popCount(a[0] ^ b[0]) + @popCount(a[1] ^ b[1]) + @popCount(a[2] ^ b[2]) + @popCount(a[3] ^ b[3]);
}

const Candidate = struct { x: usize, y: usize, score: f32 };

fn extractKeypoints(allocator: std.mem.Allocator, img: []const u8, w: usize, h: usize, max_features: usize) ![]Keypoint {
    if (w < 40 or h < 40) return &.{};
    const edge: usize = 16; // enough border for 31x31 BRIEF patch
    var cands: std.ArrayList(Candidate) = .empty;
    defer cands.deinit(allocator);

    var y: usize = edge;
    while (y + edge < h) : (y += 1) {
        var x: usize = edge;
        while (x + edge < w) : (x += 1) {
            if (fastCornerScore(img, w, h, x, y, 20)) |sc| {
                try cands.append(allocator, .{ .x = x, .y = y, .score = sc });
            }
        }
    }
    if (cands.items.len == 0) return &.{};

    // Sort descending by corner score (insertion not viable for huge lists; std.mem.sort).
    std.mem.sort(Candidate, cands.items, {}, struct {
        fn lessThan(_: void, a: Candidate, b: Candidate) bool {
            return a.score > b.score;
        }
    }.lessThan);

    // Greedy spatial NMS (radius 4 px) up to max_features.
    var picked: std.ArrayList(Candidate) = .empty;
    defer picked.deinit(allocator);
    try picked.ensureTotalCapacity(allocator, max_features);
    for (cands.items) |c| {
        if (picked.items.len >= max_features) break;
        var ok = true;
        for (picked.items) |p| {
            const dx = @as(i32, @intCast(c.x)) - @as(i32, @intCast(p.x));
            const dy = @as(i32, @intCast(c.y)) - @as(i32, @intCast(p.y));
            if (dx * dx + dy * dy < 16) {
                ok = false;
                break;
            }
        }
        if (ok) picked.appendAssumeCapacity(c);
    }
    if (picked.items.len == 0) return &.{};

    const blur = try blur3x3(allocator, img, w, h);
    defer allocator.free(blur);
    const out = try allocator.alloc(Keypoint, picked.items.len);
    for (picked.items, 0..) |p, i| {
        out[i] = .{
            .x = @floatFromInt(p.x),
            .y = @floatFromInt(p.y),
            .desc = buildDesc(blur, w, p.x, p.y),
        };
    }
    return out;
}

const Match = struct { qi: usize, ti: usize, dx: f32, dy: f32 };

pub fn matchGray(
    allocator: std.mem.Allocator,
    tmpl: []const u8,
    tw: usize,
    th: usize,
    target: []const u8,
    sw: usize,
    sh: usize,
    min_matches: i32,
) MatchResult {
    var res = MatchResult{};
    if (tw < 8 or th < 8 or sw < 8 or sh < 8) return res;
    const kp1 = extractKeypoints(allocator, tmpl, tw, th, 1000) catch return res;
    defer if (kp1.len > 0) allocator.free(kp1);
    const kp2 = extractKeypoints(allocator, target, sw, sh, 1000) catch return res;
    defer if (kp2.len > 0) allocator.free(kp2);
    if (kp1.len == 0 or kp2.len == 0) return res;

    var good: std.ArrayList(Match) = .empty;
    defer good.deinit(allocator);
    for (kp1) |q| {
        var best: u32 = std.math.maxInt(u32);
        var second: u32 = std.math.maxInt(u32);
        var best_i: usize = 0;
        for (kp2, 0..) |t, ti| {
            const d = hamming(q.desc, t.desc);
            if (d < best) {
                second = best;
                best = d;
                best_i = ti;
            } else if (d < second) {
                second = d;
            }
        }
        if (best == std.math.maxInt(u32)) continue;
        if (second == std.math.maxInt(u32)) continue;
        // Ratio test: best < 0.7 * second.
        if (@as(u64, best) * 10 < @as(u64, second) * 7) {
            good.append(allocator, .{
                .qi = 0,
                .ti = best_i,
                .dx = kp2[best_i].x - q.x,
                .dy = kp2[best_i].y - q.y,
            }) catch break;
        }
    }
    res.good_matches = good.items.len;
    const required: usize = @max(@as(usize, @intCast(@max(0, min_matches))), 4);
    if (good.items.len < required) return res;

    // Translation-model RANSAC (templates/screenshot share the same scale & orientation).
    const n = good.items.len;
    var seed: u64 = 0x1234567;
    var best_inliers: usize = 0;
    var best_dx: f32 = 0;
    var best_dy: f32 = 0;
    const iters: usize = @min(300, @max(60, n * 4));
    var it: usize = 0;
    while (it < iters) : (it += 1) {
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const a = good.items[@intCast((seed >> 33) % n)];
        seed = seed *% 6364136223846793005 +% 1442695040888963407;
        const b = good.items[@intCast((seed >> 33) % n)];
        const ddx = a.dx - b.dx;
        const ddy = a.dy - b.dy;
        if (@abs(ddx) > 40.0 or @abs(ddy) > 40.0) continue; // not a pure translation pair
        var cnt: usize = 0;
        var sx: f32 = 0;
        var sy: f32 = 0;
        for (good.items) |m| {
            const ex = m.dx - a.dx;
            const ey = m.dy - a.dy;
            if (ex * ex + ey * ey <= 25.0) {
                cnt += 1;
                sx += m.dx;
                sy += m.dy;
            }
        }
        if (cnt > best_inliers) {
            best_inliers = cnt;
            best_dx = sx / @as(f32, @floatFromInt(cnt));
            best_dy = sy / @as(f32, @floatFromInt(cnt));
        }
    }
    if (best_inliers == 0) {
        // Fall back to the median-like first match translation if sampling found none.
        best_dx = good.items[0].dx;
        best_dy = good.items[0].dy;
        for (good.items) |m| {
            const ex = m.dx - best_dx;
            const ey = m.dy - best_dy;
            if (ex * ex + ey * ey <= 25.0) best_inliers += 1;
        }
    }
    res.inliers = best_inliers;
    const ratio = @as(f64, @floatFromInt(best_inliers)) / @as(f64, @floatFromInt(n));
    if (ratio < 0.3) return res;

    // Centroid of inlier target points in target-image coordinates.
    var cx: f32 = 0;
    var cy: f32 = 0;
    var cnt2: usize = 0;
    for (good.items) |m| {
        const ex = m.dx - best_dx;
        const ey = m.dy - best_dy;
        if (ex * ex + ey * ey <= 25.0) {
            const t = kp2[m.ti];
            cx += t.x;
            cy += t.y;
            cnt2 += 1;
        }
    }
    if (cnt2 > 0) {
        res.cx = cx / @as(f32, @floatFromInt(cnt2));
        res.cy = cy / @as(f32, @floatFromInt(cnt2));
    }
    res.matched = true;
    return res;
}
