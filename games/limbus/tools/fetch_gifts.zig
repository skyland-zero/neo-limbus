//! Fetch Limbus Company E.G.O Gift metadata (`ego_gifts.tsv`) and transparent 256x256 WebP icons.
//!
//! Usage:
//!   zig build fetch-gifts -- [--repo-root DIR] [--game-dir DIR] [--cn-dir DIR]
//!                            [--workers N] [--force] [--tables-only]
//!
//! Sources:
//! - Metadata and 256x256 transparent WebP icons: https://limbus-assets.eldritchtools.com
//! - Chinese gift names (optional, auto-detected from local LLC_zh-CN `EGOgift*.json`).

const std = @import("std");

const GIFTS_JSON_URL = "https://limbus-assets.eldritchtools.com/data/gifts.json";
const GIFTS_ASSET_BASE = "https://limbus-assets.eldritchtools.com/assets/gifts/";

fn stripBom(raw: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
}

fn isValidWebp(data: []const u8) bool {
    return data.len >= 16 and
        std.mem.eql(u8, data[0..4], "RIFF") and
        std.mem.eql(u8, data[8..12], "WEBP");
}

fn fileExists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

fn cleanTsvAlloc(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var in_space = true;
    for (raw) |ch| {
        const is_ws = ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n';
        if (is_ws) {
            if (!in_space) {
                try out.append(alloc, ' ');
                in_space = true;
            }
        } else {
            try out.append(alloc, ch);
            in_space = false;
        }
    }
    if (out.items.len > 0 and out.items[out.items.len - 1] == ' ') _ = out.pop();
    return out.toOwnedSlice(alloc);
}

fn urlEncodePathSegment(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    const hex = "0123456789ABCDEF";
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    for (s) |b| {
        const safe = (b >= 'A' and b <= 'Z') or
            (b >= 'a' and b <= 'z') or
            (b >= '0' and b <= '9') or
            b == '-' or b == '_' or b == '.' or b == '~';
        if (safe) {
            try out.append(alloc, b);
        } else {
            try out.append(alloc, '%');
            try out.append(alloc, hex[b >> 4]);
            try out.append(alloc, hex[b & 0x0F]);
        }
    }
    return out.toOwnedSlice(alloc);
}

fn writeFileAtomic(io: std.Io, alloc: std.mem.Allocator, path: []const u8, body: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |parent| {
        try cwd.createDirPath(io, parent);
    }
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

fn curlFetchBytes(alloc: std.mem.Allocator, io: std.Io, url: []const u8, timeout_s: []const u8) ![]u8 {
    const res = try std.process.run(alloc, io, .{
        .argv = &.{ "curl.exe", "-sS", "-L", "--fail", "--max-time", timeout_s, url },
        .stdout_limit = .limited(32 << 20),
        .stderr_limit = .limited(64 << 10),
    });
    defer alloc.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code != 0) {
            std.debug.print("[gifts] curl failed ({d}) {s}: {s}\n", .{ code, url, res.stderr });
            alloc.free(res.stdout);
            return error.CurlFailed;
        },
        else => {
            alloc.free(res.stdout);
            return error.CurlFailed;
        },
    }
    return res.stdout;
}

fn curlDownloadWebp(alloc: std.mem.Allocator, io: std.Io, url: []const u8, dest: []const u8) !usize {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(dest)) |parent| {
        try cwd.createDirPath(io, parent);
    }
    const tmp = try std.fmt.allocPrint(alloc, "{s}.tmp", .{dest});
    defer alloc.free(tmp);

    const res = try std.process.run(alloc, io, .{
        .argv = &.{ "curl.exe", "-sS", "-L", "--fail", "--max-time", "20", "-o", tmp, url },
        .stdout_limit = .limited(16 << 10),
        .stderr_limit = .limited(16 << 10),
    });
    defer alloc.free(res.stdout);
    defer alloc.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code != 0) {
            cwd.deleteFile(io, tmp) catch {};
            return error.DownloadFailed;
        },
        else => {
            cwd.deleteFile(io, tmp) catch {};
            return error.DownloadFailed;
        },
    }
    const data = cwd.readFileAlloc(io, tmp, alloc, .limited(4 << 20)) catch {
        cwd.deleteFile(io, tmp) catch {};
        return error.DownloadFailed;
    };
    defer alloc.free(data);
    if (!isValidWebp(data)) {
        cwd.deleteFile(io, tmp) catch {};
        return error.InvalidWebp;
    }
    cwd.rename(tmp, cwd, dest, io) catch {
        cwd.deleteFile(io, tmp) catch {};
        return error.RenameFailed;
    };
    return data.len;
}

