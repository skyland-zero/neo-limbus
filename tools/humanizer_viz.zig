//! Offline trajectory visualizer for `framework/input/humanizer.zig`.
//!
//! Generates a self-contained dark-theme HTML/SVG report (default:
//! `temp/humanizer_report.html`) showing:
//! 1. Click scatter inside large/small button safe boxes + approach/overshoot curves.
//! 2. Three freshly CSPRNG-rolled personas executing identical swipes side by side.
//! 3. Battle 6-skill Catmull-Rom chain with velocity-colored segments.
//! 4. Velocity-vs-time profile, dt_ms histogram, click-hold histogram, and live
//!    Windows `wni_sleep_us` vs `Sleep(20)` timing quantization comparison.

const std = @import("std");
const automation = @import("neo_automation");
const humanizer_mod = automation.humanizer;
const win32 = automation.win32;

const win_w: i32 = 1920;
const win_h: i32 = 1080;

fn writeSvgPoint(w: *std.Io.Writer, x: f64, y: f64) !void {
    try w.print("{d:.1},{d:.1} ", .{ x, y });
}

fn speedColor(speed_px_per_ms: f64) []const u8 {
    if (speed_px_per_ms >= 3.2) return "#f97316"; // fast orange
    if (speed_px_per_ms >= 2.0) return "#facc15"; // medium yellow
    if (speed_px_per_ms >= 1.1) return "#38bdf8"; // slowing cyan
    return "#818cf8"; // corner/settle indigo
}

fn writeHistogramSvg(w: *std.Io.Writer, title: []const u8, unit: []const u8, values: []const f64, bins: usize, lo: f64, hi: f64, color: []const u8) !void {
    var counts: [40]usize = @splat(0);
    const nb = @min(bins, counts.len);
    const span = @max(1e-6, hi - lo);
    var max_c: usize = 1;
    for (values) |v| {
        const norm = std.math.clamp((v - lo) / span, 0.0, 0.9999);
        const bi: usize = @intFromFloat(norm * @as(f64, @floatFromInt(nb)));
        counts[bi] += 1;
        if (counts[bi] > max_c) max_c = counts[bi];
    }

    const svg_w: f64 = 420.0;
    const svg_h: f64 = 170.0;
    const pad_l: f64 = 28.0;
    const pad_b: f64 = 26.0;
    const plot_w = svg_w - pad_l - 12.0;
    const plot_h = svg_h - pad_b - 26.0;
    const bw = plot_w / @as(f64, @floatFromInt(nb));

    try w.print("<svg viewBox=\"0 0 {d:.0} {d:.0}\" class=\"hist\">", .{ svg_w, svg_h });
    try w.print("<text x=\"10\" y=\"16\" fill=\"#e2e8f0\" font-size=\"12\" font-weight=\"600\">{s}</text>", .{title});
    try w.print("<line x1=\"{d:.1}\" y1=\"{d:.1}\" x2=\"{d:.1}\" y2=\"{d:.1}\" stroke=\"#334155\"/>", .{ pad_l, 24.0 + plot_h, pad_l + plot_w, 24.0 + plot_h });
    for (0..nb) |i| {
        const h = plot_h * (@as(f64, @floatFromInt(counts[i])) / @as(f64, @floatFromInt(max_c)));
        const x = pad_l + @as(f64, @floatFromInt(i)) * bw + 1.0;
        const y = 24.0 + plot_h - h;
        try w.print("<rect x=\"{d:.1}\" y=\"{d:.1}\" width=\"{d:.1}\" height=\"{d:.1}\" rx=\"2\" fill=\"{s}\" opacity=\"0.88\"/>", .{ x, y, @max(1.0, bw - 2.0), h, color });
    }
    try w.print("<text x=\"{d:.1}\" y=\"{d:.1}\" fill=\"#94a3b8\" font-size=\"10\">{d:.1}{s}</text>", .{ pad_l, svg_h - 6.0, lo, unit });
    try w.print("<text x=\"{d:.1}\" y=\"{d:.1}\" fill=\"#94a3b8\" font-size=\"10\" text-anchor=\"middle\">{d:.1}{s}</text>", .{ pad_l + plot_w * 0.5, svg_h - 6.0, (lo + hi) * 0.5, unit });
    try w.print("<text x=\"{d:.1}\" y=\"{d:.1}\" fill=\"#94a3b8\" font-size=\"10\" text-anchor=\"end\">{d:.1}{s}</text>", .{ pad_l + plot_w, svg_h - 6.0, hi, unit });
    try w.writeAll("</svg>");
}

pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.smp_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(allocator);

    var out_path: []const u8 = "temp/humanizer_report.html";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        }
    }

    if (std.fs.path.dirname(out_path)) |dir| {
        if (dir.len > 0) std.Io.Dir.cwd().createDirPath(io, dir) catch {};
    }

    var h1 = humanizer_mod.Humanizer.initRandom(io, .{ .enabled = true, .preset = .fast });
    var h2 = humanizer_mod.Humanizer.initRandom(io, .{ .enabled = true, .preset = .fast });
    var h3 = humanizer_mod.Humanizer.initRandom(io, .{ .enabled = true, .preset = .fast });
    const users = [_]*humanizer_mod.Humanizer{ &h1, &h2, &h3 };
    const ucolors = [_][]const u8{ "#38bdf8", "#f472b6", "#34d399" };

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();
    const w = &aw.writer;

    try w.writeAll(
        \\<!doctype html>
        \\<html lang="zh-CN"><head><meta charset="utf-8"/>
        \\<title>Neo Limbus 拟人化轨迹可视化报告</title>
        \\<style>
        \\body{margin:0;padding:24px;background:#0b1120;color:#e2e8f0;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
        \\h1{margin:0 0 6px;font-size:22px}h2{margin:0 0 10px;font-size:15px;color:#cbd5e1}
        \\.sub{color:#94a3b8;font-size:13px;margin-bottom:20px}
        \\.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(460px,1fr));gap:16px}
        \\.card{background:#111827;border:1px solid #1e293b;border-radius:12px;padding:16px}
        \\.card svg{width:100%;height:auto;background:#020617;border-radius:8px;border:1px solid #1e293b}
        \\.hist-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(320px,1fr));gap:12px}
        \\table{width:100%;border-collapse:collapse;font-size:12px;margin-top:10px}
        \\th,td{padding:6px 8px;border-bottom:1px solid #1e293b;text-align:left;font-variant-numeric:tabular-nums}
        \\th{color:#94a3b8;font-weight:500}.dot{display:inline-block;width:9px;height:9px;border-radius:50%;margin-right:6px}
        \\</style></head><body>
        \\<h1>Neo Limbus 拟人化滑动与点击报告</h1>
        \\<div class="sub">展示单次启动随机手部画像（千人千面）、安全框高斯落点、贝塞尔过冲曲线、技能圆角连线与高精度定时器对比</div>
        \\<div class="grid">
    );

    // Panel 1: Click scatter + approach curves
    try w.writeAll("<div class=\"card\"><h2>1. 按钮安全框落点热力 &amp; 接近/过冲轨迹（200 次点击 × 2）</h2>");
    try w.writeAll("<svg viewBox=\"0 0 640 360\">");
    // Large button (220x64 centered at 450, 120) and small button (48x32 centered at 480, 265)
    try w.writeAll("<rect x=\"340\" y=\"88\" width=\"220\" height=\"64\" rx=\"6\" fill=\"none\" stroke=\"#475569\" stroke-dasharray=\"5 3\"/>");
    try w.writeAll("<rect x=\"373\" y=\"97.6\" width=\"154\" height=\"44.8\" rx=\"4\" fill=\"rgba(56,189,248,0.06)\" stroke=\"#38bdf8\" stroke-width=\"1\"/>");
    try w.writeAll("<text x=\"342\" y=\"81\" fill=\"#94a3b8\" font-size=\"10\">大按钮 220×64（内缩 ±35% 安全框）</text>");
    try w.writeAll("<rect x=\"456\" y=\"249\" width=\"48\" height=\"32\" rx=\"4\" fill=\"none\" stroke=\"#475569\" stroke-dasharray=\"4 2\"/>");
    try w.writeAll("<rect x=\"463.2\" y=\"253.8\" width=\"33.6\" height=\"22.4\" rx=\"3\" fill=\"rgba(244,114,182,0.08)\" stroke=\"#f472b6\" stroke-width=\"1\"/>");
    try w.writeAll("<text x=\"420\" y=\"242\" fill=\"#94a3b8\" font-size=\"10\">小按钮 48×32</text>");

    var hold_samples: [400]f64 = undefined;
    for (0..200) |k| {
        const pt = h1.sampleTargetPoint(450, 120, 220, 64, 1.0, true, 640, 360);
        try w.print("<circle cx=\"{d}\" cy=\"{d}\" r=\"2\" fill=\"#38bdf8\" opacity=\"0.55\"/>", .{ pt.x, pt.y });
        const cp = h1.planClick(false, 1, 1.0, pt.x, pt.y, 220, 64, 640, 360);
        hold_samples[k] = @as(f64, @floatFromInt(cp.slice()[0].hold_us)) / 1000.0;
    }
    for (0..200) |k| {
        const pt = h1.sampleTargetPoint(480, 265, 48, 32, 1.0, true, 640, 360);
        try w.print("<circle cx=\"{d}\" cy=\"{d}\" r=\"2\" fill=\"#f472b6\" opacity=\"0.65\"/>", .{ pt.x, pt.y });
        const cp = h1.planClick(false, 1, 1.0, pt.x, pt.y, 48, 32, 640, 360);
        hold_samples[200 + k] = @as(f64, @floatFromInt(cp.slice()[0].hold_us)) / 1000.0;
    }

    // 12 approach trajectories (force higher overshoot visibility on 3 of them)
    for (0..12) |k| {
        const saved = h1.persona.overshoot_rate;
        if (k < 3) h1.persona.overshoot_rate = 1.0;
        const tgt = h1.sampleTargetPoint(450, 120, 220, 64, 1.0, true, 640, 360);
        const start_y: i32 = @intCast(60 + k * 23);
        const mv = h1.planMove(50, start_y, tgt.x, tgt.y, 220.0, 640, 360);
        h1.persona.overshoot_rate = saved;
        try w.print("<polyline fill=\"none\" stroke=\"{s}\" stroke-width=\"1.4\" opacity=\"0.78\" points=\"", .{if (k < 3) "#f97316" else "#60a5fa"});
        try writeSvgPoint(w, 50.0, @floatFromInt(start_y));
        for (mv.slice()) |s| try writeSvgPoint(w, @floatFromInt(s.x), @floatFromInt(s.y));
        try w.writeAll("\"/>");
    }
    try w.writeAll("<text x=\"12\" y=\"346\" fill=\"#94a3b8\" font-size=\"10\">橙线 = 过冲回拉（Overshoot） · 蓝线 = 快速最小加加速度弧线</text></svg></div>");

    // Panel 2: 3 independent users side-by-side
    try w.writeAll("<div class=\"card\"><h2>2. 三位随机用户画像对比（相同起终点滑动）</h2>");
    try w.writeAll("<svg viewBox=\"0 0 640 360\">");
    try w.writeAll("<text x=\"70\" y=\"36\" fill=\"#94a3b8\" font-size=\"10\">scroll_list</text>");
    try w.writeAll("<text x=\"260\" y=\"36\" fill=\"#94a3b8\" font-size=\"10\">drag_card（横向自然偏）</text>");
    try w.writeAll("<text x=\"460\" y=\"36\" fill=\"#94a3b8\" font-size=\"10\">drag_map</text>");

    var dt_samples: [512]f64 = undefined;
    var dt_count: usize = 0;
    var vel_times: [256]f64 = undefined;
    var vel_vals: [256]f64 = undefined;
    var vel_count: usize = 0;

    for (users, 0..) |u, ui| {
        const col = ucolors[ui];
        const sw1 = u.planSwipe(110, 310, 110, 65, .scroll_list, 300, 140, 1.0, 640, 360);
        try w.print("<polyline fill=\"none\" stroke=\"{s}\" stroke-width=\"2.1\" opacity=\"0.85\" points=\"", .{col});
        try writeSvgPoint(w, @floatFromInt(sw1.start_x), @floatFromInt(sw1.start_y));
        for (sw1.steps.slice()) |s| try writeSvgPoint(w, @floatFromInt(s.x), @floatFromInt(s.y));
        try w.writeAll("\"/>");

        const sw2 = u.planSwipe(315, 70, 315, 310, .drag_card, 400, 0, 1.0, 640, 360);
        try w.print("<polyline fill=\"none\" stroke=\"{s}\" stroke-width=\"2.1\" opacity=\"0.85\" points=\"", .{col});
        try writeSvgPoint(w, @floatFromInt(sw2.start_x), @floatFromInt(sw2.start_y));
        for (sw2.steps.slice()) |s| try writeSvgPoint(w, @floatFromInt(s.x), @floatFromInt(s.y));
        try w.writeAll("\"/>");

        const sw3 = u.planSwipe(430, 290, 600, 90, .drag_map, 450, 500, 1.0, 640, 360);
        try w.print("<polyline fill=\"none\" stroke=\"{s}\" stroke-width=\"2.1\" opacity=\"0.85\" points=\"", .{col});
        try writeSvgPoint(w, @floatFromInt(sw3.start_x), @floatFromInt(sw3.start_y));
        for (sw3.steps.slice()) |s| try writeSvgPoint(w, @floatFromInt(s.x), @floatFromInt(s.y));
        try w.writeAll("\"/>");

        // Record dt & velocity samples from user 0's long drag and move.
        if (ui == 0) {
            for (sw1.steps.slice()) |s| {
                if (dt_count < dt_samples.len) {
                    dt_samples[dt_count] = @as(f64, @floatFromInt(s.dt_us)) / 1000.0;
                    dt_count += 1;
                }
            }
            for (sw2.steps.slice()) |s| {
                if (dt_count < dt_samples.len) {
                    dt_samples[dt_count] = @as(f64, @floatFromInt(s.dt_us)) / 1000.0;
                    dt_count += 1;
                }
            }
            for (sw3.steps.slice()) |s| {
                if (dt_count < dt_samples.len) {
                    dt_samples[dt_count] = @as(f64, @floatFromInt(s.dt_us)) / 1000.0;
                    dt_count += 1;
                }
            }
            const mv = u.planMove(120, 540, 1220, 420, 90.0, win_w, win_h);
            var px: f64 = 120.0;
            var py: f64 = 540.0;
            var t_ms: f64 = 0.0;
            for (mv.slice()) |s| {
                const dt_ms = @max(0.5, @as(f64, @floatFromInt(s.dt_us)) / 1000.0);
                const d = std.math.hypot(@as(f64, @floatFromInt(s.x)) - px, @as(f64, @floatFromInt(s.y)) - py);
                t_ms += dt_ms;
                if (vel_count < vel_vals.len) {
                    vel_times[vel_count] = t_ms;
                    vel_vals[vel_count] = d / dt_ms;
                    vel_count += 1;
                }
                px = @floatFromInt(s.x);
                py = @floatFromInt(s.y);
            }
        }
    }
    try w.writeAll("</svg>");
    try w.writeAll("<table><thead><tr><th>画像</th><th>手速</th><th>弧偏</th><th>弧幅</th><th>过冲率</th><th>点击均值</th><th>微颤Hz</th><th>采样Hz</th></tr></thead><tbody>");
    for (users, 0..) |u, ui| {
        const p = u.persona;
        try w.print(
            "<tr><td><span class=\"dot\" style=\"background:{s}\"></span>#{X:0>6}</td><td>×{d:.3}</td><td>{d:.3}</td><td>{d:.3}</td><td>{d:.1}%</td><td>{d:.1}ms</td><td>{d:.2}</td><td>{d:.0}</td></tr>",
            .{ ucolors[ui], p.id & 0x00FF_FFFF, p.speed_factor, p.arc_bias, p.arc_amp, p.overshoot_rate * 100.0, p.click_hold_mean_ms, p.tremor_freq_hz, p.sample_hz },
        );
    }
    try w.writeAll("</tbody></table></div>");

    // Panel 3: Battle 6-skill zigzag chain with velocity heat color
    try w.writeAll("<div class=\"card\"><h2>3. 战斗 6 技能上下排连线（Catmull-Rom 圆角样条 + 2/3 幂律弯道减速）</h2>");
    try w.writeAll("<svg viewBox=\"0 0 640 280\">");
    const wps = [_]i32{ 90, 195, 190, 90, 290, 195, 390, 90, 490, 195, 565, 90 };
    // Raw linear reference
    try w.writeAll("<polyline fill=\"none\" stroke=\"#334155\" stroke-width=\"1.2\" stroke-dasharray=\"5 4\" points=\"");
    for (0..6) |k| try writeSvgPoint(w, @floatFromInt(wps[k * 2]), @floatFromInt(wps[k * 2 + 1]));
    try w.writeAll("\"/>");
    const link = h1.planDragLink(&wps, 1.0, 640, 280);
    var lx: f64 = @floatFromInt(link.start_x);
    var ly: f64 = @floatFromInt(link.start_y);
    for (link.steps.slice()) |s| {
        const dt_ms = @max(0.5, @as(f64, @floatFromInt(s.dt_us)) / 1000.0);
        const sx: f64 = @floatFromInt(s.x);
        const sy: f64 = @floatFromInt(s.y);
        const sp = std.math.hypot(sx - lx, sy - ly) / dt_ms;
        try w.print("<line x1=\"{d:.1}\" y1=\"{d:.1}\" x2=\"{d:.1}\" y2=\"{d:.1}\" stroke=\"{s}\" stroke-width=\"2.6\" stroke-linecap=\"round\"/>", .{ lx, ly, sx, sy, speedColor(sp) });
        lx = sx;
        ly = sy;
    }
    for (0..6) |k| {
        try w.print("<circle cx=\"{d}\" cy=\"{d}\" r=\"18\" fill=\"rgba(255,255,255,0.03)\" stroke=\"#64748b\"/>", .{ wps[k * 2], wps[k * 2 + 1] });
        try w.print("<circle cx=\"{d}\" cy=\"{d}\" r=\"3\" fill=\"#e2e8f0\"/>", .{ wps[k * 2], wps[k * 2 + 1] });
    }
    try w.writeAll("<text x=\"12\" y=\"266\" fill=\"#94a3b8\" font-size=\"10\">虚线 = 旧直线 · 颜色表示速度：橙(快) → 黄 → 青 → 紫(过弯减速)</text></svg></div>");

    // Panel 4: Velocity profile SVG
    try w.writeAll("<div class=\"card\"><h2>4. 长距快移速度曲线（非对称加速快 / 减速慢）</h2>");
    try w.writeAll("<svg viewBox=\"0 0 640 280\">");
    var max_t: f64 = 1.0;
    var max_v: f64 = 1.0;
    for (0..vel_count) |k| {
        if (vel_times[k] > max_t) max_t = vel_times[k];
        if (vel_vals[k] > max_v) max_v = vel_vals[k];
    }
    try w.writeAll("<line x1=\"40\" y1=\"240\" x2=\"616\" y2=\"240\" stroke=\"#334155\"/>");
    try w.writeAll("<line x1=\"40\" y1=\"30\" x2=\"40\" y2=\"240\" stroke=\"#334155\"/>");
    try w.writeAll("<polyline fill=\"none\" stroke=\"#38bdf8\" stroke-width=\"2.4\" points=\"");
    for (0..vel_count) |k| {
        const x = 40.0 + (vel_times[k] / max_t) * 576.0;
        const y = 240.0 - (vel_vals[k] / max_v) * 200.0;
        try writeSvgPoint(w, x, y);
    }
    try w.writeAll("\"/>");
    try w.print("<text x=\"42\" y=\"22\" fill=\"#94a3b8\" font-size=\"10\">峰值 {d:.2} px/ms · 总时长 {d:.0} ms</text>", .{ max_v, max_t });
    try w.print("<text x=\"616\" y=\"258\" fill=\"#94a3b8\" font-size=\"10\" text-anchor=\"end\">{d:.0} ms</text></svg></div>", .{max_t});

    try w.writeAll("</div>"); // close top grid

    // Histograms row + live Windows sleep benchmark
    try w.writeAll("<div class=\"card\" style=\"margin-top:16px\"><h2>5. 时序统计分布与高精度定时器对比</h2><div class=\"hist-grid\">");
    try writeHistogramSvg(w, "规划步进间隔 dt (ms)", "ms", dt_samples[0..dt_count], 20, 2.0, 18.0, "#38bdf8");
    try writeHistogramSvg(w, "点击按住时长分布 (ms)", "ms", &hold_samples, 20, 25.0, 110.0, "#f472b6");

    if (@import("builtin").os.tag == .windows) {
        var hr_ms: [40]f64 = undefined;
        var win_sleep_ms: [40]f64 = undefined;
        for (0..40) |k| {
            const t0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
            win32.wni_sleep_us(7000);
            const t1 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
            hr_ms[k] = @as(f64, @floatFromInt(t1 - t0)) / 1_000_000.0;
        }
        for (0..40) |k| {
            const t0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
            win32.nlc_sleep_ms(20);
            const t1 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
            win_sleep_ms[k] = @as(f64, @floatFromInt(t1 - t0)) / 1_000_000.0;
        }
        try writeHistogramSvg(w, "实测 wni_sleep_us(7000) 耗时", "ms", &hr_ms, 18, 5.0, 14.0, "#34d399");
        try writeHistogramSvg(w, "实测传统 Sleep(20) 量化耗时", "ms", &win_sleep_ms, 18, 15.0, 38.0, "#f97316");
    }

    try w.writeAll("</div></div></body></html>\n");

    const file = try std.Io.Dir.cwd().createFile(io, out_path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, aw.written());
    std.debug.print("humanizer report written to {s} ({d} bytes)\n", .{ out_path, aw.written().len });
}
