-- get_floor.lua: identify the current mirror dungeon floor from the floor band badges.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

local FLOOR_BAND_ROI = { 760, 495, 1860, 590 }
local FLOOR_CLEAR_MIN_AREA = 300
local THEME_PACK_TITLE_RATIO = { 0.32, 0.11, 0.68, 0.22 }

local function clear_badge_mask()
    return { r_min = 190, rg_diff_min = 60, g_max = 255, b_max = 255, close_size = 3, close_iter = 2 }
end

local function ocr_to_text(res)
    if type(res) == "table" then
        local parts = res.txts or res
        if type(parts) == "table" then
            local buf = {}
            for i = 1, #parts do buf[i] = tostring(parts[i]) end
            return table.concat(buf, " ")
        end
    elseif type(res) == "string" then
        return res
    end
    return ""
end

local function parse_floor_title(text)
    local ascii = util.to_ascii_digits(tostring(text or ""))
    local n_str = string.match(ascii, "(%d+)%s*层")
        or string.match(ascii, "(%d+)%s*層")
        or string.match(ascii, "(%d+)%s*층")
        or string.match(string.lower(ascii), "floor%s*(%d+)")
    if not n_str or #n_str > 2 then return nil end
    local n = tonumber(n_str)
    if n and n >= 1 and n <= 15 then
        return math.floor(n)
    end
    return nil
end

local function read_floor_from_title()
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local crop = {
        math.floor(w * THEME_PACK_TITLE_RATIO[1]),
        math.floor(h * THEME_PACK_TITLE_RATIO[2]),
        math.ceil(w * THEME_PACK_TITLE_RATIO[3]),
        math.ceil(h * THEME_PACK_TITLE_RATIO[4]),
    }
    local attempts = {}
    if type(Auto.ocr_canvas) == "function" then
        attempts[#attempts + 1] = function() return Auto.ocr_canvas({ crop = crop, invert = false }) end
    end
    if type(Auto.get_text_from_screenshot) == "function" then
        attempts[#attempts + 1] = function() return Auto.get_text_from_screenshot(crop, { only_text = true }) end
    end
    for _, fn in ipairs(attempts) do
        local ok, res = pcall(fn)
        if not ok then
            if util.is_cancel(res) then error(res, 0) end
        else
            local text = ocr_to_text(res)
            local floor = parse_floor_title(text)
            if floor ~= nil then
                return floor, text
            end
        end
    end
    return nil, ""
end

local function get_floor(previous_floor, setting_assets)
    if previous_floor == nil then previous_floor = 0 end
    if setting_assets == nil then setting_assets = "mirror/road_in_mir/setting_assets.png" end
    local current_floor = 0

    -- Fast path on theme-pack selection screen: OCR top-center title ("选择1层主题卡包" / "Floor 1") with zero clicks.
    if setting_assets == "mirror/theme_pack/theme_pack_setting_assets.png" then
        local title_floor, title_text = read_floor_from_title()
        if title_floor == nil then
            Auto.sleep(0.25)
            Auto.take_screenshot()
            title_floor, title_text = read_floor_from_title()
        end
        if title_floor ~= nil then
            if title_floor ~= previous_floor + 1 then
                log.info("楼层识别异常：上一层为 " .. tostring(previous_floor) .. "，预计当前为 " .. tostring(previous_floor + 1) .. "，实际识别为 " .. tostring(title_floor) .. "，使用识别结果继续")
                -- @debug-begin
                if type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("ocr", "floor_anom_title", nil, { prev = previous_floor, expect = previous_floor + 1, got = title_floor, text = title_text }, title_floor)
                end
                -- @debug-end
            end
            log.info(string.format("楼层识别结果(标题OCR): 当前为第%d层 text='%s'", title_floor, title_text))
            return title_floor
        end
        log.info("标题OCR未识别到楼层，回退设置菜单红菱形计数")
    end

    local setting_button = Auto.find_element(setting_assets, { take_screenshot = true })
    if setting_button then
        Auto.mouse_action_with_pos(setting_button)
        local menu_open = util.poll_until(Auto, function()
            return Auto.find_element("mirror/road_in_mir/to_window_assets.png", { threshold = 0.75 })
        end, 1.0, 0.15)
        if menu_open then
            local clear_regions = Auto.find_regions_by_color(FLOOR_BAND_ROI, {
                min_area = FLOOR_CLEAR_MIN_AREA,
                min_dist = 80,
                mask_fn = clear_badge_mask,
            })
            if clear_regions ~= nil then
                current_floor = #clear_regions + 1
                if current_floor ~= previous_floor + 1 then
                    log.info("楼层识别异常：上一层为 " .. tostring(previous_floor) .. "，预计当前为 " .. tostring(previous_floor + 1) .. "，实际识别为 " .. tostring(current_floor) .. "，使用识别结果继续")
                    -- @debug-begin
                    if type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "floor_anom_badge", nil, { prev = previous_floor, expect = previous_floor + 1, got = current_floor }, current_floor)
                    end
                    -- @debug-end
                end
            end
        end
        Auto.mouse_click_blank({ times = 1 })
        util.poll_until(Auto, function()
            return not Auto.find_element("mirror/road_in_mir/to_window_assets.png", { threshold = 0.75 })
        end, 1.0, 0.15)
    end
    if current_floor == 0 then
        log.error("楼层识别异常：未能确认当前楼层，标记为 0（未知）")
    else
        log.info("楼层识别结果：当前为第" .. tostring(current_floor) .. "层")
    end
    return current_floor
end

M.FLOOR_BAND_ROI = FLOOR_BAND_ROI
M.FLOOR_CLEAR_MIN_AREA = FLOOR_CLEAR_MIN_AREA
M.THEME_PACK_TITLE_RATIO = THEME_PACK_TITLE_RATIO
M.clear_badge_mask = clear_badge_mask
M.parse_floor_title = parse_floor_title
M.read_floor_from_title = read_floor_from_title
M.get_floor = get_floor

return M
