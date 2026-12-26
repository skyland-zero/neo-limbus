local mod = require("shared.flows.script_task_scheme")
local lifecycle = require("shared.system.game_lifecycle")
local runner = require("shared.runtime.neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    if opts.set_exp_count ~= nil then rawset(cfg, "set_EXP_count", tonumber(opts.set_exp_count) or 3) end
    if opts.set_thread_count ~= nil then rawset(cfg, "set_thread_count", tonumber(opts.set_thread_count) or 3) end
    return {}
end

return runner.make({
    module = mod,
    pre = function()
        return lifecycle.ensure_window()
    end,
    entry = function()
        local fn = mod.Daily_task_wrapper()
        if type(fn) == "function" then
            return fn()
        end
        error("Daily_task_wrapper did not return a callable wrapper", 0)
    end,
    build_args = build_args,
})