fn discoverCnDir(alloc: std.mem.Allocator, io: std.Io, game_dir: ?[]const u8, cn_dir: ?[]const u8) !?[]const u8 {
    if (cn_dir) |cd| {
        const probe = try std.fs.path.join(alloc, &.{ cd, "EGOgift_MirrorDungeon.json" });
        return if (fileExists(io, probe)) cd else null;
    }
    var candidates: std.ArrayList([]const u8) = .empty;
    if (game_dir) |gd| {
        try candidates.append(alloc, try std.fs.path.join(alloc, &.{ gd, "LimbusCompany_Data", "Lang", "LLC_zh-CN" }));
    }
    try candidates.append(alloc, "C:\\Program Files (x86)\\Steam\\steamapps\\common\\Limbus Company\\LimbusCompany_Data\\Lang\\LLC_zh-CN");
    var drive: u8 = 'A';
    while (drive <= 'Z') : (drive += 1) {
        try candidates.append(alloc, try std.fmt.allocPrint(alloc, "{c}:\\SteamLibrary\\steamapps\\common\\Limbus Company\\LimbusCompany_Data\\Lang\\LLC_zh-CN", .{drive}));
        try candidates.append(alloc, try std.fmt.allocPrint(alloc, "{c}:\\Steam\\steamapps\\common\\Limbus Company\\LimbusCompany_Data\\Lang\\LLC_zh-CN", .{drive}));
    }
    for (candidates.items) |cand| {
        const probe = try std.fs.path.join(alloc, &.{ cand, "EGOgift_MirrorDungeon.json" });
        if (fileExists(io, probe)) return cand;
    }
    return null;
}

fn loadCnGiftNames(alloc: std.mem.Allocator, io: std.Io, cn_dir: ?[]const u8) !std.StringHashMap([]const u8) {
    var map = std.StringHashMap([]const u8).init(alloc);
    const cd = cn_dir orelse return map;
    var dir = std.Io.Dir.cwd().openDir(io, cd, .{ .iterate = true }) catch return map;
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (!std.mem.startsWith(u8, entry.name, "EGOgift") or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        const path = try std.fs.path.join(alloc, &.{ cd, entry.name });
        const raw = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(8 << 20)) catch continue;
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, stripBom(raw), .{}) catch continue;
        if (parsed.value != .object) continue;
        const dl = parsed.value.object.get("dataList") orelse continue;
        if (dl != .array) continue;
        for (dl.array.items) |item| {
            if (item != .object) continue;
            const id_val = item.object.get("id") orelse continue;
            const name_val = item.object.get("name") orelse continue;
            if (name_val != .string or name_val.string.len == 0) continue;
            const id_str = switch (id_val) {
                .integer => |n| try std.fmt.allocPrint(alloc, "{d}", .{n}),
                .string => |s| try alloc.dupe(u8, s),
                else => continue,
            };
            const name_clean = try cleanTsvAlloc(alloc, name_val.string);
            if (name_clean.len > 0) {
                try map.put(id_str, name_clean);
            }
        }
    }
    return map;
}

const DownloadJob = struct {
    id: []const u8,
    url: []const u8,
    dest: []const u8,
};

const WorkerCtx = struct {
    io: std.Io,
    jobs: []const DownloadJob,
    next: std.atomic.Value(usize),
    force: bool,
    downloaded: std.atomic.Value(usize),
    cached: std.atomic.Value(usize),
    failed: std.atomic.Value(usize),
};

fn workerMain(ctx: *WorkerCtx) void {
    const alloc = std.heap.smp_allocator;
    while (true) {
        const i = ctx.next.fetchAdd(1, .monotonic);
        if (i >= ctx.jobs.len) break;
        const job = ctx.jobs[i];
        if (!ctx.force and fileExists(ctx.io, job.dest)) {
            if (std.Io.Dir.cwd().readFileAlloc(ctx.io, job.dest, alloc, .limited(4 << 20))) |existing| {
                const ok = isValidWebp(existing);
                alloc.free(existing);
                if (ok) {
                    _ = ctx.cached.fetchAdd(1, .monotonic);
                    continue;
                }
            } else |_| {}
        }
        if (curlDownloadWebp(alloc, ctx.io, job.url, job.dest)) |_| {
            _ = ctx.downloaded.fetchAdd(1, .monotonic);
        } else |_| {
            if (curlDownloadWebp(alloc, ctx.io, job.url, job.dest)) |_| {
                _ = ctx.downloaded.fetchAdd(1, .monotonic);
            } else |_| {
                _ = ctx.failed.fetchAdd(1, .monotonic);
                std.debug.print("[gifts] WARN failed: {s} ({s})\n", .{ job.id, job.url });
            }
        }
    }
}

