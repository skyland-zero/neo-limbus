//! Single-file binary template pack (`NLTMPL02` v2) for Limbus Company.
//!
//! Modeled after neo-fgo's `AGPAK01` (`asset_pack.zig`), upgraded with 1/4-scale
//! coarse pyramid blocks for fast coarse-to-fine `aggressive` / `multi` matching:
//! - Offline packer (`zig build build-templates`) crops black borders from `*_assets.png` and
//!   `*_bbox.png`, converts to 1-channel `GRAY8` via OpenCV `COLOR_RGBA2GRAY` (bit-exact with
//!   runtime), and prebakes a 1/4-scale `INTER_AREA` coarse `GRAY8` block immediately after
//!   each 1x payload (allowing single-syscall contiguous read at 1440p).
//! - `*_bbox.png` entries store only their 1440p-base non-black bbox (0 bytes payload).
//! - Runtime loads only the 32B header + sorted index (~53 KB resident RAM) and reads individual
//!   slices on demand via `readPositionalAll` (no long-held Windows file handle, allowing atomic
//!   hot-swap without sharing violations, with size/mtime validation + automatic reload).

const std = @import("std");

pub const default_filename = "limbus_templates.bin";
pub const magic = "NLTMPL02";
pub const format_version: u16 = 2;
pub const header_size: usize = 32;
pub const entry_meta_bytes: usize = 38;

pub const flag_has_bbox: u8 = 1 << 0;
pub const flag_bbox_only: u8 = 1 << 1;
pub const flag_has_coarse: u8 = 1 << 2;

pub const min_coarse_src_dim: i32 = 24;

pub const PackError = error{
    InvalidHeader,
    InvalidSize,
    InvalidIndex,
    ChecksumMismatch,
    PackModified,
    UnexpectedEof,
};

pub fn hashIndex32(index_bytes: []const u8) u32 {
    return @truncate(std.hash.Wyhash.hash(0x4E4C_4944_5830_3200, index_bytes));
}

pub fn hashPayload(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0x4E4C_5041_5930_3200, bytes);
}

pub const Header = struct {
    count: usize,
    index_hash: u32,
    index_bytes: usize,
    payload_hash: u64,
};

pub fn writeHeader(buf: *[header_size]u8, count: u32, index_hash: u32, index_bytes: u32, payload_hash: u64) void {
    @memcpy(buf[0..8], magic);
    std.mem.writeInt(u16, buf[8..10], format_version, .little);
    std.mem.writeInt(u16, buf[10..12], 0, .little);
    std.mem.writeInt(u32, buf[12..16], count, .little);
    std.mem.writeInt(u32, buf[16..20], index_hash, .little);
    std.mem.writeInt(u32, buf[20..24], index_bytes, .little);
    std.mem.writeInt(u64, buf[24..32], payload_hash, .little);
}

pub fn parseHeader(buf: []const u8) ?Header {
    if (buf.len < header_size) return null;
    if (!std.mem.eql(u8, buf[0..8], magic)) return null;
    const ver = std.mem.readInt(u16, buf[8..10], .little);
    if (ver != format_version) return null;
    return .{
        .count = std.mem.readInt(u32, buf[12..16], .little),
        .index_hash = std.mem.readInt(u32, buf[16..20], .little),
        .index_bytes = std.mem.readInt(u32, buf[20..24], .little),
        .payload_hash = std.mem.readInt(u64, buf[24..32], .little),
    };
}

