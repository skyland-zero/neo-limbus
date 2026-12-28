-- in_shop/buy.lua: Shop:ego_gift_to_power_up and Shop:buy_gifts.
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

local function sort_points(points, complete, threshold)
    if complete == nil then complete = 0 end
    if threshold == nil then threshold = 40 end
    -- 第一步：先按 X 坐标排好（左右顺序）
    util.sort_inplace(points, function(p) return p[1] end)
    -- 第二步：按 Y 坐标“归一化”后排序（上下顺序）
    util.sort_inplace(points, function(p) return math.floor(p[2] / threshold) end)

    if complete > 0 then
        local out = {}
        local n = #points - complete
        for i = 1, n do
            out[i] = points[i]
        end
        return out
    end
    return points
end

local function re_sort_points(points)
    local commodity_every_line = 4
    local coins_point = Auto.find_element("mirror/shop/shop_coins_assets.png", { take_screenshot = true })
    local scale = cfg.set_win_size / 1440
    if not coins_point or #points == 0 then
        Auto.mouse_click_blank({ times = 3 })
        coins_point = Auto.find_element("mirror/shop/shop_coins_assets.png", { take_screenshot = true })
        if not coins_point or #points == 0 then
            return points
        end
    end
    local step = 300 * scale
    local first_grid_x = coins_point[1] + 150 * scale
    local new_points = {}
    for _, p in ipairs(points) do
        local orig_x, orig_y = p[1], p[2]

        -- 计算当前所在的列索引 (0, 1, 2, 3...)
        local col = util.round((orig_x - first_grid_x) / step)

        local new_x, new_y
        if col > 0 then
            -- 情况 A: 还在同行
            new_x = orig_x - step
            new_y = orig_y
        else
            -- 情况 B: 跨行移动 (col == 0)
            new_x = orig_x + (commodity_every_line - 1) * step
            new_y = orig_y - step
        end

        new_points[#new_points + 1] = { new_x, new_y }
    end

    return new_points
end

function Shop:ego_gift_to_power_up()
    local loop_count = 18
    Auto.set_model("clam")
    Auto.mouse_to_blank()
    while true do
        -- 自动截图
        if Auto.take_screenshot() ~= nil then
            if Auto.click_element("mirror/shop/power_up_assets.png") then
                Auto.mouse_to_blank()
                Auto.sleep(0.22)
                if Auto.click_element("mirror/shop/power_up_confirm_assets.png", { take_screenshot = true }) == false then
                    return true
                end
                Auto.sleep(0.8)
                if retry_mod.retry() == false then
                    error(RestartGame, 0)
                end
            end
            if Auto.find_element("mirror/shop/power_up_confirm_assets.png") then
                return false
            end
            -- 经费不足时确认按钮为灰色禁用态，适度放宽阈值尽快退出避免空转
            if loop_count < 15 and Auto.find_element("mirror/shop/power_up_confirm_assets.png", { threshold = 0.65 }) then
                return false
            end
            loop_count = loop_count - 1
            if loop_count < 12 then
                Auto.set_model("normal")
            end
            if loop_count < 6 then
                Auto.set_model("aggressive")
            end
            if loop_count < 0 then
                log.error("无法升级ego饰品")
                return false
            end
        end
    end
end

function Shop:buy_gifts()
    Auto.set_model("clam")
    log.info("[shop:buy] 开始执行饰品购买 (sys=" .. tostring(self.system) .. ")")
    local keyword_refresh_count = 0
    local normal_refresh_count = 0
    local complete_count = 0
    local max_iters = 12
    local iter = 0
    local money_start = nil
    local money_end = nil
    local stop_reason = "done"

    local function buy_system_gifts(system_name, take_screenshot)
        local system_gift = Auto.find_element(
            "mirror/shop/enhance_gifts/shop_" .. system_name .. ".png",
            {
                find_type = "image_with_multiple_targets",
                threshold = 0.85,
                take_screenshot = take_screenshot == true,
            }
        )
        local raw_n = type(system_gift) == "table" and #system_gift or 0
        system_gift = sort_points(system_gift, complete_count)
        local miss_streak = 0
        log.info(string.format("[shop:buy] 扫描 %s 饰品: 命中=%d 待购=%d 已购=%d", tostring(system_name), raw_n, #system_gift, complete_count))
        while #system_gift > 0 do
            if miss_streak >= 2 then
                log.info("[shop:buy] 连续2次未见到可购买按钮(可能经费不足)，提前结束本轮扫购")
                break
            end
            local gift = table.remove(system_gift, 1)
            Auto.mouse_action_with_pos({ gift[1], gift[2] }, { offset = true })
            Auto.sleep(0.22)
            while Auto.take_screenshot() == nil do end
            if self.system == "bleed" and not is_enabled(cfg.not_skip_whitegossypium) then
                if Auto.find_language_text("白棉花", { "white", "gossypium" }, nil, { all_text = true }) then
                    Auto.mouse_click_blank({ times = 1 })
                end
                Auto.sleep(0.22)
            end
            if Auto.click_element("mirror/shop/purchase_assets.png", { take_screenshot = true }) then
                Auto.sleep(0.3)
                Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png", { take_screenshot = true })
                complete_count = complete_count + 1
                miss_streak = 0
                log.info(string.format("[shop:buy] 购买 %s 饰品成功 (累计=%d)", tostring(system_name), complete_count))
                system_gift = re_sort_points(system_gift)
                Auto.mouse_click_blank({ times = 1 })
            else
                miss_streak = miss_streak + 1
                if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png", { take_screenshot = true }) then
                    Auto.sleep(0.2)
                end
                Auto.mouse_click_blank({ times = 1 })
                Auto.sleep(0.22)
            end
        end
    end

    local function loop_iteration()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end
        local shopping_strategy = self.shopping_strategy
        local strategy_select = self.shopping_strategy_select

        if (shopping_strategy == false)
            or (is_enabled(shopping_strategy) and in_list({ 0, 1, 5 }, strategy_select)) then
            -- 购买必买项（回血饰品）
            log.debug("开始购买必买项")
            for _, commodity in ipairs(K.must_purchase) do
                if Auto.click_element(commodity, { threshold = 0.85 }) then
                    local buy_chance = 10
                    while Auto.click_element("mirror/shop/purchase_assets.png") == false do
                        while Auto.take_screenshot() == nil do end
                        if retry_mod.retry() == false then
                            error(RestartGame, 0)
                        end
                        if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
                            complete_count = complete_count + 1
                            break
                        end
                        buy_chance = buy_chance - 1
                        if buy_chance <= 5 then
                            Auto.click_element(commodity, { threshold = 0.85 })
                        end
                        if buy_chance <= 0 then
                            Auto.mouse_click_blank({ times = 1 })
                            break
                        end
                    end
                    Auto.sleep(0.3)
                    Auto.click_element(
                        "mirror/road_in_mir/ego_gift_get_confirm_assets.png",
                        { take_screenshot = true }
                    )
                    while Auto.take_screenshot() == nil do end
                end
            end
        end

        if self.fuse_aggressive_switch then
            log.debug("开始购买强化素材")
            if (shopping_strategy == false)
                or (is_enabled(shopping_strategy) and in_list({ 1, 3, 4 }, strategy_select)) then
                if Auto.click_element("mirror/shop/level_IV_to_buy.png", { threshold = 0.82 }) then
                    Auto.sleep(0.22)
                    while Auto.take_screenshot() == nil do end
                    if Auto.click_element("mirror/shop/purchase_assets.png") then
                        Auto.sleep(0.3)
                        while Auto.take_screenshot() == nil do end
                        if retry_mod.retry() == false then
                            error(RestartGame, 0)
                        end
                        Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png")
                        complete_count = complete_count + 1
                        return "continue"
                    else
                        Auto.mouse_click_blank()
                    end
                end

                if Auto.click_element("mirror/shop/level_III_to_buy.png", { threshold = 0.82 }) then
                    Auto.sleep(0.22)
                    if Auto.click_element("mirror/shop/purchase_assets.png", { take_screenshot = true }) then
                        Auto.sleep(0.3)
                        if retry_mod.retry() == false then
                            error(RestartGame, 0)
                        end
                        Auto.click_element(
                            "mirror/road_in_mir/ego_gift_get_confirm_assets.png",
                            { take_screenshot = true }
                        )
                        complete_count = complete_count + 1
                        return "continue"
                    else
                        Auto.mouse_click_blank()
                    end
                end
            end
        end

        if (shopping_strategy == false)
            or (is_enabled(shopping_strategy) and in_list({ 2, 4, 5 }, strategy_select)) then
            log.debug("开始购买本体系饰品")
            -- 购买体系饰品
            buy_system_gifts(self.system, true)
        end

        if is_enabled(self.second_system) and is_enabled(self.second_system_action[2]) then
            local floor_ok = (tonumber(self.current_floor) or 1) >= (tonumber(self.second_system_start_floor) or 0)
            if floor_ok and (self.second_system_setting == 1 or (self.second_system_setting == 0 and self.fuse_IV == true)) then
                buy_system_gifts(self.second_system_select, false)
            end
        end

        if retry_mod.retry() == false then
            error(RestartGame, 0)
        end

        local my_remaining_money = self:_get_cost()
        if my_remaining_money < 0 then
            Auto.sleep(0.35)
            if Auto.take_screenshot() ~= nil then
                my_remaining_money = self:_get_cost()
            end
        end
        if money_start == nil or (money_start < 0 and my_remaining_money >= 0) then money_start = my_remaining_money end
        money_end = my_remaining_money
        log.info(string.format(
            "[shop:buy] 轮次=%d 剩余经费=%s 已购=%d 关键词刷新=%d/%d 普通刷新=%d/%d",
            iter, tostring(my_remaining_money), complete_count,
            keyword_refresh_count, tonumber(self.max_keyword_refresh) or 0,
            normal_refresh_count, tonumber(self.max_normal_refresh) or 0
        ))

        if my_remaining_money < 0 then
            stop_reason = "money_unreadable"
            log.warning("无法读取剩余金钱，跳过本次刷新")
        elseif keyword_refresh_count < self.max_keyword_refresh and my_remaining_money >= 300 then
            if not Auto.find_element("mirror/shop/shop_coins_assets.png") then
                Auto.mouse_click_blank({ times = 1 })
            end
            if Auto.click_element("mirror/shop/refresh_keyword_assets.png") then
                Auto.sleep(0.22)
                Auto.click_element(
                    "mirror/shop/keyword/keyword_" .. self.system .. ".png",
                    { take_screenshot = true }
                )
                Auto.sleep(0.18)
                Auto.click_element("mirror/shop/refresh_keyword_confirm_assets.png")
                for _ = 1, 3 do
                    if Auto.find_element(
                        "mirror/shop/refresh_keyword_confirm_assets.png",
                        { take_screenshot = true }
                    ) then
                        log.debug("关键词刷新确认未生效，重试中")
                        Auto.sleep(0.22)
                        Auto.click_element(
                            "mirror/shop/keyword/keyword_" .. self.system .. ".png",
                            { take_screenshot = true }
                        )
                        Auto.sleep(0.18)
                        Auto.click_element(
                            "mirror/shop/refresh_keyword_confirm_assets.png",
                            { take_screenshot = true }
                        )
                    else
                        break
                    end
                end
                keyword_refresh_count = keyword_refresh_count + 1
                Auto.mouse_click_blank()
                Auto.sleep(1.0)
                if retry_mod.retry() == false then
                    error(RestartGame, 0)
                end
                if is_enabled(self.skill_replacement) and self.replacement < 3 then
                    self:replacement_skill()
                end
                return "continue"
            end
        end

        if normal_refresh_count < self.max_normal_refresh and my_remaining_money >= 200 then
            if not Auto.find_element("mirror/shop/shop_coins_assets.png") then
                Auto.mouse_click_blank({ times = 1 })
            end
            if Auto.click_element("mirror/shop/refresh_assets.png") then
                normal_refresh_count = normal_refresh_count + 1
                Auto.sleep(1.0)
                if retry_mod.retry() == false then
                    error(RestartGame, 0)
                end
                if is_enabled(self.skill_replacement) and self.replacement < 3 then
                    self:replacement_skill()
                end
                return "continue"
            end
        end

        if my_remaining_money >= 0 and my_remaining_money < 200 then
            stop_reason = "low_money"
        elseif keyword_refresh_count >= self.max_keyword_refresh and normal_refresh_count >= self.max_normal_refresh then
            stop_reason = "refresh_exhausted"
        end
        return "break"
    end

    while iter < max_iters do
        iter = iter + 1
        local action = loop_iteration()
        if action == "break" then
            break
        end
    end
    if iter >= max_iters then
        stop_reason = "max_iters"
        log.warning("[shop:buy] 达到最大购买循环次数 " .. tostring(max_iters) .. "，强制退出购买阶段")
    end
    log.info(string.format(
        "[shop:buy] 汇总: bought=%d kw_ref=%d norm_ref=%d money=%s->%s iters=%d stop=%s",
        complete_count, keyword_refresh_count, normal_refresh_count,
        tostring(money_start), tostring(money_end), iter, stop_reason
    ))
end
