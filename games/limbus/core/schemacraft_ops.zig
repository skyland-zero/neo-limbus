//! Native image/OCR ops for the Schemacraft tool (upstream `tasks/tools/schemacraft`).
//!
//! The tool works on a 1280x720 internal frame (screenshots resized half from the
//! 2560x1440 coordinate base used by all public positions). `Ctx` caches that
//! resized RGB/GRAY frame per engine `frame_seq` and lazily loaded template
//! variants (default/zh_cn, default/en, default/share), preferring the binary
//! template pack and falling back to raw PNGs under the image root.

const std = @import("std");
const automation = @import("neo_automation");
const vision = automation.vision;
const stb_mod = automation.stb;
const ocr_mod = automation.ocr;
const engine_mod = @import("limbus_engine.zig");

const FW: usize = 1280;
const FH: usize = 720;

const Variant = struct {
    gray: []u8,
    tw: i32,
    th: i32,
    box: ?[4]i32 = null,
    edges: []f32 = &.{},
};

const TemplateSet = struct {
    name: []u8,
    variants: []Variant,
};

const Snapshot = struct {
    id: u64 = 0,
    rgb: []u8 = &.{},
    gray: []u8 = &.{},
    rgba: []u8 = &.{},
};

const max_snapshots: usize = 8;

pub const Ctx = struct {
    alloc: std.mem.Allocator,
    io: std.Io,
    frame_seq: u64 = 0,
    frame_ready: bool = false,
    this_frame_seq: u64 = 0,
    rgb: []u8 = &.{},
    gray: []u8 = &.{},
    rgba: []u8 = &.{},
    live_rgb: []u8 = &.{},
    live_gray: []u8 = &.{},
    live_rgba: []u8 = &.{},
    snapshots: [max_snapshots]Snapshot = @splat(.{}),
    snap_count: usize = 0,
    next_id: u64 = 1,
    active_id: u64 = 0,
    templates: std.StringHashMap(*TemplateSet),
};

pub fn init(alloc: std.mem.Allocator, io: std.Io) !*Ctx {
    const ctx = try alloc.create(Ctx);
    ctx.* = .{
        .alloc = alloc,
        .io = io,
        .templates = std.StringHashMap(*TemplateSet).init(alloc),
    };
    return ctx;
}

pub fn deinit(ctx: *Ctx) void {
    var it = ctx.templates.iterator();
    while (it.next()) |e| {
        const set = e.value_ptr.*;
        for (set.variants) |v| {
            if (v.gray.len > 0) ctx.alloc.free(v.gray);
            if (v.edges.len > 0) ctx.alloc.free(v.edges);
        }
        if (set.variants.len > 0) ctx.alloc.free(set.variants);
        if (set.name.len > 0) ctx.alloc.free(set.name);
        ctx.alloc.destroy(set);
    }
    ctx.templates.deinit();
    if (ctx.live_rgb.len > 0) ctx.alloc.free(ctx.live_rgb);
    if (ctx.live_gray.len > 0) ctx.alloc.free(ctx.live_gray);
    if (ctx.live_rgba.len > 0) ctx.alloc.free(ctx.live_rgba);
    for (ctx.snapshots[0..ctx.snap_count]) |s| {
        if (s.rgb.len > 0) ctx.alloc.free(s.rgb);
        if (s.gray.len > 0) ctx.alloc.free(s.gray);
        if (s.rgba.len > 0) ctx.alloc.free(s.rgba);
    }
    ctx.alloc.destroy(ctx);
}

// ------------------------------------------------------------------ helpers

fn getStr(obj: std.json.ObjectMap, key: []const u8, def: []const u8) []const u8 {
    if (obj.get(key)) |v| {
        if (v == .string) return v.string;
    }
    return def;
}

fn getF64(obj: std.json.ObjectMap, key: []const u8, def: f64) f64 {
    if (obj.get(key)) |v| {
        return switch (v) {
            .integer => |n| @floatFromInt(n),
            .float => |f| f,
            else => def,
        };
    }
    return def;
}

fn getBool(obj: std.json.ObjectMap, key: []const u8, def: bool) bool {
    if (obj.get(key)) |v| {
        return switch (v) {
            .bool => |b| b,
            .integer => |n| n != 0,
            else => def,
        };
    }
    return def;
}

fn jsonNum(v: std.json.Value) f64 {
    return switch (v) {
        .integer => |n| @floatFromInt(n),
        .float => |f| f,
        else => 0,
    };
}

fn parseBox(v: ?std.json.Value) ?[4]i32 {
    const val = v orelse return null;
    if (val != .array or val.array.items.len < 4) return null;
    var out: [4]i32 = undefined;
    for (0..4) |i| {
        const n = jsonNum(val.array.items[i]);
        out[i] = @intFromFloat(@round(n));
    }
    return out;
}

fn argBox(obj: std.json.ObjectMap, key: []const u8) ?[4]i32 {
    return parseBox(obj.get(key));
}

fn clampI(v: i32, lo: i32, hi: i32) i32 {
    return @max(lo, @min(hi, v));
}

fn pyRound(x: f64) i32 {
    const f = @floor(x);
    const diff = x - f;
    if (diff > 0.5) return @intFromFloat(f + 1.0);
    if (diff < 0.5) return @intFromFloat(f);
    const fi: i64 = @intFromFloat(f);
    if (@mod(fi, 2) == 0) return @intCast(fi);
    return @intCast(fi + 1);
}

fn toInternalBox(box: [4]i32) ?[4]i32 {
    const x1 = clampI(@divFloor(box[0], 2), 0, @intCast(FW));
    const y1 = clampI(@divFloor(box[1], 2), 0, @intCast(FH));
    const x2 = clampI(@divFloor(box[2], 2), 0, @intCast(FW));
    const y2 = clampI(@divFloor(box[3], 2), 0, @intCast(FH));
    if (x2 <= x1 or y2 <= y1) return null;
    return .{ x1, y1, x2, y2 };
}

fn isBlue(r: i32, g: i32, b: i32) bool {
    return b > 125 and (b - r) > 50 and (b - g) > 45;
}

// ------------------------------------------------------------- frame capture

const FilterKind = enum { bilinear, lanczos3 };

fn filterSupport(kind: FilterKind) f64 {
    return switch (kind) {
        .bilinear => 1.0,
        .lanczos3 => 3.0,
    };
}

fn filterWeight(kind: FilterKind, x_in: f64) f64 {
    const ax = @abs(x_in);
    switch (kind) {
        .bilinear => return if (ax < 1.0) 1.0 - ax else 0.0,
        .lanczos3 => {
            if (ax < 1e-9) return 1.0;
            if (ax >= 3.0) return 0.0;
            const px = std.math.pi * ax;
            return (std.math.sin(px) / px) * (std.math.sin(px / 3.0) / (px / 3.0));
        },
    }
}

const Tap = struct { idx: usize, w: f32 };
const TapRow = struct { taps: [64]Tap = undefined, n: usize = 0 };

fn buildTaps(alloc: std.mem.Allocator, in_len: usize, out_len: usize, kind: FilterKind) ?[]TapRow {
    if (in_len == 0 or out_len == 0) return null;
    const rows = alloc.alloc(TapRow, out_len) catch return null;
    const scale: f64 = @as(f64, @floatFromInt(in_len)) / @as(f64, @floatFromInt(out_len));
    const filterscale: f64 = @max(1.0, scale);
    const support: f64 = filterSupport(kind) * filterscale;
    const in_i: i64 = @intCast(in_len);
    for (0..out_len) |o| {
        const center = (@as(f64, @floatFromInt(o)) + 0.5) * scale;
        var xmin: i64 = @intFromFloat(@floor(center - support + 0.5));
        var xmax: i64 = @intFromFloat(@floor(center + support + 0.5));
        if (xmin < 0) xmin = 0;
        if (xmax > in_i) xmax = in_i;
        if (xmax <= xmin) {
            const nearest: i64 = @max(0, @min(in_i - 1, @as(i64, @intFromFloat(@floor(center)))));
            xmin = nearest;
            xmax = nearest + 1;
        }
        var row = TapRow{};
        var sum: f64 = 0;
        var count: usize = 0;
        var x: i64 = xmin;
        while (x < xmax and count < row.taps.len) : (x += 1) {
            const w = filterWeight(kind, (@as(f64, @floatFromInt(x)) - center + 0.5) / filterscale);
            if (w == 0) continue;
            row.taps[count] = .{ .idx = @intCast(x), .w = @floatCast(w) };
            count += 1;
            sum += w;
        }
        if (count == 0) {
            row.taps[0] = .{
                .idx = @intCast(@max(0, @min(in_i - 1, @as(i64, @intFromFloat(@floor(center)))))),
                .w = 1.0,
            };
            count = 1;
            sum = 1.0;
        }
        const inv: f64 = 1.0 / sum;
        for (0..count) |i| row.taps[i].w = @floatCast(@as(f64, row.taps[i].w) * inv);
        row.n = count;
        rows[o] = row;
    }
    return rows;
}

