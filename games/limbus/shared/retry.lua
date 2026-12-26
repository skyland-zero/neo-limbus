-- retry.lua: connection retry, game restart and stall-timeout helpers.

local auto_mod = require("limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("limbus_util")
local time = require("limbus_time")
local cfg_mod = require("limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

M._last_title_screen_tap_time = 0.0
M._last_simulator_alive_check_time = 0.0
M.DEFAULT_TASK_STALL_TIMEOUT = 90
M.MIN_TASK_STALL_TIMEOUT = 30

local DEFAULT_TASK_STALL_TIMEOUT = M.DEFAULT_TASK_STALL_TIMEOUT
local MIN_TASK_STALL_TIMEOUT = M.MIN_TASK_STALL_TIMEOUT

local is_enabled = util.is_enabled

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

local function click_title_screen_safely()
    if not is_enabled(cfg.simulator) then
        Auto.mouse_click_blank({ times = 1 })
        return
    end

    local now = time.wall_s()
    if now - M._last_title_screen_tap_time < 15 then
        return
    end
    M._last_title_screen_tap_time = now

    local win_size = tonumber(cfg.set_win_size)
    if not win_size or win_size == 0 then
        win_size = 1080
    end
    local height = util.to_int(win_size)
    local width = util.to_int(height * 16 / 9)
    local tap_points = { { 0.86, 0.80 }, { 0.74, 0.83 }, { 0.91, 0.58 } }
    local point = tap_points[(math.floor(now / 10) % #tap_points) + 1]
    Auto.mouse_click({ util.to_int(width * point[1]), util.to_int(height * point[2]) })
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

local function restart_game()
    util.mod("script_task_scheme").init_game()
    Auto.sleep(3)
    util.mod("back_init_menu").back_init_menu()
end

local function parse_int_value(raw)
    local t = type(raw)
    if t == "number" then
        if raw ~= raw or raw == math.huge or raw == -math.huge then
            return nil
        end
        return util.to_int(raw)
    elseif t == "string" then
        local s = raw:match("^%s*(.-)%s*$")
        if s == "" or not s:match("^[+-]?%d+$") then
            return nil
        end
        local n = tonumber(s)
        return n and util.to_int(n) or nil
    elseif t == "boolean" then
        return raw and 1 or 0
    end
    return nil
end

local function get_task_stall_timeout()
    local raw = cfg.get_value("task_stall_timeout", DEFAULT_TASK_STALL_TIMEOUT)
    local configured = parse_int_value(raw)
    if configured == nil then
        return DEFAULT_TASK_STALL_TIMEOUT
    end
    if configured < MIN_TASK_STALL_TIMEOUT then
        return MIN_TASK_STALL_TIMEOUT
    end
    return configured
end

local function check_times(start_time, timeout, logs)
    if timeout == nil then
        timeout = get_task_stall_timeout()
    end
    if logs == nil then
        logs = true
    end

    local now_time = time.wall_s()
    local elapsed_int = util.to_int(now_time - start_time)
    if logs and elapsed_int > 9 and elapsed_int % 10 == 0 then
        log.info(
            "初始时间为" .. time.strftime("%H:%M:%S", start_time) ..
            "，此刻时间为" .. time.strftime("%H:%M:%S", now_time) ..
            "，已卡死" .. tostring(elapsed_int) .. "秒"
        )
        Auto.sleep(1)
    end
    if now_time - start_time > timeout then
        log.info("已卡死超过" .. tostring(timeout) .. "秒，尝试关闭重启游戏")
        M.kill_game()
        M.restart_game()
        return true
    end
    return false
end

local function retry()
    local start_time = time.wall_s()
    local config = type(cfg.config) == "table" and cfg.config or cfg
    local is_windows = not is_enabled(config.simulator)
    local saved_hwnd = is_windows and Auto.get_hwnd() or nil

    while true do
        local keep_going = false
        repeat
            if M.ensure_simulator_game_started() then
                start_time = time.wall_s()
                keep_going = true
                break
            end
            if is_windows then
                local hwnd = Auto.get_hwnd()
                if hwnd ~= saved_hwnd then
                    saved_hwnd = hwnd
                    start_time = time.wall_s()
                end
            end
            local restore_time = Auto.get_restore_time()
            if restore_time ~= nil and restore_time > start_time then
                start_time = restore_time
            end
            if M.check_times(start_time) then
                return false
            end
            if Auto.take_screenshot() == nil or Auto.find_element("base/connecting_assets.png") then
                keep_going = true
                break
            end
            local position = Auto.find_element("base/retry_countdown.png")
            if position then
                Auto.sleep(5)
                Auto.mouse_click({ position[1], position[2] }, { times = 3 })
                keep_going = true
                break
            end
            if Auto.click_element("base/retry.png", { threshold = 0.9 }) then
                Auto.mouse_to_blank()
                keep_going = true
                break
            end
            if Auto.find_element("base/retry_countdown.png")
                or Auto.find_element("base/retry.png")
                or Auto.find_element("base/try_again.png")
            then
                Auto.click_element("base/retry.png", { threshold = 0.9 })
                keep_going = true
                break
            end
            if Auto.find_element("base/clear_all_caches_assets.png", { model = "clam" }) then
                if not Auto.click_element("base/update_confirm_assets.png") then
                    M.click_title_screen_safely()
                end
                keep_going = true
                break
            end
            if Auto.click_element("base/only_option_assets.png", { model = "clam" }) then
                Auto.sleep(5)
                if not Auto.check_game_running() then
                    log.debug("检测到游戏未运行，调用 init_game() 重新初始化")
                    util.mod("script_task_scheme").init_game()
                end
                keep_going = true
                break
            end
        until true
        if not keep_going then
            break
        end
    end
end

M.start_game = start_game
M.ensure_simulator_game_started = ensure_simulator_game_started
M.click_title_screen_safely = click_title_screen_safely
M._game_processes = game_processes
M.kill_game = kill_game
M.get_task_stall_timeout = get_task_stall_timeout
M.check_times = check_times
M.retry = retry
M.restart_game = restart_game
M.Auto = Auto
M.cfg = cfg
M.log = log

util.register("retry", M)
return M
