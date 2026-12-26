const std = @import("std");
const automation = @import("neo_automation");
const limbus = @import("neo_limbus_game");
const win32 = automation.win32;
const autohost_mod = @import("automation_host.zig");

extern "kernel32" fn CreateEventW(lpEventAttributes: ?*anyopaque, bManualReset: i32, bInitialState: i32, lpName: ?[*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn SetEvent(hEvent: *anyopaque) callconv(.winapi) i32;
extern "kernel32" fn WaitForSingleObject(hHandle: *anyopaque, dwMilliseconds: u32) callconv(.winapi) u32;
extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;

const NlcFrame = win32.Frame;

var g_autohost: ?*autohost_mod.AutomationHost = null;
var g_io: ?std.Io = null;
var g_preview_event: ?*anyopaque = null;

fn wakePreviewThread() void {
    if (g_preview_event) |ev| _ = SetEvent(ev);
}

const PIPE_DEFAULT = "neo-limbus-agent";
const RING_DEFAULT = "C:\\Users\\Public\\NeoLimbus\\frame-ring.bin";
const STATE_PATH = "C:\\Users\\Public\\NeoLimbus\\agent.json";

var g_preview_on = std.atomic.Value(u32).init(0);
var g_quit = std.atomic.Value(u32).init(0);
var g_interval_ms = std.atomic.Value(u32).init(1000);
var g_frames = std.atomic.Value(u64).init(0);
var g_last_ok = std.atomic.Value(u32).init(0);
var g_start_ms: u64 = 0;

var g_user: [64]u8 = @splat(0);
var g_session: u32 = 0;
var g_token: [64]u8 = @splat(0);
var g_token_len: usize = 0;

fn log(allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const msg = allocator.print(fmt, args) catch return;
    defer allocator.free(msg);
    const z = allocator.printSentinel("{s}", .{msg}, 0) catch return;
    defer allocator.free(z);
    win32.nlc_log_text(z.ptr);
}

fn userName() []const u8 {
    for (g_user, 0..) |c, i| {
        if (c == 0) return g_user[0..i];
    }
    return g_user[0..];
}

fn jsonEscape(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var extra: usize = 0;
    for (text) |c| {
        // Control characters must be escaped: the pipe protocol is one JSON per line,
        // so a raw '\n' inside a payload string would truncate the message.
        if (c == '\\' or c == '"' or c == '\n' or c == '\r' or c == '\t') {
            extra += 1;
        } else if (c < 0x20) {
            extra += 5;
        }
    }
    var out = try allocator.alloc(u8, text.len + extra);
    var i: usize = 0;
    for (text) |c| {
        if (c == '\\' or c == '"') {
            out[i] = '\\';
            i += 1;
            out[i] = c;
            i += 1;
            continue;
        }
        if (c == '\n' or c == '\r' or c == '\t') {
            out[i] = '\\';
            i += 1;
            out[i] = switch (c) {
                '\n' => 'n',
                '\r' => 'r',
                else => 't',
            };
            i += 1;
            continue;
        }
        if (c < 0x20) {
            // Rare control chars: emit \u00XX as four ASCII chars (extra budget allows +1;
            // actual output is 6 chars vs 1, so reserve generously).
            out[i] = '\\';
            i += 1;
            out[i] = 'u';
            i += 1;
            out[i] = '0';
            i += 1;
            out[i] = '0';
            i += 1;
            out[i] = std.fmt.digitToChar(@as(u8, @intCast(c >> 4)), .lower);
            i += 1;
            out[i] = std.fmt.digitToChar(@as(u8, @intCast(c & 0xF)), .lower);
            i += 1;
            continue;
        }
        out[i] = c;
        i += 1;
    }
    return out;
}

fn sendRaw(line: []const u8) void {
    if (line.len == 0) return;
    _ = win32.nlc_pipe_write_line(line.ptr, @intCast(line.len));
}

fn sendFmt(buf: []u8, comptime fmt: []const u8, args: anytype) void {
    const line = std.fmt.bufPrint(buf, fmt, args) catch return;
    sendRaw(line);
}

fn sendError(code: []const u8, detail: []const u8) void {
    var buf: [512]u8 = undefined;
    sendFmt(&buf, "{{\"event\":\"error\",\"code\":\"{s}\",\"detail\":\"{s}\"}}", .{ code, detail });
}

fn findQuoted(line: []const u8, key: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, line, key) orelse return null;
    var i = at + key.len;
    while (i < line.len and line[i] != ':') : (i += 1) {}
    if (i >= line.len) return null;
    i += 1;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    if (i >= line.len or line[i] != '"') return null;
    i += 1;
    const start = i;
    while (i < line.len and line[i] != '"') : (i += 1) {}
    if (i >= line.len) return null;
    return line[start..i];
}

/// Extract a JSON field value as raw text: handles quoted strings (unescaping
/// basic JSON escapes into `buf`) as well as raw objects/arrays/numbers/bools.
fn extractJsonField(line: []const u8, field: []const u8, buf: []u8) ?[]const u8 {
    var needle_buf: [128]u8 = undefined;
    const needle = std.fmt.bufPrint(&needle_buf, "\"{s}\"", .{field}) catch return null;
    const at = std.mem.indexOf(u8, line, needle) orelse return null;
    var i = at + needle.len;
    while (i < line.len and line[i] != ':') : (i += 1) {}
    if (i >= line.len) return null;
    i += 1;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    if (i >= line.len) return null;
    if (line[i] == '"') {
        i += 1;
        var n: usize = 0;
        while (i < line.len and line[i] != '"') {
            if (line[i] == '\\' and i + 1 < line.len) {
                i += 1;
                if (n >= buf.len) return null;
                buf[n] = switch (line[i]) {
                    'n' => '\n',
                    'r' => '\r',
                    't' => '\t',
                    else => line[i],
                };
            } else {
                if (n >= buf.len) return null;
                buf[n] = line[i];
            }
            n += 1;
            i += 1;
        }
        return buf[0..n];
    }
    const start = i;
    while (i < line.len and line[i] != ',') : (i += 1) {
        if (line[i] == '}') break;
    }
    var end = i;
    while (end > start and (line[end - 1] == ' ' or line[end - 1] == '\t')) : (end -= 1) {}
    if (end - start > buf.len) return null;
    @memcpy(buf[0 .. end - start], line[start..end]);
    return buf[0 .. end - start];
}

fn findInt(line: []const u8, key: []const u8, fallback: u32) u32 {
    const at = std.mem.indexOf(u8, line, key) orelse return fallback;
    var i = at + key.len;
    while (i < line.len and line[i] != ':') : (i += 1) {}
    if (i >= line.len) return fallback;
    i += 1;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) : (i += 1) {}
    var value: u64 = 0;
    var digits: usize = 0;
    while (i < line.len and line[i] >= '0' and line[i] <= '9') : (i += 1) {
        value = value * 10 + (line[i] - '0');
        digits += 1;
    }
    if (digits == 0) return fallback;
    if (value > std.math.maxInt(u32)) return std.math.maxInt(u32);
    return @intCast(value);
}

