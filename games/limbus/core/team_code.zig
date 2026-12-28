//! Exact Limbus Company team share-code codec.
//! Format: Base64(Gzip(Base64(70 bytes)))
//! Payload (560 bits, MSB-first):
//!   1b header (0) + 12 * (7b identity_mod | 4b slot_order | 5 * 7b ego_mod) + 7b zero pad.
//!   identity_id = 10000 + sinner_id*100 + identity_mod
//!   ego_id      = 20000 + sinner_id*100 + ego_mod (0 = empty)

const std = @import("std");
const flate = std.compress.flate;

pub const payload_len: usize = 70;
pub const sinner_count: usize = 12;
pub const ego_slots: usize = 5;

pub const SinnerLoadout = struct {
    sinner_id: u8, // 1..12
    identity_mod: u8, // 0..127 (0 = default/empty)
    order: u8, // 0..12 (0 = bench)
    ego_mods: [ego_slots]u8, // 0..127 (0 = empty)
};

pub const DecodedTeam = struct {
    loadouts: [sinner_count]SinnerLoadout,
    deployed_count: u8,
    header_bit: u1,
    has_order_gap: bool,
    has_duplicate_order: bool,
};

pub const CodecError = error{
    EmptyCode,
    InvalidBase64,
    InvalidGzip,
    InvalidPayloadLength,
    InvalidModRange,
    InvalidOrderRange,
    OutOfMemory,
};

fn readBits(raw: *const [payload_len]u8, bit_pos: *usize, count: usize) u32 {
    var val: u32 = 0;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const p = bit_pos.*;
        const byte_idx = p >> 3;
        const shift: u3 = @intCast(7 - (p & 7));
        val = (val << 1) | ((raw[byte_idx] >> shift) & 1);
        bit_pos.* = p + 1;
    }
    return val;
}

fn writeBits(raw: *[payload_len]u8, bit_pos: *usize, val: u32, count: usize) void {
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const p = bit_pos.*;
        const bit: u8 = @intCast((val >> @intCast(count - 1 - i)) & 1);
        if (bit != 0) {
            const byte_idx = p >> 3;
            const shift: u3 = @intCast(7 - (p & 7));
            raw[byte_idx] |= (@as(u8, 1) << shift);
        }
        bit_pos.* = p + 1;
    }
}

fn stripWhitespaceAlloc(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    for (input) |ch| {
        if (ch != ' ' and ch != '\t' and ch != '\r' and ch != '\n') {
            try out.append(alloc, ch);
        }
    }
    return out.toOwnedSlice(alloc);
}

fn decodeBase64Alloc(alloc: std.mem.Allocator, b64: []const u8) CodecError![]u8 {
    const clean = stripWhitespaceAlloc(alloc, b64) catch return error.OutOfMemory;
    defer alloc.free(clean);
    if (clean.len == 0) return error.EmptyCode;
    const dec = std.base64.standard.Decoder;
    const n = dec.calcSizeForSlice(clean) catch return error.InvalidBase64;
    const buf = alloc.alloc(u8, n) catch return error.OutOfMemory;
    errdefer alloc.free(buf);
    dec.decode(buf, clean) catch return error.InvalidBase64;
    return buf;
}

pub fn decode(alloc: std.mem.Allocator, code: []const u8) CodecError!DecodedTeam {
    const trimmed = std.mem.trim(u8, code, " \t\r\n");
    if (trimmed.len == 0) return error.EmptyCode;

    const gz = try decodeBase64Alloc(alloc, trimmed);
    defer alloc.free(gz);

    var reader = std.Io.Reader.fixed(gz);
    var window: [flate.max_window_len]u8 = undefined;
    var decomp = flate.Decompress.init(&reader, .gzip, &window);
    const inner_b64 = decomp.reader.allocRemaining(alloc, .limited(4096)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidGzip,
    };
    defer alloc.free(inner_b64);

    const raw_slice = try decodeBase64Alloc(alloc, inner_b64);
    defer alloc.free(raw_slice);
    if (raw_slice.len != payload_len) return error.InvalidPayloadLength;

    var raw: [payload_len]u8 = undefined;
    @memcpy(&raw, raw_slice[0..payload_len]);

    var bit_pos: usize = 0;
    const hdr: u1 = @intCast(readBits(&raw, &bit_pos, 1));
    var out: DecodedTeam = .{
        .loadouts = undefined,
        .deployed_count = 0,
        .header_bit = hdr,
        .has_order_gap = false,
        .has_duplicate_order = false,
    };
    var seen_orders: [sinner_count + 1]bool = @splat(false);
    var max_order: u8 = 0;

    for (0..sinner_count) |idx| {
        const id_mod: u8 = @intCast(readBits(&raw, &bit_pos, 7));
        const order: u8 = @intCast(readBits(&raw, &bit_pos, 4));
        var egos: [ego_slots]u8 = undefined;
        for (0..ego_slots) |eidx| {
            egos[eidx] = @intCast(readBits(&raw, &bit_pos, 7));
        }
        out.loadouts[idx] = .{
            .sinner_id = @intCast(idx + 1),
            .identity_mod = id_mod,
            .order = order,
            .ego_mods = egos,
        };
        if (order > 0) {
            out.deployed_count += 1;
            if (order <= sinner_count) {
                if (seen_orders[order]) {
                    out.has_duplicate_order = true;
                } else {
                    seen_orders[order] = true;
                }
                if (order > max_order) max_order = order;
            }
        }
    }
    var k: usize = 1;
    while (k <= max_order) : (k += 1) {
        if (!seen_orders[k]) {
            out.has_order_gap = true;
            break;
        }
    }
    return out;
}

