//! Lua 任务构建器（Zig 工具，构建/编辑期使用，运行时不依赖 Bun/TS）。
//!
//! 用法：
//!   zig build build-lua -- all            构建 games/limbus 下所有含 meta.lua 的任务
//!   zig build build-lua -- <task> [...]   构建指定任务
//!   zig build build-lua -- --check        只做校验，不写文件
//!
//! 规则：
//! - 任务目录 = games/limbus/tasks/<group>/<task>/ 且包含 meta.lua（兼容旧布局 <game_root>/<task>/）。
//! - 源码平铺；入口 init.lua 返回 { start = fn(cfg_json), step = fn() -> code }。
//! - require 仅允许字符串字面量，构建期解析并内联；禁止跨任务依赖、循环依赖及违反领域分层的反向依赖。
//! - 输出 games/limbus/dist/<task>.lua（单 chunk）与 games/limbus/dist/<task>.json（任务元数据 DTO）。

const std = @import("std");

var game_root: []const u8 = "games/limbus";

const reserved_dirs = [_][]const u8{
    "shared", "battle", "gen", "core", "flows", "strategies", "tables", "templates",
    "assets", "cards", "features", "host", "native", "tools", "types", "dist", "tasks",
};

const option_types = [_][]const u8{ "text", "number", "bool", "select", "textarea" };
const meta_top_fields = [_][]const u8{ "id", "name", "description", "group", "phase", "hint", "confirm_text", "options", "data", "templates", "native_tasks", "ocr" };
const option_fields = [_][]const u8{ "key", "label", "type", "default", "choices", "help", "section", "advanced", "choice_titles" };

const Layer = enum { task, battle, shared, gen };

const Entry = struct { key: []const u8, value: Value };

const Table = struct {
    array: std.ArrayList(Value) = .empty,
    named: std.ArrayList(Entry) = .empty,

    fn get(self: *const Table, key: []const u8) ?Value {
        for (self.named.items) |e| {
            if (std.mem.eql(u8, e.key, key)) return e.value;
        }
        return null;
    }
};

const Value = union(enum) {
    nullv,
    boolean: bool,
    number: f64,
    string: []const u8,
    table: *Table,
};

const OptionDef = struct {
    key: []const u8,
    label: []const u8,
    kind: []const u8,
    default_text: ?[]const u8 = null,
    help: ?[]const u8 = null,
    section: ?[]const u8 = null,
    choices: []const []const u8 = &.{},
    advanced: bool = false,
    choice_titles: []const []const u8 = &.{},
};

const Meta = struct {
    id: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    group: ?[]const u8 = null,
    phase: ?[]const u8 = null,
    hint: ?[]const u8 = null,
    confirm_text: ?[]const u8 = null,
    options: []const OptionDef = &.{},
    data: []const []const u8 = &.{},
    templates: []const []const u8 = &.{},
    native_tasks: []const []const u8 = &.{},
    ocr: bool = false,
};

const Dep = struct { spec: []const u8, key: []const u8 };

const ModuleInfo = struct {
    key: []const u8,
    layer: Layer,
    task_id: ?[]const u8,
    file_rel: []const u8,
    source: []const u8,
    requires: std.ArrayList(Dep) = .empty,
};

const Resolved = struct {
    rel: []const u8,
    key: []const u8,
    layer: Layer,
    task_id: ?[]const u8,
};

const Collected = struct {
    ordered: []const *ModuleInfo,
    entry_key: []const u8,
};

const BuildResult = struct {
    lua_bytes: usize,
    modules: usize,
    stripped_debug: usize = 0,
};

fn luaLongBracketLevel(src: []const u8, pos: usize) ?usize {
    if (pos >= src.len or src[pos] != '[') return null;
    var j = pos + 1;
    while (j < src.len and src[j] == '=') : (j += 1) {}
    if (j < src.len and src[j] == '[') return j - pos - 1;
    return null;
}

fn skipLuaLongBracket(src: []const u8, pos: usize, level: usize) usize {
    var i = pos + 2 + level;
    while (i < src.len) : (i += 1) {
        if (src[i] == ']') {
            var j = i + 1;
            var eqs: usize = 0;
            while (eqs < level and j < src.len and src[j] == '=') : ({
                eqs += 1;
                j += 1;
            }) {}
            if (eqs == level and j < src.len and src[j] == ']') return j + 1;
        }
    }
    return src.len;
}

fn skipLuaQuoted(src: []const u8, pos: usize, quote: u8) usize {
    var i = pos + 1;
    while (i < src.len) : (i += 1) {
        if (src[i] == '\\') {
            i += 1;
            if (i >= src.len) break;
            continue;
        }
        if (src[i] == quote) return i + 1;
        if (src[i] == '\n') return i;
    }
    return src.len;
}

fn isStmtBoundaryBefore(src: []const u8, pos: usize) bool {
    var k = pos;
    while (k > 0 and (src[k - 1] == ' ' or src[k - 1] == '\t')) : (k -= 1) {}
    if (k == 0 or src[k - 1] == '\n' or src[k - 1] == ';') return true;
    // Allow single-line `if cond then log.debug(...) end` / `do log.debug(...) end` / `else log.debug(...) end`
    var wstart = k;
    while (wstart > 0 and isIdentCont(src[wstart - 1])) : (wstart -= 1) {}
    const word = src[wstart..k];
    if (std.mem.eql(u8, word, "then") or std.mem.eql(u8, word, "do") or std.mem.eql(u8, word, "else")) {
        if (wstart == 0 or !isIdentCont(src[wstart - 1])) return true;
    }
    return false;
}

fn isStmtBoundaryAfter(src: []const u8, pos: usize) bool {
    var k = pos;
    while (k < src.len and (src[k] == ' ' or src[k] == '\t')) : (k += 1) {}
    if (k >= src.len or src[k] == '\n' or src[k] == ';') return true;
    if (k + 1 < src.len and src[k] == '-' and src[k + 1] == '-') return true;
    var wend = k;
    while (wend < src.len and isIdentCont(src[wend])) : (wend += 1) {}
    const word = src[k..wend];
    if (std.mem.eql(u8, word, "end") or std.mem.eql(u8, word, "else") or
        std.mem.eql(u8, word, "elseif") or std.mem.eql(u8, word, "until"))
    {
        return true;
    }
    return false;
}

fn matchDebugCall(src: []const u8, pos: usize) ?usize {
    const prefixes = [_][]const u8{ "log.debug", "log_obj.debug" };
    for (prefixes) |pf| {
        if (pos + pf.len <= src.len and std.mem.eql(u8, src[pos .. pos + pf.len], pf)) {
            if (pos > 0 and (isIdentCont(src[pos - 1]) or src[pos - 1] == '.')) return null;
            var k = pos + pf.len;
            while (k < src.len and (src[k] == ' ' or src[k] == '\t')) : (k += 1) {}
            if (k < src.len and src[k] == '(') return k;
        }
    }
    return null;
}

/// Strips standalone `log.debug(...)` / `log_obj.debug(...)` statements and
/// `-- @debug-begin` ... `-- @debug-end` blocks while preserving newlines for line numbers.
fn stripDebugLuaAlloc(alloc: std.mem.Allocator, src: []const u8) !struct { source: []const u8, count: usize } {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, src.len);

    var i: usize = 0;
    var in_debug_block = false;
    var count: usize = 0;

    while (i < src.len) {
        // Comments (single-line & long comments)
        if (src[i] == '-' and i + 1 < src.len and src[i + 1] == '-') {
            if (luaLongBracketLevel(src, i + 2)) |lvl| {
                const end_pos = skipLuaLongBracket(src, i + 2, lvl);
                if (in_debug_block) {
                    for (src[i..end_pos]) |ch| {
                        if (ch == '\n') try out.append(alloc, '\n');
                    }
                } else {
                    try out.appendSlice(alloc, src[i..end_pos]);
                }
                i = end_pos;
                continue;
            }
            const line_end = std.mem.indexOfScalarPos(u8, src, i + 2, '\n') orelse src.len;
            const trimmed = std.mem.trim(u8, src[i + 2 .. line_end], " \t\r");
            if (std.mem.eql(u8, trimmed, "@debug-begin")) {
                in_debug_block = true;
                count += 1;
                i = line_end;
                continue;
            }
            if (std.mem.eql(u8, trimmed, "@debug-end")) {
                in_debug_block = false;
                i = line_end;
                continue;
            }
            if (in_debug_block) {
                i = line_end;
                continue;
            }
            try out.appendSlice(alloc, src[i..line_end]);
            i = line_end;
            continue;
        }

        if (in_debug_block) {
            if (src[i] == '\n') try out.append(alloc, '\n');
            i += 1;
            continue;
        }

        // Strings
        if (src[i] == '\'' or src[i] == '"') {
            const end_pos = skipLuaQuoted(src, i, src[i]);
            try out.appendSlice(alloc, src[i..end_pos]);
            i = end_pos;
            continue;
        }
        if (luaLongBracketLevel(src, i)) |lvl| {
            const end_pos = skipLuaLongBracket(src, i, lvl);
            try out.appendSlice(alloc, src[i..end_pos]);
            i = end_pos;
            continue;
        }

        // Standalone log.debug(...) / log_obj.debug(...)
        if (isStmtBoundaryBefore(src, i)) {
            if (matchDebugCall(src, i)) |lparen| {
                var j = lparen + 1;
                var depth: usize = 1;
                while (j < src.len and depth > 0) {
                    if (src[j] == '\'' or src[j] == '"') {
                        j = skipLuaQuoted(src, j, src[j]);
                        continue;
                    }
                    if (src[j] == '-' and j + 1 < src.len and src[j + 1] == '-') {
                        if (luaLongBracketLevel(src, j + 2)) |lvl| {
                            j = skipLuaLongBracket(src, j + 2, lvl);
                        } else {
                            j = std.mem.indexOfScalarPos(u8, src, j + 2, '\n') orelse src.len;
                        }
                        continue;
                    }
                    if (luaLongBracketLevel(src, j)) |lvl| {
                        j = skipLuaLongBracket(src, j, lvl);
                        continue;
                    }
                    if (src[j] == '(') depth += 1 else if (src[j] == ')') depth -= 1;
                    j += 1;
                }
                if (depth == 0 and isStmtBoundaryAfter(src, j)) {
                    for (src[i..j]) |ch| {
                        if (ch == '\n') try out.append(alloc, '\n');
                    }
                    var after = j;
                    while (after < src.len and (src[after] == ' ' or src[after] == '\t')) : (after += 1) {}
                    if (after < src.len and src[after] == ';') {
                        j = after + 1;
                    }
                    count += 1;
                    i = j;
                    continue;
                }
            }
        }

        try out.append(alloc, src[i]);
        i += 1;
    }

    return .{ .source = try out.toOwnedSlice(alloc), .count = count };
}