/// PIL-style separable resample of an interleaved image (`src_stride` bytes/pixel,
/// `src_row_stride` bytes/row, RGB channel offsets `ch_off`) into tightly packed RGB8 `dst`.
/// The intermediate horizontal pass is rounded/clamped to u8 like Pillow's resampler.
fn resampleRgbInto(
    alloc: std.mem.Allocator,
    src: []const u8,
    sw: usize,
    sh: usize,
    src_stride: usize,
    src_row_stride: usize,
    ch_off: [3]usize,
    dw: usize,
    dh: usize,
    kind: FilterKind,
    dst: []u8,
) bool {
    if (sw == 0 or sh == 0 or dw == 0 or dh == 0) return false;
    if (src.len < (sh - 1) * src_row_stride + sw * src_stride) return false;
    if (dst.len < dw * dh * 3) return false;
    const tx = buildTaps(alloc, sw, dw, kind) orelse return false;
    defer alloc.free(tx);
    const ty = buildTaps(alloc, sh, dh, kind) orelse return false;
    defer alloc.free(ty);
    const tmp = alloc.alloc(u8, dw * sh * 3) catch return false;
    defer alloc.free(tmp);
    for (0..sh) |y| {
        const row_base = y * src_row_stride;
        for (0..dw) |x| {
            const tr = &tx[x];
            var r: f64 = 0;
            var g: f64 = 0;
            var b: f64 = 0;
            for (tr.taps[0..tr.n]) |t| {
                const p = row_base + t.idx * src_stride;
                const wf: f64 = t.w;
                r += @as(f64, @floatFromInt(src[p + ch_off[0]])) * wf;
                g += @as(f64, @floatFromInt(src[p + ch_off[1]])) * wf;
                b += @as(f64, @floatFromInt(src[p + ch_off[2]])) * wf;
            }
            const o = (y * dw + x) * 3;
            tmp[o] = @intFromFloat(std.math.clamp(@round(r), 0.0, 255.0));
            tmp[o + 1] = @intFromFloat(std.math.clamp(@round(g), 0.0, 255.0));
            tmp[o + 2] = @intFromFloat(std.math.clamp(@round(b), 0.0, 255.0));
        }
    }
    for (0..dh) |y| {
        const tr = &ty[y];
        for (0..dw) |x| {
            var r: f64 = 0;
            var g: f64 = 0;
            var b: f64 = 0;
            for (tr.taps[0..tr.n]) |t| {
                const p = (t.idx * dw + x) * 3;
                const wf: f64 = t.w;
                r += @as(f64, @floatFromInt(tmp[p])) * wf;
                g += @as(f64, @floatFromInt(tmp[p + 1])) * wf;
                b += @as(f64, @floatFromInt(tmp[p + 2])) * wf;
            }
            const o = (y * dw + x) * 3;
            dst[o] = @intFromFloat(std.math.clamp(@round(r), 0.0, 255.0));
            dst[o + 1] = @intFromFloat(std.math.clamp(@round(g), 0.0, 255.0));
            dst[o + 2] = @intFromFloat(std.math.clamp(@round(b), 0.0, 255.0));
        }
    }
    return true;
}

fn resampleGrayInto(
    alloc: std.mem.Allocator,
    src: []const u8,
    sw: usize,
    sh: usize,
    src_row_stride: usize,
    dw: usize,
    dh: usize,
    kind: FilterKind,
    dst: []u8,
) bool {
    if (sw == 0 or sh == 0 or dw == 0 or dh == 0) return false;
    if (src.len < (sh - 1) * src_row_stride + sw) return false;
    if (dst.len < dw * dh) return false;
    const tx = buildTaps(alloc, sw, dw, kind) orelse return false;
    defer alloc.free(tx);
    const ty = buildTaps(alloc, sh, dh, kind) orelse return false;
    defer alloc.free(ty);
    const tmp = alloc.alloc(u8, dw * sh) catch return false;
    defer alloc.free(tmp);
    for (0..sh) |y| {
        const row_base = y * src_row_stride;
        for (0..dw) |x| {
            const tr = &tx[x];
            var acc: f64 = 0;
            for (tr.taps[0..tr.n]) |t| acc += @as(f64, @floatFromInt(src[row_base + t.idx])) * @as(f64, t.w);
            tmp[y * dw + x] = @intFromFloat(std.math.clamp(@round(acc), 0.0, 255.0));
        }
    }
    for (0..dh) |y| {
        const tr = &ty[y];
        for (0..dw) |x| {
            var acc: f64 = 0;
            for (tr.taps[0..tr.n]) |t| acc += @as(f64, @floatFromInt(tmp[t.idx * dw + x])) * @as(f64, t.w);
            dst[y * dw + x] = @intFromFloat(std.math.clamp(@round(acc), 0.0, 255.0));
        }
    }
    return true;
}

fn resizeF32(alloc: std.mem.Allocator, src: []const f32, sw: usize, sh: usize, dw: usize, dh: usize) ?[]f32 {
    if (sw == 0 or sh == 0 or dw == 0 or dh == 0) return null;
    if (src.len < sw * sh) return null;
    const tx = buildTaps(alloc, sw, dw, .bilinear) orelse return null;
    defer alloc.free(tx);
    const ty = buildTaps(alloc, sh, dh, .bilinear) orelse return null;
    defer alloc.free(ty);
    const tmp = alloc.alloc(f32, dw * sh) catch return null;
    defer alloc.free(tmp);
    for (0..sh) |y| {
        for (0..dw) |x| {
            const tr = &tx[x];
            var acc: f64 = 0;
            for (tr.taps[0..tr.n]) |t| acc += @as(f64, src[y * sw + t.idx]) * @as(f64, t.w);
            tmp[y * dw + x] = @floatCast(acc);
        }
    }
    const dst = alloc.alloc(f32, dw * dh) catch return null;
    for (0..dh) |y| {
        const tr = &ty[y];
        for (0..dw) |x| {
            var acc: f64 = 0;
            for (tr.taps[0..tr.n]) |t| acc += @as(f64, tmp[t.idx * dw + x]) * @as(f64, t.w);
            dst[y * dw + x] = @floatCast(acc);
        }
    }
    return dst;
}

fn allocFrameBuffers(ctx: *Ctx, rgb: *[]u8, gray: *[]u8, rgba: *[]u8) bool {
    const need_rgb = FW * FH * 3;
    const need_gray = FW * FH;
    const need_rgba = FW * FH * 4;
    if (rgb.*.len != need_rgb) {
        if (rgb.*.len > 0) ctx.alloc.free(rgb.*);
        rgb.* = ctx.alloc.alloc(u8, need_rgb) catch {
            rgb.* = &.{};
            return false;
        };
    }
    if (gray.*.len != need_gray) {
        if (gray.*.len > 0) ctx.alloc.free(gray.*);
        gray.* = ctx.alloc.alloc(u8, need_gray) catch {
            gray.* = &.{};
            return false;
        };
    }
    if (rgba.*.len != need_rgba) {
        if (rgba.*.len > 0) ctx.alloc.free(rgba.*);
        rgba.* = ctx.alloc.alloc(u8, need_rgba) catch {
            rgba.* = &.{};
            return false;
        };
    }
    return true;
}

fn ensureFrame(ctx: *Ctx, eng: *engine_mod.Engine) bool {
    if (ctx.active_id != 0) return true; // snapshot active
    if (!eng.has_frame or eng.bgra.len == 0 or eng.w <= 0 or eng.h <= 0) return false;
    if (ctx.frame_ready and ctx.this_frame_seq == eng.frame_seq) {
        ctx.rgb = ctx.live_rgb;
        ctx.gray = ctx.live_gray;
        ctx.rgba = ctx.live_rgba;
        return true;
    }
    if (!allocFrameBuffers(ctx, &ctx.live_rgb, &ctx.live_gray, &ctx.live_rgba)) return false;
    const sw: usize = @intCast(eng.w);
    const sh: usize = @intCast(eng.h);
    // PIL: image.convert("RGB").resize((1280, 720), Image.Resampling.BILINEAR)
    if (!resampleRgbInto(ctx.alloc, eng.bgra, sw, sh, 4, sw * 4, .{ 2, 1, 0 }, FW, FH, .bilinear, ctx.live_rgb)) return false;
    for (0..FW * FH) |i| {
        ctx.live_rgba[i * 4] = ctx.live_rgb[i * 3];
        ctx.live_rgba[i * 4 + 1] = ctx.live_rgb[i * 3 + 1];
        ctx.live_rgba[i * 4 + 2] = ctx.live_rgb[i * 3 + 2];
        ctx.live_rgba[i * 4 + 3] = 255;
    }
    _ = eng.cv.rgba_to_gray(ctx.live_rgba.ptr, @intCast(FW), @intCast(FH), ctx.live_gray.ptr);
    ctx.rgb = ctx.live_rgb;
    ctx.gray = ctx.live_gray;
    ctx.rgba = ctx.live_rgba;
    ctx.this_frame_seq = eng.frame_seq;
    ctx.frame_ready = true;
    return true;
}

fn activateSnapshot(ctx: *Ctx, eng: *engine_mod.Engine, id: u64) bool {
    if (id == 0) {
        ctx.active_id = 0;
        return ensureFrame(ctx, eng);
    }
    for (ctx.snapshots[0..ctx.snap_count]) |*s| {
        if (s.id == id) {
            ctx.rgb = s.rgb;
            ctx.gray = s.gray;
            ctx.rgba = s.rgba;
            ctx.active_id = id;
            return true;
        }
    }
    return false;
}