pub fn encode(alloc: std.mem.Allocator, loadouts: *const [sinner_count]SinnerLoadout) CodecError![]u8 {
    var raw: [payload_len]u8 = @splat(0);
    var bit_pos: usize = 0;
    writeBits(&raw, &bit_pos, 0, 1); // header bit = 0

    for (loadouts) |s| {
        if (s.identity_mod > 127) return error.InvalidModRange;
        if (s.order > sinner_count) return error.InvalidOrderRange;
        writeBits(&raw, &bit_pos, s.identity_mod, 7);
        writeBits(&raw, &bit_pos, s.order, 4);
        for (s.ego_mods) |em| {
            if (em > 127) return error.InvalidModRange;
            writeBits(&raw, &bit_pos, em, 7);
        }
    }

    const enc = std.base64.standard.Encoder;
    const inner_len = enc.calcSize(payload_len);
    const inner_buf = alloc.alloc(u8, inner_len) catch return error.OutOfMemory;
    defer alloc.free(inner_buf);
    const inner_b64 = enc.encode(inner_buf, &raw);

    var gz_buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&gz_buf);
    var win: [flate.max_window_len]u8 = undefined;
    var comp = flate.Compress.init(&w, &win, .gzip, .level_1) catch return error.InvalidGzip;
    comp.writer.writeAll(inner_b64) catch return error.InvalidGzip;
    comp.finish() catch return error.InvalidGzip;
    const gz = w.buffered();
    // Match Limbus/Unity gzip header metadata (XFL=0x00, OS=0x0a); the game's
    // formation-code importer rejects codes with other OS bytes.
    if (gz.len >= 10) {
        const gz_mut = @constCast(gz);
        gz_mut[8] = 0x00;
        gz_mut[9] = 0x0a;
    }

    const outer_len = enc.calcSize(gz.len);
    const outer_buf = alloc.alloc(u8, outer_len) catch return error.OutOfMemory;
    _ = enc.encode(outer_buf, gz);
    return outer_buf;
}

pub fn idModFromString(sinner_id: u8, id_str: []const u8, is_ego: bool) CodecError!u8 {
    const trimmed = std.mem.trim(u8, id_str, " \t\r\n");
    if (trimmed.len == 0) return 0;
    const num = std.fmt.parseInt(u32, trimmed, 10) catch return error.InvalidModRange;
    if (num == 0) return 0;
    const base: u32 = (if (is_ego) @as(u32, 20000) else @as(u32, 10000)) + @as(u32, sinner_id) * 100;
    if (num < base or num - base > 127) return error.InvalidModRange;
    return @intCast(num - base);
}

test "team_code decode and re-encode round-trip" {
    const testing = std.testing;
    const sample = "H4sIAAAAAAAACg3MQRJAMAxA0UthZ/HTFGE6ZKx6gtS4ALfnHeDpq0QERyQVCXqs5hV9aOE3hTTLBb2bn0ZeuNwr+52yiguPlW1GB6LZn9QzpxZ0eLUJGMcPt8GoUGAAAAA=";
    const dec = try decode(testing.allocator, sample);
    try testing.expectEqual(@as(u8, 10), dec.deployed_count);
    try testing.expectEqual(@as(u8, 15), dec.loadouts[3].identity_mod); // Ryoshu 10415
    try testing.expectEqual(@as(u8, 1), dec.loadouts[3].order);
    try testing.expect(!dec.has_duplicate_order);

    const reenc = try encode(testing.allocator, &dec.loadouts);
    defer testing.allocator.free(reenc);
    const redec = try decode(testing.allocator, reenc);
    try testing.expectEqual(dec.deployed_count, redec.deployed_count);
    for (0..sinner_count) |i| {
        try testing.expectEqualDeep(dec.loadouts[i], redec.loadouts[i]);
    }
}

test "team_code rejects invalid input" {
    try std.testing.expectError(error.EmptyCode, decode(std.testing.allocator, "   "));
    try std.testing.expectError(error.InvalidBase64, decode(std.testing.allocator, "!!!bad!!!"));
}
