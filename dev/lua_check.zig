//! Lua 库模块离线自检（无设备、无任务运行时）：先对 games/limbus/**/*.lua（排除 dist/）
//! 执行静态风格门禁，再把 games/limbus/{shared,gen}/**/*.lua 以简化 require 装配成单 chunk
//! 并用 flow_lua.dll 运行入口脚本。
//!
//! 用法：
//!   zig build lua-check -- --entry dev/lua/tests/run.lua
//! 入口脚本返回 `{ run = function() -> number }`；返回值 = 失败断言数（0 成功）。
//! 脚本内日志/失败详情通过 `host.call("log"|"fail", text)` 输出（仅本 dev 工具提供）。

const std = @import("std");
const auto = @import("neo_automation");
const lua_vm = auto.flow_lua;

const max_file = 16 * 1024 * 1024;

fn callCb(_: ?*anyopaque, op_ptr: [*]const u8, op_len: usize, args_ptr: [*]const u8, args_len: usize, out: [*]u8, out_cap: usize, out_len: *usize) callconv(.c) i32 {
    _ = out;
    _ = out_cap;
    out_len.* = 0;
    std.debug.print("[lua-check] {s}: {s}\n", .{ op_ptr[0..op_len], args_ptr[0..args_len] });
    return 0;
}

const Collected = struct {
    key: []const u8,
    source: []const u8,
};

fn collectDir(
    alloc: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    rel_dir: []const u8,
    out: *std.ArrayList(Collected),
) !void {
    const full = if (rel_dir.len == 0)
        try alloc.dupe(u8, root)
    else
        try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, rel_dir });
    var dir = std.Io.Dir.cwd().openDir(io, full, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.name.len == 0 or e.name[0] == '.') continue;
        if (std.mem.eql(u8, e.name, "dist")) continue;
        const child_rel = if (rel_dir.len == 0)
            try alloc.dupe(u8, e.name)
        else
            try std.fmt.allocPrint(alloc, "{s}/{s}", .{ rel_dir, e.name });
        const st = dir.statFile(io, e.name, .{}) catch continue;
        if (st.kind == .directory) {
            try collectDir(alloc, io, root, child_rel, out);
        } else if (st.kind == .file and std.mem.endsWith(u8, e.name, ".lua")) {
            const full_file = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, child_rel });
            const raw = std.Io.Dir.cwd().readFileAlloc(io, full_file, alloc, .limited(max_file)) catch |err| {
                std.debug.print("[lua-check] 读取失败 {s}: {s}\n", .{ full_file, @errorName(err) });
                return err;
            };
            const no_ext = child_rel[0 .. child_rel.len - 4];
            const key = try alloc.alloc(u8, no_ext.len);
            for (no_ext, 0..) |c, i| key[i] = if (c == '/') '.' else c;
            try out.append(alloc, .{ .key = key, .source = raw });
        }
    }
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isWs(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn skipWs(s: []const u8, start: usize) usize {
    var i = start;
    while (i < s.len and isWs(s[i])) : (i += 1) {}
    return i;
}

fn skipWord(s: []const u8, start: usize) usize {
    var i = start;
    while (i < s.len and isWordChar(s[i])) : (i += 1) {}
    return i;
}

fn startsWithAt(s: []const u8, i: usize, pat: []const u8) bool {
    return i + pat.len <= s.len and std.mem.eql(u8, s[i .. i + pat.len], pat);
}

fn hasLeftBoundary(s: []const u8, i: usize) bool {
    return i == 0 or !isWordChar(s[i - 1]);
}

fn hasRightBoundary(s: []const u8, end: usize) bool {
    return end >= s.len or !isWordChar(s[end]);
}

fn containsWord(s: []const u8, word: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, word)) |idx| {
        const end = idx + word.len;
        if (hasLeftBoundary(s, idx) and hasRightBoundary(s, end)) return true;
        i = idx + 1;
    }
    return false;
}