// --------------------------------------------------------------------------
// Minimal Lua table-literal parser (meta.lua only; no expressions/functions).
// --------------------------------------------------------------------------

fn isIdentStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}
fn isIdentCont(c: u8) bool {
    return isIdentStart(c) or (c >= '0' and c <= '9');
}
fn isHexDigit(c: u8) bool {
    return (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}
fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c;
}

const Parser = struct {
    alloc: std.mem.Allocator,
    src: []const u8,
    file: []const u8,
    i: usize = 0,
    err_msg: ?[]const u8 = null,

    fn err(self: *Parser, comptime fmt: []const u8, args: anytype) anyerror {
        const detail = std.fmt.allocPrint(self.alloc, fmt, args) catch "解析错误";
        var line: usize = 1;
        var last_nl: isize = -1;
        const end = @min(self.i, self.src.len);
        for (self.src[0..end], 0..) |c, idx| {
            if (c == '\n') {
                line += 1;
                last_nl = @intCast(idx);
            }
        }
        const col: usize = @intCast(@as(isize, @intCast(end)) - last_nl);
        self.err_msg = std.fmt.allocPrint(self.alloc, "{s}:{d}:{d}: {s}", .{ self.file, line, col, detail }) catch detail;
        return error.ParseFailed;
    }

    fn skipWs(self: *Parser) anyerror!void {
        while (self.i < self.src.len) {
            const c = self.src[self.i];
            if (isSpace(c)) {
                self.i += 1;
                continue;
            }
            if (c == '-' and self.i + 1 < self.src.len and self.src[self.i + 1] == '-') {
                if (self.i + 3 < self.src.len and self.src[self.i + 2] == '[' and self.src[self.i + 3] == '[') {
                    const rel = std.mem.indexOf(u8, self.src[self.i + 4 ..], "]]") orelse
                        return self.err("unterminated block comment", .{});
                    self.i = self.i + 4 + rel + 2;
                    continue;
                }
                if (std.mem.indexOfScalar(u8, self.src[self.i + 2 ..], '\n')) |rel| {
                    self.i = self.i + 2 + rel + 1;
                } else {
                    self.i = self.src.len;
                }
                continue;
            }
            break;
        }
    }

    fn parseIdent(self: *Parser) anyerror![]const u8 {
        try self.skipWs();
        if (self.i >= self.src.len or !isIdentStart(self.src[self.i])) return self.err("expected identifier", .{});
        const start = self.i;
        self.i += 1;
        while (self.i < self.src.len and isIdentCont(self.src[self.i])) self.i += 1;
        return self.src[start..self.i];
    }

    fn parseQuoted(self: *Parser) anyerror![]const u8 {
        try self.skipWs();
        if (self.i >= self.src.len) return self.err("expected string", .{});
        const quote = self.src[self.i];
        if (quote != '"' and quote != '\'') return self.err("expected string", .{});
        self.i += 1;
        var out: std.ArrayList(u8) = .empty;
        while (self.i < self.src.len) {
            const ch = self.src[self.i];
            self.i += 1;
            if (ch == quote) return try out.toOwnedSlice(self.alloc);
            if (ch == '\\') {
                if (self.i >= self.src.len) return self.err("unterminated string", .{});
                const next = self.src[self.i];
                self.i += 1;
                switch (next) {
                    'n' => try out.append(self.alloc, '\n'),
                    't' => try out.append(self.alloc, '\t'),
                    'r' => try out.append(self.alloc, '\r'),
                    '\\' => try out.append(self.alloc, '\\'),
                    '"' => try out.append(self.alloc, '"'),
                    '\'' => try out.append(self.alloc, '\''),
                    'u' => {
                        if (self.i >= self.src.len or self.src[self.i] != '{') return self.err("bad \\u escape", .{});
                        self.i += 1;
                        const rel_end = std.mem.indexOfScalar(u8, self.src[self.i..], '}') orelse return self.err("bad \\u escape", .{});
                        const hex = self.src[self.i .. self.i + rel_end];
                        const cp = std.fmt.parseInt(u21, hex, 16) catch return self.err("bad \\u escape", .{});
                        self.i += rel_end + 1;
                        var enc: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(cp, &enc) catch return self.err("bad \\u escape", .{});
                        try out.appendSlice(self.alloc, enc[0..n]);
                    },
                    'x' => {
                        if (self.i + 2 > self.src.len) return self.err("bad \\x escape", .{});
                        const cp = std.fmt.parseInt(u21, self.src[self.i .. self.i + 2], 16) catch return self.err("bad \\x escape", .{});
                        self.i += 2;
                        var enc: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(cp, &enc) catch return self.err("bad \\x escape", .{});
                        try out.appendSlice(self.alloc, enc[0..n]);
                    },
                    else => return self.err("unsupported escape \\{c}", .{next}),
                }
                continue;
            }
            if (ch == '\n') return self.err("unterminated string", .{});
            try out.append(self.alloc, ch);
        }
        return self.err("unterminated string", .{});
    }

    fn numberKey(self: *Parser, n: f64) anyerror![]const u8 {
        if (@floor(n) == n and n >= -9.0e15 and n <= 9.0e15) {
            return std.fmt.allocPrint(self.alloc, "{d}", .{@as(i64, @intFromFloat(n))});
        }
        return std.fmt.allocPrint(self.alloc, "{d}", .{n});
    }

    fn parseNumber(self: *Parser) anyerror!Value {
        try self.skipWs();
        const start = self.i;
        const neg = self.i < self.src.len and self.src[self.i] == '-';
        if (neg) self.i += 1;
        if (self.i + 1 < self.src.len and self.src[self.i] == '0' and
            (self.src[self.i + 1] == 'x' or self.src[self.i + 1] == 'X'))
        {
            self.i += 2;
            const dstart = self.i;
            while (self.i < self.src.len and isHexDigit(self.src[self.i])) self.i += 1;
            if (self.i == dstart) return self.err("expected number", .{});
            const mag = std.fmt.parseInt(u64, self.src[dstart..self.i], 16) catch return self.err("invalid number", .{});
            const val: f64 = @floatFromInt(mag);
            return .{ .number = if (neg) -val else val };
        }
        if (neg) self.i = start;
        var has_digit = false;
        while (self.i < self.src.len and self.src[self.i] >= '0' and self.src[self.i] <= '9') {
            self.i += 1;
            has_digit = true;
        }
        if (self.i < self.src.len and self.src[self.i] == '.') {
            self.i += 1;
            while (self.i < self.src.len and self.src[self.i] >= '0' and self.src[self.i] <= '9') {
                self.i += 1;
                has_digit = true;
            }
        }
        if (!has_digit) return self.err("expected number", .{});
        if (self.i < self.src.len and (self.src[self.i] == 'e' or self.src[self.i] == 'E')) {
            self.i += 1;
            if (self.i < self.src.len and (self.src[self.i] == '+' or self.src[self.i] == '-')) self.i += 1;
            const estart = self.i;
            while (self.i < self.src.len and self.src[self.i] >= '0' and self.src[self.i] <= '9') self.i += 1;
            if (self.i == estart) return self.err("expected number", .{});
        }
        const token = self.src[start..self.i];
        const n = std.fmt.parseFloat(f64, token) catch return self.err("invalid number", .{});
        if (!std.math.isFinite(n)) return self.err("invalid number", .{});
        return .{ .number = n };
    }

    fn parseValue(self: *Parser) anyerror!Value {
        try self.skipWs();
        if (self.i >= self.src.len) return self.err("unexpected end of input", .{});
        const c = self.src[self.i];
        if (c == '{') return try self.parseTable();
        if (c == '"' or c == '\'') return .{ .string = try self.parseQuoted() };
        if (c == '-' or c == '.' or (c >= '0' and c <= '9')) return try self.parseNumber();
        if (c == '[' and self.i + 1 < self.src.len and self.src[self.i + 1] == '[') {
            const start = self.i + 2;
            const rel = std.mem.indexOf(u8, self.src[start..], "]]") orelse return self.err("unterminated long string", .{});
            const end = start + rel;
            self.i = end + 2;
            return .{ .string = self.src[start..end] };
        }
        if (isIdentStart(c)) {
            const ident = try self.parseIdent();
            if (std.mem.eql(u8, ident, "true")) return .{ .boolean = true };
            if (std.mem.eql(u8, ident, "false")) return .{ .boolean = false };
            if (std.mem.eql(u8, ident, "nil")) return .nullv;
            return self.err("unsupported identifier '{s}' in data literal", .{ident});
        }
        return self.err("unexpected character '{c}'", .{c});
    }

    fn parseTable(self: *Parser) anyerror!Value {
        try self.skipWs();
        if (self.i >= self.src.len or self.src[self.i] != '{') return self.err("expected '{{'", .{});
        self.i += 1;
        const tbl = try self.alloc.create(Table);
        tbl.* = .{};
        while (true) {
            try self.skipWs();
            if (self.i >= self.src.len) return self.err("unterminated table", .{});
            if (self.src[self.i] == '}') {
                self.i += 1;
                break;
            }
            var key: ?[]const u8 = null;
            if (self.src[self.i] == '[' and !(self.i + 1 < self.src.len and self.src[self.i + 1] == '[')) {
                self.i += 1;
                const kv = try self.parseValue();
                try self.skipWs();
                if (self.i >= self.src.len or self.src[self.i] != ']') return self.err("expected ']'", .{});
                self.i += 1;
                try self.skipWs();
                if (self.i >= self.src.len or self.src[self.i] != '=') return self.err("expected '='", .{});
                self.i += 1;
                switch (kv) {
                    .string => |s| key = s,
                    .number => |n| key = try self.numberKey(n),
                    else => return self.err("invalid table key", .{}),
                }
            } else if (isIdentStart(self.src[self.i])) {
                const save = self.i;
                const ident = try self.parseIdent();
                try self.skipWs();
                if (self.i < self.src.len and self.src[self.i] == '=') {
                    self.i += 1;
                    key = ident;
                } else {
                    self.i = save;
                }
            }
            const val = try self.parseValue();
            if (key) |k| {
                try tbl.named.append(self.alloc, .{ .key = k, .value = val });
            } else {
                try tbl.array.append(self.alloc, val);
            }
            try self.skipWs();
            if (self.i < self.src.len and (self.src[self.i] == ',' or self.src[self.i] == ';')) {
                self.i += 1;
                continue;
            }
            if (self.i < self.src.len and self.src[self.i] == '}') {
                self.i += 1;
                break;
            }
            return self.err("expected ',' or '}}'", .{});
        }
        return .{ .table = tbl };
    }

    fn parseMeta(self: *Parser) anyerror!Value {
        try self.skipWs();
        const kw = try self.parseIdent();
        if (!std.mem.eql(u8, kw, "return")) return self.err("meta.lua must be 'return {{ ... }}'", .{});
        const v = try self.parseValue();
        try self.skipWs();
        if (self.i < self.src.len) return self.err("unexpected trailing content", .{});
        return v;
    }
};

