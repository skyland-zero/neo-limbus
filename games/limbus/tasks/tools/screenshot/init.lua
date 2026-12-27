local mod = require("shared.tools.screenshot_tool")
local runner = require("shared.runtime.neo_task_runner")

return runner.make({
    module = mod,
    entry = function()
        local res = mod.capture_game_screenshot()
        if res == nil then
            error("截图失败，请确认游戏是否处于启动状态", 0)
        end
        return res
    end,
})