fn captureSnapshot(ctx: *Ctx, eng: *engine_mod.Engine) u64 {
    ctx.active_id = 0;
    if (!ensureFrame(ctx, eng)) return 0;
    if (ctx.snap_count >= ctx.snapshots.len) {
        var oldest: usize = 0;
        for (1..ctx.snap_count) |i| {
            if (ctx.snapshots[i].id < ctx.snapshots[oldest].id) oldest = i;
        }
        const s = &ctx.snapshots[oldest];
        if (s.rgb.len > 0) ctx.alloc.free(s.rgb);
        if (s.gray.len > 0) ctx.alloc.free(s.gray);
        if (s.rgba.len > 0) ctx.alloc.free(s.rgba);
        ctx.snapshots[oldest] = ctx.snapshots[ctx.snap_count - 1];
        ctx.snap_count -= 1;
    }
    const id = ctx.next_id;
    const rgb_copy = ctx.alloc.dupe(u8, ctx.live_rgb) catch return 0;
    const gray_copy = ctx.alloc.dupe(u8, ctx.live_gray) catch {
        ctx.alloc.free(rgb_copy);
        return 0;
    };
    const rgba_copy = ctx.alloc.dupe(u8, ctx.live_rgba) catch {
        ctx.alloc.free(rgb_copy);
        ctx.alloc.free(gray_copy);
        return 0;
    };
    ctx.next_id += 1;
    ctx.snapshots[ctx.snap_count] = .{ .id = id, .rgb = rgb_copy, .gray = gray_copy, .rgba = rgba_copy };
    ctx.snap_count += 1;
    return id;
}

// ------------------------------------------------------------ basic metrics

fn blueFractionBox(ctx: *Ctx, box: [4]i32) f64 {
    const ib = toInternalBox(box) orelse return 0;
    const x1: usize = @intCast(ib[0]);
    const y1: usize = @intCast(ib[1]);
    const x2: usize = @intCast(ib[2]);
    const y2: usize = @intCast(ib[3]);
    var count: usize = 0;
    var total: usize = 0;
    var y: usize = y1;
    while (y < y2) : (y += 1) {
        var x: usize = x1;
        while (x < x2) : (x += 1) {
            const o = (y * FW + x) * 3;
            if (isBlue(ctx.rgb[o], ctx.rgb[o + 1], ctx.rgb[o + 2])) count += 1;
            total += 1;
        }
    }
    if (total == 0) return 0;
    return @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(total));
}

fn blueComponents(ctx: *Ctx, box: [4]i32) ?struct { x: i32, y: i32 } {
    const ib = toInternalBox(box) orelse return null;
    const cw: usize = @intCast(ib[2] - ib[0]);
    const ch: usize = @intCast(ib[3] - ib[1]);
    const area = cw * ch;
    if (area == 0) return null;
    const mask = ctx.alloc.alloc(u8, area) catch return null;
    defer ctx.alloc.free(mask);
    @memset(mask, 0);
    {
        var y: usize = 0;
        while (y < ch) : (y += 1) {
            var x: usize = 0;
            while (x < cw) : (x += 1) {
                const o = ((@as(usize, @intCast(ib[1])) + y) * FW + (@as(usize, @intCast(ib[0])) + x)) * 3;
                if (isBlue(ctx.rgb[o], ctx.rgb[o + 1], ctx.rgb[o + 2])) mask[y * cw + x] = 1;
            }
        }
    }
    const queue = ctx.alloc.alloc(u32, area) catch return null;
    defer ctx.alloc.free(queue);
    var best_area: i64 = -1;
    var best_x: i64 = 0;
    var best_y: i64 = 0;
    var best_w: i64 = 0;
    var best_h: i64 = 0;
    var idx: usize = 0;
    while (idx < area) : (idx += 1) {
        if (mask[idx] != 1) continue;
        var qh: usize = 0;
        var qt: usize = 0;
        queue[qt] = @intCast(idx);
        qt += 1;
        mask[idx] = 2;
        var minx: i64 = @intCast(idx % cw);
        var maxx: i64 = minx;
        var miny: i64 = @intCast(idx / cw);
        var maxy: i64 = miny;
        var comp_area: i64 = 0;
        while (qh < qt) {
            const c = queue[qh];
            qh += 1;
            const cx: i64 = @intCast(c % @as(u32, @intCast(cw)));
            const cy: i64 = @intCast(c / @as(u32, @intCast(cw)));
            comp_area += 1;
            if (cx < minx) minx = cx;
            if (cx > maxx) maxx = cx;
            if (cy < miny) miny = cy;
            if (cy > maxy) maxy = cy;
            var dy: i64 = -1;
            while (dy <= 1) : (dy += 1) {
                var dx: i64 = -1;
                while (dx <= 1) : (dx += 1) {
                    if (dx == 0 and dy == 0) continue;
                    const nx = cx + dx;
                    const ny = cy + dy;
                    if (nx < 0 or ny < 0 or nx >= @as(i64, @intCast(cw)) or ny >= @as(i64, @intCast(ch))) continue;
                    const ni: usize = @intCast(ny * @as(i64, @intCast(cw)) + nx);
                    if (mask[ni] == 1) {
                        mask[ni] = 2;
                        queue[qt] = @intCast(ni);
                        qt += 1;
                    }
                }
            }
        }
        const w = maxx - minx + 1;
        const h = maxy - miny + 1;
        if (comp_area >= 1500 and w >= 80 and h >= 20 and w * 2 > h * 3) {
            if (comp_area > best_area or
                (comp_area == best_area and (minx > best_x or
                    (minx == best_x and (miny > best_y or
                        (miny == best_y and (w > best_w or (w == best_w and h > best_h))))))))
            {
                best_area = comp_area;
                best_x = minx;
                best_y = miny;
                best_w = w;
                best_h = h;
            }
        }
    }
    if (best_area < 0) return null;
    const left: f64 = @floatFromInt(ib[0]);
    const top: f64 = @floatFromInt(ib[1]);
    const cx = @round(2.0 * (left + @as(f64, @floatFromInt(best_x)) + @as(f64, @floatFromInt(best_w)) / 2.0));
    const cy = @round(2.0 * (top + @as(f64, @floatFromInt(best_y)) + @as(f64, @floatFromInt(best_h)) / 2.0));
    const cx_i: i32 = @intFromFloat(cx);
    const cy_i: i32 = @intFromFloat(cy);
    return .{ .x = cx_i, .y = cy_i };
}

fn brightFraction(ctx: *Ctx, box: [4]i32) f64 {
    const ib = toInternalBox(box) orelse return 0;
    var count: usize = 0;
    var total: usize = 0;
    var y: usize = @intCast(ib[1]);
    while (y < @as(usize, @intCast(ib[3]))) : (y += 1) {
        var x: usize = @intCast(ib[0]);
        while (x < @as(usize, @intCast(ib[2]))) : (x += 1) {
            if (ctx.gray[y * FW + x] > 170) count += 1;
            total += 1;
        }
    }
    if (total == 0) return 0;
    return @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(total));
}

fn meanBlueMinusRed(ctx: *Ctx, box: [4]i32) f64 {
    const ib = toInternalBox(box) orelse return 0;
    var sum: f64 = 0;
    var total: usize = 0;
    var y: usize = @intCast(ib[1]);
    while (y < @as(usize, @intCast(ib[3]))) : (y += 1) {
        var x: usize = @intCast(ib[0]);
        while (x < @as(usize, @intCast(ib[2]))) : (x += 1) {
            const o = (y * FW + x) * 3;
            sum += @as(f64, @floatFromInt(@as(i32, ctx.rgb[o + 2]) - @as(i32, ctx.rgb[o])));
            total += 1;
        }
    }
    if (total == 0) return 0;
    return sum / @as(f64, @floatFromInt(total));
}

fn pillMetrics(ctx: *Ctx, cx: i32, cy: i32) struct { blue: f64, rim: f64 } {
    const left = clampI(@divFloor(cx - 56, 2), 0, @intCast(FW));
    const right = clampI(@divFloor(cx + 56, 2), 0, @intCast(FW));
    const top = clampI(@divFloor(cy - 18, 2), 0, @intCast(FH));
    const bottom = clampI(@divFloor(cy + 18, 2), 0, @intCast(FH));
    if (right <= left or bottom <= top) return .{ .blue = 0, .rim = 0 };
    var bsum: f64 = 0;
    var total: usize = 0;
    var y: usize = @intCast(top);
    while (y < @as(usize, @intCast(bottom))) : (y += 1) {
        var x: usize = @intCast(left);
        while (x < @as(usize, @intCast(right))) : (x += 1) {
            const o = (y * FW + x) * 3;
            bsum += @as(f64, @floatFromInt(@as(i32, ctx.rgb[o + 2]) - @as(i32, ctx.rgb[o])));
            total += 1;
        }
    }
    const blue = if (total > 0) bsum / @as(f64, @floatFromInt(total)) else 0;
    var rsum: f64 = 0;
    var rcount: usize = 0;
    const cw: usize = @intCast(right - left);
    const ch: usize = @intCast(bottom - top);
    var r: usize = 0;
    while (r < ch) : (r += 1) {
        if (!(r < 3 or r >= ch -| 3)) continue;
        var x: usize = 0;
        while (x < cw) : (x += 1) {
            rsum += @as(f64, @floatFromInt(ctx.gray[(@as(usize, @intCast(top)) + r) * FW + @as(usize, @intCast(left)) + x]));
            rcount += 1;
        }
    }
    const rim = if (rcount > 0) rsum / @as(f64, @floatFromInt(rcount)) else 0;
    return .{ .blue = blue, .rim = rim };
}

// --------------------------------------------------------------- templates

