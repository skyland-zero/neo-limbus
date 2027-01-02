//! NEO-LIMBUS-Setup.exe — self-extracting per-user installer (Win32 Fluent 2 GUI, --silent / /S / /VERYSILENT).

const std = @import("std");
const core = @import("updater_core");
const win = @import("tool_common").win32;
const fsops = @import("tool_common").fsops;
const ui = @import("tool_common").ui_kit;

const APP_NAME = "Neo Limbus";
const APP_EXE = "Neo Limbus.exe";
const FOOTER_V1_LEN: usize = 56;
const FOOTER_V2_LEN: usize = 120;
const FOOTER_V1_MAGIC = "NEOFPKG1";
const FOOTER_V2_MAGIC = "NEOFPKG2";
const MUTEX_NAME = "Local\\NeoLimbusSetupMutex";
const DISK_SAFETY_MARGIN: u64 = 64 * 1024 * 1024;
const MIN_WGC_BUILD: u32 = 18362; // Windows 10 1903

const ExitCode = enum(u8) {
    ok = 0,
    generic = 1,
    invalid_args = 2,
    invalid_dir = 3,
    low_disk = 4,
    bad_package = 5,
    extract_failed = 6,
    already_running = 7,
    cancelled = 8,
};

const Globals = struct {
    var io: std.Io = undefined;
    var alloc: std.mem.Allocator = undefined;
    var hwnd: ?win.HWND = null;
    var quiet = false;
    var no_shortcuts = false;
    var no_launch = false;
    var launch_after = true;
    var desktop_shortcut = false;
    var allow_unsigned = false;
    var mock = false;
    var log_path: ?[]const u8 = null;
    var target: []const u8 = "";
    var existing_ver: ?[]const u8 = null;
    var status_mu: std.Io.Mutex = .init;
    var status_buf: [512]u8 = undefined;
    var status_len: usize = 0;
    var percent: std.atomic.Value(u32) = .init(0);
    var cancel_requested: std.atomic.Value(bool) = .init(false);
    var exit_code: ExitCode = .ok;
    var failed = false;
    var cancelled = false;
    var completed = false;
    var fail_msg: []const u8 = "";
    var warn_msg: []const u8 = "";
    var running = false;
    var edit_focused = false;
    var check_desktop_hovered = false;
    var check_launch_hovered = false;
    var dpi: u32 = 96;
    var app_icon: ?win.HICON = null;
    var hinst: ?win.HINSTANCE = null;
    var edit_font: ?win.HFONT = null;
    var card_brush: ?win.HBRUSH = null;
};

fn setStatus(io: std.Io, text: []const u8, pct: u32) void {
    Globals.status_mu.lockUncancelable(io);
    const n = @min(text.len, Globals.status_buf.len);
    @memcpy(Globals.status_buf[0..n], text[0..n]);
    Globals.status_len = n;
    Globals.status_mu.unlock(io);
    Globals.percent.store(pct, .release);
    if (Globals.hwnd) |h| _ = win.PostMessageW(h, win.WM_APP + 1, @intCast(pct), 0);
}

fn logLine(msg: []const u8) void {
    const alloc = Globals.alloc;
    if (Globals.log_path) |custom| {
        fsops.appendLog(alloc, Globals.io, custom, msg);
        return;
    }
    const temp = win.getFolderPath(alloc, win.CSIDL_LOCAL_APPDATA) catch return;
    defer alloc.free(temp);
    const p = std.fs.path.join(alloc, &.{ temp, "NEO-LIMBUS-install.log" }) catch return;
    defer alloc.free(p);
    fsops.appendLog(alloc, Globals.io, p, msg);
}

fn fail(io: std.Io, alloc: std.mem.Allocator, code: ExitCode, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(alloc, fmt, args) catch "install failed";
    Globals.failed = true;
    Globals.cancelled = false;
    Globals.exit_code = code;
    Globals.fail_msg = msg;
    logLine(msg);
    if (Globals.hwnd) |h| _ = win.PostMessageW(h, win.WM_APP + 2, 0, 0);
    _ = io;
}

fn finishCancelled(io: std.Io) void {
    Globals.failed = false;
    Globals.cancelled = true;
    Globals.exit_code = .cancelled;
    logLine("install: cancelled by user");
    if (Globals.hwnd) |h| _ = win.PostMessageW(h, win.WM_APP + 2, 2, 0);
    _ = io;
}

fn finishOk(io: std.Io) void {
    Globals.failed = false;
    Globals.cancelled = false;
    Globals.exit_code = .ok;
    logLine("install: success");
    if (Globals.hwnd) |h| _ = win.PostMessageW(h, win.WM_APP + 2, 1, 0);
    _ = io;
}

fn appendWarning(alloc: std.mem.Allocator, msg: []const u8) void {
    logLine(msg);
    if (Globals.warn_msg.len == 0) {
        Globals.warn_msg = alloc.dupe(u8, msg) catch msg;
    } else {
        Globals.warn_msg = std.fmt.allocPrint(alloc, "{s}\n{s}", .{ Globals.warn_msg, msg }) catch Globals.warn_msg;
    }
}

fn isAlpha(c: u8) bool {
    return (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z');
}

fn containsAsciiFold(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0 or haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var match = true;
        for (needle, 0..) |nc, j| {
            if (std.ascii.toLower(haystack[i + j]) != std.ascii.toLower(nc)) {
                match = false;
                break;
            }
        }
        if (match) return true;
    }
    return false;
}

fn eqlAsciiFold(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (std.ascii.toLower(x) != std.ascii.toLower(y)) return false;
    }
    return true;
}

/// Validates a per-user Windows install directory path. Returns an error message or null if acceptable.
fn validateInstallTarget(target: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, target, " \t\r\n");
    if (trimmed.len < 4) return "安装目录无效或过短";
    if (trimmed.len >= 2 and trimmed[0] == '\\' and trimmed[1] == '\\') return "不支持直接安装到网络路径（UNC）";
    if (!(trimmed.len >= 3 and isAlpha(trimmed[0]) and trimmed[1] == ':' and (trimmed[2] == '\\' or trimmed[2] == '/'))) {
        return "安装目录必须是本地绝对路径（如 C:\\Users\\...\\NEO-LIMBUS）";
    }
    const rest = trimmed[3..];
    var clean_end = rest.len;
    while (clean_end > 0 and (rest[clean_end - 1] == '\\' or rest[clean_end - 1] == '/')) {
        clean_end -= 1;
    }
    if (clean_end == 0) return "不能直接安装到磁盘根目录，请选择子文件夹";
    const sub = rest[0..clean_end];
    for (sub) |ch| {
        if (ch < 0x20 or ch == '<' or ch == '>' or ch == '"' or ch == '|' or ch == '?' or ch == '*' or ch == ':') {
            return "安装路径包含非法字符";
        }
    }
    if (eqlAsciiFold(sub, "Windows") or containsAsciiFold(trimmed, "\\Windows\\") or containsAsciiFold(trimmed, "/Windows/")) {
        return "不能安装到 Windows 系统目录";
    }
    if (eqlAsciiFold(sub, "Program Files") or containsAsciiFold(trimmed, "\\Program Files\\") or
        eqlAsciiFold(sub, "Program Files (x86)") or containsAsciiFold(trimmed, "\\Program Files (x86)\\") or
        eqlAsciiFold(sub, "ProgramData") or containsAsciiFold(trimmed, "\\ProgramData\\"))
    {
        return "当前安装器无需管理员权限，请选择当前用户目录（如 %LOCALAPPDATA%\\Programs\\NEO-LIMBUS）";
    }
    if (eqlAsciiFold(sub, "Users")) return "不能直接安装到 Users 根目录";
    return null;
}

/// Parses numeric prefix major.minor.patch; returns -1 if a < b, 0 if equal, 1 if a > b.
fn compareSemver(a: []const u8, b: []const u8) i8 {
    var ia = std.mem.splitScalar(u8, a, '.');
    var ib = std.mem.splitScalar(u8, b, '.');
    var k: usize = 0;
    while (k < 3) : (k += 1) {
        const sa = ia.next() orelse "0";
        const sb = ib.next() orelse "0";
        const pa = parseLeadingUint(sa);
        const pb = parseLeadingUint(sb);
        if (pa < pb) return -1;
        if (pa > pb) return 1;
    }
    return 0;
}

fn parseLeadingUint(s: []const u8) u64 {
    var end: usize = 0;
    while (end < s.len and s[end] >= '0' and s[end] <= '9') : (end += 1) {}
    if (end == 0) return 0;
    return std.fmt.parseInt(u64, s[0..end], 10) catch 0;
}

fn listProgramEntries(io: std.Io, alloc: std.mem.Allocator, root: []const u8) std.ArrayList([]u8) {
    var names: std.ArrayList([]u8) = .empty;
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return names;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const hit = switch (fsops.classifyEntry(io, dir, entry.name)) {
            .dir => fsops.isProgramDir(entry.name),
            .file => fsops.isProgramRootFile(entry.name),
            .other => false,
        };
        if (hit) names.append(alloc, alloc.dupe(u8, entry.name) catch continue) catch {};
    }
    return names;
}

