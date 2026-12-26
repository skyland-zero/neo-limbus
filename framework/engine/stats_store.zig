//! 刷取统计持久化存储：<data_dir>/stats/runs.jsonl（与 perf_store 性能监控完全分离）。
//!
//! - 游戏日重置边界：05:00 (UTC+8) = 21:00 UTC 前一日（KST 06:00）。
//! - 追加写 runs.jsonl，单行一条完整 JSON 记录；崩溃最多丢最后一行。
//! - 内存中维护实时进行中进度 live_json，供首页实时显示当前环节耗时。
//! - 所有聚合统计（均值/中位数/近5/近10/最快/最慢/效率/通关率）遵循严格口径：
//!   - `complete=false` 的残局不计入 avg/median/last5/last10/best/worst/效率。
//!   - `status="aborted"` 不计入通关率分母（`cleared / (cleared + defeated)`）。

const std = @import("std");

pub const default_dir = "stats";
pub const max_file_bytes: usize = 32 * 1024 * 1024;
pub const max_record_bytes: usize = 64 * 1024;
pub const max_live_bytes: usize = 16 * 1024;
pub const max_floors: usize = 5;
pub const daily_window_days: usize = 14;
pub const reset_note_text = "游戏日按 05:00 (UTC+8) 重置";
/// 05:00 UTC+8 = 21:00 UTC 前一日；加上 3h (10800s) 后整除 86400 恰好对应游戏日。
const game_day_shift_ms: i64 = 3 * 3600 * 1000;
const day_ms: i64 = 86_400 * 1000;

pub const FloorRecord = struct {
    floor: i32 = 0,
    pack: []const u8 = "",
    total_s: f64 = 0,
    shop_s: f64 = 0,
    complete: bool = false,
};

pub const StatRecordInput = struct {
    kind: []const u8 = "mirror",
    ts_ms: i64 = 0,
    mode: []const u8 = "normal",
    status: []const u8 = "cleared",
    complete: bool = false,
    team: []const u8 = "",
    team_number: i32 = 0,
    duration_s: f64 = 0,
    total_s: f64 = 0,
    battle_s: f64 = 0,
    event_s: f64 = 0,
    shop_s: f64 = 0,
    road_s: f64 = 0,
    other_s: f64 = 0,
    battle_count: i32 = 0,
    event_count: i32 = 0,
    shop_count: i32 = 0,
    pass_coins: i32 = 0,
    floors_cleared: i32 = 0,
    fail_floor: i32 = 0,
    floors: []const FloorRecord = &.{},
    screenshot_interval_ms: i32 = 0,
    mouse_action_interval_ms: i32 = 0,
    daily_type: []const u8 = "",
    count: i32 = 1,
};

pub const StoredRecord = struct {
    id: u64 = 0,
    kind: []const u8 = "mirror",
    ts_ms: i64 = 0,
    game_day: []const u8 = "",
    mode: []const u8 = "normal",
    status: []const u8 = "cleared",
    complete: bool = false,
    team: []const u8 = "",
    team_number: i32 = 0,
    duration_s: f64 = 0,
    battle_s: f64 = 0,
    event_s: f64 = 0,
    shop_s: f64 = 0,
    road_s: f64 = 0,
    other_s: f64 = 0,
    battle_count: i32 = 0,
    event_count: i32 = 0,
    shop_count: i32 = 0,
    pass_coins: i32 = 0,
    floors_cleared: i32 = 0,
    fail_floor: i32 = 0,
    floors: []const FloorRecord = &.{},
    screenshot_interval_ms: i32 = 0,
    mouse_action_interval_ms: i32 = 0,
    daily_type: []const u8 = "",
    count: i32 = 0,
};

pub const PeriodSummary = struct {
    game_day: []const u8 = "",
    start_day: []const u8 = "",
    mirror_total: u32 = 0,
    mirror_normal: u32 = 0,
    mirror_hard: u32 = 0,
    mirror_cleared: u32 = 0,
    mirror_defeated: u32 = 0,
    pass_coins: i64 = 0,
    mirror_duration_s: f64 = 0,
    exp_count: i64 = 0,
    thread_count: i64 = 0,
    enkephalin_count: i64 = 0,
};

pub const PhaseTotals = struct {
    battle_s: f64 = 0,
    event_s: f64 = 0,
    shop_s: f64 = 0,
    road_s: f64 = 0,
    other_s: f64 = 0,
    battle_count: i64 = 0,
    event_count: i64 = 0,
    shop_count: i64 = 0,
};

pub const FloorAvg = struct {
    floor: i32 = 0,
    samples: u32 = 0,
    avg_s: f64 = 0,
    avg_shop_s: f64 = 0,
};

pub const TeamSummary = struct {
    key: []const u8 = "",
    team: []const u8 = "",
    team_number: i32 = 0,
    total_runs: u32 = 0,
    cleared_runs: u32 = 0,
    defeated_runs: u32 = 0,
    complete_runs: u32 = 0,
    pass_rate: f64 = 0,
    avg_s: f64 = 0,
    best_s: f64 = 0,
    pass_coins_total: i64 = 0,
    shop_avg_s: f64 = 0,
    battle_avg_s: f64 = 0,
};

