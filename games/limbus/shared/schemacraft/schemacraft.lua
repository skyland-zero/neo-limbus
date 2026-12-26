-- schemacraft.lua: Schemacraft tool (native Lua port of tasks/tools/schemacraft).
-- Facade over shared/schemacraft/{frame,runner_core,runner_actions,runner_states,runner_map,runner_reward}.lua
-- and shared/schemacraft_map.lua.

local util = require("shared.runtime.limbus_util")
local F = require("shared.schemacraft.frame")
local map_mod = require("shared.schemacraft.schemacraft_map")
require("shared.schemacraft.runner_actions")
require("shared.schemacraft.runner_states")
require("shared.schemacraft.runner_map")
require("shared.schemacraft.runner_reward")
local Runner = require("shared.schemacraft.runner_core").Runner

local M = {}

M.FRAME_SIZE = F.FRAME_SIZE
M.MAP_SETTINGS = F.MAP_SETTINGS
M.REPORT_CONFIRM = F.REPORT_CONFIRM
M.RESULT_CONFIRM = F.RESULT_CONFIRM
M.PASS_CONFIRM = F.PASS_CONFIRM
M.REWARD_CONFIRM = F.REWARD_CONFIRM
M.TEAM_LIMIT_CANCEL = F.TEAM_LIMIT_CANCEL
M.SCHEMA_CONFIRM = F.SCHEMA_CONFIRM
M.START_CRAFT = F.START_CRAFT
M.ROLL_DICE = F.ROLL_DICE
M.SCAN_MAP = F.SCAN_MAP
M.SCAN_MAP_UP = F.SCAN_MAP_UP
M.CLEAR_MAP_HOVER = F.CLEAR_MAP_HOVER
M.LOBBY_WEEKLY_EXP_BOX = F.LOBBY_WEEKLY_EXP_BOX
M.WEEKLY_EXP_CAP = F.WEEKLY_EXP_CAP
M.RESULT_LIMIT_BOXES = F.RESULT_LIMIT_BOXES

M.SchemacraftFrame = F.SchemacraftFrame
M.NodeTiming = F.NodeTiming
M.RewardChoice = F.RewardChoice
M.SchemacraftRunner = Runner

M.MAP_AREA = map_mod.MAP_AREA
M.GRID_SPACING = map_mod.GRID_SPACING
M.FloorMap = map_mod.FloorMap
M.read_map = map_mod.read_map
M.cell_key = map_mod.cell_key
M.parse_cell_key = map_mod.parse_cell_key

M.new = function(opts_or_on_status)
    return Runner.new(opts_or_on_status)
end

util.register("shared.schemacraft.schemacraft", M)
return M
