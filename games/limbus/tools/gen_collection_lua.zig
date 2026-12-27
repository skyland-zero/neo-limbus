//! Generate `games/limbus/shared/collection/catalog_data.lua` from tables/*.tsv.
//!
//! Usage:
//!   zig build gen-collection-lua
//!   zig build gen-collection-lua -- [--repo-root DIR]

const std = @import("std");

const Writer = *std.Io.Writer;

const TsvTable = struct {
    headers: []const []const u8,
    rows: []const []const []const u8,

    fn colIndex(self: TsvTable, name: []const u8) !usize {
        for (self.headers, 0..) |h, i| {
            if (std.mem.eql(u8, h, name)) return i;
        }
        std.debug.print("[collection-lua] ERROR: missing TSV column '{s}'\n", .{name});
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
        if (cols.items.len != headers.items.len) return error.InvalidTsvRow;
        try rows.append(alloc, try cols.toOwnedSlice(alloc));
    }
    return .{ .headers = try headers.toOwnedSlice(alloc), .rows = try rows.toOwnedSlice(alloc) };
}

fn readFileUtf8(alloc: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(8 << 20));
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

fn writeLuaStr(w: Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => try w.writeByte(c),
        }
    }
    try w.writeByte('"');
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
            std.debug.print("Usage: gen-collection-lua [--repo-root DIR]\n", .{});
            return;
        }
    }

    const tables_dir = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables" });
    const out_path = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "shared", "collection", "catalog_data.lua" });

    const sinners_tbl = try parseTsv(alloc, try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "sinners.tsv" })));
    const ids_tbl = try parseTsv(alloc, try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "identities.tsv" })));
    const egos_tbl = try parseTsv(alloc, try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "egos.tsv" })));

    const s_id = try sinners_tbl.colIndex("id");
    const s_key = try sinners_tbl.colIndex("key");
    const s_zh = try sinners_tbl.colIndex("name_zh");
    const s_en = try sinners_tbl.colIndex("name_en");

    const i_id = try ids_tbl.colIndex("id");
    const i_sid = try ids_tbl.colIndex("sinner_id");
    const i_mod = try ids_tbl.colIndex("id_mod");
    const i_rar = try ids_tbl.colIndex("rarity");
    const i_tzh = try ids_tbl.colIndex("title_zh");
    const i_nen = try ids_tbl.colIndex("name_en");

    const e_id = try egos_tbl.colIndex("id");
    const e_sid = try egos_tbl.colIndex("sinner_id");
    const e_mod = try egos_tbl.colIndex("ego_mod");
    const e_rank = try egos_tbl.colIndex("rank");
    const e_nzh = try egos_tbl.colIndex("name_zh");
    const e_nen = try egos_tbl.colIndex("name_en");

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;
    try w.writeAll(
        \\-- Auto-generated by games/limbus/tools/gen_collection_lua.zig from games/limbus/tables/*.tsv.
        \\-- Do not edit by hand; rerun `zig build gen-collection-lua` after updating catalog tables.
        \\
        \\return {
        \\  sinners = {
        \\
    );
    for (sinners_tbl.rows) |row| {
        try w.print("    [{s}] = {{ id = {s}, key = ", .{ row[s_id], row[s_id] });
        try writeLuaStr(w, row[s_key]);
        try w.writeAll(", name_zh = ");
        try writeLuaStr(w, row[s_zh]);
        try w.writeAll(", name_en = ");
        try writeLuaStr(w, row[s_en]);
        try w.writeAll(" },\n");
    }
    try w.writeAll("  },\n  identities = {\n");
    for (ids_tbl.rows) |row| {
        try w.writeAll("    { id = ");
        try writeLuaStr(w, row[i_id]);
        try w.print(", sinner = {s}, mod = {s}, rarity = {s}, title_zh = ", .{ row[i_sid], row[i_mod], row[i_rar] });
        try writeLuaStr(w, row[i_tzh]);
        try w.writeAll(", name_en = ");
        try writeLuaStr(w, row[i_nen]);
        try w.writeAll(" },\n");
    }
    try w.writeAll("  },\n  egos = {\n");
    for (egos_tbl.rows) |row| {
        try w.writeAll("    { id = ");
        try writeLuaStr(w, row[e_id]);
        try w.print(", sinner = {s}, mod = {s}, rank = ", .{ row[e_sid], row[e_mod] });
        try writeLuaStr(w, row[e_rank]);
        try w.writeAll(", name_zh = ");
        try writeLuaStr(w, row[e_nzh]);
        try w.writeAll(", name_en = ");
        try writeLuaStr(w, row[e_nen]);
        try w.writeAll(" },\n");
    }
    try w.writeAll("  },\n}\n");

    try writeFileAtomic(io, alloc, out_path, aw.written());
    std.debug.print("[collection-lua] Wrote {s} ({d} identities, {d} egos, {d} bytes)\n", .{
        out_path, ids_tbl.rows.len, egos_tbl.rows.len, aw.written().len,
    });
}
