//! NFPCH01 binary patch archive: pure-Zig Gear-CDC rolling-hash delta over arbitrary files
//! (`.bin` catalog/templates, `.exe`, `.dll`, `.nshc`, `.lua`), stored as:
//!   - 32B header (`NFPCH01\0`, version 1, entry_count, index_len, raw_stream_len)
//!   - Sorted entry index (mode 0 = full raw bytes, mode 1 = base_sha256 + COPY/LIT ops)
//!   - Solid XZ stream of concatenated raw bytes / op streams (reuses `7z.exe -txz` & std.compress.xz)
//!
//! Applying a patch validates exact `base_sha256` before reconstructing and verifies exact
//! `target_sha256` after reconstructing using O(1) ~64 KiB streaming buffers.

const std = @import("std");
const pkg = @import("package.zig");

pub const magic = "NFPCH01\x00";
pub const version: u32 = 1;
pub const fixed_header_len: usize = 32;
pub const max_index_len: usize = 64 * 1024 * 1024;
pub const max_entries: usize = 100_000;
pub const max_single_file_diff: u64 = 128 * 1024 * 1024;

// Gear-CDC parameters: ~4 KiB average chunk size (min 1 KiB, max 16 KiB).
const cdc_min_chunk: usize = 1024;
const cdc_max_chunk: usize = 16 * 1024;
const cdc_mask: u64 = 0x0FFF;
const cdc_min_match: usize = 64;
const cdc_max_bucket: usize = 4;

pub const EntryMode = enum(u8) {
    full = 0,
    patch = 1,
};

pub const OpTag = enum(u8) {
    copy = 0,
    lit = 1,
};

pub const Entry = struct {
    path: []u8,
    mode: EntryMode,
    target_size: u64,
    target_sha256: [32]u8,
    base_size: u64 = 0,
    base_sha256: [32]u8 = @splat(0),
    op_count: u32 = 0,
};

pub const ApplyProgress = struct {
    ctx: *anyopaque,
    cb: *const fn (ctx: *anyopaque, entries_done: usize, entries_total: usize, bytes_done: u64, bytes_total: u64) void,
};

pub const DiffStats = struct {
    entries: usize = 0,
    full_entries: usize = 0,
    patched_entries: usize = 0,
    copied_bytes: u64 = 0,
    literal_bytes: u64 = 0,
    raw_stream_bytes: u64 = 0,
    target_total_bytes: u64 = 0,
};

/// Deterministic SplitMix64-derived 256-entry Gear hash table.
const gear_table: [256]u64 = blk: {
    @setEvalBranchQuota(20_000);
    var t: [256]u64 = undefined;
    var state: u64 = 0x4E46_5043_4830_3100; // "NFPCH01\0"
    for (0..256) |i| {
        state +%= 0x9E37_79B9_7F4A_7C15;
        var z = state;
        z = (z ^ (z >> 30)) *% 0xBF58_476D_1CE4_E5B9;
        z = (z ^ (z >> 27)) *% 0x94D0_49BB_1331_11EB;
        t[i] = z ^ (z >> 31);
    }
    break :blk t;
};

fn findBoundary(data: []const u8, start: usize) usize {
    const remaining = data.len - start;
    if (remaining <= cdc_min_chunk) return data.len;
    const max_end = start + @min(remaining, cdc_max_chunk);
    var i = start + cdc_min_chunk;
    var h: u64 = 0;
    while (i < max_end) : (i += 1) {
        h = (h << 1) +% gear_table[data[i]];
        if ((h & cdc_mask) == 0) return i + 1;
    }
    return max_end;
}

const OffsetBucket = struct {
    offsets: [cdc_max_bucket]u32 = @splat(0),
    len: u8 = 0,

    fn push(self: *OffsetBucket, off: u32) void {
        if (self.len < cdc_max_bucket) {
            self.offsets[self.len] = off;
            self.len += 1;
        }
    }
};

fn hashBytes(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0x5041_5443_4843_4443, bytes);
}

const DiffOp = union(enum) {
    copy: struct { src_offset: u64, len: u32 },
    lit: struct { start: usize, len: u32 },
};

