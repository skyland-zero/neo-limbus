local mod = require("shared.flows.script_task_scheme")
local runner = require("shared.runtime.neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return { tonumber(opts.combat_count) or 1 }
end

return runner.make({
    module = mod,
    entry = "onetime_thread_process, script_task_scheme.onetime_thread_process",
    build_args = build_args,
})
