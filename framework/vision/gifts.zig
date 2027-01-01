//! Pure-Zig E.G.O Gift icon pack (`NLGIFT01` v1) and alpha-masked RGB NCC matcher.
//!
//! Stores downsampled `icon_size x icon_size` RGBA8 gift sprites (default 64x64)
//! fetched from the community asset CDN (1:1 identical art to in-game icons,
//! transparent background, zero language dependence). Matching skips transparent
//! pixels (`alpha < 200`) and optionally skips the outer `margin_frac` border so
//! tier numerals (`I`-`IV`) and keyword corner badges never tank the score.
//!
//! Binary layout (all integers little-endian):
//!   - 32B header: magic "NLGIFT01", u16 version (1), u16 icon_size,
//!                 u32 count, u32 index_hash, u32 index_bytes, u64 payload_hash
//!   - Sorted index entries (sorted by `id` ascending):
//!       u16 id_len, [id_len]u8 id, u32 offset, u8 tier,
//!       u8 alpha_x0, u8 alpha_y0, u8 alpha_x1, u8 alpha_y1, u8 flags
//!   - Concatenated RGBA8 payloads (`icon_size * icon_size * 4` bytes each)

const std = @import("std");

pub const default_filename = "limbus_gifts.bin";
pub const default_icon_size: u16 = 64;
pub const magic = "NLGIFT01";
pub const format_version: u16 = 1;
pub const header_size: usize = 32;
pub const entry_meta_bytes: usize = 10; // u32 offset + u8 tier + 4*u8 bbox + u8 flags

pub const PackError = error{
    InvalidHeader,
    InvalidSize,
    InvalidIndex,
    ChecksumMismatch,
    UnexpectedEof,
    OutOfMemory,
};

pub const Header = struct {
    icon_size: u16,
    count: usize,
    index_hash: u32,
    index_bytes: usize,
    payload_hash: u64,
};

pub const PackItem = struct {
    id: []const u8,
    tier: u8 = 0,
    flags: u8 = 0,
    rgba: []const u8, // icon_size * icon_size * 4
};

pub const IndexEntry = struct {
    id: []const u8,
    offset: u32,
    tier: u8,
    bbox: [4]u8, // x0, y0, x1, y1 inclusive in icon_size coords
    flags: u8,
};

pub const MatchOptions = struct {
    crop: ?[4]i32 = null, // x0, y0, x1, y1 in scene pixels
    sizes: []const i32 = &.{ 84, 96, 160 }, // approximate rendered square icon sizes
    candidate_ids: ?[]const []const u8 = null,
    margin_frac: f32 = 0.125, // skip outer 1/8 to avoid tier numerals & keyword badges
    alpha_thresh: u8 = 200,
    min_score: f32 = 0.72,
    top_k: usize = 5,
    coarse_stride: usize = 2,
};

pub const MatchHit = struct {
    id: []const u8, // borrows from LoadedPack
    score: f32,
    x: i32, // center x in scene pixels
    y: i32, // center y in scene pixels
    size: i32,
    tier: u8,
};

pub fn hashIndex32(index_bytes: []const u8) u32 {
    return @truncate(std.hash.Wyhash.hash(0x4E4C_4749_4654_3031, index_bytes));
}

pub fn hashPayload(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0x4E4C_4750_4159_3031, bytes);
}

pub fn computeAlphaBbox(rgba: []const u8, icon_size: u16, alpha_thresh: u8) [4]u8 {
    const s: usize = icon_size;
    var minx: usize = s;
    var miny: usize = s;
    var maxx: usize = 0;
    var maxy: usize = 0;
    var found = false;
    for (0..s) |y| {
        const row = y * s * 4;
        for (0..s) |x| {
            if (rgba[row + x * 4 + 3] >= alpha_thresh) {
                if (x < minx) minx = x;
                if (x > maxx) maxx = x;
                if (y < miny) miny = y;
                if (y > maxy) maxy = y;
                found = true;
            }
        }
    }
    if (!found) return .{ 0, 0, 0, 0 };
    return .{
        @intCast(@min(255, minx)),
        @intCast(@min(255, miny)),
        @intCast(@min(255, maxx)),
        @intCast(@min(255, maxy)),
    };
}

