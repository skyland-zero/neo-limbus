-- limbus_auto/api.lua: idiomatic Lua `Auto` API surface over the Zig RPC bridge.

local rpc = require("shared.runtime.limbus_auto.rpc")
local state = require("shared.runtime.limbus_auto.state")
local path_manager = require("shared.runtime.limbus_auto.path_manager")
local image = require("shared.runtime.limbus_auto.image")
local util = require("shared.runtime.limbus_util")

local call = rpc.call
local now_s = rpc.now_s
local now_ms = rpc.now_ms
local cfg_get = rpc.cfg_get
local cfg_obj = rpc.cfg_obj
local raw_rpc = rpc.raw_rpc
local to_point_array = image.to_point_array
local to_crop_array = image.to_crop_array
local is_string_array = image.is_string_array
local is_dict_like = image.is_dict_like
local format_text_result = image.format_text_result

local M = {}
local Auto = {}
M.Auto = Auto

-- Image handle ----------------------------------------------------------------

local img_mt = {}
img_mt.__index = function(self, k)
    if k == "height" then
        local c = rawget(self, "crop")
        if type(c) == "table" then return c[4] - c[2] end
        return Auto.height()
    elseif k == "width" then
        local c = rawget(self, "crop")
        if type(c) == "table" then return c[3] - c[1] end
        return Auto.width()
    elseif k == "mode" then
        return self.gray == false and "RGB" or "L"
    elseif k == "size" then
        local c = rawget(self, "crop")
        if type(c) == "table" then return { c[3] - c[1], c[4] - c[2] } end
        return { Auto.width(), Auto.height() }
    end
    return img_mt[k]
end

img_mt.crop = function(self, box)
    local b = to_crop_array(box)
    if not b then return setmetatable({ __img = true, gray = self.gray }, img_mt) end
    local base = rawget(self, "crop")
    if type(base) == "table" then
        b = { base[1] + b[1], base[2] + b[2], base[1] + b[3], base[2] + b[4] }
    end
    return setmetatable({ __img = true, crop = b, gray = self.gray }, img_mt)
end

img_mt.convert = function(self, mode)
    return setmetatable({ __img = true, crop = rawget(self, "crop"), gray = (mode == "L") }, img_mt)
end

img_mt.copy = function(self)
    return setmetatable({ __img = true, crop = rawget(self, "crop"), gray = self.gray }, img_mt)
end

img_mt.resize = function(self, size)
    local tw = nil
    if type(size) == "table" then
        tw = size[1] or size.width
    elseif type(size) == "number" then
        tw = size
    end
    local self_w = rawget(self, "width")
    if not self_w then
        local c = rawget(self, "crop")
        self_w = type(c) == "table" and (c[3] - c[1]) or Auto.width()
    end
    local factor = 1
    if tw and self_w and self_w > 0 then factor = tw / self_w end
    return setmetatable({
        __img = true,
        crop = rawget(self, "crop"),
        gray = self.gray,
        scale = factor,
        threshold = self.threshold,
        invert = self.invert,
        det_rec = self.det_rec,
    }, img_mt)
end

local function make_img(crop, gray)
    return setmetatable({ __img = true, crop = crop, gray = gray }, img_mt)
end
M.make_img = make_img

-- Helpers ---------------------------------------------------------------------

local function is_true(v)
    return v == true or v == 1
end

local function cfg_bool(v)
    if v == true or v == 1 then return true end
    if type(v) == "string" then
        local l = string.lower(v)
        return l == "true" or l == "1"
    end
    return false
end

local function sync_client_size(w, h)
    if w and w > 0 and h and h > 0 then
        state.w = w
        state.h = h
        if type(cfg_obj) == "table" then
            rawset(cfg_obj, "set_win_size", h)
        end
        local gc = rawget(_G, "cfg")
        if type(gc) == "table" then
            rawset(gc, "set_win_size", h)
        end
    end
end

local function refresh_client_size()
    if state.w > 0 and state.h > 0 then return state.w, state.h end
    local v = call("width")
    if v and v.w and v.w > 0 and v.h and v.h > 0 then
        sync_client_size(v.w, v.h)
        return state.w, state.h
    end
    local dh = cfg_get("set_win_size", 1080)
    return math.floor(dh * 16 / 9), dh
end

local function raw_template_bbox(path)
    local cached = state.bbox_cache[path]
    if cached ~= nil then
        if cached == false then return nil end
        return { cached[1], cached[2], cached[3], cached[4] }
    end
    local v = call("get_bbox", { path = path })
    if v and v.found and type(v.bbox) == "table" then
        local b = { v.bbox[1], v.bbox[2], v.bbox[3], v.bbox[4] }
        state.bbox_cache[path] = b
        return { b[1], b[2], b[3], b[4] }
    end
    state.bbox_cache[path] = false
    return nil
end

local function is_pair_array(t)
    return type(t) == "table"
        and #t > 0
        and type(t[1]) == "table"
        and type(t[1][1]) == "string"
        and t[1][2] ~= nil
end

