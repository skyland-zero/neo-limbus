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
    ort_ocr: *ort.OrtOcr,
    sess: ?*c.OrtSession = null,
    opts: ?*c.OrtSessionOptions = null,
    in_name: ?[*:0]const u8 = null,
    out_name: ?[*:0]const u8 = null,
    tensor: []f32 = &.{},

    pub fn init(allocator: std.mem.Allocator, ocr: *ort.OrtOcr, model_path: []const u8) ?*Detector {
        const self = allocator.create(Detector) catch return null;
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .ort_ocr = ocr };
        const api = ocr.api;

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
        }

        const path16 = std.unicode.utf8ToUtf16LeAllocZ(allocator, model_path) catch return null;
        defer allocator.free(path16);
        var sess: ?*c.OrtSession = null;
        if (api.CreateSession.?(ocr.env, path16.ptr, opts, &sess) != null or sess == null) {
            api.ReleaseSessionOptions.?(opts);
            allocator.destroy(self);
            return null;
        }
        self.sess = sess;

        var in_ptr: [*c]u8 = null;
        var out_ptr: [*c]u8 = null;
        if (api.SessionGetInputName.?(sess.?, 0, ocr.ort_alloc, &in_ptr) != null) return null;
        if (api.SessionGetOutputName.?(sess.?, 0, ocr.ort_alloc, &out_ptr) != null) return null;
        self.in_name = @ptrCast(in_ptr);
        self.out_name = @ptrCast(out_ptr);
        self.tensor = allocator.alloc(f32, 3 * model_w * model_h) catch return null;
        return self;
    }

    pub fn deinit(self: *Detector) void {
        const api = self.ort_ocr.api;
        if (self.sess) |s| api.ReleaseSession.?(s);
        if (self.opts) |o| api.ReleaseSessionOptions.?(o);
        if (self.in_name) |p| _ = api.AllocatorFree.?(self.ort_ocr.ort_alloc, @constCast(@ptrCast(p)));
        if (self.out_name) |p| _ = api.AllocatorFree.?(self.ort_ocr.ort_alloc, @constCast(@ptrCast(p)));
        if (self.tensor.len > 0) self.allocator.free(self.tensor);
        self.allocator.destroy(self);
    }

    fn checkStatus(self: *Detector, st: ?*c.OrtStatus) bool {
        if (st) |s| {
            self.ort_ocr.api.ReleaseStatus.?(s);
            return false;
        }
        return true;
    }

    /// Runs YOLO on `rgba` (tightly packed RGBA, w*h*4). `out` receives detected nodes.
    pub fn detect(self: *Detector, rgba: []const u8, w: i32, h: i32, bus_x: i32, out: []Node) usize {
        const sess = self.sess orelse return 0;
        const inp = self.in_name orelse return 0;
        const outp = self.out_name orelse return 0;
        if (w <= 0 or h <= 0 or rgba.len < @as(usize, @intCast(w * h * 4))) return 0;

        const sw: f64 = @floatFromInt(w);
        const sh: f64 = @floatFromInt(h);
        const scale = @min(@as(f64, @floatFromInt(model_w)) / sw, @as(f64, @floatFromInt(model_h)) / sh);
        const rw: usize = @intFromFloat(@round(sw * scale));
        const rh: usize = @intFromFloat(@round(sh * scale));
        const pad_x: i32 = @intCast((model_w - rw) / 2);
        const pad_y: i32 = @intCast((model_h - rh) / 2);

        // Nearest-neighbour resize + letterbox (cv2.resize INTER_LINEAR vs nearest has
        // negligible effect on YOLO bounding box centers).
        const plane = model_w * model_h;
        for (0..plane) |i| {
            self.tensor[i] = 114.0 / 255.0;
            self.tensor[plane + i] = 114.0 / 255.0;
            self.tensor[2 * plane + i] = 114.0 / 255.0;
        }
        for (0..rh) |yy| {
            const my = yy + @as(usize, @intCast(pad_y));
            if (my >= model_h) break;
            const sy: usize = @intFromFloat(@floor((@as(f64, @floatFromInt(yy)) + 0.5) / scale - 0.5));
            const sy_clamped = @min(sy, @as(usize, @intCast(h - 1)));
            for (0..rw) |xx| {
                const mx = xx + @as(usize, @intCast(pad_x));
                if (mx >= model_w) break;
                const sx: usize = @intFromFloat(@floor((@as(f64, @floatFromInt(xx)) + 0.5) / scale - 0.5));
                const sx_clamped = @min(sx, @as(usize, @intCast(w - 1)));
                const src = (sy_clamped * @as(usize, @intCast(w)) + sx_clamped) * 4;
                const dst = my * model_w + mx;
                self.tensor[dst] = @as(f32, @floatFromInt(rgba[src])) / 255.0;
                self.tensor[plane + dst] = @as(f32, @floatFromInt(rgba[src + 1])) / 255.0;
                self.tensor[2 * plane + dst] = @as(f32, @floatFromInt(rgba[src + 2])) / 255.0;
            }
        }

        const api = self.ort_ocr.api;
        var input_val: ?*c.OrtValue = null;
        var shape = [4]i64{ 1, 3, @intCast(model_h), @intCast(model_w) };
        if (!self.checkStatus(api.CreateTensorWithDataAsOrtValue.?(
            self.ort_ocr.meminfo,
            self.tensor.ptr,
            self.tensor.len * @sizeOf(f32),
            &shape,
            4,
            c.ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
            &input_val,
        ))) return 0;
        defer api.ReleaseValue.?(input_val);

        const in_names = [_][*c]const u8{@ptrCast(inp)};
        const out_names = [_][*c]const u8{@ptrCast(outp)};
        var out_val: ?*c.OrtValue = null;
        if (!self.checkStatus(api.Run.?(sess, null, &in_names, &input_val, 1, &out_names, 1, &out_val))) return 0;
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
            if (best_s < conf_th) continue;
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

        // Greedy NMS sorted by score desc.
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
        for (0..nb) |oi| {
            const idx = order[oi];
            var suppressed = false;
            for (0..nkeep) |ki| {
                const other = boxes[keep[ki]];
                if (other.class_id != boxes[idx].class_id) continue;
                const a = boxes[idx];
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
                    suppressed = true;
                    break;
                }
            }
            if (!suppressed and nkeep < keep.len) {
                keep[nkeep] = idx;
                nkeep += 1;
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
            if (ox >= min_cx and cy_i >= 0 and cy_i < h and count < out.len) {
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
