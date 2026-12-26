//! Native mirror-dungeon map node detector (AALC `identify_nodes`).
//!
//! Runs AALC's `assets/model/best.onnx` YOLO detector on a letterboxed 960x544
//! frame via the shared ONNX Runtime session environment used by OCR.

const std = @import("std");
const ort = @import("neo_automation").ort;
const c = @import("neo_automation").ort_c_api;

const model_h: usize = 544;
const model_w: usize = 960;
const class_names = [_][]const u8{
    "battle",
    "boss_battle",
    "event",
    "focused_encounter",
    "risky_encounter",
    "shop",
    "abnormality_focused_encounter",
};

pub const Box = struct {
    cx: f32,
    cy: f32,
    w: f32,
    h: f32,
    score: f32,
    class_id: usize,
};

pub const Node = struct {
    class_name: []const u8,
    cx: i32,
    cy: i32,
    score: f32,
};

pub const Detector = struct {
    allocator: std.mem.Allocator,
    own_env: ort.OrtEnv,
    sess: ?*c.OrtSession = null,
    opts: ?*c.OrtSessionOptions = null,
    run_options: ?*c.OrtRunOptions = null,
    in_name: ?[*:0]const u8 = null,
    out_name: ?[*:0]const u8 = null,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, ocr_dir: []const u8, model_path: []const u8) ?*Detector {
        const self = allocator.create(Detector) catch return null;
        const own_env = ort.OrtEnv.init(allocator, io, ocr_dir) catch {
            allocator.destroy(self);
            return null;
        };
        self.* = .{ .allocator = allocator, .own_env = own_env };
        const api = own_env.api;

        var opts: ?*c.OrtSessionOptions = null;
        if (api.CreateSessionOptions.?(&opts) != null) {
            allocator.destroy(self);
            return null;
        }
        self.opts = opts;
        _ = api.SetSessionGraphOptimizationLevel.?(opts.?, c.ORT_ENABLE_ALL);
        _ = api.SetIntraOpNumThreads.?(opts.?, 2);
        _ = api.SetInterOpNumThreads.?(opts.?, 1);
        if (api.AddSessionConfigEntry) |add_cfg| {
            _ = add_cfg(opts.?, "session.intra_op.allow_spinning", "0");
            _ = add_cfg(opts.?, "session.inter_op.allow_spinning", "0");
        }

        // Release unused ORT CPU BFC arena chunks after every YOLO Run (~80-120 MB peak).
        var run_opts: ?*c.OrtRunOptions = null;
        if (api.CreateRunOptions) |create_ro| {
            if (api.ReleaseRunOptions != null and create_ro(&run_opts) == null) {
                if (run_opts) |ro| {
                    if (api.AddRunConfigEntry) |add_rc| {
                        if (add_rc(ro, "memory.enable_memory_arena_shrinkage", "cpu:0")) |st| {
                            api.ReleaseStatus.?(st);
                            api.ReleaseRunOptions.?(ro);
                            run_opts = null;
                        }
                    } else {
                        api.ReleaseRunOptions.?(ro);
                        run_opts = null;
                    }
                }
            }
        }
        self.run_options = run_opts;

        const path16 = std.unicode.utf8ToUtf16LeAllocZ(allocator, model_path) catch {
            self.deinit();
            return null;
        };
        defer allocator.free(path16);
        var sess: ?*c.OrtSession = null;
        if (api.CreateSession.?(own_env.env, path16.ptr, opts, &sess) != null or sess == null) {
            self.deinit();
            return null;
        }
        self.sess = sess;

        var in_ptr: [*c]u8 = null;
        var out_ptr: [*c]u8 = null;
        if (api.SessionGetInputName.?(sess.?, 0, own_env.ort_alloc, &in_ptr) != null) {
            self.deinit();
            return null;
        }
        if (api.SessionGetOutputName.?(sess.?, 0, own_env.ort_alloc, &out_ptr) != null) {
            _ = api.AllocatorFree.?(own_env.ort_alloc, @constCast(@ptrCast(in_ptr)));
            self.deinit();
            return null;
        }
        self.in_name = @ptrCast(in_ptr);
        self.out_name = @ptrCast(out_ptr);
        return self;
    }

    pub fn deinit(self: *Detector) void {
        const api = self.own_env.api;
        if (self.sess) |s| api.ReleaseSession.?(s);
        if (self.run_options) |ro| {
            if (api.ReleaseRunOptions) |rel| rel(ro);
        }
        if (self.opts) |o| api.ReleaseSessionOptions.?(o);
        if (self.in_name) |p| _ = api.AllocatorFree.?(self.own_env.ort_alloc, @constCast(@ptrCast(p)));
        if (self.out_name) |p| _ = api.AllocatorFree.?(self.own_env.ort_alloc, @constCast(@ptrCast(p)));
        self.own_env.deinit();
        self.allocator.destroy(self);
    }

    fn checkStatus(self: *Detector, st: ?*c.OrtStatus) bool {
        if (st) |s| {
            self.own_env.api.ReleaseStatus.?(s);
            return false;
        }
        return true;
    }

    /// Runs YOLO on `rgba` (tightly packed RGBA, w*h*4). `out` receives detected nodes.
    pub fn detect(self: *Detector, rgba: []const u8, w: i32, h: i32, bus_x: i32, out: []Node) usize {
        return self.detectImpl(rgba, w, h, false, bus_x, out);
    }

    /// Runs YOLO directly on native packed BGRA (w*h*4) without whole-frame swizzling.
    pub fn detectBgra(self: *Detector, bgra: []const u8, w: i32, h: i32, bus_x: i32, out: []Node) usize {
        return self.detectImpl(bgra, w, h, true, bus_x, out);
    }

    fn detectImpl(self: *Detector, pixels: []const u8, w: i32, h: i32, is_bgra: bool, bus_x: i32, out: []Node) usize {
        const sess = self.sess orelse return 0;
        const inp = self.in_name orelse return 0;
        const outp = self.out_name orelse return 0;
        if (w <= 0 or h <= 0 or pixels.len < @as(usize, @intCast(w * h * 4))) return 0;

        const sw: f64 = @floatFromInt(w);
        const sh: f64 = @floatFromInt(h);
        const scale = @min(@as(f64, @floatFromInt(model_w)) / sw, @as(f64, @floatFromInt(model_h)) / sh);
        const rw: usize = @min(model_w, @as(usize, @intFromFloat(@round(sw * scale))));
        const rh: usize = @min(model_h, @as(usize, @intFromFloat(@round(sh * scale))));
        const pad_x_u: usize = (model_w - rw) / 2;
        const pad_y_u: usize = (model_h - rh) / 2;
        const pad_x: i32 = @intCast(pad_x_u);
        const pad_y: i32 = @intCast(pad_y_u);

        // Precompute bilinear X lookup offsets & weights matching cv2.resize(INTER_LINEAR).
        const plane = model_w * model_h;
        const pad_val: f32 = 114.0 / 255.0;
        const inv_255: f32 = 1.0 / 255.0;
        const max_x_i: i32 = w - 1;
        const max_y_i: i32 = h - 1;
        var x0_off: [model_w]usize = undefined;
        var x1_off: [model_w]usize = undefined;
        var x_wx: [model_w]f32 = undefined;
        for (0..rw) |xx| {
            const sxf = (@as(f64, @floatFromInt(xx)) + 0.5) / scale - 0.5;
            const x0f = @floor(sxf);
            const x0i: i32 = @intFromFloat(x0f);
            const cx0: usize = @intCast(std.math.clamp(x0i, 0, max_x_i));
            const cx1: usize = @intCast(std.math.clamp(x0i + 1, 0, max_x_i));
            x0_off[xx] = cx0 * 4;
            x1_off[xx] = cx1 * 4;
            x_wx[xx] = @floatCast(std.math.clamp(sxf - x0f, 0.0, 1.0));
        }
        const r_idx: usize = if (is_bgra) 2 else 0;
        const b_idx: usize = if (is_bgra) 0 else 2;
        const row_stride: usize = @as(usize, @intCast(w)) * 4;

        // Allocate 6.3 MB input tensor only for the duration of this rare map-scan inference.
        const tensor = self.allocator.alloc(f32, 3 * model_w * model_h) catch return 0;
        defer self.allocator.free(tensor);

        // Top & bottom letterbox strips
        inline for (0..3) |ch| {
            const base = ch * plane;
            if (pad_y_u > 0) @memset(tensor[base .. base + pad_y_u * model_w], pad_val);
            const bot_start = (pad_y_u + rh) * model_w;
            if (bot_start < plane) @memset(tensor[base + bot_start .. base + plane], pad_val);
        }
        // Active rows + left/right padding strips
        const right_start = pad_x_u + rw;
        const right_len = model_w - right_start;
        for (0..rh) |yy| {
            const my = pad_y_u + yy;
            const syf = (@as(f64, @floatFromInt(yy)) + 0.5) / scale - 0.5;
            const y0f = @floor(syf);
            const y0i: i32 = @intFromFloat(y0f);
            const cy0: usize = @intCast(std.math.clamp(y0i, 0, max_y_i));
            const cy1: usize = @intCast(std.math.clamp(y0i + 1, 0, max_y_i));
            const wy: f32 = @floatCast(std.math.clamp(syf - y0f, 0.0, 1.0));
            const inv_wy: f32 = 1.0 - wy;
            const row0 = pixels[cy0 * row_stride ..];
            const row1 = pixels[cy1 * row_stride ..];
            const dst_row = my * model_w;
            if (pad_x_u > 0) {
                inline for (0..3) |ch| {
                    @memset(tensor[ch * plane + dst_row .. ch * plane + dst_row + pad_x_u], pad_val);
                }
            }
            const active_dst = dst_row + pad_x_u;
            for (0..rw) |xx| {
                const o0 = x0_off[xx];
                const o1 = x1_off[xx];
                const wx = x_wx[xx];
                const inv_wx: f32 = 1.0 - wx;
                const d = active_dst + xx;

                const r00: f32 = @floatFromInt(row0[o0 + r_idx]);
                const r10: f32 = @floatFromInt(row0[o1 + r_idx]);
                const r01: f32 = @floatFromInt(row1[o0 + r_idx]);
                const r11: f32 = @floatFromInt(row1[o1 + r_idx]);
                tensor[d] = ((r00 * inv_wx + r10 * wx) * inv_wy + (r01 * inv_wx + r11 * wx) * wy) * inv_255;

                const g00: f32 = @floatFromInt(row0[o0 + 1]);
                const g10: f32 = @floatFromInt(row0[o1 + 1]);
                const g01: f32 = @floatFromInt(row1[o0 + 1]);
                const g11: f32 = @floatFromInt(row1[o1 + 1]);
                tensor[plane + d] = ((g00 * inv_wx + g10 * wx) * inv_wy + (g01 * inv_wx + g11 * wx) * wy) * inv_255;

                const b00: f32 = @floatFromInt(row0[o0 + b_idx]);
                const b10: f32 = @floatFromInt(row0[o1 + b_idx]);
                const b01: f32 = @floatFromInt(row1[o0 + b_idx]);
                const b11: f32 = @floatFromInt(row1[o1 + b_idx]);
                tensor[2 * plane + d] = ((b00 * inv_wx + b10 * wx) * inv_wy + (b01 * inv_wx + b11 * wx) * wy) * inv_255;
            }
            if (right_len > 0) {
                inline for (0..3) |ch| {
                    @memset(tensor[ch * plane + dst_row + right_start .. ch * plane + dst_row + model_w], pad_val);
                }
            }
        }

        const api = self.own_env.api;
        var input_val: ?*c.OrtValue = null;
        var shape = [4]i64{ 1, 3, @intCast(model_h), @intCast(model_w) };
        if (!self.checkStatus(api.CreateTensorWithDataAsOrtValue.?(
            self.own_env.meminfo,
            tensor.ptr,
            tensor.len * @sizeOf(f32),
            &shape,
            4,
            c.ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
            &input_val,
        ))) return 0;
        defer api.ReleaseValue.?(input_val);

        const in_names = [_][*c]const u8{@ptrCast(inp)};
        const out_names = [_][*c]const u8{@ptrCast(outp)};
        var out_val: ?*c.OrtValue = null;
        if (!self.checkStatus(api.Run.?(sess, self.run_options, &in_names, &input_val, 1, &out_names, 1, &out_val))) return 0;
        defer api.ReleaseValue.?(out_val);
        if (out_val == null) return 0;

        var type_info: ?*c.OrtTensorTypeAndShapeInfo = null;
        if (!self.checkStatus(api.GetTensorTypeAndShape.?(out_val, &type_info))) return 0;
        defer api.ReleaseTensorTypeAndShapeInfo.?(type_info);
        var dims: [4]i64 = .{ 0, 0, 0, 0 };
        _ = api.GetDimensions.?(type_info, &dims, 4);
        var ndims: usize = 0;
        _ = api.GetDimensionsCount.?(type_info, &ndims);
        if (ndims != 3) return 0;

        // Output shape [1, attrs, num_anchors] (YOLOv8 style).
        const attrs: usize = @intCast(dims[1]);
        const anchors: usize = @intCast(dims[2]);
        if (attrs < 11 or anchors == 0 or anchors > 100000) return 0;

        var raw_ptr: ?*anyopaque = null;
        if (!self.checkStatus(api.GetTensorMutableData.?(out_val, &raw_ptr))) return 0;
        const data: [*]const f32 = @ptrCast(@alignCast(raw_ptr orelse return 0));

        const conf_th: f32 = 0.4;
        const nms_th: f32 = 0.4;
        var boxes: [1024]Box = undefined;
        var nb: usize = 0;

        for (0..anchors) |i| {
            // Stride-major access data[attr * anchors + i]
            var best_c: usize = 0;
            var best_s: f32 = data[4 * anchors + i];
            for (1..7) |ci| {
                const s = data[(4 + ci) * anchors + i];
                if (s > best_s) {
                    best_s = s;
                    best_c = ci;
                }
            }
            if (best_s <= conf_th) continue; // NMSBoxes score_threshold filter is strict `>`
            if (nb >= boxes.len) break;
            boxes[nb] = .{
                .cx = data[i],
                .cy = data[anchors + i],
                .w = data[2 * anchors + i],
                .h = data[3 * anchors + i],
                .score = best_s,
                .class_id = best_c,
            };
            nb += 1;
        }

        // Soft-NMS-like NMSBoxes(eta=0.5, nms_threshold=0.4): overlapping boxes decay
        // their score by eta; boxes whose decayed score drops <= threshold are dropped.
        var order: [1024]usize = undefined;
        for (0..nb) |i| order[i] = i;
        // insertion sort by score descending
        for (1..nb) |i| {
            const key = order[i];
            var j: usize = i;
            while (j > 0 and boxes[order[j - 1]].score < boxes[key].score) : (j -= 1) {
                order[j] = order[j - 1];
            }
            order[j] = key;
        }
        var keep: [256]usize = undefined;
        var nkeep: usize = 0;
        var scores_live: [1024]f32 = undefined;
        for (0..nb) |i| scores_live[i] = boxes[i].score;
        for (0..nb) |oi| {
            const idx = order[oi];
            if (scores_live[idx] <= conf_th) continue;
            if (nkeep < keep.len) {
                keep[nkeep] = idx;
                nkeep += 1;
            }
            const a = boxes[idx];
            for (oi + 1..nb) |oj| {
                const other_idx = order[oj];
                if (scores_live[other_idx] <= 0.0) continue;
                const other = boxes[other_idx];
                const ix1 = @max(a.cx - a.w / 2, other.cx - other.w / 2);
                const iy1 = @max(a.cy - a.h / 2, other.cy - other.h / 2);
                const ix2 = @min(a.cx + a.w / 2, other.cx + other.w / 2);
                const iy2 = @min(a.cy + a.h / 2, other.cy + other.h / 2);
                const iw = @max(0.0, ix2 - ix1);
                const ih = @max(0.0, iy2 - iy1);
                const inter = iw * ih;
                const area_a = a.w * a.h;
                const area_b = other.w * other.h;
                const iou = inter / @max(1e-6, area_a + area_b - inter);
                if (iou > nms_th) {
                    scores_live[other_idx] *= 0.5;
                    if (scores_live[other_idx] <= conf_th) scores_live[other_idx] = 0.0;
                }
            }
        }

        // Translate AALC class indices: note AALC classes list order vs model class_id:
        // AALC `classes` list in identify_nodes:
        // ["battle","boss_battle","event","focused_encounter","risky_encounter","shop","abnormality_focused_encounter"]
        const s_px: f32 = @floatCast(sh / 1440.0);
        const min_cx = @as(f32, @floatFromInt(bus_x)) + (@as(f32, 520.0) * s_px) * 0.5;
        var count: usize = 0;
        for (0..nkeep) |i| {
            const b = boxes[keep[i]];
            const ox = (b.cx - @as(f32, @floatFromInt(pad_x))) / @as(f32, @floatCast(scale));
            const oy = (b.cy - @as(f32, @floatFromInt(pad_y))) / @as(f32, @floatCast(scale));
            const cx_i: i32 = @intFromFloat(ox);
            const cy_i: i32 = @intFromFloat(oy);
            if (@as(f32, @floatFromInt(cx_i)) >= min_cx and cy_i >= 0 and cy_i < h and count < out.len) {
                out[count] = .{
                    .class_name = class_names[b.class_id],
                    .cx = cx_i,
                    .cy = cy_i,
                    .score = b.score,
                };
                count += 1;
            }
        }
        return count;
    }

};