fn sendJsonEscapedWithPrefix(prefix: []const u8, payload: []const u8) void {
    const alloc = std.heap.smp_allocator;
    const esc = jsonEscape(alloc, payload) catch return;
    defer alloc.free(esc);
    const line = std.fmt.allocPrint(alloc, "{{\"event\":\"{s}\",\"ok\":true,\"result\":\"{s}\"}}", .{ prefix, esc }) catch return;
    defer alloc.free(line);
    sendRaw(line);
}

fn maybeShutdownWgcIfIdle() void {
    if (g_preview_on.load(.acquire) != 0) return;
    if (g_autohost) |ah| {
        if (ah.engine.isRunning()) return;
    }
    win32.nlc_capture_trim_idle();
}

fn handleAutomationCommand(allocator: std.mem.Allocator, cmd: []const u8, line: []const u8) bool {
    if (std.mem.eql(u8, cmd, "tasks")) {
        if (g_autohost) |ah| {
            const js = ah.engine.tasksJson(allocator) catch {
                sendError("tasks", "failed to encode task list");
                return true;
            };
            defer allocator.free(js);
            sendJsonEscapedWithPrefix("tasks", js);
        } else {
            sendError("tasks", "automation host not started");
        }
        return true;
    }
    if (std.mem.eql(u8, cmd, "taskStart")) {
        if (g_autohost) |ah| {
            const id = findQuoted(line, "\"id\"") orelse findQuoted(line, "\"task\"") orelse "";
            if (id.len == 0) {
                sendError("task", "missing id");
                return true;
            }
            var opts_buf: [32768]u8 = undefined;
            const opts_json = extractJsonField(line, "options", &opts_buf) orelse
                extractJsonField(line, "config", &opts_buf) orelse "{}";
            ah.engine.startTaskJson(id, 300, opts_json) catch |err| {
                var b: [512]u8 = undefined;
                sendFmt(&b, "{{\"event\":\"taskStart\",\"ok\":false,\"error\":\"{s}\"}}", .{@errorName(err)});
                return true;
            };
            sendRaw("{\"event\":\"taskStart\",\"ok\":true}");
        } else sendError("taskStart", "automation host not started");
        return true;
    }
    if (std.mem.eql(u8, cmd, "taskStop")) {
        if (g_autohost) |ah| {
            ah.engine.stopTask();
            maybeShutdownWgcIfIdle();
            sendRaw("{\"event\":\"taskStop\",\"ok\":true}");
        } else sendError("taskStop", "automation host not started");
        return true;
    }
    if (std.mem.eql(u8, cmd, "taskStatus")) {
        if (g_autohost) |ah| {
            const js = ah.engine.statusJson(allocator) catch {
                sendError("taskStatus", "failed to encode status");
                return true;
            };
            defer allocator.free(js);
            sendJsonEscapedWithPrefix("taskStatus", js);
        } else sendError("taskStatus", "automation host not started");
        return true;
    }
    if (std.mem.eql(u8, cmd, "apiCall")) {
        if (g_autohost) |ah| {
            const method = findQuoted(line, "\"method\"") orelse "GET";
            const path = findQuoted(line, "\"path\"") orelse "/api/status";
            var body_buf: [65536]u8 = undefined;
            const body = extractJsonField(line, "body", &body_buf) orelse "";
            const res = ah.apiCall(allocator, method, path, body) catch |err| {
                var b: [512]u8 = undefined;
                sendFmt(&b, "{{\"event\":\"apiCall\",\"ok\":false,\"error\":\"{s}\"}}", .{@errorName(err)});
                return true;
            };
            defer allocator.free(res);
            sendJsonEscapedWithPrefix("apiCall", res);
        } else sendError("apiCall", "automation host not started");
        return true;
    }
    return false;
}

