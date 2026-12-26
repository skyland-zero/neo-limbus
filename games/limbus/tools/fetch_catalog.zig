//! Fetch Limbus Company identity/E.G.O metadata tables and compact WebP portraits.
//!
//! Usage:
//!   zig build fetch-catalog -- [--repo-root DIR] [--game-dir DIR] [--cn-dir DIR]
//!                              [--workers N] [--force] [--tables-only] [--include-normal]
//!
//! Sources:
//! - Metadata and 256x256 WebP profile cards: https://limbus-assets.eldritchtools.com
//! - Chinese names/titles (optional, auto-detected from local LLC_zh-CN folder).

const std = @import("std");

const DATA_BASE = "https://limbus-assets.eldritchtools.com/data";
const ASSETS_BASE = "https://limbus-assets.eldritchtools.com/assets";

const SinnerSpec = struct {
    id: u8,
    key: []const u8,
    name_zh: []const u8,
    name_en: []const u8,
    accent_hex: []const u8,
};

const SINNERS = [_]SinnerSpec{
    .{ .id = 1, .key = "yi_sang", .name_zh = "李箱", .name_en = "Yi Sang", .accent_hex = "#D4DFE8" },
    .{ .id = 2, .key = "faust", .name_zh = "浮士德", .name_en = "Faust", .accent_hex = "#F3E6E8" },
    .{ .id = 3, .key = "don_quixote", .name_zh = "堂吉诃德", .name_en = "Don Quixote", .accent_hex = "#F6D455" },
    .{ .id = 4, .key = "ryoshu", .name_zh = "良秀", .name_en = "Ryoshu", .accent_hex = "#CF1919" },
    .{ .id = 5, .key = "meursault", .name_zh = "默尔索", .name_en = "Meursault", .accent_hex = "#2D4F8A" },
    .{ .id = 6, .key = "hong_lu", .name_zh = "鸿璐", .name_en = "Hong Lu", .accent_hex = "#5ED6C6" },
    .{ .id = 7, .key = "heathcliff", .name_zh = "希斯克利夫", .name_en = "Heathcliff", .accent_hex = "#5E3A7A" },
    .{ .id = 8, .key = "ishmael", .name_zh = "以实玛利", .name_en = "Ishmael", .accent_hex = "#FF7F32" },
    .{ .id = 9, .key = "rodion", .name_zh = "罗佳", .name_en = "Rodion", .accent_hex = "#9E1F2A" },
    .{ .id = 10, .key = "sinclair", .name_zh = "辛克莱", .name_en = "Sinclair", .accent_hex = "#88A825" },
    .{ .id = 11, .key = "outis", .name_zh = "奥提斯", .name_en = "Outis", .accent_hex = "#5E6B3A" },
    .{ .id = 12, .key = "gregor", .name_zh = "格里高尔", .name_en = "Gregor", .accent_hex = "#8B5A2B" },
};

const ICON_NAMES = [_][]const u8{
    "0",       "00",    "000",
    "wrath",   "lust",  "sloth",   "gluttony", "gloom",   "pride", "envy",
    "Burn",    "Bleed", "Tremor",  "Rupture",  "Sinking", "Poise", "Charge",
    "Slash",   "Pierce", "Blunt",
    "Guard",   "Evade", "Counter",
    "zayin",   "teth",  "he",      "waw",      "aleph",
};

fn rankOrder(rank: []const u8) u8 {
    if (std.ascii.eqlIgnoreCase(rank, "ZAYIN")) return 0;
    if (std.ascii.eqlIgnoreCase(rank, "TETH")) return 1;
    if (std.ascii.eqlIgnoreCase(rank, "HE")) return 2;
    if (std.ascii.eqlIgnoreCase(rank, "WAW")) return 3;
    if (std.ascii.eqlIgnoreCase(rank, "ALEPH")) return 4;
    return 9;
}

fn isValidWebp(data: []const u8) bool {
    return data.len >= 16 and
        std.mem.eql(u8, data[0..4], "RIFF") and
        std.mem.eql(u8, data[8..12], "WEBP");
}

fn stripBom(raw: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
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
    if (out.items.len > 0 and out.items[out.items.len - 1] == ' ') {
        _ = out.pop();
    }
    return out.toOwnedSlice(alloc);
}

