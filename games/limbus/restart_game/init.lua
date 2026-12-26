local mod = require("retry")
local _sts = require("script_task_scheme")
local _bim = require("back_init_menu")
local runner = require("neo_task_runner")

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
            if require("limbus_util").is_cancel(err) then error(err, 0) end
            require("limbus_auto").log_obj.warning("重启游戏：关闭游戏失败 " .. tostring(err))
        end
        mod.restart_game()
        if _sts and _sts.Auto then
            return _sts.Auto.check_game_running()
        end
        return true
    end,
    build_args = build_args,
})