/// Lists every top-level file/dir inside the extracted stage directory so future
/// shipped root files are never silently skipped by an outdated allowlist.
fn listAllStageEntries(io: std.Io, alloc: std.mem.Allocator, stage_dir: []const u8) std.ArrayList([]u8) {
    var names: std.ArrayList([]u8) = .empty;
    var dir = std.Io.Dir.cwd().openDir(io, stage_dir, .{ .iterate = true }) catch return names;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        const kind = fsops.classifyEntry(io, dir, entry.name);
        if (kind == .dir or kind == .file) {
            names.append(alloc, alloc.dupe(u8, entry.name) catch continue) catch {};
        }
    }
    return names;
}

fn freeNameList(alloc: std.mem.Allocator, names: *std.ArrayList([]u8)) void {
    for (names.items) |n| alloc.free(n);
    names.deinit(alloc);
}

fn restoreStagedEntries(io: std.Io, alloc: std.mem.Allocator, target: []const u8, backup_dir: []const u8, moved_in: []const []u8, backed_up: []const []u8) void {
    for (moved_in) |name| {
        const p = std.fs.path.join(alloc, &.{ target, name }) catch continue;
        defer alloc.free(p);
        fsops.removePath(io, p);
    }
    for (backed_up) |name| {
        const src = std.fs.path.join(alloc, &.{ backup_dir, name }) catch continue;
        defer alloc.free(src);
        const dst = std.fs.path.join(alloc, &.{ target, name }) catch continue;
        defer alloc.free(dst);
        fsops.movePath(io, src, dst) catch {};
    }
}

const FooterInfo = struct {
    offset: u64,
    len: u64,
    digest: [32]u8,
    signed: bool,
};

fn parseFooterBytes(tail: []const u8, file_size: u64) !FooterInfo {
    if (tail.len >= FOOTER_V2_LEN) {
        const f = tail[tail.len - FOOTER_V2_LEN ..];
        if (std.mem.eql(u8, f[0..8], FOOTER_V2_MAGIC)) {
            const offset = std.mem.readInt(u64, f[8..16], .little);
            const len = std.mem.readInt(u64, f[16..24], .little);
            var digest: [32]u8 = undefined;
            @memcpy(&digest, f[24..56]);
            const end1 = std.math.add(u64, offset, len) catch return error.InvalidPackage;
            const end2 = std.math.add(u64, end1, FOOTER_V2_LEN) catch return error.InvalidPackage;
            if (end2 != file_size) return error.InvalidPackage;
            try core.manifest.verifySignature(f[0..56], f[56..120], core.config.public_key_hex);
            return .{ .offset = offset, .len = len, .digest = digest, .signed = true };
        }
    }
    if (tail.len >= FOOTER_V1_LEN) {
        const f = tail[tail.len - FOOTER_V1_LEN ..];
        if (std.mem.eql(u8, f[0..8], FOOTER_V1_MAGIC)) {
            const offset = std.mem.readInt(u64, f[8..16], .little);
            const len = std.mem.readInt(u64, f[16..24], .little);
            var digest: [32]u8 = undefined;
            @memcpy(&digest, f[24..56]);
            const end1 = std.math.add(u64, offset, len) catch return error.InvalidPackage;
            const end2 = std.math.add(u64, end1, FOOTER_V1_LEN) catch return error.InvalidPackage;
            if (end2 != file_size) return error.InvalidPackage;
            return .{ .offset = offset, .len = len, .digest = digest, .signed = false };
        }
    }
    return error.InvalidPackage;
}

fn readFooter(io: std.Io, self_path: []const u8, allow_unsigned: bool) !FooterInfo {
    const f = try std.Io.Dir.cwd().openFile(io, self_path, .{});
    defer f.close(io);
    const st = try std.Io.Dir.cwd().statFile(io, self_path, .{});
    if (st.size < FOOTER_V1_LEN) return error.InvalidPackage;
    const read_len: usize = @intCast(@min(st.size, FOOTER_V2_LEN));
    var tail: [FOOTER_V2_LEN]u8 = undefined;
    const got = try f.readPositionalAll(io, tail[0..read_len], st.size - read_len);
    if (got != read_len) return error.InvalidPackage;
    const info = try parseFooterBytes(tail[0..read_len], st.size);
    if (!info.signed and !allow_unsigned) return error.UnsignedPackage;

    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [64 * 1024]u8 = undefined;
    var pos: u64 = 0;
    while (pos < info.len) {
        if (Globals.cancel_requested.load(.acquire)) return error.Cancelled;
        const want: usize = @intCast(@min(info.len - pos, buf.len));
        const got_n = try f.readPositionalAll(io, buf[0..want], info.offset + pos);
        if (got_n != want) return error.InvalidPackage;
        hasher.update(buf[0..got_n]);
        pos += got_n;
    }
    var actual: [32]u8 = undefined;
    hasher.final(&actual);
    if (!std.mem.eql(u8, &actual, &info.digest)) return error.ChecksumMismatch;
    return info;
}

const ProgCtx = struct {
    io: std.Io,
    quiet: bool,

    fn cb(ctx: *anyopaque, done: usize, total: usize, bytes_done: u64, bytes_total: u64) void {
        const self: *ProgCtx = @ptrCast(@alignCast(ctx));
        const raw_pct: u64 = if (bytes_total > 0) @min(@as(u64, 100), (bytes_done * 100) / bytes_total) else 0;
        // Map extraction to 6%..90% so post-extract stop/swap steps never jump backwards.
        const pct: u32 = @intCast(6 + (raw_pct * 84) / 100);
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "正在解压文件 {d}/{d}…", .{ done, total }) catch "正在解压文件…";
        setStatus(self.io, msg, pct);
        _ = self.quiet;
    }
};

fn installShortcuts(alloc: std.mem.Allocator, root: []const u8, desktop: bool) void {
    const exe = std.fs.path.join(alloc, &.{ root, APP_EXE }) catch return;
    defer alloc.free(exe);
    if (win.getFolderPath(alloc, win.CSIDL_PROGRAMS)) |programs| {
        defer alloc.free(programs);
        const lnk = std.fs.path.join(alloc, &.{ programs, APP_NAME ++ ".lnk" }) catch null;
        if (lnk) |l| {
            defer alloc.free(l);
            win.createShortcut(alloc, l, exe, APP_NAME, root) catch |err| {
                const msg = std.fmt.allocPrint(alloc, "创建开始菜单快捷方式失败：{s}", .{@errorName(err)}) catch "创建开始菜单快捷方式失败";
                appendWarning(alloc, msg);
            };
        }
    } else |err| {
        const msg = std.fmt.allocPrint(alloc, "定位开始菜单目录失败：{s}", .{@errorName(err)}) catch "定位开始菜单目录失败";
        appendWarning(alloc, msg);
    }
    if (desktop) {
        if (win.getFolderPath(alloc, win.CSIDL_DESKTOPDIRECTORY)) |desk| {
            defer alloc.free(desk);
            const lnk = std.fs.path.join(alloc, &.{ desk, APP_NAME ++ ".lnk" }) catch null;
            if (lnk) |l| {
                defer alloc.free(l);
                win.createShortcut(alloc, l, exe, APP_NAME, root) catch |err| {
                    const msg = std.fmt.allocPrint(alloc, "创建桌面快捷方式失败：{s}", .{@errorName(err)}) catch "创建桌面快捷方式失败";
                    appendWarning(alloc, msg);
                };
            }
        } else |err| {
            const msg = std.fmt.allocPrint(alloc, "定位桌面目录失败：{s}", .{@errorName(err)}) catch "定位桌面目录失败";
            appendWarning(alloc, msg);
        }
    }
}

fn registerUninstall(alloc: std.mem.Allocator, root: []const u8, version: []const u8, estimated_kb: u32) void {
    const exe = std.fs.path.join(alloc, &.{ root, APP_EXE }) catch return;
    defer alloc.free(exe);
    const helper = std.fs.path.join(alloc, &.{ root, "bin", "automation-updater.exe" }) catch return;
    defer alloc.free(helper);
    const uninstall_cmd = std.fmt.allocPrint(alloc, "\"{s}\" --uninstall", .{helper}) catch return;
    defer alloc.free(uninstall_cmd);
    const quiet_cmd = std.fmt.allocPrint(alloc, "{s} --quiet", .{uninstall_cmd}) catch return;
    defer alloc.free(quiet_cmd);
    win.registerUninstall(alloc, root, version, estimated_kb, uninstall_cmd, quiet_cmd, exe) catch |err| {
        const msg = std.fmt.allocPrint(alloc, "注册系统卸载项失败：{s}", .{@errorName(err)}) catch "注册系统卸载项失败";
        appendWarning(alloc, msg);
    };
}

