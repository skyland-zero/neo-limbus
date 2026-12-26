-- search_road/graph.lua: three-row mirror route graph and Dijkstra route finder.

local base = require("shared.mirror.search_road.base")

local M = {}

local Row = base.Row
local Node = base.Node
local node_id = base._node_id
local all_node_weight = base.all_node_weight
local position_from_y = base._position_from_y
local ALL_ROWS = { Row.TOP, Row.MID, Row.BOTTOM }

local function heap_less(a, b)
    if a.total ~= b.total then return a.total < b.total end
    return a.seq < b.seq
end

local function heap_push(heap, item)
    local i = #heap + 1
    heap[i] = item
    while i > 1 do
        local parent = math.floor(i / 2)
        if not heap_less(heap[i], heap[parent]) then break end
        heap[i], heap[parent] = heap[parent], heap[i]
        i = parent
    end
end

local function heap_pop(heap)
    local top = heap[1]
    local last = table.remove(heap)
    if #heap > 0 then
        heap[1] = last
        local i, n = 1, #heap
        while true do
            local left = i * 2
            local right = left + 1
            local smallest = i
            if left <= n and heap_less(heap[left], heap[smallest]) then smallest = left end
            if right <= n and heap_less(heap[right], heap[smallest]) then smallest = right end
            if smallest == i then break end
            heap[i], heap[smallest] = heap[smallest], heap[i]
            i = smallest
        end
    end
    return top
end

local function list_copy(list)
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    return out
end

local RouteGraph = {}
RouteGraph.__index = RouteGraph

function RouteGraph.new(all_nodes, bus_row, bus_position, hard_mode)
    local self = setmetatable({
        bus_row = bus_row,
        column_count = 0,
        columns = {},
        hard_mode = hard_mode == true,
    }, RouteGraph)
    self:_add_new_column()
    self:_set_node(1, bus_row, "bus", 1)
    self:_init_node(all_nodes, bus_position)
    return self
end

function RouteGraph:_add_new_column()
    local idx = self.column_count + 1
    self.columns[idx] = {
        [Row.TOP] = Node.new(),
        [Row.MID] = Node.new(),
        [Row.BOTTOM] = Node.new(),
    }
    self.column_count = idx
end

function RouteGraph:_set_node(column_number, position, class_name, weight)
    local col = self.columns[column_number]
    col[position].node_class = class_name
    col[position].weight = weight
end

function RouteGraph:_append_default_mid_column(class_name)
    self:_add_new_column()
    self:_set_node(self.column_count, Row.MID, class_name, 1)
    local prev = self.columns[self.column_count - 1]
    local mid = self.columns[self.column_count][Row.MID]
    for i = 1, #ALL_ROWS do
        prev[ALL_ROWS[i]]:add_next_node(mid)
    end
end

function RouteGraph:_column_has_any(col_idx, c1, c2)
    local col = self.columns[col_idx]
    for i = 1, #ALL_ROWS do
        local cls = col[ALL_ROWS[i]].node_class
        if cls == c1 or (c2 ~= nil and cls == c2) then return true end
    end
    return false
end

function RouteGraph:_init_node(all_nodes, bus_position)
    for _, column_data in ipairs(all_nodes) do
        self:_add_new_column()
        for _, node_entry in ipairs(column_data) do
            local vertical_pos = position_from_y(node_entry[2][2], bus_position, self.bus_row)
            if vertical_pos ~= nil then
                local weight = all_node_weight[node_entry[1]]
                if weight == nil then
                    error("unknown node class: " .. tostring(node_entry[1]), 0)
                end
                self:_set_node(self.column_count, vertical_pos, node_entry[1], weight)
            end
        end
    end

    if not self.hard_mode then
        if not self:_column_has_any(self.column_count, "shop", "boss_battle") then
            self:_append_default_mid_column("shop")
        end
        if not self:_column_has_any(self.column_count, "boss_battle") then
            self:_append_default_mid_column("boss_battle")
        end
    end
end

function RouteGraph:init_road(connections)
    for _, conn in ipairs(connections) do
        local column_number, source_position, target_position = conn[1], conn[2], conn[3]
        if not (self.hard_mode and column_number > 2) then
            local source = self.columns[column_number][source_position]
            local target = self.columns[column_number + 1][target_position]
            source:add_next_node(target)
        end
    end
end

function RouteGraph:get_node_column_info(node)
    for col_idx = 1, #self.columns do
        for pos, n in pairs(self.columns[col_idx]) do
            if n == node then
                return "column" .. tostring(col_idx), col_idx, pos
            end
        end
    end
    return nil, nil, nil
end

function RouteGraph:find_min_weight_route()
    local start_node = self.columns[1][self.bus_row]
    local target_set = {}
    local has_boss = false
    local distances = {}

    for col_idx = 1, #self.columns do
        for _, node in pairs(self.columns[col_idx]) do
            distances[node] = math.huge
            if node.node_class == "boss_battle" then
                target_set[node] = true
                has_boss = true
            end
        end
    end

    if not has_boss then
        local target_col = self.columns[math.min(self.column_count, 3)]
        if target_col == nil then
            return math.huge, {}
        end
        local has_target = false
        for _, node in pairs(target_col) do
            target_set[node] = true
            has_target = true
        end
        if not has_target then
            return math.huge, {}
        end
    end

    distances[start_node] = start_node.weight
    local heap = {}
    heap_push(heap, {
        total = start_node.weight,
        seq = node_id(start_node),
        node = start_node,
        path = { start_node },
    })
    local processed = {}
    local min_total = math.huge
    local min_path = {}

    while #heap > 0 do
        local entry = heap_pop(heap)
        local current_node = entry.node
        if not processed[current_node] then
            processed[current_node] = true
            if target_set[current_node] then
                if has_boss then
                    return entry.total, entry.path
                end
                if entry.total < min_total then
                    min_total = entry.total
                    min_path = list_copy(entry.path)
                end
            end
            for _, next_node in ipairs(current_node.next_nodes) do
                if not processed[next_node] then
                    local new_total = entry.total + next_node.weight
                    if new_total < distances[next_node] then
                        distances[next_node] = new_total
                        local new_path = list_copy(entry.path)
                        new_path[#new_path + 1] = next_node
                        heap_push(heap, {
                            total = new_total,
                            seq = node_id(next_node),
                            node = next_node,
                            path = new_path,
                        })
                    end
                end
            end
        end
    end

    if min_total ~= math.huge then
        return min_total, min_path
    end
    return math.huge, {}
end

function RouteGraph:get_path_directions(path)
    local directions = {}
    local class_list = {}
    for i = 1, #path do
        class_list[i] = path[i].node_class
    end
    if #path < 2 then
        return directions, class_list
    end
    for i = 1, #path - 1 do
        local _, _, current_pos = self:get_node_column_info(path[i])
        local _, _, next_pos = self:get_node_column_info(path[i + 1])
        if next_pos.value > current_pos.value then
            directions[#directions + 1] = "U"
        elseif next_pos.value < current_pos.value then
            directions[#directions + 1] = "D"
        else
            directions[#directions + 1] = "M"
        end
    end
    return directions, class_list
end

M.RouteGraph = RouteGraph

return M
