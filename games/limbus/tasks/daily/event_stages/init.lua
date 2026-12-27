local mod = require("shared.event.event_stages")
local exchange_mod = require("shared.event.event_exchange")
local runner = require("shared.runtime.neo_task_runner")

local function to_bool(v, default)
    if v == nil then return default end
    return v == true or v == "true" or v == "True" or v == "1" or v == 1
end

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {
        {
            difficulty = opts.difficulty or "hard",
            team_number = tonumber(opts.team_number) or 1,
            max_stages = tonumber(opts.max_stages) or 15,
            skip_story = to_bool(opts.skip_story, true),
            claim_ex_rewards = to_bool(opts.claim_ex_rewards, true),
            auto_exchange = to_bool(opts.auto_exchange, false),
            use_damage_p = to_bool(opts.use_damage_p, false),
            defense_first_round = to_bool(opts.defense_first_round, false),
            prioritize_skill_3 = to_bool(opts.prioritize_skill_3, false),
            avoid_skill_3 = to_bool(opts.avoid_skill_3, false),
        },
    }
end

return runner.make({
    module = mod,
    entry = function(runner_opts)
        local inst = mod.new(runner_opts)
        local ok = inst:run()
        if runner_opts and runner_opts.auto_exchange == true then
            exchange_mod.new({
                priority_mode = "practical",
                reserve_for_welfare = true,
                skip_cosmetics = true,
            }):run()
        end
        return ok
    end,
    build_args = build_args,
})