fn readVersion(io: std.Io, alloc: std.mem.Allocator, root: []const u8) struct { version: []const u8, build: u64 } {
    const path = std.fs.path.join(alloc, &.{ root, "version.json" }) catch return .{ .version = "0.0.0", .build = 0 };
    defer alloc.free(path);
    const data = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(1024 * 1024)) catch return .{ .version = "0.0.0", .build = 0 };
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, data, .{}) catch return .{ .version = "0.0.0", .build = 0 };
    if (parsed.value != .object) return .{ .version = "0.0.0", .build = 0 };
    const obj = parsed.value.object;
    var version: []const u8 = "0.0.0";
    if (obj.get("version")) |v| switch (v) {
        .string => |s| version = s,
        else => {},
    };
    var build: u64 = 0;
    if (obj.get("build")) |v| switch (v) {
        .integer => |n| if (n >= 0) {
            build = @intCast(n);
        },
        else => {},
    };
    return .{ .version = version, .build = build };
}

fn runEnvironmentChecks(alloc: std.mem.Allocator) void {
    const osver = win.windowsVersion();
    if (osver.major > 0 and (osver.major < 10 or (osver.major == 10 and osver.build < MIN_WGC_BUILD))) {
        const msg = std.fmt.allocPrint(alloc, "提示：当前系统构建号 {d} 低于 Windows 10 1903 (18362)，将无法启用 WGC 捕获（自动回退兼容模式）。", .{osver.build}) catch "提示：系统版本低于 Win10 1903，WGC 将不可用。";
        appendWarning(alloc, msg);
    }
}

fn runInstallerWorker() void {
    const io = Globals.io;
    const alloc = Globals.alloc;
    Globals.warn_msg = "";
    Globals.cancel_requested.store(false, .release);

    const target = alloc.dupe(u8, Globals.target) catch return;
    defer alloc.free(target);
    if (validateInstallTarget(target)) |err_msg| {
        fail(io, alloc, .invalid_dir, "{s}", .{err_msg});
        return;
    }

    runEnvironmentChecks(alloc);
    setStatus(io, "正在校验安装包签名与完整性…", 2);
    const self_path = win.selfExePath(alloc) catch {
        fail(io, alloc, .bad_package, "无法读取安装程序路径", .{});
        return;
    };
    defer alloc.free(self_path);
    const footer = readFooter(io, self_path, Globals.allow_unsigned) catch |err| switch (err) {
        error.Cancelled => {
            finishCancelled(io);
            return;
        },
        error.UnsignedPackage => {
            fail(io, alloc, .bad_package, "安装包缺少发布者 Ed25519 签名，已拒绝安装（开发测试可传 --allow-unsigned）", .{});
            return;
        },
        else => {
            fail(io, alloc, .bad_package, "安装包损坏或签名校验失败（{s}）", .{@errorName(err)});
            return;
        },
    };
    if (!footer.signed) {
        appendWarning(alloc, "注意：当前安装包为未签名的 NEOFPKG1 开发包（--allow-unsigned）。");
    }

    setStatus(io, "正在读取安装包信息…", 4);
    var archive = core.package.open(alloc, io, self_path, .{ .offset = footer.offset, .max_len = footer.len }) catch |err| {
        fail(io, alloc, .bad_package, "无法读取安装载荷: {s}", .{@errorName(err)});
        return;
    };
    var archive_open = true;
    defer if (archive_open) archive.deinit();

    const required_bytes = std.math.add(u64, archive.uncompressed_total, DISK_SAFETY_MARGIN) catch archive.uncompressed_total;
    if (win.freeDiskBytes(alloc, target)) |free_bytes| {
        if (free_bytes < required_bytes) {
            const need_mb = (required_bytes + 1024 * 1024 - 1) / (1024 * 1024);
            const free_mb = free_bytes / (1024 * 1024);
            fail(io, alloc, .low_disk, "目标磁盘空间不足：需要约 {d} MiB，当前可用 {d} MiB。", .{ need_mb, free_mb });
            return;
        }
    }

    setStatus(io, "正在准备安装目录…", 5);
    std.Io.Dir.cwd().createDirPath(io, target) catch |err| {
        fail(io, alloc, .invalid_dir, "无法创建安装目录: {s}", .{@errorName(err)});
        return;
    };

    const pid = win.GetCurrentProcessId();
    const stage_name = std.fmt.allocPrint(alloc, ".install-stage-{d}", .{pid}) catch {
        fail(io, alloc, .generic, "内存不足", .{});
        return;
    };
    defer alloc.free(stage_name);
    const backup_name = std.fmt.allocPrint(alloc, ".install-backup-{d}", .{pid}) catch {
        fail(io, alloc, .generic, "内存不足", .{});
        return;
    };
    defer alloc.free(backup_name);
    const stage_dir = std.fs.path.join(alloc, &.{ target, stage_name }) catch {
        fail(io, alloc, .generic, "内存不足", .{});
        return;
    };
    defer alloc.free(stage_dir);
    const backup_dir = std.fs.path.join(alloc, &.{ target, backup_name }) catch {
        fail(io, alloc, .generic, "内存不足", .{});
        return;
    };
    defer alloc.free(backup_dir);
    fsops.removePath(io, stage_dir);
    defer fsops.removePath(io, stage_dir);

    setStatus(io, "正在解压文件…", 6);
    var progress = ProgCtx{ .io = io, .quiet = Globals.quiet };
    const extracted_bytes = core.package.extractCancellable(&archive, io, stage_dir, .{ .ctx = &progress, .cb = ProgCtx.cb }, &Globals.cancel_requested) catch |err| switch (err) {
        error.Cancelled => {
            archive.deinit();
            archive_open = false;
            finishCancelled(io);
            return;
        },
        else => {
            archive.deinit();
            archive_open = false;
            fail(io, alloc, .extract_failed, "解压失败: {s}", .{@errorName(err)});
            return;
        },
    };
    archive.deinit();
    archive_open = false;

    if (Globals.cancel_requested.load(.acquire)) {
        finishCancelled(io);
        return;
    }

    // Warn on downgrade inside GUI (never silently replace newer version with older).
    const staged_ver = readVersion(io, alloc, stage_dir);
    const existing_local = readVersion(io, alloc, target);
    const prev_ver = if (!std.mem.eql(u8, existing_local.version, "0.0.0"))
        existing_local.version
    else if (Globals.existing_ver) |ev|
        ev
    else
        "";
    if (prev_ver.len > 0 and compareSemver(staged_ver.version, prev_ver) < 0 and !Globals.quiet) {
        const prompt = std.fmt.allocPrint(alloc, "检测到已安装较新版本 v{s}，是否降级覆盖为 v{s}？", .{ prev_ver, staged_ver.version }) catch "检测到较新版本，是否降级覆盖？";
        defer alloc.free(prompt);
        const cap_z = win.wideZ(alloc, "版本降级确认") catch null;
        const msg_z = win.wideZ(alloc, prompt) catch null;
        if (cap_z != null and msg_z != null) {
            defer alloc.free(cap_z.?);
            defer alloc.free(msg_z.?);
            if (win.MessageBoxW(Globals.hwnd, msg_z.?.ptr, cap_z.?.ptr, win.MB_YESNO | win.MB_ICONWARNING | win.MB_DEFBUTTON2) != win.IDYES) {
                finishCancelled(io);
                return;
            }
        }
    }

    // Gracefully ask any running copy to close before force-terminating.
    if (!win.waitProcessesGone(alloc, target, 300)) {
        setStatus(io, "正在关闭运行中的 Neo Limbus…", 91);
        if (!win.closeProcessesUnderRootGracefully(alloc, target, 3000)) {
            if (!Globals.quiet) {
                const cap_z = win.wideZ(alloc, "程序正在运行") catch null;
                const msg_z = win.wideZ(alloc, "检测到 Neo Limbus 仍在运行，无法自动优雅退出。\n是否强制结束进程并继续安装？") catch null;
                if (cap_z != null and msg_z != null) {
                    defer alloc.free(cap_z.?);
                    defer alloc.free(msg_z.?);
                    if (win.MessageBoxW(Globals.hwnd, msg_z.?.ptr, cap_z.?.ptr, win.MB_YESNO | win.MB_ICONWARNING | win.MB_DEFBUTTON2) != win.IDYES) {
                        finishCancelled(io);
                        return;
                    }
                }
            }
            setStatus(io, "正在结束已运行的 Neo Limbus…", 92);
            win.terminateProcessesUnderRoot(alloc, target);
        }
    }

    // Disable Cancel once file swapping begins to keep filesystem state atomic.
    if (Globals.hwnd) |h| ui.setButtonDisabled(h, ID_CANCEL, true);
    setStatus(io, "正在写入安装文件…", 94);
    fsops.removePath(io, backup_dir);
    std.Io.Dir.cwd().createDirPath(io, backup_dir) catch |err| {
        fail(io, alloc, .extract_failed, "无法创建备份目录: {s}", .{@errorName(err)});
        return;
    };
    var old_names = listProgramEntries(io, alloc, target);
    defer freeNameList(alloc, &old_names);
    var new_names = listAllStageEntries(io, alloc, stage_dir);
    defer freeNameList(alloc, &new_names);

    var backed_up: std.ArrayList([]u8) = .empty;
    defer backed_up.deinit(alloc);
    var moved_in: std.ArrayList([]u8) = .empty;
    defer moved_in.deinit(alloc);

    for (old_names.items) |name| {
        const src = std.fs.path.join(alloc, &.{ target, name }) catch {
            restoreStagedEntries(io, alloc, target, backup_dir, moved_in.items, backed_up.items);
            fsops.removePath(io, backup_dir);
            fail(io, alloc, .generic, "内存不足", .{});
            return;
        };
        defer alloc.free(src);
        const dst = std.fs.path.join(alloc, &.{ backup_dir, name }) catch {
            restoreStagedEntries(io, alloc, target, backup_dir, moved_in.items, backed_up.items);
            fsops.removePath(io, backup_dir);
            fail(io, alloc, .generic, "内存不足", .{});
            return;
        };
        defer alloc.free(dst);
        fsops.movePath(io, src, dst) catch |err| {
            restoreStagedEntries(io, alloc, target, backup_dir, moved_in.items, backed_up.items);
            fsops.removePath(io, backup_dir);
            fail(io, alloc, .extract_failed, "备份旧文件失败（{s}）: {s}", .{ name, @errorName(err) });
            return;
        };
        backed_up.append(alloc, name) catch {};
    }
    for (new_names.items) |name| {
        const src = std.fs.path.join(alloc, &.{ stage_dir, name }) catch {
            restoreStagedEntries(io, alloc, target, backup_dir, moved_in.items, backed_up.items);
            fsops.removePath(io, backup_dir);
            fail(io, alloc, .generic, "内存不足", .{});
            return;
        };
        defer alloc.free(src);
        const dst = std.fs.path.join(alloc, &.{ target, name }) catch {
            restoreStagedEntries(io, alloc, target, backup_dir, moved_in.items, backed_up.items);
            fsops.removePath(io, backup_dir);
            fail(io, alloc, .generic, "内存不足", .{});
            return;
        };
        defer alloc.free(dst);
        fsops.movePath(io, src, dst) catch |err| {
            restoreStagedEntries(io, alloc, target, backup_dir, moved_in.items, backed_up.items);
            fsops.removePath(io, backup_dir);
            fail(io, alloc, .extract_failed, "写入安装文件失败（{s}）: {s}", .{ name, @errorName(err) });
            return;
        };
        moved_in.append(alloc, name) catch {};
    }
    fsops.removePath(io, backup_dir);

    setStatus(io, "正在创建快捷方式与卸载项…", 97);
    const ver = readVersion(io, alloc, target);
    const ver_dup = alloc.dupe(u8, ver.version) catch "0.0.0";
    {
        const inst_path = std.fs.path.join(alloc, &.{ target, "install.json" }) catch null;
        if (inst_path) |ip| {
            defer alloc.free(ip);
            var aw: std.Io.Writer.Allocating = .init(alloc);
            defer aw.deinit();
            std.json.Stringify.value(.{ .version = ver_dup, .build = ver.build, .root = target }, .{}, &aw.writer) catch {};
            aw.writer.writeByte('\n') catch {};
            if (std.Io.Dir.cwd().createFile(io, ip, .{})) |f| {
                defer f.close(io);
                f.writeStreamingAll(io, aw.written()) catch |err| {
                    logLine(@errorName(err));
                };
            } else |err| {
                logLine(@errorName(err));
            }
        }
    }
    const real_bytes: u64 = if (extracted_bytes > 0) extracted_bytes else footer.len;
    const est_kb: u32 = @intCast(@min(@as(u64, std.math.maxInt(u32)), real_bytes / 1024));
    if (!Globals.no_shortcuts) installShortcuts(alloc, target, Globals.desktop_shortcut);
    registerUninstall(alloc, target, ver_dup, est_kb);

    setStatus(io, "安装完成", 100);
    finishOk(io);
    if (!Globals.no_launch and Globals.launch_after) {
        const exe = std.fs.path.join(alloc, &.{ target, APP_EXE }) catch return;
        _ = win.shellExecute(alloc, exe, null, target);
    }
}

