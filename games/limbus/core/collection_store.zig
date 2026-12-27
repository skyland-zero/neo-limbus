const std = @import("std");

pub const max_collection_bytes: usize = 512 * 1024;
pub const default_collection_json =
    "{\"version\":1,\"updatedAtMs\":0,\"identities\":[],\"egos\":[]}\n";

pub const MergeOutcome = struct {
    json: []u8,
    identities: usize,
    egos: usize,
    added_identities: usize,
    added_egos: usize,
};

fn isDigitId(s: []const u8) bool {
    if (s.len == 0 or s.len > 16) return false;
    for (s) |c| if (c < '0' or c > '9') return false;
    return true;
}

fn validIdArray(v: std.json.Value) bool {
    if (v != .array) return false;
    for (v.array.items) |it| {
        if (it != .string) return false;
        if (!isDigitId(it.string)) return false;
    }
    return true;
}

pub fn validPayload(alloc: std.mem.Allocator, raw: []const u8) bool {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const obj = parsed.value.object;
    const ids = obj.get("identities") orelse return false;
    const egos = obj.get("egos") orelse return false;
    if (!validIdArray(ids) or !validIdArray(egos)) return false;
    if (obj.get("version")) |vv| {
        if (vv != .integer or vv.integer < 1) return false;
    }
    if (obj.get("updatedAtMs")) |vv| {
        switch (vv) {
            .integer => {},
            .float => {},
            else => return false,
        }
    }
    return true;
}

fn writeJsonString(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (c < 0x20) try w.print("\\u00{x:0>2}", .{c}) else try w.writeByte(c);
            },
        }
    }
    try w.writeByte('"');
}

fn containsId(items: []const []const u8, id: []const u8) bool {
    for (items) |it| if (std.mem.eql(u8, it, id)) return true;
    return false;
}

fn addUnique(alloc: std.mem.Allocator, list: *std.ArrayList([]const u8), id: []const u8, added: ?*usize) !void {
    if (!isDigitId(id)) return;
    if (containsId(list.items, id)) return;
    const dup = try alloc.dupe(u8, id);
    try list.append(alloc, dup);
    if (added) |a| a.* += 1;
}

fn collectFromJson(alloc: std.mem.Allocator, v: std.json.Value, list: *std.ArrayList([]const u8), added: ?*usize) !void {
    if (v != .array) return;
    for (v.array.items) |it| {
        if (it != .string) continue;
        try addUnique(alloc, list, it.string, added);
    }
}

fn lessThanId(_: void, a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return a.len < b.len;
    return std.mem.order(u8, a, b) == .lt;
}

fn writeIdArray(w: anytype, items: []const []const u8) !void {
    try w.writeByte('[');
    for (items, 0..) |id, i| {
        if (i > 0) try w.writeByte(',');
        try writeJsonString(w, id);
    }
    try w.writeByte(']');
}

pub fn mergeFromArrays(
    alloc: std.mem.Allocator,
    existing_raw: ?[]const u8,
    incoming_ids: []const []const u8,
    incoming_egos: []const []const u8,
    replace: bool,
    now_ms: i64,
) !MergeOutcome {
    var ids: std.ArrayList([]const u8) = .empty;
    defer {
        for (ids.items) |s| alloc.free(s);
        ids.deinit(alloc);
    }
    var egos: std.ArrayList([]const u8) = .empty;
    defer {
        for (egos.items) |s| alloc.free(s);
        egos.deinit(alloc);
    }

    if (!replace) {
        if (existing_raw) |old_raw| {
            if (std.json.parseFromSlice(std.json.Value, alloc, old_raw, .{})) |old| {
                defer old.deinit();
                if (old.value == .object) {
                    if (old.value.object.get("identities")) |v| try collectFromJson(alloc, v, &ids, null);
                    if (old.value.object.get("egos")) |v| try collectFromJson(alloc, v, &egos, null);
                }
            } else |_| {}
        }
    }

    var added_ids: usize = 0;
    var added_egos: usize = 0;
    for (incoming_ids) |id| try addUnique(alloc, &ids, id, &added_ids);
    for (incoming_egos) |id| try addUnique(alloc, &egos, id, &added_egos);

    std.mem.sort([]const u8, ids.items, {}, lessThanId);
    std.mem.sort([]const u8, egos.items, {}, lessThanId);

    var aw = std.Io.Writer.Allocating.init(alloc);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeAll("{\"version\":1,\"updatedAtMs\":");
    try w.print("{d}", .{now_ms});
    try w.writeAll(",\"identities\":");
    try writeIdArray(w, ids.items);
    try w.writeAll(",\"egos\":");
    try writeIdArray(w, egos.items);
    try w.writeAll("}\n");
    return .{
        .json = try aw.toOwnedSlice(),
        .identities = ids.items.len,
        .egos = egos.items.len,
        .added_identities = added_ids,
        .added_egos = added_egos,
    };
}