pub fn writeHeader(buf: *[header_size]u8, icon_size: u16, count: u32, index_hash: u32, index_bytes: u32, payload_hash: u64) void {
    @memcpy(buf[0..8], magic);
    std.mem.writeInt(u16, buf[8..10], format_version, .little);
    std.mem.writeInt(u16, buf[10..12], icon_size, .little);
    std.mem.writeInt(u32, buf[12..16], count, .little);
    std.mem.writeInt(u32, buf[16..20], index_hash, .little);
    std.mem.writeInt(u32, buf[20..24], index_bytes, .little);
    std.mem.writeInt(u64, buf[24..32], payload_hash, .little);
}

pub fn parseHeader(buf: []const u8) ?Header {
    if (buf.len < header_size) return null;
    if (!std.mem.eql(u8, buf[0..8], magic)) return null;
    if (std.mem.readInt(u16, buf[8..10], .little) != format_version) return null;
    const icon_size = std.mem.readInt(u16, buf[10..12], .little);
    if (icon_size < 8 or icon_size > 256) return null;
    return .{
        .icon_size = icon_size,
        .count = std.mem.readInt(u32, buf[12..16], .little),
        .index_hash = std.mem.readInt(u32, buf[16..20], .little),
        .index_bytes = std.mem.readInt(u32, buf[20..24], .little),
        .payload_hash = std.mem.readInt(u64, buf[24..32], .little),
    };
}

pub fn buildPack(alloc: std.mem.Allocator, icon_size: u16, items: []const PackItem) ![]u8 {
    if (icon_size < 8 or icon_size > 256) return PackError.InvalidSize;
    const expected_rgba: usize = @as(usize, icon_size) * @as(usize, icon_size) * 4;

    const sorted = try alloc.dupe(PackItem, items);
    defer alloc.free(sorted);
    std.mem.sort(PackItem, sorted, {}, struct {
        fn less(_: void, a: PackItem, b: PackItem) bool {
            return std.mem.lessThan(u8, a.id, b.id);
        }
    }.less);

    var index_buf: std.ArrayList(u8) = .empty;
    defer index_buf.deinit(alloc);
    var payload_buf: std.ArrayList(u8) = .empty;
    defer payload_buf.deinit(alloc);

    try payload_buf.ensureTotalCapacity(alloc, sorted.len * expected_rgba);
    for (sorted) |it| {
        if (it.id.len == 0 or it.id.len > 65535) return PackError.InvalidIndex;
        if (it.rgba.len != expected_rgba) return PackError.InvalidSize;
        const offset: u32 = @intCast(payload_buf.items.len);
        try payload_buf.appendSlice(alloc, it.rgba);
        const bbox = computeAlphaBbox(it.rgba, icon_size, 200);

        var len_bytes: [2]u8 = undefined;
        std.mem.writeInt(u16, &len_bytes, @intCast(it.id.len), .little);
        try index_buf.appendSlice(alloc, &len_bytes);
        try index_buf.appendSlice(alloc, it.id);
        var meta: [entry_meta_bytes]u8 = undefined;
        std.mem.writeInt(u32, meta[0..4], offset, .little);
        meta[4] = it.tier;
        meta[5] = bbox[0];
        meta[6] = bbox[1];
        meta[7] = bbox[2];
        meta[8] = bbox[3];
        meta[9] = it.flags;
        try index_buf.appendSlice(alloc, &meta);
    }

    const idx_hash = hashIndex32(index_buf.items);
    const pay_hash = hashPayload(payload_buf.items);
    var hdr: [header_size]u8 = undefined;
    writeHeader(&hdr, icon_size, @intCast(sorted.len), idx_hash, @intCast(index_buf.items.len), pay_hash);

    const out = try alloc.alloc(u8, header_size + index_buf.items.len + payload_buf.items.len);
    @memcpy(out[0..header_size], &hdr);
    @memcpy(out[header_size .. header_size + index_buf.items.len], index_buf.items);
    @memcpy(out[header_size + index_buf.items.len ..], payload_buf.items);
    return out;
}

const PreparedSample = struct {
    x: u16,
    y: u16,
    r: f32,
    g: f32,
    b: f32,
};