fn appendCopy(alloc: std.mem.Allocator, ops: *std.ArrayList(DiffOp), src_offset: u64, len: u64) !void {
    var cur_off = src_offset;
    var left = len;
    while (left > 0) {
        const chunk: u32 = @intCast(@min(left, std.math.maxInt(u32)));
        if (ops.items.len > 0) {
            switch (ops.items[ops.items.len - 1]) {
                .copy => |*prev| {
                    if (prev.src_offset + prev.len == cur_off and @as(u64, prev.len) + chunk <= std.math.maxInt(u32)) {
                        prev.len += chunk;
                        cur_off += chunk;
                        left -= chunk;
                        continue;
                    }
                },
                else => {},
            }
        }
        try ops.append(alloc, .{ .copy = .{ .src_offset = cur_off, .len = chunk } });
        cur_off += chunk;
        left -= chunk;
    }
}

fn appendLit(alloc: std.mem.Allocator, ops: *std.ArrayList(DiffOp), start: usize, len: usize) !void {
    var cur_start = start;
    var left = len;
    while (left > 0) {
        const chunk: u32 = @intCast(@min(left, std.math.maxInt(u32)));
        if (ops.items.len > 0) {
            switch (ops.items[ops.items.len - 1]) {
                .lit => |*prev| {
                    if (prev.start + prev.len == cur_start and @as(u64, prev.len) + chunk <= std.math.maxInt(u32)) {
                        prev.len += chunk;
                        cur_start += chunk;
                        left -= chunk;
                        continue;
                    }
                },
                else => {},
            }
        }
        try ops.append(alloc, .{ .lit = .{ .start = cur_start, .len = chunk } });
        cur_start += chunk;
        left -= chunk;
    }
}

fn findBestMatch(base: []const u8, index: *const std.AutoHashMapUnmanaged(u64, OffsetBucket), target: []const u8, pos: usize, anchor_end: usize) ?struct { src_off: usize, match_len: usize } {
    const anchor = target[pos..anchor_end];
    if (anchor.len < cdc_min_match) return null;
    const h = hashBytes(anchor);
    const bucket = index.get(h) orelse return null;

    var best_off: usize = 0;
    var best_len: usize = 0;
    const max_target_rem = target.len - pos;
    for (bucket.offsets[0..bucket.len]) |off_u32| {
        const off: usize = off_u32;
        if (off + anchor.len > base.len) continue;
        if (!std.mem.eql(u8, base[off .. off + anchor.len], anchor)) continue;
        // Extend match forward byte-by-byte across arbitrarily long identical spans
        // (coalesces unchanged multi-MB WebP/template/code runs into one COPY op).
        var mlen = anchor.len;
        const limit = @min(base.len - off, max_target_rem);
        while (mlen < limit) {
            const rem = limit - mlen;
            const step = @min(rem, 4096);
            if (std.mem.eql(u8, base[off + mlen .. off + mlen + step], target[pos + mlen .. pos + mlen + step])) {
                mlen += step;
            } else {
                var k: usize = 0;
                while (k < step and base[off + mlen + k] == target[pos + mlen + k]) : (k += 1) {}
                mlen += k;
                break;
            }
        }
        if (mlen > best_len) {
            best_len = mlen;
            best_off = off;
        }
    }
    if (best_len == 0) return null;
    return .{ .src_off = best_off, .match_len = best_len };
}

pub const EncodedDiff = struct {
    ops: std.ArrayList(DiffOp),
    copied_bytes: u64,
    literal_bytes: u64,

    pub fn deinit(self: *EncodedDiff, alloc: std.mem.Allocator) void {
        self.ops.deinit(alloc);
    }

    pub fn streamBytes(self: *const EncodedDiff) u64 {
        var total: u64 = 0;
        for (self.ops.items) |op| {
            switch (op) {
                .copy => total += 1 + 8 + 4,
                .lit => |l| total += 1 + 4 + l.len,
            }
        }
        return total;
    }

    /// Returns true if patch op stream is meaningfully smaller than emitting raw target bytes.
    pub fn isBeneficial(self: *const EncodedDiff, target_len: usize) bool {
        if (target_len < 256) return false;
        const sb = self.streamBytes();
        // Require at least 10% raw savings and at least 128 bytes saved before paying patch overhead.
        return self.copied_bytes > 0 and sb + 128 < target_len and sb * 10 <= @as(u64, target_len) * 9;
    }
};

