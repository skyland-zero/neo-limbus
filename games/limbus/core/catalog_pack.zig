//! Single-file uncompressed binary catalog pack (`NLCAT01` v1) for Limbus Company UI assets.
//!
//! Stores raw WebP/PNG portrait and icon bytes verbatim (zero re-encoding, zero resolution loss):
//!   - 32B header (`NLCAT01`, version 1, entry count, index hash/size, payload hash)
//!   - Sorted key index (~15 KB resident RAM for 359 assets)
//!   - 4-byte-aligned concatenated raw WebP/PNG payloads
//!
//! Runtime reads individual entries on demand via `readPositionalAll` with size/mtime
//! validation for atomic hot-swap safety and no long-held Windows file handle.

const std = @import("std");

pub const default_filename = "limbus_catalog.bin";
pub const magic = "NLCAT01";
pub const format_version: u16 = 1;
pub const header_size: usize = 32;
pub const entry_meta_bytes: usize = 10; // u8 kind + u8 pad + u32 offset + u32 len

pub const ContentKind = enum(u8) {
    webp = 0,
    png = 1,

    pub fn contentType(self: ContentKind) []const u8 {
        return switch (self) {
            .webp => "image/webp",
            .png => "image/png",
        };
    }

    pub fn fromPath(rel: []const u8) ?ContentKind {
        if (std.mem.endsWith(u8, rel, ".webp")) return .webp;
        if (std.mem.endsWith(u8, rel, ".png")) return .png;
        return null;
    }
};

pub const PackError = error{
    InvalidHeader,
    InvalidSize,
    InvalidIndex,
    ChecksumMismatch,
    PackModified,
    UnexpectedEof,
};

pub fn hashIndex32(index_bytes: []const u8) u32 {
    return @truncate(std.hash.Wyhash.hash(0x4E4C_4341_5430_3100, index_bytes));
}

pub fn hashPayload(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0x4E4C_4350_4159_3031, bytes);
}

pub const Header = struct {
    count: usize,
    index_hash: u32,
    index_bytes: usize,
    payload_hash: u64,
};

pub fn writeHeader(buf: *[header_size]u8, count: u32, index_hash: u32, index_bytes: u32, payload_hash: u64) void {
    @memcpy(buf[0..7], magic);
    buf[7] = 0;
    std.mem.writeInt(u16, buf[8..10], format_version, .little);
    std.mem.writeInt(u16, buf[10..12], 0, .little);
    std.mem.writeInt(u32, buf[12..16], count, .little);
    std.mem.writeInt(u32, buf[16..20], index_hash, .little);
    std.mem.writeInt(u32, buf[20..24], index_bytes, .little);
    std.mem.writeInt(u64, buf[24..32], payload_hash, .little);
}

pub fn parseHeader(buf: []const u8) ?Header {
    if (buf.len < header_size) return null;
    if (!std.mem.eql(u8, buf[0..7], magic) or buf[7] != 0) return null;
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
    key: []const u8,
    kind: ContentKind,
    offset: u32,
    len: u32,
};

pub const LoadedPack = struct {
    path: []u8,
    file_size: u64,
    mtime_ns: i96,
    index_buf: []u8,
    entries: []IndexEntry,
    data_offset: usize,
    payload_hash: u64,
    etag_buf: [20]u8,
    etag_len: usize,

    pub fn etag(self: *const LoadedPack) []const u8 {
        return self.etag_buf[0..self.etag_len];
    }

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

            const kind_raw = index_buf[pos];
            const kind: ContentKind = switch (kind_raw) {
                0 => .webp,
                1 => .png,
                else => return error.InvalidIndex,
            };
            const rel_off = std.mem.readInt(u32, index_buf[pos + 2 ..][0..4], .little);
            const item_len = std.mem.readInt(u32, index_buf[pos + 6 ..][0..4], .little);
            pos += entry_meta_bytes;

            if (@as(u64, rel_off) + @as(u64, item_len) > data_total) return error.InvalidSize;
            if (i > 0 and std.mem.order(u8, entries[i - 1].key, key) != .lt) return error.InvalidIndex;

            entries[i] = .{
                .key = key,
                .kind = kind,
                .offset = rel_off,
                .len = item_len,
            };
        }
        if (pos != index_buf.len) return error.InvalidIndex;

        const path_copy = try alloc.dupe(u8, path);
        errdefer alloc.free(path_copy);

        var etag_buf: [20]u8 = undefined;
        const etag_slice = std.fmt.bufPrint(&etag_buf, "\"{x:0>16}\"", .{hdr.payload_hash}) catch unreachable;

        return .{
            .path = path_copy,
            .file_size = st.size,
            .mtime_ns = st.mtime.nanoseconds,
            .index_buf = index_buf,
            .entries = entries,
            .data_offset = data_offset,
            .payload_hash = hdr.payload_hash,
            .etag_buf = etag_buf,
            .etag_len = etag_slice.len,
        };
    }

    pub fn find(self: *const LoadedPack, key: []const u8) ?IndexEntry {
        var lo: usize = 0;
        var hi: usize = self.entries.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            switch (std.mem.order(u8, self.entries[mid].key, key)) {
                .eq => return self.entries[mid],
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        return null;
    }

    pub fn readEntryOwned(self: *const LoadedPack, alloc: std.mem.Allocator, io: std.Io, e: IndexEntry) ![]u8 {
        if (e.len == 0) return alloc.alloc(u8, 0);
        const file = try std.Io.Dir.cwd().openFile(io, self.path, .{});
        defer file.close(io);
        const st = try file.stat(io);
        if (st.size != self.file_size or st.mtime.nanoseconds != self.mtime_ns) {
            return error.PackModified;
        }
        const buf = try alloc.alloc(u8, e.len);
        errdefer alloc.free(buf);
        const abs_off: u64 = @as(u64, self.data_offset) + @as(u64, e.offset);
        const got = try file.readPositionalAll(io, buf, abs_off);
        if (got != e.len) return error.UnexpectedEof;
        return buf;
    }
};

