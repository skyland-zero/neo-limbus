//! Generate compact OCR fuzzy-correction dictionary (`games/limbus/shared/mirror/ocr_dict_data.lua`)
//! from checked-in TSV metadata (`tables/theme_packs.tsv` and `tables/ego_gifts.tsv`).
//!
//! Optionally pass `--cn-dir DIR` pointing at a local `LLC_zh-CN` directory to refresh
//! `games/limbus/tables/theme_packs.tsv` from `MirrorDungeonTheme-1.json` (no local paths stored).
//!
//! Usage:
//!   zig build gen-ocr-dict
//!   zig build gen-ocr-dict -- [--repo-root DIR] [--cn-dir DIR]

const std = @import("std");

const Writer = *std.Io.Writer;

fn writeLuaStr(w: Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (c < 0x20) {
                    try w.print("\\{d:0>3}", .{c});
                } else {
                    try w.writeByte(c);
                }
            },
        }
    }
    try w.writeByte('"');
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

fn appendUnique(alloc: std.mem.Allocator, list: *std.ArrayList([]const u8), seen: *std.StringHashMap(void), raw: []const u8) !void {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return;
    if (seen.contains(s)) return;
    const dup = try alloc.dupe(u8, s);
    try seen.put(dup, {});
    try list.append(alloc, dup);
}

const PackEntry = struct {
    id: i64,
    name_zh: []const u8,
};