pub const LoadedPack = struct {
    raw: []u8,
    icon_size: u16,
    entries: []IndexEntry,
    payload: []const u8,
    id_map: std.StringHashMap(usize),

    pub fn fromBytes(alloc: std.mem.Allocator, raw: []u8) PackError!LoadedPack {
        const hdr = parseHeader(raw) orelse return PackError.InvalidHeader;
        if (raw.len < header_size + hdr.index_bytes) return PackError.UnexpectedEof;
        const idx_slice = raw[header_size .. header_size + hdr.index_bytes];
        if (hashIndex32(idx_slice) != hdr.index_hash) return PackError.ChecksumMismatch;
        const payload = raw[header_size + hdr.index_bytes ..];
        const expected_rgba: usize = @as(usize, hdr.icon_size) * @as(usize, hdr.icon_size) * 4;
        if (payload.len != hdr.count * expected_rgba) return PackError.InvalidSize;
        if (hashPayload(payload) != hdr.payload_hash) return PackError.ChecksumMismatch;

        const entries = try alloc.alloc(IndexEntry, hdr.count);
        errdefer alloc.free(entries);
        var id_map = std.StringHashMap(usize).init(alloc);
        errdefer id_map.deinit();

        var pos: usize = 0;
        for (0..hdr.count) |i| {
            if (pos + 2 > idx_slice.len) return PackError.InvalidIndex;
            const id_len = std.mem.readInt(u16, idx_slice[pos..][0..2], .little);
            pos += 2;
            if (pos + id_len + entry_meta_bytes > idx_slice.len) return PackError.InvalidIndex;
            const id = idx_slice[pos .. pos + id_len];
            pos += id_len;
            const offset = std.mem.readInt(u32, idx_slice[pos..][0..4], .little);
            const tier = idx_slice[pos + 4];
            const bbox = [4]u8{ idx_slice[pos + 5], idx_slice[pos + 6], idx_slice[pos + 7], idx_slice[pos + 8] };
            const flags = idx_slice[pos + 9];
            pos += entry_meta_bytes;
            if (@as(usize, offset) + expected_rgba > payload.len) return PackError.InvalidIndex;
            entries[i] = .{
                .id = id,
                .offset = offset,
                .tier = tier,
                .bbox = bbox,
                .flags = flags,
            };
            try id_map.put(id, i);
        }
        if (pos != idx_slice.len) return PackError.InvalidIndex;

        return .{
            .raw = raw,
            .icon_size = hdr.icon_size,
            .entries = entries,
            .payload = payload,
            .id_map = id_map,
        };
    }

    pub fn openFile(alloc: std.mem.Allocator, io: std.Io, path: []const u8) !LoadedPack {
        const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(64 << 20));
        errdefer alloc.free(raw);
        return LoadedPack.fromBytes(alloc, raw);
    }

    pub fn deinit(self: *LoadedPack, alloc: std.mem.Allocator) void {
        self.id_map.deinit();
        alloc.free(self.entries);
        alloc.free(self.raw);
    }

    pub fn entryRgba(self: *const LoadedPack, idx: usize) []const u8 {
        const e = self.entries[idx];
        const sz: usize = @as(usize, self.icon_size) * @as(usize, self.icon_size) * 4;
        return self.payload[e.offset .. e.offset + sz];
    }

    pub fn findIndex(self: *const LoadedPack, id: []const u8) ?usize {
        return self.id_map.get(id);
    }

    /// Alpha-masked 3-channel RGB NCC over a BGRA8 (or RGBA8 when `scene_is_bgra=false`) frame.
    /// Downsamples the search crop once per requested icon size so every gift sprite runs at
    /// native `icon_size x icon_size` resolution with zero per-gift resizing overhead.
    pub fn matchRegion(
        self: *const LoadedPack,
        alloc: std.mem.Allocator,
        scene: []const u8,
        scene_w: i32,
        scene_h: i32,
        scene_is_bgra: bool,
        opts: MatchOptions,
        out_hits: []MatchHit,
    ) !usize {
        if (scene_w <= 0 or scene_h <= 0 or out_hits.len == 0) return 0;
        const need: usize = @as(usize, @intCast(scene_w)) * @as(usize, @intCast(scene_h)) * 4;
        if (scene.len < need) return 0;

        const c_raw = opts.crop orelse [4]i32{ 0, 0, scene_w, scene_h };
        const x0 = std.math.clamp(c_raw[0], 0, scene_w);
        const y0 = std.math.clamp(c_raw[1], 0, scene_h);
        const x1 = std.math.clamp(c_raw[2], x0, scene_w);
        const y1 = std.math.clamp(c_raw[3], y0, scene_h);
        const cw = x1 - x0;
        const ch = y1 - y0;
        if (cw < 8 or ch < 8) return 0;

        // Gather candidate gift indices.
        var cand_list: std.ArrayList(usize) = .empty;
        defer cand_list.deinit(alloc);
        if (opts.candidate_ids) |ids| {
            for (ids) |id| {
                if (self.findIndex(id)) |idx| {
                    try cand_list.append(alloc, idx);
                }
            }
        } else {
            try cand_list.ensureTotalCapacity(alloc, self.entries.len);
            for (0..self.entries.len) |idx| {
                try cand_list.append(alloc, idx);
            }
        }
        if (cand_list.items.len == 0) return 0;

        // Track best hit per gift ID across all requested sizes.
        var best_hits: std.ArrayList(MatchHit) = .empty;
        defer best_hits.deinit(alloc);

        const icon_sz: usize = self.icon_size;
        const margin_px: usize = @intFromFloat(@round(@as(f32, @floatFromInt(icon_sz)) * std.math.clamp(opts.margin_frac, 0.0, 0.35)));
        const inner_start = margin_px;
        const inner_end = if (icon_sz > margin_px) icon_sz - margin_px else icon_sz;

        // Precompute zero-mean masked RGB samples for each candidate (sampled at step=2 for speed,
        // refined at step=1 around the best location per gift/size).
        const Prepared = struct {
            idx: usize,
            coarse: []PreparedSample,
            coarse_norm: f32,
            full: []PreparedSample,
            full_norm: f32,
        };
        var prepared = try alloc.alloc(Prepared, cand_list.items.len);
        var prepared_count: usize = 0;
        defer {
            for (prepared[0..prepared_count]) |p| {
                alloc.free(p.coarse);
                alloc.free(p.full);
            }
            alloc.free(prepared);
        }

        for (cand_list.items) |idx| {
            const rgba = self.entryRgba(idx);
            const full_s = try buildPreparedSamples(alloc, rgba, icon_sz, inner_start, inner_end, opts.alpha_thresh, 1, true);
            if (full_s.samples.len < 24 or full_s.norm < 1e-3) {
                alloc.free(full_s.samples);
                continue;
            }
            const coarse_s = try buildPreparedSamples(alloc, rgba, icon_sz, inner_start, inner_end, opts.alpha_thresh, 2, true);
            if (coarse_s.samples.len < 12 or coarse_s.norm < 1e-3) {
                alloc.free(full_s.samples);
                alloc.free(coarse_s.samples);
                continue;
            }
            prepared[prepared_count] = .{
                .idx = idx,
                .coarse = coarse_s.samples,
                .coarse_norm = coarse_s.norm,
                .full = full_s.samples,
                .full_norm = full_s.norm,
            };
            prepared_count += 1;
        }
        if (prepared_count == 0) return 0;

        // Reusable downsampled RGB buffer for the crop.
        var crop_rgb: std.ArrayList(f32) = .empty;
        defer crop_rgb.deinit(alloc);
        const c_stride: usize = @max(1, opts.coarse_stride);

        for (opts.sizes) |req_sz| {
            if (req_sz < 16 or req_sz > cw or req_sz > ch) continue;
            const scale: f64 = @as(f64, @floatFromInt(icon_sz)) / @as(f64, @floatFromInt(req_sz));
            const dw: usize = @intFromFloat(@round(@as(f64, @floatFromInt(cw)) * scale));
            const dh: usize = @intFromFloat(@round(@as(f64, @floatFromInt(ch)) * scale));
            if (dw < icon_sz or dh < icon_sz) continue;

            try crop_rgb.resize(alloc, dw * dh * 3);
            downsampleCropRgb(scene, @intCast(scene_w), x0, y0, cw, ch, scene_is_bgra, crop_rgb.items, dw, dh);

            const max_ox = dw - icon_sz;
            const max_oy = dh - icon_sz;

            for (prepared[0..prepared_count]) |p| {
                // Coarse scan
                var best_sc: f32 = -1.0;
                var best_ox: usize = 0;
                var best_oy: usize = 0;
                var oy: usize = 0;
                while (oy <= max_oy) : (oy += c_stride) {
                    var ox: usize = 0;
                    while (ox <= max_ox) : (ox += c_stride) {
                        const sc = scoreMaskedNcc(crop_rgb.items, dw, ox, oy, p.coarse, p.coarse_norm);
                        if (sc > best_sc) {
                            best_sc = sc;
                            best_ox = ox;
                            best_oy = oy;
                        }
                    }
                }
                // Local stride-1 full refinement around coarse peak
                const rx0 = best_ox -| (c_stride + 2);
                const ry0 = best_oy -| (c_stride + 2);
                const rx1 = @min(max_ox, best_ox + c_stride + 2);
                const ry1 = @min(max_oy, best_oy + c_stride + 2);
                var fine_sc: f32 = -1.0;
                var fine_ox: usize = best_ox;
                var fine_oy: usize = best_oy;
                var fy: usize = ry0;
                while (fy <= ry1) : (fy += 1) {
                    var fx: usize = rx0;
                    while (fx <= rx1) : (fx += 1) {
                        const sc = scoreMaskedNcc(crop_rgb.items, dw, fx, fy, p.full, p.full_norm);
                        if (sc > fine_sc) {
                            fine_sc = sc;
                            fine_ox = fx;
                            fine_oy = fy;
                        }
                    }
                }
                if (fine_sc < opts.min_score) continue;

                const cx = x0 + @as(i32, @intFromFloat(@round((@as(f64, @floatFromInt(fine_ox)) + @as(f64, @floatFromInt(icon_sz)) * 0.5) / scale)));
                const cy = y0 + @as(i32, @intFromFloat(@round((@as(f64, @floatFromInt(fine_oy)) + @as(f64, @floatFromInt(icon_sz)) * 0.5) / scale)));
                const entry = self.entries[p.idx];
                const cand_hit = MatchHit{
                    .id = entry.id,
                    .score = fine_sc,
                    .x = cx,
                    .y = cy,
                    .size = req_sz,
                    .tier = entry.tier,
                };
                var replaced = false;
                for (best_hits.items) |*bh| {
                    if (std.mem.eql(u8, bh.id, cand_hit.id)) {
                        if (cand_hit.score > bh.score) bh.* = cand_hit;
                        replaced = true;
                        break;
                    }
                }
                if (!replaced) try best_hits.append(alloc, cand_hit);
            }
        }

        std.mem.sort(MatchHit, best_hits.items, {}, struct {
            fn greater(_: void, a: MatchHit, b: MatchHit) bool {
                return a.score > b.score;
            }
        }.greater);

        const n = @min(@min(out_hits.len, opts.top_k), best_hits.items.len);
        @memcpy(out_hits[0..n], best_hits.items[0..n]);
        return n;
    }
};