fn readRawGray(ctx: *Ctx, eng: *engine_mod.Engine, lang: []const u8, rel: []const u8) ?struct { gray: []u8, w: i32, h: i32, box: ?[4]i32 } {
    const path = std.fmt.allocPrint(ctx.alloc, "{s}/default/{s}/{s}", .{ eng.image_root, lang, rel }) catch return null;
    defer ctx.alloc.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(64 << 20)) catch return null;
    defer ctx.alloc.free(bytes);
    var iw: c_int = 0;
    var ih: c_int = 0;
    var ic: c_int = 0;
    const ptr = eng.stb.load_from_memory(bytes.ptr, @intCast(bytes.len), &iw, &ih, &ic, 4) orelse return null;
    defer eng.stb.image_free(ptr);
    if (iw <= 0 or ih <= 0) return null;
    const wu: usize = @intCast(iw);
    const hu: usize = @intCast(ih);
    const full = ctx.alloc.alloc(u8, wu * hu) catch return null;
    if (eng.cv.rgba_to_gray(ptr, iw, ih, full.ptr) != 0) {
        ctx.alloc.free(full);
        return null;
    }
    const is_assets = std.mem.endsWith(u8, rel, "_assets.png");
    if (!is_assets) {
        return .{ .gray = full, .w = iw, .h = ih, .box = null };
    }
    var minx: usize = wu;
    var miny: usize = hu;
    var maxx: usize = 0;
    var maxy: usize = 0;
    var any = false;
    for (0..hu) |y| {
        for (0..wu) |x| {
            if (full[y * wu + x] > 0) {
                any = true;
                if (x < minx) minx = x;
                if (x > maxx) maxx = x;
                if (y < miny) miny = y;
                if (y > maxy) maxy = y;
            }
        }
    }
    if (!any) {
        // Keep the buffer alive: the caller frees it via Variant.gray.
        return .{ .gray = full, .w = iw, .h = ih, .box = .{ 0, 0, iw, ih } };
    }
    const bw = maxx - minx + 1;
    const bh = maxy - miny + 1;
    const out = ctx.alloc.alloc(u8, bw * bh) catch return null;
    for (0..bh) |y| {
        @memcpy(out[y * bw .. (y + 1) * bw], full[(miny + y) * wu + minx .. (miny + y) * wu + minx + bw]);
    }
    ctx.alloc.free(full);
    return .{ .gray = out, .w = @intCast(bw), .h = @intCast(bh), .box = .{ @intCast(minx), @intCast(miny), @intCast(maxx + 1), @intCast(maxy + 1) } };
}

fn freeVariantList(ctx: *Ctx, variants: []Variant) void {
    for (variants) |v| {
        if (v.gray.len > 0) ctx.alloc.free(v.gray);
        if (v.edges.len > 0) ctx.alloc.free(v.edges);
    }
    if (variants.len > 0) ctx.alloc.free(variants);
}

fn loadTemplateSet(ctx: *Ctx, eng: *engine_mod.Engine, name: []const u8) ?*TemplateSet {
    if (ctx.templates.get(name)) |set| return set;
    const rel = if (std.mem.indexOfScalar(u8, name, '/') != null)
        std.fmt.allocPrint(ctx.alloc, "{s}.png", .{name}) catch return null
    else
        std.fmt.allocPrint(ctx.alloc, "schemacraft/{s}.png", .{name}) catch return null;
    defer ctx.alloc.free(rel);
    const is_assets = std.mem.endsWith(u8, name, "_assets");

    var variants: std.ArrayList(Variant) = .empty;
    const langs = [_][]const u8{ "zh_cn", "en", "share" };
    for (langs) |lang| {
        var src_gray: []u8 = &.{};
        var src_w: i32 = 0;
        var src_h: i32 = 0;
        var box: ?[4]i32 = null;
        var have = false;

        if (eng.pack) |*pack| {
            var kbuf: [512]u8 = undefined;
            if (std.fmt.bufPrint(&kbuf, "default/{s}/{s}", .{ lang, rel })) |key| {
                if (pack.find(key)) |entry| {
                    if (!entry.isBboxOnly() and entry.gray_w > 0 and entry.gray_h > 0) {
                        if (pack.readEntryOwned(ctx.alloc, ctx.io, entry)) |bytes| {
                            src_gray = bytes;
                            src_w = @intCast(entry.gray_w);
                            src_h = @intCast(entry.gray_h);
                            if (is_assets) box = entry.bboxI32();
                            have = true;
                        } else |_| {}
                    }
                }
            } else |_| {}
        }
        if (!have) {
            if (readRawGray(ctx, eng, lang, rel)) |raw| {
                src_gray = raw.gray;
                src_w = raw.w;
                src_h = raw.h;
                box = raw.box;
                have = true;
            }
        }
        if (!have or src_w <= 0 or src_h <= 0) {
            if (src_gray.len > 0) ctx.alloc.free(src_gray);
            continue;
        }

        const ntw: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(src_w)) * 0.5))));
        const nth: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(src_h)) * 0.5))));
        const half = ctx.alloc.alloc(u8, @as(usize, @intCast(ntw)) * @as(usize, @intCast(nth))) catch {
            ctx.alloc.free(src_gray);
            continue;
        };
        if (eng.cv.resize_gray(src_gray.ptr, src_w, src_h, half.ptr, ntw, nth) != 0) {
            ctx.alloc.free(half);
            ctx.alloc.free(src_gray);
            continue;
        }
        ctx.alloc.free(src_gray);
        variants.append(ctx.alloc, .{ .gray = half, .tw = ntw, .th = nth, .box = box }) catch {
            ctx.alloc.free(half);
            continue;
        };
    }
    if (variants.items.len == 0) {
        variants.deinit(ctx.alloc);
        return null;
    }
    const owned_variants = variants.toOwnedSlice(ctx.alloc) catch {
        freeVariantList(ctx, variants.items);
        return null;
    };
    const dup_name = ctx.alloc.dupe(u8, name) catch {
        freeVariantList(ctx, owned_variants);
        return null;
    };
    const set = ctx.alloc.create(TemplateSet) catch {
        ctx.alloc.free(dup_name);
        freeVariantList(ctx, owned_variants);
        return null;
    };
    set.* = .{ .name = dup_name, .variants = owned_variants };
    ctx.templates.put(dup_name, set) catch {
        ctx.alloc.free(dup_name);
        freeVariantList(ctx, owned_variants);
        ctx.alloc.destroy(set);
        return null;
    };
    return set;
}

// ----------------------------------------------------------- gaussian/edges

fn kernelFor(alloc: std.mem.Allocator, ksize: usize, sigma: f64) ![]f32 {
    const k = try alloc.alloc(f32, ksize);
    const c = @as(f64, @floatFromInt(ksize - 1)) / 2.0;
    var sum: f64 = 0;
    for (0..ksize) |i| {
        const d = @as(f64, @floatFromInt(i)) - c;
        const v = @as(f64, std.math.exp(-(d * d) / (2.0 * sigma * sigma)));
        k[i] = @floatCast(v);
        sum += v;
    }
    for (k) |*v| v.* = @floatCast(@as(f64, v.*) / sum);
    return k;
}

fn reflectIdx(i_in: isize, n: usize) usize {
    if (n <= 1) return 0;
    var i = i_in;
    const nn: isize = @intCast(n);
    while (i < 0 or i >= nn) {
        if (i < 0) i = -i;
        if (i >= nn) i = 2 * (nn - 1) - i;
    }
    return @intCast(i);
}

fn gaussianBlurF32(alloc: std.mem.Allocator, src: []const f32, w: usize, h: usize, ksize: usize, sigma: f64) ![]f32 {
    const k = try kernelFor(alloc, ksize, sigma);
    defer alloc.free(k);
    const tmp = try alloc.alloc(f32, w * h);
    defer alloc.free(tmp);
    const rad: isize = @intCast(ksize / 2);
    for (0..h) |y| {
        for (0..w) |x| {
            var acc: f64 = 0;
            var ki: usize = 0;
            while (ki < ksize) : (ki += 1) {
                const sx = reflectIdx(@as(isize, @intCast(x)) + @as(isize, @intCast(ki)) - rad, w);
                acc += @as(f64, k[ki]) * @as(f64, src[y * w + sx]);
            }
            tmp[y * w + x] = @floatCast(acc);
        }
    }
    const out = try alloc.alloc(f32, w * h);
    for (0..h) |y| {
        for (0..w) |x| {
            var acc: f64 = 0;
            var ki: usize = 0;
            while (ki < ksize) : (ki += 1) {
                const sy = reflectIdx(@as(isize, @intCast(y)) + @as(isize, @intCast(ki)) - rad, h);
                acc += @as(f64, k[ki]) * @as(f64, tmp[sy * w + x]);
            }
            out[y * w + x] = @floatCast(acc);
        }
    }
    return out;
}

fn edgeQuant(v: f32) u8 {
    const q = std.math.clamp(@as(f64, v) * 0.5 + 128.0, 0.0, 255.0);
    return @intFromFloat(@round(q));
}

fn gaussianBlurAuto(alloc: std.mem.Allocator, eng: *engine_mod.Engine, src: []const f32, w: usize, h: usize, ksize: usize) ?[]f32 {
    if (w == 0 or h == 0) return null;
    const out = alloc.alloc(f32, w * h) catch return null;
    if (eng.cv.gaussian_blur_f32) |gb| {
        if (gb(src.ptr, @intCast(w), @intCast(h), out.ptr, @intCast(ksize), 0.0) == 0) return out;
    }
    const sigma = 0.3 * ((@as(f64, @floatFromInt(ksize)) - 1.0) * 0.5 - 1.0) + 0.8;
    const blurred = gaussianBlurF32(alloc, src, w, h, ksize, sigma) catch {
        alloc.free(out);
        return null;
    };
    defer alloc.free(blurred);
    @memcpy(out, blurred);
    return out;
}

