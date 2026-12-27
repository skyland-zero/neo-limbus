local mod = require("shared.event.spring_cultivation")
local runner = require("shared.runtime.neo_task_runner")

local function to_bool(v, default)
    if v == nil then return default end
    return v == true or v == "true" or v == "True" or v == "1" or v == 1
end

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {
        {
            strategy_mode = opts.strategy_mode or "balanced_900",
            team_number = tonumber(opts.team_number) or 1,
            skip_story = to_bool(opts.skip_story, true),
            use_damage_p = to_bool(opts.use_damage_p, false),
            max_minutes = tonumber(opts.max_minutes) or 20,
        },
    }
end

return runner.make({
    module = mod,
    entry = function(runner_opts)
        local inst = mod.new(runner_opts)
        return inst:run()
    end,
    build_args = build_args,
})