fn refreshThemePacksFromCn(alloc: std.mem.Allocator, io: std.Io, cn_dir: []const u8, tsv_path: []const u8) !usize {
    const src = try std.fs.path.join(alloc, &.{ cn_dir, "MirrorDungeonTheme-1.json" });
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, src, alloc, .limited(4 << 20));
    const text = if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    if (parsed.value != .object) return error.InvalidThemeJson;
    const dl = parsed.value.object.get("dataList") orelse return error.MissingDataList;
    if (dl != .array) return error.InvalidThemeJson;

    var entries: std.ArrayList(PackEntry) = .empty;
    for (dl.array.items) |it| {
        if (it != .object) continue;
        const id_v = it.object.get("id") orelse continue;
        const name_v = it.object.get("name") orelse continue;
        if (id_v != .integer or name_v != .string) continue;
        const name = std.mem.trim(u8, name_v.string, " \t\r\n");
        if (name.len == 0) continue;
        try entries.append(alloc, .{ .id = id_v.integer, .name_zh = try alloc.dupe(u8, name) });
    }
    std.mem.sort(PackEntry, entries.items, {}, struct {
        fn less(_: void, a: PackEntry, b: PackEntry) bool {
            return a.id < b.id;
        }
    }.less);

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;
    try w.writeAll("id\tname_zh\n");
    for (entries.items) |e| {
        try w.print("{d}\t{s}\n", .{ e.id, e.name_zh });
    }
    try writeFileAtomic(io, alloc, tsv_path, aw.written());
    return entries.items.len;
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(alloc);
    var repo_root: []const u8 = ".";
    var cn_dir: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--repo-root") and i + 1 < args.len) {
            i += 1;
            repo_root = args[i];
        } else if (std.mem.eql(u8, args[i], "--cn-dir") and i + 1 < args.len) {
            i += 1;
            cn_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "--help") or std.mem.eql(u8, args[i], "-h")) {
            std.debug.print("Usage: gen-ocr-dict [--repo-root DIR] [--cn-dir DIR]\n", .{});
            return;
        }
    }

    const packs_tsv = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables", "theme_packs.tsv" });
    const gifts_tsv = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables", "ego_gifts.tsv" });
    const ids_tsv = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables", "identities.tsv" });
    const dst_lua = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "shared", "mirror", "ocr_dict_data.lua" });

    if (cn_dir) |cd| {
        const cnt = try refreshThemePacksFromCn(alloc, io, cd, packs_tsv);
        std.debug.print("[gen_ocr_dict] refreshed {s}: {d} theme packs\n", .{ packs_tsv, cnt });
    }

    var packs_zh: std.ArrayList([]const u8) = .empty;
    var packs_seen = std.StringHashMap(void).init(alloc);
    if (std.Io.Dir.cwd().readFileAlloc(io, packs_tsv, alloc, .limited(4 << 20))) |raw| {
        const text = if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
        var lines = std.mem.splitAny(u8, text, "\r\n");
        var header = false;
        while (lines.next()) |line| {
            if (line.len == 0) continue;
            if (!header) {
                header = true;
                continue;
            }
            var cols = std.mem.splitScalar(u8, line, '\t');
            _ = cols.next() orelse continue;
            const name_zh = cols.next() orelse continue;
            try appendUnique(alloc, &packs_zh, &packs_seen, name_zh);
        }
    } else |_| {
        std.debug.print("[gen_ocr_dict] WARN missing {s}; pass --cn-dir to generate\n", .{packs_tsv});
    }

    var gifts_zh: std.ArrayList([]const u8) = .empty;
    var gifts_zh_seen = std.StringHashMap(void).init(alloc);
    var gifts_en: std.ArrayList([]const u8) = .empty;
    var gifts_en_seen = std.StringHashMap(void).init(alloc);
    const g_raw = try std.Io.Dir.cwd().readFileAlloc(io, gifts_tsv, alloc, .limited(8 << 20));
    const g_text = if (std.mem.startsWith(u8, g_raw, "\xef\xbb\xbf")) g_raw[3..] else g_raw;
    var glines = std.mem.splitAny(u8, g_text, "\r\n");
    var g_header = false;
    while (glines.next()) |line| {
        if (line.len == 0) continue;
        if (!g_header) {
            g_header = true;
            continue;
        }
        var cols = std.mem.splitScalar(u8, line, '\t');
        _ = cols.next() orelse continue; // id
        _ = cols.next() orelse continue; // keyword
        _ = cols.next() orelse continue; // tier
        _ = cols.next() orelse continue; // affinity
        _ = cols.next() orelse continue; // enhanceable
        const name_zh = cols.next() orelse "";
        const name_en = cols.next() orelse "";
        try appendUnique(alloc, &gifts_zh, &gifts_zh_seen, name_zh);
        try appendUnique(alloc, &gifts_en, &gifts_en_seen, name_en);
    }

    var identity_ids: std.ArrayList([]const u8) = .empty;
    var id_seen = std.StringHashMap(void).init(alloc);
    if (std.Io.Dir.cwd().readFileAlloc(io, ids_tsv, alloc, .limited(4 << 20))) |id_raw| {
        const id_text = if (std.mem.startsWith(u8, id_raw, "\xef\xbb\xbf")) id_raw[3..] else id_raw;
        var ilines = std.mem.splitAny(u8, id_text, "\r\n");
        var i_header = false;
        while (ilines.next()) |line| {
            if (line.len == 0) continue;
            if (!i_header) {
                i_header = true;
                continue;
            }
            var cols = std.mem.splitScalar(u8, line, '\t');
            const id = cols.next() orelse continue;
            try appendUnique(alloc, &identity_ids, &id_seen, id);
        }
    } else |_| {
        std.debug.print("[gen_ocr_dict] WARN missing {s}\n", .{ids_tsv});
    }

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;
    try w.writeAll(
        \\-- shared/mirror/ocr_dict_data.lua
        \\-- AUTO-GENERATED from games/limbus/tables/theme_packs.tsv and ego_gifts.tsv by tools/gen_ocr_dict.zig.
        \\-- Compact canonical name lists for UTF-8 edit-distance OCR snapping (zero image bloat).
        \\
        \\local util = require("shared.runtime.limbus_util")
        \\
        \\local M = {}
        \\
        \\M.THEME_PACKS_ZH = {
        \\
    );
    for (packs_zh.items) |name| {
        try w.writeAll("    ");
        try writeLuaStr(w, name);
        try w.writeAll(",\n");
    }
    try w.writeAll("}\n\nM.GIFT_NAMES_ZH = {\n");
    for (gifts_zh.items) |name| {
        try w.writeAll("    ");
        try writeLuaStr(w, name);
        try w.writeAll(",\n");
    }
    try w.writeAll("}\n\nM.GIFT_NAMES_EN = {\n");
    for (gifts_en.items) |name| {
        try w.writeAll("    ");
        try writeLuaStr(w, name);
        try w.writeAll(",\n");
    }
    try w.writeAll("}\n\nM.IDENTITY_IDS = {\n");
    for (identity_ids.items, 0..) |id, idx| {
        if (idx % 12 == 0) try w.writeAll("    ");
        try writeLuaStr(w, id);
        if (idx + 1 < identity_ids.items.len and idx % 12 != 11) {
            try w.writeAll(", ");
        } else {
            try w.writeAll(",\n");
        }
    }
    try w.writeAll(
        \\}
        \\
        \\util.register("shared.mirror.ocr_dict_data", M)
        \\return M
        \\
    );

    const body = aw.written();
    try writeFileAtomic(io, alloc, dst_lua, body);
    std.debug.print(
        "[gen_ocr_dict] OK: packs_zh={d} gifts_zh={d} gifts_en={d} identity_ids={d} -> {s} ({d} bytes)\n",
        .{ packs_zh.items.len, gifts_zh.items.len, gifts_en.items.len, identity_ids.items.len, dst_lua, body.len },
    );
}
