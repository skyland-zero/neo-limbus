local mod = require("shared.flows.script_task_scheme")
local runner = require("shared.runtime.neo_task_runner")
local team_config = require("shared.mirror.team_config")

local function build_args(opts)
    team_config.apply_mirror_opts(cfg, Auto, opts)
    return {}
end

return runner.make({
    module = mod,
    entry = "Mirror_task, script_task_scheme.Mirror_task",
    pre = function()
        if type(mod.init_game) == "function" then
            return mod.init_game()
        end
    end,
    build_args = build_args,
})
