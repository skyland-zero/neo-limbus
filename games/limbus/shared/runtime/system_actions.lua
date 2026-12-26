-- system_actions.lua: after-completion action config normalization and execution.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

M.ACTION_EXIT_GAME = "exit_game"
M.ACTION_EXIT_EMULATOR = "exit_emulator"
M.ACTION_EXIT_AALC = "exit_aalc"
M.POWER_ACTION_NONE = "none"
M.POWER_ACTION_SLEEP = "sleep"
M.POWER_ACTION_HIBERNATE = "hibernate"
M.POWER_ACTION_SHUTDOWN = "shutdown"
M.POWER_ACTION_LOCK = "lock"

M.AFTER_ACTIONS_ORDER = {
    M.ACTION_EXIT_GAME,
    M.ACTION_EXIT_EMULATOR,
    M.ACTION_EXIT_AALC,
}

M.POWER_ACTIONS = {
    M.POWER_ACTION_NONE,
    M.POWER_ACTION_SLEEP,
    M.POWER_ACTION_HIBERNATE,
    M.POWER_ACTION_SHUTDOWN,
    M.POWER_ACTION_LOCK,
}

M.ExitAction = {
    EXIT_GAME = M.ACTION_EXIT_GAME,
    EXIT_EMULATOR = M.ACTION_EXIT_EMULATOR,
    EXIT_AALC = M.ACTION_EXIT_AALC,
}

M.PowerAction = {
    NONE = M.POWER_ACTION_NONE,
    SLEEP = M.POWER_ACTION_SLEEP,
    HIBERNATE = M.POWER_ACTION_HIBERNATE,
    SHUTDOWN = M.POWER_ACTION_SHUTDOWN,
    LOCK = M.POWER_ACTION_LOCK,
}

M.ExitActionFlag = {
    NONE = 0,
    EXIT_GAME = 1,
    EXIT_EMULATOR = 2,
    EXIT_AALC = 4,
}

M.LEGACY_AFTER_COMPLETION_TO_CONFIG = {
    [0] = { {}, M.POWER_ACTION_NONE },
    [1] = { {}, M.POWER_ACTION_SLEEP },
    [2] = { {}, M.POWER_ACTION_HIBERNATE },
    [3] = { {}, M.POWER_ACTION_SHUTDOWN },
    [4] = { { M.ACTION_EXIT_GAME }, M.POWER_ACTION_NONE },
    [5] = { { M.ACTION_EXIT_AALC }, M.POWER_ACTION_NONE },
    [6] = { { M.ACTION_EXIT_GAME, M.ACTION_EXIT_AALC }, M.POWER_ACTION_NONE },
    [7] = { { M.ACTION_EXIT_EMULATOR }, M.POWER_ACTION_NONE },
    [8] = { { M.ACTION_EXIT_EMULATOR, M.ACTION_EXIT_AALC }, M.POWER_ACTION_NONE },
}

local EXIT_ACTION_SET = {
    [M.ACTION_EXIT_GAME] = true,
    [M.ACTION_EXIT_EMULATOR] = true,
    [M.ACTION_EXIT_AALC] = true,
}

local EXIT_ACTION_TO_FLAG = {
    [M.ACTION_EXIT_GAME] = 1,
    [M.ACTION_EXIT_EMULATOR] = 2,
    [M.ACTION_EXIT_AALC] = 4,
}

local POWER_ACTION_SET = {
    [M.POWER_ACTION_NONE] = true,
    [M.POWER_ACTION_SLEEP] = true,
    [M.POWER_ACTION_HIBERNATE] = true,
    [M.POWER_ACTION_SHUTDOWN] = true,
    [M.POWER_ACTION_LOCK] = true,
}

local is_enabled = util.is_enabled