-- Accepts { entries = { {k, v}, ... } }, { {k, v}, ... }, or a plain map table.
local function to_ordered_pairs(t)
    if type(t) ~= "table" or is_string_array(t) then return nil end
    if type(t.entries) == "table" and type(t.weights) == "table" and not is_pair_array(t.entries) then
        return nil
    end
    if type(t.entries) == "table" and is_pair_array(t.entries) then
        local out = {}
        for i = 1, #t.entries do
            local entry = t.entries[i]
            out[i] = { tostring(entry[1]), entry[2] }
        end
        return out
    end
    if is_pair_array(t) then
        local out = {}
        for i = 1, #t do
            out[i] = { tostring(t[i][1]), t[i][2] }
        end
        return out
    end
    if next(t) == nil then return nil end
    local out = {}
    for k, v in pairs(t) do
        out[#out + 1] = { tostring(k), v }
    end
    return #out > 0 and out or nil
end

local function text_target_for_format(t)
    if type(t) == "table" and type(t.weights) == "table" then
        return t.weights
    end
    if is_pair_array(t) then
        local m = {}
        for i = 1, #t do m[t[i][1]] = t[i][2] end
        return m
    end
    return t
end

local function ensure_pos(coords, fallback_x, fallback_y)
    local p = to_point_array(coords)
    if p then return p[1], p[2] end
    if type(coords) == "table" and coords.position then return ensure_pos(coords.position) end
    return tonumber(coords) or fallback_x or 1, fallback_y or 1
end

local function image_marker_copy(img, extra)
    local out = { __img = true }
    if type(img) == "table" then
        local c = rawget(img, "crop")
        if type(c) == "table" then out.crop = c end
        out.gray = img.gray
        out.scale = img.scale
        out.invert = img.invert
    end
    if extra then
        for k, v in pairs(extra) do out[k] = v end
    end
    return out
end

-- Clocks, window & environment ------------------------------------------------

function Auto.now_s() return now_s() end
function Auto.now_ms() return now_ms() end
function Auto.wall_s() return rpc.wall_s() end
function Auto.sleep(s) rpc.sleep(s) end

function Auto.get_restore_time()
    local v = call("restore_time")
    if v and tonumber(v.t) then return tonumber(v.t) end
    return 0
end

function Auto.local_timestamp()
    local v = call("local_timestamp")
    if v and type(v.text) == "string" then return v.text end
    return nil
end

function Auto.has_screenshot()
    return state.has_screenshot == true
end

function Auto.get_hwnd()
    local v = call("get_hwnd")
    if v and v.hwnd then return v.hwnd end
    return 0
end

function Auto.init_handle()
    local v = call("init_handle")
    if v and v.hwnd then return v.hwnd end
    return 0
end

function Auto.set_win(opts)
    local req = opts or {}
    local function pick_bool(key, def)
        if req[key] ~= nil then return req[key] == true end
        return cfg_bool(cfg_get(key, def))
    end
    local v = call("set_win", {
        win_size = math.floor(tonumber(req.win_size) or tonumber(cfg_get("set_win_size", 1080)) or 1080),
        pos_style = req.pos_style or cfg_get("set_win_position", "free") or "free",
        background_click = pick_bool("background_click", true),
        reduce_miscontact = pick_bool("set_reduce_miscontact", true),
    })
    return v ~= nil and v.applied == true
end

function Auto.reset_win(opts)
    local req = opts or {}
    local v = call("reset_win", { activate = req.activate ~= false })
    return v ~= nil and v.reset == true
end

function Auto.hdr_enabled()
    local v = call("hdr_enabled")
    if v and v.known then return v.enabled == true end
    return nil
end

function Auto.get_rendering_scale()
    local v = call("rendering_scale")
    if v and v.found then return tonumber(v.scale) end
    return nil
end

function Auto.power_action(action)
    local v = call("power_action", { action = tostring(action or "none") })
    return v ~= nil and v.done == true
end

function Auto.play_sound(path)
    local v = call("play_sound", { path = tostring(path or "") })
    return v ~= nil and v.played == true
end

function Auto.keep_awake(enable)
    local v = call("keep_awake", { enable = enable ~= false })
    if type(v) == "table" then return v end
    return nil
end

function Auto.is_suspended()
    local v = call("is_suspended")
    return v ~= nil and v.suspended == true
end

function Auto.window_state()
    local v = call("window_state")
    if type(v) ~= "table" then
        return { valid = false, minimized = false, active = false, x = 0, y = 0, w = 0, h = 0 }
    end
    return v
end

function Auto.window_restore()
    local v = call("window_restore")
    return v ~= nil and v.done == true
end

function Auto.window_set_foreground()
    local v = call("window_set_foreground")
    return v ~= nil and v.done == true
end

function Auto.black_out_red(bbox)
    call("black_out_red", { bbox = to_crop_array(bbox) })
end

function Auto.find_enemy_skills()
    local v = call("find_enemy_skills")
    if v and type(v.targets) == "table" then return v.targets end
    return {}
end

function Auto.retry_monitor_start()
    call("retry_monitor_start")
end

function Auto.retry_monitor_stop()
    call("retry_monitor_stop")
end

function Auto.get_theme_pack_config(team_num, use_custom)
    local v = call("get_theme_pack_config", {
        team_num = math.floor(tonumber(team_num) or 1),
        use_custom = use_custom == true,
    })
    if type(v) == "table" and v.ok == true then return v end
    return nil
end

function Auto.get_model()
    if state.model_synced then return state.model or "clam" end
    local v = call("get_model")
    if v and v.model then
        state.model = v.model
        state.model_synced = true
        return v.model
    end
    return state.model or "clam"
end

function Auto.set_model(m)
    if state.model_synced and state.model == m then return end
    state.model = m
    state.model_synced = true
    call("set_model", { model = m })
end

function Auto.get_theme() return path_manager.get_current_theme() end
function Auto.get_language() return path_manager.get_current_language() end
function Auto.set_language(lang) path_manager.set_language(lang) end

function Auto.height()
    local _, h = refresh_client_size()
    return h
end

function Auto.width()
    local w = refresh_client_size()
    return w
end

-- Vision & OCR ----------------------------------------------------------------

function Auto.screenshot(gray)
    local v = call("screenshot", { interval_ms = 0 })
    if v and v.w and v.w > 0 and v.h and v.h > 0 then
        sync_client_size(v.w, v.h)
    end
    local ok = v ~= nil and is_true(v.ok)
    if ok then state.has_screenshot = true end
    return ok
end

function Auto.take_screenshot(gray, interval)
    if gray == nil then gray = true end
    local iv_s = (interval ~= nil and tonumber(interval)) or tonumber(cfg_get("screenshot_interval", 0.20)) or 0.20
    local t = now_s()
    local elapsed = t - state.last_shot_s
    if iv_s > 0 and elapsed >= 0 and elapsed < iv_s then
        rpc.sleep(iv_s - elapsed)
    end
    local v = call("screenshot", { interval_ms = 0 })
    state.last_shot_s = now_s()
    if v and is_true(v.ok) then
        if v.w and v.w > 0 and v.h and v.h > 0 then
            sync_client_size(v.w, v.h)
        end
        state.has_screenshot = true
        return make_img(nil, gray ~= false)
    end
    -- Yield briefly on failed capture so polling loops stay responsive.
    rpc.sleep(0.05)
    return nil
end

function Auto.crop_screen(box)
    return make_img(to_crop_array(box), true)
end

function Auto.screen_img()
    return make_img(nil, false)
end

function Auto.load_image(path)
    local b = Auto.get_bbox(path)
    if b == nil then return nil end
    return { __img_path = path, crop = b }
end

function Auto.img_crop(img, box)
    local b = to_crop_array(box)
    local base = type(img) == "table" and to_crop_array(img.crop) or nil
    if b == nil then
        if type(img) == "table" then return img end
        return { __img = true, crop = base }
    end
    local crop = b
    if base then
        crop = { base[1] + b[1], base[2] + b[2], base[1] + b[3], base[2] + b[4] }
    end
    local out = { __img = true, crop = crop }
    if type(img) == "table" then
        out.gray = img.gray
        out.scale = img.scale
        out.threshold = img.threshold
        out.in_range = img.in_range
        out.invert = img.invert
        out.det_rec = img.det_rec
    end
    return out
end

function Auto.get_bbox(path_or_img)
    local path = path_or_img
    if type(path_or_img) == "table" and path_or_img.__img_path then
        path = path_or_img.__img_path
    end
    if type(path) ~= "string" then return nil end
    -- Zig get_bbox returns 1440p-normalized coordinates; scale to client height.
    local b = raw_template_bbox(path)
    if not b then return nil end
    local sc = Auto.height() / 1440
    return {
        math.floor(b[1] * sc),
        math.floor(b[2] * sc),
        math.ceil(b[3] * sc),
        math.ceil(b[4] * sc),
    }
end

function Auto.get_template_bbox_raw(path)
    return raw_template_bbox(path)
end

function Auto.get_template_position(path, output)
    local b = raw_template_bbox(path)
    if not b then return nil end
    local sc = Auto.height() / 1440
    local l = math.floor(b[1] * sc)
    local t = math.floor(b[2] * sc)
    local r = math.ceil(b[3] * sc)
    local bt = math.ceil(b[4] * sc)
    if output == "bbox" then return { l, t, r, bt } end
    return { math.floor((l + r) / 2), math.floor((t + bt) / 2) }
end

function Auto.find_element(target, opts)
    local req = opts or {}
    local ft = req.find_type or "image"
    local model = req.model
    if model == nil or model == rpc.json.null then model = Auto.get_model() end
    local threshold = tonumber(req.threshold) or 0.8
    local take_ss = req.take_screenshot == true
    local max_retries = math.floor(tonumber(req.max_retries) or 1)
    if not take_ss or max_retries < 1 then max_retries = 1 end

    local ss_iv_ms = math.floor((tonumber(cfg_get("screenshot_interval", 0.20)) or 0.20) * 1000)
    local body = {
        target = target,
        find_type = ft,
        threshold = threshold,
        max_retries = max_retries,
        take_screenshot = take_ss,
        model = model,
        my_crop = to_crop_array(req.my_crop),
        min_dist = tonumber(req.min_dist) or 10,
        screenshot_interval_ms = ss_iv_ms,
    }

    if ft == "image_with_multiple_targets" then
        local v = call("find_element", body)
        local out = {}
        if v and type(v.items) == "table" then
            for _, it in ipairs(v.items) do
                local pt = to_point_array(it)
                if pt then out[#out + 1] = pt end
            end
        end
        if #out > 0 then path_manager.sync_from_engine() end
        return out
    end

    if ft == "text" then
        local tv = call("find_text", body)
        local r = format_text_result(tv, target)
        if r == false or r == nil then return nil end
        return r
    end

    if ft == "feature" then
        local v = call("find_feature", body)
        if v and v.found then
            local pt = to_point_array(v.pos)
            if pt then return true, pt end
            return true
        end
        return nil
    end

    local v = call("find_element", body)
    if v and v.found then
        path_manager.sync_from_engine()
        local pt = to_point_array(v.pos or v)
        if pt then return { pt[1], pt[2] } end
        if v.x and v.y then return { v.x, v.y } end
    end
    return nil
end

function Auto.find_text_element(target, my_crop, opts)
    local req = opts or {}
    local body = {
        target = target,
        my_crop = to_crop_array(my_crop),
        all_text = req.all_text == true,
        only_text = req.only_text == true,
    }
    local v = call("find_text", body)
    local r = format_text_result(v, target)
    if r == false and req.only_text then return {} end
    return r
end

function Auto.find_language_text(zh_text, en_text, my_crop, opts)
    local req = opts or {}
    local body = {
        my_crop = to_crop_array(my_crop),
        all_text = req.all_text == true,
    }
    local zh_pairs = to_ordered_pairs(zh_text)
    if zh_pairs then
        body.zh_pairs = zh_pairs
    else
        body.zh = zh_text
    end
    local en_pairs = to_ordered_pairs(en_text)
    if en_pairs then
        body.en_pairs = en_pairs
    else
        body.en = en_text
    end
    local v = call("find_language_text", body)
    local zh_fmt = text_target_for_format(zh_text)
    local en_fmt = text_target_for_format(en_text)
    local tgt_for_fmt = zh_fmt
    if not is_dict_like(zh_fmt) then
        if is_dict_like(en_fmt) then
            tgt_for_fmt = en_fmt
        else
            tgt_for_fmt = zh_fmt or en_fmt
        end
    end
    local r = format_text_result(v, tgt_for_fmt)
    if r == nil or r == false then return false end
    if type(v) == "table" and v.lang and v.lang ~= "" then
        path_manager.set_language(v.lang)
        if v.lang == "en" and path_manager.eliminate_zh_cn_paths() then
            Auto.clear_img_cache()
        end
        path_manager.sync_from_engine()
    end
    return r
end

function Auto.get_text_from_screenshot(crop, opts)
    local req = opts or {}
    local range_low, range_high
    if type(req.in_range) == "table" then
        range_low = req.in_range[1]
        range_high = req.in_range[2]
    end
    local v = call("get_text_from_screenshot", {
        my_crop = to_crop_array(crop),
        threshold = req.threshold,
        invert = req.invert == true,
        scale = req.scale,
        range_low = range_low,
        range_high = range_high,
    })
    if v and type(v.items) == "table" then return v.items end
    return {}
end

function Auto.find_regions_by_color(roi, opts)
    local req = opts or {}
    local payload = {
        roi = to_crop_array(roi),
        min_area = tonumber(req.min_area) or 300,
        min_dist = tonumber(req.min_dist) or 80,
        retry_screenshot = req.retry_screenshot ~= false,
    }
    if type(req.mask_fn) == "function" then
        local ok, spec = pcall(req.mask_fn)
        if ok and type(spec) == "table" then
            payload.r_min = spec.r_min
            payload.rg_diff_min = spec.rg_diff_min
            payload.g_max = spec.g_max
            payload.b_max = spec.b_max
            payload.close_size = spec.close_size
            payload.close_iter = spec.close_iter
        end
    end
    local v = call("find_regions_by_color", payload)
    if not v or v.ok == false then return nil end
    local out = {}
    if type(v.items) == "table" then
        for _, it in ipairs(v.items) do
            local pt = to_point_array(it)
            if pt then
                local area = (type(it) == "table" and (it[3] or it.area)) or 0
                out[#out + 1] = { pt[1], pt[2], area }
            end
        end
    end
    return out
end

function Auto.click_element(target, opts)
    local req = opts or {}
    local interval = tonumber(req.interval)
    local mouse_iv = tonumber(cfg_get("mouse_action_interval", 0.09)) or 0.09
    local ss_iv_ms = math.floor((tonumber(cfg_get("screenshot_interval", 0.20)) or 0.20) * 1000)
    local body = {
        target = target,
        find_type = req.find_type or "image",
        threshold = tonumber(req.threshold) or 0.8,
        max_retries = math.floor(tonumber(req.max_retries) or 1),
        take_screenshot = req.take_screenshot == true,
        model = req.model,
        my_crop = to_crop_array(req.my_crop),
        offset = req.offset ~= false,
        times = math.floor(tonumber(req.times) or 1),
        dx = tonumber(req.dx) or 0,
        dy = tonumber(req.dy) or 0,
        action = req.action or "click",
        interval = (interval == nil or interval == 0.5) and mouse_iv or interval,
        drag_ms = math.floor((tonumber(req.drag_time) or 0.1) * 1000),
        screenshot_interval_ms = ss_iv_ms,
    }
    local v = call("click_element", body)
    if v ~= nil and v.clicked == true then
        path_manager.sync_from_engine()
        return true
    end
    return false
end

function Auto.get_screenshot_crop(crop)
    Auto.take_screenshot(false)
    return make_img(to_crop_array(crop), false)
end

function Auto.ocr_rec_text(crop, threshold, invert)
    local v = call("ocr_rec_text", { crop = to_crop_array(crop), threshold = threshold, invert = invert == true })
    if v and type(v.text) == "string" then return v.text end
    return ""
end

function Auto.ocr_img(img)
    local payload = {}
    if type(img) == "table" then
        payload.my_crop = to_crop_array(img.crop)
        if img.invert or img.scale ~= nil or img.det_rec or img.threshold ~= nil or img.in_range ~= nil then
            payload.scale = img.scale
            payload.threshold = img.threshold
            payload.invert = img.invert == true
            if type(img.in_range) == "table" then
                payload.range_low = img.in_range[1]
                payload.range_high = img.in_range[2]
            end
        end
    elseif type(img) == "string" then
        payload.my_crop = Auto.get_bbox(img)
    end
    local v = call("get_text_from_screenshot", payload)
    local items = (v and type(v.items) == "table") and v.items or {}
    return { txts = items }
end

function Auto.threshold_img(img, threshold)
    return { false, image_marker_copy(img, { threshold = threshold, det_rec = true }) }
end

function Auto.in_range_img(img, low, high)
    return { false, image_marker_copy(img, { in_range = { low, high }, det_rec = true }) }
end

function Auto.ocr_canvas(opts)
    local req = opts or {}
    local v = call("ocr_canvas", {
        crop = to_crop_array(req.crop),
        threshold = req.threshold,
        invert = req.invert == true,
        erode_iters = math.floor(tonumber(req.erode_iters) or 0),
        dilate_iters = math.floor(tonumber(req.dilate_iters) or 0),
    })
    if type(v) ~= "table" then return { txts = {}, lines = {} } end
    return {
        txts = type(v.txts) == "table" and v.txts or {},
        lines = type(v.lines) == "table" and v.lines or {},
    }
end

function Auto.count_battle_live_portraits(max_count, opts)
    local req = opts or {}
    local v = call("count_battle_live_portraits", {
        max_count = math.max(1, math.min(12, math.floor(tonumber(max_count) or 12))),
        take_screenshot = req.take_screenshot == true,
    })
    if type(v) ~= "table" then
        return { ok = false, live_count = nil, reason = "rpc_failed", centers = {} }
    end
    return v
end

function Auto.classify_battle_slots(centers, center_y, opts)
    local req = opts or {}
    local xs = {}
    if type(centers) == "table" then
        for i = 1, math.min(12, #centers) do
            xs[i] = tonumber(centers[i]) or 0
        end
    end
    local v = call("classify_battle_slots", {
        centers = xs,
        center_y = tonumber(center_y) or 0,
        max_count = math.max(1, math.min(12, math.floor(tonumber(req.max_count) or 12))),
        take_screenshot = req.take_screenshot == true,
    })
    if type(v) ~= "table" then
        return { ok = false, live_count = nil, unique_alive = nil, slot_count = #xs, extra_count = 0, unknown_count = #xs, reason = "rpc_failed", slots = {} }
    end
    return v
end

function Auto.save_debug_crop(tag, crop, opts)
    if rawget(_G, "__LIMBUS_DEBUG_LOGS") == false then return nil end
    local payload = {
        tag = tostring(tag or "debug"),
        crop = to_crop_array(crop),
    }
    if type(opts) == "table" then
        if opts.category ~= nil and opts.category ~= "" then
            payload.category = tostring(opts.category)
        end
        if opts.floor ~= nil then
            payload.floor = opts.floor
        end
        if type(opts.meta) == "table" then
            payload.meta = opts.meta
        end
    end
    local v = call("save_debug_crop", payload)
    if type(v) ~= "table" then return nil end
    return v.ok and v.path or nil
end

function Auto.debug_capture(category, tag, crop, meta, floor)
    if rawget(_G, "__LIMBUS_DEBUG_LOGS") == false then return nil end
    local ok, path = pcall(Auto.save_debug_crop, tag, crop, {
        category = category,
        floor = floor,
        meta = meta,
    })
    if not ok then
        if util.is_cancel(path) then error(path, 0) end
        return nil
    end
    return path
end

function Auto.find_skill3(sc, sin_color, threshold, min_pixels)
    local crop = type(sc) == "table" and to_crop_array(sc.crop) or nil
    local rgb = sin_color
    if type(sin_color) == "table" and sin_color[1] == nil and sin_color.x then
        rgb = { sin_color.x, sin_color.y, sin_color.z }
    end
    local v = call("find_skill3", {
        crop = crop,
        color = rgb,
        threshold = tonumber(threshold) or 40,
        min_pixels = math.floor(tonumber(min_pixels) or 10),
    })
    local out = {}
    if v and type(v.centers) == "table" then
        for _, p in ipairs(v.centers) do
            if type(p) == "table" then
                if p[1] ~= nil then
                    out[#out + 1] = { p[1], p[2] }
                else
                    out[#out + 1] = { p.x or 0, p.y or 0 }
                end
            end
        end
    end
    return out
end

function Auto.match_gift(opts)
    local req = type(opts) == "table" and opts or {}
    local payload = {
        crop = to_crop_array(req.crop),
        sizes = req.sizes,
        candidate_ids = req.candidate_ids,
        margin = tonumber(req.margin),
        min_score = tonumber(req.min_score),
        top_k = req.top_k ~= nil and math.floor(tonumber(req.top_k) or 5) or nil,
        take_screenshot = req.take_screenshot == true,
    }
    local v = call("match_gift", payload)
    if type(v) ~= "table" or type(v.hits) ~= "table" then return {} end
    return v.hits
end

function Auto.match_portrait(opts)
    local req = type(opts) == "table" and opts or {}
    local payload = {
        crop = to_crop_array(req.crop),
        sizes = req.sizes,
        candidate_ids = req.candidate_ids,
        margin = tonumber(req.margin),
        min_score = tonumber(req.min_score),
        top_k = req.top_k ~= nil and math.floor(tonumber(req.top_k) or 5) or nil,
        take_screenshot = req.take_screenshot == true,
    }
    local v = call("match_portrait", payload)
    if type(v) ~= "table" or type(v.hits) ~= "table" then return {} end
    return v.hits
end

function Auto.identify_nodes(bus_x)
    local v = call("identify_nodes", { bus_x = math.floor(tonumber(bus_x) or 0) })
    if not v or type(v.nodes) ~= "table" or #v.nodes == 0 then return nil end
    local out = {}
    for _, item in ipairs(v.nodes) do
        if type(item) == "table" then
            local cls = item.cls or item[1]
            local cx, cy = 0, 0
            if item.x ~= nil and item.y ~= nil then
                cx, cy = item.x, item.y
            elseif type(item[2]) == "table" then
                cx = item[2][1] or item[2].x or 0
                cy = item[2][2] or item[2].y or 0
            else
                cx, cy = item[2] or 0, item[3] or 0
            end
            if type(cls) == "string" then
                out[#out + 1] = { cls, { math.floor(cx), math.floor(cy) } }
            end
        end
    end
    return #out > 0 and out or nil
end

function Auto.find_feature_element(target, pic_crop, min_matches)
    local pc = pic_crop
    local mm = tonumber(min_matches) or 8
    if type(pic_crop) == "number" then
        mm = pic_crop
        pc = nil
    end
    local v = call("find_feature", {
        target = target,
        my_crop = to_crop_array(pc),
        min_matches = math.floor(mm),
    })
    return v ~= nil and v.found == true
end

-- Mouse & keyboard ------------------------------------------------------------

function Auto.mouse_click(pos, opts)
    local req = opts or {}
    local x, y = ensure_pos(pos)
    local payload = {
        x = math.floor(x),
        y = math.floor(y),
        times = math.floor(tonumber(req.times) or 1),
    }
    if req.move_back ~= nil then payload.move_back = req.move_back == true end
    local v = call("mouse_click", payload)
    return v ~= nil and is_true(v.ok)
end

function Auto.mouse_action_with_pos(coords, opts)
    local req = opts or {}
    local base_interval = tonumber(req.interval)
    if base_interval == nil or base_interval == 0.5 then
        base_interval = tonumber(cfg_get("mouse_action_interval", 0.06)) or 0.06
    end
    local function action_payload(x, y, interval_s)
        local dt = req.drag_time
        return {
            x = math.floor(x),
            y = math.floor(y),
            offset = req.offset ~= false,
            action = req.action or "click",
            times = math.floor(tonumber(req.times) or 1),
            dx = math.floor(tonumber(req.dx) or 0),
            dy = math.floor(tonumber(req.dy) or 0),
            drag_ms = dt and math.floor(tonumber(dt) * 1000) or 100,
            interval_ms = math.floor((tonumber(interval_s) or 0) * 1000),
        }
    end
    if type(coords) == "table" and req.find_type == "image_with_multiple_targets" then
        local multi_iv = tonumber(req.interval) or 0.25
        for _, c in ipairs(coords) do
            local x, y = ensure_pos(c)
            call("mouse_action_with_pos", action_payload(x, y, multi_iv))
        end
        return true
    end
    local x, y = ensure_pos(coords)
    call("mouse_action_with_pos", action_payload(x, y, base_interval))
    return true
end

function Auto.mouse_drag(pos, opts)
    local req = opts or {}
    local x, y = ensure_pos(pos, 0, 0)
    local payload = {
        x = math.floor(x),
        y = math.floor(y),
        duration_ms = math.floor((tonumber(req.drag_time) or 0.1) * 1000),
        dx = math.floor(tonumber(req.dx) or 0),
        dy = math.floor(tonumber(req.dy) or 0),
    }
    if req.move_back ~= nil then payload.move_back = req.move_back == true end
    call("mouse_drag", payload)
    return true
end

function Auto.mouse_drag_down(pos, opts)
    local req = opts or {}
    local x, y = ensure_pos(pos, 0, 0)
    local payload = {
        x = math.floor(x),
        y = math.floor(y),
        reverse = math.floor(tonumber(req.reverse) or 1),
    }
    if req.move_back ~= nil then payload.move_back = req.move_back == true end
    call("mouse_drag_down", payload)
    return true
end

local function swipe_scroll(pos, opts, team_scroll)
    local req = opts or {}
    local x, y = ensure_pos(pos, 0, 0)
    local payload = {
        x = math.floor(x),
        y = math.floor(y),
        duration_ms = math.floor((tonumber(req.duration) or 0.3) * 1000),
        dx = math.floor(tonumber(req.dx) or 0),
        dy = math.floor(tonumber(req.dy) or 0),
    }
    if team_scroll then payload.team_scroll = true end
    if req.move_back ~= nil then payload.move_back = req.move_back == true end
    call("mouse_swipe_for_scroll", payload)
    return true
end

function Auto.mouse_swipe_for_scroll(pos, opts)
    return swipe_scroll(pos, opts, false)
end

function Auto.mouse_swipe_for_team_scroll(pos, opts)
    return swipe_scroll(pos, opts, true)
end

function Auto.mouse_click_blank(opts)
    local req = opts or {}
    local payload = { times = math.floor(tonumber(req.times) or 1) }
    local pt = to_point_array(req.coordinate)
    if pt then payload.coordinate = { math.floor(pt[1]), math.floor(pt[2]) } end
    if req.move_back ~= nil then payload.move_back = req.move_back == true end
    call("mouse_click_blank", payload)
    return true
end

function Auto.mouse_to_blank(opts)
    local req = opts or {}
    local payload = {}
    local pt = to_point_array(req.coordinate)
    if pt then payload.coordinate = { math.floor(pt[1]), math.floor(pt[2]) } end
    if req.move_back ~= nil then payload.move_back = req.move_back == true end
    call("mouse_to_blank", payload)
    return true
end

function Auto.mouse_move(pos_or_x, y)
    local x = pos_or_x
    if type(pos_or_x) == "table" then
        local pt = to_point_array(pos_or_x)
        if pt then
            x, y = pt[1], pt[2]
        else
            x, y = pos_or_x[1], pos_or_x[2]
        end
    end
    call("mouse_move", { x = math.floor(tonumber(x) or 1), y = math.floor(tonumber(y) or 1) })
    return true
end

function Auto.mouse_drag_link(points, opts)
    local req = opts or {}
    local payload = {
        points = points or {},
        drag_ms = math.floor((tonumber(req.drag_time) or 0.1) * 1000),
    }
    if req.move_back ~= nil then payload.move_back = req.move_back == true end
    call("mouse_drag_link", payload)
    return true
end

function Auto.mouse_scroll(direction)
    local v = call("mouse_scroll", { direction = math.floor(tonumber(direction) or -3) })
    if v == nil then return false end
    if v.scrolled ~= nil then return v.scrolled == true end
    return is_true(v.ok)
end

function Auto.key_press(key)
    local v = call("key_press", { key = tostring(key) })
    return v ~= nil and is_true(v.pressed)
end

function Auto.input_text(text)
    call("input_text", { text = tostring(text or "") })
    return true
end

function Auto.paste_text(text)
    local v = call("paste_text", { text = tostring(text or "") })
    if v ~= nil and v.ok == true then
        return true
    end
    return Auto.input_text(text)
end

-- Game lifecycle, settings & simulator ---------------------------------------

function Auto.check_game_running()
    local v = call("game_running")
    if v ~= nil and v.running ~= nil then return is_true(v.running) end
    v = call("screenshot", { interval_ms = 0 })
    return v ~= nil and is_true(v.ok)
end

function Auto.kill_game_native() call("kill_game") end
function Auto.launch(url) call("launch", { url = url }) end
function Auto.save_frame(path) call("save_frame", { path = path }) end

function Auto.clear_img_cache()
    state.bbox_cache = {}
    call("clear_img_cache")
end

function Auto.sync_settings()
    local iv = tonumber(cfg_get("mouse_action_interval", 0.09)) or 0.09
    local payload = {
        click_interval_s = iv,
        input_type = tostring(cfg_get("win_input_type", "background") or "background"),
        background_click = cfg_bool(cfg_get("background_click", true)),
    }
    local hie = cfg_get("human_input_enabled", nil)
    if hie ~= nil then payload.human_input_enabled = cfg_bool(hie) end
    local hip = cfg_get("human_input_preset", nil)
    if type(hip) == "string" and hip ~= "" then payload.human_input_preset = hip end
    call("set_settings", payload)
end

function Auto.init_input()
    Auto.sync_settings()
    if cfg_bool(cfg_get("simulator", false)) then
        local v = call("simulator_connect", {
            type = math.floor(tonumber(cfg_get("simulator_type", 0)) or 0),
            host = tostring(cfg_get("simulator_host", "127.0.0.1") or "127.0.0.1"),
            port = math.floor(tonumber(cfg_get("simulator_port", 0)) or 0),
            mumu_instance = math.floor(tonumber(cfg_get("mumu_instance_number", -1)) or -1),
            start_timeout = math.floor(tonumber(cfg_get("start_emulator_timeout", 120)) or 120),
            adb_path = tostring(cfg_get("adb_path", "") or ""),
            serial = tostring(cfg_get("simulator_serial", "") or ""),
        })
        if v == nil or v.ok ~= true then
            rpc.log("error", "模拟器连接失败: " .. tostring(v and (v.error or v.message) or "unknown"))
        end
    else
        call("set_input_mode", { mode = tostring(cfg_get("win_input_type", "background") or "background") })
    end
end

function Auto.suspend_interactions() call("suspend_interactions") end
function Auto.resume_interactions() call("resume_interactions") end

function Auto.simulator_alive()
    local v = call("simulator_alive")
    if type(v) == "table" then return v.alive == true, v.connected == true end
    return false, false
end

function Auto.simulator_connected()
    local v = call("simulator_alive")
    return type(v) == "table" and v.connected == true
end

function Auto.simulator_start_game()
    local v = call("simulator_start_game")
    return type(v) == "table" and v.started == true
end

function Auto.simulator_close_app()
    local v = call("simulator_close_app")
    return type(v) == "table" and v.closed == true
end

function Auto.simulator_close_emulator()
    local v = call("simulator_close_emulator")
    return type(v) == "table" and v.closed == true
end

function Auto.simulator_cleanup() call("simulator_cleanup") end

function Auto.list_processes(filter)
    local v = call("list_processes", { filter = tostring(filter or "") })
    if type(v) == "table" and type(v.items) == "table" then return v.items end
    return {}
end

function Auto.process_alive(pid)
    local v = call("process_alive", { pid = math.floor(tonumber(pid) or 0) })
    return type(v) == "table" and v.alive == true
end

function Auto.process_terminate(pid)
    local v = call("process_terminate", { pid = math.floor(tonumber(pid) or 0) })
    return type(v) == "table" and v.done == true
end

function Auto.record_stat(tbl)
    if type(tbl) ~= "table" then return false end
    local ok, v = pcall(call, "record_stat", tbl)
    return ok and type(v) == "table" and v.ok == true
end

function Auto.stat_progress(tbl)
    if type(tbl) ~= "table" then return false end
    local ok, v = pcall(call, "stat_progress", tbl)
    return ok and type(v) == "table" and v.ok == true
end

function Auto.collection_save(identities, egos, replace)
    local payload = {
        identities = type(identities) == "table" and identities or {},
        egos = type(egos) == "table" and egos or {},
        replace = replace == true,
    }
    local ok, v = pcall(call, "collection_save", payload)
    if ok and type(v) == "table" then return v end
    return { ok = false, error = ok and "invalid_response" or tostring(v) }
end

function Auto.get_runtime_state()
    local ok, v = pcall(call, "runtime_state_get")
    if ok and type(v) == "table" and v.ok == true and type(v.state) == "table" then
        return v.state, true
    end
    return nil, false
end

function Auto.set_runtime_state(patch)
    if type(patch) ~= "table" then return false end
    local ok, v = pcall(call, "runtime_state_set", patch)
    return ok and type(v) == "table" and v.ok == true
end

M.auto = Auto
M.find_element = Auto.find_element
M.click_element = Auto.click_element

-- Expose helper functions on global `Auto` while preserving bridge primitives.
do
    local g = rawget(_G, "Auto")
    if type(g) ~= "table" then
        g = {}
        rawset(_G, "Auto", g)
    end
    if type(g._rpc) ~= "function" and type(raw_rpc) == "function" then
        g._rpc = raw_rpc
    end
    if type(g.now_s) ~= "function" then g.now_s = now_s end
    if type(g.now_ms) ~= "function" then g.now_ms = now_ms end
    if type(g.sleep) ~= "function" then g.sleep = rpc.base_sleep end
    for k, v in pairs(Auto) do
        if g[k] == nil and type(v) == "function" then
            g[k] = v
        end
    end
    if type(g.log) ~= "function" then g.log = rpc.log end
    if type(rawget(_G, "cfg")) ~= "table" then
        rawset(_G, "cfg", cfg_obj or {})
    end
end

return M
