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
const collection_store = @import("collection_store.zig");

const max_teams_bytes: usize = 1 << 20;
const max_table_bytes: usize = 2 << 20;
const max_image_bytes: usize = 8 << 20;
const max_prefs_bytes: usize = 256 << 10;
const default_teams_json = "{\"version\":1,\"teams\":[]}\n";
const default_ui_prefs_json = "{}\n";
const showcase_cdn_base = "https://limbus-assets.eldritchtools.com/assets";

var g_game_dir_buf: [1024]u8 = undefined;
var g_game_dir_len: usize = 0;
var g_teams_mutex: std.Io.Mutex = .init;
var g_prefs_mutex: std.Io.Mutex = .init;
var g_showcase_mutex: std.Io.Mutex = .init;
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

// ---------------------------------------------------------------- Showcase Art Cache & UI Prefs

fn isDigitsRange(s: []const u8, min_len: usize, max_len: usize) bool {
    if (s.len < min_len or s.len > max_len) return false;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return false;
    }
    return true;
}

fn isSafeCustomFilename(name: []const u8) bool {
    if (name.len == 0 or name.len > 128) return false;
    const ok_ext = std.mem.endsWith(u8, name, ".webp") or
        std.mem.endsWith(u8, name, ".png") or
        std.mem.endsWith(u8, name, ".jpg") or
        std.mem.endsWith(u8, name, ".jpeg");
    if (!ok_ext) return false;
    for (name) |ch| {
        const ok = (ch >= 'a' and ch <= 'z') or
            (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or
            ch == '.' or ch == '_' or ch == '-';
        if (!ok) return false;
    }
    if (std.mem.indexOf(u8, name, "..") != null) return false;
    return true;
}

fn detectImageContentType(data: []const u8) ?[]const u8 {
    if (data.len >= 12 and std.mem.eql(u8, data[0..4], "RIFF") and std.mem.eql(u8, data[8..12], "WEBP")) {
        return "image/webp";
    }
    if (data.len >= 8 and std.mem.eql(u8, data[0..8], "\x89PNG\r\n\x1a\n")) {
        return "image/png";
    }
    if (data.len >= 3 and data[0] == 0xFF and data[1] == 0xD8 and data[2] == 0xFF) {
        return "image/jpeg";
    }
    return null;
}

fn showcaseCacheDir(alloc: std.mem.Allocator) ![]u8 {
    return std.fs.path.join(alloc, &.{ gameDir(), "config", "showcase_cache" });
}

fn showcaseCustomDir(alloc: std.mem.Allocator) ![]u8 {
    return std.fs.path.join(alloc, &.{ gameDir(), "config", "showcase_cache", "custom" });
}

fn computeFileEtag(buf: *[24]u8, bytes: []const u8) []const u8 {
    const h = std.hash.Wyhash.hash(0x51a9_c3b7, bytes);
    return std.fmt.bufPrint(buf, "\"{x:0>16}\"", .{h}) catch "\"showcase\"";
}

fn tryServeCachedFile(
    ctx: *http_ext.RouteContext,
    req: *const http_ext.Request,
    res: *http_ext.ResponseWriter,
    path: []const u8,
) bool {
    const bytes = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(max_image_bytes)) catch return false;
    defer ctx.alloc.free(bytes);
    const ct = detectImageContentType(bytes) orelse return false;
    var etag_buf: [24]u8 = undefined;
    const etag = computeFileEtag(&etag_buf, bytes);
    if (req.header("if-none-match")) |inm| {
        if (std.mem.eql(u8, std.mem.trim(u8, inm, " \t"), etag)) {
            res.notModified(etag);
            return true;
        }
    }
    res.binaryCached(bytes, ct, etag);
    return true;
}

const FetchRemoteResult = enum { ok, not_found, failed };

