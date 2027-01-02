-- battle_parts/flow.lua: Battle:fight main loop.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local event_handling = require("shared.battle.event_handling")
local common = require("shared.battle.battle_parts.common")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")

local M = {}

local function format_match_rate(fail_count, total_count)
    if total_count == 0 then
        return "100"
    end
    local rate = (1 - fail_count / total_count) * 100
    if rate == math.floor(rate) then
        return string.format("%.1f", rate)
    end
    return tostring(rate)
end

local is_enabled = util.is_enabled

local function fight(self, opts)
    local req = opts or {}
    local avoid_skill_3 = req.avoid_skill_3 == true
    local defense_first_round = req.defense_first_round == true
    local infinite_battle = req.infinite_battle == true
    local defense_all_time = req.defense_all_time == true
    local defense_on_turn1 = req.defense_on_turn1 == true
    local choice_event_handling = req.choice_event_handling ~= false
    local combat_count = req.combat_count or 1
    local defense_for_solo_state = req.defense_for_solo_state
    local prioritize_skill_3 = req.prioritize_skill_3 == true
    local use_damage_p = req.use_damage_p == true or self.use_damage_p == true
    local normal_defense_turns = tonumber(req.normal_defense_turns) or 0
    local focused_defense_turns = tonumber(req.focused_defense_turns) or 0
    local defeat_limit = tonumber(req.defeat_limit)
    local pseudo_solo = req.pseudo_solo == true

    local chance = self.INIT_CHANCE
    local waiting = self:_update_wait_time()
    local total_count = 0
    local fail_count = 0
    local in_mirror = false
    local first_battle_reward = nil
    local event_chance = 15
    local turn_ocr_bbox = nil
    if defense_all_time then
        self.defense_all_time = true
    end
    if defense_on_turn1 then
        defense_first_round = true
        turn_ocr_bbox = Auto.get_bbox("battle/turn_ocr_assets.png")
    end

    local first_turn = true
    local turn_index = 1
    local acted_this_turn = false
    local defense_for_solo_used_this_turn = false
    local deferred_streak = 0
    local start_time = Auto.wall_s()
    local battle_t0 = start_time
    local last_turn_t = start_time
    local turns_acted = 0
    local turn_sum_s = 0
    local max_turn_s = 0
    local def_turns = 0
    local end_reason = "unknown"
    self.last_op_info = nil
    -- @debug-begin
    local _dbg_turn_polls = 0
    local _dbg_turn_miss = 0
    local _dbg_last_op_dt = 0
    -- @debug-end

    local function record_turn_elapsed(now)
        if turns_acted > 0 then
            local tdt = math.max(0, now - last_turn_t)
            turn_sum_s = turn_sum_s + tdt
            if tdt > max_turn_s then max_turn_s = tdt end
            -- @debug-begin
            log.debug(string.format(
                "[battle:dbg] turn_done turn=%d dur=%.2fs op_dt=%.2fs polls=%d miss=%d wait=%.2fs",
                turns_acted, tdt, _dbg_last_op_dt, _dbg_turn_polls, _dbg_turn_miss, waiting
            ))
            _dbg_turn_polls = 0
            _dbg_turn_miss = 0
            -- @debug-end
            last_turn_t = now
        end
    end

    local function finish_battle(ret)
        local now = Auto.wall_s()
        local dur = math.max(0, now - battle_t0)
        if turns_acted > 0 then
            local tail = math.max(0, now - last_turn_t)
            if tail > max_turn_s then max_turn_s = tail end
            turn_sum_s = turn_sum_s + tail
        end
        local avg_turn = turns_acted > 0 and (turn_sum_s / turns_acted) or 0
        local op_info = type(self.last_op_info) == "table" and self.last_op_info or {}
        self.last_battle_stats = {
            end_reason = end_reason,
            dur_s = dur,
            turns = turns_acted,
            avg_turn_s = avg_turn,
            max_turn_s = max_turn_s,
            polls = total_count,
            miss = fail_count,
            creature = op_info.is_creature == true,
            dmg_p = use_damage_p,
            def_turns = def_turns,
            fail_times = tonumber(self.fail_times) or 0,
        }
        log.info(string.format(
            "[battle] end=%s dur=%.1fs turns=%d avg_turn=%.1fs max_turn=%.1fs polls=%d miss=%d rate=%s%% creature=%s dmg_p=%s def_turns=%d fail_times=%d",
            tostring(end_reason), dur, turns_acted, avg_turn, max_turn_s, total_count, fail_count,
            format_match_rate(fail_count, total_count),
            tostring(op_info.is_creature == true),
            tostring(use_damage_p),
            def_turns,
            tonumber(self.fail_times) or 0
        ))
        return ret
    end

    local function perform_battle_operation()
        -- @debug-begin
        local _dbg_op_t0 = Auto.wall_s()
        -- @debug-end
        local limited_defense_succeeded, deferred = self:_battle_operation({
            first_turn = first_turn,
            turn_index = turn_index,
            defense_first_round = defense_first_round,
            normal_defense_turns = normal_defense_turns,
            focused_defense_turns = focused_defense_turns,
            avoid_skill_3 = avoid_skill_3,
            prioritize_skill_3 = prioritize_skill_3,
            use_damage_p = use_damage_p,
            defense_for_solo_state = defense_for_solo_state,
            defense_for_solo_used_this_turn = defense_for_solo_used_this_turn,
            bypass_anchor_wait = deferred_streak >= 2,
        })
        if deferred then
            deferred_streak = deferred_streak + 1
            log.debug(string.format("[battle:dbg] op_deferred turn=%d streak=%d polls=%d", turn_index, deferred_streak, total_count))
            return false
        end
        deferred_streak = 0
        if not acted_this_turn then
            local now_op = Auto.wall_s()
            if turns_acted > 0 then
                record_turn_elapsed(now_op)
            end
            turns_acted = turns_acted + 1
            last_turn_t = now_op
            -- @debug-begin
            _dbg_last_op_dt = now_op - _dbg_op_t0
            -- @debug-end
            if type(self.last_op_info) == "table" and self.last_op_info.used_defense then
                def_turns = def_turns + 1
            end
        end
        acted_this_turn = true
        defense_for_solo_used_this_turn = defense_for_solo_used_this_turn or limited_defense_succeeded
        return true
    end

    -- One polling pass: returns "continue", "break", or { done = true, value = v }.
    local function poll_once()
        if Auto.take_screenshot() == nil then
            return "continue"
        end
        if Auto.get_restore_time() ~= nil then
            start_time = math.max(start_time, Auto.get_restore_time())
        end
        if not infinite_battle and retry_mod.check_times(start_time, 900 + 300 * combat_count, false) then
            end_reason = "timeout"
            log.warning(string.format("[battle] 战斗超时(%.1fs)，返回主界面", Auto.wall_s() - battle_t0))
            back_init_menu_mod.back_init_menu()
            return false, true
        end

        total_count = total_count + 1
        -- @debug-begin
        _dbg_turn_polls = _dbg_turn_polls + 1
        -- @debug-end

        if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
            if infinite_battle then return "continue" end
            end_reason = "legend"
            return false, true
        end

        if Auto.find_element("base/waiting_assets.png") then
            Auto.sleep(0.5)
            return "continue"
        end

        if not in_mirror and Auto.find_element("battle/in_mirror_assets.png", { model = "aggressive" }) then
            in_mirror = true
        end

        local view_status = Auto.find_element("battle/view_status_assets.png", { model = "clam" })
        if view_status then
            local my_scale = common.scale()
            Auto.mouse_click({ view_status[1] + 100 * my_scale, view_status[2] - 500 * my_scale })
            return "continue"
        end

        if Auto.find_element("battle/pause_assets.png") then
            Auto.sleep(2 * waiting)
            chance = self.INIT_CHANCE
            if acted_this_turn then
                turn_index = turn_index + 1
                acted_this_turn = false
            end
            first_turn = false
            defense_for_solo_used_this_turn = false
            return "continue"
        end

        if Auto.find_element("battle/dead_all.png") then
            local limit = tonumber(defeat_limit)
            if limit == nil then
                limit = defense_for_solo_state ~= nil and 1 or 5
            else
                limit = math.max(1, math.floor(limit))
            end
            local will_reach_limit = (self.fail_times + 1) >= limit
            local option_index = will_reach_limit and 1 or 2
            local res = common.dismiss_dead_all({
                option_index = option_index,
                max_attempts = 3,
                settle_s = 0.5,
                after_option_s = 0.3,
                after_confirm_s = 0.8,
                log_prefix = "[battle]",
            })
            if not res.closed then
                log.warning(string.format(
                    "[battle] 全灭界面(dead_all)未能关闭，暂不计入 fail_times option=%d branch=%s attempts=%d",
                    option_index, tostring(res.branch), tonumber(res.attempts) or 0
                ))
                return "continue"
            end
            start_time = Auto.wall_s()
            self.fail_times = self.fail_times + 1
            log.info(string.format(
                "[battle] 检测到全灭界面(dead_all) option=%d fail_times=%d turns=%d",
                option_index, self.fail_times, turns_acted
            ))
            defense_for_solo_used_this_turn = false
            if self:reached_defeat_limit(defense_for_solo_state, defeat_limit) then
                end_reason = "defeat"
                return false, true
            end
            return "continue"
        end

        if in_mirror and not is_enabled(cfg.fight_to_last_man) and not pseudo_solo and not infinite_battle then
            local dead_position = Auto.find_element("battle/dead.png")
            if dead_position then
                local my_scale = common.scale()
                local dead_bbox = {
                    dead_position[1] - 100 * my_scale,
                    dead_position[2] - 30 * my_scale,
                    dead_position[1] + 100 * my_scale,
                    dead_position[2] + 30 * my_scale,
                }
                local dead_hit = Auto.find_element("battle/dead.png", { threshold = 0.86, my_crop = dead_bbox }) ~= nil
                if dead_hit then
                    log.info("[ocr_tpl] hit=battle/dead.png slot=flow_dead")
                else
                    local ocr_dead = Auto.find_language_text("阵亡", "dead", dead_bbox)
                    dead_hit = ocr_dead ~= false
                    log.info("[ocr_tpl] fallback=flow_dead hit=" .. tostring(dead_hit))
                    -- @debug-begin
                    if type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "ocr_fb_flow_dead", dead_bbox, { slot = "flow_dead", ocr_hit = dead_hit }, nil)
                    end
                    -- @debug-end
                end
                if dead_hit then
                    log.info(string.format("[battle] 检测到阵亡提示，执行放弃重开 turns=%d", turns_acted))
                    end_reason = "give_up"
                    while true do
                        Auto.mouse_to_blank()
                        if Auto.take_screenshot() ~= nil then
                            if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
                                return false, true
                            end
                            if Auto.click_element("battle/give_up_assets.png") then
                                Auto.sleep(2)
                                return false, true
                            end
                            Auto.click_element("battle/setting_assets.png")
                        end
                    end
                end
            end
        end

        if infinite_battle and defense_on_turn1 then
            local ok, err = pcall(function()
                if turn_ocr_bbox == nil then
                    error("turn_ocr_bbox is nil", 0)
                end
                local sc = common.crop_current_frame(turn_ocr_bbox)
                local result = Auto.ocr_img(sc)
                local m = string.match(table.concat((result and result.txts) or {}), "%d+")
                self.cur_turn = m and tonumber(m) or -1
                if self.cur_turn == 1 then
                    first_turn = true
                end
            end)
            if not ok then
                if util.is_cancel(err) then error(err, 0) end
                self.cur_turn = -1
            end
        end

        if fail_count >= 10 or self.identify_keyword_turn == false then
            if string.find(common.ocr_turn_assets_text(), "turn", 1, true) then
                if perform_battle_operation() then
                    chance = self.INIT_CHANCE
                    waiting = self:_update_wait_time(waiting, false, total_count)
                    self.identify_keyword_turn = false
                end
                return "continue"
            end
        elseif fail_count >= 5 then
            if Auto.click_element("battle/turn_assets.png") or Auto.find_element("battle/win_rate_assets.png") then
                if perform_battle_operation() then
                    chance = self.INIT_CHANCE
                    waiting = self:_update_wait_time(waiting, false, total_count)
                end
                return "continue"
            end
        elseif Auto.find_element("battle/more_information_assets.png") or Auto.find_element("battle/win_rate_assets.png") then
            if perform_battle_operation() then
                chance = self.INIT_CHANCE
                waiting = self:_update_wait_time(waiting, false, total_count)
            end
            return "continue"
        end

        if chance < 5 then
            if not infinite_battle then Auto.mouse_to_blank() end
            if string.find(common.ocr_turn_assets_text(), "turn", 1, true)
                or Auto.click_element("battle/turn_assets.png")
                or Auto.find_element("battle/win_rate_assets.png")
                or Auto.find_element("battle/win_rate_card.png", { threshold = 0.75 })
            then
                if perform_battle_operation() then
                    chance = self.INIT_CHANCE
                    waiting = self:_update_wait_time(waiting, false, total_count)
                end
                return "continue"
            end
        end

        if chance == 1 then
            if not infinite_battle then Auto.mouse_to_blank() end
            local rate_tpl = Auto.find_element("battle/win_rate_card.png", { threshold = 0.72 })
                or Auto.find_element("battle/win_rate_assets.png", { threshold = 0.72 })
            local rate_hit = rate_tpl ~= nil
            if rate_hit then
                log.info("[ocr_tpl] hit=win_rate slot=flow_rate")
            else
                rate_hit = Auto.find_language_text("胜率", "rate") and true or false
                log.info("[ocr_tpl] fallback=flow_rate hit=" .. tostring(rate_hit))
                -- @debug-begin
                if rate_hit and type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("ocr", "ocr_fb_flow_rate", nil, { slot = "flow_rate", ocr_hit = rate_hit }, nil)
                end
                -- @debug-end
            end
            if rate_hit then
                if perform_battle_operation() then
                    chance = self.INIT_CHANCE
                    waiting = self:_update_wait_time(waiting, false, total_count)
                    Auto.sleep(1)
                    if not Auto.find_element("battle/pause_assets.png") then
                        self.mouse_click_rate = true
                    end
                end
                return "continue"
            end
        end

        if self.mouse_click_rate and Auto.find_element("battle/win_rate_card.png", { threshold = 0.75 }) then
            if perform_battle_operation() then
                chance = self.INIT_CHANCE
                waiting = self:_update_wait_time(waiting, false, total_count)
            end
        end

        if choice_event_handling
            and Auto.find_element("event/choices_assets.png")
            and Auto.find_element("event/select_first_option_assets.png")
        then
            if event_chance > 5 then
                Auto.click_element("event/select_first_option_assets.png")
                event_chance = event_chance - 1
            elseif event_chance > 0 then
                Auto.click_element("event/select_first_option_assets.png", { find_type = "image_with_multiple_targets" })
                event_chance = event_chance - 1
            else
                Auto.click_element("event/select_first_option_assets.png", { find_type = "image_with_multiple_targets" })
                local finishes_bbox = Auto.get_bbox("event/continue_assets.png")
                local ev_fin_tpl = nil
                for _, tpl in ipairs({
                    "event/continue_assets.png",
                    "event/proceed_assets.png",
                    "event/commence_assets.png",
                    "event/commence_battle_assets.png",
                }) do
                    if Auto.find_element(tpl, { my_crop = finishes_bbox, threshold = 0.78 }) then
                        ev_fin_tpl = tpl
                        break
                    end
                end
                local ev_fin_hit = ev_fin_tpl ~= nil
                if ev_fin_hit then
                    log.info("[ocr_tpl] hit=" .. tostring(ev_fin_tpl) .. " slot=flow_event_finish")
                else
                    ev_fin_hit = Auto.find_text_element({
                        "conti", "proc", "comme", "choices", "confirm", "行判", "始战", "继续",
                    }, finishes_bbox) and true or false
                    log.info("[ocr_tpl] fallback=flow_event_finish hit=" .. tostring(ev_fin_hit))
                    -- @debug-begin
                    if ev_fin_hit and type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "ocr_fb_flow_ev_fin", finishes_bbox, { slot = "flow_event_finish", ocr_hit = ev_fin_hit }, nil)
                    end
                    -- @debug-end
                end
                if ev_fin_hit then
                    Auto.mouse_click({
                        math.floor((finishes_bbox[1] + finishes_bbox[3]) / 2),
                        math.floor((finishes_bbox[2] + finishes_bbox[4]) / 2),
                    })
                    if not infinite_battle then end_reason = "event_continue" end
                    return infinite_battle and "continue" or "break"
                end
                event_chance = -1
            end
        end

        if choice_event_handling then
            if Auto.find_element("event/perform_the_check_feature_assets.png") then
                event_handling.decision_event_handling()
            end
            if Auto.click_element("event/continue_assets.png")
                or Auto.click_element("event/proceed_assets.png")
                or Auto.click_element("event/commence_assets.png")
                or Auto.click_element("event/skip_assets.png", { times = 6 })
            then
                return "continue"
            end
        end

        if Auto.find_element("mirror/road_in_mir/select_encounter_reward_card_assets.png") then
            if not infinite_battle then end_reason = "reward_card" end
            return infinite_battle and "continue" or "break"
        end

        if not self.is_tool then
            local random_number = math.random(-10, 10)
            local height = common.win_size()
            local width = math.floor(height * 16 / 9)
            Auto.mouse_click({ math.floor(width / 2) - random_number, math.floor(height / 2) + random_number }, { times = 1 })
            Auto.sleep(0.15)
        end

        if Auto.find_element("battle/battle_finish_confirm_assets.png")
            or Auto.find_element("mirror/claim_reward/battle_statistics_assets.png")
        then
            Auto.sleep(1)
            if Auto.click_element("base/leave_up_assets.png") then
                Auto.click_element("base/leave_up_confirm_assets.png")
                return "continue"
            end
            if self.first_battle then
                if Auto.find_element("battle/clear_rewards_EXP_1_assets.png")
                    or Auto.find_element("battle/clear_rewards_EXP_2_assets.png")
                    or Auto.find_element("battle/clear_rewards_EXP_3_assets.png")
                then
                    first_battle_reward = "EXP"
                end
                if Auto.find_element("battle/clear_rewards_thread_assets.png") then
                    first_battle_reward = "thread"
                end
            end
            Auto.click_element("battle/battle_finish_confirm_assets.png")
            if not infinite_battle then end_reason = "victory" end
            return infinite_battle and "continue" or "break"
        end

        if Auto.find_element("mirror/road_in_mir/legend_assets.png")
            or Auto.find_element("mirror/road_in_mir/acquire_ego_gift_card.png")
        then
            if not infinite_battle then end_reason = "post_battle" end
            return infinite_battle and "continue" or "break"
        end

        if chance <= (math.floor(self.INIT_CHANCE / 2) + 1) and Auto.find_element("teams/identify_assets.png") then
            if not infinite_battle then end_reason = "team_page" end
            return infinite_battle and "continue" or "break"
        end

        if Auto.click_element("battle/continue_assets.png") then
            return "continue"
        end
        if retry_mod.retry() == false then
            end_reason = "retry_fail"
            return false, true
        end

        chance = chance - 1
        Auto.sleep(waiting)
        waiting = self:_update_wait_time(waiting, true, total_count)
        fail_count = fail_count + 1
        -- @debug-begin
        _dbg_turn_miss = _dbg_turn_miss + 1
        if fail_count % 5 == 0 then
            log.debug(string.format("[battle:dbg] poll_miss miss=%d total=%d chance=%d wait=%.2fs", fail_count, total_count, chance, waiting))
        end
        -- @debug-end
        if chance < 0 then
            if not infinite_battle then end_reason = "stalled" end
            return infinite_battle and "continue" or "break"
        end
        return "continue"
    end

    self.fail_times = 0
    if type(defense_for_solo_state) == "table" and type(defense_for_solo_state.begin_battle) == "function" then
        defense_for_solo_state:begin_battle()
    end
    while self.running do
        local res, should_return = poll_once()
        if should_return then
            return finish_battle(res)
        end
        if res == "break" then
            break
        end
    end
    if not self.running and end_reason == "unknown" then
        end_reason = "stopped"
    end

    self.defense_all_time = false
    log.debug(
        "此次战斗匹配失败次数" .. tostring(fail_count)
        .. " 匹配总次数" .. tostring(total_count)
        .. " 匹配成功率" .. format_match_rate(fail_count, total_count) .. "%"
    )
    return finish_battle(self.first_battle and first_battle_reward or nil)
end

M.fight = fight

util.register("shared.battle.battle_parts.flow", M)
return M