pub const MirrorSummary = struct {
    total_runs: u32 = 0,
    normal_runs: u32 = 0,
    hard_runs: u32 = 0,
    cleared_runs: u32 = 0,
    defeated_runs: u32 = 0,
    aborted_runs: u32 = 0,
    complete_runs: u32 = 0,
    pass_rate: f64 = 0,
    avg_s: f64 = 0,
    median_s: f64 = 0,
    last5_avg_s: f64 = 0,
    last10_avg_s: f64 = 0,
    best_s: f64 = 0,
    worst_s: f64 = 0,
    pass_coins_total: i64 = 0,
    pass_coins_per_hour: f64 = 0,
    runs_per_hour: f64 = 0,
    shop_avg_s: f64 = 0,
    battle_avg_s: f64 = 0,
    total_duration_s: f64 = 0,
    phases: PhaseTotals = .{},
    floors: [max_floors]FloorAvg = .{
        .{ .floor = 1 },
        .{ .floor = 2 },
        .{ .floor = 3 },
        .{ .floor = 4 },
        .{ .floor = 5 },
    },
    teams: []const TeamSummary = &.{},
};

pub const DailyBucket = struct {
    game_day: []const u8 = "",
    mirror_total: u32 = 0,
    mirror_cleared: u32 = 0,
    mirror_defeated: u32 = 0,
    pass_coins: i64 = 0,
    duration_s: f64 = 0,
    exp_count: i64 = 0,
    thread_count: i64 = 0,
    enkephalin_count: i64 = 0,
};

pub fn gameDayIndex(wall_ms: i64) i64 {
    return @divFloor(wall_ms + game_day_shift_ms, day_ms);
}

/// 游戏日索引 -> "YYYY-MM-DD"（Howard Hinnant civil_from_days）。
pub fn formatEpochDay(buf: *[10]u8, epoch_day: i64) []const u8 {
    const z = epoch_day + 719468;
    const era = @divFloor(z, 146097);
    const doe: u64 = @intCast(z - era * 146097);
    const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    const y = @as(i64, @intCast(yoe)) + era * 400;
    const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const mp = (5 * doy + 2) / 153;
    const m = if (mp < 10) mp + 3 else mp - 9;
    const d = doy - @divTrunc(153 * mp + 2, 5) + 1;
    const year: u64 = @intCast(@max(if (m <= 2) y + 1 else y, 0));
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ year, m, d }) catch "1970-01-01";
}

