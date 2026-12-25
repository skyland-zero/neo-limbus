local mod = require("script_task_scheme")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    local out = {}; for k, v in pairs(opts) do out[k] = v end; rawset(cfg, "set_EXP_count", tonumber(opts.set_exp_count) or 3); return {}
end

return runner.make({
    module = mod,
    entry = "Daily_task_wrapper, script_task_scheme.Daily_task_wrapper",
    build_args = build_args,
})
