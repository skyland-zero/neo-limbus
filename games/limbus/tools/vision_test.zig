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
    const alloc = std.heap.smp_allocator;
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);
    var game_dir: []const u8 = "games/limbus";
    var probe_shot: ?[]const u8 = null;
    var probe_target: ?[]const u8 = null;
    var probe_model: []const u8 = "clam";
    var probe_threshold: f64 = 0.8;
    var probe_multi = false;
    var probe_crop: ?[4]i32 = null;
    var probe_ocr: ?[]const u8 = null;
    var probe_ocr_rec = false;
    var probe_gift_ids: ?[]const u8 = null;
    var probe_gift_size: i32 = 88;
    var ai: usize = 1;
    while (ai < args.len) : (ai += 1) {
        const arg = args[ai];
        if (std.mem.eql(u8, arg, "--shot") and ai + 1 < args.len) {
            ai += 1;
            probe_shot = args[ai];
        } else if (std.mem.eql(u8, arg, "--target") and ai + 1 < args.len) {
            ai += 1;
            probe_target = args[ai];
        } else if (std.mem.eql(u8, arg, "--model") and ai + 1 < args.len) {
            ai += 1;
            probe_model = args[ai];
        } else if (std.mem.eql(u8, arg, "--threshold") and ai + 1 < args.len) {
            ai += 1;
            probe_threshold = std.fmt.parseFloat(f64, args[ai]) catch 0.8;
        } else if (std.mem.eql(u8, arg, "--multi")) {
            probe_multi = true;
        } else if (std.mem.eql(u8, arg, "--ocr") and ai + 1 < args.len) {
            ai += 1;
            probe_ocr = args[ai];
        } else if (std.mem.eql(u8, arg, "--ocr-rec")) {
            probe_ocr_rec = true;
        } else if (std.mem.eql(u8, arg, "--gift-ids") and ai + 1 < args.len) {
            ai += 1;
            probe_gift_ids = args[ai];
        } else if (std.mem.eql(u8, arg, "--gift-size") and ai + 1 < args.len) {
            ai += 1;
            probe_gift_size = std.fmt.parseInt(i32, args[ai], 10) catch 88;
        } else if (std.mem.eql(u8, arg, "--crop") and ai + 1 < args.len) {
            ai += 1;
            var it = std.mem.splitScalar(u8, args[ai], ',');
            var vals: [4]i32 = undefined;
            var n: usize = 0;
            while (it.next()) |part| {
                if (n >= 4) break;
                vals[n] = std.fmt.parseInt(i32, std.mem.trim(u8, part, " "), 10) catch 0;
                n += 1;
            }
            if (n == 4) probe_crop = vals;
        } else if (arg.len > 0 and arg[0] != '-') {
            game_dir = arg;
        }
    }
    game_dir = try std.Io.Dir.cwd().realPathFileAlloc(io, game_dir, alloc);

    const image_root = try std.fs.path.join(alloc, &.{ game_dir, "assets", "images" });
    const ocr_dir = try limbus.resolveOcrDir(alloc, io, game_dir);
    const eng = try limbus.engine.Engine.init(alloc, io, image_root, ocr_dir);
    defer eng.deinit();

    if (probe_shot) |shot| {
        if (!eng.loadFrameFile(shot)) return error.FrameLoadFailed;
        std.debug.print("probe frame={s} {d}x{d} theme={any} lang={any}\n", .{
            shot, eng.w, eng.h,
            if (eng.theme) |t| @tagName(t) else "null",
            if (eng.lang) |l| @tagName(l) else "null",
        });
        if (probe_gift_ids) |gids_raw| {
            var id_list: std.ArrayList([]const u8) = .empty;
            defer id_list.deinit(alloc);
            var it = std.mem.splitScalar(u8, gids_raw, ',');
            while (it.next()) |part| {
                const s = std.mem.trim(u8, part, " ");
                if (s.len > 0) try id_list.append(alloc, s);
            }
            var hits: [10]automation.gifts.MatchHit = undefined;
            const sizes = [_]i32{probe_gift_size};
            const n = eng.matchGift(alloc, .{
                .crop = probe_crop,
                .sizes = &sizes,
                .candidate_ids = if (id_list.items.len > 0) id_list.items else null,
                .min_score = 0.0,
                .top_k = 10,
            }, &hits);
            std.debug.print("gift hits={d} (size={d} crop={any}):\n", .{ n, probe_gift_size, probe_crop });
            for (hits[0..n]) |h1| {
                std.debug.print("  id={s} score={d:.4} pos=({d},{d}) tier={d}\n", .{ h1.id, h1.score, h1.x, h1.y, h1.tier });
            }
            return;
        }
        if (probe_ocr_rec) {
            const crop = probe_crop orelse [4]i32{ 0, 0, eng.w, eng.h };
            const r_raw = eng.recTextFullFrameGrayBinarize(crop, null, false, alloc);
            const r_bin = eng.recTextFullFrameGrayBinarize(crop, 120, false, alloc);
            const r_inv = eng.recTextFullFrameGrayBinarize(crop, 120, true, alloc);
            std.debug.print("rec raw='{s}' bin120='{s}' inv120='{s}'\n", .{
                r_raw orelse "", r_bin orelse "", r_inv orelse "",
            });
            return;
        }
        if (probe_ocr) |ocr_text| {
            const lines = eng.ocrLinesBorrowed(null);
            std.debug.print("ocr lines={d}\n", .{lines.len});
            for (lines) |ln| {
                std.debug.print("  [{s}] at ({d},{d}) {d}x{d}\n", .{ ln.text, ln.x, ln.y, ln.w, ln.h });
            }
            if (ocr_text.len > 0) {
                if (limbus.engine.Engine.findInOcrLines(lines, ocr_text)) |p| {
                    std.debug.print("ocr target '{s}' found at ({d},{d})\n", .{ ocr_text, p.x, p.y });
                } else {
                    std.debug.print("ocr target '{s}' not found\n", .{ocr_text});
                }
            }
            return;
        }
        const target = probe_target orelse return error.NoTarget;
        const opts = limbus.engine.Engine.SearchOpts{
            .threshold = probe_threshold,
            .model = probe_model,
            .my_crop = probe_crop,
        };
        const r = eng.findImage(target, opts, probe_multi, 10);
        if (probe_multi) {
            std.debug.print("multi found={} count={d} entries:", .{ r.found, r.count });
            for (0..r.count) |i| std.debug.print(" ({d},{d})", .{ r.positions[i].x, r.positions[i].y });
            std.debug.print("\n", .{});
        } else {
            std.debug.print("single found={} pos=({d},{d}) score={d:.3} theme={any} lang={any}\n", .{
                r.found, r.x, r.y, r.score,
                if (eng.theme) |t| @tagName(t) else "null",
                if (eng.lang) |l| @tagName(l) else "null",
            });
        }
        return;
    }
    if (args.len > 1 and args[1].len > 0 and args[1][0] != '-') game_dir = args[1];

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
    std.debug.print("usingTemplatePack={}\n", .{eng.usingTemplatePack()});
    const b = eng.templateBbox(target) orelse return error.NoBbox;
    std.debug.print("1440-base templateBbox({s}) = {any} ({d}x{d})\n", .{ target, b, b[2] - b[0], b[3] - b[1] });

    // Verify `*_bbox.png` masks return tight non-black sub-rects (not full 2560x1440 canvas).
    const bbox_probes = [_][]const u8{
        "enkephalin/enkephalin_now_bbox.png",
        "event/all_sinner_bbox.png",
        "mirror/shop/my_money_bbox.png",
    };
    for (bbox_probes) |bp| {
        const bb = eng.templateBbox(bp) orelse return error.BboxProbeMissing;
        const bw = bb[2] - bb[0];
        const bh = bb[3] - bb[1];
        std.debug.print("bbox probe {s} = {any} ({d}x{d})\n", .{ bp, bb, bw, bh });
        if (bw <= 0 or bh <= 0 or (bw >= 2560 and bh >= 1440)) return error.BboxProbeFullCanvas;
    }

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

    // Working frame buffer for stamping test fixtures (RGBA -> eng.setOfflineRgbaFrame).
    const work = try alloc.dupe(u8, frame);
    defer alloc.free(work);

    // Test 1: stamp at bbox origin + (15, 10) -> clam (bbox+30) should find it.
    const tx1 = b[0] + 15;
    const ty1 = b[1] + 10;
    drawCrop(work, w, h, rp, @intCast(iw), tcrop, tx1, ty1);
    if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;

    const t_first0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    const r_clam = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
    const t_first1 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    const r_clam_cached = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
    const t_first2 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    std.debug.print("clam find: found={} center=({},{}) expected~({},{}) score_state theme={} lang={} first_us={d} cached_us={d}\n", .{
        r_clam.found, r_clam.x, r_clam.y,
        tx1 + @divTrunc(ox2 - ox1, 2), ty1 + @divTrunc(oy2 - oy1, 2),
        eng.theme != null, eng.lang != null,
        @divTrunc(t_first1 - t_first0, 1000),
        @divTrunc(t_first2 - t_first1, 1000),
    });
    if (!r_clam.found or !r_clam_cached.found or r_clam.x != r_clam_cached.x or r_clam.y != r_clam_cached.y) return error.ClamNotFound;

    // Test 2: move stamp far away (+400, +300), reset model to clam -> clam window should NOT find it.
    @memcpy(work, frame);
    drawCrop(work, w, h, rp, @intCast(iw), tcrop, b[0] + 400, b[1] + 300);
    if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;
    const r_clam_far = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
    const t_agg0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    const r_aggr_far = eng.findImage(target, .{ .threshold = 0.8, .model = "aggressive" }, false, 10);
    const t_agg1 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    std.debug.print("far offset (+400,+300): clam found={} (expect false), aggressive found={} at ({},{}) (expect true) agg_ms={d:.2}\n", .{
        r_clam_far.found, r_aggr_far.found, r_aggr_far.x, r_aggr_far.y,
        @as(f64, @floatFromInt(t_agg1 - t_agg0)) / 1_000_000.0,
    });
    if (r_clam_far.found or !r_aggr_far.found) return error.ClamWindowCheckFailed;

    // Test 3: multi-target 3 stamps on noisy background.
    @memcpy(work, frame);
    drawCrop(work, w, h, rp, @intCast(iw), tcrop, 300, 200);
    drawCrop(work, w, h, rp, @intCast(iw), tcrop, 1200, 300);
    drawCrop(work, w, h, rp, @intCast(iw), tcrop, 1800, 900);
    if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;
    const t_m0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    const rm = eng.findImage(target, .{ .threshold = 0.8 }, true, 20);
    const t_m1 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    std.debug.print("multi findImage count={} (expect 3) multi_ms={d:.2}\n", .{
        rm.count, @as(f64, @floatFromInt(t_m1 - t_m0)) / 1_000_000.0,
    });
    if (rm.count != 3) return error.MultiCountMismatch;

    // Test 4: red-dot detector must detect RED dots (R=220,G=10,B=10) and reject BLUE dots (R=10,G=10,B=220).
    @memcpy(work, frame);
    for (400..430) |yy| {
        for (500..530) |xx| {
            const o = (yy * w + xx) * 4;
            work[o] = 220;
            work[o + 1] = 10;
            work[o + 2] = 10;
            work[o + 3] = 255;
        }
        for (700..730) |xx| {
            const o = (yy * w + xx) * 4;
            work[o] = 10;
            work[o + 1] = 10;
            work[o + 2] = 220;
            work[o + 3] = 255;
        }
    }
    if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;
    var dots: [16]limbus.engine.Pos = undefined;
    const ndots = eng.findRedDotRegions(.{ 450, 350, 800, 480 }, 300, 80, &dots);
    std.debug.print("red-dot count={} (expect 1) pos=({},{})\n", .{
        ndots,
        if (ndots > 0) dots[0].x else 0,
        if (ndots > 0) dots[0].y else 0,
    });
    if (ndots != 1 or @abs(dots[0].x - 515) > 5 or @abs(dots[0].y - 415) > 5) return error.RedDotMismatch;

    // Test 5: 1080p scaled matching (verifies .bin cropped GRAY8 scaling + bbox ROI scaling).
    {
        @memcpy(work, frame);
        drawCrop(work, w, h, rp, @intCast(iw), tcrop, tx1, ty1);
        const w1080: usize = 1920;
        const h1080: usize = 1080;
        const frame1080 = try alloc.alloc(u8, w1080 * h1080 * 4);
        defer alloc.free(frame1080);
        const cv_api = try automation.opencv_shim.load(io, alloc, null);
        const rsz = cv_api.resize orelse return error.ResizeMissing;
        if (rsz(work.ptr, @intCast(w), @intCast(h), @intCast(w1080), @intCast(h1080), frame1080.ptr) != 0) {
            return error.ResizeFailed;
        }
        if (!eng.setOfflineRgbaFrame(frame1080, @intCast(w1080), @intCast(h1080))) return error.FrameInjectFailed;
        const r1080 = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
        const exp_x = @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(tx1 + @divTrunc(ox2 - ox1, 2))) * 0.75)));
        const exp_y = @as(i32, @intFromFloat(@round(@as(f64, @floatFromInt(ty1 + @divTrunc(oy2 - oy1, 2))) * 0.75)));
        std.debug.print("1080p clam find: found={} score={d:.3} center=({},{}) expected~({},{})\n", .{
            r1080.found, r1080.score, r1080.x, r1080.y, exp_x, exp_y,
        });
        if (!r1080.found or @abs(r1080.x - exp_x) > 3 or @abs(r1080.y - exp_y) > 3) return error.Scale1080pMismatch;

        // Cold-load benchmark on a fresh Engine at 1080p across representative templates.
        const cold_targets = [_][]const u8{
            "home/back_assets.png",
            "home/confirm_assets.png",
            "home/enter_assets.png",
            "home/setting_assets.png",
            "battle/turn_assets.png",
            "battle/turn_ocr_assets.png",
            "battle/win_rate_assets.png",
            "battle/normal_to_battle_assets.png",
            "event/continue_assets.png",
            "event/skip_assets.png",
            "mirror/shop/shop_assets.png",
            "mirror/claim_reward/confirm_assets.png",
            "enkephalin/enkephalin_now_bbox.png",
            "event/all_sinner_bbox.png",
            "mirror/shop/my_money_bbox.png",
        };
        const t_c0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
        const cold_eng = try limbus.engine.Engine.init(alloc, io, image_root, ocr_dir);
        defer cold_eng.deinit();
        if (!cold_eng.setOfflineRgbaFrame(frame1080, @intCast(w1080), @intCast(h1080))) return error.FrameInjectFailed;
        var loaded_cnt: usize = 0;
        for (cold_targets) |ct| {
            if (std.mem.endsWith(u8, ct, "_bbox.png")) {
                if (cold_eng.templateBbox(ct) != null) loaded_cnt += 1;
            } else {
                _ = cold_eng.findImage(ct, .{ .threshold = 0.8, .model = "clam" }, false, 10);
                loaded_cnt += 1;
            }
        }
        const t_c1 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
        std.debug.print("cold-load bench ({s}, 1080p, {d} targets): {d:.2} ms\n", .{
            if (cold_eng.usingTemplatePack()) "bin-pack" else "raw-png",
            loaded_cnt,
            @as(f64, @floatFromInt(t_c1 - t_c0)) / 1_000_000.0,
        });

        // Restore 1440p frame for subsequent clam benchmark.
        if (!eng.setOfflineRgbaFrame(work, @intCast(w), @intCast(h))) return error.FrameInjectFailed;
    }

    // Test 6: 100x clam matching benchmark (fresh frame_seq each iter vs cached).
    const t_b0 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    for (0..100) |_| {
        eng.frame_seq += 1;
        _ = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
    }
    const t_b1 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    for (0..100) |_| {
        _ = eng.findImage(target, .{ .threshold = 0.8, .model = "clam" }, false, 10);
    }
    const t_b2 = std.Io.Timestamp.now(io, .awake).toNanoseconds();
    std.debug.print("bench 100x clam: uncached={d:.2}ms ({d:.3}ms/op), cached={d:.3}ms ({d:.1}ns/op)\n", .{
        @as(f64, @floatFromInt(t_b1 - t_b0)) / 1_000_000.0,
        @as(f64, @floatFromInt(t_b1 - t_b0)) / 100_000_000.0,
        @as(f64, @floatFromInt(t_b2 - t_b1)) / 1_000_000.0,
        @as(f64, @floatFromInt(t_b2 - t_b1)) / 100.0,
    });

    // Test 7: computeDetDimsWithMin (OCR det min/max side scaling & multiple of 32).
    {
        const small = automation.ort.computeDetDimsWithMin(24, 16, 1600.0, 96.0);
        if (@min(small.nw, small.nh) < 96 or (small.nw % 32 != 0) or (small.nh % 32 != 0)) {
            std.debug.print("computeDetDimsWithMin small failed: {any}\n", .{small});
            return error.DetDimsSmallMismatch;
        }
        const large = automation.ort.computeDetDimsWithMin(2560, 1440, 1600.0, 96.0);
        if (@max(large.nw, large.nh) > 1600 or (large.nw % 32 != 0) or (large.nh % 32 != 0)) {
            std.debug.print("computeDetDimsWithMin large failed: {any}\n", .{large});
            return error.DetDimsLargeMismatch;
        }
        std.debug.print("computeDetDimsWithMin ok: small={}x{} large={}x{}\n", .{ small.nw, small.nh, large.nw, large.nh });
    }

    // Test 8: applyBlackOutRed zeroes red inside bbox while preserving gray inside and red outside.
    {
        @memcpy(work, frame);
        // Red inside bbox [100,100,200,200] at (120,120)
        for (110..140) |yy| {
            for (110..140) |xx| {
                const o = (yy * w + xx) * 4;
                work[o] = 240;
                work[o + 1] = 10;
                work[o + 2] = 10;
                work[o + 3] = 255;
            }
        }
        // Neutral gray inside bbox at (170,170)
        for (160..180) |yy| {
            for (160..180) |xx| {
                const o = (yy * w + xx) * 4;
                work[o] = 180;
                work[o + 1] = 180;
                work[o + 2] = 180;
                work[o + 3] = 255;
            }
        }
        // Red outside bbox at (320,320)
        for (310..330) |yy| {
            for (310..330) |xx| {
                const o = (yy * w + xx) * 4;
                work[o] = 240;
                work[o + 1] = 10;
                work[o + 2] = 10;
                work[o + 3] = 255;
            }
        }
        if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;
        eng.applyBlackOutRed(.{ 100, 100, 200, 200 });
        const red_in = eng.gray[120 * w + 120];
        const gray_in = eng.gray[170 * w + 170];
        const red_out = eng.gray[320 * w + 320];
        std.debug.print("applyBlackOutRed: red_in={d} gray_in={d} red_out={d}\n", .{ red_in, gray_in, red_out });
        if (red_in != 0 or gray_in == 0 or red_out == 0) return error.BlackOutRedMismatch;
    }

    // Test 9: match_cache threshold safety (high-threshold miss must not poison lower threshold on same frame_seq).
    {
        @memcpy(work, frame);
        drawCrop(work, w, h, rp, @intCast(iw), tcrop, b[0] + 400, b[1] + 300);
        if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;
        const r_hi = eng.findImage(target, .{ .threshold = 0.99999, .model = "aggressive" }, false, 10);
        const r_lo = eng.findImage(target, .{ .threshold = 0.8, .model = "aggressive" }, false, 10);
        std.debug.print("match_cache threshold safety: hi_found={} lo_found={} lo_score={d:.3}\n", .{ r_hi.found, r_lo.found, r_lo.score });
        if (!r_lo.found) return error.MatchCacheThresholdPoisoned;
    }

    // Test 10: findColorRegions OOB clamp + area.
    {
        @memcpy(work, frame);
        for (400..430) |yy| {
            for (500..530) |xx| {
                const o = (yy * w + xx) * 4;
                work[o] = 220;
                work[o + 1] = 10;
                work[o + 2] = 10;
                work[o + 3] = 255;
            }
        }
        if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;
        var regions: [16]limbus.engine.ColorRegion = undefined;
        const nreg = eng.findColorRegions(.{ -100, -100, 900, 500 }, 110, 100, 30, 30, 300, 80, 3, 2, &regions) orelse return error.ColorRegionsNull;
        std.debug.print("findColorRegions OOB clamp: count={d} pos=({d},{d}) area={d:.1}\n", .{
            nreg,
            if (nreg > 0) regions[0].x else 0,
            if (nreg > 0) regions[0].y else 0,
            if (nreg > 0) regions[0].area else 0,
        });
        if (nreg < 1 or @abs(regions[0].x - 515) > 5 or @abs(regions[0].y - 415) > 5 or regions[0].area < 300) {
            return error.ColorRegionsMismatch;
        }
    }

    // Test 11: findSkill3Centers with synthetic BGR wrath block blended with background median.
    // `findSkill3Centers` blends `0.45 * median_bgr + 0.55 * known_bgr` (AALC `utils/utils:find_skill3`).
    // Background noise has median RGBA ~(38, 40, 44), so blended wrath (0,0,254) is BGR ~(20, 18, 157) => RGBA ~(157, 18, 20).
    {
        @memcpy(work, frame);
        for (500..560) |yy| {
            for (200..240) |xx| {
                const o = (yy * w + xx) * 4;
                work[o] = 157;
                work[o + 1] = 18;
                work[o + 2] = 20;
                work[o + 3] = 255;
            }
        }
        if (!eng.setOfflineRgbaFrame(work, w, h)) return error.FrameInjectFailed;
        var centers: [16]i32 = undefined;
        const nc = eng.findSkill3Centers(.{ 100, 500, 800, 620 }, 0, 0, 254, 40, 10, &centers);
        std.debug.print("findSkill3Centers: count={d} x={d} (expect ~120)\n", .{ nc, if (nc > 0) centers[0] else -1 });
        if (nc != 1 or @abs(centers[0] - 120) > 10) return error.Skill3CenterMismatch;
    }

    // Test 12: enemy_skill_detector init + detect on synthetic 2560x1440 frame.
    {
        const cv_raw = eng.getCv();
        const cv_fns = limbus.enemy_skill_detector.CvFns{
            .cc_match_gray = cv_raw.cc_match_gray,
            .cc_all_gray = cv_raw.cc_all_gray,
            .rgba_to_gray = cv_raw.rgba_to_gray,
            .resize_gray = cv_raw.resize_gray,
        };
        const det = limbus.enemy_skill_detector.Detector.init(alloc, io, eng.stb, cv_fns, image_root) orelse return error.EnemyDetInitFailed;
        defer det.deinit();
        var targets: [8]limbus.enemy_skill_detector.Target = undefined;
        const nt = det.detect(eng.gray, eng.w, eng.h, &targets);
        std.debug.print("enemy_skill_detector ok: targets={d}\n", .{nt});
    }

    // Test OCR initialization + idle memory trim verification.
    const o = eng.ensureOcrPub();
    std.debug.print("OCR OrtOcr available: {}\n", .{o != null});

    eng.trimIdle();
    if (eng.bgra.len != 0 or eng.gray.len != 0 or eng.quarter_gray.len != 0 or eng.ocr != null) {
        return error.TrimIdleIncomplete;
    }
    if (eng.usingTemplatePack() and eng.templates.count() != 0) {
        return error.TrimIdleTemplatesNotCleared;
    }
    std.debug.print("trimIdle verified: bgra=0 gray=0 quarter=0 ocr=null templates={d}\n", .{eng.templates.count()});

    std.debug.print("VISION_TEST_OK\n", .{});
}
