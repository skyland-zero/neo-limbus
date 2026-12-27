local mod = require("shared.battle.infinite_battle")
local _reward_card = require("shared.mirror.reward_card")
local runner = require("shared.runtime.neo_task_runner")

local function to_bool(v, default)
    if v == nil then return default end
    return v == true or v == "true" or v == "True" or v == "1" or v == 1
end

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    if opts.screenshot_interval_ms ~= nil then
        local ms = tonumber(opts.screenshot_interval_ms)
        if ms and ms >= 50 then rawset(cfg, "screenshot_interval", ms / 1000.0) end
    end
    if opts.mouse_action_interval_ms ~= nil then
        local ms = tonumber(opts.mouse_action_interval_ms)
        if ms and ms >= 0 then rawset(cfg, "mouse_action_interval", ms / 1000.0) end
    end
    return {
        {
            use_damage_p = to_bool(opts.use_damage_p, false),
            prioritize_skill_3 = to_bool(opts.prioritize_skill_3, false),
            avoid_skill_3 = to_bool(opts.avoid_skill_3, false),
            defense = to_bool(opts.defense, false),
            defense_on_turn1 = to_bool(opts.defense_on_turn1, false),
            choice_event_handling = to_bool(opts.choice_event_handling, true),
        },
    }
end

return runner.make({
    module = mod,
    entry = function(runner_opts)
        local inst = mod.new(runner_opts)
        inst:run({
            on_error = function(msg)
                if type(Auto) == "table" and type(Auto.log) == "function" then
                    Auto.log("error", tostring(msg))
                end
            end,
        })
        return true
    end,
    build_args = build_args,
})
