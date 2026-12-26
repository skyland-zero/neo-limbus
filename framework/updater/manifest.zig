//! Signed release manifest (latest.json) parsing and verification.

const std = @import("std");
const config = @import("config.zig");

pub const Asset = struct {
    url: []const u8,
    size: u64,
    sha256: [32]u8,
};

pub const AssetPack = struct {
    id: []const u8,
    file: []const u8,
    url: []const u8,
    size: u64,
    sha256: [32]u8,
    count: u64 = 0,
};

pub const UpdateKind = enum {
    full,
    delta,
    patch,

    pub fn label(self: UpdateKind) []const u8 {
        return switch (self) {
            .full => "full",
            .delta => "delta",
            .patch => "patch",
        };
    }

    pub fn isIncremental(self: UpdateKind) bool {
        return self != .full;
    }
};

pub const Selection = struct {
    kind: UpdateKind,
    asset: Asset,
};

pub const Manifest = struct {
    arena: std.heap.ArenaAllocator,
    raw: []const u8,
    version: []const u8,
    build: u64,
    notes: []const u8,
    notes_en: []const u8,
    full: Asset,
    deltas: std.StringHashMapUnmanaged(Asset),
    patches: std.StringHashMapUnmanaged(Asset) = .empty,
    asset_packs: []const AssetPack = &.{},

    pub fn deinit(self: *Manifest) void {
        self.arena.deinit();
        self.* = undefined;
    }

    /// Selects the smallest valid candidate allowed by `max_tier`
    /// (`patch` -> `delta` -> `full`). Ensures a larger patch/delta never beats a smaller one.
    pub fn selectBest(self: *const Manifest, current_version: []const u8, max_tier: UpdateKind) Selection {
        var best: Selection = .{ .kind = .full, .asset = self.full };
        if (max_tier == .delta or max_tier == .patch) {
            if (self.deltas.get(current_version)) |d| {
                if (d.size < best.asset.size) best = .{ .kind = .delta, .asset = d };
            }
        }
        if (max_tier == .patch) {
            if (self.patches.get(current_version)) |p| {
                if (p.size < best.asset.size) best = .{ .kind = .patch, .asset = p };
            }
        }
        return best;
    }

    pub fn assetFor(self: *const Manifest, current_version: []const u8) Asset {
        return self.selectBest(current_version, .patch).asset;
    }

    pub fn isDelta(self: *const Manifest, current_version: []const u8) bool {
        return self.selectBest(current_version, .patch).kind.isIncremental();
    }

    pub fn findAssetPack(self: *const Manifest, id: []const u8) ?AssetPack {
        for (self.asset_packs) |p| {
            if (std.mem.eql(u8, p.id, id)) return p;
        }
        return null;
    }
};

pub fn decodeHex(comptime N: usize, hex: []const u8) ![N]u8 {
    if (hex.len != N * 2) return error.InvalidHex;
    var out: [N]u8 = undefined;
    var i: usize = 0;
    while (i < N) : (i += 1) {
        out[i] = (try hexNibble(hex[i * 2])) << 4 | try hexNibble(hex[i * 2 + 1]);
    }
    return out;
}

fn hexNibble(ch: u8) !u8 {
    return switch (ch) {
        '0'...'9' => ch - '0',
        'a'...'f' => ch - 'a' + 10,
        'A'...'F' => ch - 'A' + 10,
        else => error.InvalidHex,
    };
}

/// Verifies the raw 64-byte Ed25519 signature over the exact manifest bytes.
pub fn verifySignature(manifest_bytes: []const u8, sig_bytes: []const u8, public_key_hex: []const u8) !void {
    if (sig_bytes.len != 64) return error.InvalidSignature;
    const pub_raw = decodeHex(32, public_key_hex) catch return error.InvalidPublicKey;
    var sig_raw: [64]u8 = undefined;
    @memcpy(&sig_raw, sig_bytes[0..64]);
    const pk = std.crypto.sign.Ed25519.PublicKey.fromBytes(pub_raw) catch return error.InvalidPublicKey;
    const sig = std.crypto.sign.Ed25519.Signature.fromBytes(sig_raw);
    sig.verify(manifest_bytes, pk) catch return error.InvalidSignature;
}

