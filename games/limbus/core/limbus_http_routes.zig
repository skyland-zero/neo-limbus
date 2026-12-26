//! Limbus Company HTTP route extension:
//!   GET  /api/teams
//!   PUT  /api/teams
//!   GET  /api/teams/presets
//!   POST /api/teams/code/inspect
//!   POST /api/teams/code/generate
//!   GET  /api/catalog/image?path=...

const std = @import("std");
const automation = @import("neo_automation");
const api = automation.api;
const http_ext = automation.http_extension;
const team_code = @import("team_code.zig");
const catalog_pack = @import("catalog_pack.zig");

const max_teams_bytes: usize = 1 << 20;
const max_table_bytes: usize = 2 << 20;
const max_image_bytes: usize = 4 << 20;
const default_teams_json = "{\"version\":1,\"teams\":[]}\n";

var g_game_dir_buf: [1024]u8 = undefined;
var g_game_dir_len: usize = 0;
var g_teams_mutex: std.Io.Mutex = .init;
var g_catalog_mutex: std.Io.Mutex = .init;
var g_catalog_pack: ?catalog_pack.LoadedPack = null;
var g_catalog_pack_loaded_dir_len: usize = 0;
var g_catalog_pack_loaded_dir_buf: [1024]u8 = undefined;

pub fn setGameDir(dir: []const u8) void {
    const n = @min(dir.len, g_game_dir_buf.len);
    @memcpy(g_game_dir_buf[0..n], dir[0..n]);
    g_game_dir_len = n;
}

fn gameDir() []const u8 {
    if (g_game_dir_len > 0) return g_game_dir_buf[0..g_game_dir_len];
    return "games/limbus";
}

fn validTeamsPayload(alloc: std.mem.Allocator, raw: []const u8) bool {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, raw, .{}) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const teams_val = parsed.value.object.get("teams") orelse return false;
    return teams_val == .array;
}

fn writeFileAtomic(io: std.Io, path: []const u8, body: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |parent| {
        cwd.createDirPath(io, parent) catch return error.PersistFailed;
    }
    const tmp_alloc = std.heap.smp_allocator;
    const tmp = try std.fmt.allocPrint(tmp_alloc, "{s}.tmp", .{path});
    defer tmp_alloc.free(tmp);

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

fn handleGetTeams(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    _ = req;
    const path = std.fs.path.join(ctx.alloc, &.{ gameDir(), "config", "teams.json" }) catch {
        res.fail(ctx.alloc, .internal_server_error, "路径构建失败");
        return;
    };
    defer ctx.alloc.free(path);

    g_teams_mutex.lockUncancelable(ctx.io);
    defer g_teams_mutex.unlock(ctx.io);

    const raw = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(max_teams_bytes)) catch |err| switch (err) {
        error.FileNotFound => {
            res.json(.ok, default_teams_json);
            return;
        },
        else => {
            res.fail(ctx.alloc, .internal_server_error, "读取编队配置失败");
            return;
        },
    };
    defer ctx.alloc.free(raw);

    if (!validTeamsPayload(ctx.alloc, raw)) {
        res.json(.ok, default_teams_json);
        return;
    }
    res.json(.ok, raw);
}

fn handlePutTeams(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const body = req.readBody(ctx.alloc) catch |err| switch (err) {
        error.PayloadTooLarge => {
            res.fail(ctx.alloc, .payload_too_large, "编队 JSON 超过 1 MB 上限");
            return;
        },
        else => {
            res.fail(ctx.alloc, .bad_request, "读取请求体失败");
            return;
        },
    };
    defer ctx.alloc.free(body);

    const trimmed = std.mem.trim(u8, body, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > max_teams_bytes) {
        res.fail(ctx.alloc, .bad_request, "请求体为空或过大");
        return;
    }
    if (!validTeamsPayload(ctx.alloc, trimmed)) {
        res.fail(ctx.alloc, .bad_request, "无效的编队配置 JSON（需要包含 teams 数组的对象）");
        return;
    }

    const path = std.fs.path.join(ctx.alloc, &.{ gameDir(), "config", "teams.json" }) catch {
        res.fail(ctx.alloc, .internal_server_error, "路径构建失败");
        return;
    };
    defer ctx.alloc.free(path);

    g_teams_mutex.lockUncancelable(ctx.io);
    defer g_teams_mutex.unlock(ctx.io);

    writeFileAtomic(ctx.io, path, trimmed) catch {
        res.fail(ctx.alloc, .internal_server_error, "保存编队配置失败");
        return;
    };
    res.json(.ok, "{\"ok\":true}\n");
}

