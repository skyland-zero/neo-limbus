//! Generate `ui/src/catalog.generated.ts` from `games/limbus/tables/*.tsv`.
//!
//! Usage:
//!   zig build gen-ui-catalog
//!   zig build gen-ui-catalog -- [--repo-root DIR]

const std = @import("std");

const Writer = *std.Io.Writer;

fn splitCsvAlloc(alloc: std.mem.Allocator, raw: []const u8) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(alloc);
    var it = std.mem.splitScalar(u8, raw, ',');
    while (it.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " \t\r\n");
        if (trimmed.len > 0) try out.append(alloc, trimmed);
    }
    return out.toOwnedSlice(alloc);
}

fn writeJsonStr(w: Writer, s: []const u8) !void {
    try std.json.Stringify.value(s, .{}, w);
}

fn writeJsonStrArray(w: Writer, items: []const []const u8) !void {
    try w.writeAll("[");
    for (items, 0..) |item, i| {
        if (i > 0) try w.writeAll(", ");
        try writeJsonStr(w, item);
    }
    try w.writeAll("]");
}

const TsvTable = struct {
    headers: []const []const u8,
    rows: []const []const []const u8,

    fn colIndex(self: TsvTable, name: []const u8) !usize {
        for (self.headers, 0..) |h, i| {
            if (std.mem.eql(u8, h, name)) return i;
        }
        std.debug.print("[ui-catalog] ERROR: missing TSV column '{s}'\n", .{name});
        return error.MissingColumn;
    }
};

fn parseTsv(alloc: std.mem.Allocator, raw: []const u8) !TsvTable {
    const text = if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
    var lines = std.mem.splitScalar(u8, text, '\n');

    const header_line_raw = lines.next() orelse return error.EmptyTsv;
    const header_line = std.mem.trimEnd(u8, header_line_raw, "\r");
    if (header_line.len == 0) return error.EmptyTsv;

    var headers: std.ArrayList([]const u8) = .empty;
    var h_it = std.mem.splitScalar(u8, header_line, '\t');
    while (h_it.next()) |col| try headers.append(alloc, col);

    var rows: std.ArrayList([]const []const u8) = .empty;
    while (lines.next()) |line_raw| {
        const line = std.mem.trimEnd(u8, line_raw, "\r");
        if (line.len == 0) continue;
        var cols: std.ArrayList([]const u8) = .empty;
        var c_it = std.mem.splitScalar(u8, line, '\t');
        while (c_it.next()) |col| try cols.append(alloc, col);
        if (cols.items.len != headers.items.len) {
            std.debug.print(
                "[ui-catalog] ERROR: TSV row column count mismatch (expected {d}, got {d}): {s}\n",
                .{ headers.items.len, cols.items.len, line },
            );
            return error.InvalidTsvRow;
        }
        try rows.append(alloc, try cols.toOwnedSlice(alloc));
    }

    return .{
        .headers = try headers.toOwnedSlice(alloc),
        .rows = try rows.toOwnedSlice(alloc),
    };
}