fn getString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn parseAsset(alloc: std.mem.Allocator, v: std.json.Value) !Asset {
    if (v != .object) return error.InvalidManifest;
    const obj = v.object;
    const url = getString(obj, "url") orelse return error.InvalidManifest;
    const size_v = obj.get("size") orelse return error.InvalidManifest;
    const size: u64 = switch (size_v) {
        .integer => |n| if (n >= 0) @intCast(n) else return error.InvalidManifest,
        else => return error.InvalidManifest,
    };
    const sha_hex = getString(obj, "sha256") orelse return error.InvalidManifest;
    const sha = decodeHex(32, sha_hex) catch return error.InvalidManifest;
    return .{ .url = try alloc.dupe(u8, url), .size = size, .sha256 = sha };
}

fn parseAssetPack(alloc: std.mem.Allocator, v: std.json.Value) !AssetPack {
    if (v != .object) return error.InvalidManifest;
    const obj = v.object;
    const id = getString(obj, "id") orelse return error.InvalidManifest;
    const file = getString(obj, "file") orelse return error.InvalidManifest;
    const url = getString(obj, "url") orelse return error.InvalidManifest;
    const size_v = obj.get("size") orelse return error.InvalidManifest;
    const size: u64 = switch (size_v) {
        .integer => |n| if (n >= 0) @intCast(n) else return error.InvalidManifest,
        else => return error.InvalidManifest,
    };
    const sha_hex = getString(obj, "sha256") orelse return error.InvalidManifest;
    const sha = decodeHex(32, sha_hex) catch return error.InvalidManifest;
    var count: u64 = 0;
    if (obj.get("count")) |cv| switch (cv) {
        .integer => |n| if (n >= 0) {
            count = @intCast(n);
        },
        else => {},
    };
    return .{
        .id = try alloc.dupe(u8, id),
        .file = try alloc.dupe(u8, file),
        .url = try alloc.dupe(u8, url),
        .size = size,
        .sha256 = sha,
        .count = count,
    };
}

pub fn parse(allocator: std.mem.Allocator, manifest_bytes: []const u8) !Manifest {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const parsed = std.json.parseFromSlice(std.json.Value, a, manifest_bytes, .{}) catch return error.InvalidManifest;
    if (parsed.value != .object) return error.InvalidManifest;
    const obj = parsed.value.object;
    const version = getString(obj, "version") orelse return error.InvalidManifest;
    if (!validVersion(version)) return error.InvalidManifest;
    var build: u64 = 0;
    if (obj.get("build")) |bv| switch (bv) {
        .integer => |n| if (n >= 0) {
            build = @intCast(n);
        },
        else => {},
    };
    var notes_zh: []const u8 = "";
    var notes_en: []const u8 = "";
    if (obj.get("notes")) |nv| switch (nv) {
        .string => |s| {
            notes_zh = try a.dupe(u8, s);
            notes_en = try a.dupe(u8, s);
        },
        .object => |no| {
            if (getString(no, "zh-CN")) |s| notes_zh = try a.dupe(u8, s) else if (getString(no, "zh")) |s| notes_zh = try a.dupe(u8, s);
            if (getString(no, "en")) |s| notes_en = try a.dupe(u8, s);
            if (notes_zh.len == 0) {
                var it = no.iterator();
                if (it.next()) |e| {
                    if (e.value_ptr.* == .string) notes_zh = try a.dupe(u8, e.value_ptr.string);
                }
            }
            if (notes_en.len == 0) notes_en = notes_zh;
        },
        else => {},
    };
    const full_v = obj.get("full") orelse return error.InvalidManifest;
    const full = try parseAsset(a, full_v);
    var deltas: std.StringHashMapUnmanaged(Asset) = .empty;
    if (obj.get("deltas")) |dv| switch (dv) {
        .object => |dobj| {
            var it = dobj.iterator();
            while (it.next()) |e| {
                const asset = parseAsset(a, e.value_ptr.*) catch continue;
                try deltas.put(a, try a.dupe(u8, e.key_ptr.*), asset);
            }
        },
        else => {},
    };
    var patches: std.StringHashMapUnmanaged(Asset) = .empty;
    if (obj.get("patches")) |pv| switch (pv) {
        .object => |pobj| {
            var it = pobj.iterator();
            while (it.next()) |e| {
                const asset = parseAsset(a, e.value_ptr.*) catch continue;
                try patches.put(a, try a.dupe(u8, e.key_ptr.*), asset);
            }
        },
        else => {},
    };
    var asset_packs: std.ArrayList(AssetPack) = .empty;
    if (obj.get("asset_packs")) |pv| switch (pv) {
        .array => |arr| {
            for (arr.items) |item| {
                const pack = parseAssetPack(a, item) catch continue;
                try asset_packs.append(a, pack);
            }
        },
        else => {},
    };
    return .{
        .arena = arena,
        .raw = try a.dupe(u8, manifest_bytes),
        .version = try a.dupe(u8, version),
        .build = build,
        .notes = notes_zh,
        .notes_en = notes_en,
        .full = full,
        .deltas = deltas,
        .patches = patches,
        .asset_packs = try asset_packs.toOwnedSlice(a),
    };
}