// --------------------------------------------------------------------------
// Builder: meta validation, require scanning, bundling, output.
// --------------------------------------------------------------------------

const Builder = struct {
    alloc: std.mem.Allocator,
    io: std.Io,
    check_only: bool = false,
    strip_debug: bool = false,
    dist_dir_override: ?[]const u8 = null,
    stripped_total: usize = 0,
    err_msg: ?[]const u8 = null,

    fn fail(self: *Builder, comptime fmt: []const u8, args: anytype) anyerror {
        self.err_msg = std.fmt.allocPrint(self.alloc, fmt, args) catch "构建错误";
        return error.BuildFailed;
    }

    fn appendFmt(self: *Builder, out: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) !void {
        const s = try std.fmt.allocPrint(self.alloc, fmt, args);
        try out.appendSlice(self.alloc, s);
    }

    fn isFile(self: *Builder, path: []const u8) bool {
        const st = std.Io.Dir.cwd().statFile(self.io, path, .{}) catch return false;
        return st.kind == .file;
    }

    fn readFile(self: *Builder, path: []const u8, comptime limit: usize) anyerror![]const u8 {
        return std.Io.Dir.cwd().readFileAlloc(self.io, path, self.alloc, .limited(limit)) catch |e|
            return self.fail("读取 {s} 失败: {s}", .{ path, @errorName(e) });
    }

    // ---------------------------------------------------------- meta validate

    fn metaStringField(self: *Builder, t: *const Table, field: []const u8) anyerror![]const u8 {
        const v = t.get(field) orelse return "";
        return switch (v) {
            .nullv => "",
            .string => |s| s,
            else => self.fail("meta.{s}: 必须是字符串", .{field}),
        };
    }

    fn requiredString(self: *Builder, t: *const Table, field: []const u8, where: []const u8) anyerror![]const u8 {
        const v = t.get(field) orelse return self.fail("{s}: 必须是字符串", .{where});
        const s = switch (v) {
            .string => |s| s,
            else => return self.fail("{s}: 必须是字符串", .{where}),
        };
        if (s.len == 0) return self.fail("{s}: 不能为空", .{where});
        return s;
    }

    fn expectArray(self: *Builder, v: Value, what: []const u8) anyerror!*const Table {
        const t = switch (v) {
            .table => |tt| tt,
            else => return self.fail("{s}: 必须是数组", .{what}),
        };
        if (t.named.items.len != 0) return self.fail("{s}: 必须是数组", .{what});
        return t;
    }

    fn validateMeta(self: *Builder, task_id: []const u8, v: Value) anyerror!Meta {
        const t = switch (v) {
            .table => |tt| tt,
            else => return self.fail("meta.lua must return a table", .{}),
        };
        if (t.array.items.len > 0) return self.fail("meta.lua: 不支持数组元素", .{});
        for (t.named.items) |e| {
            if (!containsStr(&meta_top_fields, e.key)) return self.fail("meta.lua: 未知字段 '{s}'", .{e.key});
        }
        const id = try self.metaStringField(t, "id");
        if (id.len == 0 or !isLowerName(id)) return self.fail("meta.id '{s}' 非法（仅允许小写字母/数字/下划线）", .{id});
        if (!std.mem.eql(u8, id, task_id)) return self.fail("meta.id '{s}' 必须与目录名 '{s}' 一致", .{ id, task_id });
        const name = try self.metaStringField(t, "name");
        if (name.len == 0) return self.fail("meta.name 不能为空", .{});

        var meta = Meta{ .id = id, .name = name };
        const desc = try self.metaStringField(t, "description");
        if (desc.len > 0) meta.description = desc;
        const group = try self.metaStringField(t, "group");
        if (group.len > 0) meta.group = group;
        const phase = try self.metaStringField(t, "phase");
        if (phase.len > 0) meta.phase = phase;
        const hint = try self.metaStringField(t, "hint");
        if (hint.len > 0) meta.hint = hint;
        const confirm_text = try self.metaStringField(t, "confirm_text");
        if (confirm_text.len > 0) meta.confirm_text = confirm_text;

        if (t.get("data")) |dv| {
            const arr = try self.expectArray(dv, "meta.data");
            var list: std.ArrayList([]const u8) = .empty;
            for (arr.array.items, 0..) |item, idx| {
                const s = switch (item) {
                    .string => |ss| ss,
                    else => return self.fail("meta.data[{d}]: 必须是字符串", .{idx}),
                };
                if (s.len == 0 or s.len > 128 or std.mem.indexOfAny(u8, s, "/\\") != null or std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..") or std.mem.indexOf(u8, s, "..") != null) {
                    return self.fail("meta.data[{d}]: 非法数据文件名 '{s}'", .{ idx, s });
                }
                try list.append(self.alloc, s);
            }
            if (list.items.len > 0) meta.data = try list.toOwnedSlice(self.alloc);
        }
        if (t.get("templates")) |tv| {
            const arr = try self.expectArray(tv, "meta.templates");
            var list: std.ArrayList([]const u8) = .empty;
            for (arr.array.items, 0..) |item, idx| {
                const s = switch (item) {
                    .string => |ss| ss,
                    else => return self.fail("meta.templates[{d}]: 必须是字符串", .{idx}),
                };
                if (s.len > 64) return self.fail("meta.templates[{d}]: 前缀过长", .{idx});
                try list.append(self.alloc, s);
            }
            if (list.items.len > 0) meta.templates = try list.toOwnedSlice(self.alloc);
        }
        if (t.get("native_tasks")) |nv| {
            const arr = try self.expectArray(nv, "meta.native_tasks");
            var list: std.ArrayList([]const u8) = .empty;
            for (arr.array.items, 0..) |item, idx| {
                const s = switch (item) {
                    .string => |ss| ss,
                    else => return self.fail("meta.native_tasks[{d}]: 必须是字符串", .{idx}),
                };
                if (s.len == 0 or s.len > 64) return self.fail("meta.native_tasks[{d}]: 名称非法", .{idx});
                try list.append(self.alloc, s);
            }
            if (list.items.len > 0) meta.native_tasks = try list.toOwnedSlice(self.alloc);
        }
        if (t.get("ocr")) |ov| {
            switch (ov) {
                .nullv => {},
                .boolean => |b| meta.ocr = b,
                else => return self.fail("meta.ocr 必须是 boolean", .{}),
            }
        }

        if (t.get("options")) |ov| {
            const arr = try self.expectArray(ov, "meta.options");
            var opts: std.ArrayList(OptionDef) = .empty;
            var seen = std.StringHashMap(void).init(self.alloc);
            for (arr.array.items, 0..) |raw, idx| {
                const where = try std.fmt.allocPrint(self.alloc, "options[{d}]", .{idx});
                const ot = switch (raw) {
                    .table => |tt| tt,
                    else => return self.fail("{s}: 必须是表", .{where}),
                };
                if (ot.named.items.len == 0 or ot.array.items.len > 0) return self.fail("{s}: 必须是表", .{where});
                for (ot.named.items) |e| {
                    if (!containsStr(&option_fields, e.key)) return self.fail("{s}: 未知字段 '{s}'", .{ where, e.key });
                }
                const key = try self.requiredString(ot, "key", try std.fmt.allocPrint(self.alloc, "{s}.key", .{where}));
                if (!isLowerName(key)) return self.fail("{s}.key '{s}' 非法", .{ where, key });
                if (seen.contains(key)) return self.fail("{s}.key 重复: {s}", .{ where, key });
                try seen.put(key, {});
                const label = try self.requiredString(ot, "label", try std.fmt.allocPrint(self.alloc, "{s}.label", .{where}));
                const kind = try self.requiredString(ot, "type", try std.fmt.allocPrint(self.alloc, "{s}.type", .{where}));
                if (!containsStr(&option_types, kind)) return self.fail("{s}.type 非法: {s}", .{ where, kind });

                var opt = OptionDef{ .key = key, .label = label, .kind = kind };
                inline for (.{ "default", "help", "section" }) |field| {
                    if (ot.get(field)) |fv| switch (fv) {
                        .nullv => {},
                        .string => |s| {
                            if (s.len > 0) {
                                if (comptime std.mem.eql(u8, field, "default")) opt.default_text = s;
                                if (comptime std.mem.eql(u8, field, "help")) opt.help = s;
                                if (comptime std.mem.eql(u8, field, "section")) opt.section = s;
                            }
                        },
                        else => return self.fail("{s}.{s}: 必须是字符串", .{ where, field }),
                    };
                }

                var choices: []const []const u8 = &.{};
                if (ot.get("choices")) |cv| switch (cv) {
                    .nullv => {},
                    else => {
                        const ct = try self.expectArray(cv, try std.fmt.allocPrint(self.alloc, "{s}.choices", .{where}));
                        var list: std.ArrayList([]const u8) = .empty;
                        for (ct.array.items, 0..) |item, j| {
                            const s = switch (item) {
                                .string => |ss| ss,
                                else => return self.fail("{s}.choices[{d}]: 必须是字符串", .{ where, j }),
                            };
                            try list.append(self.alloc, s);
                        }
                        choices = try list.toOwnedSlice(self.alloc);
                    },
                };
                if (std.mem.eql(u8, kind, "select") and choices.len == 0) {
                    return self.fail("{s}: select 类型必须提供 choices", .{where});
                }
                opt.choices = choices;

                if (ot.get("advanced")) |av| switch (av) {
                    .nullv => {},
                    .boolean => |b| opt.advanced = b,
                    else => return self.fail("{s}.advanced 必须是 boolean", .{where}),
                };

                if (ot.get("choice_titles")) |tv| switch (tv) {
                    .nullv => {},
                    else => {
                        const tt = try self.expectArray(tv, try std.fmt.allocPrint(self.alloc, "{s}.choice_titles", .{where}));
                        var list: std.ArrayList([]const u8) = .empty;
                        for (tt.array.items, 0..) |item, j| {
                            const s = switch (item) {
                                .string => |ss| ss,
                                else => return self.fail("{s}.choice_titles[{d}]: 必须是字符串", .{ where, j }),
                            };
                            try list.append(self.alloc, s);
                        }
                        const titles = try list.toOwnedSlice(self.alloc);
                        if (titles.len > 0 and titles.len != choices.len) {
                            return self.fail("{s}.choice_titles 长度必须与 choices 相同", .{where});
                        }
                        opt.choice_titles = titles;
                    },
                };
                try opts.append(self.alloc, opt);
            }
            if (opts.items.len > 0) meta.options = try opts.toOwnedSlice(self.alloc);
        }
        return meta;
    }

    // ------------------------------------------------------ require scanning

    const ScanResult = struct {
        strong: []const []const u8,
        weak: []const []const u8,
    };

    fn scanRequires(self: *Builder, file: []const u8, src: []const u8) anyerror!ScanResult {
        var specs: std.ArrayList([]const u8) = .empty;
        var weak_specs: std.ArrayList([]const u8) = .empty;
        var i: usize = 0;
        const n = src.len;
        while (i < n) {
            const ch = src[i];
            if (ch == '-' and i + 1 < n and src[i + 1] == '-') {
                if (i + 3 < n and src[i + 2] == '[' and src[i + 3] == '[') {
                    const rel = std.mem.indexOf(u8, src[i + 4 ..], "]]") orelse return self.fail("{s}: 未闭合的长字符串/注释", .{file});
                    i = i + 4 + rel + 2;
                } else if (std.mem.indexOfScalar(u8, src[i + 2 ..], '\n')) |rel| {
                    i = i + 2 + rel + 1;
                } else {
                    i = n;
                }
                continue;
            }
            if (ch == '"' or ch == '\'') {
                const q = ch;
                i += 1;
                while (i < n) {
                    if (src[i] == '\\') {
                        i = if (i + 1 < n) i + 2 else n;
                    } else if (src[i] == q) {
                        i += 1;
                        break;
                    } else {
                        i += 1;
                    }
                }
                continue;
            }
            if (ch == '[' and i + 1 < n and src[i + 1] == '[') {
                const rel = std.mem.indexOf(u8, src[i + 2 ..], "]]") orelse return self.fail("{s}: 未闭合的长字符串/注释", .{file});
                i = i + 2 + rel + 2;
                continue;
            }
            if (ch == 'r' and i + 7 <= n and std.mem.eql(u8, src[i .. i + 7], "require") and
                (i == 0 or !isIdentCont(src[i - 1])) and (i + 7 >= n or !isIdentCont(src[i + 7])))
            {
                var j = i + 7;
                while (j < n and isSpace(src[j])) j += 1;
                if (j < n and src[j] == '(') {
                    const spec = try self.scanStringCall(file, src, j + 1);
                    try specs.append(self.alloc, spec.spec);
                    i = spec.next;
                    continue;
                }
            }
            // `util.mod("name")` is a lazy registry lookup used for function-local
            // cross-module references (upstream function-level imports). Treat it as
            // a static dependency edge so the target module is bundled.
            if (ch == 'u' and i + 4 <= n and std.mem.eql(u8, src[i .. i + 4], "util") and
                (i == 0 or !isIdentCont(src[i - 1])) and (i + 4 >= n or !isIdentCont(src[i + 4])))
            {
                var j = i + 4;
                while (j < n and isSpace(src[j])) j += 1;
                if (j < n and src[j] == '.') {
                    j += 1;
                    while (j < n and isSpace(src[j])) j += 1;
                    if (j + 3 <= n and std.mem.eql(u8, src[j .. j + 3], "mod") and
                        (j + 3 >= n or !isIdentCont(src[j + 3])))
                    {
                        j += 3;
                        while (j < n and isSpace(src[j])) j += 1;
                        if (j < n and src[j] == '(') {
                            const spec = try self.scanStringCall(file, src, j + 1);
                            try weak_specs.append(self.alloc, spec.spec);
                            i = spec.next;
                            continue;
                        }
                    }
                }
            }
            i += 1;
        }
        return .{
            .strong = try specs.toOwnedSlice(self.alloc),
            .weak = try weak_specs.toOwnedSlice(self.alloc),
        };
    }

    const StringCall = struct { spec: []const u8, next: usize };

    fn scanStringCall(self: *Builder, file: []const u8, src: []const u8, start: usize) anyerror!StringCall {
        var j = start;
        const n = src.len;
        while (j < n and isSpace(src[j])) j += 1;
        if (j >= n or (src[j] != '"' and src[j] != '\'')) {
            return self.fail("{s}: require()/util.mod() 仅允许字符串字面量参数（位置 {d}）", .{ file, start });
        }
        const q = src[j];
        j += 1;
        var lit: std.ArrayList(u8) = .empty;
        while (j < n and src[j] != q) {
            if (src[j] == '\\') {
                if (j + 1 < n) {
                    try lit.append(self.alloc, src[j + 1]);
                    j += 2;
                } else {
                    j += 1;
                }
            } else {
                try lit.append(self.alloc, src[j]);
                j += 1;
            }
        }
        if (j >= n or src[j] != q) return self.fail("{s}: 模块名/require 字符串未闭合", .{file});
        j += 1;
        while (j < n and isSpace(src[j])) j += 1;
        if (j >= n or src[j] != ')') return self.fail("{s}: require()/util.mod() 仅支持单个字符串字面量参数", .{file});
        return .{ .spec = try lit.toOwnedSlice(self.alloc), .next = j + 1 };
    }

    fn resolveModuleSpec(self: *Builder, from_layer: Layer, from_task: ?[]const u8, spec: []const u8) anyerror!Resolved {
        if (spec.len == 0) return self.fail("require('{s}') 名称非法", .{spec});
        if (spec[0] == '.' or std.mem.indexOfScalar(u8, spec, '/') != null or std.mem.indexOfScalar(u8, spec, '\\') != null) {
            return self.fail("require('{s}') 不支持相对/路径写法；使用层名.模块名（如 shared.util）或任务内单段名", .{spec});
        }
        for (spec) |c| {
            const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_' or c == '.';
            if (!ok) return self.fail("require('{s}') 名称非法", .{spec});
        }
        const segs = try splitDots(self.alloc, spec);
        if (segs.len == 0 or segs.len != countDots(spec) + 1) return self.fail("require('{s}') 名称非法", .{spec});

        if (segs.len >= 2) {
            if (parseLayerRoot(segs[0])) |target_layer| {
                const sub = try joinSegs(self.alloc, segs[1..]);
                switch (target_layer) {
                    .battle => {
                        if (from_layer != .task and from_layer != .battle) {
                            return self.fail("require('{s}') 违反分层规则：{s} 不能依赖 battle", .{ spec, layerName(from_layer) });
                        }
                        const base = try std.fmt.allocPrint(self.alloc, "battle/{s}", .{sub});
                        return self.checkModule(base, spec);
                    },
                    .shared => {
                        const base = try std.fmt.allocPrint(self.alloc, "shared/{s}", .{sub});
                        return self.checkModule(base, spec);
                    },
                    .gen => {
                        const base = try std.fmt.allocPrint(self.alloc, "gen/{s}", .{sub});
                        return self.checkModule(base, spec);
                    },
                    .task => unreachable,
                }
            }
        }
        const joined = try joinSegs(self.alloc, segs);
        return switch (from_layer) {
            .task => blk: {
                const tid = from_task orelse return self.fail("require('{s}') 缺少任务上下文", .{spec});
                const task_base = try std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ tid, joined });
                const task_path = try std.fmt.allocPrint(self.alloc, "{s}/{s}.lua", .{ game_root, task_base });
                if (self.isFile(task_path)) break :blk self.checkModule(task_base, spec);
                // Fallback: flat single-segment requires resolve to shared modules.
                const shared_base = try std.fmt.allocPrint(self.alloc, "shared/{s}", .{joined});
                const shared_path = try std.fmt.allocPrint(self.alloc, "{s}/{s}.lua", .{ game_root, shared_base });
                if (self.isFile(shared_path)) break :blk self.checkModule(shared_base, spec);
                return self.fail("require('{s}') 未找到模块 {s}", .{ spec, task_path });
            },
            .battle => blk: {
                const base = try std.fmt.allocPrint(self.alloc, "battle/{s}", .{joined});
                break :blk self.checkModule(base, spec);
            },
            .shared => blk: {
                const base = try std.fmt.allocPrint(self.alloc, "shared/{s}", .{joined});
                break :blk self.checkModule(base, spec);
            },
            .gen => self.fail("require('{s}') gen 为生成物，不可手写 require", .{spec}),
        };
    }

    fn checkModule(self: *Builder, base_rel: []const u8, spec: []const u8) anyerror!Resolved {
        const path = try std.fmt.allocPrint(self.alloc, "{s}/{s}.lua", .{ game_root, base_rel });
        if (!self.isFile(path)) return self.fail("require('{s}') 未找到模块 {s}", .{ spec, path });
        const info = layerOfRel(base_rel);
        return .{
            .rel = base_rel,
            .key = try moduleKeyOfRel(self.alloc, base_rel),
            .layer = info.layer,
            .task_id = info.task_id,
        };
    }

    fn validateLayerEdge(self: *Builder, from_key: []const u8, from_layer: Layer, from_task: ?[]const u8, to: Resolved) anyerror!void {
        if (from_layer == .gen) return self.fail("{s}: gen 生成物不可依赖其他模块", .{from_key});
        if (to.layer == .task) {
            const same = from_layer == .task and from_task != null and to.task_id != null and std.mem.eql(u8, from_task.?, to.task_id.?);
            if (!same) return self.fail("{s} 不能依赖任务模块 {s}（禁止跨任务/反向依赖）", .{ from_key, to.key });
        }
        if (from_layer == .shared and to.layer == .shared) {
            const from_d = sharedDomainOf(from_key);
            const to_d = sharedDomainOf(to.key);
            if (from_d != null and to_d != null and !isSharedDomainEdgeAllowed(from_d.?, to_d.?)) {
                return self.fail("{s} ({s}) 不能依赖 {s} ({s})（违反领域单向依赖规则）", .{ from_key, from_d.?, to.key, to_d.? });
            }
        }
    }

    const PendingEdge = struct {
        rel: []const u8,
        key: []const u8,
        layer: Layer,
        task: ?[]const u8,
    };

    fn visitModule(
        self: *Builder,
        rel: []const u8,
        key: []const u8,
        layer: Layer,
        task: ?[]const u8,
        cache: *std.StringHashMap(*ModuleInfo),
        visiting: *std.StringHashMap(void),
        order: *std.ArrayList(*ModuleInfo),
        weak_pending: *std.ArrayList(PendingEdge),
    ) anyerror!void {
        if (cache.contains(key)) return;
        if (visiting.contains(key)) return self.fail("检测到 require 循环：{s}", .{key});
        try visiting.put(key, {});
        defer _ = visiting.remove(key);
        const path = try std.fmt.allocPrint(self.alloc, "{s}/{s}.lua", .{ game_root, rel });
        const raw = try self.readFile(path, 16 * 1024 * 1024);
        const source = try normalizeNewlines(self.alloc, raw);
        const scanned = try self.scanRequires(path, source);
        const info = try self.alloc.create(ModuleInfo);
        info.* = .{ .key = key, .layer = layer, .task_id = task, .file_rel = path, .source = source };
        for (scanned.strong) |spec| {
            const target = try self.resolveModuleSpec(layer, task, spec);
            try self.validateLayerEdge(key, layer, task, target);
            try info.requires.append(self.alloc, .{ .spec = spec, .key = target.key });
            try self.visitModule(target.rel, target.key, target.layer, target.task_id, cache, visiting, order, weak_pending);
        }
        for (scanned.weak) |spec| {
            const target = try self.resolveModuleSpec(layer, task, spec);
            try self.validateLayerEdge(key, layer, task, target);
            try info.requires.append(self.alloc, .{ .spec = spec, .key = target.key });
            if (!std.mem.eql(u8, target.key, key)) {
                try weak_pending.append(self.alloc, .{
                    .rel = target.rel,
                    .key = target.key,
                    .layer = target.layer,
                    .task = target.task_id,
                });
            }
        }
        try cache.put(key, info);
        try order.append(self.alloc, info);
    }

    fn collectModules(self: *Builder, task: TaskLoc) anyerror!Collected {
        const entry_rel = try std.fmt.allocPrint(self.alloc, "{s}/init", .{task.rel_dir});
        const entry_path = try std.fmt.allocPrint(self.alloc, "{s}/{s}.lua", .{ game_root, entry_rel });
        if (!self.isFile(entry_path)) return self.fail("任务 {s} 缺少 init.lua（{s}）", .{ task.id, entry_path });
        var cache = std.StringHashMap(*ModuleInfo).init(self.alloc);
        var visiting = std.StringHashMap(void).init(self.alloc);
        var order: std.ArrayList(*ModuleInfo) = .empty;
        var weak_pending: std.ArrayList(PendingEdge) = .empty;
        const entry_key = try std.fmt.allocPrint(self.alloc, "{s}.init", .{task.id});
        try self.visitModule(entry_rel, entry_key, .task, task.rel_dir, &cache, &visiting, &order, &weak_pending);
        var wi: usize = 0;
        while (wi < weak_pending.items.len) : (wi += 1) {
            const p = weak_pending.items[wi];
            if (!cache.contains(p.key)) {
                try self.visitModule(p.rel, p.key, p.layer, p.task, &cache, &visiting, &order, &weak_pending);
            }
        }
        return .{ .ordered = try order.toOwnedSlice(self.alloc), .entry_key = entry_key };
    }

    fn collectBattleModules(self: *Builder) anyerror!Collected {
        const entry_rel = "battle/battle";
        const entry_path = try std.fmt.allocPrint(self.alloc, "{s}/battle/battle.lua", .{game_root});
        if (!self.isFile(entry_path)) return self.fail("battle 缺少 battle/battle.lua", .{});
        var cache = std.StringHashMap(*ModuleInfo).init(self.alloc);
        var visiting = std.StringHashMap(void).init(self.alloc);
        var order: std.ArrayList(*ModuleInfo) = .empty;
        var weak_pending: std.ArrayList(PendingEdge) = .empty;
        const entry_key = "battle.battle";
        try self.visitModule(entry_rel, entry_key, .battle, null, &cache, &visiting, &order, &weak_pending);
        var wi: usize = 0;
        while (wi < weak_pending.items.len) : (wi += 1) {
            const p = weak_pending.items[wi];
            if (!cache.contains(p.key)) {
                try self.visitModule(p.rel, p.key, p.layer, p.task, &cache, &visiting, &order, &weak_pending);
            }
        }
        return .{ .ordered = try order.toOwnedSlice(self.alloc), .entry_key = entry_key };
    }

    // -------------------------------------------------------------- bundling

    fn appendLuaQuoted(self: *Builder, out: *std.ArrayList(u8), s: []const u8) !void {
        const a = self.alloc;
        try out.append(a, '"');
        for (s) |c| {
            switch (c) {
                '"' => try out.appendSlice(a, "\\\""),
                '\\' => try out.appendSlice(a, "\\\\"),
                '\n' => try out.appendSlice(a, "\\n"),
                '\r' => try out.appendSlice(a, "\\r"),
                '\t' => try out.appendSlice(a, "\\t"),
                else => {
                    if (c < 0x20) {
                        try self.appendFmt(out, "\\{d:0>3}", .{c});
                    } else {
                        try out.append(a, c);
                    }
                },
            }
        }
        try out.append(a, '"');
    }

    fn buildChunk(self: *Builder, task_id: []const u8, ordered: []const *ModuleInfo, entry_key: []const u8) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        const a = self.alloc;
        try out.appendSlice(a, "-- Generated by games/limbus/tools/build_lua.zig. Do not edit.\n");
        try self.appendFmt(&out, "-- task: {s}\n", .{task_id});
        if (self.strip_debug) {
            try out.appendSlice(a, "if type(_G) == 'table' then _G.__LIMBUS_DEBUG_LOGS = false end\n");
        }
        try out.appendSlice(a,
            "local __mods = {}\n" ++
                "local __reqmap = {}\n" ++
                "local __all_reqmap = {}\n" ++
                "local __loaded = {}\n\n" ++
                "local __load\n" ++
                "__load = function(name)\n" ++
                "  local v = __loaded[name]\n" ++
                "  if v ~= nil then return v end\n" ++
                "  local f = __mods[name]\n" ++
                "  if not f then error('lua module not found: ' .. tostring(name), 2) end\n" ++
                "  v = f(__load)\n" ++
                "  if v == nil then v = true end\n" ++
                "  __loaded[name] = v\n" ++
                "  return v\n" ++
                "end\n\n",
        );
        for (ordered) |m| {
            try out.appendSlice(a, "__reqmap[");
            try self.appendLuaQuoted(&out, m.key);
            try out.appendSlice(a, "] = {\n");
            for (m.requires.items) |r| {
                try out.appendSlice(a, "  [");
                try self.appendLuaQuoted(&out, r.spec);
                try out.appendSlice(a, "] = ");
                try self.appendLuaQuoted(&out, r.key);
                try out.appendSlice(a, ",\n");
            }
            try out.appendSlice(a, "}\n");
            for (m.requires.items) |r| {
                try out.appendSlice(a, "__all_reqmap[");
                try self.appendLuaQuoted(&out, r.spec);
                try out.appendSlice(a, "] = ");
                try self.appendLuaQuoted(&out, r.key);
                try out.appendSlice(a, "\n");
            }
        }
        try out.append(a, '\n');
        for (ordered) |m| {
            try out.appendSlice(a, "__mods[");
            try self.appendLuaQuoted(&out, m.key);
            try out.appendSlice(a, "] = function(__load)\n");
            try out.appendSlice(a,
                "  local require = function(spec)\n" ++
                    "    local key = __reqmap[",
            );
            try self.appendLuaQuoted(&out, m.key);
            try out.appendSlice(a,
                "][spec]\n" ++
                    "    if not key then key = __all_reqmap[spec] end\n" ++
                    "    if not key then error(\"disallowed/unknown require: \" .. tostring(spec), 2) end\n" ++
                    "    return __load(key)\n" ++
                    "  end\n",
            );
            const raw_body = std.mem.trimEnd(u8, m.source, " \t\r\n");
            if (self.strip_debug) {
                const stripped = try stripDebugLuaAlloc(a, raw_body);
                self.stripped_total += stripped.count;
                try out.appendSlice(a, stripped.source);
            } else {
                try out.appendSlice(a, raw_body);
            }
            try out.appendSlice(a, "\nend\n\n");
        }
        try out.appendSlice(a, "return __load(");
        try self.appendLuaQuoted(&out, entry_key);
        try out.appendSlice(a, ")\n");
        return try out.toOwnedSlice(a);
    }

    // ---------------------------------------------------------- JSON output

    fn appendJsonEscaped(self: *Builder, out: *std.ArrayList(u8), s: []const u8) !void {
        const a = self.alloc;
        for (s) |c| {
            switch (c) {
                '"' => try out.appendSlice(a, "\\\""),
                '\\' => try out.appendSlice(a, "\\\\"),
                '\n' => try out.appendSlice(a, "\\n"),
                '\r' => try out.appendSlice(a, "\\r"),
                '\t' => try out.appendSlice(a, "\\t"),
                0x08 => try out.appendSlice(a, "\\b"),
                0x0c => try out.appendSlice(a, "\\f"),
                else => {
                    if (c < 0x20) {
                        try self.appendFmt(out, "\\u{x:0>4}", .{c});
                    } else {
                        try out.append(a, c);
                    }
                },
            }
        }
    }

    fn appendJsonQuoted(self: *Builder, out: *std.ArrayList(u8), s: []const u8) !void {
        try out.append(self.alloc, '"');
        try self.appendJsonEscaped(out, s);
        try out.append(self.alloc, '"');
    }

    fn writeJsonIndent(self: *Builder, out: *std.ArrayList(u8), spaces: usize) !void {
        var k: usize = 0;
        while (k < spaces) : (k += 1) try out.append(self.alloc, ' ');
    }

    fn writeJsonKey(self: *Builder, out: *std.ArrayList(u8), spaces: usize, first: *bool, key: []const u8) !void {
        if (!first.*) try out.appendSlice(self.alloc, ",\n");
        first.* = false;
        try self.writeJsonIndent(out, spaces);
        try self.appendJsonQuoted(out, key);
        try out.appendSlice(self.alloc, ": ");
    }

    fn writeJsonStringField(self: *Builder, out: *std.ArrayList(u8), spaces: usize, first: *bool, key: []const u8, val: []const u8) !void {
        try self.writeJsonKey(out, spaces, first, key);
        try self.appendJsonQuoted(out, val);
    }

    fn writeJsonStringArrayInline(self: *Builder, out: *std.ArrayList(u8), items: []const []const u8) !void {
        try out.append(self.alloc, '[');
        for (items, 0..) |it, idx| {
            if (idx > 0) try out.appendSlice(self.alloc, ", ");
            try self.appendJsonQuoted(out, it);
        }
        try out.append(self.alloc, ']');
    }

    fn writeOptionJson(self: *Builder, out: *std.ArrayList(u8), opt: OptionDef) !void {
        try self.writeJsonIndent(out, 4);
        try out.appendSlice(self.alloc, "{\n");
        var first = true;
        try self.writeJsonStringField(out, 6, &first, "key", opt.key);
        try self.writeJsonStringField(out, 6, &first, "label", opt.label);
        try self.writeJsonStringField(out, 6, &first, "type", opt.kind);
        if (opt.default_text) |v| try self.writeJsonStringField(out, 6, &first, "default", v);
        if (opt.help) |v| try self.writeJsonStringField(out, 6, &first, "help", v);
        if (opt.section) |v| try self.writeJsonStringField(out, 6, &first, "section", v);
        if (opt.choices.len > 0) {
            try self.writeJsonKey(out, 6, &first, "choices");
            try self.writeJsonStringArrayInline(out, opt.choices);
        }
        if (opt.advanced) {
            try self.writeJsonKey(out, 6, &first, "advanced");
            try out.appendSlice(self.alloc, "true");
        }
        if (opt.choice_titles.len > 0) {
            try self.writeJsonKey(out, 6, &first, "choice_titles");
            try self.writeJsonStringArrayInline(out, opt.choice_titles);
        }
        try out.appendSlice(self.alloc, "\n    }");
    }

    fn buildMetaJson(self: *Builder, meta: Meta) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        const a = self.alloc;
        try out.appendSlice(a, "{\n");
        var first = true;
        try self.writeJsonStringField(&out, 2, &first, "id", meta.id);
        try self.writeJsonStringField(&out, 2, &first, "name", meta.name);
        if (meta.description) |v| try self.writeJsonStringField(&out, 2, &first, "description", v);
        if (meta.group) |v| try self.writeJsonStringField(&out, 2, &first, "group", v);
        if (meta.phase) |v| try self.writeJsonStringField(&out, 2, &first, "phase", v);
        if (meta.hint) |v| try self.writeJsonStringField(&out, 2, &first, "hint", v);
        if (meta.confirm_text) |v| try self.writeJsonStringField(&out, 2, &first, "confirm_text", v);
        if (meta.data.len > 0) {
            try self.writeJsonKey(&out, 2, &first, "data");
            try self.writeJsonStringArrayInline(&out, meta.data);
        }
        if (meta.templates.len > 0) {
            try self.writeJsonKey(&out, 2, &first, "templates");
            try self.writeJsonStringArrayInline(&out, meta.templates);
        }
        if (meta.native_tasks.len > 0) {
            try self.writeJsonKey(&out, 2, &first, "native_tasks");
            try self.writeJsonStringArrayInline(&out, meta.native_tasks);
        }
        if (meta.ocr) {
            try self.writeJsonKey(&out, 2, &first, "ocr");
            try out.appendSlice(a, "true");
        }
        if (meta.options.len > 0) {
            try self.writeJsonKey(&out, 2, &first, "options");
            try out.appendSlice(a, "[\n");
            for (meta.options, 0..) |opt, oi| {
                if (oi > 0) try out.appendSlice(a, ",\n");
                try self.writeOptionJson(&out, opt);
            }
            try out.appendSlice(a, "\n  ]");
        }
        try out.appendSlice(a, "\n}\n");
        return try out.toOwnedSlice(a);
    }

    // --------------------------------------------------------------- driver

    fn writeFileAtomic(self: *Builder, path: []const u8, bytes: []const u8) anyerror!void {
        const tmp = try std.fmt.allocPrint(self.alloc, "{s}.tmp", .{path});
        const cwd = std.Io.Dir.cwd();
        var file = cwd.createFile(self.io, tmp, .{}) catch |e| return self.fail("写入 {s} 失败: {s}", .{ path, @errorName(e) });
        file.writeStreamingAll(self.io, bytes) catch |e| {
            file.close(self.io);
            return self.fail("写入 {s} 失败: {s}", .{ path, @errorName(e) });
        };
        file.close(self.io);
        cwd.rename(tmp, cwd, path, self.io) catch |e| return self.fail("写入 {s} 失败: {s}", .{ path, @errorName(e) });
    }

    const TaskLoc = struct {
        id: []const u8,
        rel_dir: []const u8,
    };

    fn discoverTasks(self: *Builder) anyerror![]const TaskLoc {
        var found: std.ArrayList(TaskLoc) = .empty;
        const tasks_root = try std.fmt.allocPrint(self.alloc, "{s}/tasks", .{game_root});
        if (std.Io.Dir.cwd().openDir(self.io, tasks_root, .{ .iterate = true })) |dir_val| {
            var tdir = dir_val;
            defer tdir.close(self.io);
            var git = tdir.iterate();
            while (git.next(self.io) catch |e| return self.fail("扫描 {s} 失败: {s}", .{ tasks_root, @errorName(e) })) |gentry| {
                if (gentry.name.len == 0 or gentry.name[0] == '.') continue;
                const gname = try self.alloc.dupe(u8, gentry.name);
                const gpath = try std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ tasks_root, gname });
                const gst = std.Io.Dir.cwd().statFile(self.io, gpath, .{}) catch continue;
                if (gst.kind != .directory) continue;
                // Support both tasks/<group>/<task>/meta.lua and tasks/<task>/meta.lua.
                const direct_meta = try std.fmt.allocPrint(self.alloc, "{s}/meta.lua", .{gpath});
                if (self.isFile(direct_meta)) {
                    try found.append(self.alloc, .{
                        .id = gname,
                        .rel_dir = try std.fmt.allocPrint(self.alloc, "tasks/{s}", .{gname}),
                    });
                    continue;
                }
                var sdir = std.Io.Dir.cwd().openDir(self.io, gpath, .{ .iterate = true }) catch continue;
                defer sdir.close(self.io);
                var sit = sdir.iterate();
                while (sit.next(self.io) catch null) |sentry| {
                    if (sentry.name.len == 0 or sentry.name[0] == '.') continue;
                    const sname = try self.alloc.dupe(u8, sentry.name);
                    const srel = try std.fmt.allocPrint(self.alloc, "tasks/{s}/{s}", .{ gname, sname });
                    const spath = try std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ game_root, srel });
                    const sst = std.Io.Dir.cwd().statFile(self.io, spath, .{}) catch continue;
                    if (sst.kind != .directory) continue;
                    const smeta = try std.fmt.allocPrint(self.alloc, "{s}/meta.lua", .{spath});
                    if (self.isFile(smeta)) {
                        try found.append(self.alloc, .{ .id = sname, .rel_dir = srel });
                        continue;
                    }
                    const sinit = try std.fmt.allocPrint(self.alloc, "{s}/init.lua", .{spath});
                    if (self.isFile(sinit)) {
                        return self.fail("{s}/init.lua 存在但缺少 meta.lua（任务目录必须声明 meta.lua）", .{spath});
                    }
                }
            }
        } else |_| {
            // Fallback: legacy flat <game_root>/<task>/meta.lua
            var dir = std.Io.Dir.cwd().openDir(self.io, game_root, .{ .iterate = true }) catch |e|
                return self.fail("{s} not found: {s}", .{ game_root, @errorName(e) });
            defer dir.close(self.io);
            var it = dir.iterate();
            while (it.next(self.io) catch |e| return self.fail("扫描 {s} 失败: {s}", .{ game_root, @errorName(e) })) |entry| {
                if (entry.name.len == 0 or entry.name[0] == '.') continue;
                if (containsStr(&reserved_dirs, entry.name)) continue;
                const name = try self.alloc.dupe(u8, entry.name);
                const path = try std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ game_root, name });
                const st = std.Io.Dir.cwd().statFile(self.io, path, .{}) catch continue;
                if (st.kind != .directory) continue;
                const meta_path = try std.fmt.allocPrint(self.alloc, "{s}/meta.lua", .{path});
                if (self.isFile(meta_path)) {
                    try found.append(self.alloc, .{ .id = name, .rel_dir = name });
                    continue;
                }
                const init_path = try std.fmt.allocPrint(self.alloc, "{s}/init.lua", .{path});
                if (self.isFile(init_path)) {
                    return self.fail("{s}/init.lua 存在但缺少 meta.lua（任务目录必须声明 meta.lua）", .{path});
                }
            }
        }
        std.mem.sort(TaskLoc, found.items, {}, struct {
            fn lt(_: void, a: TaskLoc, b: TaskLoc) bool {
                return std.mem.lessThan(u8, a.id, b.id);
            }
        }.lt);
        var idx: usize = 1;
        while (idx < found.items.len) : (idx += 1) {
            if (std.mem.eql(u8, found.items[idx - 1].id, found.items[idx].id)) {
                return self.fail("重复任务 ID '{s}': {s} 与 {s}", .{ found.items[idx].id, found.items[idx - 1].rel_dir, found.items[idx].rel_dir });
            }
        }
        return try found.toOwnedSlice(self.alloc);
    }

    fn buildTask(self: *Builder, task: TaskLoc) anyerror!BuildResult {
        const meta_path = try std.fmt.allocPrint(self.alloc, "{s}/{s}/meta.lua", .{ game_root, task.rel_dir });
        if (!self.isFile(meta_path)) return self.fail("任务 {s} 缺少 meta.lua（{s}）", .{ task.id, meta_path });
        const raw = try self.readFile(meta_path, 1024 * 1024);
        const meta_src = try normalizeNewlines(self.alloc, raw);
        var parser = Parser{ .alloc = self.alloc, .src = meta_src, .file = meta_path };
        const value = parser.parseMeta() catch |e| {
            if (parser.err_msg) |m| self.err_msg = m;
            return e;
        };
        const meta = try self.validateMeta(task.id, value);
        self.stripped_total = 0;
        const collected = try self.collectModules(task);
        const chunk = try self.buildChunk(task.id, collected.ordered, collected.entry_key);
        if (!self.check_only) {
            const dist_dir = self.dist_dir_override orelse try std.fmt.allocPrint(self.alloc, "{s}/dist", .{game_root});
            std.Io.Dir.cwd().createDirPath(self.io, dist_dir) catch |e|
                return self.fail("创建目录 {s} 失败: {s}", .{ dist_dir, @errorName(e) });
            const lua_path = try std.fmt.allocPrint(self.alloc, "{s}/{s}.lua", .{ dist_dir, task.id });
            const json_path = try std.fmt.allocPrint(self.alloc, "{s}/{s}.json", .{ dist_dir, task.id });
            try self.writeFileAtomic(lua_path, chunk);
            const json_text = try self.buildMetaJson(meta);
            try self.writeFileAtomic(json_path, json_text);
        }
        return .{ .lua_bytes = chunk.len, .modules = collected.ordered.len, .stripped_debug = self.stripped_total };
    }

    fn buildBattle(self: *Builder) anyerror!BuildResult {
        self.stripped_total = 0;
        const collected = try self.collectBattleModules();
        const chunk = try self.buildChunk("battle", collected.ordered, collected.entry_key);
        if (!self.check_only) {
            const dist_dir = if (self.dist_dir_override) |d|
                try std.fmt.allocPrint(self.alloc, "{s}/battle", .{d})
            else
                try std.fmt.allocPrint(self.alloc, "{s}/battle/dist", .{game_root});
            std.Io.Dir.cwd().createDirPath(self.io, dist_dir) catch |e|
                return self.fail("创建目录 {s} 失败: {s}", .{ dist_dir, @errorName(e) });
            const out_p = try std.fmt.allocPrint(self.alloc, "{s}/battle.lua", .{dist_dir});
            try self.writeFileAtomic(out_p, chunk);
        }
        return .{ .lua_bytes = chunk.len, .modules = collected.ordered.len, .stripped_debug = self.stripped_total };
    }
};