fn fetchRemoteWebp(alloc: std.mem.Allocator, io: std.Io, url: []const u8, dest: []const u8) FetchRemoteResult {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(dest)) |parent| {
        cwd.createDirPath(io, parent) catch return .failed;
    }
    const tmp = std.fmt.allocPrint(alloc, "{s}.tmp", .{dest}) catch return .failed;
    defer alloc.free(tmp);

    const run = std.process.run(alloc, io, .{
        .argv = &.{ "curl.exe", "-sS", "-L", "--max-time", "15", "-o", tmp, "-w", "%{http_code}", url },
        .stdout_limit = .limited(4096),
        .stderr_limit = .limited(16 << 10),
    }) catch {
        cwd.deleteFile(io, tmp) catch {};
        return .failed;
    };
    defer alloc.free(run.stdout);
    defer alloc.free(run.stderr);

    const code_str = std.mem.trim(u8, run.stdout, " \t\r\n");
    switch (run.term) {
        .exited => |code| if (code != 0) {
            cwd.deleteFile(io, tmp) catch {};
            return .failed;
        },
        else => {
            cwd.deleteFile(io, tmp) catch {};
            return .failed;
        },
    }
    if (std.mem.eql(u8, code_str, "404")) {
        cwd.deleteFile(io, tmp) catch {};
        return .not_found;
    }
    if (!std.mem.eql(u8, code_str, "200")) {
        cwd.deleteFile(io, tmp) catch {};
        return .failed;
    }

    const bytes = cwd.readFileAlloc(io, tmp, alloc, .limited(max_image_bytes)) catch {
        cwd.deleteFile(io, tmp) catch {};
        return .failed;
    };
    defer alloc.free(bytes);
    if (detectImageContentType(bytes) == null) {
        cwd.deleteFile(io, tmp) catch {};
        return .failed;
    }
    cwd.rename(tmp, cwd, dest, io) catch {
        cwd.deleteFile(io, tmp) catch {};
        return .failed;
    };
    return .ok;
}

fn fileExistsAt(io: std.Io, path: []const u8) bool {
    const f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    f.close(io);
    return true;
}

