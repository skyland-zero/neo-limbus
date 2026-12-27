local mod = require("shared.tools.enkephalin_assembly")
local _reward_card = require("shared.mirror.reward_card")
local runner = require("shared.runtime.neo_task_runner")

local function to_bool(v, default)
    if v == nil then return default end
    return v == true or v == "true" or v == "True" or v == "1" or v == 1
end

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {
        { kill_game_enabled = to_bool(opts.kill_game_enabled, false) },
    }
end

return runner.make({
    module = mod,
    entry = function(runner_opts)
        local inst = mod.new(runner_opts)
        inst:run({
            on_error = function(msg)
                if type(Auto) == "table" and type(Auto.log) == "function" then
                    Auto.log("error", tostring(msg))
                end
            end,
            on_waiting = function(cur_enk, timing, sleep_time)
                if type(Auto) == "table" and type(Auto.log) == "function" then
                    Auto.log("info", string.format(
                        "[enkephalin_assembly] 当前体力=%s 倒计时=%s 等待=%ds 后继续检查",
                        tostring(cur_enk), tostring(timing), math.floor(tonumber(sleep_time) or 0)
                    ))
                end
            end,
        })
        return true
    end,
    build_args = build_args,
})
