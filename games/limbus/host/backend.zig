const win32 = @import("neo_automation").win32;

/// The automation backend receives the capture buffer directly: no pipe, no
/// PNG, no base64. In the real agent this is where vision/task state runs.
pub const Frame = struct {
    pixels: [*]u8,
    width: usize,
    height: usize,
    stride: usize,
    seq: u64,
    timestamp_ms: i64,
    backend: i32,
};

pub const Stats = struct {
    lit_percent: u32,
    sampled: u64,
};

var g_frames: u64 = 0;

pub fn onFrame(frame: *const Frame) Stats {
    const total: u64 = @as(u64, @intCast(frame.width)) * @as(u64, @intCast(frame.height));
    const step: u64 = if (total > 4_000_000) total / 4_000_000 else 1;
    var lit: u64 = 0;
    var sampled: u64 = 0;
    var i: u64 = 0;
    while (i < total) : (i += step) {
        const p = frame.pixels + @as(usize, @intCast(i)) * 4;
        if (p[0] > 16 or p[1] > 16 or p[2] > 16) lit += 1;
        sampled += 1;
    }
    const percent: u32 = if (sampled == 0) 0 else @intCast(lit * 100 / sampled);

    g_frames += 1;
    if (g_frames == 1 or g_frames % 30 == 0) {
        win32.nlc_log_text("backend: full-resolution frame received; vision/task stub ran");
    }
    return .{ .lit_percent = percent, .sampled = sampled };
}
