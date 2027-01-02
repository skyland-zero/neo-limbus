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

local function enhance_cost_mask()
    return { r_min = 110, rg_diff_min = 100, g_max = 30, b_max = 30, close_size = 3, close_iter = 1 }
end

function Shop:_check_enhance_coin_state()
    local h = tonumber(cfg.set_win_size) or 1080
    local sc = h / 1080
    local arrow_crop = {
        math.floor(1350 * sc),
        math.floor(125 * sc),
        math.ceil(1740 * sc),
        math.ceil(190 * sc),
    }
    local arrow = Auto.find_element("mirror/shop/enhance_cost_arrow.png", {
        my_crop = arrow_crop,
        threshold = 0.78,
    })
    if not arrow then
        return "no_arrow"
    end
    if type(Auto.find_regions_by_color) == "function" then
        -- find_regions_by_color expects 1440p-normalized ROI & area (multiplied by h/1440 in Zig).
        local red_roi = { 2000, 180, 2320, 247 }
        local red = Auto.find_regions_by_color(red_roi, {
            retry_screenshot = false,
            min_area = 80,
            min_dist = 20,
            mask_fn = enhance_cost_mask,
        })
        if type(red) == "table" and #red > 0 then
            return "insufficient_coins"
        end
    end
    return "can_enhance"
end

function Shop:ego_gift_to_power_up()
    local loop_count = 18
    local upgrades = 0
    Auto.set_model("clam")
    Auto.mouse_to_blank()
    while true do
        -- 自动截图
        if Auto.take_screenshot() ~= nil then
            -- 先校验右上角经费框（▶ 箭头与红字负数），避免点击不可强化/已++/钱不够触发“无法强化”弹框
            local coin_state = self:_check_enhance_coin_state()
            if coin_state == "no_arrow" then
                return upgrades > 0, (upgrades > 0 and "maxed" or "no_arrow"), upgrades
            end
            if coin_state == "insufficient_coins" then
                return upgrades > 0, "insufficient_coins", upgrades
            end
            if Auto.click_element("mirror/shop/power_up_assets.png") then
                Auto.mouse_to_blank()
                Auto.sleep(0.22)
                if Auto.click_element("mirror/shop/power_up_confirm_assets.png", { take_screenshot = true }) == false then
                    return upgrades > 0, "confirm_missing", upgrades
                end
                upgrades = upgrades + 1
                util.poll_until(Auto, function()
                    return not Auto.find_element("mirror/shop/power_up_confirm_assets.png")
                end, 0.8, 0.15)
                if retry_mod.retry() == false then
                    error(RestartGame, 0)
                end
            end
            if Auto.find_element("mirror/shop/power_up_confirm_assets.png") then
                return false, "insufficient_coins", upgrades
            end
            -- 经费不足时确认按钮为灰色禁用态，适度放宽阈值尽快退出避免空转
            if loop_count < 15 and Auto.find_element("mirror/shop/power_up_confirm_assets.png", { threshold = 0.65 }) then
                return false, "insufficient_coins", upgrades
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
                return false, "timeout", upgrades
            end
        end
    end
end

local function wait_connecting_clear(max_s)
    local deadline = Auto.now_s() + (max_s or 4.0)
    local waited = false
    while Auto.now_s() < deadline do
        if Auto.take_screenshot() == nil then
            Auto.sleep(0.15)
        elseif Auto.find_element("base/connecting_assets.png", { threshold = 0.80 }) then
            waited = true
            Auto.sleep(0.25)
        else
            break
        end
    end
    if waited then
        log.debug("[shop:buy] 等待 CONNECTING 结束")
    end
    return waited
end

