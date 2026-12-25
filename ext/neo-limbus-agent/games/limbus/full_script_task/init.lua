local mod = require("script_task_scheme")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {}
end

return runner.make({
    module = mod,
    entry = "script_task, script_task_scheme.script_task",
    build_args = build_args,
})
