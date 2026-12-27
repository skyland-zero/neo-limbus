-- shared/battle/strategies/init.lua
-- Built-in battle strategy registry aligned with UI (ui/src/strategies.ts).
-- Pure Lua data & decision helpers; safe to require in offline checks.

local util = require("shared.runtime.limbus_util")

local M = {}

local STRATEGIES = {
    standard_winrate = {
        id = "standard_winrate",
        use_damage_p = false,
        skill_bias = "auto",
        prioritize_skill_3 = false,
        avoid_skill_3 = false,
        defense_first_round = false,
        defense_all_time = false,
        defense_for_solo = false,
        dynamic_survivor_detection = false,
        normal_defense_turns = 0,
        focused_defense_turns = 0,
        solo_fallback_turns = 5,
        defeat_limit = 5,
    },
    fast_damage_p = {
        id = "fast_damage_p",
        use_damage_p = true,
        skill_bias = "auto",
        prioritize_skill_3 = false,
        avoid_skill_3 = false,
        defense_first_round = false,
        defense_all_time = false,
        defense_for_solo = false,
        dynamic_survivor_detection = false,
        normal_defense_turns = 0,
        focused_defense_turns = 0,
        solo_fallback_turns = 5,
        defeat_limit = 5,
    },
    prioritize_s3 = {
        id = "prioritize_s3",
        use_damage_p = false,
        skill_bias = "prioritize_s3",
        prioritize_skill_3 = true,
        avoid_skill_3 = false,
        defense_first_round = false,
        defense_all_time = false,
        defense_for_solo = false,
        dynamic_survivor_detection = false,
        normal_defense_turns = 0,
        focused_defense_turns = 0,
        solo_fallback_turns = 5,
        defeat_limit = 5,
    },
    avoid_s3 = {
        id = "avoid_s3",
        use_damage_p = false,
        skill_bias = "avoid_s3",
        prioritize_skill_3 = false,
        avoid_skill_3 = true,
        defense_first_round = false,
        defense_all_time = false,
        defense_for_solo = false,
        dynamic_survivor_detection = false,
        normal_defense_turns = 0,
        focused_defense_turns = 0,
        solo_fallback_turns = 5,
        defeat_limit = 5,
    },
    first_turn_defense = {
        id = "first_turn_defense",
        use_damage_p = false,
        skill_bias = "auto",
        prioritize_skill_3 = false,
        avoid_skill_3 = false,
        defense_first_round = true,
        defense_all_time = false,
        defense_for_solo = false,
        dynamic_survivor_detection = false,
        normal_defense_turns = 1,
        focused_defense_turns = 1,
        solo_fallback_turns = 5,
        defeat_limit = 5,
    },
    opening_defense_split = {
        id = "opening_defense_split",
        use_damage_p = false,
        skill_bias = "auto",
        prioritize_skill_3 = false,
        avoid_skill_3 = false,
        defense_first_round = true,
        defense_all_time = false,
        defense_for_solo = false,
        dynamic_survivor_detection = false,
        normal_defense_turns = 1,
        focused_defense_turns = 2,
        solo_fallback_turns = 5,
        defeat_limit = 1,
    },
    all_defense = {
        id = "all_defense",
        use_damage_p = false,
        skill_bias = "auto",
        prioritize_skill_3 = false,
        avoid_skill_3 = false,
        defense_first_round = false,
        defense_all_time = true,
        defense_for_solo = false,
        dynamic_survivor_detection = false,
        normal_defense_turns = 0,
        focused_defense_turns = 0,
        solo_fallback_turns = 5,
        defeat_limit = 5,
    },
    ryoshu_pseudo_solo = {
        id = "ryoshu_pseudo_solo",
        use_damage_p = false,
        skill_bias = "auto",
        prioritize_skill_3 = false,
        avoid_skill_3 = false,
        defense_first_round = false,
        defense_all_time = false,
        defense_for_solo = true,
        dynamic_survivor_detection = true,
        normal_defense_turns = 0,
        focused_defense_turns = 0,
        solo_fallback_turns = 5,
        defeat_limit = 1,
    },
}

M.STRATEGIES = STRATEGIES

local function to_bool(v)
    return v == true or v == 1 or v == "true" or v == "1"
end

function M.get(strategy_id)
    if type(strategy_id) == "string" and STRATEGIES[strategy_id] then
        return util.deep_copy(STRATEGIES[strategy_id])
    end
    return nil
end