fn readOptionalJsonField(ctx: *http_ext.RouteContext, rel: []const u8) ?[]u8 {
    const p = std.fs.path.join(ctx.alloc, &.{ gameDir(), "tables", rel }) catch return null;
    defer ctx.alloc.free(p);
    return std.Io.Dir.cwd().readFileAlloc(ctx.io, p, ctx.alloc, .limited(max_table_bytes)) catch null;
}

fn handleGetPresets(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    _ = req;
    const presets_raw = readOptionalJsonField(ctx, "team_presets.json") orelse {
        res.fail(ctx.alloc, .not_found, "未找到 team_presets.json");
        return;
    };
    defer ctx.alloc.free(presets_raw);

    const routes_raw = readOptionalJsonField(ctx, "mirror_routes.json");
    defer if (routes_raw) |r| ctx.alloc.free(r);

    const observe_raw = readOptionalJsonField(ctx, "observe_gifts.json");
    defer if (observe_raw) |o| ctx.alloc.free(o);

    const p_parsed = std.json.parseFromSlice(std.json.Value, ctx.alloc, presets_raw, .{}) catch {
        res.fail(ctx.alloc, .internal_server_error, "team_presets.json 格式损坏");
        return;
    };
    defer p_parsed.deinit();

    var aw = std.Io.Writer.Allocating.init(ctx.alloc);
    defer aw.deinit();
    const w = &aw.writer;
    w.writeAll("{\"version\":1,\"presets\":") catch {
        res.fail(ctx.alloc, .internal_server_error, "序列化失败");
        return;
    };
    if (p_parsed.value == .object) {
        if (p_parsed.value.object.get("presets")) |pv| {
            std.json.Stringify.value(pv, .{}, w) catch {
                res.fail(ctx.alloc, .internal_server_error, "序列化失败");
                return;
            };
        } else {
            w.writeAll("[]") catch return;
        }
    } else if (p_parsed.value == .array) {
        std.json.Stringify.value(p_parsed.value, .{}, w) catch {
            res.fail(ctx.alloc, .internal_server_error, "序列化失败");
            return;
        };
    } else {
        w.writeAll("[]") catch return;
    }

    w.writeAll(",\"routes\":") catch return;
    var wrote_routes = false;
    if (routes_raw) |rr| {
        if (std.json.parseFromSlice(std.json.Value, ctx.alloc, rr, .{})) |rp| {
            defer rp.deinit();
            if (rp.value == .object) {
                if (rp.value.object.get("routes")) |rv| {
                    std.json.Stringify.value(rv, .{}, w) catch return;
                    wrote_routes = true;
                }
            }
        } else |_| {}
    }
    if (!wrote_routes) w.writeAll("[]") catch return;

    w.writeAll(",\"observeGifts\":") catch return;
    var wrote_obs = false;
    if (observe_raw) |oraw| {
        if (std.json.parseFromSlice(std.json.Value, ctx.alloc, oraw, .{})) |op| {
            defer op.deinit();
            if (op.value == .object) {
                if (op.value.object.get("gifts")) |gv| {
                    std.json.Stringify.value(gv, .{}, w) catch return;
                    wrote_obs = true;
                }
            }
        } else |_| {}
    }
    if (!wrote_obs) w.writeAll("[]") catch return;

    w.writeAll("}\n") catch return;
    res.json(.ok, w.buffered());
}