fn handleCommand(
    allocator: std.mem.Allocator,
    line: []const u8,
    authorized: *bool,
    pipe_name: []const u8,
    target: []const u8,
) void {
    const cmd = findQuoted(line, "\"cmd\"") orelse return;

    if (std.mem.eql(u8, cmd, "hello")) {
        const token = findQuoted(line, "\"token\"") orelse "";
        const ok = g_token_len > 0 and token.len == g_token_len and
            std.mem.eql(u8, token, g_token[0..g_token_len]);
        if (!ok) {
            sendError("auth", "bad or missing token");
            return;
        }
        authorized.* = true;
        var buf: [512]u8 = undefined;
        sendFmt(&buf, "{{\"event\":\"hello\",\"ok\":true,\"pid\":{},\"session\":{},\"user\":\"{s}\"}}",
            .{ win32.nlc_pid(), g_session, userName() });
        return;
    }

    if (!authorized.* and !std.mem.eql(u8, cmd, "ping")) {
        sendError("auth", "send hello first");
        return;
    }

    if (std.mem.eql(u8, cmd, "ping")) {
        var buf: [256]u8 = undefined;
        sendFmt(&buf, "{{\"event\":\"pong\",\"ts\":{}}}", .{win32.nlc_ticks_ms()});
        return;
    }
    if (std.mem.eql(u8, cmd, "status")) {
        var buf: [1024]u8 = undefined;
        sendFmt(&buf,
            "{{\"event\":\"status\",\"pid\":{},\"session\":{},\"user\":\"{s}\",\"pipe\":\"{s}\",\"preview\":{},\"intervalMs\":{},\"frames\":{},\"seq\":{},\"captureOk\":{},\"state\":{},\"target\":\"{s}\",\"uptimeMs\":{}}}",
            .{
                win32.nlc_pid(),
                g_session,
                userName(),
                pipe_name,
                if (g_preview_on.load(.acquire) != 0) @as(u32, 1) else @as(u32, 0),
                g_interval_ms.load(.acquire),
                g_frames.load(.monotonic),
                win32.nlc_framering_seq(),
                g_last_ok.load(.acquire),
                @as(u32, @intCast(win32.nlc_framering_state())),
                target,
                win32.nlc_ticks_ms() - g_start_ms,
            });
        return;
    }
    if (std.mem.eql(u8, cmd, "previewOn")) {
        const interval = findInt(line, "\"intervalMs\"", 1000);
        const clamped = @min(@max(interval, 100), 5000);
        g_interval_ms.store(clamped, .release);
        g_preview_on.store(1, .release);
        wakePreviewThread();
        var buf: [256]u8 = undefined;
        sendFmt(&buf, "{{\"event\":\"preview\",\"on\":true,\"intervalMs\":{}}}", .{clamped});
        return;
    }
    if (std.mem.eql(u8, cmd, "previewOff")) {
        g_preview_on.store(0, .release);
        wakePreviewThread();
        maybeShutdownWgcIfIdle();
        sendRaw("{\"event\":\"preview\",\"on\":false}");
        return;
    }
    if (handleAutomationCommand(allocator, cmd, line)) return;
    if (std.mem.eql(u8, cmd, "tap")) {
        const target_z = allocator.printSentinel("{s}", .{target}, 0) catch {
            sendError("tap", "oom");
            return;
        };
        defer allocator.free(target_z);
        const is_limbus = std.ascii.eqlIgnoreCase(target, "LimbusCompany.exe");
        var hwnd: ?*anyopaque = null;
        if (win32.wni_find_window(
            target_z.ptr,
            if (is_limbus) limbus.window_class_hint else null,
            if (is_limbus) limbus.window_title_hint else null,
            &hwnd,
        ) == 0) {
            sendError("tap", "target window not found");
            return;
        }
        const x: c_int = @intCast(findInt(line, "\"x\"", 0));
        const y: c_int = @intCast(findInt(line, "\"y\"", 0));
        const times: c_int = @intCast(findInt(line, "\"times\"", 1));
        const ok = win32.wni_tap(hwnd, x, y, times);
        var buf: [256]u8 = undefined;
        sendFmt(&buf, "{{\"event\":\"tap\",\"ok\":{s},\"x\":{},\"y\":{},\"backend\":\"{s}\"}}", .{
            if (ok != 0) "true" else "false",
            x,
            y,
            win32.getMouseBackend().name(),
        });
        return;
    }
    if (std.mem.eql(u8, cmd, "key")) {
        const target_z = allocator.printSentinel("{s}", .{target}, 0) catch {
            sendError("key", "oom");
            return;
        };
        defer allocator.free(target_z);
        const is_limbus = std.ascii.eqlIgnoreCase(target, "LimbusCompany.exe");
        var hwnd: ?*anyopaque = null;
        if (win32.wni_find_window(
            target_z.ptr,
            if (is_limbus) limbus.window_class_hint else null,
            if (is_limbus) limbus.window_title_hint else null,
            &hwnd,
        ) == 0) {
            sendError("key", "target window not found");
            return;
        }
        const vk: c_int = @intCast(findInt(line, "\"vk\"", 0x1B));
        const hold_ms: c_int = @intCast(findInt(line, "\"holdMs\"", 60));
        const ok = win32.wni_key_press(hwnd, vk, hold_ms);
        var buf: [256]u8 = undefined;
        sendFmt(&buf, "{{\"event\":\"key\",\"ok\":{s},\"vk\":{},\"backend\":\"{s}\"}}", .{
            if (ok != 0) "true" else "false",
            vk,
            win32.getKeyBackend().name(),
        });
        return;
    }
    if (std.mem.eql(u8, cmd, "wake")) {
        win32.nlc_keep_display(1);
        sendRaw("{\"event\":\"wake\",\"ok\":true}");
        return;
    }
    if (std.mem.eql(u8, cmd, "logoff")) {
        sendRaw("{\"event\":\"logoff\",\"ok\":true}");
        win32.nlc_sleep_ms(100);
        if (win32.nlc_logoff_current_session() == 0) {
            sendError("logoff", "ExitWindowsEx failed");
        }
        return;
    }
    if (std.mem.eql(u8, cmd, "quit")) {
        sendRaw("{\"event\":\"bye\"}");
        win32.nlc_sleep_ms(150);
        g_quit.store(1, .release);
        wakePreviewThread();
        return;
    }
    sendError("unknown", "unknown command");
}

