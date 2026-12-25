local mod = require("script_task_scheme")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    if opts.set_mirror_count ~= nil then rawset(cfg, "set_mirror_count", tonumber(opts.set_mirror_count) or 1) end; if opts.hard_mirror ~= nil then rawset(cfg, "hard_mirror", opts.hard_mirror == true or opts.hard_mirror == "true") end; if opts.infinite_dungeons ~= nil then rawset(cfg, "infinite_dungeons", opts.infinite_dungeons == true or opts.infinite_dungeons == "true") end; return {}
end

return runner.make({
    module = mod,
    entry = "Mirror_task, script_task_scheme.Mirror_task",
    build_args = build_args,
})
