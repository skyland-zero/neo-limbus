//! Generic in-app self-update service (check signed manifest, download with resume,
//! verify, stage, apply via external updater helper).

const std = @import("std");
const env = @import("../env.zig");
const app_paths = @import("../app_paths.zig");
const api = @import("../protocol/api.zig");
const config = @import("config.zig");
const manifest_mod = @import("manifest.zig");
const pkg = @import("package.zig");
const patch_mod = @import("patch.zig");

pub const State = enum {
    idle,
    checking,
    up_to_date,
    available,
    downloading,
    ready,
    applying,
    err,
};

const CandidateAsset = struct {
    kind: manifest_mod.UpdateKind,
    url: []u8,
    size: u64,
    sha256: [32]u8,
};

pub const Service = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    root_dir: []u8,
    manifest_url: []u8,
    installed: bool,
    current_version: []u8,
    current_build: u64,
    can_update: bool,

    state: State = .idle,
    error_msg: []u8 = &.{},
    available_version: []u8 = &.{},
    available_build: u64 = 0,
    notes: []u8 = &.{},
    candidates: std.ArrayList(CandidateAsset) = .empty,
    active_candidate_idx: usize = 0,
    full_size: u64 = 0,
    last_update_ok: bool = true,
    last_update_version: []u8 = &.{},
    last_update_error: []u8 = &.{},
    mirror_mode: config.MirrorMode = .auto,
    custom_mirror_prefix: []u8 = &.{},
    preferred_mirror_prefix: []u8 = &.{},
    active_mirror: []u8 = &.{},

    progress_received: std.atomic.Value(u64) = .init(0),
    progress_total: std.atomic.Value(u64) = .init(0),
    cancel_flag: std.atomic.Value(bool) = .init(false),

    pub fn init(allocator: std.mem.Allocator, io: std.Io) !*Service {
        const self = try allocator.create(Service);
        errdefer allocator.destroy(self);
        const root = try app_paths.installDirAlloc(io, allocator);
        const manifest_url = try configuredManifestUrlAlloc(allocator);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .root_dir = root,
            .manifest_url = manifest_url,
            .installed = false,
            .current_version = try allocator.dupe(u8, api.server_version),
            .current_build = 0,
            .can_update = false,
        };
        self.loadInstalledInfo();
        self.loadLastStatus();
        self.loadMirrorConfig();
        return self;
    }

    fn setOwned(self: *Service, slot: *[]u8, value: []const u8) void {
        const dup = self.allocator.dupe(u8, value) catch return;
        if (slot.len > 0) self.allocator.free(slot.*);
        slot.* = dup;
    }

    fn loadInstalledInfo(self: *Service) void {
        const path = std.fs.path.join(self.allocator, &.{ self.root_dir, "version.json" }) catch return;
        defer self.allocator.free(path);
        const data = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(256 * 1024)) catch return;
        defer self.allocator.free(data);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, data, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const obj = parsed.value.object;
        if (obj.get("version")) |v| switch (v) {
            .string => |s| {
                self.setOwned(&self.current_version, s);
                self.installed = true;
            },
            else => {},
        };
        if (obj.get("build")) |v| switch (v) {
            .integer => |n| if (n >= 0) {
                self.current_build = @intCast(n);
            },
            else => {},
        };
        if (self.installed) {
            const helper = std.fs.path.join(self.allocator, &.{ self.root_dir, "bin", "automation-updater.exe" }) catch return;
            defer self.allocator.free(helper);
            self.can_update = if (std.Io.Dir.cwd().access(self.io, helper, .{})) |_| true else |_| false;
        }
    }

    fn loadLastStatus(self: *Service) void {
        const path = std.fs.path.join(self.allocator, &.{ self.root_dir, "updates", "last_status.json" }) catch return;
        defer self.allocator.free(path);
        const data = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(256 * 1024)) catch return;
        defer self.allocator.free(data);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, data, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const obj = parsed.value.object;
        if (obj.get("ok")) |v| switch (v) {
            .bool => |b| self.last_update_ok = b,
            else => {},
        };
        if (obj.get("version")) |v| switch (v) {
            .string => |s| self.setOwned(&self.last_update_version, s),
            else => {},
        };
        if (obj.get("error")) |v| switch (v) {
            .string => |s| self.setOwned(&self.last_update_error, s),
            else => {},
        };
    }

    fn mirrorConfigPathAlloc(self: *const Service) ![]u8 {
        return std.fs.path.join(self.allocator, &.{ self.root_dir, "config", "update_source.json" });
    }

    fn loadMirrorConfig(self: *Service) void {
        const path = self.mirrorConfigPathAlloc() catch return;
        defer self.allocator.free(path);
        const data = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(16 * 1024)) catch return;
        defer self.allocator.free(data);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, data, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const obj = parsed.value.object;
        if (obj.get("mode")) |v| switch (v) {
            .string => |s| if (config.MirrorMode.parse(s)) |m| {
                self.mirror_mode = m;
            },
            else => {},
        };
        if (obj.get("mirror_prefix")) |v| switch (v) {
            .string => |s| {
                if (config.normalizeMirrorPrefixAlloc(self.allocator, s)) |norm| {
                    defer self.allocator.free(norm);
                    self.setOwned(&self.custom_mirror_prefix, norm);
                } else |_| {}
            },
            else => {},
        };
    }

    pub fn setMirrorConfig(self: *Service, mode_str: []const u8, raw_prefix: []const u8) !void {
        const mode = config.MirrorMode.parse(mode_str) orelse return error.InvalidMirrorMode;
        const norm = try config.normalizeMirrorPrefixAlloc(self.allocator, raw_prefix);
        defer self.allocator.free(norm);

        const cfg_dir = try std.fs.path.join(self.allocator, &.{ self.root_dir, "config" });
        defer self.allocator.free(cfg_dir);
        std.Io.Dir.cwd().createDirPath(self.io, cfg_dir) catch return error.ConfigWriteFailed;

        const path = try self.mirrorConfigPathAlloc();
        defer self.allocator.free(path);
        var aw: std.Io.Writer.Allocating = .init(self.allocator);
        defer aw.deinit();
        try std.json.Stringify.value(.{
            .mode = mode.label(),
            .mirror_prefix = norm,
        }, .{}, &aw.writer);
        try aw.writer.writeByte('\n');
        const f = std.Io.Dir.cwd().createFile(self.io, path, .{}) catch return error.ConfigWriteFailed;
        defer f.close(self.io);
        f.writeStreamingAll(self.io, aw.written()) catch return error.ConfigWriteFailed;

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.mirror_mode = mode;
        self.setOwned(&self.custom_mirror_prefix, norm);
        self.setOwned(&self.preferred_mirror_prefix, "");
        self.setOwned(&self.active_mirror, "");
    }

    fn setErrorLocked(self: *Service, msg: []const u8) void {
        self.state = .err;
        self.setOwned(&self.error_msg, msg);
    }

    fn setError(self: *Service, msg: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.setErrorLocked(msg);
    }

    fn clearAssetLocked(self: *Service) void {
        for (self.candidates.items) |c| {
            self.allocator.free(c.url);
        }
        self.candidates.clearRetainingCapacity();
        self.active_candidate_idx = 0;
        self.full_size = 0;
    }

    fn activeAssetLocked(self: *const Service) ?CandidateAsset {
        if (self.active_candidate_idx >= self.candidates.items.len) return null;
        return self.candidates.items[self.active_candidate_idx];
    }

    fn pushCandidateLocked(self: *Service, kind: manifest_mod.UpdateKind, raw_asset: manifest_mod.Asset) !void {
        const abs_url = manifest_mod.resolveAssetUrl(self.allocator, self.manifest_url, raw_asset.url) catch return error.OutOfMemory;
        errdefer self.allocator.free(abs_url);
        if (!config.isAllowedFeedUrl(abs_url)) return error.InvalidAssetUrl;
        try self.candidates.append(self.allocator, .{
            .kind = kind,
            .url = abs_url,
            .size = raw_asset.size,
            .sha256 = raw_asset.sha256,
        });
    }

    fn fetchBytes(self: *Service, url: []const u8, limit: usize) ![]u8 {
        var client: std.http.Client = .{ .allocator = self.allocator, .io = self.io };
        defer client.deinit();
        var aw: std.Io.Writer.Allocating = .init(self.allocator);
        errdefer aw.deinit();
        const res = client.fetch(.{
            .location = .{ .url = url },
            .response_writer = &aw.writer,
        }) catch |err| {
            std.debug.print("[update] fetch {s} failed: {s}\n", .{ url, @errorName(err) });
            return error.FetchFailed;
        };
        if (res.status != .ok) {
            std.debug.print("[update] fetch {s} HTTP {s}\n", .{ url, @tagName(res.status) });
            return error.HttpStatus;
        }
        if (aw.written().len > limit) return error.ResponseTooLarge;
        return aw.toOwnedSlice();
    }

    pub fn check(self: *Service) !void {
        self.mutex.lockUncancelable(self.io);
        if (self.state == .downloading or self.state == .applying or self.state == .checking) {
            self.mutex.unlock(self.io);
            return error.Busy;
        }
        self.state = .checking;
        self.setOwned(&self.error_msg, "");
        self.mutex.unlock(self.io);

        self.performCheck() catch |err| {
            self.setError(@errorName(err));
            return err;
        };
    }

    fn performCheck(self: *Service) !void {
        self.mutex.lockUncancelable(self.io);
        const mode = self.mirror_mode;
        const custom_prefix = self.allocator.dupe(u8, self.custom_mirror_prefix) catch {
            self.mutex.unlock(self.io);
            return error.OutOfMemory;
        };
        const pref_prefix = self.allocator.dupe(u8, self.preferred_mirror_prefix) catch {
            self.allocator.free(custom_prefix);
            self.mutex.unlock(self.io);
            return error.OutOfMemory;
        };
        self.mutex.unlock(self.io);
        defer self.allocator.free(custom_prefix);
        defer self.allocator.free(pref_prefix);

        var fetched = try fetchSignedManifestWithMirrors(
            self.allocator,
            self.io,
            self.manifest_url,
            mode,
            custom_prefix,
            pref_prefix,
        );
        defer fetched.manifest.deinit();
        defer self.allocator.free(fetched.used_prefix);
        const m = &fetched.manifest;

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (config.isGithubUrl(self.manifest_url)) {
            self.setOwned(&self.preferred_mirror_prefix, fetched.used_prefix);
            self.setOwned(&self.active_mirror, config.mirrorLabel(fetched.used_prefix));
        } else {
            self.setOwned(&self.active_mirror, "custom");
        }
        const order = manifest_mod.compareVersion(m.version, self.current_version);
        const newer_build = order == .eq and m.build > self.current_build and self.current_build > 0;
        if (order != .gt and !newer_build) {
            self.state = .up_to_date;
            self.setOwned(&self.available_version, "");
            self.clearAssetLocked();
            self.setOwned(&self.notes, "");
            return;
        }
        self.clearAssetLocked();
        errdefer self.clearAssetLocked();

        // If the previous apply attempt failed for this exact target version, skip incremental
        // tiers and go straight to the full package so we never get stuck in a retry loop.
        const force_full = !self.last_update_ok and
            self.last_update_version.len > 0 and
            std.mem.eql(u8, self.last_update_version, m.version);
        const max_tier: manifest_mod.UpdateKind = if (force_full) .full else .patch;

        const best = m.selectBest(self.current_version, max_tier);
        try self.pushCandidateLocked(best.kind, best.asset);
        // Build monotonic fallback chain: patch -> delta (if smaller than full) -> full.
        if (best.kind == .patch) {
            const d_sel = m.selectBest(self.current_version, .delta);
            if (d_sel.kind == .delta) {
                self.pushCandidateLocked(.delta, d_sel.asset) catch {};
            }
        }
        if (best.kind != .full) {
            try self.pushCandidateLocked(.full, m.full);
        }

        self.full_size = m.full.size;
        self.active_candidate_idx = 0;
        self.setOwned(&self.available_version, m.version);
        self.available_build = m.build;
        self.setOwned(&self.notes, m.notes);
        self.progress_received.store(0, .release);
        self.progress_total.store(best.asset.size, .release);
        self.state = .available;
    }

    pub fn startDownload(self: *Service) !void {
        self.mutex.lockUncancelable(self.io);
        if (self.state == .downloading or self.state == .applying or self.state == .ready) {
            self.mutex.unlock(self.io);
            return error.Busy;
        }
        const cur = self.activeAssetLocked() orelse {
            self.mutex.unlock(self.io);
            return error.NoUpdate;
        };
        if (self.state != .available and self.state != .err) {
            self.mutex.unlock(self.io);
            return error.NoUpdate;
        }
        self.state = .downloading;
        self.setOwned(&self.error_msg, "");
        self.cancel_flag.store(false, .release);
        self.progress_received.store(0, .release);
        self.progress_total.store(cur.size, .release);
        self.mutex.unlock(self.io);

        const th = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, downloadWorker, .{self}) catch {
            self.setError("无法启动下载线程");
            return error.ThreadSpawnFailed;
        };
        th.detach();
    }

    pub fn cancelDownload(self: *Service) void {
        self.cancel_flag.store(true, .release);
    }

    fn cachePaths(self: *Service, version: []const u8, kind: manifest_mod.UpdateKind) !struct { cache_dir: []u8, final: []u8, part: []u8, stage: []u8 } {
        const cache_dir = try std.fs.path.join(self.allocator, &.{ self.root_dir, "updates", "cache" });
        const ext = if (kind == .patch) "nfpch" else "nfpkg";
        const fname = try std.fmt.allocPrint(self.allocator, "{s}-{s}.{s}", .{ version, kind.label(), ext });
        defer self.allocator.free(fname);
        const final = try std.fs.path.join(self.allocator, &.{ cache_dir, fname });
        const part = try std.fmt.allocPrint(self.allocator, "{s}.part", .{final});
        const stage = try std.fs.path.join(self.allocator, &.{ self.root_dir, "updates", "stage", version });
        return .{ .cache_dir = cache_dir, .final = final, .part = part, .stage = stage };
    }

    pub fn apply(self: *Service) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const active = self.activeAssetLocked() orelse return error.NotReady;
        if (self.state != .ready) return error.NotReady;
        if (!self.can_update) return error.UpdateUnavailable;
        const version = self.available_version;
        const build = self.available_build;
        const plan_mode = if (active.kind == .full) "full" else "delta";
        const stage = std.fs.path.join(self.allocator, &.{ self.root_dir, "updates", "stage", version }) catch return error.OutOfMemory;
        defer self.allocator.free(stage);
        std.Io.Dir.cwd().access(self.io, stage, .{}) catch return error.NotReady;
        const updates_dir = std.fs.path.join(self.allocator, &.{ self.root_dir, "updates" }) catch return error.OutOfMemory;
        defer self.allocator.free(updates_dir);
        std.Io.Dir.cwd().createDirPath(self.io, updates_dir) catch {};
        const plan_path = std.fmt.allocPrint(self.allocator, "{s}/plan-{s}.json", .{ updates_dir, version }) catch return error.OutOfMemory;
        defer self.allocator.free(plan_path);
        {
            var aw: std.Io.Writer.Allocating = .init(self.allocator);
            defer aw.deinit();
            std.json.Stringify.value(.{
                .version = version,
                .build = build,
                .install_root = self.root_dir,
                .stage_dir = stage,
                .mode = plan_mode,
                .remove_list = &[_][]const u8{},
                .relaunch = "Neo Limbus.exe",
            }, .{}, &aw.writer) catch return error.OutOfMemory;
            const f = std.Io.Dir.cwd().createFile(self.io, plan_path, .{}) catch return error.PlanWriteFailed;
            defer f.close(self.io);
            f.writeStreamingAll(self.io, aw.written()) catch return error.PlanWriteFailed;
        }
        const helper = std.fs.path.join(self.allocator, &.{ self.root_dir, "bin", "automation-updater.exe" }) catch return error.OutOfMemory;
        defer self.allocator.free(helper);
        const child = std.process.spawn(self.io, .{
            .argv = &.{ helper, "--apply-update", plan_path, "--quiet" },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
            .create_no_window = true,
        }) catch return error.UpdaterSpawnFailed;
        // Child is intentionally detached; the server exits immediately after replying.
        _ = child;
        self.state = .applying;
        const th = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, exitSoon, .{self}) catch return error.ThreadSpawnFailed;
        th.detach();
    }

    fn exitSoon(self: *Service) void {
        self.io.sleep(std.Io.Duration.fromMilliseconds(700), .awake) catch {};
        std.process.exit(0);
    }

    pub const VersionSnapshot = struct {
        installed: bool,
        version: []const u8,
        build: u64,
    };

    pub fn versionSnapshot(self: *Service) VersionSnapshot {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return .{ .installed = self.installed, .version = self.current_version, .build = self.current_build };
    }

    pub fn statusJson(self: *Service, allocator: std.mem.Allocator) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const active = self.activeAssetLocked();
        const st = api.UpdateStatus{
            .installed = self.installed,
            .can_update = self.can_update,
            .current_version = self.current_version,
            .current_build = self.current_build,
            .state = switch (self.state) {
                .idle => "idle",
                .checking => "checking",
                .up_to_date => "up_to_date",
                .available => "available",
                .downloading => "downloading",
                .ready => "ready",
                .applying => "applying",
                .err => "error",
            },
            .version = self.available_version,
            .notes = self.notes,
            .is_delta = if (active) |a| a.kind.isIncremental() else false,
            .update_kind = if (active) |a| a.kind.label() else "full",
            .download_size = if (active) |a| a.size else 0,
            .full_size = self.full_size,
            .progress = .{
                .received = self.progress_received.load(.acquire),
                .total = self.progress_total.load(.acquire),
            },
            .@"error" = self.error_msg,
            .last_update_ok = self.last_update_ok,
            .last_update_version = self.last_update_version,
            .last_update_error = self.last_update_error,
            .mirror_mode = self.mirror_mode.label(),
            .mirror_prefix = self.custom_mirror_prefix,
            .active_mirror = self.active_mirror,
        };
        return std.json.Stringify.valueAlloc(allocator, st, .{});
    }
};

