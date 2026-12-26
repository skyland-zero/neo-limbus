-- screenshot_tool.lua: capture and save one game screenshot for the tool UI.
-- Behavior source: temp/AhabAssistantLimbusCompany/tasks/tools/screenshot

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local lifecycle = require("shared.system.game_lifecycle")

local M = {}

local function capture_game_screenshot()
    local should_reset_window = false
    local ok_init, init_err = pcall(function()
        lifecycle.init_game()
        local is_on = util.is_enabled
        should_reset_window = is_on(cfg.set_windows)
            and is_on(cfg.set_reduce_miscontact)
            and not is_on(cfg.simulator)
    end)
    if not ok_init then
        if util.is_cancel(init_err) then
            error(init_err, 0)
        end
        log.error("初始化游戏失败: " .. tostring(init_err))
        return nil
    end

    local ok, result = pcall(function()
        local img = Auto.take_screenshot(false)
        if img then
            local timestr = Auto.local_timestamp()
            if timestr == nil or timestr == "" then
                timestr = "screenshot"
            end
            Auto.save_frame("screenshot_" .. timestr .. ".png")
            log.info("图片保存为 AALC > screenshot_" .. timestr .. ".png")
            return timestr
        end
        log.error("截图失败，请确认游戏是否处于启动状态")
        return nil
    end)

    local outcome
    if ok then
        outcome = result
    else
        if util.is_cancel(result) then
            -- The finally-equivalent still runs before a cancel propagates.
            if should_reset_window then
                Auto.reset_win({ activate = false })
            end
            error(result, 0)
        end
        log.error("截图错误: " .. tostring(result))
        outcome = nil
    end

    if should_reset_window then
        Auto.reset_win({ activate = false })
    end
    return outcome
end

M.capture_game_screenshot = capture_game_screenshot

util.register("shared.tools.screenshot_tool", M)
return M
