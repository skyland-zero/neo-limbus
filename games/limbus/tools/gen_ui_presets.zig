//! Validate `mirror_routes.json`, `observe_gifts.json`, `team_presets.json`
//! against `identities.tsv` & `egos.tsv`, and generate `ui/src/presets.generated.ts`.
//!
//! Usage:
//!   zig build gen-ui-presets
//!   zig build gen-ui-presets -- [--repo-root DIR]

const std = @import("std");
const team_code = @import("team_code");

const VALID_STRATEGIES = [_][]const u8{
    "standard_winrate",
    "fast_damage_p",
    "prioritize_s3",
    "avoid_s3",
    "first_turn_defense",
    "opening_defense_split",
    "all_defense",
    "ryoshu_pseudo_solo",
};

const VALID_SYSTEMS = [_][]const u8{
    "burn", "bleed", "tremor", "rupture", "sinking",
    "poise", "charge", "slash", "pierce", "blunt",
};

const VALID_PURPOSES = [_][]const u8{ "mirror", "luxcavation", "general" };

const Slot = struct {
    sinner_id: u8,
    identity_id: []const u8,
    order: u8,
    egos: [5][]const u8,
};

fn containsStr(list: []const []const u8, target: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, target)) return true;
    }
    return false;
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

fn loadTsvIds(alloc: std.mem.Allocator, io: std.Io, path: []const u8) !std.StringHashMap(void) {
    const raw = try readFileUtf8(alloc, io, path);
    const text = if (std.mem.startsWith(u8, raw, "\xef\xbb\xbf")) raw[3..] else raw;
    var set = std.StringHashMap(void).init(alloc);
    var lines = std.mem.splitScalar(u8, text, '\n');

    const hdr_raw = lines.next() orelse return error.EmptyTsv;
    const hdr = std.mem.trimEnd(u8, hdr_raw, "\r");
    var id_col: ?usize = null;
    var h_it = std.mem.splitScalar(u8, hdr, '\t');
    var col: usize = 0;
    while (h_it.next()) |name| : (col += 1) {
        if (std.mem.eql(u8, name, "id")) {
            id_col = col;
            break;
        }
    }
    const target_col = id_col orelse return error.MissingIdColumn;

    while (lines.next()) |line_raw| {
        const line = std.mem.trimEnd(u8, line_raw, "\r");
        if (line.len == 0) continue;
        var c_it = std.mem.splitScalar(u8, line, '\t');
        var idx: usize = 0;
        while (c_it.next()) |cell| : (idx += 1) {
            if (idx == target_col) {
                try set.put(cell, {});
                break;
            }
        }
    }
    return set;
}