fn heartbeat(frames: u64) void {
    var buf: [512]u8 = undefined;
    const on: u32 = if (g_preview_on.load(.acquire) != 0) 1 else 0;
    sendFmt(&buf,
        "{{\"event\":\"heartbeat\",\"seq\":{},\"frames\":{},\"preview\":{},\"intervalMs\":{},\"captureOk\":{},\"state\":{},\"ts\":{}}}",
        .{
            win32.nlc_framering_seq(),
            frames,
            on,
            g_interval_ms.load(.acquire),
            g_last_ok.load(.acquire),
            @as(u32, @intCast(win32.nlc_framering_state())),
            win32.nlc_ticks_ms(),
        });
}

fn previewThread(target: [:0]const u8, force_desktop: bool) void {
    var frames: u64 = 0;
    var next_capture: u64 = 0;
    var next_heartbeat: u64 = 0;
    var last_error_log: u64 = 0;
    var cached_hwnd: ?*anyopaque = null;
    var last_wgc_seq: u64 = 0;

    while (g_quit.load(.acquire) == 0) {
        const now = win32.nlc_ticks_ms();
        if (g_preview_on.load(.acquire) != 0 and now >= next_capture) {
            const interval = g_interval_ms.load(.acquire);
            next_capture = now + interval;

            var found = false;
            if (!force_desktop) {
                if (cached_hwnd) |ch| {
                    if (win32.wni_is_window(ch) != 0) {
                        found = true;
                    } else {
                        cached_hwnd = null;
                        last_wgc_seq = 0;
                    }
                }
                if (!found) {
                    var h: ?*anyopaque = null;
                    if (win32.nlc_find_process_window(target.ptr, &h) != 0) {
                        cached_hwnd = h;
                        found = true;
                    }
                }
            }
            var cf: NlcFrame = undefined;
            var new_seq: u64 = 0;
            const rc: c_int = if (found)
                win32.nlc_capture_window_ex(cached_hwnd, last_wgc_seq, &cf, &new_seq)
            else
                win32.nlc_capture_screen(&cf);

            if (rc == 2) {
                g_last_ok.store(1, .release);
            } else if (rc == 1) {
                if (found and new_seq != 0) last_wgc_seq = new_seq;
                if (cf.pixels != null) {
                    _ = win32.nlc_framering_write(&cf);
                    frames += 1;
                    g_frames.store(frames, .monotonic);
                    g_last_ok.store(1, .release);
                }
            } else {
                cached_hwnd = null;
                last_wgc_seq = 0;
                g_last_ok.store(0, .release);
                if (found) {
                    win32.nlc_framering_error("window capture failed");
                } else if (force_desktop) {
                    win32.nlc_framering_error("desktop capture failed");
                } else {
                    win32.nlc_framering_error("target window not found");
                }
                if (now - last_error_log >= 5000) {
                    last_error_log = now;
                    win32.nlc_logf("preview: capture failed target=%s found=%d", target.ptr, @as(c_int, @intFromBool(found)));
                }
            }
        }
        if (now >= next_heartbeat) {
            next_heartbeat = now + 1000;
            heartbeat(frames);
        }
        // Sleep dynamically until the next due capture or heartbeat (0ms wake on previewOn/quit).
        const after = win32.nlc_ticks_ms();
        var wake_at: u64 = next_heartbeat;
        if (g_preview_on.load(.acquire) != 0 and next_capture < wake_at) {
            wake_at = next_capture;
        }
        const wait_ms: u32 = if (wake_at > after)
            @intCast(@min(wake_at - after, 1000))
        else
            1;
        if (g_preview_event) |ev| {
            _ = WaitForSingleObject(ev, wait_ms);
        } else {
            win32.nlc_sleep_ms(wait_ms);
        }
    }
}

