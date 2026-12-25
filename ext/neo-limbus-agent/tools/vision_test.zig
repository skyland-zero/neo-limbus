//! Offline vision validation for the AALC engine (no Limbus process needed).

const std = @import("std");
const limbus = @import("neo_limbus_game");
const automation = @import("neo_automation");

fn drawCrop(dst: []u8, dw: usize, dh: usize, src: []const u8, sw: usize, crop: [4]i32, x0: i32, y0: i32) void {
    const cw: i32 = crop[2] - crop[0];
    const chh: i32 = crop[3] - crop[1];
    for (0..@intCast(chh)) |yy| {
        const dy = y0 + @as(i32, @intCast(yy));
        if (dy < 0 or dy >= @as(i32, @intCast(dh))) continue;
        for (0..@intCast(cw)) |xx| {
            const dx = x0 + @as(i32, @intCast(xx));
            if (dx < 0 or dx >= @as(i32, @intCast(dw))) continue;
            const si = ((@as(usize, @intCast(crop[1])) + yy) * sw + (@as(usize, @intCast(crop[0])) + xx)) * 4;
            const di = (@as(usize, @intCast(dy)) * dw + @as(usize, @intCast(dx))) * 4;
            dst[di] = src[si];
            dst[di + 1] = src[si + 1];
            dst[di + 2] = src[si + 2];
            dst[di + 3] = 255;
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const alloc = std.heap.page_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);
    var game_dir: []const u8 = "games/limbus";
    if (args.len > 1) game_dir = args[1];
    game_dir = try std.Io.Dir.cwd().realPathFileAlloc(io, game_dir, alloc);

    const image_root = try std.fs.path.join(alloc, &.{ game_dir, "assets", "images" });
    const ocr_dir = try std.fs.path.join(alloc, &.{ game_dir, "assets", "ocr" });
    const eng = try limbus.aalc.Engine.init(alloc, io, image_root, ocr_dir);
    defer eng.deinit();

    const w: usize = 2560;
    const h: usize = 1440;
    const frame = try alloc.alloc(u8, w * h * 4);
    defer alloc.free(frame);
    // Fill with non-uniform noise (needed for TM_CCOEFF_NORMED; uniform canvas has zero variance).
    var rng: u32 = 12345;
    for (0..w * h) |i| {
        rng = rng *% 1664525 +% 1013904223;
        const n: u8 = @truncate(rng >> 24);
        frame[i * 4] = @intCast((@as(u32, n) % 40) + 18);
        frame[i * 4 + 1] = @intCast((@as(u32, n) % 40) + 20);
        frame[i * 4 + 2] = @intCast((@as(u32, n) % 40) + 24);
        frame[i * 4 + 3] = 255;
    }

    const target = "home/back_assets.png";
    const b = eng.templateBbox(target) orelse return error.NoBbox;
    std.debug.print("1440-base templateBbox({s}) = {any} ({d}x{d})\n", .{ target, b, b[2] - b[0], b[3] - b[1] });

    // Load raw template from the first existing path and crop its RGB bbox.
    const rels = [_][]const u8{
        "dark/zh_cn/", "dark/en/", "dark/share/",
    };
    var raw_ptr: ?[*]u8 = null;
    var iw: c_int = 0;
    var ih: c_int = 0;
    for (rels) |prefix| {
        const p = try std.fmt.allocPrint(alloc, "{s}/{s}{s}", .{ image_root, prefix, target });
        defer alloc.free(p);
        const f = std.Io.Dir.cwd().openFile(io, p, .{}) catch continue;
        defer f.close(io);
        const st = try f.stat(io);
        const bytes = try alloc.alloc(u8, @intCast(st.size));
        defer alloc.free(bytes);
        _ = try f.readPositionalAll(io, bytes, 0);
        const stb = automation.stb.get(alloc).?;
        var ic: c_int = 0;
        raw_ptr = stb.load_from_memory(bytes.ptr, @intCast(bytes.len), &iw, &ih, &ic, 4);
        break;
    }
    const rp_raw = raw_ptr orelse return error.LoadFailed;
    defer automation.stb.get(alloc).?.image_free(rp_raw);
    const rp = rp_raw[0..@as(usize, @intCast(iw * ih * 4))];

    // Compute exact non-zero RGB bbox on raw template (matches AALC get_bbox).
    var ox1: i32 = iw;
    var oy1: i32 = ih;
    var ox2: i32 = 0;
    var oy2: i32 = 0;
    for (0..@intCast(ih)) |yy| {
        for (0..@intCast(iw)) |xx| {
            const pidx = (yy * @as(usize, @intCast(iw)) + xx) * 4;
            if (rp[pidx] > 0 or rp[pidx + 1] > 0 or rp[pidx + 2] > 0) {
                ox1 = @min(ox1, @as(i32, @intCast(xx)));
                oy1 = @min(oy1, @as(i32, @intCast(yy)));
                ox2 = @max(ox2, @as(i32, @intCast(xx)) + 1);
                oy2 = @max(oy2, @as(i32, @intCast(yy)) + 1);
            }
        }
    }
    const tcrop: [4]i32 = .{ ox1, oy1, ox2, oy2 };
    std.debug.print("raw RGB bbox={any} ({d}x{d})\n", .{ tcrop, ox2 - ox1, oy2 - oy1 });

    // Inject initial empty frame into engine first (needed before stamping test placements).
    eng.rgba = try alloc.dupe(u8, frame);
    eng.gray = try alloc.alloc(u8, w * h);
    eng.w = w;
    eng.h = h;
    eng.offline_frame = true;
    eng.has_frame = true;

    // Test 1: stamp at bbox origin + (15, 10) -> clam (bbox+30) should find it.
    const tx1 = b[0] + 15;
    const ty1 = b[1] + 10;
    drawCrop(eng.rgba, w, h, rp, @intCast(iw), tcrop, tx1, ty1);
    const r_clam = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
    std.debug.print("clam find: found={} center=({},{}) expected~({},{}) score_state theme={} lang={}\n", .{
        r_clam.found, r_clam.x, r_clam.y,
        tx1 + @divTrunc(ox2 - ox1, 2), ty1 + @divTrunc(oy2 - oy1, 2),
        eng.theme != null, eng.lang != null,
    });
    if (!r_clam.found) return error.ClamNotFound;

    // Test 2: move stamp far away (+400, +300), reset model to clam -> clam window should NOT find it.
    @memcpy(eng.rgba, frame);
    drawCrop(eng.rgba, w, h, rp, @intCast(iw), tcrop, b[0] + 400, b[1] + 300);
    const r_clam_far = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
    const r_aggr_far = eng.findImage(target, .{ .threshold = 0.8, .model = "aggressive" }, false, 10);
    std.debug.print("far offset (+400,+300): clam found={} (expect false), aggressive found={} at ({},{}) (expect true)\n", .{
        r_clam_far.found, r_aggr_far.found, r_aggr_far.x, r_aggr_far.y,
    });
    if (r_clam_far.found or !r_aggr_far.found) return error.ClamWindowCheckFailed;

    // Test 3: multi-target 3 stamps on noisy background.
    @memcpy(eng.rgba, frame);
    drawCrop(eng.rgba, w, h, rp, @intCast(iw), tcrop, 300, 200);
    drawCrop(eng.rgba, w, h, rp, @intCast(iw), tcrop, 1200, 300);
    drawCrop(eng.rgba, w, h, rp, @intCast(iw), tcrop, 1800, 900);
    const rm = eng.findImage(target, .{ .threshold = 0.8 }, true, 20);
    std.debug.print("multi findImage count={} (expect 3)\n", .{rm.count});
    if (rm.count != 3) return error.MultiCountMismatch;

    // Test OCR initialization.
    const o = eng.ensureOcrPub();
    std.debug.print("OCR OrtOcr available: {}\n", .{o != null});

    std.debug.print("VISION_TEST_OK\n", .{});
}