/// Upstream `image_edges`: gray.astype(float32) - cv2.GaussianBlur(gray, (7, 7), 0).
fn buildEdgesF32(ctx: *Ctx, eng: *engine_mod.Engine, gray: []const u8, w: usize, h: usize) ?[]f32 {
    if (w == 0 or h == 0 or gray.len < w * h) return null;
    const f = ctx.alloc.alloc(f32, w * h) catch return null;
    defer ctx.alloc.free(f);
    for (0..w * h) |i| f[i] = @floatFromInt(gray[i]);
    const blur = gaussianBlurAuto(ctx.alloc, eng, f, w, h, 7) orelse return null;
    defer ctx.alloc.free(blur);
    const out = ctx.alloc.alloc(f32, w * h) catch return null;
    for (0..w * h) |i| out[i] = f[i] - blur[i];
    return out;
}

fn ensureVariantEdges(ctx: *Ctx, eng: *engine_mod.Engine, v: *Variant) ?[]const f32 {
    if (v.edges.len > 0) return v.edges;
    const w: usize = @intCast(v.tw);
    const h: usize = @intCast(v.th);
    const e = buildEdgesF32(ctx, eng, v.gray, w, h) orelse return null;
    v.edges = e;
    return e;
}

fn resizeEdgesF32(alloc: std.mem.Allocator, eng: *engine_mod.Engine, src: []const f32, sw: i32, sh: i32, scale: f64) ?struct { buf: []f32, w: i32, h: i32 } {
    const nw: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(sw)) * scale))));
    const nh: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(sh)) * scale))));
    if (eng.cv.resize_f32_area) |rf| {
        const buf = alloc.alloc(f32, @as(usize, @intCast(nw)) * @as(usize, @intCast(nh))) catch return null;
        if (rf(src.ptr, sw, sh, buf.ptr, nw, nh) != 0) {
            alloc.free(buf);
            return null;
        }
        return .{ .buf = buf, .w = nw, .h = nh };
    }
    const buf = resizeF32(alloc, src, @intCast(sw), @intCast(sh), @intCast(nw), @intCast(nh)) orelse return null;
    return .{ .buf = buf, .w = nw, .h = nh };
}

fn resizeGrayBuf(alloc: std.mem.Allocator, eng: *engine_mod.Engine, src: []const u8, sw: i32, sh: i32, scale: f64) ?struct { buf: []u8, w: i32, h: i32 } {
    const nw: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(sw)) * scale))));
    const nh: i32 = @max(1, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(sh)) * scale))));
    const buf = alloc.alloc(u8, @as(usize, @intCast(nw)) * @as(usize, @intCast(nh))) catch return null;
    if (eng.cv.resize_gray(src.ptr, sw, sh, buf.ptr, nw, nh) != 0) {
        alloc.free(buf);
        return null;
    }
    return .{ .buf = buf, .w = nw, .h = nh };
}

// ------------------------------------------------------------------ OCR

const ScOcrLine = struct {
    text: []const u8,
    x: f64, // center in the OCR input image (gray3) coordinates
    y: f64,
    w: f64,
    h: f64,
};

fn freeOcrOut(alloc: std.mem.Allocator, list: []ScOcrLine) void {
    for (list) |l| {
        if (l.text.len > 0) alloc.free(l.text);
    }
    if (list.len > 0) alloc.free(list);
}

fn ocrGrayImage(ctx: *Ctx, eng: *engine_mod.Engine, gray_in: []const u8, w: usize, h: usize) []ScOcrLine {
    const ocr_ptr = eng.ensureOcrPub() orelse return &.{};
    const padded = eng.padTextCropAlloc(gray_in, w, h) orelse return &.{};
    defer eng.allocator.free(padded.buf);
    eng.applyClaheGrayInPlace(padded.buf, padded.pw, padded.ph);
    const rgba = ctx.alloc.alloc(u8, padded.pw * padded.ph * 4) catch return &.{};
    defer ctx.alloc.free(rgba);
    for (0..padded.pw * padded.ph) |i| {
        const v = padded.buf[i];
        rgba[i * 4] = v;
        rgba[i * 4 + 1] = v;
        rgba[i * 4 + 2] = v;
        rgba[i * 4 + 3] = 255;
    }
    const img = vision.RgbaImage{ .width = @intCast(padded.pw), .height = @intCast(padded.ph), .pix = rgba };
    const lines = ocr_ptr.asOcr().areaLines(ctx.alloc, &img, .{
        .det_max_side = 1600,
        .det_min_side = 96,
        .box_thresh = 0.5,
        .unclip_ratio = 1.6,
        .use_dilation = true,
        .min_text_score = 0.5,
    }) catch return &.{};
    defer ocr_mod.freeLines(ctx.alloc, lines);
    if (lines.len == 0) return &.{};
    const out = ctx.alloc.alloc(ScOcrLine, lines.len) catch return &.{};
    const pad_f: f64 = @floatFromInt(padded.pad);
    for (lines, 0..) |ln, i| {
        const txt = ctx.alloc.dupe(u8, ln.text) catch "";
        out[i] = .{
            .text = txt,
            .x = @as(f64, @floatFromInt(ln.rect.x)) + @as(f64, @floatFromInt(ln.rect.w)) / 2.0 - pad_f,
            .y = @as(f64, @floatFromInt(ln.rect.y)) + @as(f64, @floatFromInt(ln.rect.h)) / 2.0 - pad_f,
            .w = @floatFromInt(ln.rect.w),
            .h = @floatFromInt(ln.rect.h),
        };
    }
    return out;
}

fn grayFormula(r: u8, g: u8, b: u8) u8 {
    const ri: u32 = r;
    const gi: u32 = g;
    const bi: u32 = b;
    const v = (ri * 4899 + gi * 9617 + bi * 1868 + 8192) >> 14;
    return @intCast(@min(255, v));
}

fn cropRgbGray3x(ctx: *Ctx, ib: [4]i32) ?struct { gray: []u8, w: usize, h: usize } {
    const x1: usize = @intCast(ib[0]);
    const y1: usize = @intCast(ib[1]);
    const x2: usize = @intCast(ib[2]);
    const y2: usize = @intCast(ib[3]);
    const cw = x2 - x1;
    const ch = y2 - y1;
    if (cw == 0 or ch == 0) return null;
    const gw = cw * 3;
    const gh = ch * 3;
    const rgb = ctx.alloc.alloc(u8, gw * gh * 3) catch return null;
    defer ctx.alloc.free(rgb);
    // PIL: crop.resize((w * 3, h * 3), Image.Resampling.LANCZOS) then cv2 RGB2GRAY.
    const src = ctx.rgb[y1 * FW * 3 + x1 * 3 ..];
    if (!resampleRgbInto(ctx.alloc, src, cw, ch, 3, FW * 3, .{ 0, 1, 2 }, gw, gh, .lanczos3, rgb)) return null;
    const gray = ctx.alloc.alloc(u8, gw * gh) catch return null;
    for (0..gw * gh) |i| {
        gray[i] = grayFormula(rgb[i * 3], rgb[i * 3 + 1], rgb[i * 3 + 2]);
    }
    return .{ .gray = gray, .w = gw, .h = gh };
}

// ---------------------------------------------------------- float ccoeff

fn ccoeffMaxFloat(img: []const f32, w: usize, h: usize, tmpl: []const f32, tw: usize, th: usize) f64 {
    if (tw == 0 or th == 0 or w < tw or h < th) return -1;
    const n: f64 = @floatFromInt(tw * th);
    var tsum: f64 = 0;
    var tsum2: f64 = 0;
    for (tmpl) |v| {
        const vf: f64 = v;
        tsum += vf;
        tsum2 += vf * vf;
    }
    const tmean = tsum / n;
    const tvar = @max(0.0, tsum2 - tsum * tsum / n);
    var best: f64 = -1.0;
    const outw = w - tw + 1;
    const outh = h - th + 1;
    for (0..outh) |y| {
        for (0..outw) |x| {
            var sum_i: f64 = 0;
            var sum_i2: f64 = 0;
            var sum_it: f64 = 0;
            for (0..th) |ty| {
                const irow = (y + ty) * w + x;
                const trow = ty * tw;
                for (0..tw) |tx| {
                    const iv: f64 = img[irow + tx];
                    const tv: f64 = tmpl[trow + tx];
                    sum_i += iv;
                    sum_i2 += iv * iv;
                    sum_it += iv * tv;
                }
            }
            const ivar = @max(0.0, sum_i2 - sum_i * sum_i / n);
            const cov = sum_it - sum_i * tmean;
            const denom = @sqrt(ivar * tvar);
            var score: f64 = 0;
            if (denom > 1e-12) score = cov / denom;
            if (score > best) best = score;
        }
    }
    return best;
}

// --------------------------------------------------------------- road check

fn roadGrayAt(ctx: *Ctx, horizontal: bool, along: i32, across: i32) u8 {
    const max_a: i32 = if (horizontal) @as(i32, @intCast(FW)) - 1 else @as(i32, @intCast(FH)) - 1;
    const max_c: i32 = if (horizontal) @as(i32, @intCast(FH)) - 1 else @as(i32, @intCast(FW)) - 1;
    const a = clampI(along, 0, max_a);
    const c = clampI(across, 0, max_c);
    const row: usize = if (horizontal) @intCast(c) else @intCast(a);
    const col: usize = if (horizontal) @intCast(a) else @intCast(c);
    return ctx.gray[row * FW + col];
}

