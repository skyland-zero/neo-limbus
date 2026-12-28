//! SSE 事件面：订阅引擎事件枢纽。
//!
//! 行为：
//!   - 每次连接先补发一帧当前 status 快照（不带 id:，不推进补发游标），保证晚加入/重连客户端总能拿到最新状态；
//!   - 无 Last-Event-ID：从枢纽尾部增量推送；
//!   - 带 Last-Event-ID：从该序号之后补发；早于缓冲窗口或超前（后端实例重启后事件 id 归零）时从保留窗口最早事件开始；
//!   - 空闲时每 5 秒一帧 `: hb` 心跳；写失败（客户端断开）即退出。
//! 实现：每连接一线程等待事件条件变量（1s 超时用于心跳），事件到达立即转发；慢客户端只堵自己。

const std = @import("std");
const engine_mod = @import("../engine/engine.zig");

/// 计算本次 SSE/WS 连接的起始事件游标（返回后可收到 id > 返回值的事件）。
/// - `last_event_id == null`：只要实时尾部（不补发历史）；
/// - 请求游标落在当前实例范围之前（已被环形缓冲淘汰）或超过最新 id（上一实例的陈旧游标）：
///   从保留窗口最早事件开始，避免旧游标把新实例的事件全部过滤。
pub fn resolveCursor(last_event_id: ?u64, oldest: u64, latest: u64) u64 {
    const oldest_eff = if (oldest > 0) oldest else latest +| 1;
    const floor: u64 = if (oldest_eff > 1) oldest_eff - 1 else 0;
    const requested = last_event_id orelse return latest;
    if (requested > latest) return floor;
    if (requested < floor) return floor;
    return requested;
}

fn flushBoth(body: *std.http.BodyWriter) !void {
    // 三级缓冲：body.writer 先排空成 chunk 帧到协议缓冲，
    // 再 body.flush() 把协议缓冲刷到 socket。顺序不能反。
    try body.writer.flush();
    try body.flush();
}

pub fn handle(eng: *engine_mod.Engine, body: *std.http.BodyWriter, last_event_id: ?u64, frames_enabled: bool) !void {
    // SSE 默认只推日志/状态事件；显式 ?frames=1 才订阅实时画面帧。
    if (frames_enabled) eng.addFrameConsumer();
    defer if (frames_enabled) eng.removeFrameConsumer();
    const alloc = std.heap.smp_allocator;

    const latest = eng.lastEventId();
    const oldest = eng.oldestEventId();
    var cursor: u64 = resolveCursor(last_event_id, oldest, latest);

    // 每次连接都先补发当前 status 快照（不带 id，不推进游标）：
    // 事件环里可能早已没有任务启动 status（被日志挤出），只靠补发历史会让 UI 永远停在旧状态。
    if (eng.statusEventJson(alloc)) |data| {
        defer alloc.free(data);
        try body.writer.print("event: status\ndata: {s}\n\n", .{data});
    } else |_| {
        try body.writer.writeAll("event: status\ndata: {\"kind\":\"status\"}\n\n");
    }
    try flushBoth(body);

    var last_write_ms: i64 = @intCast(@divTrunc(std.Io.Timestamp.now(eng.io, .awake).toNanoseconds(), 1_000_000));
    while (true) {
        const now_before_ms: i64 = @intCast(@divTrunc(std.Io.Timestamp.now(eng.io, .awake).toNanoseconds(), 1_000_000));
        const rem_ms: i64 = @max(@as(i64, 1), 5000 - (now_before_ms - last_write_ms));
        if (eng.waitEventAfterFiltered(cursor, alloc, @intCast(rem_ms), frames_enabled, true)) |maybe| {
            if (maybe) |ev| {
                defer alloc.free(ev.data);
                cursor = ev.id;
                try body.writer.print("id: {d}\nevent: {s}\ndata: {s}\n\n", .{ ev.id, ev.event, ev.data });
                try flushBoth(body);
                last_write_ms = @intCast(@divTrunc(std.Io.Timestamp.now(eng.io, .awake).toNanoseconds(), 1_000_000));
                continue;
            }
        } else |_| {
            return;
        }
        const now_ms: i64 = @intCast(@divTrunc(std.Io.Timestamp.now(eng.io, .awake).toNanoseconds(), 1_000_000));
        if (now_ms - last_write_ms >= 5000) {
            try body.writer.writeAll(": hb\n\n");
            try flushBoth(body);
            last_write_ms = now_ms;
        }
    }
}

test "resolveCursor 处理首事件、落后窗口与跨实例陈旧游标" {
    const t = std.testing;
    // 空事件环：0 游标必须能收到第一条事件 id=1
    try t.expectEqual(@as(u64, 0), resolveCursor(null, 1, 0));
    try t.expectEqual(@as(u64, 0), resolveCursor(0, 1, 0));
    try t.expectEqual(@as(u64, 0), resolveCursor(1, 1, 0));
    // 正常窗口
    try t.expectEqual(@as(u64, 10), resolveCursor(null, 1, 10));
    try t.expectEqual(@as(u64, 5), resolveCursor(5, 1, 10));
    try t.expectEqual(@as(u64, 0), resolveCursor(0, 1, 10));
    // 超前游标（上一实例遗留）从窗口起点重放
    try t.expectEqual(@as(u64, 0), resolveCursor(11, 1, 10));
    try t.expectEqual(@as(u64, 403), resolveCursor(999999, 404, 915));
    // 已被环形缓冲淘汰的旧游标也从窗口起点重放
    try t.expectEqual(@as(u64, 403), resolveCursor(1, 404, 915));
    try t.expectEqual(@as(u64, 700), resolveCursor(700, 404, 915));
    try t.expectEqual(@as(u64, 915), resolveCursor(null, 404, 915));
}