fn controlLoop(
    allocator: std.mem.Allocator,
    pipe_name: []const u8,
    target: []const u8,
) void {
    while (g_quit.load(.acquire) == 0) {
        if (win32.nlc_pipe_accept() == 0) {
            win32.nlc_sleep_ms(500);
            continue;
        }
        log(allocator, "pipe: client connected", .{});
        var authorized = false;
        const buf_mem = allocator.alloc(u8, 65536) catch {
            win32.nlc_pipe_disconnect();
            return;
        };
        defer allocator.free(buf_mem);
        const buf = buf_mem;
        while (g_quit.load(.acquire) == 0) {
            const n = win32.nlc_pipe_read_line(buf.ptr, @intCast(buf.len));
            if (n <= 0) break;
            const line = buf[0..@intCast(n)];
            handleCommand(allocator, line, &authorized, pipe_name, target);
        }
        g_preview_on.store(0, .release);
        maybeShutdownWgcIfIdle();
        win32.nlc_pipe_disconnect();
        log(allocator, "pipe: client disconnected", .{});
    }
}

pub fn main(init: std.process.Init) !void {
    run(init) catch |err| {
        std.debug.print("neo-limbus-agent: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;
    g_io = init.io;
    const args = try init.minimal.args.toSlice(allocator);

    var out: []const u8 = "C:\\Users\\Public\\NeoLimbus\\agent-log";
    var target: []const u8 = "LimbusCompany.exe";
    var pipe_name: []const u8 = PIPE_DEFAULT;
    var ring_name: []const u8 = RING_DEFAULT;
    var force_desktop = false;
    var game_dir: []const u8 = "C:\\Users\\Public\\NeoLimbus\\limbus";
    var http_port: u16 = 60815;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out = args[i];
        } else if (std.mem.eql(u8, args[i], "--process") and i + 1 < args.len) {
            i += 1;
            target = args[i];
        } else if (std.mem.eql(u8, args[i], "--pipe") and i + 1 < args.len) {
            i += 1;
            pipe_name = args[i];
        } else if (std.mem.eql(u8, args[i], "--ring") and i + 1 < args.len) {
            i += 1;
            ring_name = args[i];
        } else if (std.mem.eql(u8, args[i], "--game-dir") and i + 1 < args.len) {
            i += 1;
            game_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "--http-port") and i + 1 < args.len) {
            i += 1;
            http_port = std.fmt.parseInt(u16, args[i], 10) catch 60815;
        } else if (std.mem.eql(u8, args[i], "--desktop")) {
            force_desktop = true;
        }
    }

    const out_z = try allocator.printSentinel("{s}", .{out}, 0);
    defer allocator.free(out_z);
    const target_z = try allocator.printSentinel("{s}", .{target}, 0);
    defer allocator.free(target_z);
    const pipe_z = try allocator.printSentinel("{s}", .{pipe_name}, 0);
    defer allocator.free(pipe_z);
    const ring_z = try allocator.printSentinel("{s}", .{ring_name}, 0);
    defer allocator.free(ring_z);

    if (win32.nlc_init(out_z.ptr) == 0) return error.CaptureInit;
    win32.applyInputPolicy(limbus.input_policy);
    if (win32.nlc_pipe_create(pipe_z.ptr) == 0) return error.PipeCreate;
    if (win32.nlc_framering_create(ring_z.ptr, 480, 270) == 0) return error.RingCreate;

    _ = win32.nlc_session_info(g_user[0..].ptr, @intCast(g_user.len), &g_session);
    if (win32.nlc_make_token(g_token[0..].ptr, @intCast(g_token.len)) != 0) {
        g_token_len = 32;
    }

    g_start_ms = win32.nlc_ticks_ms();
    const ring_json = try jsonEscape(allocator, ring_name);
    defer allocator.free(ring_json);
    const json = try std.fmt.allocPrint(allocator,
        "{{\"pid\":{},\"session\":{},\"user\":\"{s}\",\"pipe\":\"{s}\",\"frame\":\"{s}\",\"token\":\"{s}\",\"started\":{},\"target\":\"{s}\"}}\n",
        .{ win32.nlc_pid(), g_session, userName(), pipe_name, ring_json, g_token[0..g_token_len], g_start_ms, target });
    defer allocator.free(json);
    const json_z = try allocator.printSentinel("{s}", .{json}, 0);
    defer allocator.free(json_z);
    if (win32.nlc_write_text_file(STATE_PATH, json_z.ptr) == 0) {
        log(allocator, "state: failed to write {s}", .{STATE_PATH});
    }

    log(allocator, "agent start pid={} session={} user={s} target={s} pipe={s} token={}", .{
        win32.nlc_pid(), g_session, userName(), target, pipe_name, g_token_len,
    });

    // Start embedded automation framework (HTTP on loopback, Limbus game runtime).
    const image_root = try std.fs.path.join(allocator, &.{ game_dir, "assets", "images" });
    defer allocator.free(image_root);
    const ocr_dir = if (g_io) |io_val|
        try limbus.resolveOcrDir(allocator, io_val, game_dir)
    else
        try std.fs.path.join(allocator, &.{ game_dir, "assets", "ocr" });
    defer allocator.free(ocr_dir);
    if (g_io) |io| {
        if (autohost_mod.AutomationHost.init(allocator, io, game_dir, image_root, ocr_dir, image_root, http_port)) |ah| {
            g_autohost = ah;
            log(allocator, "automation host ready port={}", .{ah.portNumber()});
        } else |err| {
            log(allocator, "automation host init failed: {s}", .{@errorName(err)});
        }
    }

    g_preview_event = CreateEventW(null, 0, 0, null);
    const thread = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, previewThread, .{ target_z, force_desktop }) catch |err| {
        log(allocator, "preview thread spawn failed: {s}", .{@errorName(err)});
        return err;
    };
    controlLoop(allocator, pipe_name, target);
    g_quit.store(1, .release);
    wakePreviewThread();
    thread.join();
    if (g_preview_event) |ev| {
        _ = CloseHandle(ev);
        g_preview_event = null;
    }

    win32.nlc_pipe_shutdown();
    win32.nlc_framering_close();
    win32.nlc_shutdown();
}
