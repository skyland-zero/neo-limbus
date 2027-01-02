-- in_shop/heal_enhance.lua: Shop:heal_sinner, Shop:enhance_gifts and enhance scan helpers.
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg = require("shared.runtime.limbus_cfg").cfg
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local RestartGame = core.RestartGame
local is_enabled = core.is_enabled

local M = {}

local _ENHANCE_SCAN_REGION_REL = {
    left = 0.5151,
    top = 0.3380,
    right = 0.8844,
    bottom = 0.7130,
}

local function _filter_enhance_gift_scan_points(points, screen_size)
    if type(points) ~= "table" or #points == 0 or type(screen_size) ~= "table" then
        return points
    end

    local width, height = screen_size[1], screen_size[2]
    if not width or width == 0 or not height or height == 0 then
        return points
    end

    local left = util.to_int(util.round(_ENHANCE_SCAN_REGION_REL.left * width, 0))
    local top = util.to_int(util.round(_ENHANCE_SCAN_REGION_REL.top * height, 0))
    local right = util.to_int(util.round(_ENHANCE_SCAN_REGION_REL.right * width, 0))
    local bottom = util.to_int(util.round(_ENHANCE_SCAN_REGION_REL.bottom * height, 0))

    local out = {}
    for _, point in ipairs(points) do
        local px = util.to_int(point[1])
        local cy = util.to_int(point[2])
        if left <= px and px <= right and top <= cy and cy <= bottom then
            out[#out + 1] = point
        end
    end
    return out
end

function Shop:heal_sinner()
    -- 全体治疗
    local loop_count = 16
    Auto.set_model("clam")
    log.debug("开始执行罪人治疗模块")
    -- @debug-begin
    local _dbg_heal_t0 = Auto.wall_s()
    local _dbg_heal_reason = "done"
    -- @debug-end
    local sinner_be_heal = false
    local money_fail_count = 0
    local returned_home = true

    local function loop_iteration()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        loop_count = loop_count - 1
        if loop_count < 10 then
            Auto.set_model("normal")
        end
        if loop_count < 4 then
            Auto.set_model("aggressive")
        end
        if loop_count < 0 then
            -- @debug-begin
            _dbg_heal_reason = "timeout"
            -- @debug-end
            local still_in_heal = sinner_be_heal
                or Auto.find_element("mirror/shop/heal_sinner/heal_all_sinner_assets.png") ~= nil
            local on_shop_home = (not still_in_heal)
                and Auto.find_element("mirror/shop/shop_coins_assets.png") ~= nil
            if not on_shop_home then
                returned_home = false
                if type(Auto.save_debug_crop) == "function" then
                    Auto.save_debug_crop("shop_heal_leave_fail", nil)
                end
            end
            log.error("治疗罪人失败")
            return "break"
        end

        if sinner_be_heal == true then
            local left = Auto.click_element("mirror/shop/heal_sinner/heal_sinner_return_assets.png")
            if not left then
                -- 实际按钮文案为“离开”，返回模板在自定义语言下不命中，按底部右侧按钮坐标点击。
                local s = (tonumber(cfg.set_win_size) or 1080) / 1080
                Auto.mouse_click({ math.floor(1675 * s), math.floor(968 * s) })
            end
            for _ = 1, 12 do
                Auto.sleep(0.2)
                if Auto.take_screenshot() ~= nil then
                    local still_heal = Auto.find_element("mirror/shop/heal_sinner/heal_all_sinner_assets.png")
                    if not still_heal and Auto.find_element("mirror/shop/shop_coins_assets.png") then
                        -- @debug-begin
                        _dbg_heal_reason = "healed"
                        -- @debug-end
                        return "break"
                    end
                end
            end
            -- 已执行全体治疗：等待返回商店主页，不重复点治疗选项
            return "continue"
        end

        if Auto.click_element("mirror/shop/heal_sinner/heal_all_sinner_assets.png") then
            sinner_be_heal = true
            -- @debug-begin
            if type(Auto.debug_capture) == "function" then
                Auto.debug_capture("shop", "shop_heal_after_f" .. tostring(self.current_floor), nil, { floor = self.current_floor }, self.current_floor)
            end
            -- @debug-end
            return "continue"
        end

        if loop_count < 10 and money_fail_count < 2 then
            local in_shop_home = Auto.find_element("mirror/shop/shop_coins_assets.png") ~= nil
            local in_heal = (not in_shop_home) and (Auto.find_element("mirror/shop/heal_sinner/heal_sinner_return_assets.png") ~= nil)
            if in_heal or in_shop_home then
                local money = self:_get_cost(in_heal)
                if money < 0 then
                    money_fail_count = money_fail_count + 1
                    log.warning("无法读取剩余金钱，跳过治疗")
                    if money_fail_count >= 2 then
                        -- @debug-begin
                        _dbg_heal_reason = "money_fail"
                        -- @debug-end
                        return "break"
                    end
                    return "continue"
                end
                if money < 100 then
                    -- @debug-begin
                    _dbg_heal_reason = "low_money:" .. tostring(money)
                    -- @debug-end
                    log.debug("金币不足，无法治疗罪人")
                    return "break"
                end
            end
        end

        if Auto.click_element("mirror/shop/heal_sinner/heal_sinner_assets.png") then
            return "continue"
        end

        if retry_mod.retry() == false then
            error(RestartGame, 0)
        end
    end

    while true do
        local action = loop_iteration()
        if action == "break" then
            break
        end
    end
    -- @debug-begin
    log.debug(string.format(
        "[shop:heal:dbg] reason=%s healed=%s loops_used=%d dt=%.2fs",
        _dbg_heal_reason, tostring(sinner_be_heal), 16 - loop_count, Auto.wall_s() - _dbg_heal_t0
    ))
    -- @debug-end
    Auto.set_model("clam")
    return returned_home
end

function Shop:enhance_gifts()
    local function check_enhanced(pos)
        for _, p in ipairs(self.enhance_gifts_list) do
            if math.abs(pos[1] - p[1]) <= 10 and math.abs(pos[2] - p[2]) <= 10 then
                return true
            end
        end
        return false
    end

    log.info("[shop:enhance] 开始执行饰品升级模块")
    local enh_t0 = Auto.wall_s()
    local upgraded_n = 0
    local skip_unavail = 0
    local skip_coins = 0
    local skip_cached = 0
    -- 每次进入强化页都会重新排序且可能新增饰品，清空跨层旧坐标缓存防止错位误点
    self.enhance_gifts_list = {}

    local my_scale = cfg.set_win_size / 1440
    local loop_try_count = 14
    while true do
        -- 自动截图
        if Auto.take_screenshot() ~= nil then
            local button = Auto.find_element("mirror/shop/sort_button_assets.png")
            if button then
                -- @debug-begin
                if type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("shop", "shop_enhance_enter_f" .. tostring(self.current_floor), nil, { floor = self.current_floor }, self.current_floor)
                end
                -- @debug-end
                Auto.mouse_click({ button[1], button[2] })
                Auto.mouse_click({ button[1], button[2] + 200 * my_scale })
                break
            end
            if Auto.click_element("mirror/shop/enhance_gifts_assets.png") then
                Auto.sleep(0.3)
            else
                Auto.mouse_click_blank()
                loop_try_count = loop_try_count - 1
                if loop_try_count < 0 then  -- issue 171
                    log.warning("[shop:enhance] 未找到升级排序按钮，退出升级阶段")
                    -- @debug-begin
                    if type(Auto.save_debug_crop) == "function" then
                        Auto.save_debug_crop("shop_enhance_enter_fail", nil)
                    end
                    -- @debug-end
                    if retry_mod.retry() == false then
                        error(RestartGame, 0)
                    end
                    return false
                end
                if loop_try_count < -50 then
                    log.error("不应该发生这样的问题，请提交issue")
                    return false
                end
            end
        end
    end

    local loop_count = 30
    Auto.set_model("clam")
    local system_level_IV = false
    local second_system_level_IV = false
    local stale_count = 0
    while true do
        -- 自动截图
        if Auto.take_screenshot() ~= nil then
            local next_gift = true
            local continued = false
            local broken = false

            -- 升级本体系四级
            if not system_level_IV then
                local level_IV = Auto.find_element(
                    "mirror/shop/level_IV_gifts/" .. self.system .. "_level_IV.png"
                )
                if level_IV then
                    if check_enhanced(level_IV) == false then
                        log.debug(string.format("[shop:enhance:dbg] 点击本体系IV级 (%.0f,%.0f)", level_IV[1], level_IV[2]))
                        Auto.mouse_click({ level_IV[1], level_IV[2] })
                        if self:ego_gift_to_power_up() == false then
                            broken = true
                        else
                            self.enhance_gifts_list[#self.enhance_gifts_list + 1] = level_IV
                            -- @debug-begin
                            _dbg_enh_cnt = _dbg_enh_cnt + 1
                            -- @debug-end
                        end
                    else
                        -- @debug-begin
                        _dbg_enh_skip = _dbg_enh_skip + 1
                        -- @debug-end
                    end
                    if not broken then
                        system_level_IV = true
                        continued = true
                    end
                end
            end

            -- 升级第二体系四级
            if not broken and not continued then
                if is_enabled(self.second_system)
                    and is_enabled(self.second_system_action[4])
                    and second_system_level_IV == false then
                    if self.second_system_setting == 1
                        or (self.second_system_setting == 0 and self.fuse_IV == true) then
                        local level_IV_2 = Auto.find_element(
                            "mirror/shop/level_IV_gifts/" .. self.second_system_select .. "_level_IV.png"
                        )
                        if level_IV_2 then
                            if check_enhanced(level_IV_2) == false then
                                Auto.mouse_click({ level_IV_2[1], level_IV_2[2] })
                                if self:ego_gift_to_power_up() == false then
                                    broken = true
                                else
                                    self.enhance_gifts_list[#self.enhance_gifts_list + 1] = level_IV_2
                                end
                            end
                            if not broken then
                                second_system_level_IV = true
                                continued = true
                            end
                        end
                    end
                end
            end

            if not broken and not continued then
                if self.first_gift_enhance == false and system_level_IV == false then
                    local f_gift = Auto.find_element(
                        "mirror/shop/enhance_gifts/big_" .. self.system .. ".png"
                    )
                    if f_gift then
                        -- 不再把左侧大图坐标写入右侧网格去重缓存
                        local ok_f, reason_f, cnt_f = self:ego_gift_to_power_up()
                        upgraded_n = upgraded_n + (tonumber(cnt_f) or 0)
                        if reason_f == "no_arrow" then
                            skip_unavail = skip_unavail + 1
                            self.first_gift_enhance = true
                            continued = true
                        elseif reason_f == "insufficient_coins" then
                            skip_coins = skip_coins + 1
                            self.first_gift_enhance = true
                            continued = true
                        elseif ok_f == false then
                            broken = true
                        else
                            self.first_gift_enhance = true
                            continued = true
                        end
                    end
                end
            end

            if not broken and not continued then
                local gifts = Auto.find_element(
                    "mirror/shop/enhance_gifts/" .. self.system .. ".png",
                    { find_type = "image_with_multiple_targets" }
                )
                if gifts and #gifts > 0 then
                    gifts = util.sorted(gifts, function(x) return { x[2], x[1] } end)
                    local raw_count = #gifts
                    local shot = Auto.screen_img()
                    local screen_size = shot and shot.size or nil
                    gifts = _filter_enhance_gift_scan_points(gifts, screen_size)
                    if #gifts ~= raw_count then
                        log.debug("升级扫描区域过滤：" .. tostring(raw_count) .. " -> " .. tostring(#gifts))
                    end
                    for _, gift in ipairs(gifts) do
                        if check_enhanced(gift) == false then
                            log.debug(string.format("[shop:enhance:dbg] 点击体系饰品 (%.0f,%.0f)", gift[1], gift[2]))
                            Auto.mouse_click({ gift[1], gift[2] })
                            Auto.sleep(0.12)
                            local ok_g, reason_g, cnt_g = self:ego_gift_to_power_up()
                            upgraded_n = upgraded_n + (tonumber(cnt_g) or 0)
                            self.enhance_gifts_list[#self.enhance_gifts_list + 1] = gift
                            if reason_g == "no_arrow" then
                                skip_unavail = skip_unavail + 1
                            elseif reason_g == "insufficient_coins" then
                                skip_coins = skip_coins + 1
                            elseif ok_g == false then
                                log.debug("[shop:enhance:dbg] ego_gift_to_power_up=false reason=" .. tostring(reason_g))
                                next_gift = false
                                break
                            end
                            next_gift = false
                        else
                            skip_cached = skip_cached + 1
                        end
                    end
                end
            end

            if broken then
                break
            elseif not continued then
                if next_gift == false then
                    break
                end
                stale_count = stale_count + 1
                if stale_count > 1 then
                    log.info("[shop:enhance] 连续多轮未找到可升级饰品，退出升级阶段")
                    break
                end
                loop_count = loop_count - 1
                if loop_count < 20 then
                    Auto.set_model("normal")
                end
                if loop_count < 10 then
                    Auto.set_model("aggressive")
                end
                if loop_count < 0 then
                    log.error("升级ego饰品失败")
                    break
                end
            end
        end
    end

    log.info(string.format(
        "[shop:enhance] 汇总: upgraded=%d skip_unavail=%d skip_coins=%d skip_cached=%d dt=%.2fs",
        upgraded_n, skip_unavail, skip_coins, skip_cached, Auto.wall_s() - enh_t0
    ))
    if retry_mod.retry() == false then
        error(RestartGame, 0)
    end
    Auto.set_model("clam")
end

M._ENHANCE_SCAN_REGION_REL = _ENHANCE_SCAN_REGION_REL
M._filter_enhance_gift_scan_points = _filter_enhance_gift_scan_points

return M
