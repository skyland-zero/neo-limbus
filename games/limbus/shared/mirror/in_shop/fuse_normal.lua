-- in_shop/fuse_normal.lua: Shop:fuse_useless_gifts.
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
local in_list = core.in_list
local is_enabled = core.is_enabled

function Shop:fuse_useless_gifts()
    -- 合成无用饰品
    local scale = cfg.set_win_size / 1440

    local function protect_coordinates(my_gift_list, coordinates, threshold)
        -- 将需要保护的坐标移除出列表
        if threshold == nil then threshold = 50 end
        local i = 1
        while i <= #my_gift_list do
            local position = my_gift_list[i]
            if math.abs(position[1] - 50 - coordinates[1]) <= threshold * scale
                and math.abs(position[2] - 50 - coordinates[2]) <= threshold * scale then
                local idx = core.list_index_of(my_gift_list, position)
                if idx ~= nil then
                    table.remove(my_gift_list, idx)
                end
            end
            i = i + 1
        end
        return my_gift_list
    end

    local function processing_coordinates(my_gift_list)
        -- 将列表从左上到右下排序，然后去重
        local sorted_list = util.sorted(my_gift_list, function(x) return { x[2], x[1] } end)

        local unique_list = {}
        for _, coord in ipairs(sorted_list) do
            local duplicate = false
            for _, x in ipairs(unique_list) do
                if math.abs(coord[1] - x[1]) <= 40 * scale and math.abs(coord[2] - x[2]) <= 40 * scale then
                    duplicate = true
                    break
                end
            end
            if not duplicate then
                unique_list[#unique_list + 1] = coord
            end
        end

        -- 如果激活激进模式，则过滤第一行的饰品
        if self.fuse_aggressive_switch then
            local filtered = {}
            for _, items in ipairs(unique_list) do
                if items[2] >= self.the_first_line_position then
                    filtered[#filtered + 1] = items
                end
            end
            unique_list = filtered
        end

        return unique_list
    end

    log.debug("开始执行普通合成模块")
    local block = true
    local any_fused = false

    local function loop_iteration()
        Auto.mouse_to_blank()
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        local fuse = false
        local select_gifts = false
        local gift_list = {}

        -- 获取无用饰品列表
        for _, commodity in ipairs(K.must_be_abandoned) do
            -- Upstream still calls find_element even when skipping white_gossypium for bleed.
            local item = Auto.find_element(commodity, { find_type = "image_with_multiple_targets" })
            local skip = string.find(commodity, "white_gossypium", 1, true) ~= nil
                and in_list(self.shop_sell_list, "bleed")
            if not skip and item and #item > 0 then
                if type(item[1]) == "table" then
                    for _, g in ipairs(item) do
                        gift_list[#gift_list + 1] = { g[1], g[2] }
                    end
                else
                    gift_list[#gift_list + 1] = { item[1], item[2] }
                end
            end
        end
        for _, sell_system in ipairs(self.shop_sell_list) do
            local my_sell_system = "mirror/shop/enhance_gifts/" .. sell_system .. ".png"
            local gift = Auto.find_element(my_sell_system, { find_type = "image_with_multiple_targets" })
            if gift and #gift > 0 then
                if type(gift[1]) == "table" then
                    log.debug("识别到" .. tostring(#gift) .. "个" .. sell_system .. "饰品")
                    for _, g in ipairs(gift) do
                        gift_list[#gift_list + 1] = { g[1], g[2] }
                    end
                else
                    log.debug("识别到1个" .. sell_system .. "饰品")
                    gift_list[#gift_list + 1] = { gift[1], gift[2] }
                end
            end
        end
        -- 对饰品位置列表进行排序、去重处理
        local my_list = processing_coordinates(gift_list)
        -- @debug-begin
        log.debug(string.format(
            "[shop:fuse_norm:dbg] raw=%d unique=%d aggressive=%s first_line_y=%s",
            #gift_list, #my_list, tostring(self.fuse_aggressive_switch), tostring(self.the_first_line_position)
        ))
        -- @debug-end

        if is_enabled(self.second_system) and is_enabled(self.second_system_action[1]) then
            local protect_gift = Auto.find_element(
                "mirror/shop/level_IV_gifts/" .. self.second_system_select .. "_level_IV.png"
            )
            if protect_gift then
                -- @debug-begin
                local _dbg_before = #my_list
                -- @debug-end
                my_list = protect_coordinates(my_list, protect_gift)
                -- @debug-begin
                log.debug(string.format("[shop:fuse_norm:dbg] protected_second_IV removed=%d", _dbg_before - #my_list))
                -- @debug-end
            end
        end

        -- 选择3样无用饰品，不足则退出合成
        if #my_list <= 2 then
            if block == false then
                local msg = "饰品舍弃列表数量不足，结束合成"
                log.debug(msg)
                return "return"
            end
        else
            for sequence = 1, 3 do
                local gift_position = my_list[sequence]
                if gift_position == nil then
                    log.debug("饰品舍弃列表已经没有第" .. tostring(sequence) .. "项了")
                else
                    log.debug(string.format("[shop:fuse_norm:dbg] select #%d=(%.0f,%.0f)", sequence, gift_position[1], gift_position[2]))
                    Auto.mouse_click({ gift_position[1], gift_position[2] })
                    Auto.sleep(0.18)
                end
            end
            select_gifts = true
        end

        if select_gifts then
            local loop_times = 15
            local fuse_IV = false
            while true do
                Auto.mouse_to_blank()
                if Auto.take_screenshot() ~= nil then
                    if loop_times < 0 then
                        break
                    end
                    loop_times = loop_times - 1

                    if Auto.find_element("mirror/shop/fusion_level_IV_gift_assets.png", { threshold = 0.9 })
                        and Auto.find_element("mirror/shop/fuse_90%_assets.png") then
                        fuse_IV = true
                    end

                    local confirm_pos = Auto.find_element(
                        "mirror/road_in_mir/ego_gift_get_confirm_assets.png"
                    )
                    if confirm_pos then
                        if fuse_IV then
                            -- @debug-begin
                            if type(Auto.debug_capture) == "function" then
                                Auto.debug_capture("ocr", "ocr_need_fuse_res", nil, { slot = "fuse_normal_res", sys = tostring(self.system) }, self.current_floor)
                            end
                            -- @debug-end
                            if not Auto.find_language_text({ "残片", "罪孽" }, { "fragment", "corrosion", "resources" }) then
                                if Auto.find_language_text(K.system_cn_zh[self.system], self.system) then
                                    self.fuse_IV = true
                                    self.fuse_aggressive_switch = false
                                    log.info("合成四级，切换到非激进模式")
                                end
                            end
                            fuse = true
                            Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png")
                            Auto.sleep(0.3)
                            Auto.click_element(
                                "mirror/road_in_mir/ego_gift_get_confirm_assets.png",
                                { take_screenshot = true }
                            )
                            break
                        else
                            if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
                                fuse = true
                                Auto.sleep(0.3)
                                Auto.click_element(
                                    "mirror/road_in_mir/ego_gift_get_confirm_assets.png",
                                    { take_screenshot = true }
                                )
                                break
                            end
                        end
                    end

                    if not Auto.click_element("mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png", { model = "normal" })
                        and not Auto.click_element("mirror/shop/fuse_ego_gift_assets.png")
                        and retry_mod.retry() == false
                    then
                        error(RestartGame, 0)
                    end
                end
            end
        end

        if fuse then
            any_fused = true
            Auto.click_element("mirror/shop/fuse_ego_gift_assets.png", { take_screenshot = true })
            return "continue"
        end

        while Auto.take_screenshot() == nil do end
        local list_block = Auto.find_element("mirror/shop/gifts_list_block.png")
        if list_block ~= nil and block then
            block = false
            Auto.mouse_drag({ list_block[1], list_block[2] }, { drag_time = 0.45, dy = 500 })
            return "continue"
        end

        Auto.mouse_click_blank({ times = 1 })
        return "break"
    end

    while true do
        local action = loop_iteration()
        if action == "break" then
            break
        elseif action == "return" then
            return any_fused
        end
    end

    if retry_mod.retry() == false then
        error(RestartGame, 0)
    end
    return any_fused
end
