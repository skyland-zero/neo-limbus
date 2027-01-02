-- battle_parts/operation.lua: Battle._battle_operation (choose and execute battle start action).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local common = require("shared.battle.battle_parts.common")
local defense_part = require("shared.battle.battle_parts.defense")
local strategies = require("shared.battle.strategies")
local retry_mod = require("shared.system.retry")

local M = {}

local function press_auto_p(use_damage_p)
    Auto.key_press("p")
    if use_damage_p then
        -- Limbus cycles Win Rate -> Damage on the second 'p' press.
        Auto.sleep(0.18)
        Auto.key_press("p")
    end
end

local BATTLE_ANCHOR_WAIT_SECONDS = 3.0

local function has_battle_anchors()
    local has_gears = Auto.find_element("battle/gear_left.png", { threshold = 0.75 }) ~= nil
        and Auto.find_element("battle/gear_right.png", { threshold = 0.75 }) ~= nil
    if has_gears then return true end
    return Auto.find_element("battle/schadenfreude_left.png") ~= nil
        or Auto.find_element("battle/schadenfreude_right.png") ~= nil
end

local function wait_for_battle_anchors(timeout_s)
    if has_battle_anchors() then return true end
    local deadline = Auto.now_s() + (tonumber(timeout_s) or BATTLE_ANCHOR_WAIT_SECONDS)
    while Auto.now_s() < deadline do
        Auto.sleep(0.15)
        if Auto.take_screenshot() ~= nil and has_battle_anchors() then
            return true
        end
    end
    return false
end