// ---------------------------------------------------------------- Mock worker

fn runMockWorker() void {
    const io = Globals.io;
    Globals.cancel_requested.store(false, .release);
    const phases = [_]struct { pct: u32, text: []const u8, ms: u64 }{
        .{ .pct = 6, .text = "正在校验安装包 Ed25519 签名与哈希…", .ms = 350 },
        .{ .pct = 24, .text = "正在解压文件 620 / 3,116…", .ms = 420 },
        .{ .pct = 48, .text = "正在解压文件 1,496 / 3,116…", .ms = 420 },
        .{ .pct = 74, .text = "正在解压文件 2,310 / 3,116…", .ms = 420 },
        .{ .pct = 90, .text = "正在写入安装文件…", .ms = 400 },
        .{ .pct = 97, .text = "正在创建快捷方式与卸载项…", .ms = 320 },
        .{ .pct = 100, .text = "安装完成（预览模式，未写入磁盘）", .ms = 120 },
    };
    for (phases) |ph| {
        if (Globals.cancel_requested.load(.acquire)) {
            finishCancelled(io);
            return;
        }
        setStatus(io, ph.text, ph.pct);
        win.Sleep(@intCast(ph.ms));
    }
    Globals.failed = false;
    Globals.cancelled = false;
    Globals.completed = true;
    if (Globals.hwnd) |h| _ = win.PostMessageW(h, win.WM_APP + 2, 1, 0);
}

fn runSelectedWorker() void {
    if (Globals.mock) {
        runMockWorker();
    } else {
        runInstallerWorker();
    }
}

// ---------------------------------------------------------------- Fluent 2 GUI

const ID_PATH = 111;
const ID_BROWSE = 112;
const ID_INSTALL = 114;
const ID_CANCEL = 115;

// Logical (96 DPI) layout metrics.
const WIN_W: i32 = 556;
const WIN_H: i32 = 310;
const PAD_X: i32 = 24;
const ICON_SZ: i32 = 44;
const CARD_Y: i32 = 86;
const CARD_H: i32 = 112;
const INPUT_X: i32 = 40;
const INPUT_Y: i32 = 123;
const INPUT_W: i32 = 386;
const INPUT_H: i32 = 32;
const BROWSE_X: i32 = 434;
const BROWSE_W: i32 = 82;
const CHECK_X: i32 = 40;
const CHECK2_X: i32 = 224;
const CHECK_Y: i32 = 167;
const CHECK_SZ: i32 = 16;
const CHECK_HIT_W: i32 = 170;
const CHECK2_HIT_W: i32 = 240;
const STATUS_Y: i32 = 212;
const BAR_Y: i32 = 235;
const BAR_H: i32 = 6;
const BTN_Y: i32 = 256;
const BTN_H: i32 = 32;
const CANCEL_W: i32 = 84;
const INSTALL_W: i32 = 96;

const wnd_class_name = std.unicode.utf8ToUtf16LeStringLiteral("NeoLimbusSetupWindow");
const win_style: u32 = win.WS_OVERLAPPED | win.WS_CAPTION | win.WS_SYSMENU | win.WS_MINIMIZEBOX | win.WS_CLIPCHILDREN;
const win_ex_style: u32 = 0;

fn setControlsEnabled(hwnd: ?win.HWND, enabled: bool) void {
    ui.setButtonDisabled(hwnd, ID_INSTALL, !enabled);
    ui.setButtonDisabled(hwnd, ID_BROWSE, !enabled);
    // Keep Cancel active during extraction so users can abort safely.
    ui.setButtonDisabled(hwnd, ID_CANCEL, false);
    if (win.GetDlgItem(hwnd, ID_PATH)) |ed| _ = win.EnableWindow(ed, if (enabled) 1 else 0);
}

fn checkDesktopHitRect(dpi: u32) win.RECT {
    return .{
        .left = ui.px(CHECK_X - 2, dpi),
        .top = ui.px(CHECK_Y - 2, dpi),
        .right = ui.px(CHECK_X + CHECK_HIT_W, dpi),
        .bottom = ui.px(CHECK_Y + CHECK_SZ + 4, dpi),
    };
}

fn checkLaunchHitRect(dpi: u32) win.RECT {
    return .{
        .left = ui.px(CHECK2_X - 2, dpi),
        .top = ui.px(CHECK_Y - 2, dpi),
        .right = ui.px(CHECK2_X + CHECK2_HIT_W, dpi),
        .bottom = ui.px(CHECK_Y + CHECK_SZ + 4, dpi),
    };
}

fn ptInRect(rc: win.RECT, x: i32, y: i32) bool {
    return x >= rc.left and x <= rc.right and y >= rc.top and y <= rc.bottom;
}

fn mouseX(lp: win.LPARAM) i32 {
    return @as(i16, @truncate(lp));
}

