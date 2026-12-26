//! Generate `games/limbus/shared/mirror/routes_data.lua` from `games/limbus/tables/mirror_routes.json`.
//!
//! Usage:
//!   zig build gen-routes-lua
//!   zig build gen-routes-lua -- [--repo-root DIR]

const std = @import("std");

const Writer = *std.Io.Writer;

const LUA_KEYWORDS = [_][]const u8{
    "and",   "break", "do",   "else",     "elseif", "end",
    "false", "for",   "function", "goto", "if",     "in",
    "local", "nil",   "not",  "or",       "repeat", "return",
    "then",  "true",  "until", "while",
};

fn isLuaIdentifier(s: []const u8) bool {
    if (s.len == 0) return false;
    const c0 = s[0];
    if (!((c0 >= 'a' and c0 <= 'z') or (c0 >= 'A' and c0 <= 'Z') or c0 == '_')) return false;
    for (s[1..]) |c| {
        if (!((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_')) {
            return false;
        }
    }
    for (LUA_KEYWORDS) |kw| {
        if (std.mem.eql(u8, s, kw)) return false;
    }
    return true;
}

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

fn writeSpaces(w: Writer, count: usize) !void {
    var i: usize = 0;
    while (i < count) : (i += 1) try w.writeAll("    ");
}

fn isCompactScalar(v: std.json.Value) bool {
    return switch (v) {
        .integer, .float, .bool, .string, .number_string => true,
        else => false,
    };
}

fn writeLuaVal(w: Writer, v: std.json.Value, indent: usize) !void {
    switch (v) {
        .null => try w.writeAll("nil"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .integer => |n| try w.print("{d}", .{n}),
        .float => |f| try w.print("{d}", .{f}),
        .number_string => |s| try w.writeAll(s),
        .string => |s| try writeLuaStr(w, s),
        .array => |arr| {
            if (arr.items.len == 0) {
                try w.writeAll("{}");
                return;
            }
            var compact = arr.items.len <= 10;
            if (compact) {
                for (arr.items) |item| {
                    if (!isCompactScalar(item)) {
                        compact = false;
                        break;
                    }
                }
            }
            if (compact) {
                try w.writeAll("{ ");
                for (arr.items, 0..) |item, i| {
                    if (i > 0) try w.writeAll(", ");
                    try writeLuaVal(w, item, 0);
                }
                try w.writeAll(" }");
            } else {
                try w.writeAll("{\n");
                for (arr.items) |item| {
                    try writeSpaces(w, indent + 1);
                    try writeLuaVal(w, item, indent + 1);
                    try w.writeAll(",\n");
                }
                try writeSpaces(w, indent);
                try w.writeByte('}');
            }
        },
        .object => |obj| {
            if (obj.count() == 0) {
                try w.writeAll("{}");
                return;
            }
            try w.writeAll("{\n");
            var it = obj.iterator();
            while (it.next()) |entry| {
                const k = entry.key_ptr.*;
                try writeSpaces(w, indent + 1);
                if (isLuaIdentifier(k)) {
                    try w.writeAll(k);
                } else {
                    try w.writeByte('[');
                    try writeLuaStr(w, k);
                    try w.writeByte(']');
                }
                try w.writeAll(" = ");
                try writeLuaVal(w, entry.value_ptr.*, indent + 1);
                try w.writeAll(",\n");
            }
            try writeSpaces(w, indent);
            try w.writeByte('}');
        },
    }
}

fn writeField(w: Writer, obj: std.json.ObjectMap, key: []const u8, empty_fallback: []const u8, indent: usize) !void {
    try writeSpaces(w, indent);
    try w.writeAll(key);
    try w.writeAll(" = ");
    if (obj.get(key)) |val| {
        try writeLuaVal(w, val, indent);
    } else {
        try w.writeAll(empty_fallback);
    }
    try w.writeAll(",\n");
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
            std.debug.print("Usage: gen-routes-lua [--repo-root DIR]\n", .{});
            return;
        }
    }

    const src_path = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables", "mirror_routes.json" });
    const dst_path = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "shared", "mirror", "routes_data.lua" });

    const raw = try readFileUtf8(alloc, io, src_path);
    const text = if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    if (parsed.value != .object) return error.InvalidRoutesJson;
    const routes_val = parsed.value.object.get("routes") orelse return error.MissingRoutes;
    if (routes_val != .array) return error.InvalidRoutesJson;

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;

    try w.writeAll(
        \\-- shared/mirror/routes_data.lua
        \\-- AUTO-GENERATED from games/limbus/tables/mirror_routes.json by tools/gen_routes_lua.zig.
        \\-- Flat read-only route definitions so all 14 mirror routes work inside bundled Lua tasks.
        \\
        \\local util = require("shared.runtime.limbus_util")
        \\
        \\local M = {}
        \\
        \\local ROUTES = {
        \\
    );

    var route_count: usize = 0;
    for (routes_val.array.items) |item| {
        if (item != .object) return error.InvalidRouteEntry;
        const r = item.object;
        const rid_val = r.get("routeId") orelse return error.MissingRouteId;
        if (rid_val != .string) return error.InvalidRouteId;
        const rid = rid_val.string;

        try writeSpaces(w, 1);
        if (isLuaIdentifier(rid)) {
            try w.writeAll(rid);
        } else {
            try w.writeByte('[');
            try writeLuaStr(w, rid);
            try w.writeByte(']');
        }
        try w.writeAll(" = {\n");
        try writeField(w, r, "routeId", "nil", 2);
        try writeField(w, r, "floorCounts", "{}", 2);
        try writeField(w, r, "floorThemePacks", "{}", 2);
        try writeField(w, r, "targetGifts", "{}", 2);
        try writeField(w, r, "fusionRecipes", "{}", 2);
        try writeField(w, r, "skillReplacement", "{}", 2);
        try writeField(w, r, "shopDefaults", "{}", 2);
        try writeSpaces(w, 1);
        try w.writeAll("},\n");
        route_count += 1;
    }

    try w.writeAll(
        \\}
        \\M.ROUTES = ROUTES
        \\
        \\function M.get_route(route_id)
        \\    if type(route_id) ~= "string" or route_id == "" then return nil end
        \\    return ROUTES[route_id]
        \\end
        \\
        \\function M.get_floor_packs(route_id, floor)
        \\    local r = M.get_route(route_id)
        \\    if not r or type(r.floorThemePacks) ~= "table" then return {} end
        \\    local fl = tonumber(floor) or 1
        \\    if fl < 1 then fl = 1 end
        \\    local out = {}
        \\    local seen = {}
        \\    for _, seg in ipairs(r.floorThemePacks) do
        \\        local s = tonumber(seg.startFloor) or 1
        \\        local e = tonumber(seg.endFloor) or 99
        \\        if fl >= s and fl <= e and type(seg.packs) == "table" then
        \\            for _, p in ipairs(seg.packs) do
        \\                if type(p) == "string" and p ~= "" and not seen[p] then
        \\                    seen[p] = true
        \\                    out[#out + 1] = p
        \\                end
        \\            end
        \\        end
        \\    end
        \\    return out
        \\end
        \\
        \\function M.get_protected_gifts(route_id, floor)
        \\    local r = M.get_route(route_id)
        \\    if not r or type(r.targetGifts) ~= "table" then return {} end
        \\    local fl = tonumber(floor) or 1
        \\    if fl < 1 then fl = 1 end
        \\    local out = {}
        \\    for _, g in ipairs(r.targetGifts) do
        \\        local s = tonumber(g.startFloor) or 1
        \\        local e = tonumber(g.endFloor) or 99
        \\        if g.protected == true and fl >= s and fl <= e then
        \\            out[#out + 1] = g
        \\        end
        \\    end
        \\    return out
        \\end
        \\
        \\function M.get_target_gifts(route_id, floor)
        \\    local r = M.get_route(route_id)
        \\    if not r or type(r.targetGifts) ~= "table" then return {} end
        \\    local fl = tonumber(floor) or 1
        \\    if fl < 1 then fl = 1 end
        \\    local out = {}
        \\    for _, g in ipairs(r.targetGifts) do
        \\        local s = tonumber(g.startFloor) or 1
        \\        local e = tonumber(g.endFloor) or 99
        \\        if fl >= s and fl <= e then
        \\            out[#out + 1] = g
        \\        end
        \\    end
        \\    table.sort(out, function(a, b)
        \\        return (tonumber(a.priority) or 999) < (tonumber(b.priority) or 999)
        \\    end)
        \\    return out
        \\end
        \\
        \\function M.get_active_fusion_recipes(route_id, floor)
        \\    local r = M.get_route(route_id)
        \\    if not r or type(r.fusionRecipes) ~= "table" then return {} end
        \\    local fl = tonumber(floor) or 1
        \\    if fl < 1 then fl = 1 end
        \\    local out = {}
        \\    for _, rec in ipairs(r.fusionRecipes) do
        \\        local s = tonumber(rec.startFloor) or 1
        \\        local e = tonumber(rec.endFloor) or 99
        \\        if fl >= s and fl <= e then
        \\            out[#out + 1] = rec
        \\        end
        \\    end
        \\    return out
        \\end
        \\
        \\util.register("shared.mirror.routes_data", M)
        \\return M
        \\
    );

    const out_bytes = aw.written();
    try writeFileAtomic(io, alloc, dst_path, out_bytes);
    std.debug.print(
        "[gen_routes_lua] OK: {d} routes -> {s} ({d} bytes)\n",
        .{ route_count, dst_path, out_bytes.len },
    );
}