/// "YYYY-MM-DD" -> epoch day index（解析失败返回 null）。
pub fn parseEpochDay(s: []const u8) ?i64 {
    if (s.len < 10 or s[4] != '-' or s[7] != '-') return null;
    const y = std.fmt.parseInt(i64, s[0..4], 10) catch return null;
    const m = std.fmt.parseInt(i64, s[5..7], 10) catch return null;
    const d = std.fmt.parseInt(i64, s[8..10], 10) catch return null;
    if (m < 1 or m > 12 or d < 1 or d > 31) return null;
    const y_adj = if (m <= 2) y - 1 else y;
    const era = @divFloor(y_adj, 400);
    const yoe: i64 = y_adj - era * 400;
    const mp: i64 = if (m > 2) m - 3 else m + 9;
    const doy: i64 = @divTrunc(153 * mp + 2, 5) + d - 1;
    const doe: i64 = yoe * 365 + @divTrunc(yoe, 4) - @divTrunc(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

pub fn gameDayString(buf: *[10]u8, wall_ms: i64) []const u8 {
    return formatEpochDay(buf, gameDayIndex(wall_ms));
}

/// 本周周一对应的游戏日索引（1970-01-01 为周四，偏移 +3）。
pub fn weekStartEpochDay(epoch_day: i64) i64 {
    const dow = @mod(epoch_day + 3, 7);
    return epoch_day - dow;
}

fn nowWallMs(io: std.Io) i64 {
    return @intCast(@divTrunc(std.Io.Timestamp.now(io, .real).toNanoseconds(), std.time.ns_per_ms));
}

fn normalizedOther(duration_s: f64, battle_s: f64, event_s: f64, shop_s: f64, road_s: f64, raw_other: f64) f64 {
    if (raw_other > 0) return raw_other;
    return @max(0.0, duration_s - battle_s - event_s - shop_s - road_s);
}

fn teamKeyAlloc(alloc: std.mem.Allocator, team: []const u8, team_number: i32) ![]u8 {
    if (team.len > 0 and team_number > 0) return std.fmt.allocPrint(alloc, "{s}#{d}", .{ team, team_number });
    if (team.len > 0) return alloc.dupe(u8, team);
    if (team_number > 0) return std.fmt.allocPrint(alloc, "#{d}", .{team_number});
    return alloc.dupe(u8, "未指定");
}

fn medianOfSorted(sorted: []const f64) f64 {
    if (sorted.len == 0) return 0;
    const mid = sorted.len / 2;
    if (sorted.len % 2 == 1) return sorted[mid];
    return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

fn meanSlice(vals: []const f64) f64 {
    if (vals.len == 0) return 0;
    var sum: f64 = 0;
    for (vals) |v| sum += v;
    return sum / @as(f64, @floatFromInt(vals.len));
}

fn round2(v: f64) f64 {
    if (!std.math.isFinite(v)) return 0;
    return @round(v * 100.0) / 100.0;
}

fn writeCsvField(w: *std.Io.Writer, s: []const u8) !void {
    var need_quote = false;
    for (s) |ch| {
        if (ch == ',' or ch == '"' or ch == '\n' or ch == '\r') {
            need_quote = true;
            break;
        }
    }
    if (!need_quote) {
        try w.writeAll(s);
        return;
    }
    try w.writeByte('"');
    for (s) |ch| {
        if (ch == '"') {
            try w.writeAll("\"\"");
        } else {
            try w.writeByte(ch);
        }
    }
    try w.writeByte('"');
}

fn sanitizeKind(raw: []const u8) []const u8 {
    if (std.mem.eql(u8, raw, "daily")) return "daily";
    return "mirror";
}

fn sanitizeMode(raw: []const u8) []const u8 {
    if (std.mem.eql(u8, raw, "hard")) return "hard";
    return "normal";
}

fn sanitizeStatus(raw: []const u8) []const u8 {
    if (std.mem.eql(u8, raw, "defeated")) return "defeated";
    if (std.mem.eql(u8, raw, "aborted")) return "aborted";
    return "cleared";
}

fn nonNeg(v: f64) f64 {
    if (!std.math.isFinite(v) or v < 0) return 0;
    return v;
}

fn clampI32NonNeg(v: i32) i32 {
    return if (v < 0) 0 else v;
}

pub const Store = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    dir: []u8,
    path: []u8,
    next_id: u64 = 1,
    id_loaded: bool = false,
    live_json: []u8 = &.{},
    live_updated_ms: i64 = 0,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, dir: []const u8) Store {
        const d: []u8 = allocator.dupe(u8, dir) catch &.{};
        const p: []u8 = if (d.len > 0)
            std.fmt.allocPrint(allocator, "{s}/runs.jsonl", .{d}) catch &.{}
        else
            &.{};
        return .{
            .allocator = allocator,
            .io = io,
            .dir = d,
            .path = p,
        };
    }

    pub fn deinit(self: *Store) void {
        if (self.dir.len > 0) self.allocator.free(self.dir);
        if (self.path.len > 0) self.allocator.free(self.path);
        if (self.live_json.len > 0) self.allocator.free(self.live_json);
        self.dir = &.{};
        self.path = &.{};
        self.live_json = &.{};
    }

    fn ensureIdLocked(self: *Store) void {
        if (self.id_loaded) return;
        self.id_loaded = true;
        if (self.path.len == 0) return;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const aa = arena.allocator();
        const records = self.loadRecordsLocked(aa) catch return;
        var max_id: u64 = 0;
        for (records) |r| {
            if (r.id > max_id) max_id = r.id;
        }
        self.next_id = max_id + 1;
    }

    fn loadRecordsLocked(self: *Store, alloc: std.mem.Allocator) ![]StoredRecord {
        if (self.path.len == 0) return &.{};
        const file = std.Io.Dir.cwd().openFile(self.io, self.path, .{}) catch |err| switch (err) {
            error.FileNotFound => return &.{},
            else => return err,
        };
        defer file.close(self.io);
        var rbuf: [16 * 1024]u8 = undefined;
        var freader = file.reader(self.io, &rbuf);
        var list: std.ArrayList(StoredRecord) = .empty;
        while (true) {
            const line_opt = freader.interface.takeDelimiter('\n') catch |err| switch (err) {
                error.StreamTooLong => {
                    _ = freader.interface.discardDelimiterInclusive('\n') catch break;
                    continue;
                },
                else => break,
            };
            const line = line_opt orelse break;
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (trimmed.len == 0) continue;
            // Parse into caller's arena so strings/slices remain valid after parseFromSlice.
            const rec = std.json.parseFromSliceLeaky(StoredRecord, alloc, trimmed, .{
                .ignore_unknown_fields = true,
                .allocate = .alloc_always,
            }) catch continue;
            list.append(alloc, rec) catch break;
        }
        return list.toOwnedSlice(alloc);
    }

    pub fn setLiveJson(self: *Store, raw: []const u8) void {
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (trimmed.len == 0 or trimmed.len > max_live_bytes) return;
        const tmp_alloc = std.heap.smp_allocator;
        const parsed = std.json.parseFromSlice(std.json.Value, tmp_alloc, trimmed, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const dup = self.allocator.dupe(u8, trimmed) catch return;
        if (self.live_json.len > 0) self.allocator.free(self.live_json);
        self.live_json = dup;
        self.live_updated_ms = nowWallMs(self.io);
    }

    pub fn clearLive(self: *Store) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.live_json.len > 0) self.allocator.free(self.live_json);
        self.live_json = &.{};
        self.live_updated_ms = 0;
    }

    pub fn recordJson(self: *Store, raw: []const u8) !u64 {
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (trimmed.len == 0 or trimmed.len > max_record_bytes) return error.InvalidStatRecord;

        var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer arena.deinit();
        const aa = arena.allocator();
        const inp = std.json.parseFromSliceLeaky(StatRecordInput, aa, trimmed, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        }) catch return error.InvalidStatRecord;

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.ensureIdLocked();

        if (self.dir.len == 0 or self.path.len == 0) return error.PersistFailed;
        std.Io.Dir.cwd().createDirPath(self.io, self.dir) catch return error.PersistFailed;

        const id = self.next_id;
        const ts_ms: i64 = if (inp.ts_ms > 0) inp.ts_ms else nowWallMs(self.io);
        var day_buf: [10]u8 = undefined;
        const gday = gameDayString(&day_buf, ts_ms);
        const kind = sanitizeKind(inp.kind);
        const dur_raw: f64 = if (inp.duration_s > 0) inp.duration_s else inp.total_s;
        const dur = nonNeg(dur_raw);
        const battle_s = nonNeg(inp.battle_s);
        const event_s = nonNeg(inp.event_s);
        const shop_s = nonNeg(inp.shop_s);
        const road_s = nonNeg(inp.road_s);
        const other_s = nonNeg(normalizedOther(dur, battle_s, event_s, shop_s, road_s, inp.other_s));
        const mode = sanitizeMode(inp.mode);
        const status = sanitizeStatus(inp.status);
        const complete = std.mem.eql(u8, kind, "mirror") and std.mem.eql(u8, status, "cleared") and inp.complete;

        const rec = StoredRecord{
            .id = id,
            .kind = kind,
            .ts_ms = ts_ms,
            .game_day = gday,
            .mode = mode,
            .status = status,
            .complete = complete,
            .team = inp.team,
            .team_number = clampI32NonNeg(inp.team_number),
            .duration_s = round2(dur),
            .battle_s = round2(battle_s),
            .event_s = round2(event_s),
            .shop_s = round2(shop_s),
            .road_s = round2(road_s),
            .other_s = round2(other_s),
            .battle_count = clampI32NonNeg(inp.battle_count),
            .event_count = clampI32NonNeg(inp.event_count),
            .shop_count = clampI32NonNeg(inp.shop_count),
            .pass_coins = clampI32NonNeg(inp.pass_coins),
            .floors_cleared = clampI32NonNeg(inp.floors_cleared),
            .fail_floor = clampI32NonNeg(inp.fail_floor),
            .floors = inp.floors,
            .screenshot_interval_ms = clampI32NonNeg(inp.screenshot_interval_ms),
            .mouse_action_interval_ms = clampI32NonNeg(inp.mouse_action_interval_ms),
            .daily_type = inp.daily_type,
            .count = clampI32NonNeg(inp.count),
        };

        var aw = std.Io.Writer.Allocating.init(aa);
        std.json.Stringify.value(rec, .{}, &aw.writer) catch return error.PersistFailed;
        aw.writer.writeByte('\n') catch return error.PersistFailed;
        const line = aw.written();

        const cwd = std.Io.Dir.cwd();
        const file = cwd.openFile(self.io, self.path, .{ .mode = .read_write }) catch |err| switch (err) {
            error.FileNotFound => cwd.createFile(self.io, self.path, .{ .truncate = false }) catch return error.PersistFailed,
            else => return error.PersistFailed,
        };
        defer file.close(self.io);
        const end_pos = file.length(self.io) catch return error.PersistFailed;
        file.writePositionalAll(self.io, line, end_pos) catch return error.PersistFailed;
        self.next_id = id + 1;
        return id;
    }

    pub fn clear(self: *Store) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.path.len > 0) {
            std.Io.Dir.cwd().deleteFile(self.io, self.path) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return error.PersistFailed,
            };
        }
        self.next_id = 1;
        self.id_loaded = true;
        if (self.live_json.len > 0) self.allocator.free(self.live_json);
        self.live_json = &.{};
        self.live_updated_ms = 0;
    }

    pub fn summaryJson(self: *Store, alloc: std.mem.Allocator) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const aa = arena.allocator();

        const records = try self.loadRecordsLocked(aa);
        const now_ms = nowWallMs(self.io);
        const today_day = gameDayIndex(now_ms);
        const week_day = weekStartEpochDay(today_day);

        var today_buf: [10]u8 = undefined;
        const today_str = formatEpochDay(&today_buf, today_day);
        var week_buf: [10]u8 = undefined;
        const week_str = formatEpochDay(&week_buf, week_day);

        var today = PeriodSummary{ .game_day = today_str };
        var week = PeriodSummary{ .start_day = week_str };

        var mirror = MirrorSummary{};
        var complete_durs: std.ArrayList(f64) = .empty;
        var complete_dur_sum: f64 = 0;
        var complete_coins_sum: i64 = 0;
        var complete_shop_sum: f64 = 0;
        var complete_shop_cnt: i64 = 0;
        var complete_battle_sum: f64 = 0;
        var complete_battle_cnt: i64 = 0;
        var floor_dur_sum: [max_floors]f64 = @splat(0);
        var floor_shop_sum: [max_floors]f64 = @splat(0);
        var floor_cnt: [max_floors]u32 = @splat(0);

        const TeamAcc = struct {
            key: []const u8,
            team: []const u8,
            team_number: i32,
            total_runs: u32 = 0,
            cleared_runs: u32 = 0,
            defeated_runs: u32 = 0,
            complete_runs: u32 = 0,
            dur_sum: f64 = 0,
            best_s: f64 = 0,
            pass_coins_total: i64 = 0,
            shop_sum: f64 = 0,
            shop_cnt: i64 = 0,
            battle_sum: f64 = 0,
            battle_cnt: i64 = 0,
        };
        var team_map: std.StringHashMap(TeamAcc) = std.StringHashMap(TeamAcc).init(aa);

        // Build 14-day rolling buckets (oldest -> newest).
        var daily_buckets: [daily_window_days]DailyBucket = undefined;
        var daily_labels: [daily_window_days][10]u8 = undefined;
        for (0..daily_window_days) |i| {
            const ed = today_day - @as(i64, @intCast(daily_window_days - 1 - i));
            const label = formatEpochDay(&daily_labels[i], ed);
            daily_buckets[i] = .{ .game_day = label };
        }
        const first_daily_day = today_day - @as(i64, @intCast(daily_window_days - 1));

        var mirror_runs: std.ArrayList(StoredRecord) = .empty;

        for (records) |r| {
            const rday_idx = parseEpochDay(r.game_day) orelse gameDayIndex(r.ts_ms);
            const in_today = rday_idx == today_day;
            const in_week = rday_idx >= week_day and rday_idx <= today_day;
            const daily_idx_opt: ?usize = if (rday_idx >= first_daily_day and rday_idx <= today_day)
                @intCast(rday_idx - first_daily_day)
            else
                null;

            if (std.mem.eql(u8, r.kind, "daily")) {
                const cnt: i64 = if (r.count > 0) r.count else 1;
                if (std.mem.eql(u8, r.daily_type, "exp")) {
                    if (in_today) today.exp_count += cnt;
                    if (in_week) week.exp_count += cnt;
                    if (daily_idx_opt) |di| daily_buckets[di].exp_count += cnt;
                } else if (std.mem.eql(u8, r.daily_type, "thread")) {
                    if (in_today) today.thread_count += cnt;
                    if (in_week) week.thread_count += cnt;
                    if (daily_idx_opt) |di| daily_buckets[di].thread_count += cnt;
                } else if (std.mem.eql(u8, r.daily_type, "enkephalin")) {
                    if (in_today) today.enkephalin_count += cnt;
                    if (in_week) week.enkephalin_count += cnt;
                    if (daily_idx_opt) |di| daily_buckets[di].enkephalin_count += cnt;
                }
                continue;
            }

            try mirror_runs.append(aa, r);
            const is_hard = std.mem.eql(u8, r.mode, "hard");
            const is_cleared = std.mem.eql(u8, r.status, "cleared");
            const is_defeated = std.mem.eql(u8, r.status, "defeated");
            const is_aborted = std.mem.eql(u8, r.status, "aborted");
            const other = normalizedOther(r.duration_s, r.battle_s, r.event_s, r.shop_s, r.road_s, r.other_s);

            if (in_today) {
                today.mirror_total += 1;
                if (is_hard) today.mirror_hard += 1 else today.mirror_normal += 1;
                if (is_cleared) today.mirror_cleared += 1 else if (is_defeated) today.mirror_defeated += 1;
                today.pass_coins += r.pass_coins;
                today.mirror_duration_s += r.duration_s;
            }
            if (in_week) {
                week.mirror_total += 1;
                if (is_hard) week.mirror_hard += 1 else week.mirror_normal += 1;
                if (is_cleared) week.mirror_cleared += 1 else if (is_defeated) week.mirror_defeated += 1;
                week.pass_coins += r.pass_coins;
                week.mirror_duration_s += r.duration_s;
            }
            if (daily_idx_opt) |di| {
                daily_buckets[di].mirror_total += 1;
                if (is_cleared) daily_buckets[di].mirror_cleared += 1 else if (is_defeated) daily_buckets[di].mirror_defeated += 1;
                daily_buckets[di].pass_coins += r.pass_coins;
                daily_buckets[di].duration_s += r.duration_s;
            }

            mirror.total_runs += 1;
            if (is_hard) mirror.hard_runs += 1 else mirror.normal_runs += 1;
            if (is_cleared) mirror.cleared_runs += 1 else if (is_defeated) mirror.defeated_runs += 1 else if (is_aborted) mirror.aborted_runs += 1;
            mirror.pass_coins_total += r.pass_coins;
            mirror.total_duration_s += r.duration_s;
            mirror.phases.battle_s += r.battle_s;
            mirror.phases.event_s += r.event_s;
            mirror.phases.shop_s += r.shop_s;
            mirror.phases.road_s += r.road_s;
            mirror.phases.other_s += other;
            mirror.phases.battle_count += r.battle_count;
            mirror.phases.event_count += r.event_count;
            mirror.phases.shop_count += r.shop_count;

            const counts_for_speed = r.complete and is_cleared and r.duration_s > 0;
            if (counts_for_speed) {
                mirror.complete_runs += 1;
                try complete_durs.append(aa, r.duration_s);
                complete_dur_sum += r.duration_s;
                complete_coins_sum += r.pass_coins;
                complete_shop_sum += r.shop_s;
                complete_shop_cnt += r.shop_count;
                complete_battle_sum += r.battle_s;
                complete_battle_cnt += r.battle_count;
            }

            for (r.floors) |fl| {
                if (!fl.complete or fl.total_s <= 0) continue;
                if (fl.floor < 1 or fl.floor > max_floors) continue;
                const fi: usize = @intCast(fl.floor - 1);
                floor_dur_sum[fi] += fl.total_s;
                floor_shop_sum[fi] += fl.shop_s;
                floor_cnt[fi] += 1;
            }

            const tkey = try teamKeyAlloc(aa, r.team, r.team_number);
            const gop = try team_map.getOrPut(tkey);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{ .key = tkey, .team = r.team, .team_number = r.team_number };
            }
            const ta = gop.value_ptr;
            ta.total_runs += 1;
            if (is_cleared) ta.cleared_runs += 1 else if (is_defeated) ta.defeated_runs += 1;
            ta.pass_coins_total += r.pass_coins;
            if (counts_for_speed) {
                ta.complete_runs += 1;
                ta.dur_sum += r.duration_s;
                if (ta.best_s == 0 or r.duration_s < ta.best_s) ta.best_s = r.duration_s;
                ta.shop_sum += r.shop_s;
                ta.shop_cnt += r.shop_count;
                ta.battle_sum += r.battle_s;
                ta.battle_cnt += r.battle_count;
            }
        }

        const pr_denom = mirror.cleared_runs + mirror.defeated_runs;
        if (pr_denom > 0) {
            mirror.pass_rate = round2(@as(f64, @floatFromInt(mirror.cleared_runs)) * 100.0 / @as(f64, @floatFromInt(pr_denom)));
        }

        // Complete runs ordered chronologically for last5/last10.
        if (complete_durs.items.len > 0) {
            mirror.avg_s = round2(complete_dur_sum / @as(f64, @floatFromInt(complete_durs.items.len)));
            const n = complete_durs.items.len;
            const n5 = @min(n, 5);
            const n10 = @min(n, 10);
            mirror.last5_avg_s = round2(meanSlice(complete_durs.items[n - n5 ..]));
            mirror.last10_avg_s = round2(meanSlice(complete_durs.items[n - n10 ..]));

            const sorted = try aa.dupe(f64, complete_durs.items);
            std.mem.sort(f64, sorted, {}, struct {
                fn lt(_: void, a: f64, b: f64) bool {
                    return a < b;
                }
            }.lt);
            mirror.median_s = round2(medianOfSorted(sorted));
            mirror.best_s = round2(sorted[0]);
            mirror.worst_s = round2(sorted[sorted.len - 1]);
            if (mirror.avg_s > 0) mirror.runs_per_hour = round2(3600.0 / mirror.avg_s);
            if (complete_dur_sum > 0) {
                mirror.pass_coins_per_hour = round2(@as(f64, @floatFromInt(complete_coins_sum)) * 3600.0 / complete_dur_sum);
            }
            if (complete_shop_cnt > 0) {
                mirror.shop_avg_s = round2(complete_shop_sum / @as(f64, @floatFromInt(complete_shop_cnt)));
            }
            if (complete_battle_cnt > 0) {
                mirror.battle_avg_s = round2(complete_battle_sum / @as(f64, @floatFromInt(complete_battle_cnt)));
            }
        }

        for (0..max_floors) |fi| {
            mirror.floors[fi].floor = @intCast(fi + 1);
            mirror.floors[fi].samples = floor_cnt[fi];
            if (floor_cnt[fi] > 0) {
                const denom: f64 = @floatFromInt(floor_cnt[fi]);
                mirror.floors[fi].avg_s = round2(floor_dur_sum[fi] / denom);
                mirror.floors[fi].avg_shop_s = round2(floor_shop_sum[fi] / denom);
            }
        }

        mirror.phases.battle_s = round2(mirror.phases.battle_s);
        mirror.phases.event_s = round2(mirror.phases.event_s);
        mirror.phases.shop_s = round2(mirror.phases.shop_s);
        mirror.phases.road_s = round2(mirror.phases.road_s);
        mirror.phases.other_s = round2(mirror.phases.other_s);
        mirror.total_duration_s = round2(mirror.total_duration_s);
        today.mirror_duration_s = round2(today.mirror_duration_s);
        week.mirror_duration_s = round2(week.mirror_duration_s);
        for (&daily_buckets) |*db| db.duration_s = round2(db.duration_s);

        var teams: std.ArrayList(TeamSummary) = .empty;
        var tit = team_map.valueIterator();
        while (tit.next()) |ta| {
            const denom = ta.cleared_runs + ta.defeated_runs;
            const pr: f64 = if (denom > 0) round2(@as(f64, @floatFromInt(ta.cleared_runs)) * 100.0 / @as(f64, @floatFromInt(denom))) else 0;
            try teams.append(aa, .{
                .key = ta.key,
                .team = ta.team,
                .team_number = ta.team_number,
                .total_runs = ta.total_runs,
                .cleared_runs = ta.cleared_runs,
                .defeated_runs = ta.defeated_runs,
                .complete_runs = ta.complete_runs,
                .pass_rate = pr,
                .avg_s = if (ta.complete_runs > 0) round2(ta.dur_sum / @as(f64, @floatFromInt(ta.complete_runs))) else 0,
                .best_s = round2(ta.best_s),
                .pass_coins_total = ta.pass_coins_total,
                .shop_avg_s = if (ta.shop_cnt > 0) round2(ta.shop_sum / @as(f64, @floatFromInt(ta.shop_cnt))) else 0,
                .battle_avg_s = if (ta.battle_cnt > 0) round2(ta.battle_sum / @as(f64, @floatFromInt(ta.battle_cnt))) else 0,
            });
        }
        std.mem.sort(TeamSummary, teams.items, {}, struct {
            fn lt(_: void, a: TeamSummary, b: TeamSummary) bool {
                if (a.total_runs != b.total_runs) return a.total_runs > b.total_runs;
                return std.mem.order(u8, a.key, b.key) == .lt;
            }
        }.lt);
        mirror.teams = teams.items;

        // Recent 5 mirror runs (newest first).
        std.mem.sort(StoredRecord, mirror_runs.items, {}, struct {
            fn lt(_: void, a: StoredRecord, b: StoredRecord) bool {
                if (a.ts_ms != b.ts_ms) return a.ts_ms > b.ts_ms;
                return a.id > b.id;
            }
        }.lt);
        const recent_len = @min(mirror_runs.items.len, 5);

        const SummaryDto = struct {
            reset_note: []const u8,
            current_game_day: []const u8,
            today: PeriodSummary,
            week: PeriodSummary,
            mirror: MirrorSummary,
            daily: []const DailyBucket,
            recent: []const StoredRecord,
        };
        const base = try std.json.Stringify.valueAlloc(aa, SummaryDto{
            .reset_note = reset_note_text,
            .current_game_day = today_str,
            .today = today,
            .week = week,
            .mirror = mirror,
            .daily = &daily_buckets,
            .recent = mirror_runs.items[0..recent_len],
        }, .{});
        // Splice live JSON object directly so its dynamic fields pass through intact.
        if (base.len == 0 or base[base.len - 1] != '}') return alloc.dupe(u8, base);
        var aw = std.Io.Writer.Allocating.init(alloc);
        errdefer aw.deinit();
        try aw.writer.writeAll(base[0 .. base.len - 1]);
        try aw.writer.writeAll(",\"live\":");
        if (self.live_json.len > 0) {
            try aw.writer.writeAll(self.live_json);
            try aw.writer.print(",\"live_updated_ms\":{d}", .{self.live_updated_ms});
        } else {
            try aw.writer.writeAll("null,\"live_updated_ms\":0");
        }
        try aw.writer.writeAll("}\n");
        return aw.toOwnedSlice();
    }

    pub fn runsJson(self: *Store, alloc: std.mem.Allocator, limit_raw: usize, mode_filter: []const u8, team_num_filter: i32) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const aa = arena.allocator();

        const records = try self.loadRecordsLocked(aa);
        var matched: std.ArrayList(StoredRecord) = .empty;
        for (records) |r| {
            if (!std.mem.eql(u8, r.kind, "mirror")) continue;
            if (mode_filter.len > 0 and !std.mem.eql(u8, mode_filter, "all") and !std.mem.eql(u8, r.mode, mode_filter)) continue;
            if (team_num_filter > 0 and r.team_number != team_num_filter) continue;
            try matched.append(aa, r);
        }
        std.mem.sort(StoredRecord, matched.items, {}, struct {
            fn lt(_: void, a: StoredRecord, b: StoredRecord) bool {
                if (a.ts_ms != b.ts_ms) return a.ts_ms > b.ts_ms;
                return a.id > b.id;
            }
        }.lt);
        const cap: usize = if (limit_raw == 0) 100 else @min(limit_raw, 500);
        const slice = matched.items[0..@min(matched.items.len, cap)];
        const dto = struct {
            runs: []const StoredRecord,
            total: usize,
        }{
            .runs = slice,
            .total = matched.items.len,
        };
        const text = try std.json.Stringify.valueAlloc(alloc, dto, .{});
        return text;
    }

    pub fn exportCsv(self: *Store, alloc: std.mem.Allocator) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const aa = arena.allocator();
        const records = try self.loadRecordsLocked(aa);

        var aw = std.Io.Writer.Allocating.init(alloc);
        errdefer aw.deinit();
        const w = &aw.writer;
        // UTF-8 BOM for Excel Chinese compatibility.
        try w.writeAll("\xEF\xBB\xBF");
        try w.writeAll("id,game_day,ts_ms,kind,mode,status,complete,team,team_number,duration_s,battle_s,event_s,shop_s,road_s,other_s,battle_count,event_count,shop_count,pass_coins,floors_cleared,fail_floor,daily_type,count,screenshot_interval_ms,mouse_action_interval_ms,floor_packs\r\n");
        for (records) |r| {
            var packs_aw = std.Io.Writer.Allocating.init(aa);
            for (r.floors, 0..) |fl, i| {
                if (i > 0) try packs_aw.writer.writeAll(" | ");
                try packs_aw.writer.print("F{d}:{s}({d:.0}s)", .{ fl.floor, fl.pack, fl.total_s });
            }
            try w.print("{d},", .{r.id});
            try writeCsvField(w, r.game_day);
            try w.print(",{d},", .{r.ts_ms});
            try writeCsvField(w, r.kind);
            try w.writeByte(',');
            try writeCsvField(w, r.mode);
            try w.writeByte(',');
            try writeCsvField(w, r.status);
            try w.print(",{s},", .{if (r.complete) "true" else "false"});
            try writeCsvField(w, r.team);
            try w.print(",{d},{d:.2},{d:.2},{d:.2},{d:.2},{d:.2},{d:.2},{d},{d},{d},{d},{d},{d},", .{
                r.team_number,
                r.duration_s,
                r.battle_s,
                r.event_s,
                r.shop_s,
                r.road_s,
                r.other_s,
                r.battle_count,
                r.event_count,
                r.shop_count,
                r.pass_coins,
                r.floors_cleared,
                r.fail_floor,
            });
            try writeCsvField(w, r.daily_type);
            try w.print(",{d},{d},{d},", .{ r.count, r.screenshot_interval_ms, r.mouse_action_interval_ms });
            try writeCsvField(w, packs_aw.written());
            try w.writeAll("\r\n");
        }
        return aw.toOwnedSlice();
    }
};