pub fn configuredManifestUrlAlloc(allocator: std.mem.Allocator) ![]u8 {
    if (env.getAlloc(allocator, "AUTOMATION_UPDATE_URL")) |u| {
        if (u.len > 0) return u;
        allocator.free(u);
    }
    return allocator.dupe(u8, config.default_manifest_url);
}

fn fetchUrlBytes(allocator: std.mem.Allocator, io: std.Io, url: []const u8, limit: usize) ![]u8 {
    // Prefer built-in curl.exe on Windows for hard connect/read timeouts and env proxy support.
    if (std.process.run(allocator, io, .{
        .argv = &.{ "curl.exe", "-fsSL", "--connect-timeout", "6", "--max-time", "12", url },
        .stdout_limit = .limited(limit + 1),
        .stderr_limit = .limited(8 * 1024),
    })) |run| {
        defer allocator.free(run.stderr);
        switch (run.term) {
            .exited => |code| if (code == 0) {
                if (run.stdout.len > limit) {
                    allocator.free(run.stdout);
                    return error.ResponseTooLarge;
                }
                return run.stdout;
            },
            else => {},
        }
        std.debug.print("[update] curl fetch {s} failed: {s}\n", .{ url, std.mem.trim(u8, run.stderr, " \t\r\n") });
        allocator.free(run.stdout);
        return error.FetchFailed;
    } else |_| {}

    var client: std.http.Client = .{ .allocator = allocator, .io = io };
    defer client.deinit();
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    const res = client.fetch(.{
        .location = .{ .url = url },
        .response_writer = &aw.writer,
    }) catch |err| {
        std.debug.print("[update] fetch {s} failed: {s}\n", .{ url, @errorName(err) });
        return error.FetchFailed;
    };
    if (res.status != .ok) {
        std.debug.print("[update] fetch {s} HTTP {s}\n", .{ url, @tagName(res.status) });
        return error.HttpStatus;
    }
    if (aw.written().len > limit) return error.ResponseTooLarge;
    return aw.toOwnedSlice();
}

