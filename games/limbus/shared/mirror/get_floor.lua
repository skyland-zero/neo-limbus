-- get_floor.lua: identify the current mirror dungeon floor from the floor band badges.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj

local M = {}

local FLOOR_BAND_ROI = { 760, 495, 1860, 590 }
local FLOOR_CLEAR_MIN_AREA = 300

local function clear_badge_mask()
    return { r_min = 190, rg_diff_min = 60, g_max = 255, b_max = 255, close_size = 3, close_iter = 2 }
end

local function get_floor(previous_floor, setting_assets)
    if previous_floor == nil then previous_floor = 0 end
    if setting_assets == nil then setting_assets = "mirror/road_in_mir/setting_assets.png" end
    local current_floor = 0
    local setting_button = Auto.find_element(setting_assets, { take_screenshot = true })
    if setting_button then
        Auto.mouse_action_with_pos(setting_button)
        Auto.sleep(1)
        if Auto.find_element("mirror/road_in_mir/to_window_assets.png", { threshold = 0.75, take_screenshot = true }) then
            local clear_regions = Auto.find_regions_by_color(FLOOR_BAND_ROI, {
                min_area = FLOOR_CLEAR_MIN_AREA,
                min_dist = 80,
                mask_fn = clear_badge_mask,
            })
            if clear_regions ~= nil then
                current_floor = #clear_regions + 1
                if current_floor ~= previous_floor + 1 then
                    log.info("楼层识别异常：上一层为 " .. tostring(previous_floor) .. "，预计当前为 " .. tostring(previous_floor + 1) .. "，实际识别为 " .. tostring(current_floor) .. "，使用识别结果继续")
                end
            end
        end
        Auto.mouse_click_blank({ times = 1 })
        Auto.sleep(1)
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
M.clear_badge_mask = clear_badge_mask
M.get_floor = get_floor

return M