// ---------------------------------------------------------------- unit tests

test "gameDayIndex 与 05:00 UTC+8 游戏日重置边界" {
    var buf: [10]u8 = undefined;
    // 2026-12-25T20:59:59Z = 2026-12-26 04:59:59 UTC+8 -> still 2026-12-25
    const before_reset_ms: i64 = (1798232399) * 1000;
    try std.testing.expectEqualStrings("2026-12-25", gameDayString(&buf, before_reset_ms));
    // 2026-12-25T21:00:00Z = 2026-12-26 05:00:00 UTC+8 -> rolls to 2026-12-26
    const at_reset_ms: i64 = (1798232400) * 1000;
    try std.testing.expectEqualStrings("2026-12-26", gameDayString(&buf, at_reset_ms));
    // Round-trip parseEpochDay -> formatEpochDay
    const ed = parseEpochDay("2026-12-26").?;
    try std.testing.expectEqualStrings("2026-12-26", formatEpochDay(&buf, ed));
    // Week start Monday for Saturday 2026-12-26 is 2026-12-21
    const mon = weekStartEpochDay(ed);
    try std.testing.expectEqualStrings("2026-12-21", formatEpochDay(&buf, mon));
    // Year boundary: 2026-12-31T21:00:00Z = 2027-01-01 05:00:00 UTC+8
    const dec31 = parseEpochDay("2026-12-31").?;
    const new_year_ms: i64 = (dec31 * 86400 + 21 * 3600) * 1000;
    try std.testing.expectEqualStrings("2027-01-01", gameDayString(&buf, new_year_ms));
}