/// Computes a Gear-CDC COPY/LIT diff from `base` to `target`.
pub fn computeDiff(alloc: std.mem.Allocator, base: []const u8, target: []const u8) !EncodedDiff {
    var result = EncodedDiff{ .ops = .empty, .copied_bytes = 0, .literal_bytes = 0 };
    errdefer result.deinit(alloc);
    if (base.len < cdc_min_match or target.len < cdc_min_match or base.len > std.math.maxInt(u32)) {
        if (target.len > 0) {
            try appendLit(alloc, &result.ops, 0, target.len);
            result.literal_bytes = target.len;
        }
        return result;
    }

    // 1. Index CDC chunks of `base` (by chunk hash) AND also remember fixed 64B probes?
    // Pure CDC anchors match shifted identical regions cleanly with tiny memory overhead.
    var index: std.AutoHashMapUnmanaged(u64, OffsetBucket) = .empty;
    defer index.deinit(alloc);

    var bpos: usize = 0;
    while (bpos < base.len) {
        const bend = findBoundary(base, bpos);
        const chunk = base[bpos..bend];
        if (chunk.len >= cdc_min_match) {
            const h = hashBytes(chunk);
            const gop = try index.getOrPut(alloc, h);
            if (!gop.found_existing) gop.value_ptr.* = .{};
            gop.value_ptr.push(@intCast(bpos));
        }
        bpos = bend;
    }

    // 2. Scan `target` by CDC chunks, greedily extending matches forward across unchanged runs.
    var tpos: usize = 0;
    while (tpos < target.len) {
        const tend = findBoundary(target, tpos);
        if (findBestMatch(base, &index, target, tpos, tend)) |m| {
            try appendCopy(alloc, &result.ops, m.src_off, m.match_len);
            result.copied_bytes += m.match_len;
            tpos += m.match_len;
        } else {
            const lit_len = tend - tpos;
            try appendLit(alloc, &result.ops, tpos, lit_len);
            result.literal_bytes += lit_len;
            tpos = tend;
        }
    }
    return result;
}

/// Serializes one `EncodedDiff`'s op stream to `file`.
pub fn writeOps(io: std.Io, file: std.Io.File, diff: *const EncodedDiff, target: []const u8) !u64 {
    var written: u64 = 0;
    for (diff.ops.items) |op| {
        switch (op) {
            .copy => |c| {
                var buf: [1 + 8 + 4]u8 = undefined;
                buf[0] = @intFromEnum(OpTag.copy);
                std.mem.writeInt(u64, buf[1..9], c.src_offset, .little);
                std.mem.writeInt(u32, buf[9..13], c.len, .little);
                try file.writeStreamingAll(io, &buf);
                written += buf.len;
            },
            .lit => |l| {
                var hdr: [1 + 4]u8 = undefined;
                hdr[0] = @intFromEnum(OpTag.lit);
                std.mem.writeInt(u32, hdr[1..5], l.len, .little);
                try file.writeStreamingAll(io, &hdr);
                try file.writeStreamingAll(io, target[l.start .. l.start + l.len]);
                written += hdr.len + l.len;
            },
        }
    }
    return written;
}

pub fn serializeIndex(alloc: std.mem.Allocator, entries: []const Entry) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(alloc);
    for (entries) |e| {
        if (e.path.len == 0 or e.path.len > std.math.maxInt(u16)) return error.PathTooLong;
        try pkg.validateEntryPath(e.path);
        var u16b: [2]u8 = undefined;
        std.mem.writeInt(u16, &u16b, @intCast(e.path.len), .little);
        try buf.appendSlice(alloc, &u16b);
        try buf.appendSlice(alloc, e.path);
        try buf.append(alloc, @intFromEnum(e.mode));
        var u64b: [8]u8 = undefined;
        std.mem.writeInt(u64, &u64b, e.target_size, .little);
        try buf.appendSlice(alloc, &u64b);
        try buf.appendSlice(alloc, &e.target_sha256);
        if (e.mode == .patch) {
            std.mem.writeInt(u64, &u64b, e.base_size, .little);
            try buf.appendSlice(alloc, &u64b);
            try buf.appendSlice(alloc, &e.base_sha256);
            var u32b: [4]u8 = undefined;
            std.mem.writeInt(u32, &u32b, e.op_count, .little);
            try buf.appendSlice(alloc, &u32b);
        }
    }
    return buf.toOwnedSlice(alloc);
}