fn roadCheck(ctx: *Ctx, a: [2]i32, b: [2]i32, scale: f64) i32 {
    const x: i32 = @divFloor(a[0] + b[0], 2);
    const y: i32 = @divFloor(a[1] + b[1], 2);
    const length: i32 = pyRound(48.0 * scale);
    const width: i32 = @max(2, pyRound(6.0 * scale));
    const horizontal = a[1] == b[1];
    const rx: i32 = if (horizontal) length else width;
    const ry: i32 = if (horizontal) width else length;
    if (blueFractionBox(ctx, .{ x - rx, y - ry, x + rx, y + ry }) > 0.60) return 1;

    const along: i32 = if (horizontal) @divFloor(x, 2) else @divFloor(y, 2);
    const across: i32 = if (horizontal) @divFloor(y, 2) else @divFloor(x, 2);
    const offset: i32 = @max(4, pyRound(9.0 * scale));
    const half = @divTrunc(length, 2);
    const start = along - half;
    const end = along + half;
    const cols: usize = if (end > start) @intCast(end - start) else return 0;
    const center = ctx.alloc.alloc(f64, cols) catch return 0;
    defer ctx.alloc.free(center);
    var center_sum: f64 = 0;
    var upper_sum: f64 = 0;
    var lower_sum: f64 = 0;
    var upper_mean: f64 = 0;
    var lower_mean: f64 = 0;
    // upper/lower row means
    for (0..cols) |i| {
        const col_i: i32 = start + @as(i32, @intCast(i));
        const up: f64 = @floatFromInt(roadGrayAt(ctx, horizontal, col_i, across - offset));
        const lo: f64 = @floatFromInt(roadGrayAt(ctx, horizontal, col_i, across + offset));
        upper_sum += up;
        lower_sum += lo;
    }
    upper_mean = upper_sum / @as(f64, @floatFromInt(cols));
    lower_mean = lower_sum / @as(f64, @floatFromInt(cols));
    var greater_count: usize = 0;
    for (0..cols) |i| {
        const col_i: i32 = start + @as(i32, @intCast(i));
        var csum: f64 = 0;
        var r: i32 = across - 1;
        while (r < across + 2) : (r += 1) {
            csum += @as(f64, @floatFromInt(roadGrayAt(ctx, horizontal, col_i, r)));
        }
        const cv = csum / 3.0;
        center[i] = cv;
        center_sum += cv;
        const side = (@as(f64, @floatFromInt(roadGrayAt(ctx, horizontal, col_i, across - offset))) +
            @as(f64, @floatFromInt(roadGrayAt(ctx, horizontal, col_i, across + offset)))) / 2.0;
        if (cv > side + 10.0) greater_count += 1;
    }
    const center_mean = center_sum / @as(f64, @floatFromInt(cols));
    const max_side_mean = @max(upper_mean, lower_mean);
    const frac = @as(f64, @floatFromInt(greater_count)) / @as(f64, @floatFromInt(cols));
    if (center_mean > max_side_mean + 8.0 and frac > 0.70) return 2;
    return 0;
}

// ------------------------------------------------------------------ dispatch

fn ensureCtx(ctx_slot: *?*Ctx, alloc: std.mem.Allocator, io: std.Io) ?*Ctx {
    if (ctx_slot.*) |c| return c;
    const c = init(alloc, io) catch return null;
    ctx_slot.* = c;
    return c;
}

fn parseFrameId(obj: std.json.ObjectMap) u64 {
    const v = obj.get("frame_id") orelse return 0;
    return switch (v) {
        .integer => |n| if (n > 0) @intCast(n) else 0,
        .float => |f| if (f > 0) @intFromFloat(f) else 0,
        else => 0,
    };
}