fn handleCatalogShowcase(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const kind = req.queryParam("kind") orelse "identity";

    if (std.mem.eql(u8, kind, "custom")) {
        const raw_name = req.queryParam("name") orelse {
            res.fail(ctx.alloc, .bad_request, "缺少 name 参数");
            return;
        };
        const name = urlDecodeAlloc(ctx.alloc, raw_name) catch {
            res.fail(ctx.alloc, .bad_request, "name 解码失败");
            return;
        };
        defer ctx.alloc.free(name);
        if (!isSafeCustomFilename(name)) {
            res.fail(ctx.alloc, .bad_request, "非法自定义图片文件名");
            return;
        }
        const cdir = showcaseCustomDir(ctx.alloc) catch {
            res.fail(ctx.alloc, .internal_server_error, "路径构建失败");
            return;
        };
        defer ctx.alloc.free(cdir);
        const path = std.fs.path.join(ctx.alloc, &.{ cdir, name }) catch {
            res.fail(ctx.alloc, .internal_server_error, "路径构建失败");
            return;
        };
        defer ctx.alloc.free(path);
        if (!tryServeCachedFile(ctx, req, res, path)) {
            res.fail(ctx.alloc, .not_found, "自定义皮肤图片不存在");
        }
        return;
    }

    const is_ego = std.mem.eql(u8, kind, "ego");
    if (!is_ego and !std.mem.eql(u8, kind, "identity")) {
        res.fail(ctx.alloc, .bad_request, "无效的 kind 参数");
        return;
    }
    const id = req.queryParam("id") orelse {
        res.fail(ctx.alloc, .bad_request, "缺少 id 参数");
        return;
    };
    if (!isDigitsRange(id, 4, 6)) {
        res.fail(ctx.alloc, .bad_request, "无效的 id 参数");
        return;
    }
    const variant_raw = req.queryParam("variant") orelse (if (is_ego) "cg" else "normal");
    const variant: []const u8 = if (is_ego)
        "cg"
    else if (std.mem.eql(u8, variant_raw, "gacksung"))
        "gacksung"
    else if (std.mem.eql(u8, variant_raw, "normal"))
        "normal"
    else {
        res.fail(ctx.alloc, .bad_request, "无效的 variant 参数");
        return;
    };

    const cache_dir = showcaseCacheDir(ctx.alloc) catch {
        res.fail(ctx.alloc, .internal_server_error, "路径构建失败");
        return;
    };
    defer ctx.alloc.free(cache_dir);

    g_showcase_mutex.lockUncancelable(ctx.io);
    defer g_showcase_mutex.unlock(ctx.io);

    const folder: []const u8 = if (is_ego) "egos" else "identities";
    const file_name = std.fmt.allocPrint(ctx.alloc, "{s}_{s}_{s}.webp", .{ kind, id, variant }) catch return;
    defer ctx.alloc.free(file_name);
    const cache_path = std.fs.path.join(ctx.alloc, &.{ cache_dir, file_name }) catch return;
    defer ctx.alloc.free(cache_path);

    if (tryServeCachedFile(ctx, req, res, cache_path)) return;

    const missing_name = std.fmt.allocPrint(ctx.alloc, "{s}_{s}_{s}.missing", .{ kind, id, variant }) catch return;
    defer ctx.alloc.free(missing_name);
    const missing_path = std.fs.path.join(ctx.alloc, &.{ cache_dir, missing_name }) catch return;
    defer ctx.alloc.free(missing_path);

    var fetch_res: FetchRemoteResult = .not_found;
    if (!fileExistsAt(ctx.io, missing_path)) {
        const url = std.fmt.allocPrint(ctx.alloc, "{s}/{s}/{s}_{s}.webp", .{ showcase_cdn_base, folder, id, variant }) catch return;
        defer ctx.alloc.free(url);
        fetch_res = fetchRemoteWebp(ctx.alloc, ctx.io, url, cache_path);
        if (fetch_res == .ok and tryServeCachedFile(ctx, req, res, cache_path)) return;
        if (fetch_res == .not_found) {
            writeFileAtomic(ctx.io, missing_path, "") catch {};
        }
    }

    // Fallback: if awakened gacksung card art doesn't exist (e.g., base 0-star ID), serve normal art.
    if (!is_ego and std.mem.eql(u8, variant, "gacksung") and fetch_res == .not_found) {
        const fb_name = std.fmt.allocPrint(ctx.alloc, "identity_{s}_normal.webp", .{id}) catch return;
        defer ctx.alloc.free(fb_name);
        const fb_path = std.fs.path.join(ctx.alloc, &.{ cache_dir, fb_name }) catch return;
        defer ctx.alloc.free(fb_path);
        if (tryServeCachedFile(ctx, req, res, fb_path)) return;
        const fb_url = std.fmt.allocPrint(ctx.alloc, "{s}/identities/{s}_normal.webp", .{ showcase_cdn_base, id }) catch return;
        defer ctx.alloc.free(fb_url);
        if (fetchRemoteWebp(ctx.alloc, ctx.io, fb_url, fb_path) == .ok and tryServeCachedFile(ctx, req, res, fb_path)) return;
    }

    res.fail(ctx.alloc, .not_found, "未能加载展示卡面");
}

