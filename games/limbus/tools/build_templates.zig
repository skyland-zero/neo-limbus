//! Offline template packer for Limbus Company (`NLTMPL01` v1).
//!
//! Usage:
//!   zig build build-templates
//!   automation-build-templates [--images DIR] [--out FILE] [--check]
//!
//! Walks `games/limbus/assets/images`, decodes PNGs via `automation_stb.dll`, crops
//! tight non-black regions on `*_assets.png` and `*_bbox.png`, converts cropped pixels
//! to 1-channel `GRAY8` via `automation_opencv_shim.dll` (`ocv_rgba_to_gray` so output
//! is bit-exact with runtime), and emits a single indexed binary pack (~7 MB).

const std = @import("std");
const automation = @import("neo_automation");
const limbus = @import("neo_limbus_game");
const template_pack = limbus.template_pack;

extern fn GetModuleHandleW(lpModuleName: [*:0]const u16) ?*anyopaque;
extern fn GetProcAddress(hModule: *anyopaque, lpProcName: [*:0]const u8) usize;

const FnRgbaToGray = *const fn ([*]const u8, c_int, c_int, [*]u8) callconv(.c) c_int;
const FnResizeGray = *const fn ([*]const u8, c_int, c_int, [*]u8, c_int, c_int) callconv(.c) c_int;

fn buildCoarseGray(
    alloc: std.mem.Allocator,
    resize_gray: FnResizeGray,
    gray: []const u8,
    gw: i32,
    gh: i32,
) !struct { cw: u16, ch: u16, bytes: []u8 } {
    if (gw < template_pack.min_coarse_src_dim or gh < template_pack.min_coarse_src_dim) {
        return .{ .cw = 0, .ch = 0, .bytes = &.{} };
    }
    const cw_i: i32 = @max(6, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(gw)) * 0.25))));
    const ch_i: i32 = @max(6, @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(gh)) * 0.25))));
    const buf = try alloc.alloc(u8, @as(usize, @intCast(cw_i)) * @as(usize, @intCast(ch_i)));
    errdefer alloc.free(buf);
    if (resize_gray(gray.ptr, gw, gh, buf.ptr, cw_i, ch_i) != 0) return error.OpenCvFailed;
    return .{ .cw = @intCast(cw_i), .ch = @intCast(ch_i), .bytes = buf };
}

const BuildStats = struct {
    n_assets: usize = 0,
    n_bbox: usize = 0,
    n_compact: usize = 0,
    src_png_bytes: u64 = 0,
};