fn mouseY(lp: win.LPARAM) i32 {
    return @as(i16, @truncate(lp >> 16));
}

fn updateControlBounds(hwnd: ?win.HWND, dpi: u32) void {
    if (Globals.edit_font) |old| _ = win.DeleteObject(old);
    Globals.edit_font = ui.makeFont(13, dpi, win.FW_NORMAL);
    const pad_edit = ui.px(4, dpi);
    if (win.GetDlgItem(hwnd, ID_PATH)) |ed| {
        const eh = ui.px(20, dpi);
        const ey = ui.px(INPUT_Y, dpi) + @divTrunc(ui.px(INPUT_H, dpi) - eh, 2);
        _ = win.SetWindowPos(ed, null, ui.px(INPUT_X + 6, dpi), ey, ui.px(INPUT_W - 12, dpi), eh, win.SWP_NOZORDER | win.SWP_NOACTIVATE);
        if (Globals.edit_font) |f| _ = win.SendMessageW(ed, win.WM_SETFONT, @intFromPtr(f), 1);
        _ = win.SendMessageW(ed, win.EM_SETMARGINS, win.EC_LEFTMARGIN | win.EC_RIGHTMARGIN, (@as(isize, pad_edit) << 16) | pad_edit);
    }
    if (win.GetDlgItem(hwnd, ID_BROWSE)) |b| {
        _ = win.SetWindowPos(b, null, ui.px(BROWSE_X, dpi), ui.px(INPUT_Y, dpi), ui.px(BROWSE_W, dpi), ui.px(INPUT_H, dpi), win.SWP_NOZORDER | win.SWP_NOACTIVATE);
    }
    const right_edge = WIN_W - PAD_X;
    const cancel_x = right_edge - CANCEL_W;
    const install_x = cancel_x - 8 - INSTALL_W;
    if (win.GetDlgItem(hwnd, ID_INSTALL)) |b| {
        _ = win.SetWindowPos(b, null, ui.px(install_x, dpi), ui.px(BTN_Y, dpi), ui.px(INSTALL_W, dpi), ui.px(BTN_H, dpi), win.SWP_NOZORDER | win.SWP_NOACTIVATE);
    }
    if (win.GetDlgItem(hwnd, ID_CANCEL)) |b| {
        _ = win.SetWindowPos(b, null, ui.px(cancel_x, dpi), ui.px(BTN_Y, dpi), ui.px(CANCEL_W, dpi), ui.px(BTN_H, dpi), win.SWP_NOZORDER | win.SWP_NOACTIVATE);
    }
}

fn paintInstaller(hdc: ?win.HDC, rc: win.RECT) void {
    const dpi = Globals.dpi;
    const alloc = Globals.alloc;

    const bg_brush = win.CreateSolidBrush(ui.col_bg) orelse return;
    defer _ = win.DeleteObject(bg_brush);
    _ = win.FillRect(hdc, &rc, bg_brush);

    const icon_x = ui.px(PAD_X, dpi);
    const icon_y = ui.px(22, dpi);
    const icon_sz = ui.px(ICON_SZ, dpi);
    ui.drawAppIconOrFallback(hdc, Globals.app_icon, icon_x, icon_y, icon_sz, dpi);

    const f_title = ui.makeFont(19, dpi, win.FW_SEMIBOLD);
    defer if (f_title) |f| {
        _ = win.DeleteObject(f);
    };
    const f_sub = ui.makeFont(12, dpi, win.FW_NORMAL);
    defer if (f_sub) |f| {
        _ = win.DeleteObject(f);
    };
    const f_label = ui.makeFont(12, dpi, win.FW_MEDIUM);
    defer if (f_label) |f| {
        _ = win.DeleteObject(f);
    };
    const f_body = ui.makeFont(13, dpi, win.FW_NORMAL);
    defer if (f_body) |f| {
        _ = win.DeleteObject(f);
    };

    const tx = ui.px(PAD_X + ICON_SZ + 14, dpi);
    const tr = ui.px(WIN_W - PAD_X - (if (Globals.mock) @as(i32, 76) else 0), dpi);
    ui.drawText(
        hdc,
        std.unicode.utf8ToUtf16LeStringLiteral("安装 Neo Limbus"),
        .{ .left = tx, .top = ui.px(22, dpi), .right = tr, .bottom = ui.px(48, dpi) },
        f_title,
        ui.col_fg,
        win.DT_LEFT | win.DT_VCENTER | win.DT_SINGLELINE,
    );
    var sub_buf: [256]u8 = undefined;
    const sub_text: []const u8 = if (Globals.existing_ver) |ev|
        (std.fmt.bufPrint(&sub_buf, "检测到已安装 v{s}，将覆盖更新并保留配置与编队数据。", .{ev}) catch "将覆盖更新并保留配置与编队数据。")
    else
        "安装到当前用户目录（无需管理员权限），配置与编队数据会保留。";
    ui.drawUtf8(
        alloc,
        hdc,
        sub_text,
        .{ .left = tx, .top = ui.px(49, dpi), .right = ui.px(WIN_W - PAD_X, dpi), .bottom = ui.px(69, dpi) },
        f_sub,
        ui.col_muted,
        win.DT_LEFT | win.DT_VCENTER | win.DT_SINGLELINE | win.DT_END_ELLIPSIS,
    );
    if (Globals.mock) {
        ui.drawBadge(
            hdc,
            alloc,
            "预览模式",
            ui.pxf(@floatFromInt(WIN_W - PAD_X - 66), dpi),
            ui.pxf(24.0, dpi),
            ui.pxf(66.0, dpi),
            ui.pxf(22.0, dpi),
            dpi,
        );
    }

    ui.drawRoundedCard(
        hdc,
        ui.pxf(@floatFromInt(PAD_X), dpi),
        ui.pxf(@floatFromInt(CARD_Y), dpi),
        ui.pxf(@floatFromInt(WIN_W - PAD_X * 2), dpi),
        ui.pxf(@floatFromInt(CARD_H), dpi),
        dpi,
    );
    ui.drawText(
        hdc,
        std.unicode.utf8ToUtf16LeStringLiteral("安装位置"),
        .{ .left = ui.px(INPUT_X, dpi), .top = ui.px(98, dpi), .right = ui.px(260, dpi), .bottom = ui.px(116, dpi) },
        f_label,
        ui.col_muted,
        win.DT_LEFT | win.DT_VCENTER | win.DT_SINGLELINE,
    );

    ui.drawInputFrame(
        hdc,
        ui.pxf(@floatFromInt(INPUT_X), dpi),
        ui.pxf(@floatFromInt(INPUT_Y), dpi),
        ui.pxf(@floatFromInt(INPUT_W), dpi),
        ui.pxf(@floatFromInt(INPUT_H), dpi),
        dpi,
        Globals.edit_focused and !Globals.running,
    );

    // Checkbox 1: desktop shortcut
    const cb_sz = ui.pxf(@floatFromInt(CHECK_SZ), dpi);
    ui.drawCheckbox(
        hdc,
        ui.pxf(@floatFromInt(CHECK_X), dpi),
        ui.pxf(@floatFromInt(CHECK_Y + 1), dpi),
        cb_sz,
        dpi,
        Globals.desktop_shortcut,
        Globals.check_desktop_hovered,
        Globals.running,
    );
    ui.drawText(
        hdc,
        std.unicode.utf8ToUtf16LeStringLiteral("创建桌面快捷方式"),
        .{
            .left = ui.px(CHECK_X + CHECK_SZ + 8, dpi),
            .top = ui.px(CHECK_Y - 1, dpi),
            .right = ui.px(CHECK_X + CHECK_HIT_W, dpi),
            .bottom = ui.px(CHECK_Y + CHECK_SZ + 3, dpi),
        },
        f_body,
        if (Globals.running) ui.col_disabled_text else ui.col_fg,
        win.DT_LEFT | win.DT_VCENTER | win.DT_SINGLELINE,
    );

    // Checkbox 2: launch after install
    ui.drawCheckbox(
        hdc,
        ui.pxf(@floatFromInt(CHECK2_X), dpi),
        ui.pxf(@floatFromInt(CHECK_Y + 1), dpi),
        cb_sz,
        dpi,
        Globals.launch_after,
        Globals.check_launch_hovered,
        Globals.running,
    );
    ui.drawText(
        hdc,
        std.unicode.utf8ToUtf16LeStringLiteral("安装完成后启动 Neo Limbus"),
        .{
            .left = ui.px(CHECK2_X + CHECK_SZ + 8, dpi),
            .top = ui.px(CHECK_Y - 1, dpi),
            .right = ui.px(CHECK2_X + CHECK2_HIT_W, dpi),
            .bottom = ui.px(CHECK_Y + CHECK_SZ + 3, dpi),
        },
        f_body,
        if (Globals.running) ui.col_disabled_text else ui.col_fg,
        win.DT_LEFT | win.DT_VCENTER | win.DT_SINGLELINE,
    );

    var pbuf: [512]u8 = undefined;
    Globals.status_mu.lockUncancelable(Globals.io);
    const plen = Globals.status_len;
    @memcpy(pbuf[0..plen], Globals.status_buf[0..plen]);
    Globals.status_mu.unlock(Globals.io);
    const status_slice: []const u8 = if (plen > 0) pbuf[0..plen] else "准备就绪";
    const pct = Globals.percent.load(.acquire);

    ui.drawUtf8(
        alloc,
        hdc,
        status_slice,
        .{ .left = ui.px(PAD_X, dpi), .top = ui.px(STATUS_Y, dpi), .right = ui.px(WIN_W - PAD_X - 52, dpi), .bottom = ui.px(STATUS_Y + 18, dpi) },
        f_sub,
        if (Globals.failed) 0x001C2BC4 else ui.col_muted,
        win.DT_LEFT | win.DT_VCENTER | win.DT_SINGLELINE | win.DT_END_ELLIPSIS,
    );
    var pct_buf: [16]u8 = undefined;
    const pct_str = std.fmt.bufPrint(&pct_buf, "{d}%", .{@min(pct, 100)}) catch "0%";
    ui.drawUtf8(
        alloc,
        hdc,
        pct_str,
        .{ .left = ui.px(WIN_W - PAD_X - 50, dpi), .top = ui.px(STATUS_Y, dpi), .right = ui.px(WIN_W - PAD_X, dpi), .bottom = ui.px(STATUS_Y + 18, dpi) },
        f_label,
        ui.col_subtle,
        win.DT_RIGHT | win.DT_VCENTER | win.DT_SINGLELINE,
    );

    const bar_fill = if (Globals.failed) ui.argb_err else if (Globals.completed) ui.argb_ok else ui.argb_primary;
    ui.drawProgressBar(
        hdc,
        ui.pxf(@floatFromInt(PAD_X), dpi),
        ui.pxf(@floatFromInt(BAR_Y), dpi),
        ui.pxf(@floatFromInt(WIN_W - PAD_X * 2), dpi),
        ui.pxf(@floatFromInt(BAR_H), dpi),
        pct,
        bar_fill,
    );
}

