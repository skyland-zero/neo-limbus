-- game_lifecycle.lua: launching, initializing, enumerating and terminating the game client.
-- Extracted from retry.lua and script_task_scheme/task.lua so lower domains can initialize
-- or restart the game without depending on higher-level orchestration modules.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local time = require("shared.runtime.limbus_time")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local is_enabled = util.is_enabled

local M = {}

M._last_simulator_alive_check_time = 0.0

local function start_game()
    if Auto.check_game_running() then
        return true
    end
    Auto.launch("steam://rungameid/1973530")
    log.info("使用steam命令启动游戏")
    Auto.sleep(5)
    if not Auto.check_game_running() then
        Auto.launch(cfg.game_path)
        log.info("游戏启动：" .. tostring(cfg.game_path))
    end
    return true
end

local function ensure_window()
    Auto.init_input()
    local hwnd = Auto.init_handle()
    if is_enabled(hwnd) and is_enabled(cfg.set_windows) then
        if not Auto.set_win() then
            Auto.sleep(0.5)
            Auto.set_win()
        end
    end
    return hwnd
end

local function init_game()
    log.debug("初始化游戏")
    if is_enabled(cfg.simulator) then
        Auto.init_input()
        Auto.simulator_start_game()
        return
    end
    Auto.init_input()
    start_game()
    local max_wait_rounds = 12
    local found_hwnd = false
    for round = 1, max_wait_rounds do
        local hwnd = Auto.init_handle()
        if is_enabled(hwnd) then
            found_hwnd = true
            break
        end
        if round % 3 == 0 then
            log.warning(string.format("等待游戏窗口句柄中 (%ds/%ds)", round * 10, max_wait_rounds * 10))
        end
        Auto.sleep(10)
    end
    if not found_hwnd then
        log.error(string.format("启动游戏等待窗口句柄超时(%ds)", max_wait_rounds * 10))
        return false
    end
    if is_enabled(cfg.set_windows) then
        for _ = 1, 5 do
            if Auto.set_win() then break end
            Auto.sleep(1)
        end
    end
    return true
end

local function ensure_simulator_game_started()
    if not is_enabled(cfg.simulator) then
        return false
    end
    local now = time.wall_s()
    local last = M._last_simulator_alive_check_time
    if last ~= 0 and now - last < 5 then
        return false
    end
    M._last_simulator_alive_check_time = now
    local alive, connected = Auto.simulator_alive()
    if not connected or alive then
        return false
    end
    log.info("检测到游戏未运行或不在前台，尝试自动启动游戏")
    Auto.simulator_start_game()
    Auto.sleep(3)
    return true
end

local function game_processes()
    local filter = tostring(cfg.game_process_name or "LimbusCompany.exe")
    local items = Auto.list_processes(filter)
    local out = {}
    local lower_filter = string.lower(filter)
    for _, info in ipairs(items) do
        if type(info) == "table" then
            local name = tostring(info.name or "")
            if name ~= "" and string.find(string.lower(name), lower_filter, 1, true) then
                out[#out + 1] = {
                    pid = math.floor(tonumber(info.pid) or 0),
                    name = name,
                }
            end
        end
    end
    return out
end

local function kill_game()
    if is_enabled(cfg.simulator) then
        local _, connected = Auto.simulator_alive()
        if not connected then
            log.warning("模拟器连接当前不可用，跳过关闭游戏；后续初始化将重建连接")
            return
        end
        Auto.simulator_close_app()
        return
    end
    Auto.kill_game_native()
    Auto.sleep(10)
    local wait_start = time.wall_s()
    while #game_processes() > 0 do
        if time.wall_s() - wait_start > 30 then
            log.warning("等待游戏进程退出超时(30s)，继续后续流程")
            break
        end
        Auto.sleep(1)
    end
end

M.start_game = start_game
M.ensure_window = ensure_window
M.init_game = init_game
M.ensure_simulator_game_started = ensure_simulator_game_started
M._game_processes = game_processes
M.kill_game = kill_game

return M
