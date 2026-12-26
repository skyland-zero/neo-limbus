local mod = require("shared.system.back_init_menu")
local _reward_card = require("shared.mirror.reward_card")
local runner = require("shared.runtime.neo_task_runner")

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
