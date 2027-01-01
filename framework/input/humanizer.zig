//! Pure-Zig humanized mouse & touch input planner.
//!
//! Zero C/Win32 dependencies so unit tests run standalone and both Windows
//! desktop/child-session input and MuMu emulator touch input share the exact
//! same stochastic motor model.
//!
//! Architecture:
//! - L1 PersonaProfile: freshly sampled from OS CSPRNG (`io.random`) on every
//!   launch (never persisted to disk) or on explicit `reroll()`, giving each
//!   run distinct speed, wrist arc bias/amplitude, overshoot tendency, hold
//!   duration distribution, physiological tremor frequency, sample rate, rhythm
//!   tempo, and blank-area anchor.
//! - L2 Session drift: mean-reverting Ornstein-Uhlenbeck walk slowly varying
//!   effective speed around 1.0 during a run, plus rare natural micro-pauses.
//! - L3 Per-action stochasticity: truncated Gaussian / log-normal timing,
//!   bounded Gaussian hit points inside target safe boxes, asymmetric Bezier
//!   trajectories with skewed minimum-jerk velocity profile, conditional
//!   overshoot correction, endpoint-windowed physiological tremor, rounded
//!   Catmull-Rom skill-chain splines with 2/3 power-law corner slowdown, and
//!   jittered per-step intervals.

const std = @import("std");
const builtin = @import("builtin");

extern "kernel32" fn GetEnvironmentVariableW(
    lpName: [*:0]const u16,
    lpBuffer: ?[*]u16,
    nSize: u32,
) u32;

fn getEnvAlloc(allocator: std.mem.Allocator, name: []const u8) ?[]u8 {
    if (builtin.os.tag != .windows) return null;
    const name16 = std.unicode.utf8ToUtf16LeAllocZ(allocator, name) catch return null;
    defer allocator.free(name16);
    var stack_buf: [256]u16 = undefined;
    const n = GetEnvironmentVariableW(name16.ptr, &stack_buf, stack_buf.len);
    if (n == 0 or n >= stack_buf.len) return null;
    return std.unicode.utf16LeToUtf8Alloc(allocator, stack_buf[0..n]) catch null;
}

pub const Preset = enum {
    fast,
    balanced,
    relaxed,

    pub fn name(self: Preset) []const u8 {
        return switch (self) {
            .fast => "fast",
            .balanced => "balanced",
            .relaxed => "relaxed",
        };
    }

    pub fn fromStr(s: []const u8) ?Preset {
        if (std.ascii.eqlIgnoreCase(s, "fast")) return .fast;
        if (std.ascii.eqlIgnoreCase(s, "balanced")) return .balanced;
        if (std.ascii.eqlIgnoreCase(s, "relaxed")) return .relaxed;
        return null;
    }

    pub fn speedMult(self: Preset) f64 {
        return switch (self) {
            .fast => 1.0,
            .balanced => 1.35,
            .relaxed => 1.70,
        };
    }
};

pub const Config = struct {
    enabled: bool = true,
    preset: Preset = .fast,
    click_hold_override_ms: ?f64 = null,

    pub fn fromEnv(allocator: std.mem.Allocator) Config {
        var cfg: Config = .{};
        if (getEnvAlloc(allocator, "AUTOMATION_HUMAN_INPUT")) |v| {
            defer allocator.free(v);
            if (parseBoolEnv(v)) |b| cfg.enabled = b;
        }
        if (getEnvAlloc(allocator, "AUTOMATION_HUMAN_PRESET")) |v| {
            defer allocator.free(v);
            if (Preset.fromStr(v)) |p| cfg.preset = p;
        }
        return cfg;
    }

    pub fn hasEnvEnabled(allocator: std.mem.Allocator) bool {
        const v = getEnvAlloc(allocator, "AUTOMATION_HUMAN_INPUT") orelse return false;
        allocator.free(v);
        return true;
    }

    pub fn hasEnvPreset(allocator: std.mem.Allocator) bool {
        const v = getEnvAlloc(allocator, "AUTOMATION_HUMAN_PRESET") orelse return false;
        allocator.free(v);
        return true;
    }
};

fn parseBoolEnv(raw: []const u8) ?bool {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.eql(u8, s, "0") or std.ascii.eqlIgnoreCase(s, "false") or std.ascii.eqlIgnoreCase(s, "off")) return false;
    if (std.mem.eql(u8, s, "1") or std.ascii.eqlIgnoreCase(s, "true") or std.ascii.eqlIgnoreCase(s, "on")) return true;
    return null;
}

pub const PersonaProfile = struct {
    /// Non-zero random 24-bit ID (displayed as 6 uppercase hex digits).
    id: u32,
    /// Personal base hand speed factor (lower = faster). Fast tier base: [0.62, 0.80].
    speed_factor: f64,
    /// Wrist natural curve directional bias in [-0.18, +0.18].
    arc_bias: f64,
    /// Personal curve amplitude factor in [0.06, 0.16].
    arc_amp: f64,
    /// Probability of slight overshoot + correction on moves > 220px.
    overshoot_rate: f64,
    /// Median click hold duration (ms) for log-normal sampling in [115, 150].
    click_hold_mean_ms: f64,
    /// Log-normal spread for click hold duration in [0.16, 0.26].
    click_hold_sigma: f64,
    /// Finger/mouse micro-drift amplitude (px) during press in [0.3, 1.8].
    click_drift_amp: f64,
    /// Preferred micro-drift angle in [0, 2*pi).
    click_drift_angle: f64,
    /// Physiological tremor frequency (Hz) in [7.5, 12.5].
    tremor_freq_hz: f64,
    /// Physiological tremor amplitude (px) in [0.2, 0.8].
    tremor_amp: f64,
    /// Initial tremor phase in [0, 2*pi).
    tremor_phase: f64,
    /// Nominal movement sampling frequency (Hz) in [110, 220].
    sample_hz: f64,
    /// Personal multi-click / inter-action tempo multiplier in [0.72, 0.98].
    rhythm_tempo: f64,
    /// Preferred blank-area resting anchor (normalized x) in [0.008, 0.024].
    blank_anchor_x: f64,
    /// Preferred blank-area resting anchor (normalized y) in [0.008, 0.022].
    blank_anchor_y: f64,
};

pub const Point = struct {
    x: i32,
    y: i32,
};

pub const Step = struct {
    x: i32,
    y: i32,
    dt_us: u32,
};

pub const max_steps: usize = 512;

pub const StepPlan = struct {
    steps: [max_steps]Step = undefined,
    len: usize = 0,

    pub fn slice(self: *const StepPlan) []const Step {
        return self.steps[0..self.len];
    }

    pub fn append(self: *StepPlan, step: Step) void {
        if (self.len < max_steps) {
            self.steps[self.len] = step;
            self.len += 1;
        }
    }
};

pub const ClickAction = struct {
    down_x: i32,
    down_y: i32,
    up_x: i32,
    up_y: i32,
    pre_us: u32,
    hold_us: u32,
    post_us: u32,
};

pub const max_clicks: usize = 20;

pub const ClickPlan = struct {
    items: [max_clicks]ClickAction = undefined,
    len: usize = 0,

    pub fn slice(self: *const ClickPlan) []const ClickAction {
        return self.items[0..self.len];
    }
};

pub const SwipeKind = enum {
    scroll_list,
    drag_card,
    drag_map,
    generic_touch,
};

pub const SwipePlan = struct {
    start_x: i32,
    start_y: i32,
    pre_hold_us: u32,
    steps: StepPlan,
    end_hold_us: u32,
};

pub const max_scroll_notches: usize = 32;

pub const ScrollPlan = struct {
    deltas: [max_scroll_notches]i32 = undefined,
    gaps_us: [max_scroll_notches]u32 = undefined,
    len: usize = 0,
};

const two_pi: f64 = 2.0 * std.math.pi;

fn clampF64(v: f64, lo: f64, hi: f64) f64 {
    return std.math.clamp(v, lo, hi);
}

fn clampCoord(x: f64, y: f64, win_w: i32, win_h: i32) Point {
    const max_x: f64 = @floatFromInt(@max(1, win_w - 2));
    const max_y: f64 = @floatFromInt(@max(1, win_h - 2));
    return .{
        .x = @intFromFloat(@round(clampF64(x, 1.0, max_x))),
        .y = @intFromFloat(@round(clampF64(y, 1.0, max_y))),
    };
}