local function prioritize_gift_tiers(points, scale, priority_ids)
    local out = {}
    if type(points) ~= "table" or #points == 0 then return out end
    local iv_hits = Auto.find_element("mirror/shop/level_IV_to_buy.png", {
        find_type = "image_with_multiple_targets",
        threshold = 0.80,
    }) or {}
    local iii_hits = Auto.find_element("mirror/shop/level_III_to_buy.png", {
        find_type = "image_with_multiple_targets",
        threshold = 0.80,
    }) or {}
    local radius = 95 * scale
    local radius_sq = radius * radius
    local function near_any(pt, list)
        for i = 1, #list do
            local b = list[i]
            local dx = pt[1] - b[1]
            local dy = pt[2] - b[2]
            if dx * dx + dy * dy <= radius_sq then return true end
        end
        return false
    end
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local sc1080 = h / 1080
    local has_pri = type(priority_ids) == "table" and #priority_ids > 0 and type(Auto.match_gift) == "function"
    local shelf_sz = math.max(16, math.floor(64 * sc1080 + 0.5))
    for i = 1, #points do
        local p = points[i]
        local tier = 0
        if near_any(p, iv_hits) then
            tier = 4
        elseif near_any(p, iii_hits) then
            tier = 3
        end
        local is_priority = false
        local gift_id = nil
        local gift_score = 0
        if has_pri then
            -- Shop system badge sits roughly (+32, +31) relative to the icon center at 1080p.
            -- Use a tight 100x100 box excluding outer slot borders (kills 9031 frame false positives).
            local crop = {
                math.max(0, math.floor(p[1] - 82 * sc1080)),
                math.max(0, math.floor(p[2] - 81 * sc1080)),
                math.min(w, math.ceil(p[1] + 18 * sc1080)),
                math.min(h, math.ceil(p[2] + 19 * sc1080)),
            }
            local hits = Auto.match_gift({
                crop = crop,
                sizes = { shelf_sz },
                candidate_ids = priority_ids,
                min_score = 0.78,
                top_k = 1,
            })
            if type(hits) == "table" and hits[1] ~= nil then
                is_priority = true
                gift_id = hits[1].id
                gift_score = tonumber(hits[1].score) or 0
                log.info(string.format(
                    "[gift_match] slot=shop_shelf id=%s score=%.3f pos=(%d,%d) priority=true",
                    tostring(gift_id), gift_score, math.floor(p[1]), math.floor(p[2])
                ))
            end
        end
        out[i] = {
            p[1], p[2],
            orig_idx = i,
            tier = tier,
            is_priority = is_priority,
            gift_id = gift_id,
            gift_score = gift_score,
        }
    end
    if #out >= 2 then
        table.sort(out, function(a, b)
            if a.is_priority ~= b.is_priority then return a.is_priority end
            if a.tier ~= b.tier then return a.tier > b.tier end
            return a.orig_idx < b.orig_idx
        end)
    end
    return out
end

