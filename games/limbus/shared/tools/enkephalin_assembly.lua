-- enkephalin_assembly.lua: headless ProductionRunner for the auto-enkephalin tool.
-- Behavior source: temp/AhabAssistantLimbusCompany/tasks/tools/enkephalin_assembly

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local lifecycle = require("shared.system.game_lifecycle")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local make_enkephalin_mod = require("shared.daily.make_enkephalin_module")

local M = {}

-- Upstream calls initialize_paths(reset_eliminations=False): preserve theme,
-- language and both elimination flags (and keep the engine mirror in sync).
local function initialize_paths_preserve_eliminations()
    local pm = auto_mod.path_manager
    pm.initialize_paths(false)
end

-- Cooperative replacement for threading.Event (single-threaded Lua runtime).
local function make_stop_event()
    local ev = { _set = false }
    function ev:set()
        self._set = true
    end
    function ev:is_set()
        return self._set == true
    end
    function ev:wait(timeout)
        if self._set then
            return true
        end
        if timeout ~= nil and timeout > 0 then
            -- Cancellation from Auto.sleep is allowed to propagate.
            Auto.sleep(timeout)
        end
        return self._set == true
    end
    return ev
end

local function error_text(e)
    if type(e) == "string" then
        return e
    end
    if type(e) == "table" then
        if type(e.message) == "string" then return e.message end
        if type(e.errorInfo) == "string" then return e.errorInfo end
        if type(e.msg) == "string" then return e.msg end
    end
    return tostring(e)
end

local is_enabled = util.is_enabled

local ProductionRunner = {}
ProductionRunner.__index = ProductionRunner

function ProductionRunner.new(opts)
    local req = opts or {}
    return setmetatable({
        kill_game_enabled = is_enabled(req.kill_game_enabled),
        stop_event = make_stop_event(),
        _init_retry_count = 0,
        _last_back_init_restart_time = 0.0,
    }, ProductionRunner)
end

-- Upstream exposes `production_running` as a property; in Lua it is a method.
function ProductionRunner:production_running()
    return not self.stop_event:is_set()
end

function ProductionRunner:is_production_running()
    return self:production_running()
end

function ProductionRunner:stop()
    self.stop_event:set()
end

function ProductionRunner:run(opts)
    local req = opts or {}
    local on_initialized = req.on_initialized
    local on_error = req.on_error
    local on_waiting = req.on_waiting

    while self:production_running() do
        local init_ok, init_err = pcall(function()
            lifecycle.init_game()
            self._init_retry_count = 0
            self:_set_win(on_error)
            initialize_paths_preserve_eliminations()
            Auto.clear_img_cache()
            if on_initialized ~= nil then
                on_initialized()
            end
        end)

        if not init_ok then
            if util.is_cancel(init_err) then
                return
            end
            local retry_later = false
            if not is_enabled(cfg.simulator) and self:_is_set_window_access_denied(init_err) then
                self._init_retry_count = self._init_retry_count + 1
                if self._init_retry_count <= 8 then
                    local count = self._init_retry_count
                    local wait_seconds = math.min(2 * count, 10)
                    local msg = "游戏窗口尚未就绪，" .. tostring(wait_seconds) .. "秒后重试初始化 (" .. tostring(count) .. "/8)"
                    log.warning(
                        "init_game 遇到 SetWindowPos 拒绝访问，等待" .. tostring(wait_seconds)
                            .. "秒重试 (" .. tostring(count) .. "/8): " .. tostring(init_err)
                    )
                    if on_error ~= nil then
                        on_error(msg)
                    end
                    self:_sleep_with_stop_check(wait_seconds)
                    retry_later = true
                end
            end
            if not retry_later then
                if on_error ~= nil then
                    on_error("游戏初始化错误: " .. tostring(init_err))
                end
                self:_sleep_with_stop_check(2.0)
                return
            end
        else
            -- Upstream only catches userStopError here; other errors propagate.
            local ok, err = pcall(function()
                local make_mod = make_enkephalin_mod
                if self:_back_init_menu_with_tool_policy(on_error) == false then
                    log.warning("自动换饼返回主界面失败，准备重新初始化后重试")
                    self:_sleep_with_stop_check(1.0)
                    return
                end
                make_mod.make_enkephalin_module({ cancel = false, skip = false })
                while not Auto.find_element("enkephalin/lunacy_assets.png", { take_screenshot = true }) do
                    Auto.click_element("enkephalin/use_lunacy_assets.png")
                end
                local current_enkephalin = make_mod.get_current_enkephalin()
                if current_enkephalin == nil then
                    log.warning("无法识别当前体力，跳过本次循环")
                    self:_sleep_with_stop_check(30.0)
                    return
                end
                local timing = nil
                for _ = 1, 60 do
                    timing = make_mod.get_the_timing(true)
                    if timing then
                        break
                    end
                end
                if timing == nil then
                    log.warning("无法获取体力回复时间，跳过本次循环")
                    self:_sleep_with_stop_check(60.0)
                    return
                end
                Auto.mouse_click_blank()
                if current_enkephalin >= 20 then
                    make_mod.make_enkephalin_module({ skip = false })
                end
                -- Upstream treats False/True as 0/1 in arithmetic; normalize for Lua.
                local timing_offset = 0
                if type(timing) == "number" then
                    timing_offset = timing
                end
                local sleep_time = (20 - current_enkephalin % 20 - 1) * 6 * 60 + timing_offset
                if on_waiting ~= nil then
                    on_waiting(current_enkephalin, timing, sleep_time)
                end
                if self.kill_game_enabled then
                    retry_mod.kill_game()
                end
                self:_sleep_with_stop_check(sleep_time)
            end)
            if not ok then
                if util.is_cancel(err) then
                    return
                end
                error(err, 0)
            end
        end
    end