fn lowerAlloc(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    const out = try alloc.dupe(u8, raw);
    for (out) |*c| c.* = std.ascii.toLower(c.*);
    return out;
}

fn upperAlloc(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    const out = try alloc.dupe(u8, raw);
    for (out) |*c| c.* = std.ascii.toUpper(c.*);
    return out;
}

fn fileExists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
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

fn writeTsv(io: std.Io, alloc: std.mem.Allocator, path: []const u8, header: []const []const u8, rows: []const []const []const u8) !void {
    var aw = std.Io.Writer.Allocating.init(alloc);
    defer aw.deinit();
    const w = &aw.writer;
    for (header, 0..) |col, i| {
        if (i > 0) try w.writeByte('\t');
        try w.writeAll(col);
    }
    try w.writeByte('\n');
    for (rows) |row| {
        for (row, 0..) |cell, i| {
            if (i > 0) try w.writeByte('\t');
            const cleaned = try cleanTsvAlloc(alloc, cell);
            defer alloc.free(cleaned);
            try w.writeAll(cleaned);
        }
        try w.writeByte('\n');
    }
    try writeFileAtomic(io, alloc, path, aw.written());
}

fn curlFetchBytes(alloc: std.mem.Allocator, io: std.Io, url: []const u8, timeout_s: []const u8) ![]u8 {
    const res = try std.process.run(alloc, io, .{
        .argv = &.{ "curl.exe", "-sS", "-L", "--fail", "--max-time", timeout_s, url },
        .stdout_limit = .limited(16 << 20),
        .stderr_limit = .limited(64 << 10),
    });
    defer alloc.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code != 0) {
            std.debug.print("[catalog] curl failed ({d}) {s}: {s}\n", .{ code, url, res.stderr });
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

fn curlDownloadFile(alloc: std.mem.Allocator, io: std.Io, url: []const u8, dest: []const u8, check_webp: bool) !usize {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(dest)) |parent| {
        try cwd.createDirPath(io, parent);
    }
    const tmp = try std.fmt.allocPrint(alloc, "{s}.tmp", .{dest});
    defer alloc.free(tmp);

    const res = try std.process.run(alloc, io, .{
        .argv = &.{ "curl.exe", "-sS", "-L", "--fail", "--max-time", "20", "-o", tmp, url },
        .stdout_limit = .limited(64 << 10),
        .stderr_limit = .limited(64 << 10),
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

    const data = cwd.readFileAlloc(io, tmp, alloc, .limited(8 << 20)) catch {
        cwd.deleteFile(io, tmp) catch {};
        return error.DownloadFailed;
    };
    defer alloc.free(data);

    if (check_webp and !isValidWebp(data)) {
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
        const p1 = try std.fs.path.join(alloc, &.{ cd, "Personalities.json" });
        const p2 = try std.fs.path.join(alloc, &.{ cd, "Egos.json" });
        return if (fileExists(io, p1) and fileExists(io, p2)) cd else null;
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
        const p1 = try std.fs.path.join(alloc, &.{ cand, "Personalities.json" });
        const p2 = try std.fs.path.join(alloc, &.{ cand, "Egos.json" });
        if (fileExists(io, p1) and fileExists(io, p2)) return cand;
    }
    return null;
}

fn loadCnMap(alloc: std.mem.Allocator, io: std.Io, cn_dir: ?[]const u8, filename: []const u8) !std.StringHashMap(std.json.ObjectMap) {
    var map = std.StringHashMap(std.json.ObjectMap).init(alloc);
    const cd = cn_dir orelse return map;
    const path = try std.fs.path.join(alloc, &.{ cd, filename });
    if (!fileExists(io, path)) return map;

    const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(16 << 20));
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, stripBom(raw), .{});
    if (parsed.value != .object) return map;
    const dl = parsed.value.object.get("dataList") orelse return map;
    if (dl != .array) return map;
    for (dl.array.items) |item| {
        if (item != .object) continue;
        const id_val = item.object.get("id") orelse continue;
        const id_str = switch (id_val) {
            .integer => |n| try std.fmt.allocPrint(alloc, "{d}", .{n}),
            .string => |s| s,
            else => continue,
        };
        try map.put(id_str, item.object);
    }
    return map;
}

