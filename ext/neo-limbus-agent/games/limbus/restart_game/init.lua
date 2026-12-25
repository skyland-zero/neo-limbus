local mod = require("retry")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {}
end

return runner.make({
    module = mod,
    entry = "restart_game, retry.restart_game",
    build_args = build_args,
})
