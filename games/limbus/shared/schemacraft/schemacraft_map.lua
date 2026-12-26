-- schemacraft_map.lua: map grid reading and route selection (native Lua port of tasks/tools/schemacraft_map).
-- Cells are integer (x, y) offsets stored as arrays {x, y}; table keys use cell_key(cell) -> "x,y".

local util = require("shared.runtime.limbus_util")

local M = {}

local MAP_AREA = { 64, 148, 2496, 1160 } -- 2560x1440，排除顶栏和队伍栏。
local GRID_SPACING = 328
M.MAP_AREA = MAP_AREA
M.GRID_SPACING = GRID_SPACING

local function norm_int(v)
    v = tonumber(v) or 0
    if v >= 0 then return math.floor(v + 0.5) end
    return math.ceil(v - 0.5)
end

local function cell_key(p)
    return tostring(norm_int(p[1])) .. "," .. tostring(norm_int(p[2]))
end
M.cell_key = cell_key

local function parse_cell_key(k)
    local sx, sy = string.match(tostring(k), "^(-?%d+),(-?%d+)$")
    return tonumber(sx) or 0, tonumber(sy) or 0
end
M.parse_cell_key = parse_cell_key

local function parse_key_point(k)
    local x, y = parse_cell_key(k)
    return { x, y }
end

local function sort_cell_keys(list)
    table.sort(list, function(a, b)
        local ax, ay = parse_cell_key(a)
        local bx, by = parse_cell_key(b)
        if ax ~= bx then return ax < bx end
        return ay < by
    end)
    return list
end

local set_mt = {
    __index = {
        clear = function(self)
            for k in pairs(self) do self[k] = nil end
        end,
        add = function(self, k) self[k] = true end,
        has = function(self, k) return self[k] == true end,
    },
}
local function new_set()
    return setmetatable({}, set_mt)
end
M.new_set = new_set

local MapNode = {}
MapNode.__index = MapNode
function MapNode.new(kind, point, highlighted)
    return setmetatable({ kind = kind, point = point, highlighted = highlighted }, MapNode)
end
setmetatable(MapNode, { __call = function(_, ...) return MapNode.new(...) end })
M.MapNode = MapNode

local MapView = {}
MapView.__index = MapView
function MapView.new(nodes, roads)
    return setmetatable({ nodes = nodes, roads = roads }, MapView)
end
function MapView:any_lit()
    for i = 1, #self.roads do
        local edge = self.roads[i]
        if edge.lit then return true end
    end
    return false
end
setmetatable(MapView, { __call = function(_, ...) return MapView.new(...) end })
M.MapView = MapView

local function _road(frame, a, b, scale)
    return frame:_road(a, b, scale)
end
M._road = _road

