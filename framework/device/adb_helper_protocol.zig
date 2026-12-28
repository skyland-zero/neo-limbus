//! Neo Automation ADB helper wire protocol (NEOA v3).
//!
//! All integers are little-endian. The helper is launched as an app_process
//! service and reached through `adb forward tcp:<port> localabstract:<socket>`.
//!
//! Hello (helper -> host, 52 bytes):
//!   magic "NEOA" (4), version u16, mode u8, reserved u8,
//!   display_id i32, width u32, height u32, dex_sha256 [32]
//! Command (host -> helper):
//!   opcode u8, followed by a fixed payload or u32-length-prefixed string
//! Response (helper -> host):
//!   status u8, opcode u8, reserved u16, then payload

const std = @import("std");

pub const magic = "NEOA";
pub const version: u16 = 3;
pub const hello_len: usize = 52;
pub const dex_hash_len: usize = 32;
pub const response_header_len: usize = 4;

pub const mode_foreground: u8 = 0;
pub const mode_offscreen: u8 = 1;

pub const op_capture: u8 = 1;
pub const op_tap: u8 = 2;
pub const op_swipe: u8 = 3;
pub const op_touch_down: u8 = 4;
pub const op_touch_move: u8 = 5;
pub const op_touch_up: u8 = 6;
pub const op_key: u8 = 7;
pub const op_text: u8 = 8;
pub const op_launch: u8 = 9;
pub const op_stop: u8 = 10;
pub const op_foreground: u8 = 11;
pub const op_ping: u8 = 12;
pub const op_shutdown: u8 = 13;
pub const op_wake: u8 = 14;
pub const op_keep_awake: u8 = 15;

pub const status_ok: u8 = 0;
pub const status_error: u8 = 1;
pub const status_no_frame: u8 = 2;

pub const max_text_bytes: u32 = 4096;
pub const max_package_bytes: u32 = 256;
pub const max_jpeg_bytes: u32 = 32 << 20;

pub const Hello = struct {
    version: u16,
    mode: u8,
    display_id: i32,
    width: u32,
    height: u32,
    dex_hash: [dex_hash_len]u8,
};

pub const Error = error{
    BadHello,
    UnsupportedVersion,
    BadFrame,
    BadResponse,
};

pub const ResponseHeader = struct {
    status: u8,
    opcode: u8,
};

pub fn parseHello(buf: []const u8) Error!Hello {
    if (buf.len != hello_len) return error.BadHello;
    if (!std.mem.eql(u8, buf[0..4], magic)) return error.BadHello;
    const ver = std.mem.readInt(u16, buf[4..6], .little);
    if (ver != version) return error.UnsupportedVersion;
    const mode = buf[6];
    if (mode != mode_foreground and mode != mode_offscreen) return error.BadHello;
    const display_id = std.mem.readInt(i32, buf[8..12], .little);
    const width = std.mem.readInt(u32, buf[12..16], .little);
    const height = std.mem.readInt(u32, buf[16..20], .little);
    if (width == 0 or height == 0 or width > 8192 or height > 8192) return error.BadHello;
    var dex_hash: [dex_hash_len]u8 = undefined;
    @memcpy(&dex_hash, buf[20..52]);
    return .{
        .version = ver,
        .mode = mode,
        .display_id = display_id,
        .width = width,
        .height = height,
        .dex_hash = dex_hash,
    };
}

pub fn encodeHello(hello: Hello) [hello_len]u8 {
    var buf: [hello_len]u8 = @splat(0);
    @memcpy(buf[0..4], magic);
    std.mem.writeInt(u16, buf[4..6], hello.version, .little);
    buf[6] = hello.mode;
    buf[7] = 0;
    std.mem.writeInt(i32, buf[8..12], hello.display_id, .little);
    std.mem.writeInt(u32, buf[12..16], hello.width, .little);
    std.mem.writeInt(u32, buf[16..20], hello.height, .little);
    @memcpy(buf[20..52], &hello.dex_hash);
    return buf;
}

pub fn parseResponseHeader(buf: []const u8) Error!ResponseHeader {
    if (buf.len < response_header_len) return error.BadResponse;
    const status = buf[0];
    if (status > status_no_frame) return error.BadResponse;
    return .{ .status = status, .opcode = buf[1] };
}

pub fn putU16(w: *std.Io.Writer, value: u16) !void {
    var buf: [2]u8 = undefined;
    std.mem.writeInt(u16, &buf, value, .little);
    try w.writeAll(&buf);
}

pub fn putI32(w: *std.Io.Writer, value: i32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(i32, &buf, value, .little);
    try w.writeAll(&buf);
}

pub fn putU32(w: *std.Io.Writer, value: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, value, .little);
    try w.writeAll(&buf);
}

pub fn putU64(w: *std.Io.Writer, value: u64) !void {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, value, .little);
    try w.writeAll(&buf);
}

pub fn putF32(w: *std.Io.Writer, value: f32) !void {
    try putU32(w, @bitCast(value));
}

pub fn getI32(buf: []const u8) i32 {
    return std.mem.readInt(i32, buf[0..4], .little);
}

pub fn getU32(buf: []const u8) u32 {
    return std.mem.readInt(u32, buf[0..4], .little);
}

pub fn getU64(buf: []const u8) u64 {
    return std.mem.readInt(u64, buf[0..8], .little);
}

test "hello 编解码回环" {
    const hello = Hello{
        .version = version,
        .mode = mode_offscreen,
        .display_id = 42,
        .width = 1920,
        .height = 1080,
        .dex_hash = @splat(0xAB),
    };
    const raw = encodeHello(hello);
    const parsed = try parseHello(&raw);
    try std.testing.expectEqual(hello, parsed);
}

test "hello 拒绝错误魔数与未知版本" {
    var raw: [hello_len]u8 = @splat(0);
    @memcpy(raw[0..4], "NOPE");
    try std.testing.expectError(error.BadHello, parseHello(&raw));

    @memcpy(raw[0..4], magic);
    std.mem.writeInt(u16, raw[4..6], 99, .little);
    try std.testing.expectError(error.UnsupportedVersion, parseHello(&raw));
}

test "响应头状态校验" {
    try std.testing.expectEqual(
        ResponseHeader{ .status = status_ok, .opcode = op_capture },
        try parseResponseHeader(&.{ status_ok, op_capture, 0, 0 }),
    );
    try std.testing.expectError(
        error.BadResponse,
        parseResponseHeader(&.{ 9, op_capture, 0, 0 }),
    );
}