fn readFileUtf8(alloc: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(8 << 20));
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

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(alloc);
    var repo_root: []const u8 = ".";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--repo-root") and i + 1 < args.len) {
            i += 1;
            repo_root = args[i];
        } else if (std.mem.eql(u8, args[i], "--help") or std.mem.eql(u8, args[i], "-h")) {
            std.debug.print("Usage: gen-ui-catalog [--repo-root DIR]\n", .{});
            return;
        }
    }

    const tables_dir = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables" });
    const out_path = try std.fs.path.join(alloc, &.{ repo_root, "ui", "src", "catalog.generated.ts" });

    const sinners_tbl = try parseTsv(alloc, try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "sinners.tsv" })));
    const ids_tbl = try parseTsv(alloc, try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "identities.tsv" })));
    const egos_tbl = try parseTsv(alloc, try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "egos.tsv" })));

    const s_id = try sinners_tbl.colIndex("id");
    const s_key = try sinners_tbl.colIndex("key");
    const s_zh = try sinners_tbl.colIndex("name_zh");
    const s_en = try sinners_tbl.colIndex("name_en");
    const s_accent = try sinners_tbl.colIndex("accent_hex");

    const i_id = try ids_tbl.colIndex("id");
    const i_sid = try ids_tbl.colIndex("sinner_id");
    const i_mod = try ids_tbl.colIndex("id_mod");
    const i_rar = try ids_tbl.colIndex("rarity");
    const i_sea = try ids_tbl.colIndex("season");
    const i_nzh = try ids_tbl.colIndex("name_zh");
    const i_tzh = try ids_tbl.colIndex("title_zh");
    const i_nen = try ids_tbl.colIndex("name_en");
    const i_aff = try ids_tbl.colIndex("affinities");
    const i_kw = try ids_tbl.colIndex("keywords");
    const i_typ = try ids_tbl.colIndex("types");
    const i_tag = try ids_tbl.colIndex("tags");
    const i_img = try ids_tbl.colIndex("image");

    const e_id = try egos_tbl.colIndex("id");
    const e_sid = try egos_tbl.colIndex("sinner_id");
    const e_mod = try egos_tbl.colIndex("ego_mod");
    const e_rank = try egos_tbl.colIndex("rank");
    const e_aff = try egos_tbl.colIndex("affinity");
    const e_sea = try egos_tbl.colIndex("season");
    const e_nzh = try egos_tbl.colIndex("name_zh");
    const e_nen = try egos_tbl.colIndex("name_en");
    const e_img = try egos_tbl.colIndex("image");

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;

    try w.writeAll(
        \\// Auto-generated by games/limbus/tools/gen_ui_catalog.zig from games/limbus/tables/*.tsv.
        \\// Do not edit by hand; rerun `zig build gen-ui-catalog` after updating catalog tables.
        \\
        \\export type EgoRank = "ZAYIN" | "TETH" | "HE" | "WAW" | "ALEPH";
        \\
        \\export interface SinnerCatalogEntry {
        \\  id: number;
        \\  key: string;
        \\  nameZh: string;
        \\  nameEn: string;
        \\  accentHex: string;
        \\}
        \\
        \\export interface IdentityCatalogEntry {
        \\  id: string;
        \\  sinnerId: number;
        \\  idMod: number;
        \\  rarity: number;
        \\  season: number;
        \\  nameZh: string;
        \\  titleZh: string;
        \\  nameEn: string;
        \\  affinities: string[];
        \\  keywords: string[];
        \\  types: string[];
        \\  tags: string[];
        \\  image: string;
        \\}
        \\
        \\export interface EgoCatalogEntry {
        \\  id: string;
        \\  sinnerId: number;
        \\  egoMod: number;
        \\  rank: EgoRank;
        \\  affinity: string;
        \\  season: number;
        \\  nameZh: string;
        \\  nameEn: string;
        \\  image: string;
        \\}
        \\
        \\export const CATALOG_SINNERS: readonly SinnerCatalogEntry[] = [
        \\
    );

    for (sinners_tbl.rows, 0..) |r, idx| {
        const sid = try std.fmt.parseInt(i64, r[s_id], 10);
        try w.writeAll("  {\n    \"id\": ");
        try w.print("{d}", .{sid});
        try w.writeAll(",\n    \"key\": ");
        try writeJsonStr(w, r[s_key]);
        try w.writeAll(",\n    \"nameZh\": ");
        try writeJsonStr(w, r[s_zh]);
        try w.writeAll(",\n    \"nameEn\": ");
        try writeJsonStr(w, r[s_en]);
        try w.writeAll(",\n    \"accentHex\": ");
        try writeJsonStr(w, r[s_accent]);
        try w.writeAll("\n  }");
        if (idx + 1 < sinners_tbl.rows.len) try w.writeAll(",");
        try w.writeAll("\n");
    }

    try w.writeAll("];\n\nexport const CATALOG_IDENTITIES: readonly IdentityCatalogEntry[] = [");
    for (ids_tbl.rows, 0..) |r, idx| {
        if (idx > 0) try w.writeAll(", ");
        const sid = try std.fmt.parseInt(i64, r[i_sid], 10);
        const mod = try std.fmt.parseInt(i64, r[i_mod], 10);
        const rar = try std.fmt.parseInt(i64, r[i_rar], 10);
        const sea = try std.fmt.parseInt(i64, r[i_sea], 10);
        const affs = try splitCsvAlloc(alloc, r[i_aff]);
        const kws = try splitCsvAlloc(alloc, r[i_kw]);
        const typs = try splitCsvAlloc(alloc, r[i_typ]);
        const tags = try splitCsvAlloc(alloc, r[i_tag]);

        try w.writeAll("{\"id\": ");
        try writeJsonStr(w, r[i_id]);
        try w.print(", \"sinnerId\": {d}, \"idMod\": {d}, \"rarity\": {d}, \"season\": {d}, \"nameZh\": ", .{ sid, mod, rar, sea });
        try writeJsonStr(w, r[i_nzh]);
        try w.writeAll(", \"titleZh\": ");
        try writeJsonStr(w, r[i_tzh]);
        try w.writeAll(", \"nameEn\": ");
        try writeJsonStr(w, r[i_nen]);
        try w.writeAll(", \"affinities\": ");
        try writeJsonStrArray(w, affs);
        try w.writeAll(", \"keywords\": ");
        try writeJsonStrArray(w, kws);
        try w.writeAll(", \"types\": ");
        try writeJsonStrArray(w, typs);
        try w.writeAll(", \"tags\": ");
        try writeJsonStrArray(w, tags);
        try w.writeAll(", \"image\": ");
        try writeJsonStr(w, r[i_img]);
        try w.writeAll("}");
    }

    try w.writeAll("];\n\nexport const CATALOG_EGOS: readonly EgoCatalogEntry[] = [");
    for (egos_tbl.rows, 0..) |r, idx| {
        if (idx > 0) try w.writeAll(", ");
        const sid = try std.fmt.parseInt(i64, r[e_sid], 10);
        const mod = try std.fmt.parseInt(i64, r[e_mod], 10);
        const sea = try std.fmt.parseInt(i64, r[e_sea], 10);

        try w.writeAll("{\"id\": ");
        try writeJsonStr(w, r[e_id]);
        try w.print(", \"sinnerId\": {d}, \"egoMod\": {d}, \"rank\": ", .{ sid, mod });
        try writeJsonStr(w, r[e_rank]);
        try w.writeAll(", \"affinity\": ");
        try writeJsonStr(w, r[e_aff]);
        try w.print(", \"season\": {d}, \"nameZh\": ", .{sea});
        try writeJsonStr(w, r[e_nzh]);
        try w.writeAll(", \"nameEn\": ");
        try writeJsonStr(w, r[e_nen]);
        try w.writeAll(", \"image\": ");
        try writeJsonStr(w, r[e_img]);
        try w.writeAll("}");
    }
    try w.writeAll("];\n");

    const out_bytes = aw.written();
    try writeFileAtomic(io, alloc, out_path, out_bytes);
    std.debug.print(
        "[ui-catalog] Wrote {s} ({d} sinners, {d} identities, {d} egos, {d} bytes)\n",
        .{ out_path, sinners_tbl.rows.len, ids_tbl.rows.len, egos_tbl.rows.len, out_bytes.len },
    );
}
