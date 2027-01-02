-- retry.lua: connection retry, game restart and stall-timeout helpers.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local time = require("shared.runtime.limbus_time")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local lifecycle = require("shared.system.game_lifecycle")

local M = {}

M._last_title_screen_tap_time = 0.0
M._last_simulator_alive_check_time = 0.0
M.DEFAULT_TASK_STALL_TIMEOUT = 90
M.MIN_TASK_STALL_TIMEOUT = 30
M.MAX_AUTO_RESTARTS_PER_WINDOW = 2
M.RESTART_WINDOW_SECONDS = 600
M.GAME_EXIT_GRACE_SECONDS = 10
M.RECOVERY_RETRY_BACKOFF_SECONDS = 15
M._in_recovery = false
M._restart_timestamps = {}

local DEFAULT_TASK_STALL_TIMEOUT = M.DEFAULT_TASK_STALL_TIMEOUT
local MIN_TASK_STALL_TIMEOUT = M.MIN_TASK_STALL_TIMEOUT

local is_enabled = util.is_enabled
local recovery_handler = nil

local function prune_restart_timestamps(now_s)
    local now = now_s or time.wall_s()
    local kept = {}
    local window = M.RESTART_WINDOW_SECONDS or 600
    for _, ts in ipairs(M._restart_timestamps) do
        if now - ts < window then
            kept[#kept + 1] = ts
        end
    end
    M._restart_timestamps = kept
    return kept, now
end

local function can_auto_restart(now_s)
    local kept = prune_restart_timestamps(now_s)
    if M._in_recovery then
        return false, "in_recovery"
    end
    if #kept >= (M.MAX_AUTO_RESTARTS_PER_WINDOW or 2) then
        return false, "restart_limit"
    end
    return true, nil
end
M.can_auto_restart = can_auto_restart

local function record_auto_restart(now_s)
    M._restart_timestamps[#M._restart_timestamps + 1] = now_s or time.wall_s()
end

local function reset_restart_guard()
    M._in_recovery = false
    M._restart_timestamps = {}
end
M.reset_restart_guard = reset_restart_guard

local function set_recovery_handler(fn)
    recovery_handler = fn
end

local start_game = lifecycle.start_game
local init_game = lifecycle.init_game
local ensure_simulator_game_started = lifecycle.ensure_simulator_game_started
local game_processes = lifecycle._game_processes
local kill_game = lifecycle.kill_game

local function click_title_screen_safely()
    local now = time.wall_s()
    if now - M._last_title_screen_tap_time < 8 then
        return
    end
    M._last_title_screen_tap_time = now

    local win_size = tonumber(cfg.set_win_size)
    if not win_size or win_size == 0 then
        win_size = 1080
    end
    local height = util.to_int(win_size)
    local width = util.to_int(height * 16 / 9)
    if not is_enabled(cfg.simulator) then
        -- Click the center-lower TOUCH TO START banner (well away from Clear Cache / Custom Language at bottom-left).
        Auto.mouse_click({ util.to_int(width * 0.50), util.to_int(height * 0.72) })
        return
    end

    local tap_points = { { 0.86, 0.80 }, { 0.74, 0.83 }, { 0.91, 0.58 } }
    local point = tap_points[(math.floor(now / 10) % #tap_points) + 1]
    Auto.mouse_click({ util.to_int(width * point[1]), util.to_int(height * point[2]) })
end

local function restart_game()
    if M._in_recovery then
        log.warning("已在重启恢复流程中，跳过递归重启")
        return false
    end
    M._in_recovery = true
    local ok, res = pcall(function()
        local max_attempts = math.max(1, tonumber(M.MAX_AUTO_RESTARTS_PER_WINDOW) or 2)
        for attempt = 1, max_attempts do
            if attempt > 1 then
                local kept, now = prune_restart_timestamps(time.wall_s())
                if #kept >= max_attempts then
                    log.error("重启恢复已达窗口上限，停止再次重启")
                    return false
                end
                local backoff = tonumber(M.RECOVERY_RETRY_BACKOFF_SECONDS) or 15
                log.warning(string.format("重启恢复失败，等待%ds后重试 (%d/%d)", backoff, attempt, max_attempts))
                if backoff > 0 then
                    Auto.sleep(backoff)
                end
                record_auto_restart(now)
            end
            local init_res = lifecycle.init_game()
            if init_res ~= false then
                Auto.sleep(3)
                if recovery_handler == nil then
                    return true
                end
                local rec_res = recovery_handler()
                if rec_res ~= false then
                    return rec_res
                end
            else
                log.warning(string.format("游戏启动/窗口初始化失败 (attempt=%d/%d)", attempt, max_attempts))
            end
        end
        return false
    end)
    M._in_recovery = false
    if not ok then
        error(res, 0)
    end
    return res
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
        local allowed, reason = can_auto_restart(now_time)
        if not allowed then
            local msg = string.format(
                "已卡死超过%s秒，但触发防循环重启保护(%s)，不再强杀重启游戏",
                tostring(timeout), tostring(reason)
            )
            if reason == "restart_limit" then
                log.error(msg)
            else
                log.warning(msg)
            end
            return true
        end
        record_auto_restart(now_time)
        log.info("已卡死超过" .. tostring(timeout) .. "秒，尝试关闭重启游戏")
        M.kill_game()
        M.restart_game()
        return true
    end
    return false
end

local function retry()
    local start_time = time.wall_s()
    local dead_since = nil
    local config = type(cfg.config) == "table" and cfg.config or cfg
    local is_windows = not is_enabled(config.simulator)
    local saved_hwnd = is_windows and Auto.get_hwnd() or nil

    while true do
        local keep_going = false
        repeat
            if M.ensure_simulator_game_started() then
                start_time = time.wall_s()
                dead_since = nil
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
            local frame = Auto.take_screenshot()
            if frame == nil then
                if is_windows and type(Auto.check_game_running) == "function" and Auto.check_game_running() == false then
                    local now_s = time.wall_s()
                    if dead_since == nil then
                        dead_since = now_s
                    elseif now_s - dead_since >= (tonumber(M.GAME_EXIT_GRACE_SECONDS) or 10) then
                        log.warning(string.format("检测到游戏进程已退出超过%ds，提前触发恢复/重启", tonumber(M.GAME_EXIT_GRACE_SECONDS) or 10))
                        M.check_times(start_time, -1, false)
                        return false
                    end
                else
                    dead_since = nil
                end
                Auto.sleep(0.5)
                keep_going = true
                break
            end
            dead_since = nil
            if Auto.find_element("base/connecting_assets.png") then
                Auto.sleep(0.5)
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
                    lifecycle.init_game()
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
M.init_game = init_game
M.set_recovery_handler = set_recovery_handler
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

util.register("shared.system.retry", M)
return M