fn requestCancel(hwnd: ?win.HWND) void {
    if (!Globals.running) {
        _ = win.DestroyWindow(hwnd);
        return;
    }
    const cap_z = win.wideZ(Globals.alloc, "取消安装") catch return;
    defer Globals.alloc.free(cap_z);
    const msg_z = win.wideZ(Globals.alloc, "正在解压安装包，确定要取消并清理临时文件吗？") catch return;
    defer Globals.alloc.free(msg_z);
    if (win.MessageBoxW(hwnd, msg_z.ptr, cap_z.ptr, win.MB_YESNO | win.MB_ICONQUESTION | win.MB_DEFBUTTON2) == win.IDYES) {
        Globals.cancel_requested.store(true, .release);
        ui.setButtonDisabled(hwnd, ID_CANCEL, true);
        setStatusText(hwnd, "正在取消并清理临时文件…");
    }
}

fn wndProc(hwnd: ?win.HWND, msg: u32, wp: win.WPARAM, lp: win.LPARAM) callconv(.winapi) win.LRESULT {
    switch (msg) {
        win.WM_CTLCOLOREDIT => {
            const hdc: ?win.HDC = @ptrFromInt(wp);
            _ = win.SetBkColor(hdc, ui.col_card);
            _ = win.SetTextColor(hdc, if (Globals.running) ui.col_disabled_text else ui.col_fg);
            if (Globals.card_brush) |br| return @bitCast(@intFromPtr(br));
            return 0;
        },
        win.WM_CTLCOLORSTATIC => {
            const hdc: ?win.HDC = @ptrFromInt(wp);
            _ = win.SetBkColor(hdc, ui.col_card);
            _ = win.SetTextColor(hdc, ui.col_disabled_text);
            if (Globals.card_brush) |br| return @bitCast(@intFromPtr(br));
            return 0;
        },
        win.WM_MOUSEMOVE => {
            const mx = mouseX(lp);
            const my = mouseY(lp);
            const over1 = !Globals.running and ptInRect(checkDesktopHitRect(Globals.dpi), mx, my);
            const over2 = !Globals.running and ptInRect(checkLaunchHitRect(Globals.dpi), mx, my);
            if (over1 != Globals.check_desktop_hovered or over2 != Globals.check_launch_hovered) {
                Globals.check_desktop_hovered = over1;
                Globals.check_launch_hovered = over2;
                if (over1 or over2) {
                    var tme = win.TRACKMOUSEEVENT{
                        .cbSize = @sizeOf(win.TRACKMOUSEEVENT),
                        .dwFlags = win.TME_LEAVE,
                        .hwndTrack = hwnd,
                        .dwHoverTime = 0,
                    };
                    _ = win.TrackMouseEvent(&tme);
                }
                const r1 = checkDesktopHitRect(Globals.dpi);
                const r2 = checkLaunchHitRect(Globals.dpi);
                _ = win.InvalidateRect(hwnd, &r1, 0);
                _ = win.InvalidateRect(hwnd, &r2, 0);
            }
            if (over1 or over2) {
                _ = win.SetCursor(win.LoadCursorW(null, @ptrFromInt(win.IDC_HAND)));
            }
            return 0;
        },
        win.WM_MOUSELEAVE => {
            if (Globals.check_desktop_hovered or Globals.check_launch_hovered) {
                Globals.check_desktop_hovered = false;
                Globals.check_launch_hovered = false;
                const r1 = checkDesktopHitRect(Globals.dpi);
                const r2 = checkLaunchHitRect(Globals.dpi);
                _ = win.InvalidateRect(hwnd, &r1, 0);
                _ = win.InvalidateRect(hwnd, &r2, 0);
            }
            return 0;
        },
        win.WM_LBUTTONUP => {
            if (!Globals.running) {
                const mx = mouseX(lp);
                const my = mouseY(lp);
                if (ptInRect(checkDesktopHitRect(Globals.dpi), mx, my)) {
                    Globals.desktop_shortcut = !Globals.desktop_shortcut;
                    const r = checkDesktopHitRect(Globals.dpi);
                    _ = win.InvalidateRect(hwnd, &r, 0);
                } else if (ptInRect(checkLaunchHitRect(Globals.dpi), mx, my)) {
                    Globals.launch_after = !Globals.launch_after;
                    const r = checkLaunchHitRect(Globals.dpi);
                    _ = win.InvalidateRect(hwnd, &r, 0);
                }
            }
            return 0;
        },
        win.WM_COMMAND => {
            const id: i32 = @intCast(wp & 0xffff);
            const notify: i32 = @intCast((wp >> 16) & 0xffff);
            if (id == ID_PATH) {
                if (notify == win.EN_SETFOCUS or notify == win.EN_KILLFOCUS) {
                    Globals.edit_focused = (notify == win.EN_SETFOCUS);
                    const fr = win.RECT{
                        .left = ui.px(INPUT_X - 2, Globals.dpi),
                        .top = ui.px(INPUT_Y - 2, Globals.dpi),
                        .right = ui.px(INPUT_X + INPUT_W + 2, Globals.dpi),
                        .bottom = ui.px(INPUT_Y + INPUT_H + 2, Globals.dpi),
                    };
                    _ = win.InvalidateRect(hwnd, &fr, 0);
                }
                return 0;
            }
            switch (id) {
                ID_BROWSE => {
                    if (Globals.running) return 0;
                    const cur = readPathEdit() catch "";
                    const picked = win.browseForFolder(Globals.alloc, hwnd, "选择 Neo Limbus 安装目录", cur) catch null;
                    if (picked) |p| {
                        defer Globals.alloc.free(p);
                        setPathText(hwnd, p);
                    }
                    return 0;
                },
                ID_INSTALL => {
                    if (Globals.running) return 0;
                    const path = readPathEdit() catch {
                        win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONERROR, "安装", "请选择有效的安装目录");
                        return 0;
                    };
                    if (!Globals.mock) {
                        if (validateInstallTarget(path)) |err_msg| {
                            win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONERROR, "安装目录无效", err_msg);
                            return 0;
                        }
                    }
                    Globals.target = path;
                    Globals.running = true;
                    Globals.failed = false;
                    Globals.cancelled = false;
                    Globals.completed = false;
                    Globals.check_desktop_hovered = false;
                    Globals.check_launch_hovered = false;
                    setControlsEnabled(hwnd, false);
                    setStatusText(hwnd, if (Globals.mock) "正在准备预览…" else "正在开始安装…");
                    _ = win.InvalidateRect(hwnd, null, 0);
                    const th = std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, runSelectedWorker, .{}) catch {
                        Globals.running = false;
                        setControlsEnabled(hwnd, true);
                        setStatusText(hwnd, "准备就绪");
                        _ = win.InvalidateRect(hwnd, null, 0);
                        win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONERROR, "安装", "无法启动安装线程");
                        return 0;
                    };
                    th.detach();
                    return 0;
                },
                ID_CANCEL => {
                    requestCancel(hwnd);
                    return 0;
                },
                else => return 0,
            }
        },
        win.WM_APP + 1 => {
            _ = win.InvalidateRect(hwnd, null, 0);
            return 0;
        },
        win.WM_APP + 2 => {
            Globals.running = false;
            if (Globals.mock) {
                if (wp == 2 or Globals.cancelled) {
                    setStatusText(hwnd, "已取消预览");
                } else {
                    win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONINFORMATION, "预览完成", "已完成模拟安装演示，未对系统做任何更改。");
                    setStatusText(hwnd, "准备就绪");
                }
                Globals.completed = false;
                Globals.cancelled = false;
                Globals.percent.store(0, .release);
                setControlsEnabled(hwnd, true);
                _ = win.InvalidateRect(hwnd, null, 0);
                return 0;
            }
            if (wp == 2 or Globals.cancelled) {
                Globals.percent.store(0, .release);
                setStatusText(hwnd, "安装已取消");
                setControlsEnabled(hwnd, true);
                _ = win.InvalidateRect(hwnd, null, 0);
                win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONINFORMATION, "已取消", "安装已取消，已清理临时文件。");
                return 0;
            }
            if (wp == 0 or Globals.failed) {
                setControlsEnabled(hwnd, true);
                _ = win.InvalidateRect(hwnd, null, 0);
                win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONERROR, "安装失败", Globals.fail_msg);
                return 0;
            }
            Globals.completed = true;
            Globals.percent.store(100, .release);
            _ = win.InvalidateRect(hwnd, null, 0);
            if (Globals.warn_msg.len > 0) {
                const body = std.fmt.allocPrint(Globals.alloc, "Neo Limbus 已安装完成，但有以下提醒：\n\n{s}", .{Globals.warn_msg}) catch "Neo Limbus 已安装完成。";
                win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONWARNING, "安装完成（含提醒）", body);
            } else {
                win.messageBox(Globals.alloc, hwnd, win.MB_OK | win.MB_ICONINFORMATION, "安装完成", "Neo Limbus 已安装完成。");
            }
            _ = win.DestroyWindow(hwnd);
            return 0;
        },
        win.WM_DPICHANGED => {
            Globals.dpi = @intCast(wp & 0xffff);
            if (Globals.app_icon) |old| _ = win.DestroyIcon(old);
            Globals.app_icon = ui.loadAppIcon(Globals.hinst, ui.px(ICON_SZ, Globals.dpi));
            ui.setWindowIcons(hwnd, Globals.hinst, Globals.dpi);
            const suggested: *const win.RECT = @ptrFromInt(@as(usize, @bitCast(lp)));
            _ = win.SetWindowPos(hwnd, null, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top, win.SWP_NOZORDER | win.SWP_NOACTIVATE);
            updateControlBounds(hwnd, Globals.dpi);
            _ = win.InvalidateRect(hwnd, null, 0);
            return 0;
        },
        win.WM_ERASEBKGND => return 1,
        win.WM_PAINT => {
            var ps: win.PAINTSTRUCT = undefined;
            const hdc = win.BeginPaint(hwnd, &ps) orelse return 0;
            defer _ = win.EndPaint(hwnd, &ps);
            var rc: win.RECT = undefined;
            _ = win.GetClientRect(hwnd, &rc);
            const bw = rc.right - rc.left;
            const bh = rc.bottom - rc.top;
            if (bw <= 0 or bh <= 0) return 0;
            const mem = win.CreateCompatibleDC(hdc) orelse {
                paintInstaller(hdc, rc);
                return 0;
            };
            defer _ = win.DeleteDC(mem);
            const bmp = win.CreateCompatibleBitmap(hdc, bw, bh) orelse return 0;
            defer _ = win.DeleteObject(bmp);
            const old_bmp = win.SelectObject(mem, bmp);
            defer _ = win.SelectObject(mem, old_bmp);
            paintInstaller(mem, rc);
            _ = win.BitBlt(hdc, 0, 0, bw, bh, mem, 0, 0, win.SRCCOPY);
            return 0;
        },
        win.WM_CLOSE => {
            requestCancel(hwnd);
            return 0;
        },
        win.WM_DESTROY => {
            win.PostQuitMessage(0);
            return 0;
        },
        else => return win.DefWindowProcW(hwnd, msg, wp, lp),
    }
}