pub fn resolveAssetUrl(allocator: std.mem.Allocator, manifest_url: []const u8, asset_url: []const u8) ![]u8 {
    if (std.mem.startsWith(u8, asset_url, "http://") or std.mem.startsWith(u8, asset_url, "https://")) {
        return allocator.dupe(u8, asset_url);
    }
    if (std.mem.indexOfScalar(u8, manifest_url, '?')) |q| {
        // Base URL has query: resolve against path before '?'.
        const base_no_q = manifest_url[0..q];
        if (std.mem.lastIndexOfScalar(u8, base_no_q, '/')) |slash| {
            return std.fmt.allocPrint(allocator, "{s}{s}", .{ base_no_q[0 .. slash + 1], asset_url });
        }
    }
    if (std.mem.lastIndexOfScalar(u8, manifest_url, '/')) |slash| {
        return std.fmt.allocPrint(allocator, "{s}{s}", .{ manifest_url[0 .. slash + 1], asset_url });
    }
    return allocator.dupe(u8, asset_url);
}

/// Compare semver strings; returns .lt if a < b, .eq if equal, .gt if a > b.
pub fn compareVersion(a: []const u8, b: []const u8) std.math.Order {
    const sa = stripV(a);
    const sb = stripV(b);
    const pa = splitPre(sa);
    const pb = splitPre(sb);
    const ord = compareCore(pa.core, pb.core);
    if (ord != .eq) return ord;
    if (pa.pre.len == 0 and pb.pre.len == 0) return .eq;
    if (pa.pre.len == 0) return .gt;
    if (pb.pre.len == 0) return .lt;
    return comparePre(pa.pre, pb.pre);
}

fn isAllDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| if (ch < '0' or ch > '9') return false;
    return true;
}

fn comparePre(a: []const u8, b: []const u8) std.math.Order {
    var ita = std.mem.splitScalar(u8, a, '.');
    var itb = std.mem.splitScalar(u8, b, '.');
    while (true) {
        const x_opt = ita.next();
        const y_opt = itb.next();
        if (x_opt == null and y_opt == null) return .eq;
        if (x_opt == null) return .lt;
        if (y_opt == null) return .gt;
        const x = x_opt.?;
        const y = y_opt.?;
        if (std.mem.eql(u8, x, y)) continue;
        const xn = isAllDigits(x);
        const yn = isAllDigits(y);
        if (xn and yn) {
            if (std.fmt.parseInt(u128, x, 10)) |nx| {
                if (std.fmt.parseInt(u128, y, 10)) |ny| {
                    if (nx != ny) return std.math.order(nx, ny);
                    continue;
                } else |_| {}
            } else |_| {}
        } else if (xn != yn) {
            return if (xn) .lt else .gt;
        }
        return std.mem.order(u8, x, y);
    }
}

fn stripV(s: []const u8) []const u8 {
    return if (s.len > 0 and (s[0] == 'v' or s[0] == 'V')) s[1..] else s;
}