pub const IndexEntry = struct {
    /// Relative key using forward slashes, e.g. `"dark/zh_cn/home/back_assets.png"`.
    key: []const u8,
    flags: u8,
    orig_w: u16,
    orig_h: u16,
    /// 1440p-base exclusive non-black bbox `[x1, y1, x2, y2]`.
    bbox: [4]u16,
    /// Tight cropped 1x `GRAY8` dimensions (0x0 when `isBboxOnly()`).
    gray_w: u16,
    gray_h: u16,
    /// Byte offset relative to payload start (`header_size + index_bytes`).
    offset: u32,
    len: u32,
    /// Prebaked 1/4-scale `GRAY8` dimensions (0x0 when absent).
    coarse_w: u16,
    coarse_h: u16,
    /// Byte offset relative to payload start (contiguous at `offset + len` when present).
    coarse_offset: u32,
    coarse_len: u32,

    pub fn hasBbox(self: IndexEntry) bool {
        return (self.flags & flag_has_bbox) != 0;
    }

    pub fn isBboxOnly(self: IndexEntry) bool {
        return (self.flags & flag_bbox_only) != 0;
    }

    pub fn hasCoarse(self: IndexEntry) bool {
        return (self.flags & flag_has_coarse) != 0 and self.coarse_w > 0 and self.coarse_h > 0 and self.coarse_len > 0;
    }

    pub fn bboxI32(self: IndexEntry) [4]i32 {
        return .{
            @intCast(self.bbox[0]),
            @intCast(self.bbox[1]),
            @intCast(self.bbox[2]),
            @intCast(self.bbox[3]),
        };
    }
};

/// Fast 32-bit masked scan for non-black RGB pixels (`R|G|B != 0`) in tightly packed RGBA8.
/// Returns exclusive `[x1, y1, x2, y2]` or `{0, 0, 0, 0}` if all black.
pub fn computeRgbaNonBlackBbox(ptr: [*]const u8, iw: usize, ih: usize) [4]i32 {
    var ox1: usize = iw;
    var oy1: usize = ih;
    var ox2: usize = 0;
    var oy2: usize = 0;
    var found = false;
    for (0..ih) |yy| {
        const row = ptr + yy * iw * 4;
        var row_first: usize = iw;
        var row_last: usize = 0;
        for (0..iw) |xx| {
            const v = std.mem.readInt(u32, row[xx * 4 ..][0..4], .little);
            if ((v & 0x00FFFFFF) != 0) {
                if (row_first == iw) row_first = xx;
                row_last = xx + 1;
            }
        }
        if (row_first < iw) {
            if (!found) {
                oy1 = yy;
                found = true;
            }
            oy2 = yy + 1;
            if (row_first < ox1) ox1 = row_first;
            if (row_last > ox2) ox2 = row_last;
        }
    }
    if (!found) return .{ 0, 0, 0, 0 };
    return .{ @intCast(ox1), @intCast(oy1), @intCast(ox2), @intCast(oy2) };
}

/// Resolves `<dirname(image_root)>/limbus_templates.bin` (caller frees).
pub fn resolvePackPath(alloc: std.mem.Allocator, image_root: []const u8) ![]u8 {
    const trimmed = std.mem.trimEnd(u8, image_root, "/\\");
    if (std.fs.path.dirname(trimmed)) |parent| {
        if (parent.len > 0) return std.fs.path.join(alloc, &.{ parent, default_filename });
    }
    return alloc.dupe(u8, default_filename);
}

