-- mirror/observe.lua: observe EGO gift selection flow.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local K = require("shared.mirror.mirror_const")

local M = {}


local function select_observe_ego_gift(self)
    -- 观测EGO饰品选择
    log.debug("开始选择观测EGO饰品")
    Auto.set_model("clam")

    local my_scale = cfg.set_win_size / 1440
    local gift_box
    local gift_level, gift_row, gift_col

    local function _select_gift(level_p)
        local first_gift = { level_p[1], level_p[2] + 80 * my_scale }
        local select_gift_point = {
            first_gift[1] + (gift_col - 1) * 165 * my_scale,
            first_gift[2] + (gift_row - 1) * 160 * my_scale,
        }
        if select_gift_point[2] < gift_box[4] then
            Auto.mouse_click({ select_gift_point[1], select_gift_point[2] })
        else
            local step_size = 300 * my_scale
            local height = step_size
            local result
            if select_gift_point[2] - gift_box[4] > step_size then
                height = select_gift_point[2] - gift_box[4]
                result = {}
                local whole = math.floor(height / step_size)
                for _ = 1, whole do
                    result[#result + 1] = step_size
                end
                local rem = math.floor(height % step_size)
                if rem > 0 then
                    result[#result + 1] = rem
                end
            else
                result = { step_size }
            end
            for _, s in ipairs(result) do
                Auto.mouse_drag({
                    gift_box[3] - 100 * my_scale,
                    gift_box[4] - 100 * my_scale,
                }, {
                    dy = -s,
                    drag_time = 1.5,
                })
                Auto.sleep(1.5)
            end
            Auto.mouse_click({ select_gift_point[1], select_gift_point[2] - height })
        end
    end

    local first_point = nil
    local second_point = nil
    for _ = 1, 3 do
        if first_point and second_point then
            break
        end
        if not second_point then
            local point = Auto.find_element("mirror/road_to_mir/observe_ego_gift/bleed.png", {
                my_crop = self.observe_bbox,
                take_screenshot = true,
            })
            if point then
                second_point = point
                Auto.mouse_click({ point[1], point[2] })
                Auto.sleep(0.5)
            end
        end
        if not first_point then
            local point = Auto.find_element("mirror/road_to_mir/observe_ego_gift/burn.png", {
                my_crop = self.observe_bbox,
                take_screenshot = true,
            })
            if point then
                first_point = point
                Auto.mouse_click({ point[1], point[2] })
                Auto.sleep(0.5)
            end
        end
    end

    if not first_point or not second_point then
        return
    end

    -- 体系之间的间距
    local system_distance = second_point[1] - first_point[1]

    gift_box = Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/gift_box_bbox.png")

    local function select_one_gift(gift_id)
        -- 从文件名推断体系，如 "bleed_3_3_7" -> "bleed"
        local file_system = string.match(tostring(gift_id), "^([a-z]+)_")
        if not file_system then
            log.warning("无法解析饰品体系：" .. tostring(gift_id) .. "，跳过")
            return
        end
        local parts = util.split(tostring(gift_id), "_")
        local gift_information = {}
        for i = 2, #parts do
            gift_information[#gift_information + 1] = parts[i]
        end
        gift_level = util.to_int(gift_information[1])
        gift_row = util.to_int(gift_information[2]) -- 所在行
        gift_col = util.to_int(gift_information[3]) -- 所在列

        -- 选择体系
        local system_index
        if file_system == "general" then
            system_index = 10
        else
            for k = 1, #K.observe_system do
                if K.observe_system[k] == file_system then
                    system_index = k - 1
                    break
                end
            end
        if system_index == nil then
            error("unknown observe system: " .. tostring(file_system), 0)
        end
        end

        -- 选择体系，先点一下其他体系，再点回来，重置页面
        Auto.mouse_click({ first_point[1], first_point[2] })
        Auto.sleep(0.5)
        Auto.mouse_click({ second_point[1], second_point[2] })
        Auto.sleep(0.5)
        Auto.mouse_click({ first_point[1] + system_distance * system_index, first_point[2] })
        Auto.sleep(0.5)

        local level_asset = "mirror/road_to_mir/observe_ego_gift/Level_"
            .. string.rep("I", math.max(0, gift_level))
            .. ".png"
        local level_point = Auto.find_element(level_asset, { threshold = 0.85, take_screenshot = true })
        if level_point then
            _select_gift(level_point)
        else
            level_point = nil
            for _ = 1, 5 do
                Auto.mouse_drag({
                    gift_box[3] - 100 * my_scale,
                    gift_box[4] - 100 * my_scale,
                }, {
                    dy = -((gift_box[4] - gift_box[2]) / 2),
                    drag_time = 1.5,
                })
                local p = Auto.find_element(level_asset, { threshold = 0.85, take_screenshot = true })
                if p then
                    level_point = p
                    break
                end
            end
            if level_point == nil then
                return
            end
            _select_gift(level_point)
            Auto.sleep(0.5)
        end
    end

    -- 选择观测饰品
    for _, gift_id in ipairs(self.observe_ego_gift_selected or {}) do
        select_one_gift(gift_id)
    end

    -- 观测饰品选择完毕
    for _ = 1, 5 do
        local bbox = Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/select_gift_bbox.png")
        local ocr_result = Auto.find_language_text("选择", "select", bbox)
        if ocr_result ~= false and ocr_result ~= nil then
            Auto.mouse_click({ (bbox[1] + bbox[3]) / 2, (bbox[2] + bbox[4]) / 2 })
            Auto.sleep(1)
            if Auto.click_element("mirror/shop/leave_shop_confirm_assets.png", { take_screenshot = true }) then
                break
            end
        end
    end
    for _ = 1, 5 do
        Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png", { take_screenshot = true })
    end

    for _ = 1, 3 do
        local bbox = Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/reject_gift_bbox.png")
        local ocr_result = Auto.find_language_text("拒绝", "reject", bbox)
        if ocr_result ~= false and ocr_result ~= nil then
            Auto.mouse_click({ (bbox[1] + bbox[3]) / 2, (bbox[2] + bbox[4]) / 2 })
            Auto.sleep(1)
            if Auto.click_element("mirror/shop/leave_shop_confirm_assets.png", { take_screenshot = true }) then
                return
            end
        end
    end
end
M.select_observe_ego_gift = select_observe_ego_gift

return M