fn containsWordPrefix(s: []const u8, prefix: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, prefix)) |idx| {
        if (hasLeftBoundary(s, idx)) return true;
        i = idx + 1;
    }
    return false;
}

fn containsCallWithWordBoundary(s: []const u8, needle: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, needle)) |idx| {
        if (hasLeftBoundary(s, idx)) return true;
        i = idx + 1;
    }
    return false;
}

fn containsGotoKw(line: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, "goto")) |idx| {
        const end = idx + 4;
        if (hasLeftBoundary(line, idx) and end < line.len and isWs(line[end])) {
            const p = skipWs(line, end);
            if (p < line.len and isWordChar(line[p])) return true;
        }
        i = idx + 1;
    }
    return false;
}

fn containsGlobalUnpackPatch(line: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, "rawset(table,")) |idx| {
        const p = skipWs(line, idx + "rawset(table,".len);
        if (startsWithAt(line, p, "\"unpack\"")) return true;
        i = idx + 1;
    }
    return false;
}

fn containsAutoCall(line: []const u8, open_paren_out: *usize) bool {
    var i = open_paren_out.*;
    while (std.mem.indexOfPos(u8, line, i, "Auto.")) |idx| {
        if (hasLeftBoundary(line, idx)) {
            const name_start = idx + 5;
            const name_end = skipWord(line, name_start);
            if (name_end > name_start and name_end < line.len and line[name_end] == '(') {
                open_paren_out.* = name_end;
                return true;
            }
        }
        i = idx + 1;
    }
    return false;
}

fn containsEmptyOpts(line: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, ",")) |idx| {
        var p = skipWs(line, idx + 1);
        if (p < line.len and line[p] == '{') {
            p = skipWs(line, p + 1);
            if (p < line.len and line[p] == '}') {
                p = skipWs(line, p + 1);
                if (p < line.len and line[p] == ')') return true;
            }
        }
        i = idx + 1;
    }
    var pos: usize = 0;
    while (containsAutoCall(line, &pos)) {
        var p = skipWs(line, pos + 1);
        if (p < line.len and line[p] == '{') {
            p = skipWs(line, p + 1);
            if (p < line.len and line[p] == '}') return true;
        }
        pos += 1;
    }
    return false;
}

fn containsForZeroBased(line: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, "for")) |idx| {
        const after_for = idx + 3;
        if (hasLeftBoundary(line, idx) and after_for < line.len and isWs(line[after_for])) {
            var p = skipWs(line, after_for);
            const name_end = skipWord(line, p);
            if (name_end > p) {
                p = skipWs(line, name_end);
                if (p < line.len and line[p] == '=') {
                    p = skipWs(line, p + 1);
                    if (p < line.len and line[p] == '0') {
                        p = skipWs(line, p + 1);
                        if (p < line.len and line[p] == ',') return true;
                    }
                }
            }
        }
        i = idx + 1;
    }
    return false;
}

fn containsDunderCls(line: []const u8) bool {
    if (containsWord(line, "__init__") or containsWord(line, "__repr__")) return true;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, "__cls")) |idx| {
        if (hasLeftBoundary(line, idx)) {
            const after = skipWord(line, idx + 5);
            if (after >= 2 and startsWithAt(line, after - 2, "__")) return true;
        }
        i = idx + 1;
    }
    i = 0;
    while (std.mem.indexOfPos(u8, line, i, ".__cls")) |idx| {
        if (hasRightBoundary(line, idx + 6)) return true;
        i = idx + 1;
    }
    return false;
}

fn containsContinueComment(line: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, "--")) |idx| {
        const p = skipWs(line, idx + 2);
        if (startsWithAt(line, p, "pass") and hasRightBoundary(line, p + 4)) return true;
        if (startsWithAt(line, p, "continue") and hasRightBoundary(line, p + 8)) return true;
        i = idx + 1;
    }
    return containsWord(line, "should_continue") or containsWord(line, "_brk");
}

