-- in_shop/fuse_aggressive.lua: Shop:fuse_useless_gifts_aggressive.
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg = require("shared.runtime.limbus_cfg").cfg
local K = require("shared.mirror.mirror_const")
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local RestartGame = core.RestartGame
local is_enabled = core.is_enabled

function Shop:fuse_useless_gifts_aggressive()
    -- 合成无用饰品_激进版
    local scale = cfg.set_win_size / 1440

    local function processing_coordinates(my_gift_list, coordinates, threshold)
        -- 将需要保护的坐标移除出列表
        if threshold == nil then threshold = 50 end
        local i = 1
        while i <= #my_gift_list do
            local position = my_gift_list[i]
            if math.abs(position[1] - coordinates[1]) <= threshold * scale
                and math.abs(position[2] - coordinates[2]) <= threshold * scale then
                local idx = core.list_index_of(my_gift_list, position)
                if idx ~= nil then
                    table.remove(my_gift_list, idx)
                end
            end
            i = i + 1
        end
        return my_gift_list
    end

    if Auto.find_element(
        "mirror/shop/level_IV_gifts/" .. self.system .. "_level_IV.png",
        { threshold = 0.75 }
    ) then
        self:after_fuse_IV()
        if self.fuse_aggressive_switch == false then
            log.info("已有本体系四级饰品，切换到非激进模式")
            return
        end
    end

    if Auto.find_element(
        "mirror/shop/level_IV_gifts/" .. self.second_system_select .. "_level_IV.png"
    ) then
        if self.fuse_IV == true then
            self.fuse_switch = false
            self.fuse_aggressive_switch = false
            self.fuse_second_IV = true
            log.info("已有本体系、第二体系的四级饰品，切换到出售模式")
            return
        end
    end

    log.debug("开始执行激进合成模块")

    local function loop_iteration()
        Auto.mouse_to_blank()
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        local fuse = false
        local gift_list = {}

        local points = Auto.find_element("mirror/shop/fuse_label.png", {
            find_type = "image_with_multiple_targets",
            threshold = 0.9,
        })
        util.sort_inplace(points, function(c) return { c[2], c[1] } end)

        local gift
        if #points >= 1 then
            gift = points[#points]
        else
            return "return"
        end
        if gift then
            local first_gift = { gift[1] + 95 * scale, gift[2] + 135 * scale }
            if self.the_first_line_position == nil then
                self.the_first_line_position = first_gift[2] + 100 * scale
            end
            for i = 1, 10 do
                local idx0 = i - 1
                gift_list[#gift_list + 1] = {
                    first_gift[1] + 190 * (idx0 % 5) * scale,
                    first_gift[2] + 190 * math.floor(idx0 / 5) * scale,
                }
            end
        else
            return "return"
        end

        local protect_list = {
            "mirror/shop/level_IV_gifts/lunar_memory.png",
            "mirror/shop/level_IV_gifts/" .. self.system .. "_level_IV.png",
            "mirror/shop/must_be_abandoned/leave2_vestige2.png",
            "mirror/shop/must_be_abandoned/leave3_vestige.png",
        }
        if is_enabled(self.second_system) and is_enabled(self.second_system_action[1]) then
            protect_list[#protect_list + 1] = "mirror/shop/level_IV_gifts/" .. self.second_system_select .. "_level_IV.png"
        end

        for _, protect_gift in ipairs(protect_list) do
            local protect_coordinates = Auto.find_element(protect_gift, { threshold = 0.7 })
            if protect_coordinates then
                gift_list = processing_coordinates(gift_list, protect_coordinates)
            end
        end

        if is_enabled(self.aggressive_save_systems) then
            local protect_coord = {}
            for _, coord in ipairs(gift_list) do
                local system_bbox = {
                    coord[1],
                    coord[2],
                    coord[1] + 100 * scale,
                    coord[2] + 100 * scale,
                }
                if Auto.find_element("mirror/shop/enhance_gifts/" .. self.system .. ".png", { my_crop = system_bbox }) then
                    protect_coord[#protect_coord + 1] = coord
                end
            end
            for _, coord in ipairs(protect_coord) do
                gift_list = processing_coordinates(gift_list, coord)
            end
        end

        -- 直到合成概率90%
        for _, coord in ipairs(gift_list) do
            Auto.mouse_click({ coord[1], coord[2] })
            if Auto.find_element(
                "mirror/shop/fuse_90%_assets.png",
                { threshold = 0.97, take_screenshot = true }
            ) then
                break
            end
        end

        -- 如果无法合成四级，或可用饰品不足三个，则退出此次合成
        -- (reuse the frame captured by the last coord probe; no extra 200ms screenshot wait)
        if not Auto.find_element("mirror/shop/fuse_90%_assets.png") then
            return "return"
        end
        if not Auto.find_element("mirror/shop/fusion_level_IV_gift_assets.png", { threshold = 0.9 }) then
            return "return"
        end

        local loop_times = 15
        local fuse_use_starlight_chance = 5
        local logged_no_starlight_fuse = false
        while true do
            Auto.mouse_to_blank()
            if Auto.take_screenshot() ~= nil then
                local ego_gift_get_confirm = Auto.find_element(
                    "mirror/road_in_mir/ego_gift_get_confirm_assets.png"
                )
                if ego_gift_get_confirm then
                    -- @debug-begin
                    if type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "ocr_need_fuse_res", nil, { slot = "fuse_aggr_res", sys = tostring(self.system) }, self.current_floor)
                    end
                    -- @debug-end
                    if Auto.find_language_text({ "残片", "罪孽" }, { "fragment", "corrosion", "resources" }) then
                        fuse = true
                    elseif Auto.find_language_text(K.system_cn_zh[self.system], self.system) then
                        self:after_fuse_IV()
                        fuse = false
                    end
                    Auto.mouse_click({ ego_gift_get_confirm[1], ego_gift_get_confirm[2] })
                    Auto.sleep(0.22)
                    Auto.click_element(
                        "mirror/road_in_mir/ego_gift_get_confirm_assets.png",
                        { take_screenshot = true }
                    )
                    break
                end

                if self.allow_starlight_fuse
                    and fuse_use_starlight_chance > 0
                    and Auto.click_element("mirror/shop/fuse_use_starlight_assets.png") then
                    fuse_use_starlight_chance = fuse_use_starlight_chance - 1
                    Auto.click_element(
                        "mirror/shop/fuse_use_starlight_confirm_assets.png",
                        { model = "normal", take_screenshot = true }
                    )
                elseif Auto.click_element(
                    "mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png",
                    { model = "normal" }
                ) then
                    if not self.allow_starlight_fuse and not logged_no_starlight_fuse then
                        logged_no_starlight_fuse = true
                        log.info("[shop:fuse_agg] 激进合成已禁用星光硬合 (allow_starlight_fuse=false)")
                    end
                    Auto.sleep(0.65)
                    if loop_times <= 0 then
                        break
                    end
                    loop_times = loop_times - 1
                elseif retry_mod.retry() == false then
                    error(RestartGame, 0)
                end
            end
        end

        if fuse then
            Auto.sleep(0.65)
            Auto.click_element("mirror/shop/fuse_ego_gift_assets.png", { take_screenshot = true })
            return "continue"
        end

        return "break"
    end

    while true do
        local action = loop_iteration()
        if action == "break" then
            break
        elseif action == "return" then
            return
        end
    end

    if retry_mod.retry() == false then
        error(RestartGame, 0)
    end
end
