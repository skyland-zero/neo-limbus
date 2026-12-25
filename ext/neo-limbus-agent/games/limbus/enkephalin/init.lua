local mod = require("make_enkephalin_module")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    if opts.set_lunacy_to_enkephalin ~= nil then rawset(cfg, "set_lunacy_to_enkephalin", tonumber(opts.set_lunacy_to_enkephalin) or 0) end; return {}
end

return runner.make({
    module = mod,
    entry = "make_enkephalin_module, make_enkephalin_module.make_enkephalin_module",
    build_args = build_args,
})