fn setStatusText(hwnd: ?win.HWND, text: []const u8) void {
    Globals.status_mu.lockUncancelable(Globals.io);
    const n = @min(text.len, Globals.status_buf.len);
    @memcpy(Globals.status_buf[0..n], text[0..n]);
    Globals.status_len = n;
    Globals.status_mu.unlock(Globals.io);
    if (hwnd) |h| _ = win.InvalidateRect(h, null, 0);
}

fn setPathText(hwnd: ?win.HWND, text: []const u8) void {
    const w = win.wideZ(Globals.alloc, text) catch return;
    defer Globals.alloc.free(w);
    _ = win.SetDlgItemTextW(hwnd, ID_PATH, w.ptr);
}

fn readPathEdit() ![]u8 {
    _ = win.GetDlgItem(Globals.hwnd, ID_PATH) orelse return error.NoEdit;
    var buf: [2048]u16 = undefined;
    const n = win.GetDlgItemTextW(Globals.hwnd, ID_PATH, &buf, buf.len);
    if (n == 0) return error.EmptyPath;
    return std.unicode.utf16LeToUtf8Alloc(Globals.alloc, buf[0..n]);
}

fn runGui(io: std.Io, alloc: std.mem.Allocator) void {
    const hinst = win.GetModuleHandleW(null);
    Globals.hinst = hinst;
    Globals.dpi = ui.systemDpi();
    Globals.card_brush = win.CreateSolidBrush(ui.col_card);
    ui.registerFluentButton(hinst);

    const wc = win.WNDCLASSEXW{
        .cbSize = @sizeOf(win.WNDCLASSEXW),
        .style = 0,
        .lpfnWndProc = wndProc,
        .cbClsExtra = 0,
        .cbWndExtra = 0,
        .hInstance = hinst,
        .hIcon = ui.loadAppIcon(hinst, ui.px(48, Globals.dpi)),
        .hCursor = win.LoadCursorW(null, @ptrFromInt(win.IDC_ARROW)),
        .hbrBackground = win.CreateSolidBrush(ui.col_bg),
        .lpszMenuName = null,
        .lpszClassName = wnd_class_name,
        .hIconSm = ui.loadAppIcon(hinst, ui.px(16, Globals.dpi)),
    };
    _ = win.RegisterClassExW(&wc);

    const title_utf8 = if (Globals.mock) "Neo Limbus 安装（预览模式）" else "Neo Limbus 安装";
    const title = win.wideZ(alloc, title_utf8) catch return;
    defer alloc.free(title);
    const dpi = Globals.dpi;
    const hwnd = win.CreateWindowExW(
        win_ex_style,
        wnd_class_name,
        title.ptr,
        win_style,
        0,
        0,
        ui.px(WIN_W, dpi),
        ui.px(WIN_H, dpi),
        null,
        null,
        hinst,
        null,
    ) orelse {
        if (!Globals.mock) runInstallerWorker();
        return;
    };
    Globals.hwnd = hwnd;
    Globals.dpi = ui.windowDpi(hwnd);
    Globals.app_icon = ui.loadAppIcon(hinst, ui.px(ICON_SZ, Globals.dpi));
    ui.setWindowIcons(hwnd, hinst, Globals.dpi);
    ui.applyWin11Chrome(hwnd);

    _ = win.CreateWindowExW(
        0,
        std.unicode.utf8ToUtf16LeStringLiteral("EDIT"),
        null,
        win.WS_CHILD | win.WS_VISIBLE | win.ES_AUTOHSCROLL | win.WS_TABSTOP,
        0,
        0,
        10,
        10,
        hwnd,
        @ptrFromInt(ID_PATH),
        hinst,
        null,
    );
    _ = ui.createFluentButton(hwnd, hinst, std.unicode.utf8ToUtf16LeStringLiteral("浏览…"), 0, 0, 10, 10, ID_BROWSE, ui.BTN_ON_CARD);
    _ = ui.createFluentButton(hwnd, hinst, std.unicode.utf8ToUtf16LeStringLiteral("取消"), 0, 0, 10, 10, ID_CANCEL, 0);
    _ = ui.createFluentButton(hwnd, hinst, std.unicode.utf8ToUtf16LeStringLiteral("安装"), 0, 0, 10, 10, ID_INSTALL, ui.BTN_PRIMARY);

    updateControlBounds(hwnd, Globals.dpi);
    setPathText(hwnd, Globals.target);
    setStatusText(hwnd, "准备就绪");
    ui.centerWindow(hwnd, ui.px(WIN_W, Globals.dpi), ui.px(WIN_H, Globals.dpi), win_style, win_ex_style, Globals.dpi);

    _ = win.ShowWindow(hwnd, win.SW_SHOW);
    _ = win.UpdateWindow(hwnd);
    _ = win.SetForegroundWindow(hwnd);
    _ = win.SetFocus(win.GetDlgItem(hwnd, ID_INSTALL));

    var msg: win.MSG = undefined;
    const WM_KEYDOWN: u32 = 0x0100;
    const VK_RETURN: usize = 0x0D;
    const VK_ESCAPE: usize = 0x1B;
    while (win.GetMessageW(&msg, null, 0, 0) > 0) {
        if (msg.message == WM_KEYDOWN) {
            if (!Globals.running and msg.wParam == VK_RETURN and msg.hwnd != win.GetDlgItem(hwnd, ID_CANCEL) and msg.hwnd != win.GetDlgItem(hwnd, ID_BROWSE)) {
                _ = win.PostMessageW(hwnd, win.WM_COMMAND, ID_INSTALL, 0);
                continue;
            }
            if (msg.wParam == VK_ESCAPE) {
                requestCancel(hwnd);
                continue;
            }
        }
        _ = win.TranslateMessage(&msg);
        _ = win.DispatchMessageW(&msg);
    }
    _ = io;
}

