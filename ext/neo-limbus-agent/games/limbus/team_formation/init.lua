local mod = require("team_formation")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {}
end

return runner.make({
    module = mod,
    entry = "clean_team, team_formation.clean_team",
    build_args = build_args,
})