fn handleInspectCode(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const body = req.readBody(ctx.alloc) catch {
        res.fail(ctx.alloc, .bad_request, "读取请求体失败");
        return;
    };
    defer ctx.alloc.free(body);

    const parsed = std.json.parseFromSlice(std.json.Value, ctx.alloc, body, .{}) catch {
        res.fail(ctx.alloc, .bad_request, "JSON 语法错误");
        return;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        res.fail(ctx.alloc, .bad_request, "请求体必须是 JSON 对象");
        return;
    }
    const code_val = parsed.value.object.get("code") orelse {
        res.fail(ctx.alloc, .bad_request, "缺少 code 字段");
        return;
    };
    if (code_val != .string) {
        res.fail(ctx.alloc, .bad_request, "code 必须是字符串");
        return;
    }

    const dec = team_code.decode(ctx.alloc, code_val.string) catch |err| {
        const msg = switch (err) {
            error.EmptyCode => "编队码为空",
            error.InvalidBase64 => "编队码 Base64 格式无效",
            error.InvalidGzip => "编队码 gzip 数据损坏",
            error.InvalidPayloadLength => "编队码内部载荷长度不是 70 字节",
            else => "编队码解析失败",
        };
        res.fail(ctx.alloc, .bad_request, msg);
        return;
    };

    var aw = std.Io.Writer.Allocating.init(ctx.alloc);
    defer aw.deinit();
    const w = &aw.writer;
    w.writeAll("{\"loadouts\":[") catch return;
    for (dec.loadouts, 0..) |s, idx| {
        if (idx > 0) w.writeAll(",") catch return;
        const id_val: u32 = if (s.identity_mod == 0) 0 else 10000 + @as(u32, s.sinner_id) * 100 + s.identity_mod;
        if (id_val == 0) {
            w.print("{{\"sinnerId\":{d},\"identityId\":\"\",\"order\":{d},\"egos\":[", .{ s.sinner_id, s.order }) catch return;
        } else {
            w.print("{{\"sinnerId\":{d},\"identityId\":\"{d}\",\"order\":{d},\"egos\":[", .{ s.sinner_id, id_val, s.order }) catch return;
        }
        for (s.ego_mods, 0..) |em, eidx| {
            if (eidx > 0) w.writeAll(",") catch return;
            if (em == 0) {
                w.writeAll("\"\"") catch return;
            } else {
                const ego_val: u32 = 20000 + @as(u32, s.sinner_id) * 100 + em;
                w.print("\"{d}\"", .{ego_val}) catch return;
            }
        }
        w.writeAll("]}") catch return;
    }
    w.print("],\"deployedCount\":{d},\"warnings\":[", .{dec.deployed_count}) catch return;
    var first_warn = true;
    if (dec.has_duplicate_order) {
        w.writeAll("\"出战顺位存在重复\"") catch return;
        first_warn = false;
    }
    if (dec.has_order_gap) {
        if (!first_warn) w.writeAll(",") catch return;
        w.writeAll("\"出战顺位不连续\"") catch return;
        first_warn = false;
    }
    if (dec.header_bit != 0) {
        if (!first_warn) w.writeAll(",") catch return;
        w.writeAll("\"非标准头部标志位\"") catch return;
    }
    w.writeAll("]}\n") catch return;
    res.json(.ok, w.buffered());
}