fn containsStr(list: []const []const u8, s: []const u8) bool {
    for (list) |it| {
        if (std.mem.eql(u8, it, s)) return true;
    }
    return false;
}

fn isLowerName(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '_';
        if (!ok) return false;
    }
    return true;
}

fn isReservedDir(name: []const u8) bool {
    return containsStr(&reserved_dirs, name);
}

fn parseLayerRoot(seg: []const u8) ?Layer {
    if (std.mem.eql(u8, seg, "battle")) return .battle;
    if (std.mem.eql(u8, seg, "shared")) return .shared;
    if (std.mem.eql(u8, seg, "gen")) return .gen;
    return null;
}

fn layerName(layer: Layer) []const u8 {
    return switch (layer) {
        .task => "task",
        .battle => "battle",
        .shared => "shared",
        .gen => "gen",
    };
}

fn sharedDomainOf(key: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, key, "shared.")) return null;
    const rest = key["shared.".len..];
    const dot = std.mem.indexOfScalar(u8, rest, '.') orelse return null;
    return rest[0..dot];
}

fn isSharedDomainEdgeAllowed(from_d: []const u8, to_d: []const u8) bool {
    if (std.mem.eql(u8, from_d, to_d)) return true;
    if (std.mem.eql(u8, to_d, "runtime")) return true;
    if (std.mem.eql(u8, from_d, "runtime")) return false;
    if (std.mem.eql(u8, from_d, "system")) return false;
    if (std.mem.eql(u8, from_d, "team")) return std.mem.eql(u8, to_d, "system");
    if (std.mem.eql(u8, from_d, "daily")) return std.mem.eql(u8, to_d, "system");
    if (std.mem.eql(u8, from_d, "schemacraft")) return std.mem.eql(u8, to_d, "system");
    if (std.mem.eql(u8, from_d, "battle")) return std.mem.eql(u8, to_d, "system") or std.mem.eql(u8, to_d, "team");
    if (std.mem.eql(u8, from_d, "tools")) return std.mem.eql(u8, to_d, "system") or std.mem.eql(u8, to_d, "daily");
    if (std.mem.eql(u8, from_d, "mirror")) {
        return std.mem.eql(u8, to_d, "system") or std.mem.eql(u8, to_d, "team") or
            std.mem.eql(u8, to_d, "battle") or std.mem.eql(u8, to_d, "daily");
    }
    if (std.mem.eql(u8, from_d, "flows")) return true;
    return true;
}

