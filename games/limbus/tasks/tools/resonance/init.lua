local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local runner = require("shared.runtime.neo_task_runner")

local M = {}

function M.resonate()
    local idx = (math.floor((Auto.wall_s() or 0) * 1000) % 4) + 1
    local rel = "assets/audio/This_is_all_your_fault_" .. tostring(idx) .. ".mp3"
    local played = Auto.play_sound(rel)
    log.info(string.format("亚哈共鸣: #%d played=%s (%s)", idx, tostring(played), rel))
    if not played then
        log.warning("未能播放语音文件，请确认音频资源与声卡设备可用: " .. rel)
    end
    return played
end

return runner.make({
    module = M,
    entry = M.resonate,
})
