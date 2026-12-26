-- script_task_scheme/common.lua: shared helpers for script_task_scheme submodules.

local auto_mod = require("limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("limbus_util")
local time = require("limbus_time")
local cfg_mod = require("limbus_cfg")
local cfg = cfg_mod.cfg
local task_hooks = require("task_hooks")

local M = {}

M.Auto = Auto
M.log = log
M.util = util
M.time = time
M.cfg = cfg
M.path_manager = auto_mod.path_manager
M.task_hooks = task_hooks

function M.with_time_log(task_name, fn, calculate_time)
    if calculate_time == nil then
        calculate_time = true
    end
    return function(...)
        log.info("开始执行 " .. task_name)
        local start_time = time.wall_s()
        local result = fn(...)
        local end_time = time.wall_s()
        log.info("结束执行 " .. task_name)
        if calculate_time then
            log.debug("结束执行 " .. task_name .. " 耗时:" .. util.format_hms(end_time - start_time))
        end
        return result
    end
end

function M.resolve_hooks(hooks)
    if hooks ~= nil and hooks ~= false then
        return hooks
    end
    return task_hooks.get_task_hooks()
end

M.is_enabled = util.is_enabled

function M.config_table()
    local c = rawget(cfg, "config")
    return type(c) == "table" and c or cfg
end

function M.teams_config()
    local c = rawget(cfg, "config")
    if type(c) == "table" and type(c.teams) == "table" then
        return c.teams
    end
    if type(cfg.teams) == "table" then
        return cfg.teams
    end
    return {}
end

function M.start_game()
    local ok_mod, retry_mod = pcall(util.mod, "retry")
    if ok_mod and type(retry_mod) == "table" and type(retry_mod.start_game) == "function" then
        return retry_mod.start_game()
    end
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

function M.battle_to_battle()
    return util.mod("battle").battle:to_battle()
end

function M.battle_fight(combat_count)
    local battle = util.mod("battle").battle
    if combat_count == nil then
        return battle:fight()
    end
    return battle:fight({ combat_count = combat_count })
end

util.register("script_task_scheme.common", M)
return M