function M.list_ids()
    local ids = {}
    for k in pairs(STRATEGIES) do
        ids[#ids + 1] = k
    end
    table.sort(ids)
    return ids
end

--- Resolves a normalized strategy config from a team_setting table (explicit
--- `strategy_id` overrides defaults, individual fields override preset values).
function M.resolve(team_setting)
    local ts = type(team_setting) == "table" and team_setting or {}
    local base = M.get(ts.strategy_id) or M.get("standard_winrate")

    if ts.use_damage_p ~= nil then base.use_damage_p = to_bool(ts.use_damage_p) end
    if ts.prioritize_skill_3 ~= nil then base.prioritize_skill_3 = to_bool(ts.prioritize_skill_3) end
    if ts.avoid_skill_3 ~= nil then base.avoid_skill_3 = to_bool(ts.avoid_skill_3) end
    if ts.defense_first_round ~= nil then base.defense_first_round = to_bool(ts.defense_first_round) end
    if ts.defense_all_time ~= nil then base.defense_all_time = to_bool(ts.defense_all_time) end
    if ts.defense_for_solo ~= nil then base.defense_for_solo = to_bool(ts.defense_for_solo) end
    if ts.dynamic_survivor_detection ~= nil then
        base.dynamic_survivor_detection = to_bool(ts.dynamic_survivor_detection)
    elseif not base.defense_for_solo then
        base.dynamic_survivor_detection = false
    end
    if tonumber(ts.normal_defense_turns) ~= nil then
        base.normal_defense_turns = math.max(0, math.floor(tonumber(ts.normal_defense_turns)))
    end
    if tonumber(ts.focused_defense_turns) ~= nil then
        base.focused_defense_turns = math.max(0, math.floor(tonumber(ts.focused_defense_turns)))
    end
    if tonumber(ts.defense_for_solo_turns) ~= nil then
        base.solo_fallback_turns = math.max(1, math.floor(tonumber(ts.defense_for_solo_turns)))
    end
    if tonumber(ts.defeat_limit) ~= nil then
        local dl = math.floor(tonumber(ts.defeat_limit))
        base.defeat_limit = (dl == 1) and 1 or 5
    elseif base.defense_for_solo then
        base.defeat_limit = 1
    end
    return base
end

local function pick_bool(override, fallback)
    if override ~= nil then
        return to_bool(override)
    end
    return fallback
end

local function pick_int(override, fallback, min_val)
    local n = tonumber(override)
    if n ~= nil then
        n = math.floor(n)
        if min_val ~= nil and n < min_val then n = min_val end
        return n
    end
    return fallback
end

--- Applies a built-in strategy preset onto a Lua team_setting table in place.
function M.apply_to_team_setting(team_setting, strategy_id, overrides)
    if type(team_setting) ~= "table" then return nil end
    local preset = M.get(strategy_id)
    if not preset then return nil end
    local ov = type(overrides) == "table" and overrides or {}

    team_setting.strategy_id = preset.id
    team_setting.use_damage_p = pick_bool(ov.use_damage_p, preset.use_damage_p)
    team_setting.prioritize_skill_3 = pick_bool(ov.prioritize_skill_3, preset.prioritize_skill_3)
    team_setting.avoid_skill_3 = pick_bool(ov.avoid_skill_3, preset.avoid_skill_3)
    team_setting.defense_first_round = pick_bool(ov.defense_first_round, preset.defense_first_round)
    team_setting.defense_all_time = pick_bool(ov.defense_all_time, preset.defense_all_time)
    team_setting.defense_for_solo = pick_bool(ov.defense_for_solo, preset.defense_for_solo)
    team_setting.dynamic_survivor_detection = pick_bool(ov.dynamic_survivor_detection, preset.dynamic_survivor_detection == true)
    team_setting.normal_defense_turns = pick_int(ov.normal_defense_turns, preset.normal_defense_turns, 0)
    team_setting.focused_defense_turns = pick_int(ov.focused_defense_turns, preset.focused_defense_turns, 0)
    team_setting.defense_for_solo_turns = pick_int(ov.defense_for_solo_turns, preset.solo_fallback_turns, 1)
    local dl = pick_int(ov.defeat_limit, preset.defeat_limit, 1)
    team_setting.defeat_limit = (dl == 1) and 1 or 5
    return team_setting
end

--- Decides whether the current turn should execute full-team defense based on
--- split normal/focused opening turn counters.
function M.should_split_defend(turn_index, is_focused, normal_turns, focused_turns)
    local t = tonumber(turn_index) or 1
    local limit = is_focused and (tonumber(focused_turns) or 0) or (tonumber(normal_turns) or 0)
    return limit > 0 and t >= 1 and t <= limit
end

util.register("shared.battle.strategies", M)
return M