pub fn sigUrlAlloc(allocator: std.mem.Allocator, manifest_url: []const u8) ![]u8 {
    const cut = blk: {
        const q = std.mem.indexOfScalar(u8, manifest_url, '?');
        const h = std.mem.indexOfScalar(u8, manifest_url, '#');
        if (q != null and h != null) break :blk @min(q.?, h.?);
        break :blk q orelse (h orelse manifest_url.len);
    };
    return std.fmt.allocPrint(allocator, "{s}.sig{s}", .{ manifest_url[0..cut], manifest_url[cut..] });
}

pub const FetchedManifest = struct {
    manifest: manifest_mod.Manifest,
    used_prefix: []u8,
};

/// Downloads and Ed25519-verifies a release manifest trying ordered mirror prefixes first.
pub fn fetchSignedManifestWithMirrors(
    allocator: std.mem.Allocator,
    io: std.Io,
    manifest_url: []const u8,
    mode: config.MirrorMode,
    custom_prefix: []const u8,
    preferred_prefix: []const u8,
) !FetchedManifest {
    if (!config.isAllowedFeedUrl(manifest_url)) return error.InvalidFeedUrl;
    const base_sig_url = try sigUrlAlloc(allocator, manifest_url);
    defer allocator.free(base_sig_url);

    const prefixes = if (config.isGithubUrl(manifest_url))
        try config.buildMirrorPrefixesAlloc(allocator, mode, custom_prefix, preferred_prefix)
    else blk: {
        const one = try allocator.alloc([]u8, 1);
        one[0] = try allocator.dupe(u8, "");
        break :blk one;
    };
    defer {
        for (prefixes) |p| allocator.free(p);
        allocator.free(prefixes);
    }

    var last_err: anyerror = error.FetchFailed;
    for (prefixes) |prefix| {
        const m_url = try config.applyMirrorPrefixAlloc(allocator, prefix, manifest_url);
        defer allocator.free(m_url);
        const s_url = try config.applyMirrorPrefixAlloc(allocator, prefix, base_sig_url);
        defer allocator.free(s_url);

        const manifest_bytes = fetchUrlBytes(allocator, io, m_url, 2 * 1024 * 1024) catch |err| {
            last_err = err;
            std.debug.print("[update] mirror {s} manifest failed ({s})\n", .{ config.mirrorLabel(prefix), @errorName(err) });
            continue;
        };
        defer allocator.free(manifest_bytes);

        const sig_bytes = fetchUrlBytes(allocator, io, s_url, 128) catch |err| {
            last_err = err;
            std.debug.print("[update] mirror {s} sig failed ({s})\n", .{ config.mirrorLabel(prefix), @errorName(err) });
            continue;
        };
        defer allocator.free(sig_bytes);

        manifest_mod.verifySignature(manifest_bytes, sig_bytes, config.public_key_hex) catch {
            last_err = error.InvalidSignature;
            std.debug.print("[update] mirror {s} signature rejected\n", .{config.mirrorLabel(prefix)});
            continue;
        };

        const m = manifest_mod.parse(allocator, manifest_bytes) catch {
            last_err = error.InvalidManifest;
            std.debug.print("[update] mirror {s} invalid manifest json\n", .{config.mirrorLabel(prefix)});
            continue;
        };
        return .{
            .manifest = m,
            .used_prefix = try allocator.dupe(u8, prefix),
        };
    }
    return last_err;
}