local function battle_operation(self, opts)
    local req = opts or {}
    local first_turn = req.first_turn
    local turn_index = tonumber(req.turn_index) or (first_turn and 1 or 2)
    local defense_first_round = req.defense_first_round
    local normal_defense_turns = tonumber(req.normal_defense_turns) or 0
    local focused_defense_turns = tonumber(req.focused_defense_turns) or 0
    local avoid_skill_3 = req.avoid_skill_3
    local prioritize_skill_3 = req.prioritize_skill_3 == true
    local use_damage_p = req.use_damage_p == true or self.use_damage_p == true
    local defense_for_solo_state = req.defense_for_solo_state
    local defense_for_solo_used_this_turn = req.defense_for_solo_used_this_turn == true
    local is_dynamic_solo = type(defense_for_solo_state) == "table"
        and defense_for_solo_state.is_dynamic == true
        and type(defense_for_solo_state.should_defend) == "function"

    Auto.mouse_click_blank()
    if is_dynamic_solo and not defense_for_solo_used_this_turn then
        if req.bypass_anchor_wait == true then
            log.warning(string.format(
                "伪单通连续等待战斗操作锚点超时，跳过锚点等待降级继续 [turn=%d]",
                turn_index
            ))
        else
            -- @debug-begin
            local _dbg_anc_t0 = Auto.wall_s()
            -- @debug-end
            if not wait_for_battle_anchors(req.anchor_wait_s or BATTLE_ANCHOR_WAIT_SECONDS) then
                log.info(string.format(
                    "伪单通等待战斗操作锚点超时，暂缓本帧操作 [turn=%d]",
                    turn_index
                ))
                return false, true
            end
            -- @debug-begin
            log.debug(string.format("[battle:op:dbg] anchors_ready turn=%d dt=%.2fs", turn_index, Auto.wall_s() - _dbg_anc_t0))
            -- @debug-end
        end
    end

    local is_creature_battle = not Auto.find_element("battle/gear_left.png", { threshold = 0.75 }) and (
        Auto.find_element("battle/schadenfreude_left.png")
        or Auto.find_element("battle/schadenfreude_right.png")
    )
    local use_limited_defense = false
    if defense_for_solo_state ~= nil and not defense_for_solo_used_this_turn then
        if is_dynamic_solo then
            local slot_geo = nil
            local refresh_geo = nil
            if type(defense_part.get_battle_slot_geometry) == "function" then
                slot_geo = defense_part.get_battle_slot_geometry(is_creature_battle)
                refresh_geo = function()
                    return defense_part.get_battle_slot_geometry(is_creature_battle)
                end
            end
            use_limited_defense = defense_for_solo_state:should_defend(slot_geo, refresh_geo) == true
        else
            use_limited_defense = (tonumber(defense_for_solo_state.remaining_turns) or 0) > 0
        end
    end
    local use_split_defense = not defense_for_solo_used_this_turn
        and strategies.should_split_defend(turn_index, is_creature_battle, normal_defense_turns, focused_defense_turns)
    local use_first_round_defense = (first_turn and defense_first_round and not defense_for_solo_used_this_turn)
        or use_split_defense
    local limited_defense_succeeded = false
    local defense_solution = self._defense_this_round
    if use_limited_defense or use_first_round_defense or self.defense_all_time then
        if is_creature_battle then
            defense_solution = self._defense_this_round_creature
        else
            defense_solution = self._defense_this_round
        end
    end

    local msg
    if use_limited_defense or use_first_round_defense then
        local solo_before = defense_for_solo_state and defense_for_solo_state.remaining_turns or nil
        if use_limited_defense then
            msg = "小指良单通连续防御（原剩余" .. tostring(solo_before) .. "回合），开始战斗"
        elseif use_split_defense and (normal_defense_turns > 1 or focused_defense_turns > 1) then
            msg = string.format(
                "分战守备第%d回合（%s战），开始战斗",
                turn_index,
                is_creature_battle and "集中" or "常规"
            )
        else
            msg = "第一回合全员防御，开始战斗"
        end
        if defense_solution() == false then
            if use_limited_defense then
                msg = "小指良单通连续防御失败，本回合改为P+Enter"
            else
                msg = "第一回合全员防御失败，本场战斗改为P+Enter"
            end
            press_auto_p(use_damage_p)
            Auto.sleep(0.5)
            Auto.key_press("enter")
        elseif use_limited_defense then
            defense_for_solo_state:consume_turn()
            limited_defense_succeeded = true
            msg = string.format(
                "小指良单通连续防御（%s→%s回合），开始战斗",
                tostring(solo_before),
                tostring(defense_for_solo_state.remaining_turns)
            )
            log.info("小指良单通连续防御已执行，剩余 " .. tostring(defense_for_solo_state.remaining_turns) .. " 回合")
            if defense_for_solo_state.remaining_turns == 0 then
                log.info("本次镜牢的连续防御已完成，后续回合恢复普通战斗操作")
            end
        end
        Auto.sleep(2)
        if not Auto.find_element("battle/pause_assets.png", { take_screenshot = true }) then
            press_auto_p(use_damage_p)
            Auto.sleep(0.5)
            Auto.key_press("enter")
        end
    elseif self.defense_all_time then
        msg = "使用全员防御模式开始战斗"
        defense_solution()
    elseif (avoid_skill_3 or prioritize_skill_3) and Auto.find_element("battle/gear_left.png", { threshold = 0.9 }) then
        local use_prioritize_skill_3 = prioritize_skill_3 and not avoid_skill_3
        local mode_name
        if use_prioritize_skill_3 then
            mode_name = "优先"
        else
            mode_name = "避免"
        end
        msg = "使用" .. mode_name .. "3技能模式开始战斗"
        if self._chain_battle(use_prioritize_skill_3) == false then
            msg = "使用" .. mode_name .. "三技能的链接战失败，本场战斗改为P+Enter"
            press_auto_p(use_damage_p)
            Auto.sleep(0.5)
            Auto.key_press("enter")
        end
        Auto.sleep(2)
        if not Auto.find_element("battle/pause_assets.png", { take_screenshot = true }) then
            press_auto_p(use_damage_p)
            Auto.sleep(0.5)
            Auto.key_press("enter")
        end
    else
        press_auto_p(use_damage_p)
        Auto.sleep(0.5)
        Auto.key_press("enter")
        msg = use_damage_p and "使用双P(伤害)+Enter开始战斗" or "使用P+Enter开始战斗"
        if self.mouse_click_rate then
            local my_scale = common.scale()
            local pos = Auto.find_element("battle/win_rate_card.png", { threshold = 0.75 })
            if pos then
                Auto.mouse_click({ pos[1] + 50 * my_scale, pos[2] - 50 * my_scale })
            end
            Auto.click_element("battle/gear_right.png", { threshold = 0.75 })
            local entered_cr = false
            local cr_deadline = Auto.now_s() + 2.5
            while Auto.now_s() < cr_deadline do
                Auto.sleep(0.35)
                if Auto.take_screenshot() ~= nil
                    and Auto.find_element("battle/pause_assets.png", { threshold = 0.75 })
                then
                    entered_cr = true
                    break
                end
            end
            if not entered_cr then
                local has_retry = Auto.find_element("base/retry_countdown.png") ~= nil
                    or Auto.find_element("base/retry.png", { threshold = 0.85 }) ~= nil
                if has_retry then
                    log.info("[battle] click_rate 模式下检测到网络重试弹窗，执行 retry")
                    retry_mod.retry()
                else
                    Auto.key_press("enter")
                    Auto.sleep(0.6)
                end
            end
        else
            local entered_combat = false
            local retried_enter = false
            local saw_server_err = false
            local p_t0 = Auto.wall_s()
            local deadline = Auto.now_s() + 3.5
            while Auto.now_s() < deadline do
                Auto.sleep(0.35)
                if Auto.take_screenshot() ~= nil then
                    if Auto.find_element("battle/pause_assets.png", { threshold = 0.75 }) then
                        entered_combat = true
                        break
                    end
                    if Auto.find_element("base/retry_countdown.png")
                        or Auto.find_element("base/retry.png", { threshold = 0.85 })
                    then
                        saw_server_err = true
                        log.info("[battle] P+Enter等待期间检测到网络重试弹窗，优先执行 retry")
                        retry_mod.retry()
                        break
                    end
                end
                if (not retried_enter) and (Auto.wall_s() - p_t0) >= 1.5 then
                    retried_enter = true
                    Auto.key_press("enter")
                    if Auto.find_element("battle/gear_right.png", { threshold = 0.75 }) then
                        Auto.click_element("battle/gear_right.png", { threshold = 0.75 })
                    end
                    log.debug("[battle:op:dbg] p_enter_confirm retry Enter/gear_right")
                end
            end
            local p_dt = Auto.wall_s() - p_t0
            -- @debug-begin
            log.debug(string.format(
                "[battle:op:dbg] p_enter_confirm entered=%s retry=%s dt=%.2fs",
                tostring(entered_combat), tostring(saw_server_err), p_dt
            ))
            -- @debug-end
            local still_on_command = false
            if not entered_combat and not saw_server_err then
                still_on_command = Auto.find_element("battle/win_rate_card.png", { threshold = 0.72 }) ~= nil
                    or Auto.find_element("battle/win_rate_assets.png", { threshold = 0.72 }) ~= nil
            end
            if not entered_combat and not saw_server_err and still_on_command and not self.mouse_click_rate then
                log.info(string.format("[battle] P+Enter未进入战斗(dt=%.2fs)，切换点击胜率按钮模式", p_dt))
                -- @debug-begin
                if type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("misc", "battle_p_enter_fail", nil, { dt = p_dt, turn = turn_index }, nil)
                end
                -- @debug-end
            elseif not entered_combat and not saw_server_err and not still_on_command then
                log.info(string.format("[battle] P+Enter等待后已离开指令栏(dt=%.2fs，可能处于加载/过场)，保持键盘模式", p_dt))
            end
            if not saw_server_err and still_on_command then
                self.mouse_click_rate = not entered_combat
            end
        end
    end
    self.last_op_info = {
        is_creature = is_creature_battle and true or false,
        used_defense = (use_limited_defense or use_first_round_defense or self.defense_all_time) and true or false,
    }
    if defense_for_solo_state ~= nil then
        local solo_live = "nil"
        local solo_obs = "nil"
        local solo_src = "nil"
        if is_dynamic_solo then
            local lc = defense_for_solo_state.battle_live_count
            if lc == nil and type(defense_for_solo_state.live_count) == "function" then
                lc = defense_for_solo_state:live_count()
            end
            solo_live = lc ~= nil and tostring(lc) or "nil"
            solo_obs = tostring(defense_for_solo_state.battle_observation or "unknown")
            solo_src = tostring(defense_for_solo_state.last_decision_source or "nil")
        end
        log.info(string.format(
            "%s [turn=%d creature=%s dmg_p=%s click_rate=%s solo_rem=%s solo_live=%s solo_obs=%s solo_src=%s]",
            tostring(msg), turn_index, tostring(is_creature_battle and true or false), tostring(use_damage_p),
            tostring(self.mouse_click_rate == true),
            tostring(defense_for_solo_state.remaining_turns),
            solo_live, solo_obs, solo_src
        ))
    else
        log.info(string.format(
            "%s [turn=%d creature=%s dmg_p=%s click_rate=%s]",
            tostring(msg), turn_index, tostring(is_creature_battle and true or false), tostring(use_damage_p),
            tostring(self.mouse_click_rate == true)
        ))
    end
    return limited_defense_succeeded, false
end

M.battle_operation = battle_operation
M._press_auto_p = press_auto_p

util.register("shared.battle.battle_parts.operation", M)
return M