fn containsKwargSyntaxBug(line: []const u8) bool {
    var pos: usize = 0;
    while (containsAutoCall(line, &pos)) {
        const close = std.mem.indexOfScalarPos(u8, line, pos + 1, ')') orelse line.len;
        const args = line[pos + 1 .. close];
        var i: usize = 0;
        while (std.mem.indexOfPos(u8, args, i, "target")) |idx| {
            if (hasLeftBoundary(args, idx)) {
                const p = skipWs(args, idx + 6);
                if (p < args.len and args[p] == '=' and (p + 1 >= args.len or args[p + 1] != '=')) return true;
            }
            i = idx + 1;
        }
        pos += 1;
    }
    return false;
}

fn containsSeq(line: []const u8, words: []const []const u8) bool {
    var p: usize = 0;
    for (words) |w| {
        while (true) {
            const idx = std.mem.indexOfPos(u8, line, p, w) orelse return false;
            if (p == 0 or isWs(line[p - 1]) or skipWs(line, p) == idx) {
                if (p == 0 and !hasLeftBoundary(line, idx)) {
                    p = idx + 1;
                    continue;
                }
                if (!hasRightBoundary(line, idx + w.len)) {
                    if (p == 0) {
                        p = idx + 1;
                        continue;
                    }
                    return false;
                }
                p = skipWs(line, idx + w.len);
                break;
            }
            return false;
        }
    }
    return true;
}

fn containsDupIsEnabled(line: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, "local")) |idx| {
        if (hasLeftBoundary(line, idx)) {
            const sub = line[idx..];
            if (containsSeq(sub, &.{ "local", "function", "is_enabled" })) return true;
            const p1 = skipWs(sub, 5);
            if (startsWithAt(sub, p1, "is_on") and hasRightBoundary(sub, p1 + 5)) {
                const p2 = skipWs(sub, p1 + 5);
                if (p2 < sub.len and sub[p2] == '=') {
                    const p3 = skipWs(sub, p2 + 1);
                    if (startsWithAt(sub, p3, "function") and hasRightBoundary(sub, p3 + 8)) return true;
                }
            }
        }
        i = idx + 1;
    }
    i = 0;
    while (std.mem.indexOfPos(u8, line, i, "function")) |idx| {
        if (hasLeftBoundary(line, idx)) {
            const p1 = skipWs(line, idx + 8);
            if (startsWithAt(line, p1, "M.is_enabled") and hasRightBoundary(line, p1 + "M.is_enabled".len)) return true;
        }
        i = idx + 1;
    }
    return false;
}

fn checkStyleLine(line: []const u8, is_util: bool) ?[]const u8 {
    if (containsGotoKw(line)) return "goto_kw";
    if (containsGlobalUnpackPatch(line)) return "global_unpack_patch";

    const banned_calls = [_]struct { name: []const u8, pat: []const u8 }{
        .{ .name = "util_truthy", .pat = "util.truthy(" },
        .{ .name = "util_str", .pat = "util.str(" },
        .{ .name = "util_slice", .pat = "util.slice(" },
        .{ .name = "util_range", .pat = "util.range(" },
        .{ .name = "util_divmod", .pat = "util.divmod(" },
        .{ .name = "util_len", .pat = "util.len(" },
        .{ .name = "util_match_error", .pat = "util.match_error(" },
        .{ .name = "util_to_list", .pat = "util.to_list(" },
        .{ .name = "util_str_repeat", .pat = "util.str_repeat(" },
        .{ .name = "util_contains", .pat = "util.contains(" },
        .{ .name = "util_starts_ends", .pat = "util.starts_with(" },
        .{ .name = "util_starts_ends", .pat = "util.ends_with(" },
        .{ .name = "util_join", .pat = "util.join(" },
        .{ .name = "raw_colon_cfg", .pat = "cfg:get_value(" },
        .{ .name = "raw_colon_cfg", .pat = "cfg:set_value(" },
    };
    for (banned_calls) |rule| {
        if (containsCallWithWordBoundary(line, rule.pat)) return rule.name;
    }

    if (containsEmptyOpts(line)) return "empty_opts";
    if (containsForZeroBased(line)) return "for_zero_based";
    if (containsDunderCls(line)) return "dunder_cls";

    const py_msgs = [_][]const u8{
        "TypeError",
        "KeyError",
        "ValueError",
        "IndexError",
        "NoneType",
        "UnboundLocalError",
        "FileNotFoundError",
        "is not in list",
        "empty sequence",
        "invalid literal for int()",
    };
    for (py_msgs) |msg| {
        if (std.mem.indexOf(u8, line, msg) != null) return "py_exception_msg";
    }

    if (containsContinueComment(line)) return "continue_workaround";
    if (containsWord(line, "__order") or containsWord(line, "__kt")) return "order_kt_magic";
    if (containsKwargSyntaxBug(line)) return "kwarg_syntax_bug";
    if (containsWordPrefix(line, "is_py_") or containsWord(line, "skip_py_spaces") or containsWord(line, "remove_py_spaces")) return "py_helper_name";
    if (!is_util and containsDupIsEnabled(line)) return "dup_is_enabled";
    return null;
}

