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
    log.info("[shop:fuse_sys] 开始体系公式合成 (sys=" .. tostring(self.system) .. ")")
    local active_recipes = self:get_active_fusion_recipes(self.current_floor)
    if #active_recipes > 0 then
        local names = {}
        for i = 1, #active_recipes do
            names[i] = tostring(active_recipes[i].nameZh or active_recipes[i].id or "?")
        end
        log.info("[shop:fuse_sys] 当前层目标配方: " .. table.concat(names, ", "))
    end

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

    -- 若已在合成界面（例如刚结束普通合成），直接复用界面，避免退出后重复进出浪费 ~2.5s。
    local already_in_fuse = Auto.find_element("mirror/shop/fuse_label.png", {
        threshold = 0.85,
        take_screenshot = true,
    }) ~= nil
    log.info("[shop:fuse_sys] reused_ui=" .. tostring(already_in_fuse))
    if not already_in_fuse and self:enter_fuse() == false then
        log.warning("[shop:fuse_sys] 进入合成界面失败，跳过体系合成")
        return false
    end

    local max_iters = 8
    local iter = 0
    while iter < max_iters do
        iter = iter + 1
        local list_block = Auto.find_element("mirror/shop/gifts_list_block.png", { take_screenshot = true })
        if list_block then
            Auto.mouse_drag({ list_block[1], list_block[2] }, { drag_time = 0.45, dy = -500 })
        end
        local points = Auto.find_element("mirror/shop/fuse_label.png", {
            find_type = "image_with_multiple_targets",
            threshold = 0.85,
            take_screenshot = true,
        })
        if #points < 2 then
            log.info("[shop:fuse_sys] 可合成标签不足2个(" .. tostring(#points) .. ")，结束体系合成")
            Auto.mouse_click_blank({ times = 1 })
            return
        end

        util.sort_inplace(points, function(c) return { c[2], c[1] } end)

        local dividing_line = points[#points][2]
        -- @debug-begin
        local _dbg_fs_t0 = Auto.wall_s()
        log.debug(string.format("[shop:fuse_sys:dbg] iter=%d labels=%d dividing_line=%.0f", iter, #points, dividing_line))
        -- @debug-end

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
                log.debug("[shop:fuse_sys:dbg] dividing_line上方无可用体系饰品，退出")
                Auto.mouse_click_blank({ times = 1 })
                return
            else
                log.debug(string.format("[shop:fuse_sys:dbg] 无公式匹配，回退普通体系饰品 count=%d", #fusion_pos))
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
                        Auto.mouse_click_blank({ times = 1 })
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
            -- @debug-begin
            log.debug(string.format("[shop:fuse_sys:dbg] iter=%d chance_left=%d dt=%.2fs", iter, chance, Auto.wall_s() - _dbg_fs_t0))
            -- @debug-end
            local msg = "[shop:fuse_sys] 成功合成" .. tostring(self.system) .. "体系公式饰品 " .. tostring(fusion_gift or "")
            log.info(msg)
        end
    end
    if iter >= max_iters then
        log.warning("[shop:fuse_sys] 达到最大合成次数 " .. tostring(max_iters) .. "，强制退出")
        Auto.mouse_click_blank({ times = 1 })
    end
end