/// Downloads and Ed25519-verifies a release manifest (latest.json + .sig).
pub fn fetchSignedManifest(allocator: std.mem.Allocator, io: std.Io, manifest_url: []const u8) !manifest_mod.Manifest {
    const res = try fetchSignedManifestWithMirrors(allocator, io, manifest_url, .direct, "", "");
    allocator.free(res.used_prefix);
    return res.manifest;
}

const ProgressSink = struct {
    writer: std.Io.Writer,
    fw: *std.Io.File.Writer,
    progress_received: *std.atomic.Value(u64),
    cancel_flag: *std.atomic.Value(bool),

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *ProgressSink = @alignCast(@fieldParentPtr("writer", w));
        const buffered = w.buffered();
        if (buffered.len > 0) {
            if (self.cancel_flag.load(.acquire)) return error.WriteFailed;
            self.fw.interface.writeAll(buffered) catch return error.WriteFailed;
            w.end = 0;
        }
        var consumed: usize = 0;
        for (data, 0..) |chunk, idx| {
            const reps = if (idx == data.len - 1) splat else 1;
            var r: usize = 0;
            while (r < reps) : (r += 1) {
                if (self.cancel_flag.load(.acquire)) return error.WriteFailed;
                if (chunk.len == 0) continue;
                self.fw.interface.writeAll(chunk) catch return error.WriteFailed;
                consumed += chunk.len;
            }
        }
        self.progress_received.store(self.fw.logicalPos(), .release);
        return consumed;
    }

    const vtable: std.Io.Writer.VTable = .{ .drain = drain };
};

