-- mirror/prepare.lua: mirror entry preparation (starlight, initial/observe EGO gifts, team selection).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local K = require("shared.mirror.mirror_const")
local core = require("shared.mirror.core")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local team_formation_mod = require("shared.team.team_formation")

local M = {}

local function call_retry()
    return retry_mod.retry()
end

local function call_back_init_menu()
    return back_init_menu_mod.back_init_menu()
end

local function resolve_owned_starlight(owned, avail, observe_enabled)
    local o = tonumber(owned)
    if o ~= nil and o >= 0 then
        return o
    end
    -- 观测启用时，「可用」字段可能显示扣除观测后的余额(如拥有=122但可用=65)，
    -- 若拥有星光OCR失败直接回退到可用星光会误降档为 zero。
    if observe_enabled then
        return nil
    end
    local a = tonumber(avail)
    if a ~= nil and a >= 0 then
        return a
    end
    return nil
end

local STARLIGHT_BASE_COSTS = { 10, 10, 20, 20, 30, 30, 40, 40, 50, 60 }

local function bonus_cost(bonus, max_index)
    local cost = 0
    if type(bonus) ~= "table" then return 0 end
    local n = max_index or 10
    for i = 1, math.min(n, #bonus) do
        if (tonumber(bonus[i]) or 0) >= 1 then
            cost = cost + (STARLIGHT_BASE_COSTS[i] or 0)
        end
    end
    return cost
end

local function resolve_starlight_tier(available, observe_enabled, base_bonus, reserve_floor)
    local avail = tonumber(available)
    if avail == nil or avail < 0 then
        return "unknown", base_bonus, observe_enabled, false
    end
    local zero_bonus = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    if observe_enabled then
        if avail < 70 then
            return "zero", zero_bonus, false, true
        end
        -- 观测(蜘蛛巢)固定消耗70星芒，开局恩惠再消耗20；单局结算仅返还约23–36星芒。
        -- 低于150时若仍点20星芒恩惠，下局会跌破70而被迫zero慢跑(无观测/无伪单通)，
        -- 因此70–149保持observe_only：保留观测+伪单通，只省掉开局恩惠。
        if avail < 150 then
            return "observe_only", zero_bonus, true, false
        end
    end
    local bonus = {}
    for i = 1, 10 do bonus[i] = (type(base_bonus) == "table" and tonumber(base_bonus[i])) or 0 end
    local boosted = {}
    for i = 1, 10 do boosted[i] = bonus[i] end
    if boosted[8] == 0 then boosted[8] = 1 end
    local reserve = math.max(0, tonumber(reserve_floor) or 0)
    if not observe_enabled then
        local boosted_threshold = 130
        if avail >= boosted_threshold and (avail - bonus_cost(boosted, 10)) >= reserve then
            return "boosted", boosted, observe_enabled, false
        end
        if (avail - bonus_cost(bonus, 3)) >= reserve then
            return "sustainable", bonus, observe_enabled, false
        end
        return "reserve_hold", zero_bonus, observe_enabled, false
    end
    local boosted_threshold = 200
    if avail >= boosted_threshold then
        return "boosted", boosted, observe_enabled, false
    end
    return "sustainable", bonus, observe_enabled, false
end

local function save_full_debug(tag)
    if type(Auto.save_debug_crop) ~= "function" then return end
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local ok, path = pcall(Auto.save_debug_crop, tag, { 0, 0, w, h })
    if not ok then
        if util.is_cancel(path) then error(path, 0) end
        return
    end
    if path then
        log.info("已保存诊断截图: " .. tostring(path))
    end
end

local function ocr_number_in_crop(crop)
    local ok, res = pcall(function()
        return Auto.ocr_canvas({ crop = crop, invert = false })
    end)
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
        return nil
    end
    local text = ""
    if type(res) == "table" then
        text = table.concat(res.txts or res, " ")
    end
    local digits = string.match(util.to_ascii_digits(text), "(%d+)")
    return digits and tonumber(digits) or nil
end

local function read_starlight_pair()
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local owned_crop = {
        math.floor(w * 0.620), math.floor(h * 0.025),
        math.floor(w * 0.700), math.floor(h * 0.090),
    }
    local avail_crop = {
        math.floor(w * 0.760), math.floor(h * 0.025),
        math.floor(w * 0.830), math.floor(h * 0.090),
    }
    return ocr_number_in_crop(owned_crop), ocr_number_in_crop(avail_crop)
end

local function read_current_starlight(coins_pos)
    local _, avail = read_starlight_pair()
    if avail ~= nil then return avail end
    if type(coins_pos) ~= "table" or #coins_pos < 2 then return nil end
    local scale = cfg.set_win_size / 1440
    local crop = {
        math.max(0, math.floor(coins_pos[1] - 285 * scale)),
        math.max(0, math.floor(coins_pos[2] - 48 * scale)),
        math.max(0, math.floor(coins_pos[1] - 110 * scale)),
        math.max(0, math.floor(coins_pos[2] + 30 * scale)),
    }
    return ocr_number_in_crop(crop)
end

local function in_team_selection_screen()
    return Auto.find_element("mirror/road_to_mir/select_team_stars_assets.png") ~= nil
        or Auto.find_element("mirror/road_to_mir/select_team_confirm_assets.png") ~= nil
        or Auto.find_element("teams/team_code_assets.png") ~= nil
        or Auto.find_element("teams/identify_assets.png") ~= nil
end

local function team_needs_observe(t)
    if type(t) ~= "table" then return false end
    local selected = t.observe_ego_gift_selected
    return util.is_enabled(t.observe_ego_gift)
        and type(selected) == "table"
        and #selected > 0
end

local function team_is_solo(t)
    if type(t) ~= "table" then return false end
    return util.is_enabled(t.defense_for_solo) or t.strategy_id == "ryoshu_pseudo_solo"
end

local function find_starlight_fallback_team(self)
    local root = cfg.config or cfg
    local teams = type(root.teams) == "table" and root.teams or nil
    if not teams then return nil end
    local cur_key = tostring(self.team_order or "")
    local ordered_keys = {}
    local seen = { [cur_key] = true }
    local queue = type(root.teams_active_queue) == "table" and root.teams_active_queue or {}
    for _, slot in ipairs(queue) do
        local k = tostring(slot)
        if not seen[k] and type(teams[k]) == "table" then
            seen[k] = true
            ordered_keys[#ordered_keys + 1] = k
        end
    end
    for k, t in pairs(teams) do
        if not seen[k] and type(t) == "table" then
            seen[k] = true
            ordered_keys[#ordered_keys + 1] = k
        end
    end
    local non_observe_candidate = nil
    for _, k in ipairs(ordered_keys) do
        local t = teams[k]
        if type(t) == "table" and t.team_system ~= nil then
            local obs = team_needs_observe(t)
            local solo = team_is_solo(t)
            if not obs and not solo then
                return k, t
            end
            if non_observe_candidate == nil and not obs then
                non_observe_candidate = { k, t }
            end
        end
    end
    if non_observe_candidate then
        return non_observe_candidate[1], non_observe_candidate[2]
    end
    return nil
end

local function promote_fallback_queue(self, fallback_key)
    local root = cfg.config or cfg
    local current_key = tostring(self.team_order or "")
    local newq = {}
    local used = {}
    local fnum = tonumber(fallback_key) or fallback_key
    newq[#newq + 1] = fnum
    used[tostring(fallback_key)] = true
    local queue = type(root.teams_active_queue) == "table" and root.teams_active_queue or {}
    for _, slot in ipairs(queue) do
        local k = tostring(slot)
        if not used[k] then
            used[k] = true
            newq[#newq + 1] = slot
        end
    end
    if current_key ~= "" and not used[current_key] then
        newq[#newq + 1] = tonumber(current_key) or current_key
    end
    rawset(root, "teams_active_queue", newq)
    if type(root.normalize_and_sync_team_state) == "function" then
        root.normalize_and_sync_team_state()
    elseif type(cfg.normalize_and_sync_team_state) == "function" then
        cfg.normalize_and_sync_team_state()
    end
end

local function wait_page(pred, attempts)
    for _ = 1, attempts do
        Auto.sleep(0.35)
        if Auto.take_screenshot() ~= nil and pred() then
            return true
        end
    end
    return false
end

local function click_xy(x, y)
    local s = (tonumber(cfg.set_win_size) or 1080) / 1080
    Auto.mouse_click({ math.floor(x * s), math.floor(y * s) })
end

local function terminate_pending_and_enter()
    -- 大厅“迷宫进度”弹窗（探索中）：终止探索 → 确认 → 放弃奖励（不消耗模块）→ 重新进入
    click_xy(960, 668)
    Auto.sleep(1.4)
    click_xy(1140, 738)
    Auto.sleep(1.6)
    click_xy(590, 818)
    Auto.sleep(1.6)
    Auto.take_screenshot()
    click_xy(1670, 745)
    Auto.sleep(1.5)
    Auto.take_screenshot()
end

local function return_to_team_select_screen()
    for attempt = 1, 3 do
        if in_team_selection_screen() then return true end
        Auto.take_screenshot()
        if Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png", { model = "normal" }) then
            -- 星光页左上返回箭头模板在选中态下不命中，按布局坐标点击；它会回到镜牢大厅（探索中）。
            click_xy(142, 70)
            Auto.sleep(1.8)
            if Auto.take_screenshot() ~= nil then
                click_xy(1670, 745)
                Auto.sleep(1.5)
                Auto.take_screenshot()
            end
        elseif Auto.find_element("mirror/road_to_mir/enter_assets.png") then
            click_xy(1670, 745)
            Auto.sleep(1.5)
            Auto.take_screenshot()
        end
        if Auto.find_element("mirror/road_to_mir/resume_assets.png") then
            terminate_pending_and_enter()
        end
        -- “是否进入西西弗之镜？”确认框：点击进入，等待加载到选队页
        Auto.click_element("mirror/road_to_mir/enter_mirror_assets.png", { threshold = 0.78 })
        if wait_page(in_team_selection_screen, 22) then
            log.info(string.format("[starlight_fallback] 第%d次尝试到达选队页", attempt))
            return true
        end
        log.warning(string.format("[starlight_fallback] 等待选队页超时(第%d次)", attempt))
    end
    return in_team_selection_screen()
end

local function confirm_team_selection_to_star()
    local loop_count = 30
    Auto.set_model("clam")
    while Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png") == nil do
        if Auto.take_screenshot() ~= nil then
            loop_count = loop_count - 1
            if loop_count < 20 then
                Auto.set_model("normal")
                Auto.mouse_to_blank({ move_back = false })
            end
            if loop_count < 10 then
                Auto.set_model("aggressive")
            end
            if loop_count < 5 then
                local cur_res = Auto.find_language_text("平均", "current")
                if cur_res ~= false and cur_res ~= nil then
                    log.info("[ocr_need] slot=prepare_avg_lvl hit=true")
                    -- @debug-begin
                    if type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "ocr_need_avg_lvl", nil, { slot = "prepare_avg_lvl" }, nil)
                    end
                    -- @debug-end
                    Auto.click_element("mirror/road_to_mir/enter_mirror_confirm.png")
                end
            end
            if loop_count < 0 then
                return false
            end
            if call_retry() == false then
                return false
            end
            if not Auto.click_element("mirror/road_to_mir/level_confirm_assets.png")
                and Auto.click_element("mirror/road_to_mir/select_team_confirm_assets.png")
            then
                Auto.sleep(0.5)
                loop_count = loop_count - 1
            end
        end
    end
    Auto.sleep(1)
    return true
end

local function switch_to_fallback_team(self, fallback_key, fallback_ts)
    log.info(string.format(
        "[starlight_fallback] 伪单通星光不足，尝试退回选队页切换替补队伍 slot=#%s team=#%s sys=%s route=%s",
        tostring(fallback_key), tostring(fallback_ts.team_number),
        tostring(fallback_ts.team_system), tostring(fallback_ts.route_id or "")
    ))
    if not return_to_team_select_screen() then
        log.warning("[starlight_fallback] 未能返回选队页，保留原中止流程")
        return false
    end
    local target_team_number = tonumber(fallback_ts.team_number) or tonumber(self.team_number) or 1
    local chance = 5
    while not team_formation_mod.select_battle_team(target_team_number) do
        chance = chance - 1
        if chance < 0 then
            log.warning("[starlight_fallback] 无法选择替补队伍 #" .. tostring(target_team_number))
            return false
        end
    end
    if fallback_ts.use_team_code and type(fallback_ts.team_code) == "string" and fallback_ts.team_code ~= "" then
        if not team_formation_mod.load_team_code_in_game(fallback_ts.team_code) then
            log.warning("[starlight_fallback] 替补队伍编队码加载失败，继续使用当前队伍配置")
        end
    end
    if not confirm_team_selection_to_star() then
        log.warning("[starlight_fallback] 未回到星光选择界面，放弃切换")
        return false
    end
    if not self:apply_team_setting(fallback_ts, tonumber(fallback_key) or fallback_key) then
        log.warning("[starlight_fallback] 应用替补队伍配置失败")
        return false
    end
    promote_fallback_queue(self, fallback_key)
    log.info(string.format(
        "[starlight_fallback] 已切换替补队伍 slot=#%s sys=%s route=%s solo=%s observe=%s reserve=%s",
        tostring(fallback_key), tostring(self.system), tostring(self.route_id),
        tostring(self.defense_for_solo), tostring(self.observe_ego_gift),
        tostring(self.starlight_reserve_floor)
    ))
    return true
end

local function try_starlight_fallback(self, reason)
    if self.starlight_fallback_used then
        return false
    end
    local slot, ts = find_starlight_fallback_team(self)
    if not slot or not ts then
        log.warning("[starlight_fallback] 星光不足(" .. tostring(reason) .. ")，未找到可替换的非观测队伍")
        return false
    end
    self.starlight_fallback_used = true
    return switch_to_fallback_team(self, slot, ts)
end

local function enter_mir_with_star(self)
    local coins = Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png", { model = "normal" })
    local scale = cfg.set_win_size / 1440
    local auto_tier = util.is_enabled(self.starlight_auto_tier)
    if not self.starlight_configured then
        local owned_start, avail_start = read_starlight_pair()
        for _ = 1, 4 do
            if owned_start ~= nil then break end
            Auto.sleep(0.4)
            Auto.take_screenshot()
            local next_owned, next_avail = read_starlight_pair()
            if next_owned ~= nil then owned_start = next_owned end
            if next_avail ~= nil then avail_start = next_avail end
        end
        if avail_start == nil then
            avail_start = read_current_starlight(coins)
        end
        log.info(string.format(
            "[starlight] 初始星光 拥有=%s 可用=%s require_spiderweb=%s auto_tier=%s",
            tostring(owned_start), tostring(avail_start), tostring(self.require_spiderweb), tostring(auto_tier)
        ))
        if auto_tier then
            local observe_enabled = util.is_enabled(self.observe_ego_gift)
            local avail = resolve_owned_starlight(owned_start, avail_start, observe_enabled)
            if avail == nil and observe_enabled then
                log.warning(string.format(
                    "[starlight_auto_tier] 拥有星光OCR连续5次失败(可用=%s)，保留原策略不误降为 zero",
                    tostring(avail_start)
                ))
                save_full_debug("starlight_owned_ocr_miss")
            end
            local tier, next_bonus, next_obs, downgrade_solo = resolve_starlight_tier(
                avail, observe_enabled, self.opening_bonus, self.starlight_reserve_floor
            )
            if tier ~= "unknown" then
                if tier == "zero" and (downgrade_solo or self.defense_for_solo) then
                    if try_starlight_fallback(self, string.format("solo owned=%s", tostring(avail))) then
                        return enter_mir_with_star(self)
                    end
                    save_full_debug("starlight_insufficient_solo")
                    error(core.cannotOperateGameError(string.format(
                        "星光不足(%s < 70)，无法观测蜘蛛巢并保留伪单通，已中止任务（请先补充星光）",
                        tostring(avail)
                    )), 0)
                end
                self.opening_bonus = next_bonus
                self.observe_ego_gift = next_obs
                self.starlight_configured = true
                if tier == "reserve_hold" then
                    log.info(string.format(
                        "[starlight_auto_tier] 星光=%s，为轮换队保留至少%d星光：本轮不点开局恩惠",
                        tostring(avail), tonumber(self.starlight_reserve_floor) or 0
                    ))
                elseif tier == "zero" then
                    self.observe_ego_gift_selected = {}
                    self.require_spiderweb = false
                    self.use_starlight = true
                    if downgrade_solo or self.defense_for_solo then
                        self.defense_for_solo = false
                        self.defense_for_solo_state = nil
                    end
                    self.use_damage_p = false
                    local enabled_recovery_shops = false
                    if type(self.shop) == "table" then
                        local ig = type(self.shop.ignore_shop) == "table" and self.shop.ignore_shop or {}
                        if util.is_enabled(ig[1]) and util.is_enabled(ig[2]) and util.is_enabled(ig[3]) then
                            self.shop.ignore_shop = { 0, 0, 0, 1, 1 }
                            self.shop.do_not_buy = false
                            self.shop.do_not_fuse = false
                            self.shop.do_not_enhance = false
                            self.shop.fuse_switch = true
                            self.shop.allow_starlight_fuse = false
                            -- buy.lua 已限制经费≥200才刷新，提高上限至3避免高经费(如1377)只刷1次烂在手里。
                            if (tonumber(self.shop.max_normal_refresh) or 0) < 3 then
                                self.shop.max_normal_refresh = 3
                            end
                            enabled_recovery_shops = true
                        end
                    end
                    log.info(string.format(
                        "[starlight_auto_tier] 星光=%s(<70)，降档为 zero：不观测、不守备、不点恩惠，直接全员胜率P+Enter%s",
                        tostring(avail),
                        enabled_recovery_shops and "，并开启1–3F商店(不烧星光)" or ""
                    ))
                elseif tier == "observe_only" then
                    log.info(string.format(
                        "[starlight_auto_tier] 星光=%s(70–149)，档位=observe_only：保留观测+伪单通，不点20星芒开局恩惠以维持下局≥70",
                        tostring(avail)
                    ))
                else
                    log.info(string.format(
                        "[starlight_auto_tier] 星光=%s -> 档位=%s obs=%s bonus=[%s]",
                        tostring(avail), tier, tostring(next_obs), table.concat(next_bonus, ",")
                    ))
                end
            end
        elseif self.require_spiderweb and owned_start ~= nil and owned_start < 70 then
            if try_starlight_fallback(self, string.format("spiderweb owned=%s", tostring(owned_start))) then
                return enter_mir_with_star(self)
            end
            save_full_debug("starlight_owned_insufficient")
            error(core.cannotOperateGameError(string.format(
                "拥有星光不足(%d < 70)，无法观测必需饰品「赤红纠缠的蜘蛛巢」，已中止任务",
                owned_start
            )), 0)
        end
    else
        log.debug("星光档位已配置，跳过重复识别")
    end
    if type(coins) ~= "table" or #coins < 2 then
        save_full_debug("starlight_coins_missing")
        error(core.cannotOperateGameError("未找到星光界面coins锚点，无法选择初始恩惠"), 0)
    end
    local first_starlight = { coins[1] - 1800 * scale, coins[2] + 300 * scale }
    local starlights_X = {}
    local starlights_Y = {}
    for i = 1, 10 do
        local idx0 = i - 1
        starlights_X[i] = first_starlight[1] + (idx0 % 5) * 400 * scale
        starlights_Y[i] = first_starlight[2] + math.floor(idx0 / 5) * 480 * scale
    end

    local loop_count = 30
    local bonus_applied = false
    -- @debug-begin
    local _dbg_star_t0 = Auto.wall_s()
    local _dbg_bonus_mode = "none"
    -- @debug-end
    Auto.set_model("clam")

    local function step()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end
        if Auto.find_element("mirror/road_to_mir/bleed_gift_assets.png") then
            return "break"
        end
        if self.use_starlight
            and Auto.click_element("mirror/road_to_mir/dreaming_star/no_convert_star_to_cost_assets.png") then
            return "continue"
        end
        if not self.use_starlight
            and Auto.click_element("mirror/road_to_mir/dreaming_star/convert_star_to_cost_assets.png") then
            return "continue"
        end
        if Auto.click_element("mirror/road_to_mir/dreaming_star/select_star_confirm_assets.png", { model = "normal" }) then
            for _ = 1, 6 do
                if not Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png", { take_screenshot = true }) then
                    break
                end
                Auto.sleep(0.25)
            end
            return "break"
        end

        local opening_bonus = self.opening_bonus or {}
        local bonus_num = #opening_bonus
        local level_count = 0
        local level_plus_count = 0
        local level_plusplus_count = 0
        for i = 1, bonus_num do
            local v = opening_bonus[i]
            if v == 1 then
                level_count = level_count + 1
            elseif v == 2 then
                level_plus_count = level_plus_count + 1
            elseif v == 3 then
                level_plusplus_count = level_plusplus_count + 1
            end
        end
        if not bonus_applied and bonus_num > 0 then
            if level_count == bonus_num then
                Auto.click_element("mirror/road_to_mir/select_all_stars_assets.png")
                bonus_applied = true
                -- @debug-begin
                _dbg_bonus_mode = "all_lv1"
                -- @debug-end
            elseif level_plus_count == bonus_num then
                Auto.click_element("mirror/road_to_mir/select_all_stars_assets.png")
                Auto.click_element("mirror/road_to_mir/dreaming_star/level_one_bonus_assets.png")
                bonus_applied = true
                -- @debug-begin
                _dbg_bonus_mode = "all_lv2"
                -- @debug-end
            elseif level_plusplus_count == bonus_num then
                Auto.click_element("mirror/road_to_mir/select_all_stars_assets.png")
                Auto.click_element("mirror/road_to_mir/dreaming_star/level_two_bonus_assets.png")
                bonus_applied = true
                -- @debug-begin
                _dbg_bonus_mode = "all_lv3"
                -- @debug-end
            else
                for i = 1, bonus_num do
                    local v = opening_bonus[i]
                    if v >= 1 then
                        Auto.mouse_action_with_pos({ starlights_X[i], starlights_Y[i] })
                    end
                    if v == 2 then
                        Auto.mouse_action_with_pos({ starlights_X[i] - 80 * scale, starlights_Y[i] + 320 * scale })
                    elseif v == 3 then
                        Auto.mouse_action_with_pos({ starlights_X[i] + 80 * scale, starlights_Y[i] + 320 * scale })
                    end
                end
                bonus_applied = true
                -- @debug-begin
                _dbg_bonus_mode = "per_slot"
                -- @debug-end
            end
        end

        if Auto.find_element("mirror/road_to_mir/dreaming_star/dreaming_star_enter_assets.png") then
            if self.require_spiderweb then
                Auto.sleep(0.3)
                Auto.take_screenshot()
                local owned_now, avail_now = read_starlight_pair()
                log.info(string.format(
                    "[starlight] 点击完成前校验 拥有=%s 可用(转经费预览)=%s",
                    tostring(owned_now), tostring(avail_now)
                ))
                if owned_now ~= nil and owned_now < 70 then
                    save_full_debug("starlight_owned_insufficient")
                    error(core.cannotOperateGameError(string.format(
                        "选择恩惠后拥有星光不足(%d < 70)，无法观测必需饰品「赤红纠缠的蜘蛛巢」，已中止任务",
                        owned_now
                    )), 0)
                end
            end
            if Auto.click_element("mirror/road_to_mir/dreaming_star/dreaming_star_enter_assets.png") then
                Auto.sleep(0.5)
                return "continue"
            end
        end

        if call_retry() == false then
            return "false"
        end
        loop_count = loop_count - 1
        if loop_count % 5 == 0 then
            log.debug("进入镜牢识别次数剩余" .. tostring(loop_count) .. "次")
        end
        if loop_count < 20 then
            Auto.set_model("normal")
            Auto.mouse_to_blank({ move_back = false })
            log.debug("识别模式切换到正常模式")
        end
        if loop_count < 10 then
            Auto.set_model("aggressive")
            log.debug("识别模式切换到激进模式")
        end
        if loop_count < 0 then
            error(core.cannotOperateGameError("无法进入镜牢，不能进行下一步,请手动操作重试"), 0)
        end
        return nil
    end

    while true do
        local action = step()
        if action == "false" then
            return false
        end
        if action == "break" then
            break
        end
    end
    -- @debug-begin
    log.debug(string.format(
        "[starlight:dbg] enter_done bonus_mode=%s loops_used=%d dt=%.2fs",
        _dbg_bonus_mode, 30 - loop_count, Auto.wall_s() - _dbg_star_t0
    ))
    -- @debug-end
end
M.enter_mir_with_star = enter_mir_with_star
M.resolve_starlight_tier = resolve_starlight_tier
M.read_current_starlight = read_current_starlight
M.read_starlight_pair = read_starlight_pair

local function _click_init_gift_row(self, gift_id)
    -- 锚点兜底：以确认按钮为锚点，按实测偏移点选饰品行（随分辨率缩放）
    local confirm_pos = Auto.find_element("mirror/road_to_mir/select_init_ego_gifts_confirm_assets.png")
    if not confirm_pos then
        return false
    end
    local row_dy = { [1] = -490, [2] = -330, [3] = -170 }
    local dy = row_dy[gift_id]
    if dy == nil then
        return false
    end
    local s = cfg.set_win_size / 1080
    Auto.mouse_click({ confirm_pos[1] - 340 * s, confirm_pos[2] + dy * s })
    Auto.sleep(cfg.mouse_action_interval)
    return true
end
M._click_init_gift_row = _click_init_gift_row

local function select_init_ego_gift(self)
    local scroll = false
    local select_system = false
    local loop_count = 30
    Auto.set_model("clam")

    local team_system = self.system
    if self.opening_items then
        team_system = K.all_systems[self.opening_items_system + 1]
    end
    local start_gift_order = { 1, 2, 3 }
    if self.opening_items then
        start_gift_order = K.start_gift[self.opening_items_select + 1] or { 1, 2, 3 }
    end
    log.debug("开始选择初始EGO")

    local function step()
        -- 安全计数放在循环顶部，任何 continue 都跳不过它，保证有限轮内出结果
        loop_count = loop_count - 1
        if loop_count < 10 and Auto.get_model() ~= "aggressive" then
            Auto.set_model("aggressive")
            log.debug("识别模式切换到激进模式")
        elseif loop_count < 20 and Auto.get_model() == "clam" then
            Auto.set_model("normal")
            Auto.mouse_to_blank({ move_back = false })
            log.debug("识别模式切换到正常模式")
        end
        if loop_count % 5 == 0 then
            log.debug("选择藏品识别次数剩余" .. tostring(loop_count) .. "次")
        end

        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
            Auto.mouse_to_blank()
            return "continue"
        end

        local want_observe = util.is_enabled(self.observe_ego_gift)
            and type(self.observe_ego_gift_selected) == "table"
            and #self.observe_ego_gift_selected > 0

        -- 如果未启用观测或启用了但未选择饰品，关闭观测饰品按钮
        if not want_observe then
            Auto.click_element("mirror/road_to_mir/activate_gift_search_on_assets.png")
        end
        -- 如果已经进入观测饰品页面,则跳过初始EGO选择
        if Auto.find_element("mirror/road_to_mir/observe_ego_gift/bleed.png", { my_crop = self.observe_bbox })
            or Auto.find_element("mirror/road_to_mir/observe_ego_gift/burn.png", { my_crop = self.observe_bbox }) then
            log.info("初始饰品页已进入观测EGO饰品界面")
            return "break"
        end
        if Auto.find_element("mirror/theme_pack/feature_theme_pack_assets.png") then
            if self.require_spiderweb and not self.spiderweb_confirmed then
                save_full_debug("init_gift_skipped_observe")
                error(core.cannotOperateGameError(
                    "未进入观测饰品界面即进入主题包，未能获取必需饰品「赤红纠缠的蜘蛛巢」，已中止任务"
                ), 0)
            end
            return "break"
        end

        if (team_system == "slash" or team_system == "pierce" or team_system == "blunt") and not scroll then
            while true do
                local slash_button = Auto.find_element("mirror/road_to_mir/slash_gift_1.png")
                if not slash_button then
                    break
                end
                Auto.mouse_drag({ slash_button[1], slash_button[2] }, { drag_time = 0.2, dx = 0, dy = -400 })
                Auto.sleep(0.5)
                if Auto.find_element("mirror/road_to_mir/blunt_gift_1_assets.png", { take_screenshot = true }) then
                    scroll = true
                    break
                end
            end
        end

        if Auto.click_element("mirror/road_to_mir/" .. tostring(team_system) .. "_gift_assets.png")
            and not select_system then
            select_system = true
            return "continue"
        end

        -- 按优先级逐个尝试点饰品，识别降级：阈值 0.8→0.7→锚点坐标
        for _, gift_id in ipairs(start_gift_order) do
            local target = "mirror/road_to_mir/select_init_gift/"
                .. tostring(team_system)
                .. "_ego_gift_"
                .. tostring(gift_id)
                .. ".png"
            local clicked = Auto.click_element(target)
            if not clicked then
                clicked = Auto.click_element(target, { threshold = 0.7 })
                if not clicked then
                    self:_click_init_gift_row(gift_id)
                end
            end
        end

        -- 如果选择观测饰品且选择了饰品，则必须确认观测开关已处于 ON 状态才允许点击确认进入
        if want_observe then
            local observe_on = Auto.find_element("mirror/road_to_mir/activate_gift_search_on_assets.png", { threshold = 0.78 })
            if not observe_on then
                local clicked_off = Auto.click_element("mirror/road_to_mir/activate_gift_search_off_assets.png", { threshold = 0.75 })
                log.info(string.format(
                    "初始饰品页：饰品观测尚未开启，尝试点击开启 clicked_off=%s (剩余重试=%d)",
                    tostring(clicked_off), loop_count
                ))
                if clicked_off then
                    Auto.sleep(0.45)
                    Auto.take_screenshot()
                    observe_on = Auto.find_element("mirror/road_to_mir/activate_gift_search_on_assets.png", { threshold = 0.78 })
                end
            end
            if not observe_on then
                if loop_count < 0 then
                    save_full_debug("init_gift_observe_toggle_failed")
                    if self.require_spiderweb then
                        error(core.cannotOperateGameError(
                            "初始饰品页未能开启饰品观测开关(可能星光不足70或按钮未匹配)，无法获取「赤红纠缠的蜘蛛巢」，已中止任务"
                        ), 0)
                    end
                    log.error("无法开启饰品观测开关，尝试回到初始界面")
                    call_back_init_menu()
                    return "break"
                end
                return "continue"
            end
        end

        if Auto.click_element("mirror/road_to_mir/select_init_ego_gifts_confirm_assets.png") then
            log.info(string.format("初始饰品页点击确认 (want_observe=%s)", tostring(want_observe)))
            Auto.sleep(1)
            return "continue"
        end

        if call_retry() == false then
            return "false"
        end
        if loop_count < 0 then
            save_full_debug("init_gift_loop_timeout")
            if self.require_spiderweb then
                error(core.cannotOperateGameError(
                    "初始饰品页超时未完成，未能进入观测获取「赤红纠缠的蜘蛛巢」，已中止任务"
                ), 0)
            end
            log.error("无法进入镜牢,尝试回到初始界面")
            call_back_init_menu()
            return "break"
        end
        return nil
    end

    while true do
        local action = step()
        if action == "false" then
            return false
        end
        if action == "break" then
            break
        end
    end
    -- @debug-begin
    log.debug(string.format(
        "[init_gift:dbg] done system=%s scroll=%s loops_used=%d",
        tostring(select_system), tostring(scroll), 30 - loop_count
    ))
    -- @debug-end
end
M.select_init_ego_gift = select_init_ego_gift

local function select_mirror_team(self)
    local chance_to_select_team = 5
    while not team_formation_mod.select_battle_team(self.team_number) do
        chance_to_select_team = chance_to_select_team - 1
        if chance_to_select_team < 0 then
            log.error("无法寻得队伍")
            error(core.unableToFindTeamError("无法寻得队伍，请检查队伍名称是否为默认名称"), 0)
        end
    end
    -- 加载编队码（如果启用）
    local cfg_config = cfg.config or cfg
    local teams = cfg_config.teams
    local team_setting = teams and teams[tostring(self.team_order)]
    if team_setting and team_setting.use_team_code and team_setting.team_code
        and team_setting.team_code ~= "" then
        if not team_formation_mod.load_team_code_in_game(team_setting.team_code) then
            log.warning("编队码加载失败，继续使用当前队伍配置")
        end
    end
    local loop_count = 30
    Auto.set_model("clam")
    while Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png") == nil do
        if Auto.take_screenshot() ~= nil then
            loop_count = loop_count - 1
            if loop_count % 5 == 0 then
                log.debug("选择队伍识别次数剩余" .. tostring(loop_count) .. "次")
            end
            if loop_count < 20 then
                Auto.set_model("normal")
                Auto.mouse_to_blank({ move_back = false })
                log.debug("识别模式切换到正常模式")
            end
            if loop_count < 10 then
                Auto.set_model("aggressive")
                log.debug("识别模式切换到激进模式")
            end
            if loop_count < 5 then
                local cur_res = Auto.find_language_text("平均", "current")
                if cur_res ~= false and cur_res ~= nil then
                    log.info("[ocr_need] slot=prepare_avg_lvl hit=true")
                    -- @debug-begin
                    if type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "ocr_need_avg_lvl", nil, { slot = "prepare_avg_lvl" }, nil)
                    end
                    -- @debug-end
                    Auto.click_element("mirror/road_to_mir/enter_mirror_confirm.png")
                end
            end
            if loop_count < 0 then
                log.error("无法进入镜牢,尝试回到初始界面")
                call_back_init_menu()
                break
            end
            if call_retry() == false then
                return false
            end
            if not Auto.click_element("mirror/road_to_mir/level_confirm_assets.png")
                and Auto.click_element("mirror/road_to_mir/select_team_confirm_assets.png")
            then
                Auto.sleep(0.5)
                loop_count = loop_count - 1
            end
        end
    end

    Auto.sleep(3)
end
M.resolve_owned_starlight = resolve_owned_starlight
M.select_mirror_team = select_mirror_team
M._find_starlight_fallback_team = find_starlight_fallback_team
M._in_team_selection_screen = in_team_selection_screen
M._try_starlight_fallback = try_starlight_fallback

return M