fn parseTier(raw: []const u8) []const u8 {
    if (std.mem.eql(u8, raw, "1") or std.mem.eql(u8, raw, "2") or std.mem.eql(u8, raw, "3") or
        std.mem.eql(u8, raw, "4") or std.mem.eql(u8, raw, "5") or std.ascii.eqlIgnoreCase(raw, "EX"))
    {
        return raw;
    }
    return "0";
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(alloc);
    var repo_root: []const u8 = ".";
    var game_dir: ?[]const u8 = null;
    var cn_dir_arg: ?[]const u8 = null;
    var workers: usize = 8;
    var force = false;
    var tables_only = false;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--repo-root") and i + 1 < args.len) {
            i += 1;
            repo_root = args[i];
        } else if (std.mem.eql(u8, args[i], "--game-dir") and i + 1 < args.len) {
            i += 1;
            game_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "--cn-dir") and i + 1 < args.len) {
            i += 1;
            cn_dir_arg = args[i];
        } else if (std.mem.eql(u8, args[i], "--workers") and i + 1 < args.len) {
            i += 1;
            workers = std.math.clamp(std.fmt.parseInt(usize, args[i], 10) catch 8, 1, 24);
        } else if (std.mem.eql(u8, args[i], "--force")) {
            force = true;
        } else if (std.mem.eql(u8, args[i], "--tables-only")) {
            tables_only = true;
        }
    }

    const cn_dir = try discoverCnDir(alloc, io, game_dir, cn_dir_arg);
    const cn_names = try loadCnGiftNames(alloc, io, cn_dir);
    std.debug.print("[gifts] cn_dir={s} cn_names={d}\n", .{ cn_dir orelse "(none)", cn_names.count() });

    const json_raw = try curlFetchBytes(alloc, io, GIFTS_JSON_URL, "60");
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, stripBom(json_raw), .{});
    if (parsed.value != .object) return error.InvalidGiftsJson;

    const GiftRow = struct {
        id: []const u8,
        keyword: []const u8,
        tier: []const u8,
        affinity: []const u8,
        enhanceable: []const u8,
        name_zh: []const u8,
        name_en: []const u8,
        src_path: []const u8,
        image: []const u8,
    };

    const RecipeRow = struct {
        id: []const u8,
        keyword: []const u8,
        tier: []const u8,
        name_zh: []const u8,
        recipes_expr: []const u8,
    };

    var rows: std.ArrayList(GiftRow) = .empty;
    var recipe_rows: std.ArrayList(RecipeRow) = .empty;
    var jobs: std.ArrayList(DownloadJob) = .empty;
    var zh_matched: usize = 0;

    var it = parsed.value.object.iterator();
    while (it.next()) |kv| {
        const id = kv.key_ptr.*;
        const val = kv.value_ptr.*;
        if (val != .object) continue;
        const obj = val.object;
        const src_val = obj.get("srcPath") orelse continue;
        if (src_val != .string or src_val.string.len == 0) continue;

        const name_en: []const u8 = blk: {
            if (obj.get("names")) |nv| {
                if (nv == .array and nv.array.items.len > 0 and nv.array.items[0] == .string) {
                    break :blk try cleanTsvAlloc(alloc, nv.array.items[0].string);
                }
            }
            break :blk try cleanTsvAlloc(alloc, src_val.string);
        };
        const name_zh: []const u8 = if (cn_names.get(id)) |zh| blk: {
            zh_matched += 1;
            break :blk zh;
        } else name_en;

        const keyword: []const u8 = if (obj.get("keyword")) |kw| (if (kw == .string) kw.string else "") else "";
        const tier: []const u8 = if (obj.get("tier")) |tv| switch (tv) {
            .string => |s| parseTier(s),
            .integer => |n| try std.fmt.allocPrint(alloc, "{d}", .{n}),
            else => "0",
        } else "0";
        const affinity: []const u8 = if (obj.get("affinity")) |av| (if (av == .string) av.string else "") else "";
        const enh: []const u8 = if (obj.get("enhanceable")) |ev| (if (ev == .bool and ev.bool) "1" else "0") else "0";
        const img_rel = try std.fmt.allocPrint(alloc, "gifts/{s}.webp", .{id});

        try rows.append(alloc, .{
            .id = id,
            .keyword = keyword,
            .tier = tier,
            .affinity = affinity,
            .enhanceable = enh,
            .name_zh = name_zh,
            .name_en = name_en,
            .src_path = src_val.string,
            .image = img_rel,
        });

        if (obj.get("recipes")) |rv| {
            if (rv == .array and rv.array.items.len > 0) {
                var expr_buf: std.ArrayList(u8) = .empty;
                var rec_n: usize = 0;
                for (rv.array.items) |rec_v| {
                    if (rec_v != .array or rec_v.array.items.len == 0) continue;
                    var mat_n: usize = 0;
                    for (rec_v.array.items) |mv| {
                        const ms = switch (mv) {
                            .string => |s| s,
                            .integer => |n| try std.fmt.allocPrint(alloc, "{d}", .{n}),
                            else => continue,
                        };
                        if (ms.len == 0) continue;
                        if (mat_n == 0 and rec_n > 0) try expr_buf.append(alloc, '|');
                        if (mat_n > 0) try expr_buf.append(alloc, '+');
                        try expr_buf.appendSlice(alloc, ms);
                        mat_n += 1;
                    }
                    if (mat_n > 0) rec_n += 1;
                }
                if (rec_n > 0) {
                    try recipe_rows.append(alloc, .{
                        .id = id,
                        .keyword = keyword,
                        .tier = tier,
                        .name_zh = name_zh,
                        .recipes_expr = try expr_buf.toOwnedSlice(alloc),
                    });
                }
            }
        }

        const enc = try urlEncodePathSegment(alloc, src_val.string);
        const url = try std.fmt.allocPrint(alloc, "{s}{s}.webp", .{ GIFTS_ASSET_BASE, enc });
        const dest = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "assets", "catalog", "gifts", try std.fmt.allocPrint(alloc, "{s}.webp", .{id}) });
        try jobs.append(alloc, .{ .id = id, .url = url, .dest = dest });
    }

    std.mem.sort(GiftRow, rows.items, {}, struct {
        fn less(_: void, a: GiftRow, b: GiftRow) bool {
            const na = std.fmt.parseInt(i64, a.id, 10) catch 0;
            const nb = std.fmt.parseInt(i64, b.id, 10) catch 0;
            if (na != nb) return na < nb;
            return std.mem.lessThan(u8, a.id, b.id);
        }
    }.less);

    var aw = std.Io.Writer.Allocating.init(alloc);
    defer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("id\tkeyword\ttier\taffinity\tenhanceable\tname_zh\tname_en\tsrc_path\timage\n");
    for (rows.items) |r| {
        try w.print("{s}\t{s}\t{s}\t{s}\t{s}\t{s}\t{s}\t{s}\t{s}\n", .{
            r.id,
            r.keyword,
            r.tier,
            r.affinity,
            r.enhanceable,
            r.name_zh,
            r.name_en,
            try cleanTsvAlloc(alloc, r.src_path),
            r.image,
        });
    }
    const tsv_path = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables", "ego_gifts.tsv" });
    try writeFileAtomic(io, alloc, tsv_path, aw.written());
    std.debug.print("[gifts] wrote {s}: {d} rows (zh_matched={d})\n", .{ tsv_path, rows.items.len, zh_matched });

    std.mem.sort(RecipeRow, recipe_rows.items, {}, struct {
        fn less(_: void, a: RecipeRow, b: RecipeRow) bool {
            const na = std.fmt.parseInt(i64, a.id, 10) catch 0;
            const nb = std.fmt.parseInt(i64, b.id, 10) catch 0;
            if (na != nb) return na < nb;
            return std.mem.lessThan(u8, a.id, b.id);
        }
    }.less);
    var raw_rec = std.Io.Writer.Allocating.init(alloc);
    defer raw_rec.deinit();
    const rw = &raw_rec.writer;
    try rw.writeAll("result_id\tkeyword\ttier\tname_zh\trecipes\n");
    for (recipe_rows.items) |rr| {
        try rw.print("{s}\t{s}\t{s}\t{s}\t{s}\n", .{ rr.id, rr.keyword, rr.tier, rr.name_zh, rr.recipes_expr });
    }
    const rec_path = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables", "ego_gift_recipes.tsv" });
    try writeFileAtomic(io, alloc, rec_path, raw_rec.written());
    std.debug.print("[gifts] wrote {s}: {d} fusion gifts\n", .{ rec_path, recipe_rows.items.len });

    if (tables_only) return;

    var ctx = WorkerCtx{
        .io = io,
        .jobs = jobs.items,
        .next = .init(0),
        .force = force,
        .downloaded = .init(0),
        .cached = .init(0),
        .failed = .init(0),
    };
    const n_threads = @min(workers, jobs.items.len);
    const threads = try alloc.alloc(std.Thread, n_threads);
    for (0..n_threads) |ti| {
        threads[ti] = try std.Thread.spawn(.{}, workerMain, .{&ctx});
    }
    for (threads) |th| th.join();

    std.debug.print("[gifts] icons: downloaded={d} cached={d} failed={d}\n", .{
        ctx.downloaded.load(.monotonic),
        ctx.cached.load(.monotonic),
        ctx.failed.load(.monotonic),
    });
}
