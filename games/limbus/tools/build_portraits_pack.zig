//! Offline sinner/identity portrait packer (`NLGIFT01` v1) + screenshot matcher verifier.
//!
//! Packs cached `games/limbus/assets/catalog/identities/*.webp` (id e.g. "10201", tier=1)
//! and `games/limbus/assets/catalog/sinners/*.webp` (id e.g. "s2", tier=0) into
//! `games/limbus/assets/limbus_portraits.bin` at `48x48` RGBA8 (~1.9 MB for 212 portraits).
//!
//! Usage:
//!   zig build build-portraits-pack -- [--catalog-dir DIR] [--out FILE] [--size N]
//!                                     [--workers N] [--ffmpeg EXE] [--check]
//!                                     [--match SCENE_PNG --crop x0,y0,x1,y1 --sizes 72,84,96 --ids a,b --margin 0.15]

const std = @import("std");
const automation = @import("neo_automation");
const gifts = automation.gifts;
const stb_mod = automation.stb;

pub const default_filename = "limbus_portraits.bin";
pub const default_size: u16 = 48;

fn findFfmpeg(alloc: std.mem.Allocator, io: std.Io, explicit: ?[]const u8) ![]const u8 {
    if (explicit) |p| return alloc.dupe(u8, p);
    const probe = std.process.run(alloc, io, .{
        .argv = &.{ "where.exe", "ffmpeg.exe" },
        .stdout_limit = .limited(16 << 10),
        .stderr_limit = .limited(4 << 10),
    }) catch null;
    if (probe) |res| {
        defer alloc.free(res.stdout);
        defer alloc.free(res.stderr);
        if (res.term == .exited and res.term.exited == 0) {
            var lines = std.mem.splitAny(u8, res.stdout, "\r\n");
            while (lines.next()) |line| {
                const trimmed = std.mem.trim(u8, line, " \t\r\n");
                if (trimmed.len == 0) continue;
                if (std.mem.indexOf(u8, trimmed, "scoop\\shims\\ffmpeg.exe") != null) continue;
                return alloc.dupe(u8, trimmed);
            }
        }
    }
    return alloc.dupe(u8, "ffmpeg.exe");
}

fn decodeWebpRgba(alloc: std.mem.Allocator, io: std.Io, ffmpeg_exe: []const u8, path: []const u8, icon_size: u16) ![]u8 {
    const scale_arg = try std.fmt.allocPrint(alloc, "scale={d}:{d}:flags=area", .{ icon_size, icon_size });
    defer alloc.free(scale_arg);
    const expected: usize = @as(usize, icon_size) * @as(usize, icon_size) * 4;
    const res = try std.process.run(alloc, io, .{
        .argv = &.{
            ffmpeg_exe, "-v", "error", "-i", path,
            "-vf", scale_arg, "-f", "rawvideo", "-pix_fmt", "rgba", "-",
        },
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(16 << 10),
    });
    defer alloc.free(res.stderr);
    if (res.term != .exited or res.term.exited != 0 or res.stdout.len != expected) {
        alloc.free(res.stdout);
        return error.DecodeFailed;
    }
    return res.stdout;
}

const DecodeJob = struct {
    id: []const u8,
    tier: u8,
    path: []const u8,
    rgba: ?[]u8 = null,
};

const DecodeCtx = struct {
    io: std.Io,
    ffmpeg_exe: []const u8,
    icon_size: u16,
    jobs: []DecodeJob,
    next: std.atomic.Value(usize),
    ok_count: std.atomic.Value(usize),
    fail_count: std.atomic.Value(usize),
};

fn decodeWorker(ctx: *DecodeCtx) void {
    const alloc = std.heap.smp_allocator;
    while (true) {
        const i = ctx.next.fetchAdd(1, .monotonic);
        if (i >= ctx.jobs.len) break;
        const job = &ctx.jobs[i];
        if (decodeWebpRgba(alloc, ctx.io, ctx.ffmpeg_exe, job.path, ctx.icon_size)) |rgba| {
            job.rgba = rgba;
            _ = ctx.ok_count.fetchAdd(1, .monotonic);
        } else |_| {
            _ = ctx.fail_count.fetchAdd(1, .monotonic);
            std.debug.print("[portraits-pack] WARN decode failed: {s} ({s})\n", .{ job.id, job.path });
        }
    }
}