fn defaultTargetAlloc(alloc: std.mem.Allocator) ![]u8 {
    const base = try win.getFolderPath(alloc, win.CSIDL_LOCAL_APPDATA);
    defer alloc.free(base);
    return std.fs.path.join(alloc, &.{ base, "Programs", "NEO-LIMBUS" });
}

const CliOpts = struct {
    dir: ?[]const u8 = null,
    log_path: ?[]const u8 = null,
    silent: bool = false,
    no_shortcuts: bool = false,
    no_launch: bool = false,
    desktop: bool = false,
    allow_unsigned: bool = false,
    mock: bool = false,
};

fn parseArgs(alloc: std.mem.Allocator, args: []const []const u8) !CliOpts {
    var out = CliOpts{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--silent") or std.mem.eql(u8, a, "/S") or std.mem.eql(u8, a, "/VERYSILENT")) {
            out.silent = true;
        } else if (std.mem.eql(u8, a, "--dir")) {
            if (i + 1 >= args.len) return error.MissingDirectoryArg;
            i += 1;
            out.dir = try alloc.dupe(u8, args[i]);
        } else if (std.mem.startsWith(u8, a, "/D=")) {
            const val = a[3..];
            if (val.len == 0) return error.MissingDirectoryArg;
            out.dir = try alloc.dupe(u8, val);
        } else if (std.mem.eql(u8, a, "--log")) {
            if (i + 1 >= args.len) return error.MissingLogArg;
            i += 1;
            out.log_path = try alloc.dupe(u8, args[i]);
        } else if (std.mem.startsWith(u8, a, "/LOG=")) {
            const val = a[5..];
            if (val.len == 0) return error.MissingLogArg;
            out.log_path = try alloc.dupe(u8, val);
        } else if (std.mem.eql(u8, a, "--no-shortcuts")) {
            out.no_shortcuts = true;
        } else if (std.mem.eql(u8, a, "--no-launch")) {
            out.no_launch = true;
        } else if (std.mem.eql(u8, a, "--desktop")) {
            out.desktop = true;
        } else if (std.mem.eql(u8, a, "--allow-unsigned")) {
            out.allow_unsigned = true;
        } else if (std.mem.eql(u8, a, "--mock")) {
            out.mock = true;
        } else {
            return error.UnknownArgument;
        }
    }
    return out;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    Globals.io = io;
    Globals.alloc = arena;
    ui.initDpiAndGdiplus();
    win.initCommonControls();
    _ = win.CoInitializeEx(null, 0x2);

    const opts = parseArgs(arena, args) catch {
        std.debug.print("invalid arguments\n", .{});
        std.process.exit(@intFromEnum(ExitCode.invalid_args));
    };
    Globals.log_path = opts.log_path;

    const mutex = win.acquireSingleInstanceMutex(arena, MUTEX_NAME);
    if (mutex == null) {
        if (opts.silent and !opts.mock) {
            std.debug.print("another installer instance is already running\n", .{});
        } else {
            win.messageBox(arena, null, win.MB_OK | win.MB_ICONINFORMATION, "安装", "已有一个 Neo Limbus 安装程序正在运行，请先完成或关闭它。");
        }
        std.process.exit(@intFromEnum(ExitCode.already_running));
    }
    defer if (mutex) |m| {
        _ = win.CloseHandle(m);
    };

    const existing = win.readExistingInstall(arena);
    Globals.existing_ver = existing.display_version;
    const target = opts.dir orelse (existing.install_location orelse try defaultTargetAlloc(arena));
    if (Globals.existing_ver == null) {
        const local_v = readVersion(io, arena, target);
        if (!std.mem.eql(u8, local_v.version, "0.0.0")) {
            Globals.existing_ver = local_v.version;
        }
    }

    Globals.target = target;
    Globals.quiet = opts.silent;
    Globals.no_shortcuts = opts.no_shortcuts;
    Globals.no_launch = opts.no_launch;
    Globals.launch_after = !opts.no_launch;
    Globals.desktop_shortcut = opts.desktop;
    Globals.allow_unsigned = opts.allow_unsigned;
    Globals.mock = opts.mock;

    if (opts.silent and !opts.mock) {
        runInstallerWorker();
        if (Globals.exit_code != .ok) {
            std.debug.print("install failed ({d}): {s}\n", .{ @intFromEnum(Globals.exit_code), Globals.fail_msg });
            std.process.exit(@intFromEnum(Globals.exit_code));
        }
        return;
    }
    runGui(io, arena);
}

// ---------------------------------------------------------------- Unit tests

test "validateInstallTarget accepts user paths and rejects unsafe targets" {
    try std.testing.expect(validateInstallTarget("C:\\Users\\Alice\\AppData\\Local\\Programs\\NEO-LIMBUS") == null);
    try std.testing.expect(validateInstallTarget("D:\\Games\\NeoLimbus") == null);
    try std.testing.expect(validateInstallTarget("C:\\") != null);
    try std.testing.expect(validateInstallTarget("C:\\Windows\\System32") != null);
    try std.testing.expect(validateInstallTarget("C:\\Program Files\\NEO-LIMBUS") != null);
    try std.testing.expect(validateInstallTarget("C:\\ProgramData\\NEO-LIMBUS") != null);
    try std.testing.expect(validateInstallTarget("\\\\server\\share\\nl") != null);
    try std.testing.expect(validateInstallTarget("relative\\path") != null);
    try std.testing.expect(validateInstallTarget("D:\\bad<name>\\nl") != null);
    try std.testing.expect(validateInstallTarget("C:\\Users") != null);
}

test "compareSemver orders major minor patch numerically" {
    try std.testing.expectEqual(@as(i8, 0), compareSemver("0.0.1", "0.0.1"));
    try std.testing.expectEqual(@as(i8, -1), compareSemver("0.0.1", "0.0.2"));
    try std.testing.expectEqual(@as(i8, 1), compareSemver("0.1.0", "0.0.9"));
    try std.testing.expectEqual(@as(i8, -1), compareSemver("0.2.0", "0.10.0"));
}

test "parseArgs supports Inno/NSIS silent, /D=, /LOG=, and --allow-unsigned" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const opts = try parseArgs(arena.allocator(), &.{
        "setup.exe",
        "/VERYSILENT",
        "/D=D:\\Apps\\NL",
        "/LOG=D:\\tmp\\nl.log",
        "--desktop",
        "--no-launch",
        "--allow-unsigned",
    });
    try std.testing.expect(opts.silent);
    try std.testing.expect(opts.desktop);
    try std.testing.expect(opts.no_launch);
    try std.testing.expect(opts.allow_unsigned);
    try std.testing.expectEqualStrings("D:\\Apps\\NL", opts.dir.?);
    try std.testing.expectEqualStrings("D:\\tmp\\nl.log", opts.log_path.?);
}

test "parseFooterBytes validates NEOFPKG1 and rejects tampered NEOFPKG2" {
    var f1: [FOOTER_V1_LEN]u8 = @splat(0);
    @memcpy(f1[0..8], FOOTER_V1_MAGIC);
    std.mem.writeInt(u64, f1[8..16], 100, .little);
    std.mem.writeInt(u64, f1[16..24], 50, .little);
    const p1 = try parseFooterBytes(&f1, 100 + 50 + FOOTER_V1_LEN);
    try std.testing.expect(!p1.signed);
    try std.testing.expectEqual(@as(u64, 100), p1.offset);

    var f2: [FOOTER_V2_LEN]u8 = @splat(0);
    @memcpy(f2[0..8], FOOTER_V2_MAGIC);
    std.mem.writeInt(u64, f2[8..16], 100, .little);
    std.mem.writeInt(u64, f2[16..24], 50, .little);
    try std.testing.expectError(error.InvalidSignature, parseFooterBytes(&f2, 100 + 50 + FOOTER_V2_LEN));
}