/// Generic Range-resumable download with cancellation and SHA-256 verification.
pub fn downloadVerifiedFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    url: []const u8,
    part_path: []const u8,
    expected_size: u64,
    expected_sha: [32]u8,
    progress_received: *std.atomic.Value(u64),
    cancel_flag: *std.atomic.Value(bool),
) !void {
    if (!config.isAllowedFeedUrl(url)) return error.InvalidAssetUrl;
    var base: u64 = 0;
    if (std.Io.Dir.cwd().statFile(io, part_path, .{})) |st| {
        if (st.size > 0 and st.size < expected_size) base = st.size else if (st.size >= expected_size) {
            std.Io.Dir.cwd().deleteFile(io, part_path) catch {};
        }
    } else |_| {}

    var attempt: usize = 0;
    while (attempt < 2) : (attempt += 1) {
        const file = std.Io.Dir.cwd().createFile(io, part_path, .{ .truncate = base == 0, .read = false }) catch return error.CacheWriteFailed;
        var closed = false;
        defer if (!closed) file.close(io);
        var wbuf: [32 * 1024]u8 = undefined;
        var fw = file.writer(io, &wbuf);
        fw.pos = base;
        var sink_buf: [64 * 1024]u8 = undefined;
        var sink = ProgressSink{
            .writer = .{ .buffer = &sink_buf, .vtable = &ProgressSink.vtable },
            .fw = &fw,
            .progress_received = progress_received,
            .cancel_flag = cancel_flag,
        };
        var range_buf: [64]u8 = undefined;
        var range_hdr: [1]std.http.Header = undefined;
        var extra: []const std.http.Header = &.{};
        if (base > 0) {
            const val = std.fmt.bufPrint(&range_buf, "bytes={d}-", .{base}) catch "bytes=0-";
            range_hdr[0] = .{ .name = "Range", .value = val };
            extra = &range_hdr;
        }
        var client: std.http.Client = .{ .allocator = allocator, .io = io };
        defer client.deinit();
        const res = client.fetch(.{
            .location = .{ .url = url },
            .extra_headers = extra,
            .response_writer = &sink.writer,
        }) catch |err| {
            if (cancel_flag.load(.acquire)) return error.Canceled;
            std.debug.print("[update] download error: {s}\n", .{@errorName(err)});
            return error.DownloadFailed;
        };
        if (cancel_flag.load(.acquire)) return error.Canceled;
        sink.writer.flush() catch {
            if (cancel_flag.load(.acquire)) return error.Canceled;
            return error.CacheWriteFailed;
        };
        fw.interface.flush() catch {
            if (cancel_flag.load(.acquire)) return error.Canceled;
            return error.CacheWriteFailed;
        };
        if (cancel_flag.load(.acquire)) return error.Canceled;
        file.close(io);
        closed = true;
        if (res.status == .partial_content and base > 0) {
            // resumed ok
        } else if (res.status == .ok) {
            if (base > 0) {
                std.Io.Dir.cwd().deleteFile(io, part_path) catch {};
                base = 0;
                continue;
            }
        } else {
            return error.HttpStatus;
        }
        const st = std.Io.Dir.cwd().statFile(io, part_path, .{}) catch return error.CacheWriteFailed;
        if (st.size != expected_size) {
            std.Io.Dir.cwd().deleteFile(io, part_path) catch {};
            return error.SizeMismatch;
        }
        const digest = pkg.hashFile(io, part_path) catch return error.CacheWriteFailed;
        if (!std.mem.eql(u8, &digest, &expected_sha)) {
            std.Io.Dir.cwd().deleteFile(io, part_path) catch {};
            return error.ChecksumMismatch;
        }
        progress_received.store(expected_size, .release);
        return;
    }
    return error.DownloadFailed;
}