fn layerOfRel(rel: []const u8) struct { layer: Layer, task_id: ?[]const u8 } {
    const slash = std.mem.indexOfScalar(u8, rel, '/') orelse rel.len;
    const first = rel[0..slash];
    if (parseLayerRoot(first)) |l| return .{ .layer = l, .task_id = null };
    if (std.mem.eql(u8, first, "tasks")) {
        // rel is `tasks/<group>/<task>/<mod>` or `tasks/<task>/<mod>`
        const last_slash = std.mem.lastIndexOfScalar(u8, rel, '/') orelse rel.len;
        return .{ .layer = .task, .task_id = rel[0..last_slash] };
    }
    return .{ .layer = .task, .task_id = first };
}

fn moduleKeyOfRel(alloc: std.mem.Allocator, rel: []const u8) ![]const u8 {
    const no_ext = if (std.mem.endsWith(u8, rel, ".lua")) rel[0 .. rel.len - 4] else rel;
    var out: std.ArrayList(u8) = .empty;
    for (no_ext) |c| try out.append(alloc, if (c == '/') '.' else c);
    return try out.toOwnedSlice(alloc);
}

fn countDots(s: []const u8) usize {
    var n: usize = 0;
    for (s) |c| {
        if (c == '.') n += 1;
    }
    return n;
}