pub const PackItem = struct {
    key: []const u8,
    kind: ContentKind,
    data: []const u8,
};

fn itemLess(_: void, a: PackItem, b: PackItem) bool {
    return std.mem.order(u8, a.key, b.key) == .lt;
}

pub const EncodeStats = struct {
    entry_count: usize,
    index_bytes: usize,
    payload_bytes: usize,
    total_bytes: usize,
    payload_hash: u64,
};

fn alignUp4(n: usize) usize {
    return (n + 3) & ~@as(usize, 3);
}

pub fn encodePack(alloc: std.mem.Allocator, items: []PackItem) !struct { bytes: []u8, stats: EncodeStats } {
    std.sort.block(PackItem, items, {}, itemLess);

    var index_bytes: usize = 0;
    var payload_bytes: usize = 0;
    for (items, 0..) |it, i| {
        if (it.key.len == 0 or it.key.len > std.math.maxInt(u16)) return error.InvalidIndex;
        if (i > 0 and std.mem.order(u8, items[i - 1].key, it.key) != .lt) return error.InvalidIndex;
        index_bytes += 2 + it.key.len + entry_meta_bytes;
        payload_bytes = alignUp4(payload_bytes);
        payload_bytes = std.math.add(usize, payload_bytes, it.data.len) catch return error.InvalidSize;
    }

    const total_bytes = header_size + index_bytes + payload_bytes;
    const out = try alloc.alloc(u8, total_bytes);
    errdefer alloc.free(out);
    @memset(out, 0);

    const index_slice = out[header_size .. header_size + index_bytes];
    const payload_slice = out[header_size + index_bytes ..];

    var ipos: usize = 0;
    var ppos: usize = 0;
    for (items) |it| {
        ppos = alignUp4(ppos);
        const rel_off: u32 = @intCast(ppos);
        if (it.data.len > 0) {
            @memcpy(payload_slice[ppos .. ppos + it.data.len], it.data);
            ppos += it.data.len;
        }

        std.mem.writeInt(u16, index_slice[ipos..][0..2], @intCast(it.key.len), .little);
        ipos += 2;
        @memcpy(index_slice[ipos .. ipos + it.key.len], it.key);
        ipos += it.key.len;

        index_slice[ipos] = @intFromEnum(it.kind);
        index_slice[ipos + 1] = 0;
        std.mem.writeInt(u32, index_slice[ipos + 2 ..][0..4], rel_off, .little);
        std.mem.writeInt(u32, index_slice[ipos + 6 ..][0..4], @intCast(it.data.len), .little);
        ipos += entry_meta_bytes;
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
            .index_bytes = index_bytes,
            .payload_bytes = payload_bytes,
            .total_bytes = total_bytes,
            .payload_hash = phash,
        },
    };
}

test "catalog_pack encode/open/find/read round-trip and tamper check" {
    const testing = std.testing;
    const alloc = testing.allocator;
    const io = testing.io;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var items = [_]PackItem{
        .{ .key = "sinners/yi_sang.webp", .kind = .webp, .data = "RIFF\x00\x00\x00\x00WEBP123" },
        .{ .key = "icons/Burn.webp", .kind = .webp, .data = "RIFF\x01\x02\x03\x04WEBP!" },
        .{ .key = "identities/10415.webp", .kind = .webp, .data = "XYZ" },
    };
    const enc = try encodePack(alloc, &items);
    defer alloc.free(enc.bytes);
    try testing.expectEqual(@as(usize, 3), enc.stats.entry_count);

    var f = try tmp.dir.createFile(io, "test.bin", .{ .truncate = true });
    try f.writeStreamingAll(io, enc.bytes);
    f.close(io);

    const full_path = try std.fs.path.join(alloc, &.{ ".zig-cache", "tmp", &tmp.sub_path, "test.bin" });
    defer alloc.free(full_path);

    var loaded = try LoadedPack.openFile(alloc, io, full_path);
    defer loaded.deinit(alloc);

    try testing.expect(loaded.find("missing.webp") == null);
    const e1 = loaded.find("identities/10415.webp").?;
    const b1 = try loaded.readEntryOwned(alloc, io, e1);
    defer alloc.free(b1);
    try testing.expectEqualStrings("XYZ", b1);
    try testing.expectEqual(@as(u32, 0), e1.offset % 4);

    const e2 = loaded.find("sinners/yi_sang.webp").?;
    const b2 = try loaded.readEntryOwned(alloc, io, e2);
    defer alloc.free(b2);
    try testing.expectEqualStrings("RIFF\x00\x00\x00\x00WEBP123", b2);
    try testing.expectEqual(@as(u32, 0), e2.offset % 4);

    // Flip one index byte and confirm checksum rejection.
    enc.bytes[header_size] ^= 0xff;
    var f2 = try tmp.dir.createFile(io, "bad.bin", .{ .truncate = true });
    try f2.writeStreamingAll(io, enc.bytes);
    f2.close(io);
    const bad_path = try std.fs.path.join(alloc, &.{ ".zig-cache", "tmp", &tmp.sub_path, "bad.bin" });
    defer alloc.free(bad_path);
    try testing.expectError(error.ChecksumMismatch, LoadedPack.openFile(alloc, io, bad_path));
}