fn handleImportCustomShowcase(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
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
    const pv = parsed.value.object.get("path") orelse {
        res.fail(ctx.alloc, .bad_request, "缺少 path 字段");
        return;
    };
    if (pv != .string or pv.string.len == 0) {
        res.fail(ctx.alloc, .bad_request, "path 必须是非空字符串");
        return;
    }
    const src_path = pv.string;
    const is_ok_ext = std.ascii.endsWithIgnoreCase(src_path, ".webp") or
        std.ascii.endsWithIgnoreCase(src_path, ".png") or
        std.ascii.endsWithIgnoreCase(src_path, ".jpg") or
        std.ascii.endsWithIgnoreCase(src_path, ".jpeg");
    if (!is_ok_ext) {
        res.fail(ctx.alloc, .bad_request, "仅支持 PNG / JPG / WebP 图片");
        return;
    }

    const bytes = std.Io.Dir.cwd().readFileAlloc(ctx.io, src_path, ctx.alloc, .limited(max_image_bytes)) catch |err| switch (err) {
        error.StreamTooLong => {
            res.fail(ctx.alloc, .payload_too_large, "自定义图片超过 8 MB 上限");
            return;
        },
        else => {
            res.fail(ctx.alloc, .bad_request, "无法读取所选图片文件");
            return;
        },
    };
    defer ctx.alloc.free(bytes);

    const ct = detectImageContentType(bytes) orelse {
        res.fail(ctx.alloc, .bad_request, "文件内容不是有效的 PNG/JPG/WebP 图片");
        return;
    };
    const ext: []const u8 = if (std.mem.eql(u8, ct, "image/png"))
        ".png"
    else if (std.mem.eql(u8, ct, "image/jpeg"))
        ".jpg"
    else
        ".webp";

    const hash = std.hash.Wyhash.hash(0x7c11_22a5, bytes);
    const out_name = std.fmt.allocPrint(ctx.alloc, "custom_{x:0>12}{s}", .{ hash & 0xFFFF_FFFF_FFFF, ext }) catch return;
    defer ctx.alloc.free(out_name);

    const cdir = showcaseCustomDir(ctx.alloc) catch return;
    defer ctx.alloc.free(cdir);
    std.Io.Dir.cwd().createDirPath(ctx.io, cdir) catch {
        res.fail(ctx.alloc, .internal_server_error, "创建自定义皮肤目录失败");
        return;
    };
    const dest_path = std.fs.path.join(ctx.alloc, &.{ cdir, out_name }) catch return;
    defer ctx.alloc.free(dest_path);

    g_showcase_mutex.lockUncancelable(ctx.io);
    defer g_showcase_mutex.unlock(ctx.io);

    writeFileAtomic(ctx.io, dest_path, bytes) catch {
        res.fail(ctx.alloc, .internal_server_error, "保存自定义图片失败");
        return;
    };

    var aw = std.Io.Writer.Allocating.init(ctx.alloc);
    defer aw.deinit();
    aw.writer.print("{{\"ok\":true,\"name\":\"{s}\"}}\n", .{out_name}) catch return;
    res.json(.ok, aw.writer.buffered());
}

fn handleShowcaseStats(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    _ = req;
    const cache_dir = showcaseCacheDir(ctx.alloc) catch return;
    defer ctx.alloc.free(cache_dir);

    g_showcase_mutex.lockUncancelable(ctx.io);
    defer g_showcase_mutex.unlock(ctx.io);

    var files: usize = 0;
    var total_bytes: u64 = 0;
    var custom_name: []const u8 = "";
    var custom_buf: [128]u8 = undefined;

    if (std.Io.Dir.cwd().openDir(ctx.io, cache_dir, .{ .iterate = true })) |dir_const| {
        var dir = dir_const;
        defer dir.close(ctx.io);
        var it = dir.iterate();
        while (it.next(ctx.io) catch null) |ent| {
            if (ent.kind != .file) continue;
            const st = dir.statFile(ctx.io, ent.name, .{}) catch continue;
            files += 1;
            total_bytes += st.size;
        }
    } else |_| {}

    const cdir = showcaseCustomDir(ctx.alloc) catch return;
    defer ctx.alloc.free(cdir);
    if (std.Io.Dir.cwd().openDir(ctx.io, cdir, .{ .iterate = true })) |cdir_const| {
        var dir = cdir_const;
        defer dir.close(ctx.io);
        var it = dir.iterate();
        while (it.next(ctx.io) catch null) |ent| {
            if (ent.kind != .file) continue;
            if (!isSafeCustomFilename(ent.name)) continue;
            const st = dir.statFile(ctx.io, ent.name, .{}) catch continue;
            files += 1;
            total_bytes += st.size;
            if (custom_name.len == 0 and ent.name.len <= custom_buf.len) {
                @memcpy(custom_buf[0..ent.name.len], ent.name);
                custom_name = custom_buf[0..ent.name.len];
            }
        }
    } else |_| {}

    var aw = std.Io.Writer.Allocating.init(ctx.alloc);
    defer aw.deinit();
    const w = &aw.writer;
    w.print("{{\"files\":{d},\"bytes\":{d},\"customName\":\"", .{ files, total_bytes }) catch return;
    api.writeJsonStringContent(w, custom_name) catch return;
    w.writeAll("\"}\n") catch return;
    res.json(.ok, w.buffered());
}