test "Store 追加记录、残局排除、aborted 排除通关率、中位数/近5/近10、CSV 转义与清空" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const dir = "logs/stats-unit-s1";
    std.Io.Dir.cwd().deleteTree(io, dir) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, dir) catch {};

    var s = Store.init(alloc, io, dir);
    defer s.deinit();

    const now_ms = nowWallMs(io);
    // 1. Complete cleared run (1000s)
    const id1 = try s.recordJson(
        \\{"kind":"mirror","mode":"normal","status":"cleared","complete":true,"team":"burn","team_number":2,"duration_s":1000,"battle_s":700,"event_s":50,"shop_s":100,"road_s":50,"battle_count":10,"event_count":5,"shop_count":4,"pass_coins":45,"floors_cleared":5,"floors":[{"floor":1,"pack":"钉与\"锤\",测试","total_s":200,"shop_s":20,"complete":true}],"screenshot_interval_ms":280,"mouse_action_interval_ms":180}
    );
    try std.testing.expectEqual(@as(u64, 1), id1);
    // 2. Complete cleared run (2000s)
    _ = try s.recordJson(
        \\{"kind":"mirror","mode":"hard","status":"cleared","complete":true,"team":"burn","team_number":2,"duration_s":2000,"battle_s":1400,"event_s":100,"shop_s":200,"road_s":100,"battle_count":15,"event_count":8,"shop_count":5,"pass_coins":225,"floors_cleared":5}
    );
    // 3. Incomplete cleared run (must NOT affect avg/best/worst/median)
    _ = try s.recordJson(
        \\{"kind":"mirror","mode":"normal","status":"cleared","complete":false,"team":"burn","team_number":2,"duration_s":100,"pass_coins":45,"floors_cleared":2}
    );
    // 4. Defeated run (counts in pass_rate denominator)
    _ = try s.recordJson(
        \\{"kind":"mirror","mode":"normal","status":"defeated","complete":false,"team":"poise","team_number":1,"duration_s":365,"fail_floor":2,"floors_cleared":1}
    );
    // 5. Aborted run (MUST NOT count in pass_rate denominator)
    _ = try s.recordJson(
        \\{"kind":"mirror","mode":"normal","status":"aborted","complete":false,"team":"poise","team_number":1,"duration_s":50}
    );
    // 6. Daily record
    _ = try s.recordJson(
        \\{"kind":"daily","daily_type":"exp","count":2,"duration_s":120}
    );
    _ = try s.recordJson(
        \\{"kind":"daily","daily_type":"enkephalin","count":4,"duration_s":8}
    );
    _ = now_ms;

    s.setLiveJson("{\"phase\":\"shop\",\"elapsed_s\":12,\"floor\":3}");

    const sum_raw = try s.summaryJson(alloc);
    defer alloc.free(sum_raw);
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, sum_raw, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    const m = root.get("mirror").?.object;
    try std.testing.expectEqual(@as(i64, 5), m.get("total_runs").?.integer);
    try std.testing.expectEqual(@as(i64, 3), m.get("cleared_runs").?.integer);
    try std.testing.expectEqual(@as(i64, 1), m.get("defeated_runs").?.integer);
    try std.testing.expectEqual(@as(i64, 1), m.get("aborted_runs").?.integer);
    try std.testing.expectEqual(@as(i64, 2), m.get("complete_runs").?.integer);
    const num = struct {
        fn f(v: std.json.Value) f64 {
            return switch (v) {
                .integer => |n| @floatFromInt(n),
                .float => |x| x,
                else => -1,
            };
        }
    }.f;
    // pass_rate = 3 / (3 + 1) * 100 = 75.0
    try std.testing.expectEqual(@as(f64, 75.0), num(m.get("pass_rate").?));
    // avg/median/best/worst only over complete cleared runs (1000s, 2000s)
    try std.testing.expectEqual(@as(f64, 1500.0), num(m.get("avg_s").?));
    try std.testing.expectEqual(@as(f64, 1500.0), num(m.get("median_s").?));
    try std.testing.expectEqual(@as(f64, 1000.0), num(m.get("best_s").?));
    try std.testing.expectEqual(@as(f64, 2000.0), num(m.get("worst_s").?));
    try std.testing.expectEqual(@as(f64, 1500.0), num(m.get("last5_avg_s").?));
    try std.testing.expectEqual(@as(f64, 1500.0), num(m.get("last10_avg_s").?));
    const today = root.get("today").?.object;
    try std.testing.expectEqual(@as(i64, 2), today.get("exp_count").?.integer);
    try std.testing.expectEqual(@as(i64, 4), today.get("enkephalin_count").?.integer);
    try std.testing.expectEqualStrings("shop", root.get("live").?.object.get("phase").?.string);

    const runs_hard = try s.runsJson(alloc, 10, "hard", 0);
    defer alloc.free(runs_hard);
    try std.testing.expect(std.mem.indexOf(u8, runs_hard, "\"total\":1") != null);

    const csv = try s.exportCsv(alloc);
    defer alloc.free(csv);
    try std.testing.expect(std.mem.startsWith(u8, csv, "\xEF\xBB\xBF"));
    try std.testing.expect(std.mem.indexOf(u8, csv, "\"F1:钉与\"\"锤\"\",测试(200s)\"") != null);

    try s.clear();
    const after_raw = try s.summaryJson(alloc);
    defer alloc.free(after_raw);
    try std.testing.expect(std.mem.indexOf(u8, after_raw, "\"total_runs\":0") != null);
    try std.testing.expect(std.mem.indexOf(u8, after_raw, "\"live\":null") != null);
}