local function collect_candidates(actions)
    local out = {}
    if actions == nil then return out end
    if type(actions) == "string" then
        out[1] = actions
        return out
    end
    if type(actions) ~= "table" then return out end
    if #actions > 0 then
        for i = 1, #actions do
            out[#out + 1] = actions[i]
        end
        return out
    end
    for _, v in pairs(actions) do
        if type(v) == "string" then
            out[#out + 1] = v
        end
    end
    return out
end

local function parse_exit_action(value)
    if type(value) == "string" and EXIT_ACTION_SET[value] then
        return value
    end
    return nil
end

local function build_exit_action_flag(actions)
    local flags = 0
    local candidates = collect_candidates(actions)
    for i = 1, #candidates do
        local action = parse_exit_action(candidates[i])
        if action ~= nil then
            local flag = EXIT_ACTION_TO_FLAG[action]
            if math.floor(flags / flag) % 2 == 0 then
                flags = flags + flag
            end
        end
    end
    return flags
end

local function normalize_after_actions(actions)
    local flags = build_exit_action_flag(actions)
    local out = {}
    for i = 1, #M.AFTER_ACTIONS_ORDER do
        local action = M.AFTER_ACTIONS_ORDER[i]
        local flag = EXIT_ACTION_TO_FLAG[action]
        if math.floor(flags / flag) % 2 == 1 then
            out[#out + 1] = action
        end
    end
    return out
end

local function serialize_after_actions(actions)
    return normalize_after_actions(actions)
end

local function normalize_power_action(action)
    if type(action) == "string" and POWER_ACTION_SET[action] then
        return action
    end
    return M.POWER_ACTION_NONE
end

local function serialize_power_action(action)
    return normalize_power_action(action)
end

local function normalize_after_completion_config(actions, power_action)
    return serialize_after_actions(actions), serialize_power_action(power_action)
end

M.parse_exit_action = parse_exit_action
M.build_exit_action_flag = build_exit_action_flag
M.normalize_after_actions = normalize_after_actions
M.serialize_after_actions = serialize_after_actions
M.normalize_power_action = normalize_power_action
M.serialize_power_action = serialize_power_action
M.normalize_after_completion_config = normalize_after_completion_config

local _completion_actions_suspended = false

local function suspend_completion_actions(suspended)
    _completion_actions_suspended = is_enabled(suspended)
end
M.suspend_completion_actions = suspend_completion_actions

local function get_after_completion_config()
    local actions = cfg.get_value("after_completion_actions")
    local power_action = cfg.get_value("after_completion_power_action", M.POWER_ACTION_NONE)
    return normalize_after_completion_config(actions, power_action)
end
M.get_after_completion_config = get_after_completion_config

local function set_after_completion_config(actions, power_action)
    local normalized_actions, normalized_power = normalize_after_completion_config(actions, power_action)
    cfg.set_value("after_completion_actions", normalized_actions)
    cfg.set_value("after_completion_power_action", normalized_power)
end
M.set_after_completion_config = set_after_completion_config

local function autodaily_exit_to_after_completion_config(exit_setting)
    local values = {}
    if type(exit_setting) == "table" then
        for i = 1, #exit_setting do
            values[i] = exit_setting[i]
        end
    end
    local original_len = #values
    while #values < 7 do
        values[#values + 1] = false
    end

    local actions = {}
    if is_enabled(values[1]) then
        actions[#actions + 1] = M.ACTION_EXIT_GAME
        if original_len < 7 then
            actions[#actions + 1] = M.ACTION_EXIT_EMULATOR
        end
    end
    if original_len >= 7 and is_enabled(values[7]) then
        actions[#actions + 1] = M.ACTION_EXIT_EMULATOR
    end
    if is_enabled(values[2]) then
        actions[#actions + 1] = M.ACTION_EXIT_AALC
    end

    local power_action = M.POWER_ACTION_NONE
    if is_enabled(values[6]) then
        power_action = M.POWER_ACTION_LOCK
    elseif is_enabled(values[5]) then
        power_action = M.POWER_ACTION_SHUTDOWN
    elseif is_enabled(values[4]) then
        power_action = M.POWER_ACTION_HIBERNATE
    elseif is_enabled(values[3]) then
        power_action = M.POWER_ACTION_SLEEP
    end
    return actions, power_action
end
M.autodaily_exit_to_after_completion_config = autodaily_exit_to_after_completion_config

local function _action_exit_game()
    if is_enabled(cfg.get_value("simulator", false)) then
        if Auto.simulator_connected() then
            Auto.simulator_close_app()
        end
        log.info("已执行：退出游戏（模拟器）")
        return
    end
    if not Auto.check_game_running() then
        log.info("跳过退出游戏：游戏进程未运行")
        return
    end
    local ok, err = pcall(Auto.kill_game_native)
    if not ok then
        if util.is_cancel(err) then
            error(err, 0)
        end
        log.exception("退出游戏失败")
        return
    end
    log.info("已执行：退出游戏")
end
M._action_exit_game = _action_exit_game

local function _action_exit_emulator()
    if not is_enabled(cfg.get_value("simulator", false)) then
        log.info("跳过退出模拟器：当前未启用模拟器模式")
        return
    end
    local simulator_type = cfg.get_value("simulator_type", 0)
    if simulator_type == 0 then
        if Auto.simulator_connected() then
            Auto.simulator_close_emulator()
            log.info("已执行：退出 MuMu 模拟器")
        else
            log.info("跳过退出 MuMu：未建立连接")
        end
    elseif simulator_type == 1 then
        if Auto.simulator_connected() then
            Auto.simulator_close_emulator()
            log.info("已执行：退出 BlueStacks 5 模拟器")
        else
            log.info("跳过退出 BlueStacks 5：未建立连接")
        end
    else
        log.error("退出模拟器失败：暂不支持非 MuMu 模拟器的整机关闭")
    end
end
M._action_exit_emulator = _action_exit_emulator

local function _run_power_action(power_action)
    if power_action == M.POWER_ACTION_NONE then
        return
    end
    local done = Auto.power_action(power_action)
    if power_action == M.POWER_ACTION_SLEEP then
        if done then
            log.info("已执行：睡眠")
        end
    elseif power_action == M.POWER_ACTION_HIBERNATE then
        if done then
            log.info("已执行：休眠")
        end
    elseif power_action == M.POWER_ACTION_SHUTDOWN then
        if done then
            log.info("已执行：关机（30 秒后）")
        end
    elseif power_action == M.POWER_ACTION_LOCK then
        if done then
            log.info("已执行：锁屏")
        else
            log.warning("执行锁屏失败：LockWorkStation 返回 0")
        end
    else
        log.warning("未知电源动作: " .. tostring(power_action))
    end
end

local function execute_after_completion(actions, power_action)
    if _completion_actions_suspended then
        log.info("仍有排队中的自动任务，跳过本次结束后的收尾动作")
        return false
    end

    local normalized_actions = normalize_after_actions(actions)
    local normalized_power = normalize_power_action(power_action)
    local should_exit = false
    for i = 1, #normalized_actions do
        if normalized_actions[i] == M.ACTION_EXIT_AALC then
            should_exit = true
        end
    end

    for i = 1, #normalized_actions do
        local action = normalized_actions[i]
        if action == M.ACTION_EXIT_GAME then
            M._action_exit_game()
        elseif action == M.ACTION_EXIT_EMULATOR then
            M._action_exit_emulator()
        end
    end

    local ok, err = pcall(M._run_power_action, normalized_power)
    if not ok then
        if util.is_cancel(err) then
            error(err, 0)
        end
        log.exception("执行电源动作失败")
    end

    return should_exit
end
M.execute_after_completion = execute_after_completion
M._run_power_action = _run_power_action

local function apply_power_keep_awake(enable)
    local enabled = is_enabled(enable)
    local ok, result = pcall(Auto.keep_awake, enabled)
    if not ok then
        if util.is_cancel(result) then error(result, 0) end
        log.exception("设置防息屏状态失败")
        return
    end
    if type(result) ~= "table" or not result.applied then
        if not enabled and type(result) == "table" then
            return
        end
        if enabled then
            log.exception("设置防息屏状态失败")
        end
        return
    end
    if enabled and (result.prev or 0) == 0 then
        log.info("已启用运行时防息屏和保持显示器常亮")
    elseif not enabled and (result.prev or 0) > 0 and (result.cur or 0) == 0 then
        log.info("已恢复系统默认息屏策略")
    end
end
M.apply_power_keep_awake = apply_power_keep_awake

util.register("shared.runtime.system_actions", M)
return M