fn collectPngs(
    alloc: std.mem.Allocator,
    io: std.Io,
    root_dir: []const u8,
    rel_prefix: []const u8,
    out_keys: *std.ArrayList([]u8),
) !void {
    const dir_path = if (rel_prefix.len == 0)
        try alloc.dupe(u8, root_dir)
    else
        try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root_dir, rel_prefix });
    defer alloc.free(dir_path);

    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
    defer dir.close(io);

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        const child_rel = if (rel_prefix.len == 0)
            try alloc.dupe(u8, entry.name)
        else
            try std.fmt.allocPrint(alloc, "{s}/{s}", .{ rel_prefix, entry.name });

        // Windows Dir.Entry.kind can be unreliable on some FS; probe as directory first.
        const child_full = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root_dir, child_rel });
        defer alloc.free(child_full);
        if (std.Io.Dir.cwd().openDir(io, child_full, .{ .iterate = true })) |*sub| {
            sub.close(io);
            defer alloc.free(child_rel);
            try collectPngs(alloc, io, root_dir, child_rel, out_keys);
            continue;
        } else |_| {}

        if (std.mem.endsWith(u8, entry.name, ".png")) {
            try out_keys.append(alloc, child_rel);
        } else {
            alloc.free(child_rel);
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.smp_allocator;
    const io = init.io;
    const t0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();

    const args = try init.minimal.args.toSlice(alloc);
    var images_dir: []const u8 = "games/limbus/assets/images";
    var out_path: []const u8 = "games/limbus/assets/limbus_templates.bin";
    var check_only = false;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--images") and i + 1 < args.len) {
            i += 1;
            images_dir = args[i];
        } else if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        } else if (std.mem.eql(u8, args[i], "--check")) {
            check_only = true;
        }
    }

    const stb = automation.stb.get(alloc) orelse {
        std.debug.print("[build-templates] ERROR: automation_stb.dll unavailable\n", .{});
        std.process.exit(1);
    };
    _ = automation.opencv_shim.load(io, alloc, null) catch {
        std.debug.print("[build-templates] ERROR: automation_opencv_shim.dll unavailable\n", .{});
        std.process.exit(1);
    };
    const shim_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, "automation_opencv_shim.dll");
    defer alloc.free(shim_w);
    const hm = GetModuleHandleW(shim_w.ptr) orelse return error.OpenCvUnavailable;
    const fn_addr = GetProcAddress(hm, "ocv_rgba_to_gray");
    const rsz_addr = GetProcAddress(hm, "ocv_resize_gray");
    if (fn_addr == 0 or rsz_addr == 0) return error.OpenCvExtrasMissing;
    const rgba_to_gray: FnRgbaToGray = @ptrFromInt(fn_addr);
    const resize_gray: FnResizeGray = @ptrFromInt(rsz_addr);

    var rel_keys: std.ArrayList([]u8) = .empty;
    defer {
        for (rel_keys.items) |k| alloc.free(k);
        rel_keys.deinit(alloc);
    }
    try collectPngs(alloc, io, images_dir, "", &rel_keys);
    if (rel_keys.items.len == 0) {
        std.debug.print("[build-templates] ERROR: no PNG files found under {s}\n", .{images_dir});
        std.process.exit(1);
    }

    var items: std.ArrayList(template_pack.PackItem) = .empty;
    defer {
        for (items.items) |it| {
            if (it.gray.len > 0) alloc.free(it.gray);
            if (it.coarse.len > 0) alloc.free(it.coarse);
        }
        items.deinit(alloc);
    }

    var bstats = BuildStats{};
    var crop_rgba_scratch: []u8 = &.{};
    defer if (crop_rgba_scratch.len > 0) alloc.free(crop_rgba_scratch);

    for (rel_keys.items) |rel| {
        const full = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ images_dir, rel });
        defer alloc.free(full);
        const png_bytes = try std.Io.Dir.cwd().readFileAlloc(io, full, alloc, .limited(64 << 20));
        defer alloc.free(png_bytes);
        bstats.src_png_bytes += png_bytes.len;

        var iw: c_int = 0;
        var ih: c_int = 0;
        var ic: c_int = 0;
        const ptr = stb.load_from_memory(png_bytes.ptr, @intCast(png_bytes.len), &iw, &ih, &ic, 4) orelse {
            std.debug.print("[build-templates] WARN: failed to decode {s}\n", .{rel});
            continue;
        };
        defer stb.image_free(ptr);
        if (iw <= 0 or ih <= 0 or iw > 65535 or ih > 65535) continue;

        const iwu: usize = @intCast(iw);
        const ihu: usize = @intCast(ih);
        const base = std.fs.path.basename(rel);
        const is_assets = std.mem.endsWith(u8, base, "assets.png");
        const is_bbox = std.mem.endsWith(u8, base, "_bbox.png");
        const ob = template_pack.computeRgbaNonBlackBbox(ptr, iwu, ihu);
        const has_sub = ob[2] > ob[0] and ob[3] > ob[1];
        const bbox_u16: [4]u16 = if (has_sub)
            .{ @intCast(ob[0]), @intCast(ob[1]), @intCast(ob[2]), @intCast(ob[3]) }
        else
            .{ 0, 0, @intCast(iw), @intCast(ih) };

        if (is_bbox) {
            bstats.n_bbox += 1;
            try items.append(alloc, .{
                .key = rel,
                .flags = template_pack.flag_bbox_only | (if (has_sub) template_pack.flag_has_bbox else 0),
                .orig_w = @intCast(iw),
                .orig_h = @intCast(ih),
                .bbox = bbox_u16,
                .gray_w = 0,
                .gray_h = 0,
                .gray = &.{},
            });
            continue;
        }

        if (is_assets) {
            bstats.n_assets += 1;
            if (has_sub and (ob[2] - ob[0] < iw or ob[3] - ob[1] < ih)) {
                const bw: usize = @intCast(ob[2] - ob[0]);
                const bh: usize = @intCast(ob[3] - ob[1]);
                const need_rgba = bw * bh * 4;
                if (crop_rgba_scratch.len < need_rgba) {
                    const nb = try alloc.alloc(u8, need_rgba);
                    if (crop_rgba_scratch.len > 0) alloc.free(crop_rgba_scratch);
                    crop_rgba_scratch = nb;
                }
                const ox1u: usize = @intCast(ob[0]);
                const oy1u: usize = @intCast(ob[1]);
                for (0..bh) |yy| {
                    const src_off = ((oy1u + yy) * iwu + ox1u) * 4;
                    const dst_off = yy * bw * 4;
                    @memcpy(crop_rgba_scratch[dst_off .. dst_off + bw * 4], ptr[src_off .. src_off + bw * 4]);
                }
                const gray = try alloc.alloc(u8, bw * bh);
                errdefer alloc.free(gray);
                if (rgba_to_gray(crop_rgba_scratch.ptr, @intCast(bw), @intCast(bh), gray.ptr) != 0) {
                    return error.OpenCvFailed;
                }
                const coarse = try buildCoarseGray(alloc, resize_gray, gray, @intCast(bw), @intCast(bh));
                errdefer if (coarse.bytes.len > 0) alloc.free(coarse.bytes);
                try items.append(alloc, .{
                    .key = rel,
                    .flags = template_pack.flag_has_bbox,
                    .orig_w = @intCast(iw),
                    .orig_h = @intCast(ih),
                    .bbox = bbox_u16,
                    .gray_w = @intCast(bw),
                    .gray_h = @intCast(bh),
                    .gray = gray,
                    .coarse_w = coarse.cw,
                    .coarse_h = coarse.ch,
                    .coarse = coarse.bytes,
                });
                continue;
            }
        } else {
            bstats.n_compact += 1;
        }

        const gray = try alloc.alloc(u8, iwu * ihu);
        errdefer alloc.free(gray);
        if (rgba_to_gray(ptr, iw, ih, gray.ptr) != 0) return error.OpenCvFailed;
        const coarse = try buildCoarseGray(alloc, resize_gray, gray, iw, ih);
        errdefer if (coarse.bytes.len > 0) alloc.free(coarse.bytes);
        try items.append(alloc, .{
            .key = rel,
            .flags = 0,
            .orig_w = @intCast(iw),
            .orig_h = @intCast(ih),
            .bbox = bbox_u16,
            .gray_w = @intCast(iw),
            .gray_h = @intCast(ih),
            .gray = gray,
            .coarse_w = coarse.cw,
            .coarse_h = coarse.ch,
            .coarse = coarse.bytes,
        });
    }

    const encoded = try template_pack.encodePack(alloc, items.items);
    defer alloc.free(encoded.bytes);

    if (check_only) {
        var loaded = template_pack.LoadedPack.openFile(alloc, io, out_path) catch |err| {
            std.debug.print("[build-templates] CHECK FAILED: cannot open {s}: {s}\n", .{ out_path, @errorName(err) });
            std.process.exit(1);
        };
        defer loaded.deinit(alloc);
        if (loaded.payload_hash != encoded.stats.payload_hash or loaded.entries.len != encoded.stats.entry_count) {
            std.debug.print("[build-templates] CHECK FAILED: {s} is stale (re-run `zig build build-templates`)\n", .{out_path});
            std.process.exit(1);
        }
        std.debug.print("[build-templates] CHECK OK: {s} ({d} entries, hash=0x{x:0>16})\n", .{
            out_path, loaded.entries.len, loaded.payload_hash,
        });
        return;
    }

    // Atomic write: <out_path>.tmp -> rename to <out_path>.
    const tmp_path = try std.fmt.allocPrint(alloc, "{s}.tmp", .{out_path});
    defer alloc.free(tmp_path);
    {
        const f = try std.Io.Dir.cwd().createFile(io, tmp_path, .{});
        defer f.close(io);
        try f.writeStreamingAll(io, encoded.bytes);
    }
    try std.Io.Dir.cwd().rename(tmp_path, .cwd(), out_path, io);

    // Self-verify written pack by reopening index & validating checksum.
    var verified = try template_pack.LoadedPack.openFile(alloc, io, out_path);
    defer verified.deinit(alloc);
    if (verified.entries.len != encoded.stats.entry_count or verified.payload_hash != encoded.stats.payload_hash) {
        return error.VerifyFailed;
    }

    const dt_ms = @as(f64, @floatFromInt(std.Io.Timestamp.now(io, .awake).toNanoseconds() - t0)) / 1_000_000.0;
    std.debug.print(
        "[build-templates] wrote {s}: {d} entries (_assets={d}, _bbox={d}, compact={d}, coarse={d}), index={d:.1} KB, gray={d:.2} MB, coarse={d:.1} KB, total={d:.2} MB (from {d:.2} MB PNG) in {d:.0} ms\n",
        .{
            out_path,
            encoded.stats.entry_count,
            bstats.n_assets,
            bstats.n_bbox,
            bstats.n_compact,
            encoded.stats.coarse_count,
            @as(f64, @floatFromInt(encoded.stats.index_bytes)) / 1024.0,
            @as(f64, @floatFromInt(encoded.stats.gray_bytes)) / (1024.0 * 1024.0),
            @as(f64, @floatFromInt(encoded.stats.coarse_bytes)) / 1024.0,
            @as(f64, @floatFromInt(encoded.stats.total_bytes)) / (1024.0 * 1024.0),
            @as(f64, @floatFromInt(bstats.src_png_bytes)) / (1024.0 * 1024.0),
            dt_ms,
        },
    );
}