fn clampIntoBox(x: f64, y: f64, cx: i32, cy: i32, box_w: i32, box_h: i32, win_w: i32, win_h: i32) Point {
    if (box_w > 0 and box_h > 0) {
        const hw = @as(f64, @floatFromInt(box_w)) * 0.35;
        const hh = @as(f64, @floatFromInt(box_h)) * 0.35;
        const cxf: f64 = @floatFromInt(cx);
        const cyf: f64 = @floatFromInt(cy);
        return clampCoord(
            clampF64(x, cxf - hw, cxf + hw),
            clampF64(y, cyf - hh, cyf + hh),
            win_w,
            win_h,
        );
    }
    return clampCoord(x, y, win_w, win_h);
}

fn cubicBezier(p0: f64, p1: f64, p2: f64, p3: f64, t: f64) f64 {
    const u = 1.0 - t;
    return u * u * u * p0 + 3.0 * u * u * t * p1 + 3.0 * u * t * t * p2 + t * t * t * p3;
}

fn catmullRom(p0: f64, p1: f64, p2: f64, p3: f64, t: f64) f64 {
    const t2 = t * t;
    const t3 = t2 * t;
    return 0.5 * (
        (2.0 * p1) +
        (-p0 + p2) * t +
        (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 +
        (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
    );
}

pub const Humanizer = struct {
    config: Config,
    persona: PersonaProfile,
    prng: std.Random.DefaultPrng,
    has_spare_gauss: bool = false,
    spare_gauss: f64 = 0.0,
    session_drift: f64 = 1.0,
    action_count: u64 = 0,
    cur_x: i32 = 0,
    cur_y: i32 = 0,
    has_cursor: bool = false,

    pub fn initRandom(io: std.Io, cfg: Config) Humanizer {
        var seed_bytes: [8]u8 = undefined;
        io.random(&seed_bytes);
        return initWithSeed(std.mem.readInt(u64, &seed_bytes, .little), cfg);
    }

    pub fn initWithSeed(seed: u64, cfg: Config) Humanizer {
        var prng = std.Random.DefaultPrng.init(seed);
        const persona = samplePersona(&prng);
        return .{
            .config = cfg,
            .persona = persona,
            .prng = prng,
            .has_spare_gauss = false,
            .spare_gauss = 0.0,
            .session_drift = 1.0,
            .action_count = 0,
        };
    }

    pub fn reroll(self: *Humanizer, io: std.Io) void {
        var seed_bytes: [8]u8 = undefined;
        io.random(&seed_bytes);
        self.rerollWithSeed(std.mem.readInt(u64, &seed_bytes, .little));
    }

    pub fn rerollWithSeed(self: *Humanizer, seed: u64) void {
        self.prng = std.Random.DefaultPrng.init(seed);
        self.persona = samplePersona(&self.prng);
        self.has_spare_gauss = false;
        self.spare_gauss = 0.0;
        self.session_drift = 1.0;
        self.action_count = 0;
    }

    fn uniformFrom(prng: *std.Random.DefaultPrng, lo: f64, hi: f64) f64 {
        return lo + prng.random().float(f64) * (hi - lo);
    }

    fn samplePersona(prng: *std.Random.DefaultPrng) PersonaProfile {
        var id: u32 = prng.random().int(u32) & 0x00FF_FFFF;
        if (id == 0) id = 0x00A1_B2C3;
        return .{
            .id = id,
            .speed_factor = uniformFrom(prng, 0.62, 0.80),
            .arc_bias = uniformFrom(prng, -0.18, 0.18),
            .arc_amp = uniformFrom(prng, 0.06, 0.16),
            .overshoot_rate = uniformFrom(prng, 0.03, 0.10),
            .click_hold_mean_ms = uniformFrom(prng, 115.0, 150.0),
            .click_hold_sigma = uniformFrom(prng, 0.16, 0.24),
            .click_drift_amp = uniformFrom(prng, 0.3, 1.5),
            .click_drift_angle = uniformFrom(prng, 0.0, two_pi),
            .tremor_freq_hz = uniformFrom(prng, 7.5, 12.5),
            .tremor_amp = uniformFrom(prng, 0.18, 0.68),
            .tremor_phase = uniformFrom(prng, 0.0, two_pi),
            .sample_hz = uniformFrom(prng, 130.0, 240.0),
            .rhythm_tempo = uniformFrom(prng, 0.72, 0.98),
            .blank_anchor_x = uniformFrom(prng, 0.008, 0.024),
            .blank_anchor_y = uniformFrom(prng, 0.008, 0.022),
        };
    }

    pub fn nextUniform(self: *Humanizer, lo: f64, hi: f64) f64 {
        return lo + self.prng.random().float(f64) * (hi - lo);
    }

    pub fn nextGaussian(self: *Humanizer) f64 {
        if (self.has_spare_gauss) {
            self.has_spare_gauss = false;
            return self.spare_gauss;
        }
        var u_a: f64 = self.prng.random().float(f64);
        if (u_a < 1e-12) u_a = 1e-12;
        const u_b: f64 = self.prng.random().float(f64);
        const r = std.math.sqrt(-2.0 * @log(u_a));
        const theta = two_pi * u_b;
        self.spare_gauss = r * @sin(theta);
        self.has_spare_gauss = true;
        return r * @cos(theta);
    }

    pub fn nextTruncatedGaussian(self: *Humanizer, mean: f64, sigma: f64, lo: f64, hi: f64) f64 {
        if (hi <= lo) return lo;
        if (sigma <= 0.0) return clampF64(mean, lo, hi);
        for (0..8) |_| {
            const v = mean + sigma * self.nextGaussian();
            if (v >= lo and v <= hi) return v;
        }
        return clampF64(mean + sigma * self.nextGaussian(), lo, hi);
    }

    pub fn nextLogNormal(self: *Humanizer, median: f64, sigma: f64, lo: f64, hi: f64) f64 {
        const med = @max(1e-6, median);
        const mu = @log(med);
        const v = @exp(mu + sigma * self.nextGaussian());
        return clampF64(v, lo, hi);
    }

    /// Mean-reverting Ornstein-Uhlenbeck walk updating session speed drift.
    pub fn stepSessionDrift(self: *Humanizer) void {
        self.action_count += 1;
        const theta: f64 = 0.06;
        const noise_sigma: f64 = 0.018;
        self.session_drift += theta * (1.0 - self.session_drift) + noise_sigma * self.nextGaussian();
        self.session_drift = clampF64(self.session_drift, 0.88, 1.14);
    }

    pub fn effectiveSpeed(self: *const Humanizer) f64 {
        return self.persona.speed_factor * self.config.preset.speedMult() * self.session_drift;
    }

    /// Rare natural micro-pause before non-continuous actions (~1/180 chance).
    pub fn maybeMicroPauseUs(self: *Humanizer) u32 {
        if (self.prng.random().float(f64) < (1.0 / 180.0)) {
            return @intFromFloat(self.nextLogNormal(135_000.0, 0.24, 90_000.0, 220_000.0));
        }
        return 0;
    }

    pub fn syncCursor(self: *Humanizer, x: i32, y: i32) void {
        self.cur_x = x;
        self.cur_y = y;
        self.has_cursor = true;
    }

    pub fn recordCursor(self: *Humanizer, x: i32, y: i32) void {
        self.cur_x = x;
        self.cur_y = y;
        self.has_cursor = true;
    }

    pub fn sampleTargetPoint(
        self: *Humanizer,
        cx: i32,
        cy: i32,
        box_w: i32,
        box_h: i32,
        scale: f64,
        allow_offset: bool,
        win_w: i32,
        win_h: i32,
    ) Point {
        const sc = if (scale > 0.1) scale else 1.0;
        const cxf: f64 = @floatFromInt(cx);
        const cyf: f64 = @floatFromInt(cy);
        if (box_w > 0 and box_h > 0 and allow_offset) {
            const bw: f64 = @floatFromInt(box_w);
            const bh: f64 = @floatFromInt(box_h);
            const sx = @min(0.22 * bw, 14.0 * sc);
            const sy = @min(0.22 * bh, 12.0 * sc);
            const ox = self.nextTruncatedGaussian(0.0, sx, -0.35 * bw, 0.35 * bw);
            const oy = self.nextTruncatedGaussian(0.0, sy, -0.35 * bh, 0.35 * bh);
            return clampCoord(cxf + ox, cyf + oy, win_w, win_h);
        }
        if (allow_offset) {
            const sigma = 4.0 * sc;
            const lim = 10.0 * sc;
            const ox = self.nextTruncatedGaussian(0.0, sigma, -lim, lim);
            const oy = self.nextTruncatedGaussian(0.0, sigma, -lim, lim);
            return clampCoord(cxf + ox, cyf + oy, win_w, win_h);
        }
        return clampCoord(cxf, cyf, win_w, win_h);
    }

    pub fn planMove(
        self: *Humanizer,
        from_x: i32,
        from_y: i32,
        to_x: i32,
        to_y: i32,
        target_w: f64,
        win_w: i32,
        win_h: i32,
    ) StepPlan {
        self.stepSessionDrift();
        var plan: StepPlan = .{};
        const end_pt = clampCoord(@floatFromInt(to_x), @floatFromInt(to_y), win_w, win_h);
        const fx: f64 = @floatFromInt(from_x);
        const fy: f64 = @floatFromInt(from_y);
        const ex: f64 = @floatFromInt(end_pt.x);
        const ey: f64 = @floatFromInt(end_pt.y);
        const dx = ex - fx;
        const dy = ey - fy;
        const dist = std.math.hypot(dx, dy);

        if (dist < 2.5) {
            plan.append(.{
                .x = end_pt.x,
                .y = end_pt.y,
                .dt_us = @intFromFloat(self.nextUniform(8_000.0, 18_000.0)),
            });
            return plan;
        }

        const eff_w = @max(24.0, target_w);
        const base_ms = 16.0 + 24.0 * std.math.log2(dist / eff_w + 1.0);
        const dur_mult = self.nextTruncatedGaussian(1.0, 0.07, 0.84, 1.18);
        const max_ms = 220.0 * self.config.preset.speedMult();
        const dur_ms = clampF64(base_ms * self.effectiveSpeed() * dur_mult, 26.0, max_ms);

        const do_overshoot = (dist > 220.0) and (self.prng.random().float(f64) < self.persona.overshoot_rate);
        const ux = dx / dist;
        const uy = dy / dist;
        var aim_x = ex;
        var aim_y = ey;
        var corr_ms: f64 = 0.0;
        if (do_overshoot) {
            const over_dist = self.nextUniform(4.0, 12.0);
            const rot_deg = self.nextUniform(-15.0, 15.0);
            const rot_rad = rot_deg * (std.math.pi / 180.0);
            const ox_dir = ux * @cos(rot_rad) - uy * @sin(rot_rad);
            const oy_dir = ux * @sin(rot_rad) + uy * @cos(rot_rad);
            const aim_pt = clampCoord(ex + ox_dir * over_dist, ey + oy_dir * over_dist, win_w, win_h);
            aim_x = @floatFromInt(aim_pt.x);
            aim_y = @floatFromInt(aim_pt.y);
            corr_ms = self.nextUniform(20.0, 42.0) * self.effectiveSpeed();
            corr_ms = clampF64(corr_ms, 18.0, 60.0);
        }

        const mdx = aim_x - fx;
        const mdy = aim_y - fy;
        const mdist = @max(1.0, std.math.hypot(mdx, mdy));
        const nx = -mdy / mdist;
        const ny = mdx / mdist;

        const sign_raw = self.persona.arc_bias + self.nextGaussian() * 0.25;
        const sign: f64 = if (sign_raw >= 0.0) 1.0 else -1.0;
        const arc_scale = self.nextTruncatedGaussian(1.0, 0.25, 0.4, 1.6);
        const mag = @min(mdist * 0.18, std.math.pow(f64, mdist, 0.82) * self.persona.arc_amp * arc_scale);
        const t1 = self.nextUniform(0.22, 0.38);
        const t2 = self.nextUniform(0.68, 0.85);
        const c1x = fx + mdx * t1 + nx * sign * mag;
        const c1y = fy + mdy * t1 + ny * sign * mag;
        const c2x = fx + mdx * t2 + nx * sign * mag * self.nextUniform(0.35, 0.90);
        const c2y = fy + mdy * t2 + ny * sign * mag * self.nextUniform(0.35, 0.90);

        const gamma = self.nextUniform(0.72, 0.88);
        const phase = self.persona.tremor_phase + self.nextUniform(0.0, two_pi);
        const main_ms = @max(28.0, dur_ms - corr_ms * 0.35);
        const raw_steps: usize = @intFromFloat(@round(main_ms * self.persona.sample_hz / 1000.0));
        const n_steps: usize = @max(6, @min(max_steps - 24, raw_steps));

        var raw_dts: [max_steps]f64 = undefined;
        var dt_sum: f64 = 0.0;
        for (0..n_steps) |i| {
            raw_dts[i] = self.nextUniform(0.78, 1.24);
            dt_sum += raw_dts[i];
        }
        const total_main_us = main_ms * 1000.0;
        var elapsed_s: f64 = 0.0;
        for (0..n_steps) |i| {
            const t = @as(f64, @floatFromInt(i + 1)) / @as(f64, @floatFromInt(n_steps));
            const tau = std.math.pow(f64, t, gamma);
            const s = tau * tau * tau * (10.0 - 15.0 * tau + 6.0 * tau * tau);
            const dt_us_f = clampF64(total_main_us * (raw_dts[i] / dt_sum), 1_500.0, 28_000.0);
            elapsed_s += dt_us_f * 1e-6;
            const env_w = @sin(std.math.pi * t);
            const trem = @sin(two_pi * self.persona.tremor_freq_hz * elapsed_s + phase) * self.persona.tremor_amp * env_w;
            const px = cubicBezier(fx, c1x, c2x, aim_x, s) + nx * trem;
            const py = cubicBezier(fy, c1y, c2y, aim_y, s) + ny * trem;
            const pt = clampCoord(px, py, win_w, win_h);
            plan.append(.{ .x = pt.x, .y = pt.y, .dt_us = @intFromFloat(@round(dt_us_f)) });
        }

        if (do_overshoot) {
            const c_steps: usize = @intFromFloat(@round(self.nextUniform(6.0, 12.0)));
            const cn = @max(@as(usize, 5), @min(max_steps - plan.len, c_steps));
            const total_corr_us = corr_ms * 1000.0;
            var cdts: [20]f64 = undefined;
            var csum: f64 = 0.0;
            for (0..cn) |i| {
                cdts[i] = self.nextUniform(0.80, 1.22);
                csum += cdts[i];
            }
            for (0..cn) |i| {
                const t = @as(f64, @floatFromInt(i + 1)) / @as(f64, @floatFromInt(cn));
                const s = 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t); // ease-out settle
                const px = aim_x + (ex - aim_x) * s;
                const py = aim_y + (ey - aim_y) * s;
                const pt = clampCoord(px, py, win_w, win_h);
                const dt_us_f = clampF64(total_corr_us * (cdts[i] / csum), 2_000.0, 20_000.0);
                plan.append(.{ .x = pt.x, .y = pt.y, .dt_us = @intFromFloat(@round(dt_us_f)) });
            }
        }

        if (plan.len > 0) {
            plan.steps[plan.len - 1].x = end_pt.x;
            plan.steps[plan.len - 1].y = end_pt.y;
        }
        return plan;
    }

    pub fn planClick(
        self: *Humanizer,
        is_touch: bool,
        times: i32,
        scale: f64,
        tx: i32,
        ty: i32,
        box_w: i32,
        box_h: i32,
        win_w: i32,
        win_h: i32,
    ) ClickPlan {
        var plan: ClickPlan = .{};
        const n: usize = @intCast(@max(1, @min(@as(i32, @intCast(max_clicks)), times)));
        const sc = if (scale > 0.1) scale else 1.0;

        var cur = clampIntoBox(@floatFromInt(tx), @floatFromInt(ty), tx, ty, box_w, box_h, win_w, win_h);
        for (0..n) |i| {
            const pre_us: u32 = if (!is_touch and i == 0)
                @intFromFloat(@round(self.nextLogNormal(36_000.0, 0.22, 24_000.0, 62_000.0)))
            else
                0;

            // Keep Unity/Win32 clicks long enough (>=105ms) to survive 30-60 FPS & RDP frames,
            // and never shrink an explicit click_hold_override_ms by effectiveSpeed().
            const hold_med_us = if (self.config.click_hold_override_ms) |ov_ms|
                ov_ms * 1000.0
            else
                self.persona.click_hold_mean_ms * 1000.0 * clampF64(self.effectiveSpeed(), 0.90, 1.30);
            const hold_min_us: f64 = if (self.config.click_hold_override_ms) |ov_ms|
                @min(105_000.0, ov_ms * 850.0)
            else
                105_000.0;
            const hold_cap_base: f64 = if (is_touch) 200_000.0 else 210_000.0;
            const hold_max_us: f64 = @max(hold_cap_base, hold_med_us * 1.35);
            const hold_us: u32 = @intFromFloat(@round(self.nextLogNormal(hold_med_us, self.persona.click_hold_sigma, hold_min_us, hold_max_us)));

            // Micro-drift during press: 35% 0px, 50% ~1px, 15% ~2px biased by persona drift vector.
            const r = self.prng.random().float(f64);
            var drift_mag: f64 = 0.0;
            if (r >= 0.85) {
                drift_mag = clampF64(1.4 + self.persona.click_drift_amp * 0.5, 1.0, 2.2) * sc;
            } else if (r >= 0.35) {
                drift_mag = clampF64(0.6 + self.persona.click_drift_amp * 0.35, 0.6, 1.4) * sc;
            }
            var up = cur;
            if (drift_mag > 0.0) {
                const ang = self.persona.click_drift_angle + self.nextGaussian() * 0.7;
                up = clampIntoBox(
                    @as(f64, @floatFromInt(cur.x)) + @cos(ang) * drift_mag,
                    @as(f64, @floatFromInt(cur.y)) + @sin(ang) * drift_mag,
                    tx,
                    ty,
                    box_w,
                    box_h,
                    win_w,
                    win_h,
                );
            }

            const post_us: u32 = if (i + 1 < n)
                @intFromFloat(@round(self.nextLogNormal(50_000.0 * self.persona.rhythm_tempo, 0.20, 35_000.0, 78_000.0 * self.persona.rhythm_tempo)))
            else
                0;

            plan.items[plan.len] = .{
                .down_x = cur.x,
                .down_y = cur.y,
                .up_x = up.x,
                .up_y = up.y,
                .pre_us = pre_us,
                .hold_us = hold_us,
                .post_us = post_us,
            };
            plan.len += 1;

            if (i + 1 < n) {
                const ndx = self.nextTruncatedGaussian(0.0, 0.8 * sc, -2.0 * sc, 2.0 * sc);
                const ndy = self.nextTruncatedGaussian(0.0, 0.8 * sc, -2.0 * sc, 2.0 * sc);
                cur = clampIntoBox(
                    @as(f64, @floatFromInt(up.x)) + ndx,
                    @as(f64, @floatFromInt(up.y)) + ndy,
                    tx,
                    ty,
                    box_w,
                    box_h,
                    win_w,
                    win_h,
                );
            }
        }
        return plan;
    }

    pub fn planSwipe(
        self: *Humanizer,
        x0: i32,
        y0: i32,
        x1: i32,
        y1: i32,
        kind: SwipeKind,
        req_ms: i32,
        req_hold_ms: i32,
        scale: f64,
        win_w: i32,
        win_h: i32,
    ) SwipePlan {
        self.stepSessionDrift();
        const sc = if (scale > 0.1) scale else 1.0;
        const req_dx: f64 = @floatFromInt(x1 - x0);
        const req_dy: f64 = @floatFromInt(y1 - y0);
        const req_dist = std.math.hypot(req_dx, req_dy);

        var start_pt: Point = clampCoord(@floatFromInt(x0), @floatFromInt(y0), win_w, win_h);
        var end_pt: Point = clampCoord(@floatFromInt(x1), @floatFromInt(y1), win_w, win_h);
        var dur_ms: f64 = 280.0;
        var pre_hold_us: u32 = 0;
        var end_hold_us: u32 = 0;
        var max_lat_ratio: f64 = 0.08;
        var use_ease_out = false;

        switch (kind) {
            .scroll_list => {
                const s_lim = 6.5 * sc;
                const sx = @as(f64, @floatFromInt(x0)) + self.nextTruncatedGaussian(0.0, 2.8 * sc, -s_lim, s_lim);
                const sy = @as(f64, @floatFromInt(y0)) + self.nextTruncatedGaussian(0.0, 2.8 * sc, -s_lim, s_lim);
                start_pt = clampCoord(sx, sy, win_w, win_h);
                const disp_scale = self.nextTruncatedGaussian(1.0, 0.014, 0.968, 1.032);
                const lat_err = self.nextTruncatedGaussian(0.0, 3.0 * sc, -7.0 * sc, 7.0 * sc);
                const ex = @as(f64, @floatFromInt(start_pt.x)) + req_dx * disp_scale + (if (@abs(req_dy) > @abs(req_dx)) lat_err else 0.0);
                const ey = @as(f64, @floatFromInt(start_pt.y)) + req_dy * disp_scale + (if (@abs(req_dx) >= @abs(req_dy)) lat_err else 0.0);
                end_pt = clampCoord(ex, ey, win_w, win_h);
                const base_ms: f64 = if (req_ms > 0) @floatFromInt(req_ms) else 300.0;
                dur_ms = clampF64(base_ms * clampF64(self.effectiveSpeed(), 0.72, 1.45), 140.0, 1200.0);
                pre_hold_us = @intFromFloat(@round(self.nextLogNormal(22_000.0, 0.25, 12_000.0, 42_000.0)));
                if (req_hold_ms > 0) {
                    const h = @as(f64, @floatFromInt(req_hold_ms)) * self.nextUniform(0.85, 1.20);
                    end_hold_us = @intFromFloat(@round(@max(80.0, h) * 1000.0));
                }
                max_lat_ratio = 0.048;
                use_ease_out = true;
            },
            .drag_card => {
                const s_lim = 12.0 * sc;
                const sx = @as(f64, @floatFromInt(x0)) + self.nextTruncatedGaussian(0.0, 5.0 * sc, -s_lim, s_lim);
                const sy = @as(f64, @floatFromInt(y0)) + self.nextTruncatedGaussian(0.0, 4.5 * sc, -s_lim, s_lim);
                start_pt = clampCoord(sx, sy, win_w, win_h);
                const dy_scale = self.nextUniform(0.94, 1.06);
                const drift_sign: f64 = if (self.prng.random().float(f64) < 0.5) -1.0 else 1.0;
                const horiz_drift = drift_sign * self.nextUniform(10.0, 25.0) * sc;
                const ex = @as(f64, @floatFromInt(start_pt.x)) + req_dx + horiz_drift;
                const ey = @as(f64, @floatFromInt(start_pt.y)) + req_dy * dy_scale;
                end_pt = clampCoord(ex, ey, win_w, win_h);
                dur_ms = clampF64(self.nextUniform(230.0, 360.0) * self.effectiveSpeed(), 180.0, 520.0);
                pre_hold_us = @intFromFloat(@round(self.nextUniform(18_000.0, 48_000.0)));
                end_hold_us = if (req_hold_ms > 0)
                    @intFromFloat(@round(@as(f64, @floatFromInt(req_hold_ms)) * self.nextUniform(0.85, 1.20) * 1000.0))
                else
                    @intFromFloat(@round(self.nextUniform(18_000.0, 42_000.0)));
                max_lat_ratio = 0.08;
                use_ease_out = false;
            },
            .drag_map => {
                const s_lim = 5.5 * sc;
                const sx = @as(f64, @floatFromInt(x0)) + self.nextTruncatedGaussian(0.0, 2.2 * sc, -s_lim, s_lim);
                const sy = @as(f64, @floatFromInt(y0)) + self.nextTruncatedGaussian(0.0, 2.2 * sc, -s_lim, s_lim);
                start_pt = clampCoord(sx, sy, win_w, win_h);
                const disp_scale = self.nextTruncatedGaussian(1.0, 0.012, 0.972, 1.028);
                const ex = @as(f64, @floatFromInt(start_pt.x)) + req_dx * disp_scale;
                const ey = @as(f64, @floatFromInt(start_pt.y)) + req_dy * disp_scale;
                end_pt = clampCoord(ex, ey, win_w, win_h);
                const base_ms: f64 = if (req_ms > 0) @floatFromInt(req_ms) else 300.0;
                dur_ms = clampF64(base_ms * @min(1.05, self.effectiveSpeed()), 140.0, 1800.0);
                pre_hold_us = @intFromFloat(@round(self.nextLogNormal(28_000.0, 0.25, 15_000.0, 52_000.0)));
                if (req_hold_ms >= 300) {
                    end_hold_us = @intFromFloat(@round(self.nextUniform(160_000.0, 340_000.0)));
                } else if (req_hold_ms > 0) {
                    end_hold_us = @intFromFloat(@round(@as(f64, @floatFromInt(req_hold_ms)) * self.nextUniform(0.85, 1.20) * 1000.0));
                } else {
                    end_hold_us = @intFromFloat(@round(self.nextUniform(15_000.0, 38_000.0)));
                }
                max_lat_ratio = 0.075;
                use_ease_out = false;
            },
            .generic_touch => {
                const s_lim = 5.5 * sc;
                const sx = @as(f64, @floatFromInt(x0)) + self.nextTruncatedGaussian(0.0, 2.4 * sc, -s_lim, s_lim);
                const sy = @as(f64, @floatFromInt(y0)) + self.nextTruncatedGaussian(0.0, 2.4 * sc, -s_lim, s_lim);
                start_pt = clampCoord(sx, sy, win_w, win_h);
                const disp_scale = self.nextTruncatedGaussian(1.0, 0.015, 0.962, 1.038);
                const lat_err = self.nextTruncatedGaussian(0.0, 2.5 * sc, -6.0 * sc, 6.0 * sc);
                const ex = @as(f64, @floatFromInt(start_pt.x)) + req_dx * disp_scale + (if (@abs(req_dy) > @abs(req_dx)) lat_err else 0.0);
                const ey = @as(f64, @floatFromInt(start_pt.y)) + req_dy * disp_scale + (if (@abs(req_dx) >= @abs(req_dy)) lat_err else 0.0);
                end_pt = clampCoord(ex, ey, win_w, win_h);
                const base_ms: f64 = if (req_ms > 0) @floatFromInt(req_ms) else @max(180.0, @min(480.0, req_dist * 0.65));
                dur_ms = clampF64(base_ms * clampF64(self.effectiveSpeed(), 0.72, 1.48), 110.0, 2000.0);
                pre_hold_us = @intFromFloat(@round(self.nextUniform(14_000.0, 32_000.0)));
                if (req_hold_ms >= 80) {
                    const h = @as(f64, @floatFromInt(req_hold_ms)) * self.nextUniform(0.85, 1.20);
                    end_hold_us = @intFromFloat(@round(@max(80.0, h) * 1000.0));
                } else if (req_hold_ms > 0) {
                    end_hold_us = @intFromFloat(@round(@as(f64, @floatFromInt(req_hold_ms)) * self.nextUniform(0.85, 1.20) * 1000.0));
                }
                max_lat_ratio = 0.085;
                use_ease_out = false;
            },
        }

        const fx: f64 = @floatFromInt(start_pt.x);
        const fy: f64 = @floatFromInt(start_pt.y);
        const ex: f64 = @floatFromInt(end_pt.x);
        const ey: f64 = @floatFromInt(end_pt.y);
        const dx = ex - fx;
        const dy = ey - fy;
        const dist = @max(1.0, std.math.hypot(dx, dy));
        const nx = -dy / dist;
        const ny = dx / dist;

        const sign_raw = self.persona.arc_bias + self.nextGaussian() * 0.30;
        const sign: f64 = if (sign_raw >= 0.0) 1.0 else -1.0;
        const raw_mag = std.math.pow(f64, dist, 0.80) * self.persona.arc_amp * self.nextTruncatedGaussian(1.0, 0.25, 0.4, 1.5);
        const mag = @min(dist * max_lat_ratio, raw_mag);
        const t1 = self.nextUniform(0.24, 0.38);
        const t2 = self.nextUniform(0.64, 0.82);
        const c1x = fx + dx * t1 + nx * sign * mag;
        const c1y = fy + dy * t1 + ny * sign * mag;
        const c2x = fx + dx * t2 + nx * sign * mag * self.nextUniform(0.30, 0.90);
        const c2y = fy + dy * t2 + ny * sign * mag * self.nextUniform(0.30, 0.90);

        const target_step_ms: f64 = if (kind == .generic_touch) self.nextUniform(7.5, 12.5) else clampF64(1000.0 / self.persona.sample_hz, 4.5, 10.5);
        const n_steps: usize = @max(8, @min(max_steps - 4, @as(usize, @intFromFloat(@round(dur_ms / target_step_ms)))));

        var raw_dts: [max_steps]f64 = undefined;
        var dt_sum: f64 = 0.0;
        for (0..n_steps) |i| {
            raw_dts[i] = self.nextUniform(0.76, 1.26);
            dt_sum += raw_dts[i];
        }
        const total_us = dur_ms * 1000.0;
        const gamma = self.nextUniform(0.70, 0.88);
        const phase = self.persona.tremor_phase + self.nextUniform(0.0, two_pi);
        var elapsed_s: f64 = 0.0;

        var steps: StepPlan = .{};
        for (0..n_steps) |i| {
            const t = @as(f64, @floatFromInt(i + 1)) / @as(f64, @floatFromInt(n_steps));
            const s = if (use_ease_out) blk: {
                const inv = 1.0 - t;
                break :blk 1.0 - inv * inv * inv;
            } else blk: {
                const tau = std.math.pow(f64, t, gamma);
                break :blk tau * tau * tau * (10.0 - 15.0 * tau + 6.0 * tau * tau);
            };
            const dt_us_f = clampF64(total_us * (raw_dts[i] / dt_sum), 2_000.0, 26_000.0);
            elapsed_s += dt_us_f * 1e-6;
            const env_w = @sin(std.math.pi * t);
            const trem = @sin(two_pi * self.persona.tremor_freq_hz * elapsed_s + phase) * self.persona.tremor_amp * env_w;
            const px = cubicBezier(fx, c1x, c2x, ex, s) + nx * trem;
            const py = cubicBezier(fy, c1y, c2y, ey, s) + ny * trem;
            const pt = clampCoord(px, py, win_w, win_h);
            steps.append(.{ .x = pt.x, .y = pt.y, .dt_us = @intFromFloat(@round(dt_us_f)) });
        }
        if (steps.len > 0) {
            steps.steps[steps.len - 1].x = end_pt.x;
            steps.steps[steps.len - 1].y = end_pt.y;
        }

        return .{
            .start_x = start_pt.x,
            .start_y = start_pt.y,
            .pre_hold_us = pre_hold_us,
            .steps = steps,
            .end_hold_us = end_hold_us,
        };
    }

    /// Plans a continuous rounded Catmull-Rom spline connecting flat [x0,y0,x1,y1,...]
    /// waypoints with 2/3 power-law curvature slowdown for Limbus battle skill chaining.
    pub fn planDragLink(
        self: *Humanizer,
        pts: []const i32,
        scale: f64,
        win_w: i32,
        win_h: i32,
    ) SwipePlan {
        self.stepSessionDrift();
        const sc = if (scale > 0.1) scale else 1.0;
        const n_wp = pts.len / 2;
        if (n_wp < 2) {
            return .{
                .start_x = if (pts.len >= 2) pts[0] else 0,
                .start_y = if (pts.len >= 2) pts[1] else 0,
                .pre_hold_us = 0,
                .steps = .{},
                .end_hold_us = 0,
            };
        }

        var wpx_buf: [64]f64 = undefined;
        var wpy_buf: [64]f64 = undefined;
        const count = @min(n_wp, wpx_buf.len);
        const wp_lim = 6.5 * sc;
        const wp_sigma = 2.8 * sc;
        for (0..count) |i| {
            const ox = self.nextTruncatedGaussian(0.0, wp_sigma, -wp_lim, wp_lim);
            const oy = self.nextTruncatedGaussian(0.0, wp_sigma, -wp_lim, wp_lim);
            const pt = clampCoord(
                @as(f64, @floatFromInt(pts[i * 2])) + ox,
                @as(f64, @floatFromInt(pts[i * 2 + 1])) + oy,
                win_w,
                win_h,
            );
            wpx_buf[i] = @floatFromInt(pt.x);
            wpy_buf[i] = @floatFromInt(pt.y);
        }

        const n_seg = count - 1;
        const steps_per_seg: usize = @max(6, @min(24, (max_steps - 8) / n_seg));
        const phase = self.persona.tremor_phase + self.nextUniform(0.0, two_pi);
        var elapsed_s: f64 = 0.0;
        var steps: StepPlan = .{};

        for (0..n_seg) |seg| {
            const idx0 = if (seg == 0) 0 else seg - 1;
            const idx1 = seg;
            const idx2 = seg + 1;
            const idx3 = @min(count - 1, seg + 2);

            // Estimate corner angle at idx1 and idx2 for 2/3 power-law slowdown.
            const v1x = wpx_buf[idx2] - wpx_buf[idx1];
            const v1y = wpy_buf[idx2] - wpy_buf[idx1];
            const l1 = @max(1.0, std.math.hypot(v1x, v1y));
            const prev_dx = wpx_buf[idx1] - wpx_buf[idx0];
            const prev_dy = wpy_buf[idx1] - wpy_buf[idx0];
            const prev_l = std.math.hypot(prev_dx, prev_dy);
            var turn_in: f64 = 0.0;
            if (prev_l > 1.0) {
                const dot = clampF64((prev_dx * v1x + prev_dy * v1y) / (prev_l * l1), -1.0, 1.0);
                turn_in = (1.0 - dot) * 0.5; // 0 = straight, 1 = U-turn
            }
            const next_dx = wpx_buf[idx3] - wpx_buf[idx2];
            const next_dy = wpy_buf[idx3] - wpy_buf[idx2];
            const next_l = std.math.hypot(next_dx, next_dy);
            var turn_out: f64 = 0.0;
            if (next_l > 1.0) {
                const dot = clampF64((v1x * next_dx + v1y * next_dy) / (l1 * next_l), -1.0, 1.0);
                turn_out = (1.0 - dot) * 0.5;
            }

            const seg_ms = clampF64(self.nextUniform(36.0, 68.0) * self.effectiveSpeed() * (1.0 + 0.25 * (turn_in + turn_out)), 28.0, 130.0);
            const seg_us = seg_ms * 1000.0;
            var weights: [32]f64 = undefined;
            var wsum: f64 = 0.0;
            for (0..steps_per_seg) |k| {
                const t = @as(f64, @floatFromInt(k + 1)) / @as(f64, @floatFromInt(steps_per_seg));
                // Slow down near sharp entering/exiting corners (2/3 power-law approximation).
                const curv_env = turn_in * (1.0 - t) * (1.0 - t) + turn_out * t * t;
                const w = (1.0 + 1.35 * curv_env) * self.nextUniform(0.84, 1.18);
                weights[k] = w;
                wsum += w;
            }

            for (0..steps_per_seg) |k| {
                const t = @as(f64, @floatFromInt(k + 1)) / @as(f64, @floatFromInt(steps_per_seg));
                const dt_us_f = clampF64(seg_us * (weights[k] / wsum), 2_000.0, 24_000.0);
                elapsed_s += dt_us_f * 1e-6;
                const env_w = @sin(std.math.pi * t);
                const trem_x = @sin(two_pi * self.persona.tremor_freq_hz * elapsed_s + phase) * self.persona.tremor_amp * 0.7 * env_w;
                const trem_y = @cos(two_pi * self.persona.tremor_freq_hz * elapsed_s + phase) * self.persona.tremor_amp * 0.7 * env_w;
                const px = catmullRom(wpx_buf[idx0], wpx_buf[idx1], wpx_buf[idx2], wpx_buf[idx3], t) + trem_x;
                const py = catmullRom(wpy_buf[idx0], wpy_buf[idx1], wpy_buf[idx2], wpy_buf[idx3], t) + trem_y;
                const pt = clampCoord(px, py, win_w, win_h);
                steps.append(.{ .x = pt.x, .y = pt.y, .dt_us = @intFromFloat(@round(dt_us_f)) });
            }
        }

        const start_pt = clampCoord(wpx_buf[0], wpy_buf[0], win_w, win_h);
        const end_pt = clampCoord(wpx_buf[count - 1], wpy_buf[count - 1], win_w, win_h);
        if (steps.len > 0) {
            steps.steps[steps.len - 1].x = end_pt.x;
            steps.steps[steps.len - 1].y = end_pt.y;
        }

        return .{
            .start_x = start_pt.x,
            .start_y = start_pt.y,
            .pre_hold_us = @intFromFloat(@round(self.nextUniform(14_000.0, 34_000.0))),
            .steps = steps,
            .end_hold_us = @intFromFloat(@round(self.nextUniform(25_000.0, 58_000.0))),
        };
    }

    pub fn planScroll(self: *Humanizer, direction: i32) ScrollPlan {
        var plan: ScrollPlan = .{};
        if (direction == 0) return plan;
        const sign: i32 = if (direction > 0) 1 else -1;
        const n: usize = @intCast(@min(@as(i32, @intCast(max_scroll_notches)), @max(1, @as(i32, @intCast(@abs(direction))))));
        for (0..n) |i| {
            const frac = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(@max(1, n)));
            const base_gap = (22_000.0 + frac * 26_000.0) * self.persona.rhythm_tempo;
            const gap_us: u32 = @intFromFloat(@round(self.nextLogNormal(base_gap, 0.20, 18_000.0, 65_000.0)));
            plan.deltas[i] = sign * 120;
            plan.gaps_us[i] = gap_us;
        }
        plan.len = n;
        return plan;
    }

    pub fn planKeyHoldUs(self: *Humanizer) u32 {
        const med = 36_000.0 * clampF64(self.effectiveSpeed(), 0.72, 1.55);
        return @intFromFloat(@round(self.nextLogNormal(med, 0.22, 22_000.0, 68_000.0)));
    }

    pub fn planKeyPostUs(self: *Humanizer) u32 {
        const med = 45_000.0 * self.persona.rhythm_tempo;
        return @intFromFloat(@round(self.nextLogNormal(med, 0.18, 28_000.0, 75_000.0)));
    }

    pub fn jitterIntervalMs(self: *Humanizer, base_ms: i64) i64 {
        if (base_ms <= 0) return 0;
        const mult = self.nextTruncatedGaussian(1.0, 0.10, 0.82, 1.22);
        return @max(1, @as(i64, @intFromFloat(@round(@as(f64, @floatFromInt(base_ms)) * mult))));
    }

    pub fn pickBlankPoint(self: *Humanizer, win_w: i32, win_h: i32, scale: f64) Point {
        const sc = if (scale > 0.1) scale else 1.0;
        const anchor_x = self.persona.blank_anchor_x * @as(f64, @floatFromInt(@max(100, win_w)));
        const anchor_y = self.persona.blank_anchor_y * @as(f64, @floatFromInt(@max(100, win_h)));
        const x = self.nextTruncatedGaussian(anchor_x, 5.5 * sc, 6.0 * sc, 44.0 * sc);
        const y = self.nextTruncatedGaussian(anchor_y, 4.5 * sc, 6.0 * sc, 32.0 * sc);
        return clampCoord(x, y, win_w, win_h);
    }

    pub fn pickLocalJitterPoint(self: *Humanizer, cur_x: i32, cur_y: i32, win_w: i32, win_h: i32, scale: f64) Point {
        const sc = if (scale > 0.1) scale else 1.0;
        const r = self.nextUniform(6.0, 20.0) * sc;
        const ang = self.nextUniform(0.0, two_pi);
        return clampCoord(
            @as(f64, @floatFromInt(cur_x)) + @cos(ang) * r,
            @as(f64, @floatFromInt(cur_y)) + @sin(ang) * r,
            win_w,
            win_h,
        );
    }

    pub fn writeStatusJson(self: *const Humanizer, w: *std.Io.Writer) !void {
        const p = self.persona;
        try w.print(
            "{{\"enabled\":{s},\"preset\":\"{s}\",\"persona\":{{\"id\":\"{X:0>6}\",\"speedFactor\":{d:.3},\"arcBias\":{d:.3},\"arcAmp\":{d:.3},\"overshootRate\":{d:.3},\"clickHoldMeanMs\":{d:.1},\"tremorFreqHz\":{d:.2},\"sampleHz\":{d:.0}}}}}\n",
            .{
                if (self.config.enabled) "true" else "false",
                self.config.preset.name(),
                p.id & 0x00FF_FFFF,
                p.speed_factor,
                p.arc_bias,
                p.arc_amp,
                p.overshoot_rate,
                p.click_hold_mean_ms,
                p.tremor_freq_hz,
                p.sample_hz,
            },
        );
    }

    pub fn statusJson(self: *const Humanizer, allocator: std.mem.Allocator) ![]u8 {
        var aw = std.Io.Writer.Allocating.init(allocator);
        errdefer aw.deinit();
        try self.writeStatusJson(&aw.writer);
        return aw.toOwnedSlice();
    }
};