fn objInt(obj: std.json.ObjectMap, key: []const u8, default: i64) i64 {
    const v = obj.get(key) orelse return default;
    return switch (v) {
        .integer => |n| n,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch default,
        else => default,
    };
}

fn objStr(obj: std.json.ObjectMap, key: []const u8) []const u8 {
    const v = obj.get(key) orelse return "";
    return if (v == .string) v.string else "";
}

fn joinJsonArray(alloc: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, lower: bool) ![]const u8 {
    const v = obj.get(key) orelse return "";
    if (v != .array) return "";
    var out: std.ArrayList(u8) = .empty;
    for (v.array.items, 0..) |item, i| {
        if (i > 0) try out.append(alloc, ',');
        if (item != .string) continue;
        if (lower) {
            const l = try lowerAlloc(alloc, item.string);
            try out.appendSlice(alloc, l);
        } else {
            const c = try cleanTsvAlloc(alloc, item.string);
            try out.appendSlice(alloc, c);
        }
    }
    return out.toOwnedSlice(alloc);
}

fn sinnerZh(sinner_id: i64) []const u8 {
    for (SINNERS) |s| {
        if (s.id == sinner_id) return s.name_zh;
    }
    return "";
}

fn formatIsoUtc(buf: *[32]u8, epoch_secs: u64) []const u8 {
    const es = std.time.epoch.EpochSeconds{ .secs = epoch_secs };
    const day = es.getEpochDay();
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        yd.year,
        md.month.numeric(),
        md.day_index + 1,
        ds.getHoursIntoDay(),
        ds.getMinutesIntoHour(),
        ds.getSecondsIntoMinute(),
    }) catch "1970-01-01T00:00:00Z";
}

const JobStatus = enum { ok, cached, missing };

const DownloadJob = struct {
    key: []const u8,
    dest: []const u8,
    urls: []const []const u8,
    optional: bool,
    status: JobStatus = .missing,
    bytes: usize = 0,
};

const WorkerCtx = struct {
    io: std.Io,
    jobs: []DownloadJob,
    next_idx: std.atomic.Value(usize),
    done_count: std.atomic.Value(usize),
    force: bool,
};

