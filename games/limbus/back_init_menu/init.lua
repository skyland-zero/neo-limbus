local mod = require("back_init_menu")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    if opts.allow_restart ~= nil then
        return { opts.allow_restart ~= false and opts.allow_restart ~= "false" }
    end
    return {}
end

return runner.make({
    module = mod,
    entry = "back_init_menu, back_init_menu.back_init_menu",
    build_args = build_args,
})