local function read_map(frame, current)
    -- 以玩家图标对齐格位。拖动画面只改变点击坐标，不改变本层格位。
    local players = nil
    local scale = nil
    local scales = { 1, 0.9, 0.8, 0.7, 0.6, 0.5 }
    for i = 1, #scales do
        local sc = scales[i]
        local found = frame:find("player_marker", MAP_AREA, 0.72, sc)
        if found ~= nil and #found > 0 then
            players = found
            scale = sc
            break
        end
    end
    if scale == nil then
        return nil
    end
    local px, pyi = players[1][1], players[1][2]

    local spacing = GRID_SPACING * scale
    local kinds = {}
    local kind_defs = {
        { "event_node", 0.48 },
        { "respite_node", 0.60 },
        { "regular_encounter_node", 0.50 },
        { "boss_node", 0.51 },
        { "cleared_node", 0.5 },
    }
    for i = 1, #kind_defs do
        local kind = kind_defs[i][1]
        local threshold = kind_defs[i][2]
        local matches = frame:find(kind, MAP_AREA, threshold, scale)
        if matches ~= nil then
            for j = 1, #matches do
                local x, y = matches[j][1], matches[j][2]
                local dx = util.round((x - px) / spacing)
                local dy = util.round((y - pyi) / spacing)
                if math.max(math.abs(x - px - dx * spacing), math.abs(y - pyi - dy * spacing)) < spacing * 0.13 then
                    kinds[cell_key({ dx, dy })] = kind
                end
            end
        end
    end

    local left, top, right, bottom = MAP_AREA[1], MAP_AREA[2], MAP_AREA[3], MAP_AREA[4]
    local radius = util.to_int(util.round(45 * scale))
    local nodes = {}
    local dy_start = math.ceil((top - pyi) / spacing)
    local dy_end = math.floor((bottom - pyi) / spacing)
    local dx_start = math.ceil((left - px) / spacing)
    local dx_end = math.floor((right - px) / spacing)
    for dy = dy_start, dy_end do
        for dx = dx_start, dx_end do
            local x = util.to_int(util.round(px + dx * spacing))
            local y = util.to_int(util.round(pyi + dy * spacing))
            if not (x >= 1950 and y >= 1040) then -- 骰子按钮盖住的格子不能点击。
                local highlighted = frame:blue_fraction({ x - radius, y - radius, x + radius, y + radius }) > 0.35
                local kind = nil
                if dx == 0 and dy == 0 then
                    kind = "cleared_node"
                else
                    kind = kinds[cell_key({ dx, dy })]
                end
                if kind ~= nil or highlighted then
                    local key = cell_key({ current[1] + dx, current[2] + dy })
                    nodes[key] = MapNode.new(kind or "new", { x, y }, highlighted)
                end
            end
        end
    end

    local roads = {}
    local node_keys = {}
    for key in pairs(nodes) do node_keys[#node_keys + 1] = key end
    sort_cell_keys(node_keys)
    for i = 1, #node_keys do
        local key = node_keys[i]
        local node = nodes[key]
        local x, y = parse_cell_key(key)
        local others = { cell_key({ x + 1, y }), cell_key({ x, y + 1 }) }
        for j = 1, #others do
            local other = others[j]
            local onode = nodes[other]
            if onode ~= nil then
                local lit = _road(frame, node.point, onode.point, scale)
                if lit ~= nil then
                    roads[#roads + 1] = { a = key, b = other, lit = lit }
                end
            end
        end
    end
    return MapView.new(nodes, roads)
end
M.read_map = read_map

local FloorMap = {}
FloorMap.__index = FloorMap

function FloorMap.new()
    local self = setmetatable({}, FloorMap)
    self.current = { 0, 0 }
    self.kinds = {}
    self.kinds[cell_key(self.current)] = "cleared_node"
    self.roads = {}
    self.surveyed = new_set()
    self.target = nil
    self.entered = false
    self.rejected = new_set()
    return self
end
setmetatable(FloorMap, { __call = function(_, ...) return FloorMap.new(...) end })
M.FloorMap = FloorMap

function FloorMap:reject_target()
    if self.target ~= nil then
        self.rejected[cell_key(self.target)] = true
    end
    self.target = nil
    self.entered = false
end

function FloorMap:arrive()
    -- 点开详情不算移动。确认进入并回到地图后才更新当前位置。
    if self.entered and self.target ~= nil then
        self.current = { self.target[1], self.target[2] }
        self.kinds[cell_key(self.current)] = "cleared_node"
        self.rejected:clear()
        self.target = nil
        self.entered = false
    end
end

function FloorMap:clear_rejected()
    self.rejected:clear()
end

local function target_lt(a, b)
    local af = a.flag and 1 or 0
    local bf = b.flag and 1 or 0
    if af ~= bf then return af < bf end
    local ax, ay = parse_cell_key(a.cell)
    local bx, by = parse_cell_key(b.cell)
    if ax ~= bx then return ax < bx end
    if ay ~= by then return ay < by end
    local fx, fy = parse_cell_key(a.first)
    local gx, gy = parse_cell_key(b.first)
    if fx ~= gx then return fx < gx end
    return fy < gy
end

function FloorMap:choose(view)
    for key, node in pairs(view.nodes) do
        local existing = self.kinds[key]
        if existing == nil or (existing ~= "cleared_node" and node.kind ~= "new") then
            self.kinds[key] = node.kind
        end
    end
    local lit_roads = {}
    for i = 1, #view.roads do
        local edge = view.roads[i]
        local a, b, lit = edge.a, edge.b, edge.lit
        if self.roads[a] == nil then self.roads[a] = new_set() end
        self.roads[a][b] = true
        if self.roads[b] == nil then self.roads[b] = new_set() end
        self.roads[b][a] = true
        if lit then
            if lit_roads[a] == nil then lit_roads[a] = new_set() end
            lit_roads[a][b] = true
            if lit_roads[b] == nil then lit_roads[b] = new_set() end
            lit_roads[b][a] = true
        end
    end

    -- 首领可跨格直达，整条路线都须由本次投掷点亮。
    local current_key = cell_key(self.current)
    local reachable = new_set()
    reachable[current_key] = true
    local queue = { current_key }
    local qhead = 1
    while qhead <= #queue do
        local cell = queue[qhead]
        qhead = qhead + 1
        local node = view.nodes[cell]
        -- 新版首领保持红色，以本次投掷点亮的完整路线判断可达性。
        if node ~= nil and node.kind == self.kinds[cell] and self.kinds[cell] == "boss_node"
            and not self.rejected[cell] then
            return parse_key_point(cell)
        end
        local neigh = lit_roads[cell]
        if neigh ~= nil then
            local neighbors = {}
            for k in pairs(neigh) do
                if not reachable[k] then neighbors[#neighbors + 1] = k end
            end
            for j = 1, #neighbors do
                local k = neighbors[j]
                reachable[k] = true
                queue[#queue + 1] = k
            end
        end
    end

    local available = {}
    local cur_lit = lit_roads[current_key]
    if cur_lit ~= nil then
        for k in pairs(cur_lit) do
            local node = view.nodes[k]
            if not self.rejected[k] and ((node ~= nil and node.highlighted) or self.kinds[k] == "cleared_node") then
                available[#available + 1] = k
            end
        end
    end
    if #available == 0 then
        return nil
    end
    sort_cell_keys(available)
    self.surveyed[current_key] = true
    -- 按实际连线逐层搜索，保存到每个目的地的第一步。只在同一距离内优先普通战。
    local q = {}
    for i = 1, #available do
        q[i] = { cell = available[i], first = available[i] }
    end
    local seen = new_set()
    seen[current_key] = true
    for i = 1, #available do seen[available[i]] = true end
    for k in pairs(self.rejected) do seen[k] = true end
    local unexplored_exit = nil
    local head = 1
    while head <= #q do
        local targets = {}
        local level_len = #q - head + 1
        for _ = 1, level_len do
            local item = q[head]
            head = head + 1
            local cell, first = item.cell, item.first
            if self.kinds[cell] ~= "cleared_node" then
                targets[#targets + 1] = {
                    flag = self.kinds[cell] ~= "regular_encounter_node",
                    cell = cell,
                    first = first,
                }
            else
                if unexplored_exit == nil and not self.surveyed[cell] then
                    unexplored_exit = first
                end
                local nbrs = self.roads[cell]
                if nbrs ~= nil then
                    local others = {}
                    for k in pairs(nbrs) do others[#others + 1] = k end
                    sort_cell_keys(others)
                    for j = 1, #others do
                        local other = others[j]
                        if not seen[other] then
                            seen[other] = true
                            q[#q + 1] = { cell = other, first = first }
                        end
                    end
                end
            end
        end
        if #targets > 0 then
            local best = targets[1]
            for i = 2, #targets do
                if target_lt(targets[i], best) then best = targets[i] end
            end
            return parse_key_point(best.first)
        end
    end
    -- 中途接手续局时，已通关的岔口也可能还有本次运行未看见的出口。
    if unexplored_exit ~= nil then
        return parse_key_point(unexplored_exit)
    end
    return nil
end

util.register("shared.schemacraft.schemacraft_map", M)
return M