fn workerMain(ctx: *WorkerCtx) void {
    const alloc = std.heap.smp_allocator;
    const cwd = std.Io.Dir.cwd();
    while (true) {
        const idx = ctx.next_idx.fetchAdd(1, .monotonic);
        if (idx >= ctx.jobs.len) break;
        const job = &ctx.jobs[idx];

        const is_webp = std.mem.endsWith(u8, job.dest, ".webp");
        var handled = false;
        if (!ctx.force) {
            if (cwd.readFileAlloc(ctx.io, job.dest, alloc, .limited(8 << 20))) |existing| {
                defer alloc.free(existing);
                if (existing.len >= 16 and (!is_webp or isValidWebp(existing))) {
                    job.status = .cached;
                    job.bytes = existing.len;
                    handled = true;
                }
            } else |_| {}
        }

        if (!handled) {
            for (job.urls) |url| {
                if (curlDownloadFile(alloc, ctx.io, url, job.dest, is_webp)) |n| {
                    job.status = .ok;
                    job.bytes = n;
                    break;
                } else |_| {}
            }
        }

        const done = ctx.done_count.fetchAdd(1, .monotonic) + 1;
        if (done % 50 == 0 or done == ctx.jobs.len) {
            std.debug.print("  progress: {d}/{d}\n", .{ done, ctx.jobs.len });
        }
    }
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
    var include_normal = false;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--repo-root") and i + 1 < args.len) {
            i += 1;
            repo_root = args[i];
        } else if (std.mem.eql(u8, a, "--game-dir") and i + 1 < args.len) {
            i += 1;
            game_dir = args[i];
        } else if (std.mem.eql(u8, a, "--cn-dir") and i + 1 < args.len) {
            i += 1;
            cn_dir_arg = args[i];
        } else if (std.mem.eql(u8, a, "--workers") and i + 1 < args.len) {
            i += 1;
            workers = @max(1, std.fmt.parseInt(usize, args[i], 10) catch 8);
        } else if (std.mem.eql(u8, a, "--force")) {
            force = true;
        } else if (std.mem.eql(u8, a, "--tables-only")) {
            tables_only = true;
        } else if (std.mem.eql(u8, a, "--include-normal")) {
            include_normal = true;
        } else if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h")) {
            std.debug.print(
                "Usage: fetch-catalog [--repo-root DIR] [--game-dir DIR] [--cn-dir DIR] [--workers N] [--force] [--tables-only] [--include-normal]\n",
                .{},
            );
            return;
        }
    }

    const tables_dir = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables" });
    const catalog_dir = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "assets", "catalog" });
    const cache_dir = try std.fs.path.join(alloc, &.{ catalog_dir, "_meta" });
    try std.Io.Dir.cwd().createDirPath(io, cache_dir);

    std.debug.print("[catalog] Fetching identities_mini.json & egos_mini.json ...\n", .{});
    const ids_raw = try curlFetchBytes(alloc, io, DATA_BASE ++ "/identities_mini.json", "25");
    const egos_raw = try curlFetchBytes(alloc, io, DATA_BASE ++ "/egos_mini.json", "25");

    const ids_parsed = try std.json.parseFromSlice(std.json.Value, alloc, stripBom(ids_raw), .{});
    const egos_parsed = try std.json.parseFromSlice(std.json.Value, alloc, stripBom(egos_raw), .{});

    var ids_pretty = std.Io.Writer.Allocating.init(alloc);
    try std.json.Stringify.value(ids_parsed.value, .{ .whitespace = .indent_2 }, &ids_pretty.writer);
    try writeFileAtomic(io, alloc, try std.fs.path.join(alloc, &.{ cache_dir, "identities_mini.json" }), ids_pretty.written());

    var egos_pretty = std.Io.Writer.Allocating.init(alloc);
    try std.json.Stringify.value(egos_parsed.value, .{ .whitespace = .indent_2 }, &egos_pretty.writer);
    try writeFileAtomic(io, alloc, try std.fs.path.join(alloc, &.{ cache_dir, "egos_mini.json" }), egos_pretty.written());

    const cn_dir = try discoverCnDir(alloc, io, game_dir, cn_dir_arg);
    if (cn_dir) |cd| {
        std.debug.print("[catalog] Using local Chinese localization: {s}\n", .{std.fs.path.basename(cd)});
    } else {
        std.debug.print("[catalog] Warning: LLC_zh-CN folder not found; Chinese titles will fall back to English.\n", .{});
    }
    const cn_ids = try loadCnMap(alloc, io, cn_dir, "Personalities.json");
    const cn_egos = try loadCnMap(alloc, io, cn_dir, "Egos.json");

    // 1) sinners.tsv
    var sinner_rows: [SINNERS.len][]const []const u8 = undefined;
    for (SINNERS, 0..) |s, idx| {
        const row = try alloc.alloc([]const u8, 5);
        row[0] = try std.fmt.allocPrint(alloc, "{d}", .{s.id});
        row[1] = s.key;
        row[2] = s.name_zh;
        row[3] = s.name_en;
        row[4] = s.accent_hex;
        sinner_rows[idx] = row;
    }
    try writeTsv(
        io,
        alloc,
        try std.fs.path.join(alloc, &.{ tables_dir, "sinners.tsv" }),
        &.{ "id", "key", "name_zh", "name_en", "accent_hex" },
        &sinner_rows,
    );

    // 2) identities.tsv
    var id_keys: std.ArrayList([]const u8) = .empty;
    var id_it = ids_parsed.value.object.iterator();
    while (id_it.next()) |e| try id_keys.append(alloc, e.key_ptr.*);
    std.mem.sort([]const u8, id_keys.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            const na = std.fmt.parseInt(i64, a, 10) catch 0;
            const nb = std.fmt.parseInt(i64, b, 10) catch 0;
            return na < nb;
        }
    }.lessThan);

    var id_rows: std.ArrayList([]const []const u8) = .empty;
    var cn_missing_ids: std.ArrayList([]const u8) = .empty;
    for (id_keys.items) |k| {
        const m = ids_parsed.value.object.get(k).?.object;
        const num = std.fmt.parseInt(i64, k, 10) catch 0;
        const sid = objInt(m, "sinnerId", @mod(@divTrunc(num, 100), 100));
        const id_mod = @mod(num, 100);
        const rar = objInt(m, "rank", 1);
        const sea = objInt(m, "season", 0);
        const name_en = try cleanTsvAlloc(alloc, objStr(m, "name"));
        const cn_row = cn_ids.get(k);
        var title_zh: []const u8 = name_en;
        var name_zh: []const u8 = sinnerZh(sid);
        if (cn_row) |cr| {
            title_zh = try cleanTsvAlloc(alloc, objStr(cr, "title"));
            const cn_name = try cleanTsvAlloc(alloc, objStr(cr, "name"));
            if (cn_name.len > 0) name_zh = cn_name;
        } else {
            try cn_missing_ids.append(alloc, k);
        }

        const row = try alloc.alloc([]const u8, 13);
        row[0] = k;
        row[1] = try std.fmt.allocPrint(alloc, "{d}", .{sid});
        row[2] = try std.fmt.allocPrint(alloc, "{d}", .{id_mod});
        row[3] = try std.fmt.allocPrint(alloc, "{d}", .{rar});
        row[4] = try std.fmt.allocPrint(alloc, "{d}", .{sea});
        row[5] = name_zh;
        row[6] = title_zh;
        row[7] = name_en;
        row[8] = try joinJsonArray(alloc, m, "affinities", true);
        row[9] = try joinJsonArray(alloc, m, "skillKeywordList", true);
        row[10] = try joinJsonArray(alloc, m, "types", true);
        row[11] = try joinJsonArray(alloc, m, "tags", false);
        row[12] = try std.fmt.allocPrint(alloc, "identities/{s}.webp", .{k});
        try id_rows.append(alloc, row);
    }
    try writeTsv(
        io,
        alloc,
        try std.fs.path.join(alloc, &.{ tables_dir, "identities.tsv" }),
        &.{ "id", "sinner_id", "id_mod", "rarity", "season", "name_zh", "title_zh", "name_en", "affinities", "keywords", "types", "tags", "image" },
        id_rows.items,
    );

    // 3) egos.tsv
    const EgoSortEntry = struct {
        key: []const u8,
        sinner_id: i64,
        rank_ord: u8,
        num: i64,
    };
    var ego_keys_sort: std.ArrayList(EgoSortEntry) = .empty;
    var ego_it = egos_parsed.value.object.iterator();
    while (ego_it.next()) |e| {
        const m = e.value_ptr.*.object;
        try ego_keys_sort.append(alloc, .{
            .key = e.key_ptr.*,
            .sinner_id = objInt(m, "sinnerId", 0),
            .rank_ord = rankOrder(objStr(m, "rank")),
            .num = std.fmt.parseInt(i64, e.key_ptr.*, 10) catch 0,
        });
    }
    std.mem.sort(EgoSortEntry, ego_keys_sort.items, {}, struct {
        fn lessThan(_: void, a: EgoSortEntry, b: EgoSortEntry) bool {
            if (a.sinner_id != b.sinner_id) return a.sinner_id < b.sinner_id;
            if (a.rank_ord != b.rank_ord) return a.rank_ord < b.rank_ord;
            return a.num < b.num;
        }
    }.lessThan);

    var ego_rows: std.ArrayList([]const []const u8) = .empty;
    var cn_missing_egos: std.ArrayList([]const u8) = .empty;
    for (ego_keys_sort.items) |entry| {
        const k = entry.key;
        const m = egos_parsed.value.object.get(k).?.object;
        const sid = objInt(m, "sinnerId", @mod(@divTrunc(entry.num, 100), 100));
        const ego_mod = @mod(entry.num, 100);
        const rank = try upperAlloc(alloc, try cleanTsvAlloc(alloc, objStr(m, "rank")));
        const aff = try lowerAlloc(alloc, try cleanTsvAlloc(alloc, objStr(m, "affinity")));
        const sea = objInt(m, "season", 0);
        const name_en = try cleanTsvAlloc(alloc, objStr(m, "name"));
        var name_zh: []const u8 = name_en;
        if (cn_egos.get(k)) |cr| {
            const cn_name = try cleanTsvAlloc(alloc, objStr(cr, "name"));
            if (cn_name.len > 0) name_zh = cn_name;
        } else {
            try cn_missing_egos.append(alloc, k);
        }

        const row = try alloc.alloc([]const u8, 9);
        row[0] = k;
        row[1] = try std.fmt.allocPrint(alloc, "{d}", .{sid});
        row[2] = try std.fmt.allocPrint(alloc, "{d}", .{ego_mod});
        row[3] = rank;
        row[4] = aff;
        row[5] = try std.fmt.allocPrint(alloc, "{d}", .{sea});
        row[6] = name_zh;
        row[7] = name_en;
        row[8] = try std.fmt.allocPrint(alloc, "egos/{s}.webp", .{k});
        try ego_rows.append(alloc, row);
    }
    try writeTsv(
        io,
        alloc,
        try std.fs.path.join(alloc, &.{ tables_dir, "egos.tsv" }),
        &.{ "id", "sinner_id", "ego_mod", "rank", "affinity", "season", "name_zh", "name_en", "image" },
        ego_rows.items,
    );

    std.debug.print(
        "[catalog] Wrote tables: sinners={d}, identities={d} (cn_fallback={d}), egos={d} (cn_fallback={d})\n",
        .{ SINNERS.len, id_rows.items.len, cn_missing_ids.items.len, ego_rows.items.len, cn_missing_egos.items.len },
    );

    if (tables_only) return;

    var jobs: std.ArrayList(DownloadJob) = .empty;
    for (SINNERS) |s| {
        const urls = try alloc.alloc([]const u8, 1);
        urls[0] = try std.fmt.allocPrint(alloc, "{s}/sinners/{s}.webp", .{ ASSETS_BASE, s.key });
        try jobs.append(alloc, .{
            .key = try std.fmt.allocPrint(alloc, "sinners/{s}", .{s.key}),
            .dest = try std.fs.path.join(alloc, &.{ catalog_dir, "sinners", try std.fmt.allocPrint(alloc, "{s}.webp", .{s.key}) }),
            .urls = urls,
            .optional = false,
        });
    }
    for (id_keys.items) |k| {
        const urls = try alloc.alloc([]const u8, 2);
        urls[0] = try std.fmt.allocPrint(alloc, "{s}/identities/{s}_gacksung_profile.webp", .{ ASSETS_BASE, k });
        urls[1] = try std.fmt.allocPrint(alloc, "{s}/identities/{s}_normal_profile.webp", .{ ASSETS_BASE, k });
        try jobs.append(alloc, .{
            .key = try std.fmt.allocPrint(alloc, "identities/{s}", .{k}),
            .dest = try std.fs.path.join(alloc, &.{ catalog_dir, "identities", try std.fmt.allocPrint(alloc, "{s}.webp", .{k}) }),
            .urls = urls,
            .optional = false,
        });
        if (include_normal) {
            const nurls = try alloc.alloc([]const u8, 1);
            nurls[0] = try std.fmt.allocPrint(alloc, "{s}/identities/{s}_normal_profile.webp", .{ ASSETS_BASE, k });
            try jobs.append(alloc, .{
                .key = try std.fmt.allocPrint(alloc, "identities/{s}_normal", .{k}),
                .dest = try std.fs.path.join(alloc, &.{ catalog_dir, "identities", try std.fmt.allocPrint(alloc, "{s}_normal.webp", .{k}) }),
                .urls = nurls,
                .optional = true,
            });
        }
    }
    for (ego_keys_sort.items) |entry| {
        const k = entry.key;
        const urls = try alloc.alloc([]const u8, 1);
        urls[0] = try std.fmt.allocPrint(alloc, "{s}/egos/{s}_awaken_profile.webp", .{ ASSETS_BASE, k });
        try jobs.append(alloc, .{
            .key = try std.fmt.allocPrint(alloc, "egos/{s}", .{k}),
            .dest = try std.fs.path.join(alloc, &.{ catalog_dir, "egos", try std.fmt.allocPrint(alloc, "{s}.webp", .{k}) }),
            .urls = urls,
            .optional = false,
        });
    }
    for (ICON_NAMES) |name| {
        const urls = try alloc.alloc([]const u8, 1);
        urls[0] = try std.fmt.allocPrint(alloc, "{s}/icons/{s}.webp", .{ ASSETS_BASE, name });
        try jobs.append(alloc, .{
            .key = try std.fmt.allocPrint(alloc, "icons/{s}", .{name}),
            .dest = try std.fs.path.join(alloc, &.{ catalog_dir, "icons", try std.fmt.allocPrint(alloc, "{s}.webp", .{name}) }),
            .urls = urls,
            .optional = true,
        });
    }

    const t0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    std.debug.print("[catalog] Syncing {d} image assets with {d} workers ...\n", .{ jobs.items.len, workers });
    var ctx = WorkerCtx{
        .io = io,
        .jobs = jobs.items,
        .next_idx = std.atomic.Value(usize).init(0),
        .done_count = std.atomic.Value(usize).init(0),
        .force = force,
    };

    const thread_count = @min(workers, @max(1, jobs.items.len));
    const threads = try alloc.alloc(std.Thread, thread_count);
    for (threads) |*th| {
        th.* = try std.Thread.spawn(.{}, workerMain, .{&ctx});
    }
    for (threads) |th| th.join();

    const elapsed_ns = std.Io.Timestamp.now(io, .awake).toNanoseconds() - t0;
    const elapsed_s = @as(f64, @floatFromInt(elapsed_ns)) / 1e9;

    var ok_count: usize = 0;
    var cached_count: usize = 0;
    var total_bytes: u64 = 0;
    var missing_req: std.ArrayList([]const u8) = .empty;
    var missing_opt: std.ArrayList([]const u8) = .empty;
    for (jobs.items) |j| {
        switch (j.status) {
            .ok => ok_count += 1,
            .cached => cached_count += 1,
            .missing => {
                if (j.optional) try missing_opt.append(alloc, j.key) else try missing_req.append(alloc, j.key);
            },
        }
        total_bytes += j.bytes;
    }

    const now_secs_i = std.Io.Timestamp.now(io, .real).toSeconds();
    const now_secs: u64 = if (now_secs_i > 0) @intCast(now_secs_i) else 0;
    var ts_buf: [32]u8 = undefined;
    const ts_str = formatIsoUtc(&ts_buf, now_secs);

    var maw = std.Io.Writer.Allocating.init(alloc);
    const mw = &maw.writer;
    try mw.writeAll("{\n  \"generated_at_utc\": ");
    try std.json.Stringify.value(ts_str, .{}, mw);
    try mw.writeAll(",\n  \"source_assets\": ");
    try std.json.Stringify.value(ASSETS_BASE, .{}, mw);
    try mw.print(
        ",\n  \"cn_localization_found\": {s},\n  \"counts\": {{\n    \"sinners\": {d},\n    \"identities\": {d},\n    \"egos\": {d},\n    \"assets_total\": {d},\n    \"assets_downloaded\": {d},\n    \"assets_cached\": {d},\n    \"assets_missing_required\": {d},\n    \"assets_missing_optional\": {d}\n  }},\n  \"total_bytes\": {d},\n  \"cn_fallback_identities\": ",
        .{
            if (cn_dir != null) "true" else "false",
            SINNERS.len,
            id_rows.items.len,
            ego_rows.items.len,
            jobs.items.len,
            ok_count,
            cached_count,
            missing_req.items.len,
            missing_opt.items.len,
            total_bytes,
        },
    );
    try std.json.Stringify.value(cn_missing_ids.items, .{}, mw);
    try mw.writeAll(",\n  \"cn_fallback_egos\": ");
    try std.json.Stringify.value(cn_missing_egos.items, .{}, mw);
    try mw.writeAll(",\n  \"missing_required\": ");
    try std.json.Stringify.value(missing_req.items, .{}, mw);
    try mw.writeAll(",\n  \"missing_optional\": ");
    try std.json.Stringify.value(missing_opt.items, .{}, mw);
    try mw.writeAll("\n}\n");
    try writeFileAtomic(io, alloc, try std.fs.path.join(alloc, &.{ catalog_dir, "manifest.json" }), maw.written());

    std.debug.print(
        "[catalog] Done in {d:.1}s: downloaded={d}, cached={d}, missing_required={d}, missing_optional={d}, size={d:.2} MiB\n",
        .{
            elapsed_s,
            ok_count,
            cached_count,
            missing_req.items.len,
            missing_opt.items.len,
            @as(f64, @floatFromInt(total_bytes)) / (1024.0 * 1024.0),
        },
    );
    if (missing_req.items.len > 0) std.process.exit(1);
}
