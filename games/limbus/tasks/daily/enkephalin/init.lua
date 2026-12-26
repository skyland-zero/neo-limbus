local mod = require("shared.daily.make_enkephalin_module")
local _reward_card = require("shared.mirror.reward_card")
local runner = require("shared.runtime.neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    local times = tonumber(opts.set_lunacy_to_enkephalin) or 0
    rawset(cfg, "set_lunacy_to_enkephalin", times)
    return { times }
end

return runner.make({
    module = mod,
    entry = function(times)
        times = tonumber(times) or 0
        if times > 0 then
            return mod.lunacy_to_enkephalin(times)
        end
        return mod.make_enkephalin_module()
    end,
    build_args = build_args,
})