pub const LoadedPack = struct {
    path: []u8,
    file_size: u64,
    mtime_ns: i96,
    index_buf: []u8,
    entries: []IndexEntry,
    data_offset: usize,
    payload_hash: u64,

    pub fn deinit(self: *LoadedPack, alloc: std.mem.Allocator) void {
        if (self.entries.len > 0) alloc.free(self.entries);
        if (self.index_buf.len > 0) alloc.free(self.index_buf);
        if (self.path.len > 0) alloc.free(self.path);
        self.* = undefined;
    }

    pub fn openFile(alloc: std.mem.Allocator, io: std.Io, path: []const u8) !LoadedPack {
        const file = try std.Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        const st = try file.stat(io);
        if (st.size < header_size or st.size > 512 * 1024 * 1024) return error.InvalidSize;

        var hdr_buf: [header_size]u8 = undefined;
        const hgot = try file.readPositionalAll(io, &hdr_buf, 0);
        if (hgot != header_size) return error.InvalidHeader;
        const hdr = parseHeader(&hdr_buf) orelse return error.InvalidHeader;

        const data_offset = std.math.add(usize, header_size, hdr.index_bytes) catch return error.InvalidSize;
        if (@as(u64, data_offset) > st.size) return error.InvalidSize;

        const index_buf = try alloc.alloc(u8, hdr.index_bytes);
        errdefer alloc.free(index_buf);
        if (hdr.index_bytes > 0) {
            const igot = try file.readPositionalAll(io, index_buf, header_size);
            if (igot != hdr.index_bytes) return error.InvalidIndex;
        }
        if (hashIndex32(index_buf) != hdr.index_hash) return error.ChecksumMismatch;

        const data_total: u64 = st.size - @as(u64, data_offset);
        const entries = try alloc.alloc(IndexEntry, hdr.count);
        errdefer alloc.free(entries);

        var pos: usize = 0;
        for (0..hdr.count) |i| {
            if (pos + 2 > index_buf.len) return error.InvalidIndex;
            const klen = std.mem.readInt(u16, index_buf[pos..][0..2], .little);
            pos += 2;
            if (pos + klen + entry_meta_bytes > index_buf.len) return error.InvalidIndex;
            const key = index_buf[pos .. pos + klen];
            pos += klen;

            const flags = index_buf[pos];
            pos += 2; // flags + pad
            const orig_w = std.mem.readInt(u16, index_buf[pos..][0..2], .little);
            const orig_h = std.mem.readInt(u16, index_buf[pos + 2 ..][0..2], .little);
            const bx1 = std.mem.readInt(u16, index_buf[pos + 4 ..][0..2], .little);
            const by1 = std.mem.readInt(u16, index_buf[pos + 6 ..][0..2], .little);
            const bx2 = std.mem.readInt(u16, index_buf[pos + 8 ..][0..2], .little);
            const by2 = std.mem.readInt(u16, index_buf[pos + 10 ..][0..2], .little);
            const gray_w = std.mem.readInt(u16, index_buf[pos + 12 ..][0..2], .little);
            const gray_h = std.mem.readInt(u16, index_buf[pos + 14 ..][0..2], .little);
            const rel_off = std.mem.readInt(u32, index_buf[pos + 16 ..][0..4], .little);
            const item_len = std.mem.readInt(u32, index_buf[pos + 20 ..][0..4], .little);
            const coarse_w = std.mem.readInt(u16, index_buf[pos + 24 ..][0..2], .little);
            const coarse_h = std.mem.readInt(u16, index_buf[pos + 26 ..][0..2], .little);
            const coarse_off = std.mem.readInt(u32, index_buf[pos + 28 ..][0..4], .little);
            const coarse_len = std.mem.readInt(u32, index_buf[pos + 32 ..][0..4], .little);
            pos += 36;

            if (@as(u64, rel_off) + @as(u64, item_len) > data_total) return error.InvalidSize;
            if (item_len != @as(u64, gray_w) * @as(u64, gray_h)) return error.InvalidIndex;
            if (@as(u64, coarse_off) + @as(u64, coarse_len) > data_total) return error.InvalidSize;
            if (coarse_len != @as(u64, coarse_w) * @as(u64, coarse_h)) return error.InvalidIndex;
            if (i > 0 and std.mem.order(u8, entries[i - 1].key, key) != .lt) return error.InvalidIndex;

            entries[i] = .{
                .key = key,
                .flags = flags,
                .orig_w = orig_w,
                .orig_h = orig_h,
                .bbox = .{ bx1, by1, bx2, by2 },
                .gray_w = gray_w,
                .gray_h = gray_h,
                .offset = rel_off,
                .len = item_len,
                .coarse_w = coarse_w,
                .coarse_h = coarse_h,
                .coarse_offset = coarse_off,
                .coarse_len = coarse_len,
            };
        }
        if (pos != index_buf.len) return error.InvalidIndex;

        const path_copy = try alloc.dupe(u8, path);
        errdefer alloc.free(path_copy);

        return .{
            .path = path_copy,
            .file_size = st.size,
            .mtime_ns = st.mtime.nanoseconds,
            .index_buf = index_buf,
            .entries = entries,
            .data_offset = data_offset,
            .payload_hash = hdr.payload_hash,
        };
    }

    pub fn findIndex(self: *const LoadedPack, key: []const u8) ?usize {
        var lo: usize = 0;
        var hi: usize = self.entries.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            switch (std.mem.order(u8, self.entries[mid].key, key)) {
                .eq => return mid,
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        return null;
    }

    pub fn find(self: *const LoadedPack, key: []const u8) ?IndexEntry {
        const idx = self.findIndex(key) orelse return null;
        return self.entries[idx];
    }

    fn readRangeOwned(self: *const LoadedPack, alloc: std.mem.Allocator, io: std.Io, rel_off: u32, byte_len: u32) ![]u8 {
        if (byte_len == 0) return alloc.alloc(u8, 0);
        const file = try std.Io.Dir.cwd().openFile(io, self.path, .{});
        defer file.close(io);
        const st = try file.stat(io);
        if (st.size != self.file_size or st.mtime.nanoseconds != self.mtime_ns) {
            return error.PackModified;
        }
        const buf = try alloc.alloc(u8, byte_len);
        errdefer alloc.free(buf);
        const abs_off: u64 = @as(u64, self.data_offset) + @as(u64, rel_off);
        const got = try file.readPositionalAll(io, buf, abs_off);
        if (got != byte_len) return error.UnexpectedEof;
        return buf;
    }

    /// Reads an entry's 1x `GRAY8` bytes on demand, verifying size/mtime for hot-swap safety.
    pub fn readEntryOwned(self: *const LoadedPack, alloc: std.mem.Allocator, io: std.Io, e: IndexEntry) ![]u8 {
        return self.readRangeOwned(alloc, io, e.offset, e.len);
    }

    /// Reads BOTH 1x `gray` and 1/4x `coarse` in a single file open + positional read when contiguous.
    pub fn readEntryAndCoarseOwned(
        self: *const LoadedPack,
        alloc: std.mem.Allocator,
        io: std.Io,
        e: IndexEntry,
    ) !struct { gray: []u8, coarse: []u8 } {
        if (e.hasCoarse() and e.coarse_offset == e.offset + e.len) {
            const total = try std.math.add(u32, e.len, e.coarse_len);
            const combined = try self.readRangeOwned(alloc, io, e.offset, total);
            defer alloc.free(combined);
            const gray = try alloc.dupe(u8, combined[0..e.len]);
            errdefer alloc.free(gray);
            const coarse = try alloc.dupe(u8, combined[e.len .. e.len + e.coarse_len]);
            return .{ .gray = gray, .coarse = coarse };
        }
        const gray = try self.readRangeOwned(alloc, io, e.offset, e.len);
        errdefer alloc.free(gray);
        const coarse: []u8 = if (e.hasCoarse())
            try self.readRangeOwned(alloc, io, e.coarse_offset, e.coarse_len)
        else
            &.{};
        return .{ .gray = gray, .coarse = coarse };
    }
};

/// Input item for `encodePack`.
pub const PackItem = struct {
    key: []const u8,
    flags: u8,
    orig_w: u16,
    orig_h: u16,
    bbox: [4]u16,
    gray_w: u16,
    gray_h: u16,
    gray: []const u8,
    coarse_w: u16 = 0,
    coarse_h: u16 = 0,
    coarse: []const u8 = &.{},
};

fn itemLess(_: void, a: PackItem, b: PackItem) bool {
    return std.mem.order(u8, a.key, b.key) == .lt;
}

pub const EncodeStats = struct {
    entry_count: usize,
    coarse_count: usize,
    index_bytes: usize,
    gray_bytes: usize,
    coarse_bytes: usize,
    payload_bytes: usize,
    total_bytes: usize,
    payload_hash: u64,
};

/// Encodes `items` (sorted in-place by `key`) into a single `NLTMPL02` binary buffer.
pub fn encodePack(alloc: std.mem.Allocator, items: []PackItem) !struct { bytes: []u8, stats: EncodeStats } {
    std.sort.block(PackItem, items, {}, itemLess);

    var index_bytes: usize = 0;
    var gray_bytes: usize = 0;
    var coarse_bytes: usize = 0;
    var coarse_count: usize = 0;
    for (items, 0..) |it, i| {
        if (it.key.len > std.math.maxInt(u16)) return error.InvalidIndex;
        if (i > 0 and std.mem.order(u8, items[i - 1].key, it.key) != .lt) return error.InvalidIndex;
        if (it.gray.len != @as(usize, it.gray_w) * @as(usize, it.gray_h)) return error.InvalidSize;
        if (it.coarse.len != @as(usize, it.coarse_w) * @as(usize, it.coarse_h)) return error.InvalidSize;
        index_bytes += 2 + it.key.len + entry_meta_bytes;
        gray_bytes += it.gray.len;
        coarse_bytes += it.coarse.len;
        if (it.coarse.len > 0) coarse_count += 1;
    }

    const payload_bytes = gray_bytes + coarse_bytes;
    const total_bytes = header_size + index_bytes + payload_bytes;
    const out = try alloc.alloc(u8, total_bytes);
    errdefer alloc.free(out);

    const index_slice = out[header_size .. header_size + index_bytes];
    const payload_slice = out[header_size + index_bytes ..];

    var ipos: usize = 0;
    var ppos: usize = 0;
    for (items) |it| {
        const gray_off: u32 = @intCast(ppos);
        if (it.gray.len > 0) {
            @memcpy(payload_slice[ppos .. ppos + it.gray.len], it.gray);
            ppos += it.gray.len;
        }
        const coarse_off: u32 = @intCast(ppos);
        if (it.coarse.len > 0) {
            @memcpy(payload_slice[ppos .. ppos + it.coarse.len], it.coarse);
            ppos += it.coarse.len;
        }

        std.mem.writeInt(u16, index_slice[ipos..][0..2], @intCast(it.key.len), .little);
        ipos += 2;
        @memcpy(index_slice[ipos .. ipos + it.key.len], it.key);
        ipos += it.key.len;

        var flags = it.flags;
        if (it.coarse.len > 0) flags |= flag_has_coarse;
        index_slice[ipos] = flags;
        index_slice[ipos + 1] = 0;
        ipos += 2;
        std.mem.writeInt(u16, index_slice[ipos..][0..2], it.orig_w, .little);
        std.mem.writeInt(u16, index_slice[ipos + 2 ..][0..2], it.orig_h, .little);
        std.mem.writeInt(u16, index_slice[ipos + 4 ..][0..2], it.bbox[0], .little);
        std.mem.writeInt(u16, index_slice[ipos + 6 ..][0..2], it.bbox[1], .little);
        std.mem.writeInt(u16, index_slice[ipos + 8 ..][0..2], it.bbox[2], .little);
        std.mem.writeInt(u16, index_slice[ipos + 10 ..][0..2], it.bbox[3], .little);
        std.mem.writeInt(u16, index_slice[ipos + 12 ..][0..2], it.gray_w, .little);
        std.mem.writeInt(u16, index_slice[ipos + 14 ..][0..2], it.gray_h, .little);
        std.mem.writeInt(u32, index_slice[ipos + 16 ..][0..4], gray_off, .little);
        std.mem.writeInt(u32, index_slice[ipos + 20 ..][0..4], @intCast(it.gray.len), .little);
        std.mem.writeInt(u16, index_slice[ipos + 24 ..][0..2], it.coarse_w, .little);
        std.mem.writeInt(u16, index_slice[ipos + 26 ..][0..2], it.coarse_h, .little);
        std.mem.writeInt(u32, index_slice[ipos + 28 ..][0..4], coarse_off, .little);
        std.mem.writeInt(u32, index_slice[ipos + 32 ..][0..4], @intCast(it.coarse.len), .little);
        ipos += 36;
    }
    std.debug.assert(ipos == index_bytes);
    std.debug.assert(ppos == payload_bytes);

    const ihash = hashIndex32(index_slice);
    const phash = hashPayload(payload_slice);
    writeHeader(out[0..header_size], @intCast(items.len), ihash, @intCast(index_bytes), phash);

    return .{
        .bytes = out,
        .stats = .{
            .entry_count = items.len,
            .coarse_count = coarse_count,
            .index_bytes = index_bytes,
            .gray_bytes = gray_bytes,
            .coarse_bytes = coarse_bytes,
            .payload_bytes = payload_bytes,
            .total_bytes = total_bytes,
            .payload_hash = phash,
        },
    };
}