/// Thread-safe shared controller owned by Engine and injected into WinDevice,
/// MuMuDevice, and AALC Engine. The mutex ONLY guards config/persona/PRNG and
/// stack-allocated trajectory planning (<50us); callers always execute IPC and
/// sleeps AFTER releasing the lock.
pub const SharedHumanizer = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    inner: Humanizer,

    pub fn initRandom(io: std.Io, cfg: Config) SharedHumanizer {
        return .{
            .io = io,
            .inner = Humanizer.initRandom(io, cfg),
        };
    }

    pub fn initWithSeed(io: std.Io, seed: u64, cfg: Config) SharedHumanizer {
        return .{
            .io = io,
            .inner = Humanizer.initWithSeed(seed, cfg),
        };
    }

    pub fn isEnabled(self: *SharedHumanizer) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.config.enabled;
    }

    pub fn getConfig(self: *SharedHumanizer) Config {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.config;
    }

    pub fn setConfig(self: *SharedHumanizer, cfg: Config) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.config = cfg;
    }

    pub fn setEnabled(self: *SharedHumanizer, enabled: bool) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.config.enabled = enabled;
    }

    pub fn setPreset(self: *SharedHumanizer, preset: Preset) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.config.preset = preset;
    }

    pub fn setClickHoldOverrideMs(self: *SharedHumanizer, ms: ?f64) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.config.click_hold_override_ms = if (ms) |v| clampF64(v, 50.0, 250.0) else null;
    }

    pub fn reroll(self: *SharedHumanizer) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.reroll(self.io);
    }

    pub fn getPersona(self: *SharedHumanizer) PersonaProfile {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.persona;
    }

    pub fn statusJson(self: *SharedHumanizer, allocator: std.mem.Allocator) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.statusJson(allocator);
    }

    pub fn syncCursor(self: *SharedHumanizer, x: i32, y: i32) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.syncCursor(x, y);
    }

    pub fn recordCursor(self: *SharedHumanizer, x: i32, y: i32) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inner.recordCursor(x, y);
    }

    pub fn lastCursor(self: *SharedHumanizer) ?Point {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (!self.inner.has_cursor) return null;
        return .{ .x = self.inner.cur_x, .y = self.inner.cur_y };
    }

    pub fn maybeMicroPauseUs(self: *SharedHumanizer) u32 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.maybeMicroPauseUs();
    }

    pub fn sampleTargetPoint(
        self: *SharedHumanizer,
        cx: i32,
        cy: i32,
        box_w: i32,
        box_h: i32,
        scale: f64,
        allow_offset: bool,
        win_w: i32,
        win_h: i32,
    ) Point {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.sampleTargetPoint(cx, cy, box_w, box_h, scale, allow_offset, win_w, win_h);
    }

    pub fn planMove(
        self: *SharedHumanizer,
        from_x: i32,
        from_y: i32,
        to_x: i32,
        to_y: i32,
        target_w: f64,
        win_w: i32,
        win_h: i32,
    ) StepPlan {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.planMove(from_x, from_y, to_x, to_y, target_w, win_w, win_h);
    }

    pub fn planClick(
        self: *SharedHumanizer,
        is_touch: bool,
        times: i32,
        scale: f64,
        tx: i32,
        ty: i32,
        box_w: i32,
        box_h: i32,
        win_w: i32,
        win_h: i32,
    ) ClickPlan {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.planClick(is_touch, times, scale, tx, ty, box_w, box_h, win_w, win_h);
    }

    pub fn planSwipe(
        self: *SharedHumanizer,
        x0: i32,
        y0: i32,
        x1: i32,
        y1: i32,
        kind: SwipeKind,
        req_ms: i32,
        req_hold_ms: i32,
        scale: f64,
        win_w: i32,
        win_h: i32,
    ) SwipePlan {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.planSwipe(x0, y0, x1, y1, kind, req_ms, req_hold_ms, scale, win_w, win_h);
    }

    pub fn planDragLink(
        self: *SharedHumanizer,
        pts: []const i32,
        scale: f64,
        win_w: i32,
        win_h: i32,
    ) SwipePlan {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.planDragLink(pts, scale, win_w, win_h);
    }

    pub fn planScroll(self: *SharedHumanizer, direction: i32) ScrollPlan {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.planScroll(direction);
    }

    pub fn planKeyHoldUs(self: *SharedHumanizer) u32 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.planKeyHoldUs();
    }

    pub fn planKeyPostUs(self: *SharedHumanizer) u32 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.planKeyPostUs();
    }

    pub fn jitterIntervalMs(self: *SharedHumanizer, base_ms: i64) i64 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.jitterIntervalMs(base_ms);
    }

    pub fn pickBlankPoint(self: *SharedHumanizer, win_w: i32, win_h: i32, scale: f64) Point {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.pickBlankPoint(win_w, win_h, scale);
    }

    pub fn pickLocalJitterPoint(self: *SharedHumanizer, cur_x: i32, cur_y: i32, win_w: i32, win_h: i32, scale: f64) Point {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.inner.pickLocalJitterPoint(cur_x, cur_y, win_w, win_h, scale);
    }
};