fn collectDir(alloc: std.mem.Allocator, io: std.Io, dir_path: []const u8, id_prefix: []const u8, tier: u8, jobs: *std.ArrayList(DecodeJob)) !void {
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".webp")) continue;
        const stem = entry.name[0 .. entry.name.len - 5];
        if (stem.len == 0) continue;
        const id = if (id_prefix.len > 0)
            try std.fmt.allocPrint(alloc, "{s}{s}", .{ id_prefix, stem })
        else
            try alloc.dupe(u8, stem);
        const full = try std.fs.path.join(alloc, &.{ dir_path, entry.name });
        try jobs.append(alloc, .{ .id = id, .tier = tier, .path = full });
    }
}

fn writeFileAtomic(io: std.Io, alloc: std.mem.Allocator, path: []const u8, body: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |parent| try cwd.createDirPath(io, parent);
    const tmp = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    defer alloc.free(tmp);
    var file = try cwd.createFile(io, tmp, .{ .truncate = true });
    errdefer {
        file.close(io);
        cwd.deleteFile(io, tmp) catch {};
    }
    try file.writeStreamingAll(io, body);
    file.close(io);
    try cwd.rename(tmp, cwd, path, io);
}

fn parseCropArg(s: []const u8) ?[4]i32 {
    var it = std.mem.splitScalar(u8, s, ',');
    var out: [4]i32 = undefined;
    for (0..4) |k| {
        const part = it.next() orelse return null;
        out[k] = std.fmt.parseInt(i32, std.mem.trim(u8, part, " "), 10) catch return null;
    }
    return out;
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(alloc);
    var catalog_dir: []const u8 = "games/limbus/assets/catalog";
    var out_path: []const u8 = "games/limbus/assets/" ++ default_filename;
    var icon_size: u16 = default_size;
    var workers: usize = 8;
    var ffmpeg_arg: ?[]const u8 = null;
    var check_only = false;
    var match_png: ?[]const u8 = null;
    var match_crop: ?[4]i32 = null;
    var match_sizes: []const u8 = "64,72,84,96";
    var match_ids: ?[]const u8 = null;
    var min_score: f32 = 0.60;
    var margin_frac: f32 = 0.15;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--catalog-dir") and i + 1 < args.len) {
            i += 1;
            catalog_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        } else if (std.mem.eql(u8, args[i], "--size") and i + 1 < args.len) {
            i += 1;
            icon_size = std.math.clamp(std.fmt.parseInt(u16, args[i], 10) catch default_size, 16, 128);
        } else if (std.mem.eql(u8, args[i], "--workers") and i + 1 < args.len) {
            i += 1;
            workers = std.math.clamp(std.fmt.parseInt(usize, args[i], 10) catch 8, 1, 16);
        } else if (std.mem.eql(u8, args[i], "--ffmpeg") and i + 1 < args.len) {
            i += 1;
            ffmpeg_arg = args[i];
        } else if (std.mem.eql(u8, args[i], "--check")) {
            check_only = true;
        } else if (std.mem.eql(u8, args[i], "--match") and i + 1 < args.len) {
            i += 1;
            match_png = args[i];
        } else if (std.mem.eql(u8, args[i], "--crop") and i + 1 < args.len) {
            i += 1;
            match_crop = parseCropArg(args[i]);
        } else if (std.mem.eql(u8, args[i], "--sizes") and i + 1 < args.len) {
            i += 1;
            match_sizes = args[i];
        } else if (std.mem.eql(u8, args[i], "--ids") and i + 1 < args.len) {
            i += 1;
            match_ids = args[i];
        } else if (std.mem.eql(u8, args[i], "--min-score") and i + 1 < args.len) {
            i += 1;
            min_score = std.fmt.parseFloat(f32, args[i]) catch 0.60;
        } else if (std.mem.eql(u8, args[i], "--margin") and i + 1 < args.len) {
            i += 1;
            margin_frac = std.fmt.parseFloat(f32, args[i]) catch 0.15;
        }
    }

    if (match_png) |png_path| {
        const t0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
        var pack = try gifts.LoadedPack.openFile(alloc, io, out_path);
        defer pack.deinit(alloc);
        const stb = stb_mod.get(alloc) orelse return error.StbUnavailable;
        const img_bytes = try std.Io.Dir.cwd().readFileAlloc(io, png_path, alloc, .limited(32 << 20));
        defer alloc.free(img_bytes);
        var pw: c_int = 0;
        var ph: c_int = 0;
        var pcomp: c_int = 0;
        const pix_ptr = stb.load_from_memory(img_bytes.ptr, @intCast(img_bytes.len), &pw, &ph, &pcomp, 4) orelse return error.PngDecodeFailed;
        defer stb.image_free(pix_ptr);
        const pix_len: usize = @as(usize, @intCast(pw)) * @as(usize, @intCast(ph)) * 4;
        const pix = pix_ptr[0..pix_len];

        var sizes: std.ArrayList(i32) = .empty;
        var sit = std.mem.splitScalar(u8, match_sizes, ',');
        while (sit.next()) |s| {
            const trimmed = std.mem.trim(u8, s, " ");
            if (trimmed.len == 0) continue;
            if (std.fmt.parseInt(i32, trimmed, 10)) |v| try sizes.append(alloc, v) else |_| {}
        }
        var cids: std.ArrayList([]const u8) = .empty;
        if (match_ids) |ids_s| {
            var cit = std.mem.splitScalar(u8, ids_s, ',');
            while (cit.next()) |c| {
                const trimmed = std.mem.trim(u8, c, " ");
                if (trimmed.len > 0) try cids.append(alloc, trimmed);
            }
        }
        var hits: [10]gifts.MatchHit = undefined;
        const t_match = std.Io.Timestamp.now(io, .awake).toNanoseconds();
        const n = try pack.matchRegion(alloc, pix, pw, ph, false, .{
            .crop = match_crop,
            .sizes = sizes.items,
            .candidate_ids = if (cids.items.len > 0) cids.items else null,
            .margin_frac = margin_frac,
            .min_score = min_score,
            .top_k = hits.len,
        }, &hits);
        const ms_match = @as(f64, @floatFromInt(std.Io.Timestamp.now(io, .awake).toNanoseconds() - t_match)) / 1e6;
        const ms_total = @as(f64, @floatFromInt(std.Io.Timestamp.now(io, .awake).toNanoseconds() - t0)) / 1e6;
        std.debug.print("[portraits-match] entries={d} hits={d} match={d:.1}ms total={d:.1}ms\n", .{ pack.entries.len, n, ms_match, ms_total });
        for (hits[0..n], 0..) |h, k| {
            std.debug.print("  #{d} id={s} score={d:.4} pos=({d},{d}) size={d} tier={d}\n", .{ k + 1, h.id, h.score, h.x, h.y, h.size, h.tier });
        }
        return;
    }

    if (check_only) {
        var pack = try gifts.LoadedPack.openFile(alloc, io, out_path);
        defer pack.deinit(alloc);
        std.debug.print("[portraits-pack] CHECK OK: {s} entries={d} icon_size={d} raw_bytes={d}\n", .{
            out_path, pack.entries.len, pack.icon_size, pack.raw.len,
        });
        return;
    }

    const ffmpeg_exe = try findFfmpeg(alloc, io, ffmpeg_arg);
    var jobs: std.ArrayList(DecodeJob) = .empty;
    const id_dir = try std.fs.path.join(alloc, &.{ catalog_dir, "identities" });
    const sinner_dir = try std.fs.path.join(alloc, &.{ catalog_dir, "sinners" });
    try collectDir(alloc, io, id_dir, "", 1, &jobs);
    try collectDir(alloc, io, sinner_dir, "s", 0, &jobs);
    if (jobs.items.len == 0) return error.NoPortraits;

    const t0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    var ctx = DecodeCtx{
        .io = io,
        .ffmpeg_exe = ffmpeg_exe,
        .icon_size = icon_size,
        .jobs = jobs.items,
        .next = .init(0),
        .ok_count = .init(0),
        .fail_count = .init(0),
    };
    const n_threads = @min(workers, jobs.items.len);
    const threads = try alloc.alloc(std.Thread, n_threads);
    for (0..n_threads) |ti| threads[ti] = try std.Thread.spawn(.{}, decodeWorker, .{&ctx});
    for (threads) |th| th.join();

    var items: std.ArrayList(gifts.PackItem) = .empty;
    for (jobs.items) |j| {
        if (j.rgba) |rgba| {
            try items.append(alloc, .{ .id = j.id, .tier = j.tier, .rgba = rgba });
        }
    }
    defer {
        for (jobs.items) |j| {
            if (j.rgba) |rgba| std.heap.smp_allocator.free(rgba);
        }
    }
    const packed_bytes = try gifts.buildPack(alloc, icon_size, items.items);
    try writeFileAtomic(io, alloc, out_path, packed_bytes);
    const ms = @as(f64, @floatFromInt(std.Io.Timestamp.now(io, .awake).toNanoseconds() - t0)) / 1e6;
    std.debug.print("[portraits-pack] OK: {s} entries={d} failed={d} icon_size={d} bytes={d} time={d:.1}ms\n", .{
        out_path, items.items.len, ctx.fail_count.load(.monotonic), icon_size, packed_bytes.len, ms,
    });
}