fn splitPre(s: []const u8) struct { core: []const u8, pre: []const u8 } {
    if (std.mem.indexOfScalar(u8, s, '+')) |plus| {
        const no_meta = s[0..plus];
        if (std.mem.indexOfScalar(u8, no_meta, '-')) |dash| return .{ .core = no_meta[0..dash], .pre = no_meta[dash + 1 ..] };
        return .{ .core = no_meta, .pre = "" };
    }
    if (std.mem.indexOfScalar(u8, s, '-')) |dash| return .{ .core = s[0..dash], .pre = s[dash + 1 ..] };
    return .{ .core = s, .pre = "" };
}

fn compareCore(a: []const u8, b: []const u8) std.math.Order {
    var ita = std.mem.splitScalar(u8, a, '.');
    var itb = std.mem.splitScalar(u8, b, '.');
    while (true) {
        const x = ita.next();
        const y = itb.next();
        if (x == null and y == null) return .eq;
        const nx: u64 = if (x) |s| std.fmt.parseInt(u64, s, 10) catch 0 else 0;
        const ny: u64 = if (y) |s| std.fmt.parseInt(u64, s, 10) catch 0 else 0;
        if (nx < ny) return .lt;
        if (nx > ny) return .gt;
    }
}

fn validVersion(v: []const u8) bool {
    if (v.len == 0 or v.len > 64) return false;
    for (v) |c| {
        const ok = (c >= '0' and c <= '9') or (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or
            c == '.' or c == '-' or c == '_' or c == '+';
        if (!ok) return false;
    }
    if (v[0] == '.' or v[v.len - 1] == '.') return false;
    if (std.mem.indexOf(u8, v, "..") != null) return false;
    return true;
}

pub fn hexDigest(digest: [32]u8, out: *[64]u8) void {
    const hex = "0123456789abcdef";
    for (digest, 0..) |b, i| {
        out[i * 2] = hex[b >> 4];
        out[i * 2 + 1] = hex[b & 0xf];
    }
}

test "manifest parses patches and selects smallest allowed tier" {
    const alloc = std.testing.allocator;
    const sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const json =
        \\{"version":"1.2.0","build":42,"notes":{"zh-CN":"更新"},
        \\"full":{"url":"pkg-1.2.0-full.nfpkg","size":1000,"sha256":"
    ++ sha ++
        \\"},
        \\"deltas":{"1.1.0":{"url":"pkg-1.2.0-delta-1.1.0.nfpkg","size":400,"sha256":"
    ++ sha ++
        \\"},"1.0.0":{"url":"pkg-1.2.0-delta-1.0.0.nfpkg","size":1200,"sha256":"
    ++ sha ++
        \\"}},
        \\"patches":{"1.1.0":{"url":"pkg-1.2.0-patch-1.1.0.nfpch","size":120,"sha256":"
    ++ sha ++
        \\"}}}
    ;
    var m = try parse(alloc, json);
    defer m.deinit();

    const s_patch = m.selectBest("1.1.0", .patch);
    try std.testing.expectEqual(UpdateKind.patch, s_patch.kind);
    try std.testing.expectEqual(@as(u64, 120), s_patch.asset.size);

    const s_delta = m.selectBest("1.1.0", .delta);
    try std.testing.expectEqual(UpdateKind.delta, s_delta.kind);
    try std.testing.expectEqual(@as(u64, 400), s_delta.asset.size);

    const s_full = m.selectBest("1.1.0", .full);
    try std.testing.expectEqual(UpdateKind.full, s_full.kind);
    try std.testing.expectEqual(@as(u64, 1000), s_full.asset.size);

    // Oversized delta for 1.0.0 must never beat full package.
    const s_oversized = m.selectBest("1.0.0", .patch);
    try std.testing.expectEqual(UpdateKind.full, s_oversized.kind);
    try std.testing.expectEqual(@as(u64, 1000), s_oversized.asset.size);
}

test "manifest stays backward compatible without patches" {
    const alloc = std.testing.allocator;
    const sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    const json =
        \\{"version":"2.0.0","build":7,"full":{"url":"full.nfpkg","size":500,"sha256":"
    ++ sha ++ \\"}}
    ;
    var m = try parse(alloc, json);
    defer m.deinit();
    try std.testing.expectEqual(UpdateKind.full, m.selectBest("1.9.0", .patch).kind);
    try std.testing.expect(!m.isDelta("1.9.0"));
}