// ---------------------------------------------------------------- Unit Tests

test "100 distinct seeds produce spread-out valid personas" {
    const testing = std.testing;
    var min_speed: f64 = 10.0;
    var max_speed: f64 = 0.0;
    var min_bias: f64 = 10.0;
    var max_bias: f64 = -10.0;
    var distinct_ids: usize = 0;
    var prev_id: u32 = 0;
    for (0..100) |i| {
        const h = Humanizer.initWithSeed(@as(u64, i) *% 0x9E37_79B9_7F4A_7C15 +% 12345, .{});
        const p = h.persona;
        try testing.expect(p.id != 0);
        try testing.expect(p.speed_factor >= 0.62 and p.speed_factor <= 0.80);
        try testing.expect(p.arc_bias >= -0.18 and p.arc_bias <= 0.18);
        try testing.expect(p.arc_amp >= 0.06 and p.arc_amp <= 0.16);
        try testing.expect(p.overshoot_rate >= 0.03 and p.overshoot_rate <= 0.10);
        try testing.expect(p.click_hold_mean_ms >= 115.0 and p.click_hold_mean_ms <= 150.0);
        try testing.expect(p.tremor_freq_hz >= 7.5 and p.tremor_freq_hz <= 12.5);
        try testing.expect(p.sample_hz >= 130.0 and p.sample_hz <= 240.0);
        if (p.speed_factor < min_speed) min_speed = p.speed_factor;
        if (p.speed_factor > max_speed) max_speed = p.speed_factor;
        if (p.arc_bias < min_bias) min_bias = p.arc_bias;
        if (p.arc_bias > max_bias) max_bias = p.arc_bias;
        if (p.id != prev_id) distinct_ids += 1;
        prev_id = p.id;
    }
    try testing.expect(max_speed - min_speed > 0.12);
    try testing.expect(max_bias - min_bias > 0.22);
    try testing.expect(distinct_ids >= 99);
}