end

function ProductionRunner:_back_init_menu_with_tool_policy(on_error)
    local simulator = is_enabled(cfg.simulator)
    local restart_timeout = simulator and 180.0 or 120.0
    local restart_cooldown = simulator and 120.0 or 60.0
    local start_time = Auto.now_s()
    local back_init = back_init_menu_mod

    while self:production_running() do
        if back_init.back_init_menu(false) then
            return true
        end

        local elapsed = Auto.now_s() - start_time
        if elapsed < restart_timeout then
            log.warning("自动换饼返回主界面未完成，已尝试" .. tostring(math.floor(elapsed)) .. "秒，继续尝试")
            self:_sleep_with_stop_check(1.5)
        else
            local now = Auto.now_s()
            local since_last_restart = now - self._last_back_init_restart_time
            if since_last_restart < restart_cooldown then
                local wait_seconds = math.max(1, math.floor(restart_cooldown - since_last_restart))
                log.warning("自动换饼返回主界面超时，但仍在重启冷却期，等待" .. tostring(wait_seconds) .. "秒后继续尝试")
                self:_sleep_with_stop_check(math.min(wait_seconds, 5))
            else
                log.error("自动换饼返回主界面超时（" .. tostring(math.floor(elapsed)) .. "秒），执行一次重启恢复")
                self._last_back_init_restart_time = now
                local ok, err = pcall(function()
                    retry_mod.kill_game()
                    lifecycle.init_game()
                    self:_set_win(on_error)
                end)
                if not ok then
                    if util.is_cancel(err) then
                        error(err, 0)
                    end
                    log.error("自动换饼重启后初始化失败: " .. tostring(err))
                    if on_error ~= nil then
                        on_error("自动换饼重启后初始化失败: " .. tostring(err))
                    end
                    self:_sleep_with_stop_check(2.0)
                end
                start_time = Auto.now_s()
            end
        end
    end

    return false
end

function ProductionRunner:_sleep_with_stop_check(seconds)
    local end_time = Auto.now_s() + math.max(0, tonumber(seconds) or 0)
    while Auto.now_s() < end_time and self:production_running() do
        local remain = end_time - Auto.now_s()
        self.stop_event:wait(math.max(0.05, math.min(0.5, remain)))
    end
end

function ProductionRunner:_is_set_window_access_denied(e)
    if type(e) == "table" then
        local args = e.args
        if type(args) == "table" and args[1] ~= nil and args[2] ~= nil then
            local code = tonumber(args[1])
            if code == 5 and tostring(args[2]) == "SetWindowPos" then
                return true
            end
        end
    end
    local msg = error_text(e)
    return string.find(msg, "SetWindowPos", 1, true) ~= nil
        and (string.find(msg, "拒绝访问", 1, true) ~= nil
            or string.find(msg, "Access is denied", 1, true) ~= nil)
end

function ProductionRunner:_set_win(on_error)
    if is_enabled(cfg.simulator) then
        return
    end
    local ok, err = pcall(function()
        local hwnd = Auto.get_hwnd()
        if hwnd == nil or hwnd == 0 then
            log.debug("自动换饼跳过窗口置顶恢复：未获取到有效游戏窗口句柄")
            return
        end
        -- Upstream calls SetWindowPos(hwnd, HWND_NOTOPMOST, SWP_NOMOVE | SWP_NOSIZE).
        -- The native bridge's reset_win clears topmost (and also restores window
        -- styles) without activating the window; closest available equivalent.
        Auto.reset_win({ activate = false })
    end)
    if not ok then
        if util.is_cancel(err) then
            error(err, 0)
        end
        if on_error ~= nil then
            on_error("窗口设置错误: " .. tostring(err))
        end
    end
end

M.ProductionRunner = ProductionRunner
M.new = ProductionRunner.new

util.register("shared.tools.enkephalin_assembly", M)
return M