/// Merge `incoming_raw` (a collection JSON object) into `existing_raw`.
pub fn mergePayload(
    alloc: std.mem.Allocator,
    existing_raw: ?[]const u8,
    incoming_raw: []const u8,
    replace: bool,
    now_ms: i64,
) !MergeOutcome {
    const incoming = try std.json.parseFromSlice(std.json.Value, alloc, incoming_raw, .{});
    defer incoming.deinit();
    if (incoming.value != .object) return error.InvalidPayload;
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(alloc);
    var egos: std.ArrayList([]const u8) = .empty;
    defer egos.deinit(alloc);
    if (incoming.value.object.get("identities")) |v| {
        if (v != .array) return error.InvalidPayload;
        for (v.array.items) |it| {
            if (it != .string) return error.InvalidPayload;
            try ids.append(alloc, it.string);
        }
    }
    if (incoming.value.object.get("egos")) |v| {
        if (v != .array) return error.InvalidPayload;
        for (v.array.items) |it| {
            if (it != .string) return error.InvalidPayload;
            try egos.append(alloc, it.string);
        }
    }
    return mergeFromArrays(alloc, existing_raw, ids.items, egos.items, replace, now_ms);
}

test "mergeFromArrays unions existing and incoming ids" {
    const alloc = std.testing.allocator;
    const old = "{\"version\":1,\"updatedAtMs\":10,\"identities\":[\"10101\",\"10102\"],\"egos\":[\"20101\"]}";
    const out = try mergeFromArrays(alloc, old, &.{ "10102", "10103" }, &.{ "20201" }, false, 99);
    defer alloc.free(out.json);
    try std.testing.expectEqual(@as(usize, 3), out.identities);
    try std.testing.expectEqual(@as(usize, 2), out.egos);
    try std.testing.expectEqual(@as(usize, 1), out.added_identities);
    try std.testing.expectEqual(@as(usize, 1), out.added_egos);
    try std.testing.expect(std.mem.indexOf(u8, out.json, "\"updatedAtMs\":99") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.json, "\"10101\",\"10102\",\"10103\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.json, "\"20101\",\"20201\"") != null);
}

test "mergeFromArrays replace drops old ids and filters non-numeric" {
    const alloc = std.testing.allocator;
    const old = "{\"identities\":[\"10101\"],\"egos\":[\"20101\"]}";
    const out = try mergeFromArrays(alloc, old, &.{ "10102", "bad" }, &.{}, true, 5);
    defer alloc.free(out.json);
    try std.testing.expectEqual(@as(usize, 1), out.identities);
    try std.testing.expectEqual(@as(usize, 0), out.egos);
    try std.testing.expectEqual(@as(usize, 1), out.added_identities);
    try std.testing.expect(std.mem.indexOf(u8, out.json, "10101") == null);
    try std.testing.expect(validPayload(alloc, out.json));
    try std.testing.expect(!validPayload(alloc, "{\"identities\":[1],\"egos\":[]}"));
    try std.testing.expect(validPayload(alloc, default_collection_json));
}

pub fn writeFileAtomic(io: std.Io, path: []const u8, body: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |parent| cwd.createDirPath(io, parent) catch return error.PersistFailed;

    const tmp = try std.fmt.allocPrint(std.heap.smp_allocator, "{s}.tmp", .{path});
    defer std.heap.smp_allocator.free(tmp);

    var file = cwd.createFile(io, tmp, .{ .truncate = true }) catch return error.PersistFailed;
    var ok = true;
    file.writeStreamingAll(io, body) catch {
        ok = false;
    };
    if (ok and (body.len == 0 or body[body.len - 1] != '\n')) {
        file.writeStreamingAll(io, "\n") catch {
            ok = false;
        };
    }
    file.close(io);
    if (!ok) {
        cwd.deleteFile(io, tmp) catch {};
        return error.PersistFailed;
    }
    cwd.rename(tmp, cwd, path, io) catch {
        cwd.deleteFile(io, tmp) catch {};
        return error.PersistFailed;
    };
}