test "10000 target samples stay strictly inside safe inner box" {
    const testing = std.testing;
    var h = Humanizer.initWithSeed(0xABCD_1234_5678_90EF, .{});
    const cx: i32 = 960;
    const cy: i32 = 540;
    const bw: i32 = 220;
    const bh: i32 = 64;
    const max_dx = @as(f64, @floatFromInt(bw)) * 0.35 + 1.0;
    const max_dy = @as(f64, @floatFromInt(bh)) * 0.35 + 1.0;

    var sum_x: f64 = 0.0;
    var sum_y: f64 = 0.0;
    var sum_x2: f64 = 0.0;
    const n: usize = 10_000;
    for (0..n) |_| {
        const pt = h.sampleTargetPoint(cx, cy, bw, bh, 1.0, true, 1920, 1080);
        const dx: f64 = @floatFromInt(pt.x - cx);
        const dy: f64 = @floatFromInt(pt.y - cy);
        try testing.expect(@abs(dx) <= max_dx);
        try testing.expect(@abs(dy) <= max_dy);
        sum_x += dx;
        sum_y += dy;
        sum_x2 += dx * dx;
    }
    const mean_x = sum_x / @as(f64, @floatFromInt(n));
    const mean_y = sum_y / @as(f64, @floatFromInt(n));
    const std_x = std.math.sqrt(sum_x2 / @as(f64, @floatFromInt(n)) - mean_x * mean_x);
    try testing.expect(@abs(mean_x) < 2.0);
    try testing.expect(@abs(mean_y) < 2.0);
    try testing.expect(std_x > 4.0 and std_x < @as(f64, @floatFromInt(bw)) * 0.25);
}