fn buildPreparedSamples(
    alloc: std.mem.Allocator,
    rgba: []const u8,
    icon_sz: usize,
    inner_start: usize,
    inner_end: usize,
    alpha_thresh: u8,
    step: usize,
    erode_1px: bool,
) !struct { samples: []PreparedSample, norm: f32 } {
    var list: std.ArrayList(PreparedSample) = .empty;
    errdefer list.deinit(alloc);
    var sum_r: f64 = 0;
    var sum_g: f64 = 0;
    var sum_b: f64 = 0;
    var y: usize = inner_start;
    while (y < inner_end) : (y += step) {
        const row = y * icon_sz * 4;
        var x: usize = inner_start;
        while (x < inner_end) : (x += step) {
            const o = row + x * 4;
            if (rgba[o + 3] < alpha_thresh) continue;
            if (erode_1px and (x == 0 or y == 0 or x + 1 >= icon_sz or y + 1 >= icon_sz or
                rgba[o - 4 + 3] < alpha_thresh or rgba[o + 4 + 3] < alpha_thresh or
                rgba[o - icon_sz * 4 + 3] < alpha_thresh or rgba[o + icon_sz * 4 + 3] < alpha_thresh))
            {
                continue;
            }
            const r: f32 = @floatFromInt(rgba[o]);
            const g: f32 = @floatFromInt(rgba[o + 1]);
            const b: f32 = @floatFromInt(rgba[o + 2]);
            try list.append(alloc, .{ .x = @intCast(x), .y = @intCast(y), .r = r, .g = g, .b = b });
            sum_r += r;
            sum_g += g;
            sum_b += b;
        }
    }
    if (list.items.len == 0) return .{ .samples = try list.toOwnedSlice(alloc), .norm = 0 };
    const inv_n: f64 = 1.0 / @as(f64, @floatFromInt(list.items.len));
    const mr: f32 = @floatCast(sum_r * inv_n);
    const mg: f32 = @floatCast(sum_g * inv_n);
    const mb: f32 = @floatCast(sum_b * inv_n);
    var acc: f64 = 0;
    for (list.items) |*s| {
        s.r -= mr;
        s.g -= mg;
        s.b -= mb;
        acc += @as(f64, s.r) * s.r + @as(f64, s.g) * s.g + @as(f64, s.b) * s.b;
    }
    return .{ .samples = try list.toOwnedSlice(alloc), .norm = @floatCast(@sqrt(acc)) };
}