fn getStr(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn requireStr(obj: std.json.ObjectMap, key: []const u8, ctx: []const u8) ![]const u8 {
    return getStr(obj, key) orelse {
        std.debug.print("[ui-presets] ERROR: {s} missing string field '{s}'\n", .{ ctx, key });
        return error.InvalidPreset;
    };
}

fn getInt(obj: std.json.ObjectMap, key: []const u8, default: i64) i64 {
    const v = obj.get(key) orelse return default;
    return switch (v) {
        .integer => |n| n,
        else => default,
    };
}

fn decodeCodeToSlots(alloc: std.mem.Allocator, code: []const u8) ![12]Slot {
    const dec = try team_code.decode(alloc, code);
    var out: [12]Slot = undefined;
    for (dec.loadouts, 0..) |s, idx| {
        const id_mod: u32 = if (s.identity_mod > 0) s.identity_mod else 1;
        const id_str = try std.fmt.allocPrint(alloc, "{d}", .{10000 + @as(u32, s.sinner_id) * 100 + id_mod});
        var egos: [5][]const u8 = .{ "", "", "", "", "" };
        for (s.ego_mods, 0..) |em, eidx| {
            if (em > 0) {
                egos[eidx] = try std.fmt.allocPrint(alloc, "{d}", .{20000 + @as(u32, s.sinner_id) * 100 + em});
            }
        }
        out[idx] = .{
            .sinner_id = s.sinner_id,
            .identity_id = id_str,
            .order = s.order,
            .egos = egos,
        };
    }
    return out;
}

fn normalizeManualSlots(alloc: std.mem.Allocator, arr: []const std.json.Value, pid: []const u8) ![12]Slot {
    var filled: [12]?Slot = @splat(null);
    for (arr) |row_val| {
        if (row_val != .object) return error.InvalidPreset;
        const row = row_val.object;
        const sid_i = getInt(row, "sinnerId", 0);
        if (sid_i < 1 or sid_i > 12) {
            std.debug.print("[ui-presets] ERROR: preset {s}: invalid sinnerId {d}\n", .{ pid, sid_i });
            return error.InvalidPreset;
        }
        const sid: u8 = @intCast(sid_i);
        if (filled[sid - 1] != null) {
            std.debug.print("[ui-presets] ERROR: preset {s}: duplicate sinnerId {d}\n", .{ pid, sid });
            return error.InvalidPreset;
        }
        const identity_id = try requireStr(row, "identityId", pid);
        const order_i = getInt(row, "order", 0);
        if (order_i < 0 or order_i > 12) {
            std.debug.print("[ui-presets] ERROR: preset {s}: invalid order {d}\n", .{ pid, order_i });
            return error.InvalidPreset;
        }
        var egos: [5][]const u8 = .{ "", "", "", "", "" };
        if (row.get("egos")) |ev| {
            if (ev != .array) return error.InvalidPreset;
            for (ev.array.items, 0..) |item, eidx| {
                if (eidx >= 5) break;
                if (item != .string) return error.InvalidPreset;
                egos[eidx] = item.string;
            }
        }
        filled[sid - 1] = .{
            .sinner_id = sid,
            .identity_id = identity_id,
            .order = @intCast(order_i),
            .egos = egos,
        };
    }

    var out: [12]Slot = undefined;
    for (0..12) |idx| {
        const sid: u8 = @intCast(idx + 1);
        out[idx] = filled[idx] orelse .{
            .sinner_id = sid,
            .identity_id = try std.fmt.allocPrint(alloc, "{d}", .{10000 + @as(u32, sid) * 100 + 1}),
            .order = 0,
            .egos = .{
                try std.fmt.allocPrint(alloc, "{d}", .{20000 + @as(u32, sid) * 100 + 1}),
                "",
                "",
                "",
                "",
            },
        };
    }
    return out;
}

fn writeStr(w: *std.Io.Writer, s: []const u8) !void {
    try std.json.Stringify.value(s, .{}, w);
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
            std.debug.print("Usage: gen-ui-presets [--repo-root DIR]\n", .{});
            return;
        }
    }

    const tables_dir = try std.fs.path.join(alloc, &.{ repo_root, "games", "limbus", "tables" });
    const out_path = try std.fs.path.join(alloc, &.{ repo_root, "ui", "src", "presets.generated.ts" });

    var valid_ids = try loadTsvIds(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "identities.tsv" }));
    var valid_egos = try loadTsvIds(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "egos.tsv" }));

    const routes_parsed = try std.json.parseFromSlice(
        std.json.Value,
        alloc,
        try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "mirror_routes.json" })),
        .{},
    );
    const observe_parsed = try std.json.parseFromSlice(
        std.json.Value,
        alloc,
        try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "observe_gifts.json" })),
        .{},
    );
    const presets_parsed = try std.json.parseFromSlice(
        std.json.Value,
        alloc,
        try readFileUtf8(alloc, io, try std.fs.path.join(alloc, &.{ tables_dir, "team_presets.json" })),
        .{},
    );

    const routes_val = routes_parsed.value.object.get("routes") orelse return error.MissingRoutes;
    if (routes_val != .array) return error.MissingRoutes;
    var route_ids = std.StringHashMap(void).init(alloc);
    for (routes_val.array.items) |r| {
        const rid = try requireStr(r.object, "routeId", "mirror_routes");
        try route_ids.put(rid, {});
    }

    const observe_val = observe_parsed.value.object.get("gifts") orelse return error.MissingObserveGifts;
    if (observe_val != .array) return error.MissingObserveGifts;
    var observe_keys = std.StringHashMap(void).init(alloc);
    for (observe_val.array.items) |g| {
        const gkey = try requireStr(g.object, "key", "observe_gifts");
        try observe_keys.put(gkey, {});
    }

    const presets_val = presets_parsed.value.object.get("presets") orelse return error.MissingPresets;
    if (presets_val != .array) return error.MissingPresets;

    const NormPreset = struct {
        id: []const u8,
        tier: []const u8,
        name: []const u8,
        description: []const u8,
        requirements: []const u8,
        time_hint: []const u8,
        purpose: []const u8,
        system: []const u8,
        difficulty_limit: []const u8,
        floor_count: i64,
        route_id: []const u8,
        strategy_id: []const u8,
        team_code: []const u8,
        loadouts: [12]Slot,
        mirror: ?std.json.Value,
    };

    var seen_pids = std.StringHashMap(void).init(alloc);
    var norm_list: std.ArrayList(NormPreset) = .empty;

    for (presets_val.array.items) |pv| {
        if (pv != .object) return error.InvalidPreset;
        const p = pv.object;
        const pid = try requireStr(p, "id", "preset");
        if (seen_pids.contains(pid)) {
            std.debug.print("[ui-presets] ERROR: duplicate preset id: {s}\n", .{pid});
            return error.InvalidPreset;
        }
        try seen_pids.put(pid, {});

        const route_id = try requireStr(p, "routeId", pid);
        if (!route_ids.contains(route_id)) {
            std.debug.print("[ui-presets] ERROR: preset {s}: unknown routeId '{s}'\n", .{ pid, route_id });
            return error.InvalidPreset;
        }
        const strategy_id = try requireStr(p, "strategyId", pid);
        if (!containsStr(&VALID_STRATEGIES, strategy_id)) {
            std.debug.print("[ui-presets] ERROR: preset {s}: unknown strategyId '{s}'\n", .{ pid, strategy_id });
            return error.InvalidPreset;
        }
        const system = try requireStr(p, "system", pid);
        if (!containsStr(&VALID_SYSTEMS, system)) {
            std.debug.print("[ui-presets] ERROR: preset {s}: unknown system '{s}'\n", .{ pid, system });
            return error.InvalidPreset;
        }
        const purpose = try requireStr(p, "purpose", pid);
        if (!containsStr(&VALID_PURPOSES, purpose)) {
            std.debug.print("[ui-presets] ERROR: preset {s}: unknown purpose '{s}'\n", .{ pid, purpose });
            return error.InvalidPreset;
        }

        const code = std.mem.trim(u8, getStr(p, "teamCode") orelse "", " \t\r\n");
        const manual_val = p.get("loadouts");
        const has_manual = if (manual_val) |mv| (mv == .array and mv.array.items.len > 0) else false;
        const loadouts: [12]Slot = if (code.len > 0) blk: {
            if (has_manual) {
                std.debug.print("[ui-presets] ERROR: preset {s}: omit manual loadouts when teamCode is set\n", .{pid});
                return error.InvalidPreset;
            }
            break :blk try decodeCodeToSlots(alloc, code);
        } else blk: {
            const arr = if (manual_val) |mv| (if (mv == .array) mv.array.items else &.{}) else &.{};
            break :blk try normalizeManualSlots(alloc, arr, pid);
        };

        var seen_orders: [13]bool = @splat(false);
        for (loadouts) |slot| {
            if (!valid_ids.contains(slot.identity_id)) {
                std.debug.print("[ui-presets] ERROR: preset {s}: unknown identityId '{s}'\n", .{ pid, slot.identity_id });
                return error.InvalidPreset;
            }
            if (slot.order > 0) {
                if (slot.order > 12 or seen_orders[slot.order]) {
                    std.debug.print("[ui-presets] ERROR: preset {s}: duplicate/invalid order {d}\n", .{ pid, slot.order });
                    return error.InvalidPreset;
                }
                seen_orders[slot.order] = true;
            }
            for (slot.egos) |eid| {
                if (eid.len > 0 and !valid_egos.contains(eid)) {
                    std.debug.print("[ui-presets] ERROR: preset {s}: unknown egoId '{s}'\n", .{ pid, eid });
                    return error.InvalidPreset;
                }
            }
        }

        const mirror_val = p.get("mirror");
        if (mirror_val) |mv| {
            if (mv != .object) return error.InvalidPreset;
            const mo = mv.object;
            if (mo.get("observeGifts")) |ov| {
                if (ov != .array) return error.InvalidPreset;
                for (ov.array.items) |okv| {
                    if (okv != .string or !observe_keys.contains(okv.string)) {
                        std.debug.print("[ui-presets] ERROR: preset {s}: invalid observeGift\n", .{pid});
                        return error.InvalidPreset;
                    }
                }
            }
            if (mo.get("discardSystems")) |dv| {
                if (dv != .array) return error.InvalidPreset;
                for (dv.array.items) |dsv| {
                    if (dsv != .string or !containsStr(&VALID_SYSTEMS, dsv.string)) {
                        std.debug.print("[ui-presets] ERROR: preset {s}: invalid discardSystem\n", .{pid});
                        return error.InvalidPreset;
                    }
                }
            }
            const sl_ok = if (mo.get("starlightLevels")) |sv| (sv == .array and sv.array.items.len == 10) else false;
            if (!sl_ok) {
                std.debug.print("[ui-presets] ERROR: preset {s}: starlightLevels must have 10 items\n", .{pid});
                return error.InvalidPreset;
            }
            const ig_ok = if (mo.get("ignoreShop")) |iv| (iv == .array and iv.array.items.len == 5) else false;
            if (!ig_ok) {
                std.debug.print("[ui-presets] ERROR: preset {s}: ignoreShop must have 5 items\n", .{pid});
                return error.InvalidPreset;
            }
        }

        try norm_list.append(alloc, .{
            .id = pid,
            .tier = try requireStr(p, "tier", pid),
            .name = try requireStr(p, "name", pid),
            .description = try requireStr(p, "description", pid),
            .requirements = getStr(p, "requirements") orelse "",
            .time_hint = getStr(p, "timeHint") orelse "",
            .purpose = purpose,
            .system = system,
            .difficulty_limit = try requireStr(p, "difficultyLimit", pid),
            .floor_count = getInt(p, "floorCount", 5),
            .route_id = route_id,
            .strategy_id = strategy_id,
            .team_code = code,
            .loadouts = loadouts,
            .mirror = mirror_val,
        });
    }

    var aw = std.Io.Writer.Allocating.init(alloc);
    const w = &aw.writer;

    try w.writeAll(
        \\// Auto-generated by games/limbus/tools/gen_ui_presets.zig from games/limbus/tables/*.json.
        \\// Do not edit by hand; edit the JSON source files and re-run `zig build gen-ui-presets`.
        \\
        \\import type { SinnerLoadout, StrategyId, SystemName, TeamPurpose } from "./types";
        \\
        \\export interface RouteThemeWindow {
        \\  startFloor: number;
        \\  endFloor: number;
        \\  packs: string[];
        \\}
        \\
        \\export interface RouteGiftTarget {
        \\  id: string;
        \\  nameZh: string;
        \\  nameEn: string;
        \\  startFloor: number;
        \\  endFloor: number;
        \\  priority: number;
        \\  protected: boolean;
        \\  required: boolean;
        \\}
        \\
        \\export interface RouteFusionRecipe {
        \\  resultId: string;
        \\  resultNameZh: string;
        \\  materials: string[];
        \\  startFloor: number;
        \\  endFloor: number;
        \\  keyword: string;
        \\  skipIfPseudoSolo: boolean;
        \\}
        \\
        \\export interface MirrorRouteDef {
        \\  routeId: string;
        \\  nameZh: string;
        \\  nameEn: string;
        \\  summaryZh: string;
        \\  floorCounts: number[];
        \\  floorThemePacks: RouteThemeWindow[];
        \\  targetGifts: RouteGiftTarget[];
        \\  fusionRecipes: RouteFusionRecipe[];
        \\  skillReplacement: { enabled: boolean; targetOrder: number; mode: number };
        \\  shopDefaults: {
        \\    shopStrategy: string;
        \\    ignoreShop: [number, number, number, number, number];
        \\    doNotBuy: boolean;
        \\    doNotFuse: boolean;
        \\    doNotEnhance: boolean;
        \\    doNotSell: boolean;
        \\    doNotHeal: boolean;
        \\    onlySystemFuse: boolean;
        \\    maxKeywordRefresh: number;
        \\    maxNormalRefresh: number;
        \\  };
        \\}
        \\
        \\export interface ObserveGiftDef {
        \\  key: string;
        \\  nameZh: string;
        \\  nameEn: string;
        \\  giftId: string;
        \\  coordinate: string;
        \\  system: string;
        \\  verified: boolean;
        \\  aliases: string[];
        \\}
        \\
        \\export interface GeneratedPresetMirror {
        \\  shopStrategy: string;
        \\  rewardCardPriority: string;
        \\  customShopping: boolean;
        \\  openingItems: boolean;
        \\  openingItemsSystem: SystemName;
        \\  openingItemsSelect: number;
        \\  discardSystems: SystemName[];
        \\  secondSystemEnabled: boolean;
        \\  secondSystem: SystemName;
        \\  secondSystemStartFloor: number;
        \\  secondSystemFuseIV: boolean;
        \\  secondSystemBuy: boolean;
        \\  secondSystemReward: boolean;
        \\  secondSystemUpgrade: boolean;
        \\  useStarlight: boolean;
        \\  starlightLevels: number[];
        \\  ignoreShop: number[];
        \\  doNotBuy: boolean;
        \\  doNotFuse: boolean;
        \\  doNotEnhance: boolean;
        \\  doNotSell: boolean;
        \\  doNotHeal: boolean;
        \\  onlySystemFuse: boolean;
        \\  maxKeywordRefresh: number;
        \\  maxNormalRefresh: number;
        \\  skillReplacement: boolean;
        \\  skillReplacementSelect: number;
        \\  skillReplacementMode: number;
        \\  observeGifts: string[];
        \\  openingGiftQuery: string;
        \\  restartRuleHint: string;
        \\}
        \\
        \\export interface GeneratedTeamPreset {
        \\  id: string;
        \\  tier: "S" | "A" | "B" | "DAILY";
        \\  name: string;
        \\  description: string;
        \\  requirements: string;
        \\  timeHint: string;
        \\  purpose: TeamPurpose;
        \\  system: SystemName;
        \\  difficultyLimit: "all" | "normal" | "hard";
        \\  floorCount: number;
        \\  routeId: string;
        \\  strategyId: StrategyId;
        \\  teamCode: string;
        \\  loadouts: SinnerLoadout[];
        \\  mirror?: GeneratedPresetMirror;
        \\}
        \\
        \\export const MIRROR_ROUTES: readonly MirrorRouteDef[] = 
    );
    try std.json.Stringify.value(routes_val, .{ .whitespace = .indent_2 }, w);

    try w.writeAll(";\n\nexport const OBSERVE_GIFTS: readonly ObserveGiftDef[] = ");
    try std.json.Stringify.value(observe_val, .{ .whitespace = .indent_2 }, w);

    try w.writeAll(";\n\nexport const GENERATED_TEAM_PRESETS: readonly GeneratedTeamPreset[] = [");
    for (norm_list.items, 0..) |np, idx| {
        if (idx > 0) try w.writeAll(", ");
        try w.writeAll("{\"id\": ");
        try writeStr(w, np.id);
        try w.writeAll(", \"tier\": ");
        try writeStr(w, np.tier);
        try w.writeAll(", \"name\": ");
        try writeStr(w, np.name);
        try w.writeAll(", \"description\": ");
        try writeStr(w, np.description);
        try w.writeAll(", \"requirements\": ");
        try writeStr(w, np.requirements);
        try w.writeAll(", \"timeHint\": ");
        try writeStr(w, np.time_hint);
        try w.writeAll(", \"purpose\": ");
        try writeStr(w, np.purpose);
        try w.writeAll(", \"system\": ");
        try writeStr(w, np.system);
        try w.writeAll(", \"difficultyLimit\": ");
        try writeStr(w, np.difficulty_limit);
        try w.print(", \"floorCount\": {d}, \"routeId\": ", .{np.floor_count});
        try writeStr(w, np.route_id);
        try w.writeAll(", \"strategyId\": ");
        try writeStr(w, np.strategy_id);
        try w.writeAll(", \"teamCode\": ");
        try writeStr(w, np.team_code);
        try w.writeAll(", \"loadouts\": [");
        for (np.loadouts, 0..) |slot, sidx| {
            if (sidx > 0) try w.writeAll(", ");
            try w.print("{{\"sinnerId\": {d}, \"identityId\": ", .{slot.sinner_id});
            try writeStr(w, slot.identity_id);
            try w.print(", \"order\": {d}, \"egos\": [", .{slot.order});
            for (slot.egos, 0..) |eid, eidx| {
                if (eidx > 0) try w.writeAll(", ");
                try writeStr(w, eid);
            }
            try w.writeAll("]}");
        }
        try w.writeAll("]");
        if (np.mirror) |mv| {
            try w.writeAll(", \"mirror\": ");
            try std.json.Stringify.value(mv, .{}, w);
        }
        try w.writeAll("}");
    }
    try w.writeAll("];\n");

    const out_bytes = aw.written();
    try writeFileAtomic(io, alloc, out_path, out_bytes);
    std.debug.print(
        "[ui-presets] OK: routes={d}, observe_gifts={d}, presets={d} -> {s} ({d} bytes)\n",
        .{ routes_val.array.items.len, observe_val.array.items.len, norm_list.items.len, out_path, out_bytes.len },
    );
}