test "planMove produces curved bounded trajectory ending at exact target" {
    const testing = std.testing;
    var h = Humanizer.initWithSeed(42, .{});
    const plan = h.planMove(100, 100, 1200, 750, 80.0, 1920, 1080);
    const steps = plan.slice();
    try testing.expect(steps.len >= 6);
    try testing.expectEqual(@as(i32, 1200), steps[steps.len - 1].x);
    try testing.expectEqual(@as(i32, 750), steps[steps.len - 1].y);

    var max_perp: f64 = 0.0;
    var px: i32 = 100;
    var py: i32 = 100;
    const ldx: f64 = 1100.0;
    const ldy: f64 = 650.0;
    const llen = std.math.hypot(ldx, ldy);
    for (steps) |s| {
        const jump = std.math.hypot(@as(f64, @floatFromInt(s.x - px)), @as(f64, @floatFromInt(s.y - py)));
        try testing.expect(jump < 260.0);
        try testing.expect(s.dt_us >= 1_500);
        const perp = @abs(ldx * @as(f64, @floatFromInt(s.y - 100)) - ldy * @as(f64, @floatFromInt(s.x - 100))) / llen;
        if (perp > max_perp) max_perp = perp;
        px = s.x;
        py = s.y;
    }
    try testing.expect(max_perp > 1.0);
}