fn downsampleCropRgb(
    scene: []const u8,
    scene_w: usize,
    x0: i32,
    y0: i32,
    cw: i32,
    ch: i32,
    is_bgra: bool,
    dst: []f32,
    dw: usize,
    dh: usize,
) void {
    const fw: f64 = @floatFromInt(cw);
    const fh: f64 = @floatFromInt(ch);
    const fx0: f64 = @floatFromInt(x0);
    const fy0: f64 = @floatFromInt(y0);
    const rx_step = fw / @as(f64, @floatFromInt(dw));
    const ry_step = fh / @as(f64, @floatFromInt(dh));

    for (0..dh) |dy| {
        const sy_f = fy0 + (@as(f64, @floatFromInt(dy)) + 0.5) * ry_step;
        const sy0: usize = @intFromFloat(@max(0.0, sy_f - ry_step * 0.5));
        const sy1: usize = @max(sy0 + 1, @as(usize, @intFromFloat(@min(@as(f64, @floatFromInt(y0 + ch)), sy_f + ry_step * 0.5))));
        for (0..dw) |dx| {
            const sx_f = fx0 + (@as(f64, @floatFromInt(dx)) + 0.5) * rx_step;
            const sx0: usize = @intFromFloat(@max(0.0, sx_f - rx_step * 0.5));
            const sx1: usize = @max(sx0 + 1, @as(usize, @intFromFloat(@min(@as(f64, @floatFromInt(x0 + cw)), sx_f + rx_step * 0.5))));
            var sr: u32 = 0;
            var sg: u32 = 0;
            var sb: u32 = 0;
            var cnt: u32 = 0;
            var sy = sy0;
            while (sy < sy1) : (sy += 1) {
                const row = sy * scene_w * 4;
                var sx = sx0;
                while (sx < sx1) : (sx += 1) {
                    const o = row + sx * 4;
                    if (is_bgra) {
                        sb += scene[o];
                        sg += scene[o + 1];
                        sr += scene[o + 2];
                    } else {
                        sr += scene[o];
                        sg += scene[o + 1];
                        sb += scene[o + 2];
                    }
                    cnt += 1;
                }
            }
            const inv: f32 = 1.0 / @as(f32, @floatFromInt(@max(1, cnt)));
            const di = (dy * dw + dx) * 3;
            dst[di] = @as(f32, @floatFromInt(sr)) * inv;
            dst[di + 1] = @as(f32, @floatFromInt(sg)) * inv;
            dst[di + 2] = @as(f32, @floatFromInt(sb)) * inv;
        }
    }
}