fn handleShowcaseClear(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const include_custom = if (req.queryParam("includeCustom")) |v| std.mem.eql(u8, v, "1") else false;
    const cache_dir = showcaseCacheDir(ctx.alloc) catch return;
    defer ctx.alloc.free(cache_dir);

    g_showcase_mutex.lockUncancelable(ctx.io);
    defer g_showcase_mutex.unlock(ctx.io);

    var removed: usize = 0;
    if (std.Io.Dir.cwd().openDir(ctx.io, cache_dir, .{ .iterate = true })) |dir_const| {
        var dir = dir_const;
        defer dir.close(ctx.io);
        var names: std.ArrayList([]u8) = .empty;
        defer {
            for (names.items) |nm| ctx.alloc.free(nm);
            names.deinit(ctx.alloc);
        }
        var it = dir.iterate();
        while (it.next(ctx.io) catch null) |ent| {
            if (ent.kind != .file) continue;
            const dup = ctx.alloc.dupe(u8, ent.name) catch continue;
            names.append(ctx.alloc, dup) catch ctx.alloc.free(dup);
        }
        for (names.items) |nm| {
            dir.deleteFile(ctx.io, nm) catch continue;
            removed += 1;
        }
    } else |_| {}

    if (include_custom) {
        const cdir = showcaseCustomDir(ctx.alloc) catch return;
        defer ctx.alloc.free(cdir);
        if (std.Io.Dir.cwd().openDir(ctx.io, cdir, .{ .iterate = true })) |cdir_const| {
            var dir = cdir_const;
            defer dir.close(ctx.io);
            var names: std.ArrayList([]u8) = .empty;
            defer {
                for (names.items) |nm| ctx.alloc.free(nm);
                names.deinit(ctx.alloc);
            }
            var it = dir.iterate();
            while (it.next(ctx.io) catch null) |ent| {
                if (ent.kind != .file) continue;
                const dup = ctx.alloc.dupe(u8, ent.name) catch continue;
                names.append(ctx.alloc, dup) catch ctx.alloc.free(dup);
            }
            for (names.items) |nm| {
                dir.deleteFile(ctx.io, nm) catch continue;
                removed += 1;
            }
        } else |_| {}
    }

    var aw = std.Io.Writer.Allocating.init(ctx.alloc);
    defer aw.deinit();
    aw.writer.print("{{\"ok\":true,\"removed\":{d}}}\n", .{removed}) catch return;
    res.json(.ok, aw.writer.buffered());
}

fn handleGetUiPrefs(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    _ = req;
    const path = std.fs.path.join(ctx.alloc, &.{ gameDir(), "config", "ui_prefs.json" }) catch return;
    defer ctx.alloc.free(path);

    g_prefs_mutex.lockUncancelable(ctx.io);
    defer g_prefs_mutex.unlock(ctx.io);

    const raw = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(max_prefs_bytes)) catch {
        res.json(.ok, default_ui_prefs_json);
        return;
    };
    defer ctx.alloc.free(raw);
    const parsed = std.json.parseFromSlice(std.json.Value, ctx.alloc, raw, .{}) catch {
        res.json(.ok, default_ui_prefs_json);
        return;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        res.json(.ok, default_ui_prefs_json);
        return;
    }
    res.json(.ok, raw);
}

fn handlePutUiPrefs(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const body = req.readBody(ctx.alloc) catch {
        res.fail(ctx.alloc, .bad_request, "读取请求体失败");
        return;
    };
    defer ctx.alloc.free(body);
    const trimmed = std.mem.trim(u8, body, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > max_prefs_bytes) {
        res.fail(ctx.alloc, .bad_request, "偏好配置为空或过大");
        return;
    }
    const parsed = std.json.parseFromSlice(std.json.Value, ctx.alloc, trimmed, .{}) catch {
        res.fail(ctx.alloc, .bad_request, "无效的偏好 JSON");
        return;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        res.fail(ctx.alloc, .bad_request, "偏好 JSON 必须是对象");
        return;
    }

    const path = std.fs.path.join(ctx.alloc, &.{ gameDir(), "config", "ui_prefs.json" }) catch return;
    defer ctx.alloc.free(path);

    g_prefs_mutex.lockUncancelable(ctx.io);
    defer g_prefs_mutex.unlock(ctx.io);

    writeFileAtomic(ctx.io, path, trimmed) catch {
        res.fail(ctx.alloc, .internal_server_error, "保存偏好配置失败");
        return;
    };
    res.json(.ok, "{\"ok\":true}\n");
}