test "planMove overshoot passes target and corrects back cleanly" {
    const testing = std.testing;
    var found_overshoot = false;
    for (0..60) |seed| {
        var h = Humanizer.initWithSeed(seed + 1000, .{});
        h.persona.overshoot_rate = 1.0;
        const plan = h.planMove(200, 540, 1200, 540, 60.0, 1920, 1080);
        const steps = plan.slice();
        for (steps) |s| {
            if (s.x > 1202) {
                found_overshoot = true;
                break;
            }
        }
        try testing.expectEqual(@as(i32, 1200), steps[steps.len - 1].x);
        try testing.expectEqual(@as(i32, 540), steps[steps.len - 1].y);
        if (found_overshoot) break;
    }
    try testing.expect(found_overshoot);
}

test "planClick enforces anti-drop hold floor >= 105ms" {
    const testing = std.testing;
    var h = Humanizer.initWithSeed(99, .{});
    h.persona.click_hold_mean_ms = 120.0;
    for (0..200) |_| {
        const cp = h.planClick(true, 3, 1.0, 500, 500, 80, 40, 1920, 1080);
        for (cp.slice()) |a| {
            try testing.expect(a.hold_us >= 105_000);
            try testing.expectEqual(@as(u32, 0), a.pre_us);
            try testing.expect(@abs(a.up_x - 500) <= 30);
            try testing.expect(@abs(a.up_y - 500) <= 16);
        }
        const mp = h.planClick(false, 2, 1.0, 500, 500, 80, 40, 1920, 1080);
        for (mp.slice(), 0..) |a, idx| {
            try testing.expect(a.hold_us >= 105_000 and a.hold_us <= 215_000);
            if (idx == 0) try testing.expect(a.pre_us >= 24_000 and a.pre_us <= 62_000);
        }
    }

    // Explicit click_hold_override_ms must not be shrunk by fast preset speed factor.
    var h_ov = Humanizer.initWithSeed(123, .{ .preset = .fast, .click_hold_override_ms = 110.0 });
    h_ov.persona.speed_factor = 0.62;
    var sum_us: f64 = 0.0;
    const samples: usize = 300;
    for (0..samples) |_| {
        const mp = h_ov.planClick(false, 1, 1.0, 500, 500, 80, 40, 1920, 1080);
        const a = mp.slice()[0];
        try testing.expect(a.hold_us >= 93_500 and a.hold_us <= 215_000);
        sum_us += @floatFromInt(a.hold_us);
    }
    const mean_ms = (sum_us / @as(f64, @floatFromInt(samples))) / 1000.0;
    try testing.expect(mean_ms >= 98.0 and mean_ms <= 125.0);
}