pub fn writeHeader(buf: *[fixed_header_len]u8, entry_count: usize, index_len: u64, raw_stream_len: u64) void {
    @memset(buf, 0);
    @memcpy(buf[0..8], magic);
    std.mem.writeInt(u32, buf[8..12], version, .little);
    std.mem.writeInt(u32, buf[12..16], @intCast(entry_count), .little);
    std.mem.writeInt(u64, buf[16..24], index_len, .little);
    std.mem.writeInt(u64, buf[24..32], raw_stream_len, .little);
}

pub const Archive = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    file: std.Io.File,
    entries: []Entry,
    data_offset: u64,
    raw_stream_len: u64,
    target_total_bytes: u64,

    pub fn deinit(self: *Archive) void {
        self.file.close(self.io);
        for (self.entries) |e| self.allocator.free(e.path);
        self.allocator.free(self.entries);
        self.* = undefined;
    }
};

pub fn open(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Archive {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    errdefer file.close(io);
    const st = try file.stat(io);
    if (st.size < fixed_header_len) return error.InvalidArchive;

    var hdr: [fixed_header_len]u8 = undefined;
    if (try file.readPositionalAll(io, &hdr, 0) != fixed_header_len) return error.InvalidArchive;
    if (!std.mem.eql(u8, hdr[0..8], magic)) return error.InvalidArchive;
    if (std.mem.readInt(u32, hdr[8..12], .little) != version) return error.UnsupportedArchiveVersion;
    const count = std.mem.readInt(u32, hdr[12..16], .little);
    if (count > max_entries) return error.InvalidArchive;
    const index_len_u64 = std.mem.readInt(u64, hdr[16..24], .little);
    const raw_stream_len = std.mem.readInt(u64, hdr[24..32], .little);
    if (index_len_u64 > max_index_len) return error.InvalidArchive;
    const index_len: usize = @intCast(index_len_u64);
    const data_offset = fixed_header_len + index_len_u64;
    if (data_offset > st.size) return error.InvalidArchive;

    const index_buf = try allocator.alloc(u8, index_len);
    defer allocator.free(index_buf);
    if (index_len > 0) {
        if (try file.readPositionalAll(io, index_buf, fixed_header_len) != index_len) return error.InvalidArchive;
    }

    const entries = try allocator.alloc(Entry, count);
    var parsed: usize = 0;
    errdefer {
        for (entries[0..parsed]) |e| allocator.free(e.path);
        allocator.free(entries);
    }

    var pos: usize = 0;
    var target_total: u64 = 0;
    while (parsed < count) : (parsed += 1) {
        if (pos + 2 > index_buf.len) return error.InvalidArchive;
        const plen = std.mem.readInt(u16, index_buf[pos..][0..2], .little);
        pos += 2;
        if (plen == 0 or pos + plen + 1 + 8 + 32 > index_buf.len) return error.InvalidArchive;
        const entry_path = try allocator.dupe(u8, index_buf[pos .. pos + plen]);
        pos += plen;
        pkg.validateEntryPath(entry_path) catch {
            allocator.free(entry_path);
            return error.InvalidArchive;
        };
        const mode_raw = index_buf[pos];
        pos += 1;
        const mode: EntryMode = switch (mode_raw) {
            0 => .full,
            1 => .patch,
            else => {
                allocator.free(entry_path);
                return error.InvalidArchive;
            },
        };
        const target_size = std.mem.readInt(u64, index_buf[pos..][0..8], .little);
        pos += 8;
        var target_sha: [32]u8 = undefined;
        @memcpy(&target_sha, index_buf[pos .. pos + 32]);
        pos += 32;

        var base_size: u64 = 0;
        var base_sha: [32]u8 = @splat(0);
        var op_count: u32 = 0;
        if (mode == .patch) {
            if (pos + 8 + 32 + 4 > index_buf.len) {
                allocator.free(entry_path);
                return error.InvalidArchive;
            }
            base_size = std.mem.readInt(u64, index_buf[pos..][0..8], .little);
            pos += 8;
            @memcpy(&base_sha, index_buf[pos .. pos + 32]);
            pos += 32;
            op_count = std.mem.readInt(u32, index_buf[pos..][0..4], .little);
            pos += 4;
        }
        entries[parsed] = .{
            .path = entry_path,
            .mode = mode,
            .target_size = target_size,
            .target_sha256 = target_sha,
            .base_size = base_size,
            .base_sha256 = base_sha,
            .op_count = op_count,
        };
        target_total += target_size;
    }
    if (pos != index_buf.len) return error.InvalidArchive;
    for (entries[1..], 1..) |e, i| {
        if (std.mem.order(u8, entries[i - 1].path, e.path) != .lt) return error.InvalidArchive;
    }

    return .{
        .allocator = allocator,
        .io = io,
        .file = file,
        .entries = entries,
        .data_offset = data_offset,
        .raw_stream_len = raw_stream_len,
        .target_total_bytes = target_total,
    };
}

fn readExact(reader: anytype, out: []u8) !void {
    var done: usize = 0;
    while (done < out.len) {
        const n = reader.readSliceShort(out[done..]) catch return error.CorruptArchive;
        if (n == 0) return error.TruncatedArchive;
        done += n;
    }
}

/// Applies the patch against `base_root`, writing reconstructed complete files into `dest_dir`.
/// Never modifies `base_root`. Returns `error.BaseMismatch` if any patched file's local
/// size or SHA-256 differs from the recorded base (triggering seamless delta/full fallback).
pub fn apply(self: *Archive, io: std.Io, base_root: []const u8, dest_dir: []const u8, progress: ?ApplyProgress) !u64 {
    try std.Io.Dir.cwd().createDirPath(io, dest_dir);

    // Pre-flight check ALL base files before spending time decompressing/writing anything.
    for (self.entries) |e| {
        if (e.mode != .patch) continue;
        const rel = try pkg.allocatorToNativePath(self.allocator, e.path);
        defer self.allocator.free(rel);
        const base_path = try std.fs.path.join(self.allocator, &.{ base_root, rel });
        defer self.allocator.free(base_path);
        const st = std.Io.Dir.cwd().statFile(io, base_path, .{}) catch return error.BaseMismatch;
        if (st.size != e.base_size) return error.BaseMismatch;
        const digest = pkg.hashFile(io, base_path) catch return error.BaseMismatch;
        if (!std.mem.eql(u8, &digest, &e.base_sha256)) return error.BaseMismatch;
    }

    var rbuf: [64 * 1024]u8 = undefined;
    var fr = self.file.reader(io, &rbuf);
    fr.pos = self.data_offset;
    var decomp = try std.compress.xz.Decompress.init(&fr.interface, self.allocator, &.{});
    defer decomp.deinit();

    var io_buf: [64 * 1024]u8 = undefined;
    var bytes_done: u64 = 0;
    const bytes_total = self.target_total_bytes;
    if (progress) |p| p.cb(p.ctx, 0, self.entries.len, 0, bytes_total);

    for (self.entries, 0..) |e, idx| {
        const rel = try pkg.allocatorToNativePath(self.allocator, e.path);
        defer self.allocator.free(rel);
        const full = try std.fs.path.join(self.allocator, &.{ dest_dir, rel });
        defer self.allocator.free(full);
        if (std.fs.path.dirname(full)) |parent| {
            try std.Io.Dir.cwd().createDirPath(io, parent);
        }
        const tmp = try std.fmt.allocPrint(self.allocator, "{s}.nfptmp-{d}", .{ full, idx });
        defer self.allocator.free(tmp);
        var tmp_created = false;
        errdefer if (tmp_created) std.Io.Dir.cwd().deleteFile(io, tmp) catch {};

        {
            const tmp_file = try std.Io.Dir.cwd().createFile(io, tmp, .{ .truncate = true, .read = false });
            tmp_created = true;
            var closed = false;
            defer if (!closed) tmp_file.close(io);
            var hasher = std.crypto.hash.sha2.Sha256.init(.{});
            var out_written: u64 = 0;

            if (e.mode == .full) {
                var left = e.target_size;
                while (left > 0) {
                    const want: usize = @intCast(@min(left, io_buf.len));
                    const n = decomp.reader.readSliceShort(io_buf[0..want]) catch return error.CorruptArchive;
                    if (n == 0) return error.TruncatedArchive;
                    try tmp_file.writeStreamingAll(io, io_buf[0..n]);
                    hasher.update(io_buf[0..n]);
                    left -= n;
                    out_written += n;
                }
            } else {
                const base_path = try std.fs.path.join(self.allocator, &.{ base_root, rel });
                defer self.allocator.free(base_path);
                const bf = std.Io.Dir.cwd().openFile(io, base_path, .{}) catch return error.BaseMismatch;
                defer bf.close(io);

                var op_idx: u32 = 0;
                while (op_idx < e.op_count) : (op_idx += 1) {
                    var tag_buf: [1]u8 = undefined;
                    try readExact(&decomp.reader, &tag_buf);
                    switch (tag_buf[0]) {
                        @intFromEnum(OpTag.copy) => {
                            var args_buf: [12]u8 = undefined;
                            try readExact(&decomp.reader, &args_buf);
                            const src_off = std.mem.readInt(u64, args_buf[0..8], .little);
                            const copy_len = std.mem.readInt(u32, args_buf[8..12], .little);
                            if (src_off + copy_len > e.base_size) return error.CorruptArchive;
                            if (out_written + copy_len > e.target_size) return error.CorruptArchive;
                            var left: u64 = copy_len;
                            var cur_off = src_off;
                            while (left > 0) {
                                const want: usize = @intCast(@min(left, io_buf.len));
                                const got = bf.readPositionalAll(io, io_buf[0..want], cur_off) catch return error.BaseMismatch;
                                if (got != want) return error.BaseMismatch;
                                try tmp_file.writeStreamingAll(io, io_buf[0..want]);
                                hasher.update(io_buf[0..want]);
                                cur_off += want;
                                left -= want;
                                out_written += want;
                            }
                        },
                        @intFromEnum(OpTag.lit) => {
                            var len_buf: [4]u8 = undefined;
                            try readExact(&decomp.reader, &len_buf);
                            const lit_len = std.mem.readInt(u32, &len_buf, .little);
                            if (out_written + lit_len > e.target_size) return error.CorruptArchive;
                            var left: u64 = lit_len;
                            while (left > 0) {
                                const want: usize = @intCast(@min(left, io_buf.len));
                                const n = decomp.reader.readSliceShort(io_buf[0..want]) catch return error.CorruptArchive;
                                if (n == 0) return error.TruncatedArchive;
                                try tmp_file.writeStreamingAll(io, io_buf[0..n]);
                                hasher.update(io_buf[0..n]);
                                left -= n;
                                out_written += n;
                            }
                        },
                        else => return error.CorruptArchive,
                    }
                }
            }

            if (out_written != e.target_size) return error.CorruptArchive;
            var digest: [32]u8 = undefined;
            hasher.final(&digest);
            if (!std.mem.eql(u8, &digest, &e.target_sha256)) return error.ChecksumMismatch;
            tmp_file.close(io);
            closed = true;
        }
        std.Io.Dir.cwd().deleteFile(io, full) catch {};
        try std.Io.Dir.cwd().rename(tmp, std.Io.Dir.cwd(), full, io);
        tmp_created = false;
        bytes_done += e.target_size;
        if (progress) |p| p.cb(p.ctx, idx + 1, self.entries.len, bytes_done, bytes_total);
    }
    return bytes_done;
}

// --------------------------------------------------------------------------- unit tests

test "Gear-CDC diff saves massive bytes on catalog-like insertion and modification" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xC0FFEE_1234);
    const rng = prng.random();

    // Simulate 256 KiB of raw WebP/template entries concatenated together.
    const base_len: usize = 256 * 1024;
    const base = try alloc.alloc(u8, base_len);
    defer alloc.free(base);
    rng.bytes(base);

    // Insert 4 KiB new asset at offset 80 KiB (shifting 176 KiB of downstream data!)
    // and modify 512 bytes at offset 200 KiB.
    const insert_at: usize = 80 * 1024;
    const insert_len: usize = 4096;
    const insert_bytes = try alloc.alloc(u8, insert_len);
    defer alloc.free(insert_bytes);
    rng.bytes(insert_bytes);

    var target_list: std.ArrayList(u8) = .empty;
    defer target_list.deinit(alloc);
    try target_list.appendSlice(alloc, base[0..insert_at]);
    try target_list.appendSlice(alloc, insert_bytes);
    try target_list.appendSlice(alloc, base[insert_at..]);
    const target = target_list.items;
    for (0..512) |i| target[200 * 1024 + insert_len + i] ^= 0x5A;

    var diff = try computeDiff(alloc, base, target);
    defer diff.deinit(alloc);
    try std.testing.expect(diff.isBeneficial(target.len));
    // Over 85% of the shifted 260 KiB file should be emitted as COPY ops.
    try std.testing.expect(diff.copied_bytes > (base_len * 85) / 100);
    try std.testing.expect(diff.streamBytes() < 32 * 1024);

    // Reconstruct directly from ops and verify exact byte-for-byte equality.
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    for (diff.ops.items) |op| {
        switch (op) {
            .copy => |c| try out.appendSlice(alloc, base[@intCast(c.src_offset)..@intCast(c.src_offset + c.len)]),
            .lit => |l| try out.appendSlice(alloc, target[l.start .. l.start + l.len]),
        }
    }
    try std.testing.expectEqualSlices(u8, target, out.items);
}

