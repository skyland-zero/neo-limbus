local mod = require("shared.system.retry")
local _bim = require("shared.system.back_init_menu")
local _reward_card = require("shared.mirror.reward_card")
local auto_mod = require("shared.runtime.limbus_auto")
local util = require("shared.runtime.limbus_util")
local runner = require("shared.runtime.neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {}
end

return runner.make({
    module = mod,
    entry = function()
        -- kill_game is idempotent (taskkill on a missing process is harmless);
        -- always run it so a stale capture cannot make us skip the kill and
        -- launch a second Steam instance.
        local ok, err = pcall(mod.kill_game)
        if not ok then
            if util.is_cancel(err) then error(err, 0) end
            auto_mod.log_obj.warning("重启游戏：关闭游戏失败 " .. tostring(err))
        end
        mod.restart_game()
        return auto_mod.Auto.check_game_running()
    end,
    build_args = build_args,
})
