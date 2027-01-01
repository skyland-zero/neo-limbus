//! Generate `games/limbus/shared/mirror/recipes_data.lua` from `games/limbus/tables/ego_gift_recipes.tsv`.
//!
//! Usage:
//!   zig build gen-recipes-lua
//!   zig build gen-recipes-lua -- [--repo-root DIR]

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
                if (c < 0x20) try w.print("\\{d:0>3}", .{c}) else try w.writeByte(c);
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

fn asciiLowerDup(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    const out = try alloc.alloc(u8, s.len);
    for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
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
        }
    }

    const src_path = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables", "ego_gift_recipes.tsv" });
    const dst_path = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "shared", "mirror", "recipes_data.lua" });
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, src_path, alloc, .limited(4 << 20));
    const text = if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;
    try w.writeAll(
        \\-- shared/mirror/recipes_data.lua
        \\-- AUTO-GENERATED from games/limbus/tables/ego_gift_recipes.tsv by tools/gen_recipes_lua.zig.
        \\-- Canonical Mirror Dungeon E.G.O Gift fusion recipes (including multi-variant recipes).
        \\
        \\local util = require("shared.runtime.limbus_util")
        \\
        \\local M = {}
        \\
        \\local RECIPES = {
        \\
    );

    var gift_count: usize = 0;
    var variant_count: usize = 0;
    var lines = std.mem.splitAny(u8, text, "\r\n");
    var header = false;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (!header) {
            header = true;
            continue;
        }
        var cols = std.mem.splitScalar(u8, line, '\t');
        const id = std.mem.trim(u8, cols.next() orelse continue, " \t");
        const kw_raw = std.mem.trim(u8, cols.next() orelse "", " \t");
        const tier_s = std.mem.trim(u8, cols.next() orelse "0", " \t");
        const name_zh = std.mem.trim(u8, cols.next() orelse "", " \t");
        const expr = std.mem.trim(u8, cols.next() orelse "", " \t");
        if (id.len == 0 or expr.len == 0) continue;
        const kw = try asciiLowerDup(alloc, kw_raw);
        const tier_n: u32 = if (std.ascii.eqlIgnoreCase(tier_s, "EX")) 5 else (std.fmt.parseInt(u32, tier_s, 10) catch 0);

        try w.writeAll("    { resultId = ");
        try writeLuaStr(w, id);
        try w.writeAll(", keyword = ");
        try writeLuaStr(w, kw);
        try w.print(", tier = {d}, nameZh = ", .{tier_n});
        try writeLuaStr(w, name_zh);
        try w.writeAll(", recipes = { ");
        var v_it = std.mem.splitScalar(u8, expr, '|');
        var vi: usize = 0;
        while (v_it.next()) |variant| {
            if (variant.len == 0) continue;
            if (vi > 0) try w.writeAll(", ");
            try w.writeAll("{ ");
            var m_it = std.mem.splitScalar(u8, variant, '+');
            var mi: usize = 0;
            while (m_it.next()) |mat| {
                const tm = std.mem.trim(u8, mat, " \t");
                if (tm.len == 0) continue;
                if (mi > 0) try w.writeAll(", ");
                try writeLuaStr(w, tm);
                mi += 1;
            }
            try w.writeAll(" }");
            vi += 1;
            variant_count += 1;
        }
        try w.writeAll(" } },\n");
        gift_count += 1;
    }

    try w.writeAll(
        \\}
        \\M.RECIPES = RECIPES
        \\
        \\local BY_RESULT = {}
        \\local BY_KEYWORD = {}
        \\for _, rec in ipairs(RECIPES) do
        \\    BY_RESULT[rec.resultId] = rec
        \\    local list = BY_KEYWORD[rec.keyword]
        \\    if list == nil then
        \\        list = {}
        \\        BY_KEYWORD[rec.keyword] = list
        \\    end
        \\    list[#list + 1] = rec
        \\end
        \\for _, list in pairs(BY_KEYWORD) do
        \\    table.sort(list, function(a, b)
        \\        if a.tier ~= b.tier then return a.tier > b.tier end
        \\        return a.resultId < b.resultId
        \\    end)
        \\end
        \\
        \\function M.get_recipe(result_id)
        \\    if type(result_id) ~= "string" then return nil end
        \\    return BY_RESULT[result_id]
        \\end
        \\
        \\function M.get_recipes_for_keyword(keyword)
        \\    if type(keyword) ~= "string" then return {} end
        \\    return BY_KEYWORD[string.lower(keyword)] or {}
        \\end
        \\
        \\util.register("shared.mirror.recipes_data", M)
        \\return M
        \\
    );

    const body = aw.written();
    try writeFileAtomic(io, alloc, dst_path, body);
    std.debug.print(
        "[gen_recipes_lua] OK: fusion_gifts={d} variants={d} -> {s} ({d} bytes)\n",
        .{ gift_count, variant_count, dst_path, body.len },
    );
}
