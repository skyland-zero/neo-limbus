-- search_road.lua: mirror dungeon map node identification and road planning
-- (native rewrite of tasks/mirror/search_road).
-- Facade over shared/search_road/{graph,identify,planner,strategies}.lua.

local util = require("shared.runtime.limbus_util")
local base = require("shared.mirror.search_road.base")
local graph = require("shared.mirror.search_road.graph")
local identify = require("shared.mirror.search_road.identify")
local planner = require("shared.mirror.search_road.planner")
local strategies = require("shared.mirror.search_road.strategies")

local M = {}

M.ROAD_COLUMN_GAP = base.ROAD_COLUMN_GAP
M.ROAD_ROW_GAP = base.ROAD_ROW_GAP
M.MirrorMap = strategies.MirrorMap
M.get_node_weight = identify.get_node_weight
M._keyboard_enter_succeeded = strategies._keyboard_enter_succeeded
M.search_road_simple_keyboard = strategies.search_road_simple_keyboard
M.search_road_default_distance = strategies.search_road_default_distance
M.search_road_farthest_distance = strategies.search_road_farthest_distance
M.search_road_from_road_map = planner.search_road_from_road_map
M._get_ort_session = identify._get_ort_session
M.identify_nodes = identify.identify_nodes
M.identify_road = identify.identify_road
M._position_from_y = base._position_from_y
M.divide_the_area_by_y = identify.divide_the_area_by_y
M.divide_the_area_by_x = identify.divide_the_area_by_x
M.all_node_weight = base.all_node_weight
M.DEFAULT_WEIGHT = base.DEFAULT_WEIGHT
M.Row = base.Row
M.Node = base.Node
M.RouteGraph = graph.RouteGraph

util.register("shared.mirror.search_road", M)
return M