fn collectStyleFiles(
    alloc: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    rel_dir: []const u8,
    out: *std.ArrayList([]const u8),
) !void {
    const full = if (rel_dir.len == 0)
        try alloc.dupe(u8, root)
    else
        try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, rel_dir });
    var dir = std.Io.Dir.cwd().openDir(io, full, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.name.len == 0 or e.name[0] == '.') continue;
        if (std.mem.eql(u8, e.name, "dist")) continue;
        const child_rel = if (rel_dir.len == 0)
            try alloc.dupe(u8, e.name)
        else
            try std.fmt.allocPrint(alloc, "{s}/{s}", .{ rel_dir, e.name });
        const st = dir.statFile(io, e.name, .{}) catch continue;
        if (st.kind == .directory) {
            try collectStyleFiles(alloc, io, root, child_rel, out);
        } else if (st.kind == .file and std.mem.endsWith(u8, e.name, ".lua")) {
            const full_file = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, child_rel });
            try out.append(alloc, full_file);
        }
    }
}

fn runStyleCheck(alloc: std.mem.Allocator, io: std.Io, root: []const u8) !usize {
    var files: std.ArrayList([]const u8) = .empty;
    try collectStyleFiles(alloc, io, root, "", &files);
    std.mem.sort([]const u8, files.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);

    var issue_count: usize = 0;
    for (files.items) |path| {
        const raw = try std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(max_file));
        const is_util = std.mem.endsWith(u8, path, "/shared/runtime/limbus_util.lua") or std.mem.endsWith(u8, path, "/shared/limbus_util.lua");
        var lines = std.mem.splitScalar(u8, raw, '\n');
        var lineno: usize = 1;
        while (lines.next()) |raw_line| : (lineno += 1) {
            const line = std.mem.trimEnd(u8, raw_line, "\r");
            if (checkStyleLine(line, is_util)) |rule| {
                std.debug.print("[lua-style] {s}:{d}: [{s}] {s}\n", .{ path, lineno, rule, std.mem.trim(u8, line, " \t") });
                issue_count += 1;
            }
        }
    }
    if (issue_count > 0) {
        std.debug.print("[lua-style] FAILED ({d} issues across {d} files)\n", .{ issue_count, files.items.len });
    } else {
        std.debug.print("[lua-style] OK ({d} files checked, 0 issues)\n", .{files.items.len});
    }
    return issue_count;
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = init.io;
    auto.host.shrinkStdIoStack(io);
    const args = try init.minimal.args.toSlice(alloc);

    var entry_path: []const u8 = "";
    var root: []const u8 = "games/limbus";
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--entry") and i + 1 < args.len) {
            i += 1;
            entry_path = args[i];
        } else if (std.mem.eql(u8, args[i], "--root") and i + 1 < args.len) {
            i += 1;
            root = args[i];
        } else {
            std.debug.print("[lua-check] 未知参数: {s}\n", .{args[i]});
            std.process.exit(2);
        }
    }
    if (entry_path.len == 0) {
        std.debug.print("[lua-check] 缺少 --entry <lua>\n", .{});
        std.process.exit(2);
    }

    if (try runStyleCheck(alloc, io, root) != 0) {
        std.process.exit(1);
    }

    var mods: std.ArrayList(Collected) = .empty;
    for ([_][]const u8{ "shared", "gen" }) |layer| {
        try collectDir(alloc, io, root, layer, &mods);
    }
    const entry_src = std.Io.Dir.cwd().readFileAlloc(io, entry_path, alloc, .limited(max_file)) catch |err| {
        std.debug.print("[lua-check] 读取入口失败 {s}: {s}\n", .{ entry_path, @errorName(err) });
        std.process.exit(2);
    };
    try mods.append(alloc, .{ .key = "dev.entry", .source = entry_src });

    var chunk: std.ArrayList(u8) = .empty;
    try chunk.appendSlice(alloc,
        "local __mods = {}\n" ++
            "local __loaded = {}\n" ++
            "local __load\n" ++
            "__load = function(name)\n" ++
            "  local v = __loaded[name]\n" ++
            "  if v ~= nil then return v end\n" ++
            "  local f = __mods[name]\n" ++
            "  if not f and name:sub(1, 7) ~= 'shared.' then f = __mods['shared.' .. name] end\n" ++
            "  if not f then error('lua module not found: ' .. tostring(name), 2) end\n" ++
            "  v = f()\n" ++
            "  if v == nil then v = true end\n" ++
            "  __loaded[name] = v\n" ++
            "  return v\n" ++
            "end\n\n",
    );
    for (mods.items) |m| {
        try chunk.appendSlice(alloc, "__mods[\"");
        try chunk.appendSlice(alloc, m.key);
        try chunk.appendSlice(alloc, "\"] = function()\n  local require = function(spec) return __load(spec) end\n");
        try chunk.appendSlice(alloc, m.source);
        try chunk.appendSlice(alloc, "\nend\n\n");
    }
    try chunk.appendSlice(alloc, "return __load(\"dev.entry\")\n");

    var host = lua_vm.Host{ .call_fn = callCb };
    var vm = lua_vm.Vm.initWithOptions(alloc, &host, .{
        .memory_bytes = 128 * 1024 * 1024,
        .run_timeout_ms = 30_000,
    }, "") catch |err| {
        std.debug.print("[lua-check] VM 创建失败: {s}\n", .{@errorName(err)});
        std.process.exit(2);
    };
    defer vm.deinit();
    var out_ret: i32 = 0;
    const lanes = lua_vm.LanesView{ .out_ret = &out_ret };
    if (vm.bind(&lanes) != lua_vm.Status.ok) {
        std.debug.print("[lua-check] lane 绑定失败: {s}\n", .{vm.lastError()});
        std.process.exit(2);
    }
    if (vm.eval(chunk.items, "dev_lua_check") != lua_vm.Status.ok) {
        std.debug.print("[lua-check] 加载失败: {s}\n", .{vm.lastError()});
        std.process.exit(1);
    }
    const rc = vm.callStr("run", "");
    if (rc != lua_vm.Status.ok) {
        std.debug.print("[lua-check] 执行失败 ({d}): {s}\n", .{ rc, vm.lastError() });
        std.process.exit(1);
    }
    if (out_ret != 0) {
        std.debug.print("[lua-check] 失败断言数: {d} (modules={d})\n", .{ out_ret, mods.items.len });
        std.process.exit(1);
    }
    std.debug.print("[lua-check] OK modules={d} chunk_bytes={d}\n", .{ mods.items.len, chunk.items.len });
}
