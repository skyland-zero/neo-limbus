local mod = require("luxcavation")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return { tonumber(opts.combat_count) or 1 }
end

return runner.make({
    module = mod,
    entry = "thread_luxcavation, luxcavation.thread_luxcavation",
    build_args = build_args,
})