fn splitDots(alloc: std.mem.Allocator, s: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i <= s.len) : (i += 1) {
        if (i == s.len or s[i] == '.') {
            const seg = s[start..i];
            if (seg.len == 0) return &.{};
            try list.append(alloc, seg);
            start = i + 1;
        }
    }
    return try list.toOwnedSlice(alloc);
}

fn joinSegs(alloc: std.mem.Allocator, segs: []const []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (segs, 0..) |seg, idx| {
        if (idx > 0) try out.append(alloc, '/');
        try out.appendSlice(alloc, seg);
    }
    return try out.toOwnedSlice(alloc);
}

fn normalizeNewlines(alloc: std.mem.Allocator, src: []const u8) ![]const u8 {
    if (std.mem.indexOf(u8, src, "\r\n") == null) return src;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < src.len) {
        if (src[i] == '\r' and i + 1 < src.len and src[i + 1] == '\n') {
            i += 1;
            continue;
        }
        try out.append(alloc, src[i]);
        i += 1;
    }
    return try out.toOwnedSlice(alloc);
}

fn printBuildError(b: *Builder, id: []const u8, e: anyerror) void {
    const msg = b.err_msg orelse @errorName(e);
    std.debug.print("[build_lua] ERROR {s}: {s}\n", .{ id, msg });
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);

    var check_only = false;
    var strip_debug = false;
    var dist_dir_override: ?[]const u8 = null;
    var want_all = false;
    var want_battle = false;
    var targets: std.ArrayList([]const u8) = .empty;
    var ai: usize = 1;
    while (ai < args.len) : (ai += 1) {
        const arg = args[ai];
        if (std.mem.eql(u8, arg, "--game-root") and ai + 1 < args.len) {
            ai += 1;
            game_root = args[ai];
        } else if (std.mem.eql(u8, arg, "--dist-dir") and ai + 1 < args.len) {
            ai += 1;
            dist_dir_override = args[ai];
        } else if (std.mem.eql(u8, arg, "--check")) {
            check_only = true;
        } else if (std.mem.eql(u8, arg, "--strip-debug") or std.mem.eql(u8, arg, "--release")) {
            strip_debug = true;
        } else if (std.mem.eql(u8, arg, "all")) {
            want_all = true;
        } else if (std.mem.eql(u8, arg, "battle")) {
            want_battle = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            std.debug.print("[build_lua] 未知参数: {s}\n用法: zig build build-lua -- [all|battle|<task>...] [--check] [--strip-debug|--release] [--dist-dir DIR]\n", .{arg});
            std.process.exit(2);
        } else {
            try targets.append(alloc, arg);
        }
    }

    var b = Builder{
        .alloc = alloc,
        .io = io,
        .check_only = check_only,
        .strip_debug = strip_debug,
        .dist_dir_override = dist_dir_override,
    };
    const discovered = b.discoverTasks() catch |e| {
        const msg = b.err_msg orelse @errorName(e);
        std.debug.print("[build_lua] ERROR: {s}\n", .{msg});
        std.process.exit(1);
    };
    var selected: std.ArrayList(Builder.TaskLoc) = .empty;
    const want_all_tasks = want_all or (targets.items.len == 0 and !want_battle);
    if (want_all_tasks) {
        try selected.appendSlice(alloc, discovered);
    } else {
        for (targets.items) |tid| {
            var matched: ?Builder.TaskLoc = null;
            for (discovered) |loc| {
                if (std.mem.eql(u8, loc.id, tid)) {
                    matched = loc;
                    break;
                }
            }
            if (matched) |loc| {
                try selected.append(alloc, loc);
            } else {
                std.debug.print("[build_lua] ERROR {s}: 未在 {s}/tasks 下找到任务\n", .{ tid, game_root });
                std.process.exit(1);
            }
        }
    }
    const include_battle = want_battle or want_all_tasks;
    if (!include_battle and selected.items.len == 0) {
        std.debug.print("[build_lua] 未发现任何任务（需要 games/limbus/tasks/<group>/<task>/meta.lua）\n", .{});
        std.process.exit(1);
    }

    var failed = false;
    if (include_battle) {
        const battle_present = b.isFile(try std.fmt.allocPrint(alloc, "{s}/battle/battle.lua", .{game_root}));
        if (battle_present or want_battle) {
            b.err_msg = null;
            if (b.buildBattle()) |res| {
                std.debug.print("[build_lua] {s} battle: {d} modules, {d} bytes\n", .{
                    if (check_only) "checked" else "built",
                    res.modules,
                    res.lua_bytes,
                });
            } else |e| {
                failed = true;
                printBuildError(&b, "battle", e);
            }
        }
    }
    for (selected.items) |task| {
        b.err_msg = null;
        const res = b.buildTask(task) catch |e| {
            failed = true;
            printBuildError(&b, task.id, e);
            continue;
        };
        std.debug.print("[build_lua] {s} {s}: {d} modules, {d} bytes (stripped {d} debug)\n", .{
            if (check_only) "checked" else "built",
            task.id,
            res.modules,
            res.lua_bytes,
            res.stripped_debug,
        });
    }
    if (failed) std.process.exit(1);
}
