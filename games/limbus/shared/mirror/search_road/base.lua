-- search_road/base.lua: shared constants, Row enum and Node class for route planning.

local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

-- Road grid spacing calibrated against 2560x1440 screenshots.
local ROAD_COLUMN_GAP = 520
local ROAD_ROW_GAP = 437
M.ROAD_COLUMN_GAP = ROAD_COLUMN_GAP
M.ROAD_ROW_GAP = ROAD_ROW_GAP

local all_node_weight = {
    battle = 4,
    boss_battle = 6,
    event = 1,
    focused_encounter = 6,
    risky_encounter = 7,
    shop = 2,
    abnormality_focused_encounter = 6,
}
local DEFAULT_WEIGHT = 999
M.all_node_weight = all_node_weight
M.DEFAULT_WEIGHT = DEFAULT_WEIGHT

-- Row enum: TOP=1, MID=0, BOTTOM=-1 -----------------------------------------

local Row = {}
local function make_row(name, value)
    local member = { name = name, value = value }
    setmetatable(member, {
        __tostring = function(self) return "Row." .. self.name end,
    })
    Row[name] = member
    return member
end
make_row("TOP", 1)
make_row("MID", 0)
make_row("BOTTOM", -1)

local ROW_BY_VALUE = {
    [1] = Row.TOP,
    [0] = Row.MID,
    [-1] = Row.BOTTOM,
}

local function row_from_value(value)
    return ROW_BY_VALUE[value]
end
M.Row = Row
M.row_from_value = row_from_value

-- Map a screen Y coordinate to a logical Row relative to the bus.
local function position_from_y(y, bus_position, bus_row)
    local win = tonumber(cfg.set_win_size) or 1080
    local y_gap = ROAD_ROW_GAP * win / 1440
    local value = bus_row.value + util.round((bus_position[2] - y) / y_gap, 0)
    return row_from_value(value)
end
M._position_from_y = position_from_y

-- Node ----------------------------------------------------------------------

local Node = {}
local node_seq = 0
local node_ids = setmetatable({}, { __mode = "k" })

local function node_id(node)
    return node_ids[node] or 0
end
M._node_id = node_id

local function node_tostring(self, seen)
    seen = seen or {}
    if seen[self] then return "Node(...)" end
    seen[self] = true
    local parts = {}
    for i = 1, #self.next_nodes do
        parts[i] = node_tostring(self.next_nodes[i], seen)
    end
    seen[self] = nil
    local cls = self.node_class == nil and "nil" or tostring(self.node_class)
    return "Node(" .. cls .. ", 权重=" .. tostring(self.weight) .. ", 指向=[" .. table.concat(parts, ", ") .. "])"
end

Node.__index = Node
Node.__tostring = function(self) return node_tostring(self) end

function Node.new(node_class, weight)
    if weight == nil then weight = DEFAULT_WEIGHT end
    node_seq = node_seq + 1
    local self = setmetatable({
        node_class = node_class,
        weight = weight,
        next_nodes = {},
    }, Node)
    node_ids[self] = node_seq
    return self
end

function Node:add_next_node(next_node)
    for i = 1, #self.next_nodes do
        if self.next_nodes[i] == next_node then return end
    end
    self.next_nodes[#self.next_nodes + 1] = next_node
end

M.Node = Node

return M
