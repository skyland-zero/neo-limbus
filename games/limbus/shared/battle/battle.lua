-- battle.lua: Battle class, DefenseForSoloState and default singleton facade.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local common = require("shared.battle.battle_parts.common")
local to_battle_part = require("shared.battle.battle_parts.to_battle")
local defense_part = require("shared.battle.battle_parts.defense")
local operation_part = require("shared.battle.battle_parts.operation")
local flow_part = require("shared.battle.battle_parts.flow")
local pseudo_solo = require("shared.battle.pseudo_solo")

local M = {}

local DEFENSE_FOR_SOLO_TURN_LIMIT = 5
M.DEFENSE_FOR_SOLO_TURN_LIMIT = DEFENSE_FOR_SOLO_TURN_LIMIT

local DefenseForSoloState = {}
DefenseForSoloState.__index = DefenseForSoloState

function DefenseForSoloState.new(remaining_turns)
    if remaining_turns == nil then
        remaining_turns = DEFENSE_FOR_SOLO_TURN_LIMIT
    end
    return setmetatable({ remaining_turns = remaining_turns }, DefenseForSoloState)
end

function DefenseForSoloState:consume_turn()
    if self.remaining_turns > 0 then
        self.remaining_turns = self.remaining_turns - 1
    end
end

local Battle = {}
Battle.__index = Battle

function Battle.new(is_tool)
    return setmetatable({
        first_battle = false,
        identify_keyword_turn = true,
        mouse_click_rate = false,
        INIT_CHANCE = 16,
        running = true,
        defense_all_time = false,
        use_damage_p = false,
        fail_times = 0,
        cur_turn = 1,
        is_tool = is_tool == true,
    }, Battle)
end

function Battle:reached_defeat_limit(defense_for_solo_state, defeat_limit)
    -- 小指良单通或显式配置 defeat_limit=1 时全灭一次即重开，否则默认 5 次。
    local limit = tonumber(defeat_limit)
    if limit == nil then
        limit = defense_for_solo_state ~= nil and 1 or 5
    else
        limit = math.max(1, math.floor(limit))
    end
    return self.fail_times >= limit
end

function Battle:_update_wait_time(wait_time, fail_flag, total_count)
    return common.update_wait_time(wait_time, fail_flag, total_count)
end

function Battle:to_battle()
    return to_battle_part.to_battle()
end

function Battle:wait_battle_start(cb)
    return to_battle_part.wait_battle_start(cb)
end

Battle._battle_operation = operation_part.battle_operation
Battle._calculate_skills_position = defense_part.calculate_skills_position
Battle._get_lower_row_skill_indexes = defense_part.get_lower_row_skill_indexes
Battle._chain_battle = defense_part.chain_battle
Battle._defense_this_round = defense_part.defense_this_round
Battle._defense_this_round_creature = defense_part.defense_this_round_creature

local function with_time_log(task_name, fn)
    return function(...)
        log.info("开始执行 " .. task_name)
        local start_time = Auto.wall_s()
        local result = fn(...)
        local end_time = Auto.wall_s()
        log.info("结束执行 " .. task_name)
        log.debug("结束执行 " .. task_name .. " 耗时:" .. util.format_hms(end_time - start_time))
        return result
    end
end

Battle.fight = with_time_log("一次战斗", flow_part.fight)

local battle = Battle.new()
M.battle = battle
M.__singleton = battle

M.to_battle = function()
    return to_battle_part.to_battle()
end
M.wait_battle_start = function(cb)
    return to_battle_part.wait_battle_start(cb)
end
M.fight = function(opts)
    return battle:fight(opts)
end
M.reached_defeat_limit = function(state, defeat_limit)
    return battle:reached_defeat_limit(state, defeat_limit)
end
M.Auto = Auto
M.log = log
M.cfg = common.cfg
M.path_manager = auto_mod.path_manager
M.Battle = Battle
M.DefenseForSoloState = DefenseForSoloState
M.pseudo_solo = pseudo_solo
M.SurvivorLedger = pseudo_solo.SurvivorLedger
M.BattleRosterObserver = pseudo_solo.BattleRosterObserver
M.PseudoSoloDefenseState = pseudo_solo.PseudoSoloDefenseState

util.register("shared.battle.battle", M)
return M
