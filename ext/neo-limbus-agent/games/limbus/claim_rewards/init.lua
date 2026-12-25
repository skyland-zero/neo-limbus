local mod = require("get_prize")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return { { claim_missions = opts.claim_missions ~= false and opts.claim_missions ~= "false", claim_rewards = opts.claim_rewards ~= false and opts.claim_rewards ~= "false" } }
end

return runner.make({
    module = mod,
    entry = "get_pass_prize, get_prize.get_pass_prize",
    build_args = build_args,
})