pub fn handle(
    alloc: std.mem.Allocator,
    io: std.Io,
    eng: *engine_mod.Engine,
    ctx_slot: *?*Ctx,
    op: []const u8,
    obj: std.json.ObjectMap,
    out: *std.Io.Writer,
) !bool {
    if (!std.mem.startsWith(u8, op, "sc_")) return false;
    const ctx = ensureCtx(ctx_slot, alloc, io) orelse {
        try out.writeAll("{\"ok\":false,\"error\":\"ctx\"}");
        return true;
    };
    const fid = parseFrameId(obj);
    if (fid != 0 and !std.mem.eql(u8, op, "sc_capture")) {
        if (!activateSnapshot(ctx, eng, fid)) {
            try out.writeAll("{\"ok\":false,\"error\":\"bad_frame\"}");
            return true;
        }
    } else {
        ctx.active_id = 0;
    }

    if (std.mem.eql(u8, op, "sc_capture")) {
        const id = captureSnapshot(ctx, eng);
        if (id == 0) {
            try out.writeAll("{\"ok\":false,\"id\":0}");
        } else {
            try out.print("{{\"ok\":true,\"id\":{}}}", .{id});
        }
        return true;
    }
    if (std.mem.eql(u8, op, "sc_blue_fraction")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"value\":0}");
            return true;
        }
        const box = argBox(obj, "box") orelse .{ 0, 0, 0, 0 };
        try out.print("{{\"ok\":true,\"value\":{d:.6}}}", .{blueFractionBox(ctx, box)});
        return true;
    }
    if (std.mem.eql(u8, op, "sc_blue_button_center")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":true,\"found\":false}");
            return true;
        }
        const box = argBox(obj, "box") orelse [4]i32{ 1960, 1040, 2520, 1400 };
        if (blueComponents(ctx, box)) |p| {
            try out.print("{{\"ok\":true,\"found\":true,\"x\":{},\"y\":{}}}", .{ p.x, p.y });
        } else {
            try out.writeAll("{\"ok\":true,\"found\":false}");
        }
        return true;
    }
    if (std.mem.eql(u8, op, "sc_bright_fraction")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"value\":0}");
            return true;
        }
        const box = argBox(obj, "box") orelse .{ 0, 0, 0, 0 };
        try out.print("{{\"ok\":true,\"value\":{d:.6}}}", .{brightFraction(ctx, box)});
        return true;
    }
    if (std.mem.eql(u8, op, "sc_mean_blue_minus_red")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"value\":0}");
            return true;
        }
        const box = argBox(obj, "box") orelse .{ 0, 0, 0, 0 };
        try out.print("{{\"ok\":true,\"value\":{d:.6}}}", .{meanBlueMinusRed(ctx, box)});
        return true;
    }
    if (std.mem.eql(u8, op, "sc_pill_metrics")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"blue\":0,\"rim\":0}");
            return true;
        }
        const cx: i32 = @intFromFloat(@round(getF64(obj, "cx", 0)));
        const cy: i32 = @intFromFloat(@round(getF64(obj, "cy", 0)));
        const m = pillMetrics(ctx, cx, cy);
        try out.print("{{\"ok\":true,\"blue\":{d:.6},\"rim\":{d:.6}}}", .{ m.blue, m.rim });
        return true;
    }
    if (std.mem.eql(u8, op, "sc_template_info")) {
        const name = getStr(obj, "name", "");
        const set = loadTemplateSet(ctx, eng, name) orelse {
            try out.writeAll("{\"ok\":true,\"found\":false}");
            return true;
        };
        if (set.variants.len == 0) {
            try out.writeAll("{\"ok\":true,\"found\":false}");
            return true;
        }
        const v = set.variants[0];
        try out.writeAll("{\"ok\":true,\"found\":true,\"tw\":");
        try out.print("{},\"th\":{},\"box\":", .{ v.tw, v.th });
        if (v.box) |b| {
            try out.print("[{},{},{},{}]", .{ b[0], b[1], b[2], b[3] });
        } else {
            try out.writeAll("null");
        }
        try out.writeByte('}');
        return true;
    }
    if (std.mem.eql(u8, op, "sc_find")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"items\":[],\"found\":false}");
            return true;
        }
        const name = getStr(obj, "name", "");
        const threshold = getF64(obj, "threshold", 0.84);
        const scale = getF64(obj, "scale", 1.0);
        const model = getStr(obj, "model", "clam");
        const area = argBox(obj, "area");
        const set = loadTemplateSet(ctx, eng, name) orelse {
            try out.writeAll("{\"ok\":true,\"found\":false,\"items\":[],\"missing\":true}");
            return true;
        };
        if (set.variants.len == 0) {
            try out.writeAll("{\"ok\":true,\"found\":false,\"items\":[],\"missing\":true}");
            return true;
        }
        if (area == null) {
            // Single match around the template's non-black bbox.
            for (set.variants) |v| {
                if (v.tw <= 0 or v.th <= 0) continue;
                var rx: i32 = 0;
                var ry: i32 = 0;
                var rw: i32 = @intCast(FW);
                var rh: i32 = @intCast(FH);
                if (v.box) |b| {
                    const bx1 = @divFloor(b[0], 2);
                    const by1 = @divFloor(b[1], 2);
                    const bx2 = @divFloor(b[2], 2);
                    const by2 = @divFloor(b[3], 2);
                    var margin: i32 = 30;
                    if (std.mem.eql(u8, model, "normal")) margin = 100 else if (std.mem.eql(u8, model, "aggressive")) margin = 100000;
                    rx = clampI(bx1 - margin, 0, @as(i32, @intCast(FW)) - 1);
                    ry = clampI(by1 - margin, 0, @as(i32, @intCast(FH)) - 1);
                    const rx2 = clampI(bx2 + margin, 0, @intCast(FW));
                    const ry2 = clampI(by2 + margin, 0, @intCast(FH));
                    rw = rx2 - rx;
                    rh = ry2 - ry;
                }
                if (rw < v.tw or rh < v.th) continue;
                var score: f64 = 0;
                var mx: c_int = 0;
                var my: c_int = 0;
                const rc = eng.cv.cc_match_gray(ctx.gray.ptr, @intCast(FW), @intCast(FH), v.gray.ptr, v.tw, v.th, rx, ry, rw, rh, &score, &mx, &my);
                if (rc != 0) continue;
                if (score >= threshold) {
                    const cx: i32 = @as(i32, @intCast(mx)) + @divTrunc(v.tw, 2);
                    const cy: i32 = @as(i32, @intCast(my)) + @divTrunc(v.th, 2);
                    try out.print("{{\"ok\":true,\"found\":true,\"pos\":[{},{}],\"score\":{d:.6},\"box\":", .{ cx * 2, cy * 2, score });
                    if (v.box) |b| {
                        try out.print("[{},{},{},{}]", .{ b[0], b[1], b[2], b[3] });
                    } else {
                        try out.writeAll("null");
                    }
                    try out.writeByte('}');
                    return true;
                }
            }
            try out.writeAll("{\"ok\":true,\"found\":false}");
            return true;
        }
        // Multi-target match inside an area (2560-coordinate box).
        const ib = toInternalBox(area.?) orelse {
            try out.writeAll("{\"ok\":true,\"found\":false,\"items\":[]}");
            return true;
        };
        const left: usize = @intCast(ib[0]);
        const top: usize = @intCast(ib[1]);
        const rw: usize = @intCast(ib[2] - ib[0]);
        const rh: usize = @intCast(ib[3] - ib[1]);
        const is_node = std.mem.endsWith(u8, name, "_node");
        var crop_gray: []u8 = &.{};
        var crop_edges: []f32 = &.{};
        defer {
            if (crop_gray.len > 0) ctx.alloc.free(crop_gray);
            if (crop_edges.len > 0) ctx.alloc.free(crop_edges);
        }
        if (is_node) {
            const raw = ctx.alloc.alloc(u8, rw * rh) catch {
                try out.writeAll("{\"ok\":true,\"found\":false,\"items\":[]}");
                return true;
            };
            defer ctx.alloc.free(raw);
            for (0..rh) |y| {
                @memcpy(raw[y * rw .. (y + 1) * rw], ctx.gray[(top + y) * FW + left .. (top + y) * FW + left + rw]);
            }
            crop_edges = buildEdgesF32(ctx, eng, raw, rw, rh) orelse {
                try out.writeAll("{\"ok\":true,\"found\":false,\"items\":[]}");
                return true;
            };
        } else {
            crop_gray = ctx.alloc.alloc(u8, rw * rh) catch {
                try out.writeAll("{\"ok\":true,\"found\":false,\"items\":[]}");
                return true;
            };
            for (0..rh) |y| {
                @memcpy(crop_gray[y * rw .. (y + 1) * rw], ctx.gray[(top + y) * FW + left .. (top + y) * FW + left + rw]);
            }
        }

        for (set.variants) |*v| {
            var twi: i32 = v.tw;
            var thi: i32 = v.th;
            var scores: [512]f64 = undefined;
            var xs: [512]c_int = undefined;
            var ys: [512]c_int = undefined;
            var cnt: c_int = 0;
            var rc: c_int = 0;
            if (is_node) {
                var tmpl_f32: []const f32 = ensureVariantEdges(ctx, eng, v) orelse continue;
                var scaled_f: []f32 = &.{};
                defer if (scaled_f.len > 0) ctx.alloc.free(scaled_f);
                if (scale != 1.0) {
                    const rb = resizeEdgesF32(ctx.alloc, eng, tmpl_f32, twi, thi, scale) orelse continue;
                    scaled_f = rb.buf;
                    tmpl_f32 = scaled_f;
                    twi = rb.w;
                    thi = rb.h;
                }
                const twu: usize = @intCast(twi);
                const thu: usize = @intCast(thi);
                if (twu > rw or thu > rh) continue;
                if (eng.cv.cc_all_gray_f32) |m| {
                    rc = m(crop_edges.ptr, @intCast(rw), @intCast(rh), tmpl_f32.ptr, twi, thi, 0, 0, @intCast(rw), @intCast(rh), threshold, 45.0, 512, &scores, &xs, &ys, &cnt);
                } else {
                    // Compatibility fallback for older shim DLLs: quantize float edges to u8.
                    const cq = ctx.alloc.alloc(u8, rw * rh) catch continue;
                    defer ctx.alloc.free(cq);
                    for (0..rw * rh) |i| cq[i] = edgeQuant(crop_edges[i]);
                    const tq = ctx.alloc.alloc(u8, twu * thu) catch continue;
                    defer ctx.alloc.free(tq);
                    for (0..twu * thu) |i| tq[i] = edgeQuant(tmpl_f32[i]);
                    rc = eng.cv.cc_all_gray(cq.ptr, @intCast(rw), @intCast(rh), tq.ptr, twi, thi, 0, 0, @intCast(rw), @intCast(rh), threshold, 45.0, 512, &scores, &xs, &ys, &cnt);
                }
            } else {
                var tmpl_gray: []const u8 = v.gray;
                var scaled: []u8 = &.{};
                defer if (scaled.len > 0) ctx.alloc.free(scaled);
                if (scale != 1.0) {
                    const rb = resizeGrayBuf(ctx.alloc, eng, tmpl_gray, twi, thi, scale) orelse continue;
                    scaled = rb.buf;
                    tmpl_gray = scaled;
                    twi = rb.w;
                    thi = rb.h;
                }
                const twu: usize = @intCast(twi);
                const thu: usize = @intCast(thi);
                if (twu > rw or thu > rh) continue;
                rc = eng.cv.cc_all_gray(crop_gray.ptr, @intCast(rw), @intCast(rh), tmpl_gray.ptr, twi, thi, 0, 0, @intCast(rw), @intCast(rh), threshold, 45.0, 512, &scores, &xs, &ys, &cnt);
            }
            if (rc != 0 or cnt <= 0) continue;
            const n: usize = @intCast(cnt);
            try out.writeAll("{\"ok\":true,\"found\":true,\"items\":[");
            for (0..n) |i| {
                if (i > 0) try out.writeByte(',');
                const cx = @as(i32, @intCast(left)) + @as(i32, @intCast(xs[i])) + @divTrunc(twi, 2);
                const cy = @as(i32, @intCast(top)) + @as(i32, @intCast(ys[i])) + @divTrunc(thi, 2);
                try out.print("[{},{}]", .{ cx * 2, cy * 2 });
            }
            try out.writeAll("]}");
            return true;
        }
        try out.writeAll("{\"ok\":true,\"found\":false,\"items\":[]}");
        return true;
    }
    if (std.mem.eql(u8, op, "sc_counter_score")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"score\":-1}");
            return true;
        }
        const name = getStr(obj, "name", "");
        const set = loadTemplateSet(ctx, eng, name) orelse {
            try out.writeAll("{\"ok\":true,\"missing\":true,\"score\":-1}");
            return true;
        };
        if (set.variants.len == 0) {
            try out.writeAll("{\"ok\":true,\"missing\":true,\"score\":-1}");
            return true;
        }
        const v = &set.variants[0];
        const b = v.box orelse {
            try out.writeAll("{\"ok\":false,\"score\":-1}");
            return true;
        };
        const x1 = clampI(@divFloor(b[0], 2) - 2, 0, @intCast(FW));
        const y1 = clampI(@divFloor(b[1], 2) - 2, 0, @intCast(FH));
        const x2 = clampI(@divFloor(b[2], 2) + 2, 0, @intCast(FW));
        const y2 = clampI(@divFloor(b[3], 2) + 2, 0, @intCast(FH));
        if (x2 <= x1 or y2 <= y1) {
            try out.writeAll("{\"ok\":false,\"score\":-1}");
            return true;
        }
        const cw: usize = @intCast(x2 - x1);
        const chh: usize = @intCast(y2 - y1);
        const crop = ctx.alloc.alloc(u8, cw * chh) catch {
            try out.writeAll("{\"ok\":false,\"score\":-1}");
            return true;
        };
        defer ctx.alloc.free(crop);
        for (0..chh) |y| {
            @memcpy(crop[y * cw .. (y + 1) * cw], ctx.gray[(@as(usize, @intCast(y1)) + y) * FW + @as(usize, @intCast(x1)) .. @as(usize, @intCast(x1)) + (@as(usize, @intCast(y1)) + y) * FW + @as(usize, @intCast(x1)) + cw]);
        }
        if (v.tw > @as(i32, @intCast(cw)) or v.th > @as(i32, @intCast(chh))) {
            try out.writeAll("{\"ok\":false,\"score\":-1}");
            return true;
        }
        var score: f64 = 0;
        var mx: c_int = 0;
        var my: c_int = 0;
        const rc = eng.cv.cc_match_gray(crop.ptr, @intCast(cw), @intCast(chh), v.gray.ptr, v.tw, v.th, 0, 0, @intCast(cw), @intCast(chh), &score, &mx, &my);
        if (rc != 0) {
            try out.writeAll("{\"ok\":false,\"score\":-1}");
            return true;
        }
        try out.print("{{\"ok\":true,\"score\":{d:.6}}}", .{score});
        return true;
    }
    if (std.mem.eql(u8, op, "sc_schema_scores")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false}");
            return true;
        }
        const left: usize = 196;
        const top: usize = 34;
        const cw: usize = 34;
        const chh: usize = 40;
        const raw = ctx.alloc.alloc(f32, cw * chh) catch {
            try out.writeAll("{\"ok\":false}");
            return true;
        };
        defer ctx.alloc.free(raw);
        for (0..chh) |y| {
            for (0..cw) |x| {
                raw[y * cw + x] = @floatFromInt(ctx.gray[(top + y) * FW + left + x]);
            }
        }
        const blur3 = gaussianBlurAuto(ctx.alloc, eng, raw, cw, chh, 3) orelse {
            try out.writeAll("{\"ok\":false}");
            return true;
        };
        defer ctx.alloc.free(blur3);
        const blur7 = gaussianBlurAuto(ctx.alloc, eng, blur3, cw, chh, 7) orelse {
            try out.writeAll("{\"ok\":false}");
            return true;
        };
        defer ctx.alloc.free(blur7);
        const edges = ctx.alloc.alloc(f32, cw * chh) catch {
            try out.writeAll("{\"ok\":false}");
            return true;
        };
        defer ctx.alloc.free(edges);
        for (0..cw * chh) |i| edges[i] = blur3[i] - blur7[i];

        const names = [_][]const u8{ "schema_1_assets", "schema_2_assets", "schema_3_assets" };
        try out.writeAll("{\"ok\":true,\"scores\":[");
        for (names, 0..) |nm, ni| {
            if (ni > 0) try out.writeByte(',');
            var score: f64 = -1;
            if (loadTemplateSet(ctx, eng, nm)) |set| {
                if (set.variants.len > 0) {
                    const v = set.variants[0];
                    const twu: usize = @intCast(v.tw);
                    const thu: usize = @intCast(v.th);
                    const tf = ctx.alloc.alloc(f32, twu * thu) catch null;
                    if (tf) |tbuf| {
                        defer ctx.alloc.free(tbuf);
                        for (0..twu * thu) |i| tbuf[i] = @floatFromInt(v.gray[i]);
                        if (twu <= cw and thu <= chh) {
                            if (eng.cv.cc_match_gray_f32) |m| {
                                var sc: f64 = -1;
                                var mx: c_int = 0;
                                var my: c_int = 0;
                                if (m(edges.ptr, cw, chh, tbuf.ptr, v.tw, v.th, 0, 0, cw, chh, &sc, &mx, &my) == 0) score = sc;
                            } else {
                                score = ccoeffMaxFloat(edges, cw, chh, tbuf, twu, thu);
                            }
                        }
                    }
                }
            }
            try out.print("{d:.6}", .{score});
        }
        try out.writeAll("]}");
        return true;
    }
    if (std.mem.eql(u8, op, "sc_ocr_lines")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"items\":[]}");
            return true;
        }
        const box = argBox(obj, "box") orelse {
            try out.writeAll("{\"ok\":false,\"items\":[]}");
            return true;
        };
        const ib = toInternalBox(box) orelse {
            try out.writeAll("{\"ok\":true,\"items\":[]}");
            return true;
        };
        const crop = cropRgbGray3x(ctx, ib) orelse {
            try out.writeAll("{\"ok\":true,\"items\":[]}");
            return true;
        };
        defer ctx.alloc.free(crop.gray);
        const lines = ocrGrayImage(ctx, eng, crop.gray, crop.w, crop.h);
        defer freeOcrOut(ctx.alloc, lines);
        const left_f: f64 = @floatFromInt(ib[0]);
        const top_f: f64 = @floatFromInt(ib[1]);
        try out.writeAll("{\"ok\":true,\"items\":[");
        for (lines, 0..) |ln, i| {
            if (i > 0) try out.writeByte(',');
            const xb = 2.0 * (left_f + ln.x / 3.0);
            const yb = 2.0 * (top_f + ln.y / 3.0);
            try out.writeAll("{\"t\":");
            try writeJsonStr(out, ln.text);
            try out.print(",\"x\":{d:.3},\"y\":{d:.3},\"w\":{d:.3},\"h\":{d:.3}}}", .{ xb, yb, 2.0 * ln.w / 3.0, 2.0 * ln.h / 3.0 });
        }
        try out.writeAll("]}");
        return true;
    }
    if (std.mem.eql(u8, op, "sc_ocr_blue_mask")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"txts\":[]}");
            return true;
        }
        const box = argBox(obj, "box") orelse .{ 1950, 190, 2380, 250 };
        const ib = toInternalBox(box) orelse {
            try out.writeAll("{\"ok\":true,\"txts\":[]}");
            return true;
        };
        const cw: usize = @intCast(ib[2] - ib[0]);
        const chh: usize = @intCast(ib[3] - ib[1]);
        const mask = ctx.alloc.alloc(u8, cw * chh) catch {
            try out.writeAll("{\"ok\":false,\"txts\":[]}");
            return true;
        };
        defer ctx.alloc.free(mask);
        for (0..chh) |y| {
            for (0..cw) |x| {
                const o = ((@as(usize, @intCast(ib[1])) + y) * FW + @as(usize, @intCast(ib[0])) + x) * 3;
                const r: i32 = ctx.rgb[o];
                const b: i32 = ctx.rgb[o + 2];
                const blue = (b - r > 40) and (b > 120);
                mask[y * cw + x] = if (blue) 0 else 255;
            }
        }
        const gw = cw * 3;
        const gh = chh * 3;
        const mask3 = ctx.alloc.alloc(u8, gw * gh) catch {
            try out.writeAll("{\"ok\":false,\"txts\":[]}");
            return true;
        };
        defer ctx.alloc.free(mask3);
        // PIL: mask.resize((w * 3, h * 3), Image.Resampling.LANCZOS)
        if (!resampleGrayInto(ctx.alloc, mask, cw, chh, cw, gw, gh, .lanczos3, mask3)) {
            try out.writeAll("{\"ok\":false,\"txts\":[]}");
            return true;
        }
        const lines = ocrGrayImage(ctx, eng, mask3, gw, gh);
        defer freeOcrOut(ctx.alloc, lines);
        try out.writeAll("{\"ok\":true,\"txts\":[");
        for (lines, 0..) |ln, i| {
            if (i > 0) try out.writeByte(',');
            try writeJsonStr(out, ln.text);
        }
        try out.writeAll("]}");
        return true;
    }
    if (std.mem.eql(u8, op, "sc_road_check")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"result\":0}");
            return true;
        }
        const av = obj.get("a") orelse {
            try out.writeAll("{\"ok\":false,\"result\":0}");
            return true;
        };
        const bv = obj.get("b") orelse {
            try out.writeAll("{\"ok\":false,\"result\":0}");
            return true;
        };
        if (av != .array or bv != .array or av.array.items.len < 2 or bv.array.items.len < 2) {
            try out.writeAll("{\"ok\":false,\"result\":0}");
            return true;
        }
        const a = [2]i32{ @intFromFloat(@round(jsonNum(av.array.items[0]))), @intFromFloat(@round(jsonNum(av.array.items[1]))) };
        const b = [2]i32{ @intFromFloat(@round(jsonNum(bv.array.items[0]))), @intFromFloat(@round(jsonNum(bv.array.items[1]))) };
        const scale = getF64(obj, "scale", 1.0);
        try out.print("{{\"ok\":true,\"result\":{}}}", .{roadCheck(ctx, a, b, scale)});
        return true;
    }
    if (std.mem.eql(u8, op, "sc_map_route_above")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"above\":false}");
            return true;
        }
        const y0: usize = 12;
        const y1: usize = 70;
        const x0: usize = 40;
        const x1: usize = 1235;
        const rows: f64 = @floatFromInt(y1 - y0);
        var cols_above: usize = 0;
        var x: usize = x0;
        while (x < x1) : (x += 1) {
            var cnt: usize = 0;
            var y: usize = y0;
            while (y < y1) : (y += 1) {
                const o = (y * FW + x) * 3;
                if (isBlue(ctx.rgb[o], ctx.rgb[o + 1], ctx.rgb[o + 2])) cnt += 1;
            }
            if (@as(f64, @floatFromInt(cnt)) / rows > 0.34) cols_above += 1;
        }
        try out.print("{{\"ok\":true,\"above\":{s}}}", .{if (cols_above >= 6) "true" else "false"});
        return true;
    }
    if (std.mem.eql(u8, op, "sc_save_frame")) {
        if (!ensureFrame(ctx, eng)) {
            try out.writeAll("{\"ok\":false,\"saved\":false}");
            return true;
        }
        const path = getStr(obj, "path", "");
        var saved = false;
        if (path.len > 0) {
            var sink = stb_mod.WriteSink{ .allocator = ctx.alloc };
            defer sink.deinit();
            if (eng.stb.write_png_to_func(stb_mod.writeCallback, &sink, @intCast(FW), @intCast(FH), 3, ctx.rgb.ptr, @intCast(FW * 3)) != 0 and !sink.failed) {
                if (std.fs.path.dirname(path)) |dir| {
                    if (dir.len > 0) std.Io.Dir.cwd().createDirPath(ctx.io, dir) catch {};
                }
                if (std.Io.Dir.cwd().createFile(ctx.io, path, .{})) |f| {
                    defer f.close(ctx.io);
                    var write_ok = true;
                    f.writeStreamingAll(ctx.io, sink.buf.items) catch {
                        write_ok = false;
                    };
                    saved = write_ok;
                } else |_| {}
            }
        }
        try out.print("{{\"ok\":true,\"saved\":{s}}}", .{if (saved) "true" else "false"});
        return true;
    }
    try out.writeAll("{\"ok\":false,\"error\":\"unknown_op\"}");
    return true;
}

fn writeJsonStr(out: *std.Io.Writer, s: []const u8) !void {
    try out.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try out.writeAll("\\\""),
            '\\' => try out.writeAll("\\\\"),
            '\n' => try out.writeAll("\\n"),
            '\r' => try out.writeAll("\\r"),
            '\t' => try out.writeAll("\\t"),
            else => {
                if (c < 0x20) {
                    try out.print("\\u{x:0>4}", .{c});
                } else {
                    try out.writeByte(c);
                }
            },
        }
    }
    try out.writeByte('"');
}