fn scoreMaskedNcc(
    crop_rgb: []const f32,
    dw: usize,
    ox: usize,
    oy: usize,
    samples: []const PreparedSample,
    tmpl_norm: f32,
) f32 {
    var sr: f32 = 0;
    var sg: f32 = 0;
    var sb: f32 = 0;
    for (samples) |s| {
        const di = ((oy + s.y) * dw + (ox + s.x)) * 3;
        sr += crop_rgb[di];
        sg += crop_rgb[di + 1];
        sb += crop_rgb[di + 2];
    }
    const inv_n = 1.0 / @as(f32, @floatFromInt(samples.len));
    const mr = sr * inv_n;
    const mg = sg * inv_n;
    const mb = sb * inv_n;

    var dot: f32 = 0;
    var pnorm_sq: f32 = 0;
    for (samples) |s| {
        const di = ((oy + s.y) * dw + (ox + s.x)) * 3;
        const dr = crop_rgb[di] - mr;
        const dg = crop_rgb[di + 1] - mg;
        const db = crop_rgb[di + 2] - mb;
        dot += dr * s.r + dg * s.g + db * s.b;
        pnorm_sq += dr * dr + dg * dg + db * db;
    }
    if (pnorm_sq < 1e-2) return 0;
    return dot / (@sqrt(pnorm_sq) * tmpl_norm);
}