fn handleGenerateCode(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const body = req.readBody(ctx.alloc) catch {
        res.fail(ctx.alloc, .bad_request, "读取请求体失败");
        return;
    };
    defer ctx.alloc.free(body);

    const parsed = std.json.parseFromSlice(std.json.Value, ctx.alloc, body, .{}) catch {
        res.fail(ctx.alloc, .bad_request, "JSON 语法错误");
        return;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        res.fail(ctx.alloc, .bad_request, "请求体必须是 JSON 对象");
        return;
    }
    const arr_val = parsed.value.object.get("loadouts") orelse {
        res.fail(ctx.alloc, .bad_request, "缺少 loadouts 数组");
        return;
    };
    if (arr_val != .array or arr_val.array.items.len != team_code.sinner_count) {
        res.fail(ctx.alloc, .bad_request, "loadouts 必须是长度为 12 的数组");
        return;
    }

    var loadouts: [team_code.sinner_count]team_code.SinnerLoadout = undefined;
    var seen: [team_code.sinner_count]bool = @splat(false);

    for (arr_val.array.items) |item| {
        if (item != .object) {
            res.fail(ctx.alloc, .bad_request, "loadouts 元素必须是对象");
            return;
        }
        const o = item.object;
        const sid_val = o.get("sinnerId") orelse {
            res.fail(ctx.alloc, .bad_request, "缺少 sinnerId");
            return;
        };
        if (sid_val != .integer or sid_val.integer < 1 or sid_val.integer > team_code.sinner_count) {
            res.fail(ctx.alloc, .bad_request, "sinnerId 必须是 1..12 的整数");
            return;
        }
        const sid: u8 = @intCast(sid_val.integer);
        if (seen[sid - 1]) {
            res.fail(ctx.alloc, .bad_request, "sinnerId 重复");
            return;
        }
        seen[sid - 1] = true;

        const order_val = o.get("order") orelse {
            res.fail(ctx.alloc, .bad_request, "缺少 order");
            return;
        };
        if (order_val != .integer or order_val.integer < 0 or order_val.integer > team_code.sinner_count) {
            res.fail(ctx.alloc, .bad_request, "order 必须是 0..12 的整数");
            return;
        }

        const id_str = if (o.get("identityId")) |iv| (if (iv == .string) iv.string else "") else "";
        const id_mod = team_code.idModFromString(sid, id_str, false) catch {
            res.fail(ctx.alloc, .bad_request, "identityId 超出编队码可表示范围");
            return;
        };

        var ego_mods: [team_code.ego_slots]u8 = @splat(0);
        if (o.get("egos")) |ev| {
            if (ev != .array or ev.array.items.len != team_code.ego_slots) {
                res.fail(ctx.alloc, .bad_request, "egos 必须是长度为 5 的数组");
                return;
            }
            for (ev.array.items, 0..) |eitem, eidx| {
                if (eitem != .string) {
                    res.fail(ctx.alloc, .bad_request, "egos 元素必须是字符串");
                    return;
                }
                ego_mods[eidx] = team_code.idModFromString(sid, eitem.string, true) catch {
                    res.fail(ctx.alloc, .bad_request, "E.G.O ID 超出编队码可表示范围");
                    return;
                };
            }
        }

        loadouts[sid - 1] = .{
            .sinner_id = sid,
            .identity_mod = id_mod,
            .order = @intCast(order_val.integer),
            .ego_mods = ego_mods,
        };
    }

    const code = team_code.encode(ctx.alloc, &loadouts) catch {
        res.fail(ctx.alloc, .internal_server_error, "生成编队码失败");
        return;
    };
    defer ctx.alloc.free(code);

    var aw = std.Io.Writer.Allocating.init(ctx.alloc);
    defer aw.deinit();
    const w = &aw.writer;
    w.writeAll("{\"code\":\"") catch return;
    api.writeJsonStringContent(w, code) catch return;
    w.writeAll("\"}\n") catch return;
    res.json(.ok, w.buffered());
}

fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

fn urlDecodeAlloc(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '%' and i + 2 < raw.len) {
            if (hexDigit(raw[i + 1])) |hi| {
                if (hexDigit(raw[i + 2])) |lo| {
                    try out.append(alloc, (hi << 4) | lo);
                    i += 2;
                    continue;
                }
            }
        }
        try out.append(alloc, raw[i]);
    }
    return out.toOwnedSlice(alloc);
}

