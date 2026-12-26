-- battle_parts/operation.lua: Battle._battle_operation (choose and execute battle start action).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local common = require("shared.battle.battle_parts.common")

local M = {}

local function battle_operation(self, opts)
    local req = opts or {}
    local first_turn = req.first_turn
    local defense_first_round = req.defense_first_round
    local avoid_skill_3 = req.avoid_skill_3
    local prioritize_skill_3 = req.prioritize_skill_3 == true
    local defense_for_solo_state = req.defense_for_solo_state
    local defense_for_solo_used_this_turn = req.defense_for_solo_used_this_turn == true

    Auto.mouse_click_blank()
    local use_limited_defense = defense_for_solo_state ~= nil
        and defense_for_solo_state.remaining_turns > 0
        and not defense_for_solo_used_this_turn
    local use_first_round_defense = first_turn and defense_first_round and not defense_for_solo_used_this_turn
    local limited_defense_succeeded = false
    local defense_solution = self._defense_this_round
    if use_limited_defense or use_first_round_defense or self.defense_all_time then
        local is_creature_battle = not Auto.find_element("battle/gear_left.png", { threshold = 0.9 }) and (
            Auto.find_element("battle/schadenfreude_left.png")
            or Auto.find_element("battle/schadenfreude_right.png")
        )
        if is_creature_battle then
            defense_solution = self._defense_this_round_creature
        else
            defense_solution = self._defense_this_round
        end
    end

    local msg
    if use_limited_defense or use_first_round_defense then
        if use_limited_defense then
            msg = "小指良单通连续防御（剩余" .. tostring(defense_for_solo_state.remaining_turns) .. "回合），开始战斗"
        else
            msg = "第一回合全员防御，开始战斗"
        end
        if defense_solution() == false then
            if use_limited_defense then
                msg = "小指良单通连续防御失败，本回合改为P+Enter"
            else
                msg = "第一回合全员防御失败，本场战斗改为P+Enter"
            end
            Auto.key_press("p")
            Auto.sleep(0.5)
            Auto.key_press("enter")
        elseif use_limited_defense then
            defense_for_solo_state:consume_turn()
            limited_defense_succeeded = true
            log.info("小指良单通连续防御已执行，剩余 " .. tostring(defense_for_solo_state.remaining_turns) .. " 回合")
            if defense_for_solo_state.remaining_turns == 0 then
                log.info("本次镜牢的连续防御已完成，后续回合恢复普通战斗操作")
            end
        end
        Auto.sleep(2)
        if not Auto.find_element("battle/pause_assets.png", { take_screenshot = true }) then
            Auto.key_press("p")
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
            Auto.key_press("p")
            Auto.sleep(0.5)
            Auto.key_press("enter")
        end
        Auto.sleep(2)
        if not Auto.find_element("battle/pause_assets.png", { take_screenshot = true }) then
            Auto.key_press("p")
            Auto.sleep(0.5)
            Auto.key_press("enter")
        end
    else
        Auto.key_press("p")
        Auto.sleep(0.5)
        Auto.key_press("enter")
        msg = "使用P+Enter开始战斗"
        if self.mouse_click_rate then
            local my_scale = common.scale()
            local pos = Auto.find_element("battle/win_rate_card.png", { threshold = 0.75 })
            if pos then
                Auto.mouse_click({ pos[1] + 50 * my_scale, pos[2] - 50 * my_scale })
                Auto.click_element("battle/gear_right.png")
            end
        else
            Auto.sleep(1)
            if not Auto.find_element("battle/pause_assets.png", { threshold = 0.75 }) then
                self.mouse_click_rate = true
            else
                self.mouse_click_rate = false
            end
        end
    end
    log.debug(msg)
    return limited_defense_succeeded
end

M.battle_operation = battle_operation

util.register("shared.battle.battle_parts.operation", M)
return M
