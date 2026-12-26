-- aalc_auto.lua: pure-Lua `auto` wrapper + `Auto` helper table over Zig's `Auto._rpc` bridge.
-- Depends only on json (bundled/provided in shared) and Zig RPC ops (lua_bindings.zig).

local json = (function()
    local j = rawget(_G, "__JSON_LIB")
    if type(j) == "table" and j.encode and j.decode then return j end
    if type(require) == "function" then
        local ok, m = pcall(function() return require("json") end)
        if ok and type(m) == "table" then return m end
    end
    if type(j) == "table" then return j end
    error("aalc_auto: json module unavailable", 0)
end)()

if type(table) == "table" and table.unpack == nil and type(unpack) == "function" then
    rawset(table, "unpack", unpack)
end

local raw_global_auto = rawget(_G, "Auto")
local raw_rpc = raw_global_auto and raw_global_auto._rpc

local M = {}

local function encode_safe(tbl)
    -- Sanitize tables with non-string keys or function values (never send functions to JSON).
    local function clean(v)
        local tv = type(v)
        if tv == "function" then return nil end
        if tv ~= "table" then
            if json.is_null and json.is_null(v) then return json.null end
            return v
        end
        local out = {}
        local is_arr = true
        local n = 0
        for k, val in pairs(v) do
            if k ~= "__kt" and not (type(k) == "string" and k:sub(1, 2) == "__") then
                if type(k) ~= "number" then is_arr = false end
                local cv = clean(val)
                if cv ~= nil then
                    out[k] = cv
                    if type(k) == "number" and k > n and math.floor(k) == k then n = k end
                end
            end
        end
        if is_arr then
            local arr = {}
            for i = 1, n do arr[i] = out[i] end
            return arr
        end
        return out
    end
    local ok, s = pcall(json.encode, clean(tbl or {}))
    if ok then return s end
    return "{}"
end

local function call(op, tbl)
    if type(raw_rpc) ~= "function" then
        return nil, "no_rpc"
    end
    local payload = encode_safe(tbl or {})
    local ok_c, rc, s = pcall(raw_rpc, op, payload)
    if not ok_c then
        if tostring(rc):find("__neo_cancelled__", 1, true) or tostring(s):find("__neo_cancelled__", 1, true) then
            error("__neo_cancelled__", 0)
        end
        return nil, "rpc_exception"
    end
    if rc == -9 or s == '{"cancelled":true}' then
        error("__neo_cancelled__", 0)
    end
    if rc ~= 0 then
        return nil, "cancelled_or_err:" .. tostring(rc)
    end
    if type(s) ~= "string" or s == "" then
        return {}
    end
    local v = s
    if type(s) ~= "table" then
        local ok_d, dv = pcall(json.decode, s)
        if not ok_d or type(dv) ~= "table" then
            return nil, "decode_err"
        end
        v = dv
    end
    if v.cancelled == true or v.ok == false and v.clicked == nil and v.w == nil and v.pressed == nil and v.saved == nil then
        -- Only treat cancelled explicitly as failure (screenshot returns ok=0 on missing window).
        if v.cancelled == true then error("__neo_cancelled__", 0) end
    end
    return v
end

M._rpc = function(op, tbl) return call(op, tbl) end

-- Configuration defaults (populated from cfg_defaults when available).
local cfg_defaults = nil
local cfg_obj = nil
do
    local ok, cd = pcall(function() return require("cfg_defaults") end)
    if ok and type(cd) == "table" then
        cfg_defaults = cd
        cfg_obj = cd.cfg
    end
end

local function cfg_get(key, def)
    if cfg_obj then
        if type(cfg_obj.get_value) == "function" then
            local ok, v = pcall(cfg_obj.get_value, key, def)
            if ok and v ~= nil then return v end
        end
        local v = cfg_obj[key]
        if v ~= nil then return v end
    end
    return def
end

local function now_s()
    if raw_global_auto and type(raw_global_auto.now_s) == "function" then
        return raw_global_auto.now_s()
    end
    local v = call("now_ms", {})
    if v and v.ms then return v.ms / 1000.0 end
    return 0
end

local function now_ms()
    if raw_global_auto and type(raw_global_auto.now_ms) == "function" then
        return raw_global_auto.now_ms()
    end
    return now_s() * 1000
end

M.now_s = now_s
M.now_ms = now_ms

function M.sleep(sec)
    if sec == nil then return end
    sec = tonumber(sec) or 0
    if sec <= 0 then return end
    if raw_global_auto and type(raw_global_auto.sleep) == "function" then
        raw_global_auto.sleep(sec)
        return
    end
    call("sleep_ms", { ms = math.floor(sec * 1000) })
end

function M.log(level, msg, extra)
    if msg == nil then msg, level = level, "info" end
    if level == "warning" then level = "warn" end
    local s = type(msg) == "string" and msg or tostring(msg)
    if extra ~= nil then s = s .. " " .. tostring(extra) end
    call("log", { msg = s, level = level or "info" })
end

local log_obj = {
    info = function(msg, ...) M.log("info", msg, ...) end,
    debug = function(msg, ...) M.log("debug", msg, ...) end,
    warning = function(msg, ...) M.log("warn", msg, ...) end,
    warn = function(msg, ...) M.log("warn", msg, ...) end,
    error = function(msg, ...) M.log("error", msg, ...) end,
    exception = function(msg, ...) M.log("error", msg, ...) end,
}
M.log_obj = log_obj

-- Path manager ----------------------------------------------------------------

