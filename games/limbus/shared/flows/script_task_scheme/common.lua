-- script_task_scheme/common.lua: shared helpers for script_task_scheme submodules.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local time = require("shared.runtime.limbus_time")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local task_hooks = require("shared.runtime.task_hooks")
local retry_mod = require("shared.system.retry")
local battle_mod = require("shared.battle.battle")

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
    return retry_mod.start_game()
end

function M.battle_to_battle()
    return battle_mod.battle:to_battle()
end

function M.battle_fight(combat_count)
    local battle = battle_mod.battle
    if combat_count == nil then
        return battle:fight()
    end
    return battle:fight({ combat_count = combat_count })
end

util.register("shared.flows.script_task_scheme.common", M)
return M