fn isSafeCatalogRelPath(rel: []const u8) bool {
    if (rel.len == 0 or rel.len > 256) return false;
    if (rel[0] == '/' or rel[0] == '\\') return false;
    if (!(std.mem.endsWith(u8, rel, ".webp") or std.mem.endsWith(u8, rel, ".png"))) return false;
    for (rel) |ch| {
        if (ch == 0 or ch == '\\' or ch == ':') return false;
    }
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

fn reloadCatalogPackLocked(io: std.Io, dir: []const u8) void {
    const pack_alloc = std.heap.smp_allocator;
    if (g_catalog_pack) |*old| {
        old.deinit(pack_alloc);
        g_catalog_pack = null;
    }
    const pack_path = std.fs.path.join(pack_alloc, &.{ dir, "assets", catalog_pack.default_filename }) catch return;
    defer pack_alloc.free(pack_path);
    g_catalog_pack = catalog_pack.LoadedPack.openFile(pack_alloc, io, pack_path) catch null;
    const n = @min(dir.len, g_catalog_pack_loaded_dir_buf.len);
    @memcpy(g_catalog_pack_loaded_dir_buf[0..n], dir[0..n]);
    g_catalog_pack_loaded_dir_len = n;
}

fn tryServeFromCatalogPack(
    ctx: *http_ext.RouteContext,
    req: *const http_ext.Request,
    res: *http_ext.ResponseWriter,
    rel: []const u8,
) bool {
    const dir = gameDir();
    g_catalog_mutex.lockUncancelable(ctx.io);
    defer g_catalog_mutex.unlock(ctx.io);

    const loaded_dir = g_catalog_pack_loaded_dir_buf[0..g_catalog_pack_loaded_dir_len];
    if (g_catalog_pack == null or !std.mem.eql(u8, loaded_dir, dir)) {
        reloadCatalogPackLocked(ctx.io, dir);
    }

    var attempt: usize = 0;
    while (attempt < 2) : (attempt += 1) {
        const pack = &(g_catalog_pack orelse return false);
        const entry = pack.find(rel) orelse return false;
        const etag = pack.etag();
        if (req.header("if-none-match")) |inm| {
            if (std.mem.eql(u8, std.mem.trim(u8, inm, " \t"), etag)) {
                res.notModified(etag);
                return true;
            }
        }
        const bytes = pack.readEntryOwned(ctx.alloc, ctx.io, entry) catch |err| switch (err) {
            error.PackModified => {
                reloadCatalogPackLocked(ctx.io, dir);
                continue;
            },
            else => return false,
        };
        defer ctx.alloc.free(bytes);
        res.binaryCached(bytes, entry.kind.contentType(), etag);
        return true;
    }
    return false;
}

fn handleCatalogImage(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const raw_param = req.queryParam("path") orelse {
        res.fail(ctx.alloc, .bad_request, "缺少 path 参数");
        return;
    };
    const rel = urlDecodeAlloc(ctx.alloc, raw_param) catch {
        res.fail(ctx.alloc, .internal_server_error, "路径解码失败");
        return;
    };
    defer ctx.alloc.free(rel);

    if (!isSafeCatalogRelPath(rel)) {
        res.fail(ctx.alloc, .bad_request, "非法图鉴资源路径");
        return;
    }

    if (tryServeFromCatalogPack(ctx, req, res, rel)) return;

    const full_path = std.fs.path.join(ctx.alloc, &.{ gameDir(), "assets", "catalog", rel }) catch {
        res.fail(ctx.alloc, .internal_server_error, "路径构建失败");
        return;
    };
    defer ctx.alloc.free(full_path);

    const bytes = std.Io.Dir.cwd().readFileAlloc(ctx.io, full_path, ctx.alloc, .limited(max_image_bytes)) catch |err| switch (err) {
        error.FileNotFound => {
            res.fail(ctx.alloc, .not_found, "图鉴资源不存在");
            return;
        },
        else => {
            res.fail(ctx.alloc, .internal_server_error, "读取图鉴资源失败");
            return;
        },
    };
    defer ctx.alloc.free(bytes);

    const ct: []const u8 = if (std.mem.endsWith(u8, rel, ".png")) "image/png" else "image/webp";
    res.binary(bytes, ct);
}

pub const routes = [_]http_ext.Route{
    .{ .method = .GET, .path = "/api/teams", .handler = handleGetTeams },
    .{ .method = .PUT, .path = "/api/teams", .handler = handlePutTeams },
    .{ .method = .GET, .path = "/api/teams/presets", .handler = handleGetPresets },
    .{ .method = .POST, .path = "/api/teams/code/inspect", .handler = handleInspectCode },
    .{ .method = .POST, .path = "/api/teams/code/generate", .handler = handleGenerateCode },
    .{ .method = .GET, .path = "/api/catalog/image", .handler = handleCatalogImage },
};

pub const extension = http_ext.Extension{ .routes = &routes };