-- Mirrors AALC `utils/path_manager.py`: current_theme/current_language stay
-- unknown (nil) until a template match identifies them; DEFAULT_ACTIVE_PATHS is
-- the fixed priority order [dark/zh_cn, dark/en, dark/share, default/zh_cn,
-- default/en, default/share] with runtime dark/zh_cn elimination.
local path_manager = {
    current_theme = nil,
    current_language = nil,
    is_dark_eliminated = false,
    is_zh_cn_eliminated = false,
    pic_path = {},
}

local DEFAULT_ACTIVE_PATHS = {
    "dark/zh_cn", "dark/en", "dark/share",
    "default/zh_cn", "default/en", "default/share",
}

local function recompute_pic_paths()
    local list = {}
    for _, p in ipairs(DEFAULT_ACTIVE_PATHS) do
        local dark = p:sub(1, 5) == "dark/"
        local zh = p:sub(-5) == "zh_cn"
        if not (dark and path_manager.is_dark_eliminated) and not (zh and path_manager.is_zh_cn_eliminated) then
            list[#list + 1] = p
        end
    end
    path_manager.pic_path = list
end

function path_manager.get_current_language()
    local v = call("get_language", {})
    if v and v.lang and v.lang ~= "" then path_manager.current_language = v.lang end
    return path_manager.current_language
end

function path_manager.get_current_theme()
    local v = call("get_theme", {})
    if v and v.theme and v.theme ~= "" then path_manager.current_theme = v.theme end
    return path_manager.current_theme
end

function path_manager.eliminate_dark_paths()
    if path_manager.is_dark_eliminated then return false end
    path_manager.is_dark_eliminated = true
    recompute_pic_paths()
    return true
end

function path_manager.eliminate_zh_cn_paths()
    if path_manager.is_zh_cn_eliminated then return false end
    path_manager.is_zh_cn_eliminated = true
    path_manager.current_language = "en"
    recompute_pic_paths()
    return true
end

function path_manager.set_language(lang)
    if lang ~= "zh_cn" and lang ~= "en" then return false end
    local changed = path_manager.current_language ~= lang
    call("set_language", { lang = lang })
    path_manager.current_language = lang
    if lang == "en" then path_manager.eliminate_zh_cn_paths() end
    return changed
end

function path_manager.initialize_paths()
    path_manager.is_dark_eliminated = false
    path_manager.is_zh_cn_eliminated = false
    path_manager.current_theme = nil
    path_manager.current_language = nil
    M._bbox_cache = {}
    call("reset_paths", {})
    path_manager.get_current_theme()
    local langv = call("get_language", {})
    if langv and langv.lang and langv.lang ~= "" then
        path_manager.current_language = langv.lang
    end
    recompute_pic_paths()
end

function path_manager.set_theme(theme)
    if theme ~= "dark" and theme ~= "default" then return false end
    if path_manager.current_theme == theme then return false end
    path_manager.current_theme = theme
    return true
end

path_manager.initialize_paths()
recompute_pic_paths()
M.path_manager = path_manager

-- Coordinate helpers ----------------------------------------------------------

local tuple_mt = { __pytype = "tuple" }
local function mk_tuple(x, y)
    return setmetatable({ x, y }, tuple_mt)
end
M.mk_tuple = mk_tuple

local function to_point_array(p)
    if type(p) ~= "table" then return nil end
    if type(p[1]) == "number" and type(p[2]) == "number" then return { p[1], p[2] } end
    local x = p.x or (type(p.p) == "table" and p.p[1])
    local y = p.y or (type(p.p) == "table" and p.p[2])
    if x and y then return { x, y } end
    return nil
end

local function to_crop_array(c)
    if type(c) ~= "table" then return nil end
    if type(c[1]) == "number" then return { c[1], c[2], c[3], c[4] } end
    if c.x1 ~= nil then return { c.x1, c.y1, c.x2, c.y2 } end
    return nil
end

local function is_string_array(t)
    if type(t) ~= "table" then return false end
    if #t == 0 then return false end
    for i = 1, #t do
        if type(t[i]) ~= "string" then return false end
    end
    return true
end

local function is_dict_like(t)
    if type(t) ~= "table" then return false end
    if is_string_array(t) then return false end
    return true
end

local function format_text_result(v, target)
    if type(v) ~= "table" then return false end
    if v.only_text then
        local out = {}
        if type(v.items) == "table" then
            for _, s in ipairs(v.items) do out[#out + 1] = tostring(s) end
        end
        return out
    end
    if not v.found then
        if is_dict_like(target) then return nil end
        return false
    end
    if v.text_match or is_dict_like(target) then
        local pos = to_point_array(v.pos or v) or { v.x or 0, v.y or 0 }
        return {
            value = v.weight or 0,
            text = v.key or "",
            position = mk_tuple(pos[1], pos[2]),
            _is_text_match = true,
        }
    end
    if v.all_true then return true end
    local pos = to_point_array(v.pos or v) or { v.x or 0, v.y or 0 }
    return { pos[1], pos[2] }
end

-- Image handle emulation ------------------------------------------------------

local img_mt = {}
img_mt.__index = function(self, k)
    if k == "height" then
        local c = self.crop
        if c then return c[4] - c[2] end
        return M.Auto.height()
    elseif k == "width" then
        local c = self.crop
        if c then return c[3] - c[1] end
        return M.Auto.width()
    elseif k == "mode" then
        return self.gray == false and "RGB" or "L"
    elseif k == "size" then
        local c = self.crop
        if c then return { c[3] - c[1], c[4] - c[2] } end
        return { M.Auto.width(), M.Auto.height() }
    end
    return nil
end
img_mt.crop = function(self, box)
    local b = to_crop_array(box)
    if not b then return setmetatable({ __img = true, gray = self.gray }, img_mt) end
    local base = self.crop
    if base then
        b = { base[1] + b[1], base[2] + b[2], base[1] + b[3], base[2] + b[4] }
    end
    return setmetatable({ __img = true, crop = b, gray = self.gray }, img_mt)
end
img_mt.convert = function(self, mode)
    return setmetatable({ __img = true, crop = self.crop, gray = (mode == "L") }, img_mt)
end
img_mt.copy = function(self)
    return setmetatable({ __img = true, crop = self.crop, gray = self.gray }, img_mt)
end

local function make_img(crop, gray)
    local t = { __img = true, crop = crop, gray = gray }
    return setmetatable(t, img_mt)
end

M.make_img = make_img
M.to_crop_array = to_crop_array
M.to_point_array = to_point_array

-- `Auto` table exposed to transpiled code ------------------------------------

local Auto = {}
M.Auto = Auto

function Auto.now_s() return now_s() end
function Auto.now_ms() return now_ms() end
function Auto.wall_s()
    if raw_global_auto and type(raw_global_auto.wall_s) == "function" then
        return raw_global_auto.wall_s()
    end
    local v = call("wall_ms", {})
    if v and v.ms then return v.ms / 1000.0 end
    return now_s()
end
function Auto.sleep(s) M.sleep(s) end
function Auto.get_restore_time() return nil end
function Auto.get_hwnd()
    local v = call("get_hwnd", {})
    if v and v.hwnd then return v.hwnd end
    return 0
end
function Auto.black_out_red(bbox)
    call("black_out_red", { bbox = to_crop_array(bbox) })
end
function Auto.find_enemy_skills()
    local v = call("find_enemy_skills", {})
    if v and type(v.targets) == "table" then return v.targets end
    return {}
end
function Auto.retry_monitor_start()
    call("retry_monitor_start", {})
end
function Auto.retry_monitor_stop()
    call("retry_monitor_stop", {})
end
function Auto.get_theme_pack_config(team_num, use_custom)
    local v = call("get_theme_pack_config", {
        team_num = math.floor(tonumber(team_num) or 1),
        use_custom = use_custom == true,
    })
    if type(v) == "table" and v.ok == true then
        return v
    end
    return nil
end
M.wall_s = Auto.wall_s

local function sync_client_size(w, h)
    if w and w > 0 and h and h > 0 then
        M._w = w
        M._h = h
        if type(cfg_obj) == "table" then
            rawset(cfg_obj, "set_win_size", h)
        end
        local gc = rawget(_G, "cfg")
        if type(gc) == "table" then
            rawset(gc, "set_win_size", h)
        end
    end
end

M._model = "clam"
M._model_synced = false
M._w = 0
M._h = 0
M._bbox_cache = {}

function Auto.get_model()
    if M._model_synced then return M._model or "clam" end
    local v = call("get_model", {})
    if v and v.model then
        M._model = v.model
        M._model_synced = true
        return v.model
    end
    return M._model or "clam"
end

function Auto.set_model(m)
    if M._model_synced and M._model == m then return end
    M._model = m
    M._model_synced = true
    call("set_model", { model = m })
end

function Auto.get_theme() return path_manager:get_current_theme() end
function Auto.get_language() return path_manager:get_current_language() end
function Auto.set_language(lang) path_manager.set_language(lang) end

function Auto.screenshot(gray)
    local v = call("screenshot", { interval_ms = 0 })
    if v and v.w and v.w > 0 and v.h and v.h > 0 then
        sync_client_size(v.w, v.h)
    end
    return v ~= nil and (v.ok == true or v.ok == 1)
end

local function refresh_client_size()
    if M._w > 0 and M._h > 0 then return M._w, M._h end
    local v = call("width", {})
    if v and v.w and v.w > 0 and v.h and v.h > 0 then
        sync_client_size(v.w, v.h)
        return M._w, M._h
    end
    local dh = cfg_get("set_win_size", 1080)
    return math.floor(dh * 16 / 9), dh
end

function Auto.height()
    local _, h = refresh_client_size()
    return h
end

function Auto.width()
    local w, _ = refresh_client_size()
    return w
end

M._last_shot_s = M._last_shot_s or 0

function Auto.take_screenshot(args, kw)
    local gray = true
    local interval = nil
    if type(args) == "table" and args[1] ~= nil and type(args[1]) ~= "table" then
        gray = args[1] ~= false
    elseif type(args) == "boolean" then
        gray = args
    end
    if type(kw) == "table" then
        if kw.gray ~= nil then gray = kw.gray ~= false end
        interval = kw.interval
    elseif type(args) == "table" and args[2] ~= nil then
        interval = args[2]
    end
    local iv_s = (interval ~= nil and tonumber(interval)) or tonumber(cfg_get("screenshot_interval", 0.85)) or 0.85
    local t = now_s()
    if iv_s > 0 and t - M._last_shot_s < iv_s and t - M._last_shot_s >= 0 then
        M.sleep(iv_s - (t - M._last_shot_s))
    end
    local v = call("screenshot", { interval_ms = 0 })
    M._last_shot_s = now_s()
    if v and (v.ok == true or v.ok == 1) then
        if v.w and v.w > 0 and v.h and v.h > 0 then
            sync_client_size(v.w, v.h)
        end
        return make_img(nil, gray)
    end
    -- Yield cooperatively via sleep on failed capture so `while take_screenshot() is None` loops stay responsive.
    M.sleep(0.05)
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
    if type(img) == "table" and img.crop and b then
        -- ImageUtils.crop takes coords relative to the source image. For full-frame
        -- screen handles (img.crop == nil or full frame) box is already in screen coords.
        if img.crop[1] == 0 and img.crop[2] == 0 then
            return { __img = true, crop = b }
        end
    end
    return { __img = true, crop = b }
end

local function raw_template_bbox(path)
    local cached = M._bbox_cache[path]
    if cached ~= nil then
        if cached == false then return nil end
        return { cached[1], cached[2], cached[3], cached[4] }
    end
    local v = call("get_bbox", { path = path })
    if v and v.found and type(v.bbox) == "table" then
        local b = { v.bbox[1], v.bbox[2], v.bbox[3], v.bbox[4] }
        M._bbox_cache[path] = b
        return { b[1], b[2], b[3], b[4] }
    end
    M._bbox_cache[path] = false
    return nil
end

function Auto.get_bbox(arg1)
    local path = arg1
    if type(arg1) == "table" and arg1.__img_path then path = arg1.__img_path end
    if type(path) ~= "string" then return nil end
    -- Zig get_bbox returns 1440p-based non-black bbox of the template (t.bbox at ch=1440);
    -- AALC ImageUtils.get_bbox(load_image(path)) resizes image to current height -> scale by height/1440.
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
    if b then
        local sc = Auto.height() / 1440
        local l = math.floor(b[1] * sc)
        local t = math.floor(b[2] * sc)
        local r = math.ceil(b[3] * sc)
        local bt = math.ceil(b[4] * sc)
        if output == "bbox" then return { l, t, r, bt } end
        return { math.floor((l + r) / 2), math.floor((t + bt) / 2) }
    end
    return nil
end

local FIND_ELEMENT_PARAM_NAMES = {
    "target", "find_type", "threshold", "max_retries", "take_screenshot",
    "model", "my_crop", "min_dist", "additional_stack",
}
local CLICK_ELEMENT_PARAM_NAMES = {
    "target", "find_type", "threshold", "max_retries", "take_screenshot", "offset",
    "action", "times", "dx", "dy", "model", "my_crop", "drag_time", "interval",
}
local FIND_TEXT_PARAM_NAMES = { "target", "my_crop", "all_text", "only_text", "additional_stack" }
local FIND_LANG_PARAM_NAMES = { "zh_text", "en_text", "my_crop", "all_text", "additional_stack" }
local COLOR_PARAM_NAMES = { "roi", "mask_fn", "min_area", "min_dist", "retry_screenshot" }
local MOUSE_CLICK_NAMES = { "x", "y", "times", "move_back" }
local MOUSE_POS_NAMES = { "coordinates", "offset", "action", "times", "drag_time", "dx", "dy", "find_type", "interval" }
local MOUSE_DRAG_NAMES = { "x", "y", "drag_time", "dx", "dy", "move_back" }
local MOUSE_DRAG_DOWN_NAMES = { "x", "y", "reverse", "move_back" }
local SWIPE_SCROLL_NAMES = { "x", "y", "duration", "dx", "dy", "move_back" }
local TEAM_SCROLL_NAMES = { "x", "y", "duration", "dx", "dy", "move_back" }
local CLICK_BLANK_NAMES = { "coordinate", "times", "move_back" }
local DRAG_LINK_NAMES = { "position", "drag_time", "move_back" }

local function pack_args(arg1, ...)
    if type(arg1) == "table" and getmetatable(arg1) == nil and arg1.__pack == true then
        return arg1
    end
    -- Transpiler passes positional arguments as a Lua array table `{a, b, c}` and kwargs table.
    if type(arg1) == "table" and select("#", ...) == 1 then
        return arg1
    end
    local t = { arg1, ... }
    if arg1 == nil then t.n = 0 end
    return t
end

local function map_call(arg1, kwargs, param_names)
    local kw = type(kwargs) == "table" and kwargs or {}
    local pos = {}
    if type(arg1) == "table" then
        local looks_like_kw = false
        for _, pname in ipairs(param_names) do
            if arg1[pname] ~= nil then
                looks_like_kw = true
                break
            end
        end
        if looks_like_kw and arg1[1] == nil then
            local merged = {}
            for k, v in pairs(kw) do merged[k] = v end
            for k, v in pairs(arg1) do
                if merged[k] == nil then merged[k] = v end
            end
            kw = merged
        else
            pos = arg1
        end
    elseif arg1 ~= nil then
        pos = { arg1 }
    end
    local out = {}
    for i, pname in ipairs(param_names) do
        local v = pos[i]
        if v == nil then v = kw[pname] end
        if v ~= nil then out[pname] = v end
    end
    return out
end

function Auto.find_element(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        -- Direct positional signature fallback: Auto.find_element(target, find_type, ...)
        local pos = { arg1, kwargs, ... }
        kwargs = nil
        return Auto.find_element(pos, nil)
    end
    local req = map_call(arg1, kwargs, FIND_ELEMENT_PARAM_NAMES)
    local ft = req.find_type or "image"
    local target = req.target
    local model = req.model
    if model == nil or model == json.null then model = Auto.get_model() end
    local threshold = tonumber(req.threshold) or 0.8
    local take_ss = req.take_screenshot == true
    local max_retries = math.floor(tonumber(req.max_retries) or 1)
    if not take_ss then max_retries = 1 end
    if max_retries < 1 then max_retries = 1 end

    local ss_iv_ms = math.floor((tonumber(cfg_get("screenshot_interval", 0.85)) or 0.85) * 1000)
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
        -- AALC returns [] (empty list). Use truthy list table; callers use `or {}` and len().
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
        if v and v.found and v.pos then return to_point_array(v.pos) end
        return nil
    end

    local v = call("find_element", body)
    if v and v.found then
        local pt = to_point_array(v.pos or v)
        if pt then return mk_tuple(pt[1], pt[2]) end
        if v.x and v.y then return mk_tuple(v.x, v.y) end
    end
    return nil
end

function Auto.find_text_element(arg1, kwargs)
    local req = map_call(arg1, kwargs, FIND_TEXT_PARAM_NAMES)
    local body = {
        target = req.target,
        my_crop = to_crop_array(req.my_crop),
        all_text = req.all_text == true,
        only_text = req.only_text == true,
    }
    local v = call("find_text", body)
    local r = format_text_result(v, req.target)
    if r == false and req.only_text then return {} end
    return r
end

local function ordered_dict_pairs(t)
    if type(t) ~= "table" or is_string_array(t) then return nil end
    local ord = rawget(t, "__order")
    if type(ord) == "table" and #ord > 0 then
        local pairs_out = {}
        for _, k in ipairs(ord) do
            local v = rawget(t, k)
            if v ~= nil then
                pairs_out[#pairs_out + 1] = { tostring(k), v }
            end
        end
        if #pairs_out > 0 then return pairs_out end
    end
    local pairs_out = {}
    for k, v in pairs(t) do
        if k ~= "__kt" and k ~= "__order" and not (type(k) == "string" and k:sub(1, 2) == "__") then
            pairs_out[#pairs_out + 1] = { tostring(k), v }
        end
    end
    if #pairs_out > 0 then return pairs_out end
    return nil
end

function Auto.find_language_text(arg1, kwargs)
    local req = map_call(arg1, kwargs, FIND_LANG_PARAM_NAMES)
    local body = {
        my_crop = to_crop_array(req.my_crop),
        all_text = req.all_text == true,
    }
    local zh_pairs = ordered_dict_pairs(req.zh_text)
    if zh_pairs then
        body.zh_pairs = zh_pairs
    else
        body.zh = req.zh_text
    end
    local en_pairs = ordered_dict_pairs(req.en_text)
    if en_pairs then
        body.en_pairs = en_pairs
    else
        body.en = req.en_text
    end
    local v = call("find_language_text", body)
    -- Dict target: check whether the matched target was a dict (zh or en dict)
    local tgt_for_fmt = req.zh_text
    if type(req.zh_text) == "table" and not is_string_array(req.zh_text) then
        tgt_for_fmt = req.zh_text
    elseif type(req.en_text) == "table" and not is_string_array(req.en_text) then
        tgt_for_fmt = req.en_text
    else
        tgt_for_fmt = req.zh_text or req.en_text
    end
    local r = format_text_result(v, tgt_for_fmt)
    if r == nil or r == false then return false end
    -- Keep Lua path_manager language synced directly from Zig response (no extra RPC).
    if type(v) == "table" and v.lang and v.lang ~= "" then
        path_manager.current_language = v.lang
    end
    return r
end

function Auto.get_text_from_screenshot(arg1, kwargs)
    local req = map_call(arg1, kwargs, { "my_crop" })
    local v = call("get_text_from_screenshot", { my_crop = to_crop_array(req.my_crop) })
    if v and type(v.items) == "table" then return v.items end
    return {}
end

function Auto.find_regions_by_color(arg1, kwargs)
    local req = map_call(arg1, kwargs, COLOR_PARAM_NAMES)
    local roi = to_crop_array(req.roi)
    local min_area = tonumber(req.min_area) or 300
    local min_dist = tonumber(req.min_dist) or 80
    local payload = {
        roi = roi,
        min_area = min_area,
        min_dist = min_dist,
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

function Auto.click_element(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        local pos = { arg1, kwargs, ... }
        return Auto.click_element(pos, nil)
    end
    local req = map_call(arg1, kwargs, CLICK_ELEMENT_PARAM_NAMES)
    local interval = tonumber(req.interval) or 0.5
    local mouse_iv = tonumber(cfg_get("mouse_action_interval", interval)) or interval
    local ss_iv_ms = math.floor((tonumber(cfg_get("screenshot_interval", 0.85)) or 0.85) * 1000)
    local drag_ms = math.floor((tonumber(req.drag_time) or 0.1) * 1000)
    local body = {
        target = req.target,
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
        interval = interval == 0.5 and mouse_iv or interval,
        drag_ms = drag_ms,
        screenshot_interval_ms = ss_iv_ms,
    }
    local v = call("click_element", body)
    return v ~= nil and v.clicked == true
end

function Auto.get_screenshot_crop(crop)
    Auto.take_screenshot({}, { gray = false })
    return make_img(to_crop_array(crop), false)
end

function Auto.get_restore_time() return nil end

function Auto.ocr_rec_text(crop, threshold, invert)
    local v = call("ocr_rec_text", { crop = to_crop_array(crop), threshold = threshold, invert = invert == true })
    if v and type(v.text) == "string" then return v.text end
    return ""
end

function Auto.ocr_img(img)
    -- Run full det+rec on an image handle (supporting scale/threshold/invert via ocrLinesEx).
    local crop = nil
    local threshold = nil
    local invert = false
    local scale = nil
    local det_rec = false
    if type(img) == "table" then
        crop = to_crop_array(img.crop)
        threshold = img.threshold
        invert = img.invert == true
        scale = img.scale
        det_rec = img.det_rec == true
    elseif type(img) == "string" then
        crop = Auto.get_bbox(img)
    end
    if scale ~= nil or det_rec or threshold ~= nil then
        local v = call("get_text_from_screenshot", {
            my_crop = crop,
            scale = scale,
            threshold = threshold,
            invert = invert,
        })
        local items = (v and type(v.items) == "table") and v.items or {}
        return { txts = items }
    end
    if invert then
        local txt = Auto.ocr_rec_text(crop, threshold, invert)
        local arr = {}
        if txt ~= "" then arr[1] = txt end
        return { txts = arr }
    end
    local v = call("get_text_from_screenshot", { my_crop = crop })
    local items = (v and type(v.items) == "table") and v.items or {}
    return { txts = items }
end

function Auto.find_skill3(sc, sin_color, threshold, min_pixels)
    -- Sin color skill-3 detection: delegate to Zig skill color clustering if present.
    local crop = (type(sc) == "table" and to_crop_array(sc.crop)) or nil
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
                if p[1] ~= nil then out[#out + 1] = { p[1], p[2] } else out[#out + 1] = { p.x or 0, p.y or 0 } end
            end
        end
    end
    return out
end

function Auto.identify_nodes(bus_x)
    local v = call("identify_nodes", { bus_x = math.floor(tonumber(bus_x) or 0) })
    if not v or type(v.nodes) ~= "table" or #v.nodes == 0 then return nil end
    local out = {}
    for _, item in ipairs(v.nodes) do
        if type(item) == "table" then
            -- Zig identifyNodesOp writes {"cls":..., "x":..., "y":..., "score":...}
            local cls = item.cls or item[1]
            local cx, cy = 0, 0
            if item.x ~= nil and item.y ~= nil then
                cx, cy = item.x, item.y
            else
                local c = item[2]
                if type(c) == "table" then
                    cx = c[1] or c.x or 0
                    cy = c[2] or c.y or 0
                else
                    cx, cy = item[2] or 0, item[3] or 0
                end
            end
            if type(cls) == "string" then
                out[#out + 1] = { cls, { math.floor(cx), math.floor(cy) } }
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

function Auto.find_feature_element(target, pic_crop, min_matches)
    local t = target
    local pc = pic_crop
    local mm = tonumber(min_matches) or 8
    if type(pic_crop) == "number" then
        mm = pic_crop
        pc = nil
    end
    local v = call("find_feature", {
        target = t,
        my_crop = to_crop_array(pc),
        min_matches = math.floor(mm),
    })
    return v ~= nil and v.found == true
end

-- Mouse & keyboard ------------------------------------------------------------

local function ensure_pos(coords, fallback_x, fallback_y)
    local p = to_point_array(coords)
    if p then return p[1], p[2] end
    if type(coords) == "table" and coords.position then return ensure_pos(coords.position) end
    return tonumber(coords) or fallback_x or 1, fallback_y or 1
end

local function is_true(x)
    return x == true or x == 1
end

function Auto.mouse_click(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        local pos = { arg1, kwargs, ... }
        return Auto.mouse_click(pos, nil)
    end
    local req = map_call(arg1, kwargs, MOUSE_CLICK_NAMES)
    local x = math.floor(tonumber(req.x) or 1)
    local y = math.floor(tonumber(req.y) or 1)
    local times = math.floor(tonumber(req.times) or 1)
    local v = call("mouse_click", { x = x, y = y, times = times })
    return v ~= nil and is_true(v.ok)
end

function Auto.mouse_action_with_pos(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        local pos = { arg1, kwargs, ... }
        return Auto.mouse_action_with_pos(pos, nil)
    end
    local req = map_call(arg1, kwargs, MOUSE_POS_NAMES)
    local coords = req.coordinates
    if type(coords) == "table" and req.find_type == "image_with_multiple_targets" then
        local multi_iv = tonumber(req.interval)
        if multi_iv == nil then multi_iv = 1.0 end
        local dt = req.drag_time
        for i, c in ipairs(coords) do
            if i > 1 and multi_iv > 0 then M.sleep(multi_iv) end
            local x, y = ensure_pos(c)
            call("mouse_action_with_pos", {
                x = math.floor(x), y = math.floor(y),
                offset = req.offset ~= false,
                action = req.action or "click",
                times = math.floor(tonumber(req.times) or 1),
                dx = math.floor(tonumber(req.dx) or 0),
                dy = math.floor(tonumber(req.dy) or 0),
                drag_ms = dt and math.floor(tonumber(dt) * 1000) or 100,
            })
        end
        return true
    end
    local x, y = ensure_pos(coords)
    local interval = tonumber(req.interval) or 0.5
    if interval == 0.5 then interval = tonumber(cfg_get("mouse_action_interval", 0.5)) or 0.5 end
    local dt = req.drag_time
    call("mouse_action_with_pos", {
        x = math.floor(x), y = math.floor(y),
        offset = req.offset ~= false,
        action = req.action or "click",
        times = math.floor(tonumber(req.times) or 1),
        dx = math.floor(tonumber(req.dx) or 0),
        dy = math.floor(tonumber(req.dy) or 0),
        drag_ms = dt and math.floor(tonumber(dt) * 1000) or 100,
    })
    if interval > 0 and interval ~= 0.5 then
        -- Small courtesy throttle handled in Zig mouse_click too.
    end
    return true
end

function Auto.mouse_drag(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        local pos = { arg1, kwargs, ... }
        return Auto.mouse_drag(pos, nil)
    end
    local req = map_call(arg1, kwargs, MOUSE_DRAG_NAMES)
    call("mouse_drag", {
        x = math.floor(tonumber(req.x) or 0), y = math.floor(tonumber(req.y) or 0),
        duration_ms = math.floor((tonumber(req.drag_time) or 0.1) * 1000),
        dx = math.floor(tonumber(req.dx) or 0), dy = math.floor(tonumber(req.dy) or 0),
    })
    return true
end

function Auto.mouse_drag_down(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        local pos = { arg1, kwargs, ... }
        return Auto.mouse_drag_down(pos, nil)
    end
    local req = map_call(arg1, kwargs, MOUSE_DRAG_DOWN_NAMES)
    call("mouse_drag_down", {
        x = math.floor(tonumber(req.x) or 0), y = math.floor(tonumber(req.y) or 0),
        reverse = math.floor(tonumber(req.reverse) or 1),
    })
    return true
end

function Auto.mouse_swipe_for_scroll(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        local pos = { arg1, kwargs, ... }
        return Auto.mouse_swipe_for_scroll(pos, nil)
    end
    local req = map_call(arg1, kwargs, SWIPE_SCROLL_NAMES)
    call("mouse_swipe_for_scroll", {
        x = math.floor(tonumber(req.x) or 0), y = math.floor(tonumber(req.y) or 0),
        duration_ms = math.floor((tonumber(req.duration) or 0.3) * 1000),
        dx = math.floor(tonumber(req.dx) or 0), dy = math.floor(tonumber(req.dy) or 0),
    })
    return true
end

function Auto.mouse_swipe_for_team_scroll(arg1, kwargs, ...)
    if select("#", ...) > 0 then
        local pos = { arg1, kwargs, ... }
        return Auto.mouse_swipe_for_team_scroll(pos, nil)
    end
    local req = map_call(arg1, kwargs, TEAM_SCROLL_NAMES)
    call("mouse_swipe_for_scroll", {
        x = math.floor(tonumber(req.x) or 0), y = math.floor(tonumber(req.y) or 0),
        duration_ms = math.floor((tonumber(req.duration) or 0.3) * 1000),
        dx = math.floor(tonumber(req.dx) or 0), dy = math.floor(tonumber(req.dy) or 0),
    })
    return true
end

function Auto.mouse_click_blank(arg1, kwargs)
    local req = map_call(arg1, kwargs, CLICK_BLANK_NAMES)
    local payload = { times = math.floor(tonumber(req.times) or 1) }
    local pt = to_point_array(req.coordinate)
    if pt then payload.coordinate = { math.floor(pt[1]), math.floor(pt[2]) } end
    call("mouse_click_blank", payload)
    return true
end

function Auto.mouse_to_blank(arg1, kwargs)
    local req = map_call(arg1, kwargs, { "coordinate", "move_back" })
    local payload = {}
    local pt = to_point_array(req.coordinate)
    if pt then payload.coordinate = { math.floor(pt[1]), math.floor(pt[2]) } end
    call("mouse_to_blank", payload)
    return true
end

function Auto.mouse_move(x, y)
    if type(x) == "table" then
        local pt = to_point_array(x)
        if pt then
            x, y = pt[1], pt[2]
        else
            x, y = x[1], x[2]
        end
    end
    call("mouse_move", { x = math.floor(tonumber(x) or 1), y = math.floor(tonumber(y) or 1) })
    return true
end

function Auto.mouse_drag_link(arg1, kwargs)
    local req = map_call(arg1, kwargs, DRAG_LINK_NAMES)
    local list = req.position or {}
    call("mouse_drag_link", {
        points = list,
        drag_ms = math.floor((tonumber(req.drag_time) or 0.1) * 1000),
    })
    return true
end

function Auto.mouse_scroll(direction)
    local v = call("mouse_scroll", { direction = math.floor(tonumber(direction) or -3) })
    return v ~= nil and is_true(v.ok)
end

function Auto.key_press(key)
    local v = call("key_press", { key = tostring(key) })
    return v ~= nil and is_true(v.pressed)
end

function Auto.input_text(text)
    call("input_text", { text = tostring(text or "") })
    return true
end

function Auto.check_game_running()
    -- AALC `utils.utils.check_game_running` checks the game process/window,
    -- not a screenshot; capture failures must not look like "game not running".
    local v = call("game_running", {})
    if v ~= nil and v.running ~= nil then
        return is_true(v.running)
    end
    v = call("screenshot", { interval_ms = 0 })
    return v ~= nil and is_true(v.ok)
end

function Auto.kill_game_native()
    call("kill_game", {})
end

function Auto.launch(url)
    call("launch", { url = url })
end

function Auto.save_frame(path)
    call("save_frame", { path = path })
end

function Auto.clear_img_cache()
    M._bbox_cache = {}
    call("clear_img_cache", {})
end
function Auto.init_input() call("set_input_mode", { background = true }) end
function Auto.suspend_interactions()
    call("suspend_interactions", {})
end
function Auto.resume_interactions()
    call("resume_interactions", {})
end

-- `auto` object compatibility surface (dot-callable with Python positional arrays or kwargs).

local auto = {}

auto.mouse_click = Auto.mouse_click
auto.mouse_action_with_pos = Auto.mouse_action_with_pos
auto.mouse_drag = Auto.mouse_drag
auto.mouse_drag_down = Auto.mouse_drag_down
auto.mouse_swipe_for_scroll = Auto.mouse_swipe_for_scroll
auto.mouse_swipe_for_team_scroll = Auto.mouse_swipe_for_team_scroll
auto.mouse_click_blank = Auto.mouse_click_blank
auto.mouse_to_blank = Auto.mouse_to_blank
auto.mouse_move = Auto.mouse_move
auto.mouse_drag_link = Auto.mouse_drag_link
auto.mouse_scroll = Auto.mouse_scroll
auto.key_press = Auto.key_press
auto.input_text = Auto.input_text
auto.find_text_element = Auto.find_text_element
auto.find_language_text = Auto.find_language_text
auto.get_text_from_screenshot = Auto.get_text_from_screenshot
auto.find_regions_by_color = Auto.find_regions_by_color
auto.get_template_position = Auto.get_template_position
auto.get_screenshot_crop = Auto.get_screenshot_crop
auto.find_feature_element = Auto.find_feature_element
auto.wall_s = Auto.wall_s
auto.get_hwnd = Auto.get_hwnd
auto.black_out_red = Auto.black_out_red
auto.find_enemy_skills = Auto.find_enemy_skills
auto.retry_monitor_start = Auto.retry_monitor_start
auto.retry_monitor_stop = Auto.retry_monitor_stop
auto.suspend_interactions = Auto.suspend_interactions
auto.resume_interactions = Auto.resume_interactions
auto.get_theme_pack_config = Auto.get_theme_pack_config

function auto.find_element(arg1, kwargs) return Auto.find_element(arg1, kwargs) end
function auto.click_element(arg1, kwargs) return Auto.click_element(arg1, kwargs) end
function auto.take_screenshot(arg1, kw) return Auto.take_screenshot(arg1, kw) end
function auto.get_restore_time() return nil end
function auto.clear_img_cache() Auto.clear_img_cache() end
function auto.init_input() Auto.init_input() end
function auto.screenshot() return make_img(nil, true) end

-- Export `auto` methods onto module table `M` so `local auto = _amod; py.mcall(auto, "key_press", ...)`
-- and `auto.mouse_action_with_pos(...)` work in all transpiled modules.
for k, v in pairs(auto) do
    if M[k] == nil then
        M[k] = v
    end
end
M.auto = auto

-- IPC-friendly direct helpers
M.find_element = function(target, find_type, threshold, my_crop, model, take_screenshot)
    return Auto.find_element({
        target = target, find_type = find_type or "image",
        threshold = threshold or 0.8, my_crop = my_crop, model = model,
        take_screenshot = take_screenshot == true,
    })
end
M.click_element = function(target, threshold, my_crop, model, take_screenshot)
    return Auto.click_element({ target = target, threshold = threshold, my_crop = my_crop, model = model, take_screenshot = take_screenshot == true })
end
M.sleep = M.sleep
M.now_s = now_s
M.json = json

function Auto.threshold_img(img, threshold)
    local crop = (type(img) == "table") and img.crop or nil
    return { false, { __img = true, crop = crop, threshold = threshold, det_rec = true } }
end

-- Merge pure-Lua helpers onto the global `Auto` table while keeping the bridge
-- primitives (`_rpc`, `_rpc_raw`, `now_ms`, `now_s`, `sleep`, `cancelled`) intact.
do
    local g = rawget(_G, "Auto")
    if type(g) ~= "table" then
        g = {}
        rawset(_G, "Auto", g)
    end
    if type(g._rpc) ~= "function" and type(raw_rpc) == "function" then g._rpc = raw_rpc end
    -- Bridge compatibility: neo_task_runner.lua calls `Auto._rpc({ op = ... })` with ONE table arg and
    -- expects a decoded Lua table back, whereas lua_engine's `Auto._rpc` is `__rpc(op, args)` (string op).
    -- Wrap global Auto._rpc so BOTH conventions work safely.
    do
        local existing_rpc = g._rpc
        if type(existing_rpc) == "function" then
            local adapter = function(a, b, ...)
                if type(a) == "table" and b == nil and type(a.op) == "string" then
                    local op = a.op
                    local rest = {}
                    for k, v in pairs(a) do if k ~= "op" then rest[k] = v end end
                    local rc, s = raw_rpc(op, encode_safe(rest))
                    if rc ~= 0 then return { ok = false, cancelled = (rc == -9), code = rc } end
                    if type(s) == "table" then return s end
                    if type(s) == "string" and s ~= "" then
                        local ok, v = pcall(json.decode, s)
                        if ok and v ~= nil then return v end
                    end
                    return { ok = true }
                end
                return existing_rpc(a, b, ...)
            end
            -- Preserve `rawget(_G,"Auto")._rpc` pointer used in our own module: `raw_rpc` local is already saved above,
            -- so our own `call()` continues using raw string mode via `raw_rpc`.
            pcall(function() g._rpc = adapter end)
            if g._rpc ~= adapter then
                -- `g` might have metatable __newindex protection; try rawset (still safe in pre-bundled shared module).
                rawset(g, "_rpc", adapter)
            end
        end
    end
    if type(g.now_s) ~= "function" then g.now_s = function() return now_s() end end
    if type(g.now_ms) ~= "function" then g.now_ms = function() return now_ms() end end
    if type(g.sleep) ~= "function" then
        g.sleep = function(sec) M.sleep(sec) end
    end
    for k, v in pairs(Auto) do
        if g[k] == nil and type(v) == "function" then
            g[k] = v
        end
    end
    if type(g.log) ~= "function" then
        g.log = function(a, b, ...) M.log(a, b, ...) end
    end
    rawset(_G, "cfg", type(rawget(_G, "cfg")) == "table" and rawget(_G, "cfg") or cfg_obj or {})
end

return M