pub fn resolvePackPath(alloc: std.mem.Allocator, image_root: []const u8) ![]u8 {
    if (std.fs.path.dirname(image_root)) |parent| {
        return std.fs.path.join(alloc, &.{ parent, default_filename });
    }
    return alloc.dupe(u8, default_filename);
}

// ---------------------------------------------------------------- Unit Tests

test "NLGIFT01 round-trip and masked RGB NCC distinguish colored icons with corner badges" {
    const testing = std.testing;
    const alloc = testing.allocator;
    const sz: u16 = 32;
    const bytes_per = @as(usize, sz) * @as(usize, sz) * 4;

    // Build two distinct transparent icons: red circle vs blue square.
    const red_icon = try alloc.alloc(u8, bytes_per);
    defer alloc.free(red_icon);
    @memset(red_icon, 0);
    const blue_icon = try alloc.alloc(u8, bytes_per);
    defer alloc.free(blue_icon);
    @memset(blue_icon, 0);

    for (0..sz) |y| {
        for (0..sz) |x| {
            const o = (y * sz + x) * 4;
            const dx = @as(i32, @intCast(x)) - 16;
            const dy = @as(i32, @intCast(y)) - 16;
            if (dx * dx + dy * dy <= 100) {
                red_icon[o] = if (x < 16) 220 else 150;
                red_icon[o + 1] = 40;
                red_icon[o + 2] = if (y < 16) 40 else 90;
                red_icon[o + 3] = 255;
            }
            if (x >= 8 and x <= 23 and y >= 8 and y <= 23) {
                blue_icon[o] = if (y < 16) 35 else 80;
                blue_icon[o + 1] = 90;
                blue_icon[o + 2] = if (x < 16) 235 else 150;
                blue_icon[o + 3] = 255;
            }
        }
    }

    const pack_bytes = try buildPack(alloc, sz, &.{
        .{ .id = "9002", .tier = 3, .rgba = blue_icon },
        .{ .id = "9001", .tier = 1, .rgba = red_icon },
    });
    defer alloc.free(pack_bytes);

    var pack = try LoadedPack.fromBytes(alloc, try alloc.dupe(u8, pack_bytes));
    defer pack.deinit(alloc);
    try testing.expectEqual(@as(usize, 2), pack.entries.len);
    try testing.expectEqualStrings("9001", pack.entries[0].id);
    try testing.expectEqual(@as(u8, 1), pack.entries[0].tier);

    // Render red_icon scaled to 48x48 onto a dark-brown 96x96 BGRA scene with bright yellow corner badge.
    const sw: usize = 96;
    const sh: usize = 96;
    const scene = try alloc.alloc(u8, sw * sh * 4);
    defer alloc.free(scene);
    for (0..sw * sh) |i| {
        scene[i * 4 + 0] = 24; // B
        scene[i * 4 + 1] = 28; // G
        scene[i * 4 + 2] = 38; // R
        scene[i * 4 + 3] = 255;
    }
    const px0: usize = 20;
    const py0: usize = 22;
    const dst_sz: usize = 48;
    for (0..dst_sz) |y| {
        for (0..dst_sz) |x| {
            const sx = (x * sz) / dst_sz;
            const sy = (y * sz) / dst_sz;
            const so = (sy * sz + sx) * 4;
            if (red_icon[so + 3] >= 200) {
                const do = ((py0 + y) * sw + (px0 + x)) * 4;
                scene[do + 0] = red_icon[so + 2]; // BGRA
                scene[do + 1] = red_icon[so + 1];
                scene[do + 2] = red_icon[so + 0];
            }
        }
    }
    // Bright corner badge simulating tier numeral IV.
    for (py0..py0 + 6) |y| {
        for (px0..px0 + 6) |x| {
            const do = (y * sw + x) * 4;
            scene[do + 0] = 20;
            scene[do + 1] = 220;
            scene[do + 2] = 255;
        }
    }

    var hits: [4]MatchHit = undefined;
    const n = try pack.matchRegion(alloc, scene, @intCast(sw), @intCast(sh), true, .{
        .sizes = &.{48},
        .min_score = 0.75,
        .margin_frac = 0.125,
    }, &hits);
    try testing.expect(n >= 1);
    try testing.expectEqualStrings("9001", hits[0].id);
    try testing.expect(hits[0].score > 0.90);
    try testing.expect(@abs(hits[0].x - 44) <= 2);
    try testing.expect(@abs(hits[0].y - 46) <= 2);
}