test "pickLocalJitterPoint stays close to current cursor and in bounds" {
    const testing = std.testing;
    var h = Humanizer.initWithSeed(31415, .{});
    for (0..100) |_| {
        const pt = h.pickLocalJitterPoint(960, 540, 1920, 1080, 1.0);
        const d = std.math.hypot(@as(f64, @floatFromInt(pt.x - 960)), @as(f64, @floatFromInt(pt.y - 540)));
        try testing.expect(d >= 4.5 and d <= 22.0);
        const edge = h.pickLocalJitterPoint(1, 1, 1920, 1080, 1.0);
        try testing.expect(edge.x >= 1 and edge.x <= 1918 and edge.y >= 1 and edge.y <= 1078);
    }
}

test "planSwipe kinds respect displacement tolerance and hold floors" {
    const testing = std.testing;
    var h = Humanizer.initWithSeed(2026, .{});

    const s_list = h.planSwipe(960, 700, 960, 300, .scroll_list, 300, 100, 1.0, 1920, 1080);
    const list_end = s_list.steps.slice()[s_list.steps.len - 1];
    const list_dy = @abs(list_end.y - s_list.start_y);
    try testing.expect(list_dy >= 380 and list_dy <= 420);
    try testing.expect(s_list.end_hold_us >= 80_000);

    const s_card = h.planSwipe(800, 400, 800, 700, .drag_card, 400, 0, 1.0, 1920, 1080);
    const card_end = s_card.steps.slice()[s_card.steps.len - 1];
    try testing.expect(@abs(card_end.x - s_card.start_x) >= 8);
    try testing.expect(card_end.y > s_card.start_y + 260);

    const s_map = h.planSwipe(600, 500, 1000, 500, .drag_map, 600, 500, 1.0, 1920, 1080);
    const map_end = s_map.steps.slice()[s_map.steps.len - 1];
    try testing.expect(@abs((map_end.x - s_map.start_x) - 400) <= 16);
    try testing.expect(s_map.end_hold_us >= 150_000 and s_map.end_hold_us <= 350_000);

    const s_touch = h.planSwipe(500, 800, 500, 300, .generic_touch, 320, 120, 1.0, 1920, 1080);
    try testing.expect(s_touch.steps.len >= 8);
    try testing.expect(s_touch.end_hold_us >= 80_000);
}

test "planDragLink hits close to every waypoint and stays in bounds" {
    const testing = std.testing;
    var h = Humanizer.initWithSeed(777, .{});
    const wps = [_]i32{ 360, 760, 520, 620, 680, 760, 840, 620, 1000, 760, 1160, 620 };
    const plan = h.planDragLink(&wps, 1.0, 1920, 1080);
    const steps = plan.steps.slice();
    try testing.expect(steps.len >= 20);
    for (steps) |s| {
        try testing.expect(s.x >= 1 and s.x <= 1918);
        try testing.expect(s.y >= 1 and s.y <= 1078);
    }
    for (0..6) |i| {
        const wx: f64 = @floatFromInt(wps[i * 2]);
        const wy: f64 = @floatFromInt(wps[i * 2 + 1]);
        var min_d: f64 = 1e9;
        for (steps) |s| {
            const d = std.math.hypot(@as(f64, @floatFromInt(s.x)) - wx, @as(f64, @floatFromInt(s.y)) - wy);
            if (d < min_d) min_d = d;
        }
        if (i == 0) {
            const ds = std.math.hypot(@as(f64, @floatFromInt(plan.start_x)) - wx, @as(f64, @floatFromInt(plan.start_y)) - wy);
            if (ds < min_d) min_d = ds;
        }
        try testing.expect(min_d < 16.0);
    }
}

test "statusJson emits valid JSON object" {
    const testing = std.testing;
    const h = Humanizer.initWithSeed(0xCAFEBABE, .{ .enabled = true, .preset = .fast });
    const js = try h.statusJson(testing.allocator);
    defer testing.allocator.free(js);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, js, .{});
    defer parsed.deinit();
    try testing.expect(parsed.value == .object);
    try testing.expect(parsed.value.object.get("enabled").?.bool == true);
    try testing.expectEqualStrings("fast", parsed.value.object.get("preset").?.string);
    const persona = parsed.value.object.get("persona").?.object;
    try testing.expectEqual(@as(usize, 6), persona.get("id").?.string.len);
}