fn downloadToFile(svc: *Service, url: []const u8, part_path: []const u8, expected_size: u64, expected_sha: [32]u8) !void {
    return downloadVerifiedFile(
        svc.allocator,
        svc.io,
        url,
        part_path,
        expected_size,
        expected_sha,
        &svc.progress_received,
        &svc.cancel_flag,
    );
}

fn downloadWorker(svc: *Service) void {
    const alloc = svc.allocator;
    svc.mutex.lockUncancelable(svc.io);
    const total_candidates = svc.candidates.items.len;
    if (total_candidates == 0 or svc.active_candidate_idx >= total_candidates) {
        svc.mutex.unlock(svc.io);
        svc.setError("没有可用的更新包");
        return;
    }
    const start_idx = svc.active_candidate_idx;
    const version = svc.allocator.dupe(u8, svc.available_version) catch {
        svc.mutex.unlock(svc.io);
        svc.setError("内存不足");
        return;
    };
    svc.mutex.unlock(svc.io);
    defer alloc.free(version);

    var idx = start_idx;
    var last_err_name: []const u8 = "DownloadFailed";
    while (idx < total_candidates) : (idx += 1) {
        svc.mutex.lockUncancelable(svc.io);
        if (idx >= svc.candidates.items.len) {
            svc.mutex.unlock(svc.io);
            break;
        }
        const cand = svc.candidates.items[idx];
        const url = alloc.dupe(u8, cand.url) catch {
            svc.mutex.unlock(svc.io);
            svc.setError("内存不足");
            return;
        };
        const sha = cand.sha256;
        const size = cand.size;
        const kind = cand.kind;
        svc.active_candidate_idx = idx;
        svc.progress_received.store(0, .release);
        svc.progress_total.store(size, .release);
        svc.mutex.unlock(svc.io);
        defer alloc.free(url);

        const paths = svc.cachePaths(version, kind) catch {
            svc.setError("路径分配失败");
            return;
        };
        defer alloc.free(paths.cache_dir);
        defer alloc.free(paths.final);
        defer alloc.free(paths.part);
        defer alloc.free(paths.stage);
        std.Io.Dir.cwd().createDirPath(svc.io, paths.cache_dir) catch {};

        const dl_ok = blk: {
            svc.mutex.lockUncancelable(svc.io);
            const m_mode = svc.mirror_mode;
            const m_custom = alloc.dupe(u8, svc.custom_mirror_prefix) catch {
                svc.mutex.unlock(svc.io);
                last_err_name = "OutOfMemory";
                break :blk false;
            };
            const m_pref = alloc.dupe(u8, svc.preferred_mirror_prefix) catch {
                alloc.free(m_custom);
                svc.mutex.unlock(svc.io);
                last_err_name = "OutOfMemory";
                break :blk false;
            };
            svc.mutex.unlock(svc.io);
            defer alloc.free(m_custom);
            defer alloc.free(m_pref);

            const prefixes = (if (config.isGithubUrl(url))
                config.buildMirrorPrefixesAlloc(alloc, m_mode, m_custom, m_pref)
            else single: {
                const one = alloc.alloc([]u8, 1) catch break :single error.OutOfMemory;
                one[0] = alloc.dupe(u8, "") catch {
                    alloc.free(one);
                    break :single error.OutOfMemory;
                };
                break :single one;
            }) catch {
                last_err_name = "OutOfMemory";
                break :blk false;
            };
            defer {
                for (prefixes) |p| alloc.free(p);
                alloc.free(prefixes);
            }

            for (prefixes) |prefix| {
                const attempt_url = config.applyMirrorPrefixAlloc(alloc, prefix, url) catch {
                    last_err_name = "OutOfMemory";
                    continue;
                };
                defer alloc.free(attempt_url);

                svc.mutex.lockUncancelable(svc.io);
                if (config.isGithubUrl(url)) {
                    svc.setOwned(&svc.active_mirror, config.mirrorLabel(prefix));
                }
                svc.progress_received.store(0, .release);
                svc.mutex.unlock(svc.io);

                downloadToFile(svc, attempt_url, paths.part, size, sha) catch |err| {
                    if (err == error.Canceled) {
                        svc.mutex.lockUncancelable(svc.io);
                        svc.cancel_flag.store(false, .release);
                        svc.setOwned(&svc.error_msg, "已取消");
                        svc.state = if (svc.candidates.items.len > 0) .available else .idle;
                        svc.mutex.unlock(svc.io);
                        return;
                    }
                    last_err_name = @errorName(err);
                    std.Io.Dir.cwd().deleteFile(svc.io, paths.part) catch {};
                    std.debug.print("[update] {s} via {s} failed ({s}), trying next mirror\n", .{ kind.label(), config.mirrorLabel(prefix), last_err_name });
                    continue;
                };

                if (config.isGithubUrl(url)) {
                    svc.mutex.lockUncancelable(svc.io);
                    svc.setOwned(&svc.preferred_mirror_prefix, prefix);
                    svc.setOwned(&svc.active_mirror, config.mirrorLabel(prefix));
                    svc.mutex.unlock(svc.io);
                }
                break :blk true;
            }
            break :blk false;
        };

        if (!dl_ok) {
            if (idx + 1 < total_candidates) {
                std.debug.print("[update] {s} download failed ({s}), falling back to next tier\n", .{ kind.label(), last_err_name });
                continue;
            }
            svc.setError(last_err_name);
            return;
        }

        std.Io.Dir.cwd().deleteFile(svc.io, paths.final) catch {};
        std.Io.Dir.cwd().rename(paths.part, std.Io.Dir.cwd(), paths.final, svc.io) catch {
            copyFileRaw(svc.io, alloc, paths.part, paths.final) catch {
                last_err_name = "CacheWriteFailed";
                if (idx + 1 < total_candidates) continue;
                svc.setError("无法保存更新包");
                return;
            };
            std.Io.Dir.cwd().deleteFile(svc.io, paths.part) catch {};
        };

        // Stage into updates/stage/<version> (never touches install_root directly).
        std.Io.Dir.cwd().deleteTree(svc.io, paths.stage) catch {};
        const stage_ok = blk: {
            if (kind == .patch) {
                var parch = patch_mod.open(alloc, svc.io, paths.final) catch |err| {
                    last_err_name = @errorName(err);
                    break :blk false;
                };
                defer parch.deinit();
                _ = patch_mod.apply(&parch, svc.io, svc.root_dir, paths.stage, null) catch |err| {
                    last_err_name = @errorName(err);
                    break :blk false;
                };
            } else {
                var archive = pkg.open(alloc, svc.io, paths.final, .{}) catch |err| {
                    last_err_name = @errorName(err);
                    break :blk false;
                };
                defer archive.deinit();
                _ = pkg.extract(&archive, svc.io, paths.stage, null) catch |err| {
                    last_err_name = @errorName(err);
                    break :blk false;
                };
            }
            break :blk true;
        };

        if (!stage_ok) {
            std.Io.Dir.cwd().deleteFile(svc.io, paths.final) catch {};
            std.Io.Dir.cwd().deleteTree(svc.io, paths.stage) catch {};
            if (idx + 1 < total_candidates) {
                std.debug.print("[update] {s} stage failed ({s}), falling back to next tier\n", .{ kind.label(), last_err_name });
                continue;
            }
            svc.setError(last_err_name);
            return;
        }

        svc.mutex.lockUncancelable(svc.io);
        svc.cancel_flag.store(false, .release);
        svc.state = .ready;
        svc.setOwned(&svc.error_msg, "");
        svc.progress_received.store(size, .release);
        svc.progress_total.store(size, .release);
        svc.mutex.unlock(svc.io);
        return;
    }
    svc.setError(last_err_name);
}

pub fn copyFileRaw(io: std.Io, alloc: std.mem.Allocator, src: []const u8, dst: []const u8) !void {
    _ = alloc;
    const sf = try std.Io.Dir.cwd().openFile(io, src, .{});
    defer sf.close(io);
    const df = try std.Io.Dir.cwd().createFile(io, dst, .{});
    defer df.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var fr = sf.reader(io, &buf);
    while (true) {
        const n = fr.interface.readSliceShort(buf[0..]) catch return error.ReadFailed;
        if (n == 0) break;
        try df.writeStreamingAll(io, buf[0..n]);
    }
}
