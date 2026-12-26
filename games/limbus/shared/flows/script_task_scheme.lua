-- script_task_scheme.lua: headless task orchestration facade.
-- Facade over shared/script_task_scheme/{common,combat,task}.lua.

local auto_mod = require("shared.runtime.limbus_auto")
local util = require("shared.runtime.limbus_util")
local common = require("shared.flows.script_task_scheme.common")
local combat = require("shared.flows.script_task_scheme.combat")
local task = require("shared.flows.script_task_scheme.task")

local M = {}

M.Auto = auto_mod.Auto
M.cfg = common.cfg
M.log = common.log
M.path_manager = auto_mod.path_manager

M.onetime_EXP_process = combat.onetime_EXP_process
M.onetime_thread_process = combat.onetime_thread_process
M.onetime_mir_process = combat.onetime_mir_process
M.to_get_reward = combat.to_get_reward
M.init_game = task.init_game
M._warn_if_game_monitor_hdr_enabled = task._warn_if_game_monitor_hdr_enabled
M.Resonate_with_Ahab = task.Resonate_with_Ahab
M._get_game_rendering_scale = task._get_game_rendering_scale
M._batch_combat = combat._batch_combat
M._single_combat_run = combat._single_combat_run
M.Daily_task_wrapper = combat.Daily_task_wrapper
M.Buy_enkephalin = combat.Buy_enkephalin
M.Mirror_task = combat.Mirror_task
M.script_task = task.script_task

util.register("shared.flows.script_task_scheme", M)
return M