test "Gear-CDC diff skips tiny or wholly unrelated payloads cleanly" {
    const alloc = std.testing.allocator;
    var prng_a = std.Random.DefaultPrng.init(1);
    var prng_b = std.Random.DefaultPrng.init(2);
    const base = try alloc.alloc(u8, 64 * 1024);
    defer alloc.free(base);
    const target = try alloc.alloc(u8, 64 * 1024);
    defer alloc.free(target);
    prng_a.random().bytes(base);
    prng_b.random().bytes(target);

    var diff = try computeDiff(alloc, base, target);
    defer diff.deinit(alloc);
    try std.testing.expectEqual(@as(u64, 0), diff.copied_bytes);
    try std.testing.expect(!diff.isBeneficial(target.len));
}

test "serializeIndex rejects path traversal" {
    const alloc = std.testing.allocator;
    const bad = [_]Entry{.{
        .path = try alloc.dupe(u8, "../evil.exe"),
        .mode = .full,
        .target_size = 10,
        .target_sha256 = @splat(0),
    }};
    defer alloc.free(bad[0].path);
    try std.testing.expectError(error.InvalidEntryPath, serializeIndex(alloc, &bad));
}

test "serializeIndex round-trip layout validation" {
    const alloc = std.testing.allocator;
    const p1 = try alloc.dupe(u8, "a/file.bin");
    defer alloc.free(p1);
    const p2 = try alloc.dupe(u8, "b/new.txt");
    defer alloc.free(p2);
    const entries = [_]Entry{
        .{ .path = p1, .mode = .patch, .target_size = 100, .target_sha256 = @splat(0xAA), .base_size = 90, .base_sha256 = @splat(0xBB), .op_count = 3 },
        .{ .path = p2, .mode = .full, .target_size = 12, .target_sha256 = @splat(0xCC) },
    };
    const blob = try serializeIndex(alloc, &entries);
    defer alloc.free(blob);
    // Entry 1: 2 + 10 + 1 + 8 + 32 + 8 + 32 + 4 = 97 bytes
    // Entry 2: 2 + 9 + 1 + 8 + 32 = 52 bytes
    try std.testing.expectEqual(@as(usize, 97 + 52), blob.len);
}