function Shop:buy_gifts()
    Auto.set_model("clam")
    log.info("[shop:buy] 开始执行饰品购买 (sys=" .. tostring(self.system) .. ")")
    local keyword_refresh_count = 0
    local normal_refresh_count = 0
    local complete_count = 0
    local bought_by_sys = {}
    local max_iters = 12
    local iter = 0
    local money_start = nil
    local money_end = nil
    local stop_reason = "done"
    local pending_skill_after_refresh = false
    local scale = (tonumber(cfg.set_win_size) or 1080) / 1440
    self._skill_post_buy_checked_floor = nil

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
        local sys_bought = bought_by_sys[system_name] or 0
        local priority_ids = type(self.get_priority_gift_ids) == "function" and self:get_priority_gift_ids(self.current_floor) or {}
        system_gift = sort_points(system_gift, sys_bought)
        system_gift = prioritize_gift_tiers(system_gift, scale, priority_ids)
        local miss_streak = 0
        log.info(string.format("[shop:buy] 扫描 %s 饰品: 命中=%d 待购=%d 本系已购=%d 总已购=%d", tostring(system_name), raw_n, #system_gift, sys_bought, complete_count))
        -- @debug-begin
        if type(Auto.debug_capture) == "function" then
            Auto.debug_capture(
                "shop",
                string.format("shop_buy_scan_%s_f%s_r%d", tostring(system_name), tostring(self.current_floor), iter),
                nil,
                { sys = tostring(system_name), hit = raw_n, todo = #system_gift, bought_sys = sys_bought, bought = complete_count, kw_ref = keyword_refresh_count, norm_ref = normal_refresh_count },
                self.current_floor
            )
        end
        -- @debug-end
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
                local h = tonumber(cfg.set_win_size) or 1080
                local w = math.floor(h * 16 / 9)
                local sc1080 = h / 1080
                local is_wg = false
                if type(Auto.match_gift) == "function" then
                    local modal_crop = {
                        math.floor(w * 0.22),
                        math.floor(h * 0.18),
                        math.floor(w * 0.82),
                        math.floor(h * 0.70),
                    }
                    local wg_hits = Auto.match_gift({
                        crop = modal_crop,
                        sizes = { math.max(16, math.floor(160 * sc1080 + 0.5)) },
                        candidate_ids = { "9020" },
                        min_score = 0.78,
                        top_k = 1,
                    })
                    if type(wg_hits) == "table" and wg_hits[1] ~= nil then
                        is_wg = true
                        log.info(string.format("[gift_match] slot=shop_white_gossypium id=9020 score=%.3f", tonumber(wg_hits[1].score) or 0))
                    end
                end
                if not is_wg and Auto.find_language_text("白棉花", { "white", "gossypium" }, nil, { all_text = true }) then
                    is_wg = true
                    log.info("[ocr_need] slot=shop_white_gossypium hit=true")
                    -- @debug-begin
                    if type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "ocr_need_shop_wg", nil, { slot = "shop_white_gossypium" }, self.current_floor)
                    end
                    -- @debug-end
                end
                if is_wg then
                    Auto.mouse_click_blank({ times = 1 })
                end
                Auto.sleep(0.22)
            end
            if Auto.click_element("mirror/shop/purchase_assets.png", { take_screenshot = true }) then
                Auto.sleep(0.3)
                local confirm_deadline = Auto.now_s() + 3.0
                while Auto.now_s() < confirm_deadline do
                    if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png", { take_screenshot = true }) then
                        Auto.sleep(0.25)
                        wait_connecting_clear(4.0)
                        if not Auto.find_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png", { take_screenshot = true }) then
                            break
                        end
                    elseif Auto.find_element("base/connecting_assets.png", { threshold = 0.80 }) then
                        wait_connecting_clear(4.0)
                    else
                        break
                    end
                end
                complete_count = complete_count + 1
                bought_by_sys[system_name] = (bought_by_sys[system_name] or 0) + 1
                miss_streak = 0
                log.info(string.format("[shop:buy] 购买 %s 饰品成功 (tier=%d 本系=%d 累计=%d)", tostring(system_name), gift.tier or 0, bought_by_sys[system_name], complete_count))
                -- Only remaining items that sat AFTER the bought item in original grid order shift left.
                local bought_idx = gift.orig_idx or 0
                local to_shift, shift_map = {}, {}
                for i = 1, #system_gift do
                    if (system_gift[i].orig_idx or 0) > bought_idx then
                        to_shift[#to_shift + 1] = { system_gift[i][1], system_gift[i][2] }
                        shift_map[#shift_map + 1] = i
                    end
                end
                if #to_shift > 0 then
                    local shifted = re_sort_points(to_shift)
                    for k = 1, #shift_map do
                        local si = shift_map[k]
                        system_gift[si][1] = shifted[k][1]
                        system_gift[si][2] = shifted[k][2]
                    end
                end
                Auto.mouse_click_blank({ times = 1 })
                wait_connecting_clear(3.0)
            else
                miss_streak = miss_streak + 1
                log.info(string.format(
                    "[shop:buy] 点击 %s 饰品未弹出购买按钮(可能已购买或经费不足) pos=(%.0f,%.0f) miss=%d",
                    tostring(system_name), tonumber(gift[1]) or 0, tonumber(gift[2]) or 0, miss_streak
                ))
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

        -- Record pre-purchase money on round 1 so summary reports actual spend (e.g. 348->98).
        if money_start == nil and iter == 1 and Auto.find_element("mirror/shop/shop_coins_assets.png") then
            local init_money = self:_get_cost()
            if init_money >= 0 then
                money_start = init_money
            end
        end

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

        -- 按镜牢速刷商店优先级：刷新后先买本体系/副体系核心饰品，再拿剩余经费做技能替换。
        local skip_cost_ocr = false
        if pending_skill_after_refresh then
            pending_skill_after_refresh = false
            wait_connecting_clear(3.0)
            if is_enabled(self.skill_replacement) and self.replacement < 3
                and (type(self._should_recheck_skill_after_refresh) ~= "function" or self:_should_recheck_skill_after_refresh())
            then
                self:replacement_skill()
                self._skill_post_buy_checked_floor = self.current_floor
                -- Ensure shop coin box is visible again before reading remaining money.
                local shop_home_ok = false
                local coins_deadline = Auto.now_s() + 3.5
                for _ = 1, 18 do
                    if Auto.find_element("mirror/shop/shop_coins_assets.png", { take_screenshot = true }) then
                        shop_home_ok = true
                        break
                    end
                    if Auto.now_s() >= coins_deadline then
                        break
                    end
                    Auto.sleep(0.2)
                end
                if not shop_home_ok then
                    if Auto.click_element("mirror/shop/return_assets.png")
                        or Auto.click_element("mirror/shop/heal_sinner/heal_sinner_return_assets.png")
                    then
                        for _ = 1, 5 do
                            Auto.sleep(0.2)
                            if Auto.find_element("mirror/shop/shop_coins_assets.png", { take_screenshot = true }) then
                                shop_home_ok = true
                                break
                            end
                        end
                    end
                end
                if not shop_home_ok then
                    skip_cost_ocr = true
                    log.warning("[shop:buy] 技能替换后未回到商店主页（可能仍被弹窗遮挡），跳过本轮余额 OCR")
                end
            end
        end

        if retry_mod.retry() == false then
            error(RestartGame, 0)
        end

        local my_remaining_money = -1
        if not skip_cost_ocr then
            my_remaining_money = self:_get_cost()
            if my_remaining_money < 0 then
                Auto.sleep(0.35)
                if Auto.take_screenshot() ~= nil then
                    my_remaining_money = self:_get_cost()
                end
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
                -- 已购买槽位在商店刷新后仍保留在底部，保留 bought_by_sys 防止重复点击灰掉的已购买饰品。
                self._skill_post_buy_checked_floor = nil
                Auto.mouse_click_blank()
                Auto.sleep(0.22)
                wait_connecting_clear(4.0)
                if retry_mod.retry() == false then
                    error(RestartGame, 0)
                end
                pending_skill_after_refresh = true
                return "continue"
            end
        end

        if normal_refresh_count < self.max_normal_refresh and my_remaining_money >= 230 then
            if not Auto.find_element("mirror/shop/shop_coins_assets.png") then
                Auto.mouse_click_blank({ times = 1 })
            end
            if Auto.click_element("mirror/shop/refresh_assets.png") then
                normal_refresh_count = normal_refresh_count + 1
                -- 已购买槽位在商店刷新后仍保留在底部，保留 bought_by_sys 防止重复点击灰掉的已购买饰品。
                self._skill_post_buy_checked_floor = nil
                Auto.sleep(0.22)
                wait_connecting_clear(4.0)
                if retry_mod.retry() == false then
                    error(RestartGame, 0)
                end
                pending_skill_after_refresh = true
                return "continue"
            end
        end

        if my_remaining_money >= 0 and my_remaining_money < 230 then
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
