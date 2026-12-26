-- in_shop/fuse_system.lua: Shop:fuse_system_gifts.
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local K = require("shared.mirror.mirror_const")
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local RestartGame = core.RestartGame

function Shop:fuse_system_gifts()
    -- 合成体系饰品
    Auto.set_model("clam")
    log.debug("开始执行体系饰品合成模块")

    -- 获取合成结果
    local system_gifts = {}
    for _, gift in ipairs(K.fusion_result) do
        local path_parts = util.split(gift, "/")
        local gift_name = path_parts[#path_parts]
        local g = util.split(gift_name, "_")
        if g[1] == self.system then
            system_gifts[#system_gifts + 1] = gift
        end
    end

    self:enter_fuse()

    while true do
        local list_block = Auto.find_element("mirror/shop/gifts_list_block.png", { take_screenshot = true })
        if list_block then
            Auto.mouse_drag({ list_block[1], list_block[2] }, { drag_time = 1, dy = -500 })
        end
        local points = Auto.find_element("mirror/shop/fuse_label.png", {
            find_type = "image_with_multiple_targets",
            threshold = 0.85,
            take_screenshot = true,
        })
        if #points < 2 then
            Auto.mouse_click_blank({ times = 3 })
            return
        end

        util.sort_inplace(points, function(c) return { c[2], c[1] } end)

        local dividing_line = points[#points][2]

        local fusion = false
        local fusion_gift = nil
        -- 如果找到能合成的公式饰品，则合成
        for _, gift in ipairs(system_gifts) do
            local pos = Auto.find_element(gift)
            if pos and pos[2] <= dividing_line then
                Auto.mouse_click({ pos[1], pos[2] })
                fusion = true
                local gift_parts = util.split(gift, "_")
                fusion_gift = gift_parts[#gift_parts]
                break
            end
        end

        local fusion_pos = {}
        if not fusion then
            local all_system_gift = Auto.find_element(
                "mirror/shop/enhance_gifts/" .. self.system .. ".png",
                { find_type = "image_with_multiple_targets", take_screenshot = true }
            )
            if #all_system_gift > 0 then
                for _, g in ipairs(all_system_gift) do
                    if g[2] < dividing_line then
                        fusion_pos[#fusion_pos + 1] = g
                    end
                end
            end
            if #fusion_pos == 0 then
                Auto.mouse_click_blank({ times = 3 })
                return
            else
                fusion = true
            end
        end

        if #fusion_pos > 0 and fusion_gift == nil then
            local pos = table.remove(fusion_pos, 1)
            Auto.mouse_click({ pos[1], pos[2] })
        end

        local chance = 5
        while fusion do
            if Auto.take_screenshot() ~= nil then
                if chance < 0 then
                    if #fusion_pos > 0 then
                        local pos = table.remove(fusion_pos, 1)
                        Auto.mouse_click({ pos[1], pos[2] })
                        chance = 5
                    else
                        Auto.mouse_click_blank({ times = 3 })
                        return
                    end
                else
                    retry_mod.retry()
                    chance = chance - 1
                end

                Auto.mouse_to_blank()

                if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
                    break
                end

                if not Auto.click_element("mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png", { model = "normal" })
                    and retry_mod.retry() == false
                then
                    error(RestartGame, 0)
                end
            end
        end

        if fusion then
            local msg = "成功合成" .. tostring(self.system) .. "体系的公式饰品" .. (fusion_gift or "")
            log.debug(msg)
        end
    end
end