fn handleGetCollection(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    _ = req;
    const path = std.fs.path.join(ctx.alloc, &.{ gameDir(), "config", "collection.json" }) catch return;
    defer ctx.alloc.free(path);

    g_teams_mutex.lockUncancelable(ctx.io);
    defer g_teams_mutex.unlock(ctx.io);

    const raw = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(collection_store.max_collection_bytes)) catch {
        res.json(.ok, collection_store.default_collection_json);
        return;
    };
    defer ctx.alloc.free(raw);
    if (!collection_store.validPayload(ctx.alloc, raw)) {
        res.json(.ok, collection_store.default_collection_json);
        return;
    }
    res.json(.ok, raw);
}

fn handlePutCollection(ctx: *http_ext.RouteContext, req: *const http_ext.Request, res: *http_ext.ResponseWriter) void {
    const body = req.readBody(ctx.alloc) catch |err| switch (err) {
        error.PayloadTooLarge => {
            res.fail(ctx.alloc, .payload_too_large, "collection JSON 超过 512 KB 上限");
            return;
        },
        else => {
            res.fail(ctx.alloc, .bad_request, "读取请求体失败");
            return;
        },
    };
    defer ctx.alloc.free(body);

    const trimmed = std.mem.trim(u8, body, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > collection_store.max_collection_bytes) {
        res.fail(ctx.alloc, .bad_request, "请求体为空或过大");
        return;
    }
    if (!collection_store.validPayload(ctx.alloc, trimmed)) {
        res.fail(ctx.alloc, .bad_request, "无效的 collection JSON（需要 identities/egos 数字 ID 数组）");
        return;
    }

    const path = std.fs.path.join(ctx.alloc, &.{ gameDir(), "config", "collection.json" }) catch {
        res.fail(ctx.alloc, .internal_server_error, "路径解析失败");
        return;
    };
    defer ctx.alloc.free(path);

    g_teams_mutex.lockUncancelable(ctx.io);
    defer g_teams_mutex.unlock(ctx.io);

    writeFileAtomic(ctx.io, path, trimmed) catch {
        res.fail(ctx.alloc, .internal_server_error, "collection.json 写入失败");
        return;
    };
    res.json(.ok, "{\"ok\":true}\n");
}

pub const routes = [_]http_ext.Route{
    .{ .method = .GET, .path = "/api/teams", .handler = handleGetTeams },
    .{ .method = .PUT, .path = "/api/teams", .handler = handlePutTeams },
    .{ .method = .GET, .path = "/api/collection", .handler = handleGetCollection },
    .{ .method = .PUT, .path = "/api/collection", .handler = handlePutCollection },
    .{ .method = .GET, .path = "/api/teams/presets", .handler = handleGetPresets },
    .{ .method = .POST, .path = "/api/teams/code/inspect", .handler = handleInspectCode },
    .{ .method = .POST, .path = "/api/teams/code/generate", .handler = handleGenerateCode },
    .{ .method = .GET, .path = "/api/catalog/image", .handler = handleCatalogImage },
    .{ .method = .GET, .path = "/api/catalog/showcase", .handler = handleCatalogShowcase },
    .{ .method = .POST, .path = "/api/catalog/showcase/custom", .handler = handleImportCustomShowcase },
    .{ .method = .GET, .path = "/api/catalog/showcase/stats", .handler = handleShowcaseStats },
    .{ .method = .POST, .path = "/api/catalog/showcase/clear", .handler = handleShowcaseClear },
    .{ .method = .GET, .path = "/api/ui/prefs", .handler = handleGetUiPrefs },
    .{ .method = .PUT, .path = "/api/ui/prefs", .handler = handlePutUiPrefs },
};

pub const extension = http_ext.Extension{ .routes = &routes };
