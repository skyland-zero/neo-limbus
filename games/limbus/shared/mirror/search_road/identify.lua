-- search_road/identify.lua: mirror map node/road detection, area grouping and node weights.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local base = require("shared.mirror.search_road.base")

local M = {}

local ROAD_COLUMN_GAP = base.ROAD_COLUMN_GAP
local ROAD_ROW_GAP = base.ROAD_ROW_GAP
local position_from_y = base._position_from_y
M.ROAD_COLUMN_GAP = ROAD_COLUMN_GAP
M.ROAD_ROW_GAP = ROAD_ROW_GAP

local function get_node_weight(x, y)
    local win = tonumber(cfg.set_win_size) or 1080
    local scale = win / 1440
    local road_node_bbox = {
        x - 125 * scale,
        y - 125 * scale,
        x + 125 * scale,
        y + 125 * scale,
    }
    if Auto.find_feature_element("mirror/road_in_mir/shop.png", road_node_bbox, 50) then
        return 3
    elseif Auto.find_feature_element("mirror/road_in_mir/event.png", road_node_bbox) then
        return 3
    elseif Auto.find_feature_element("mirror/road_in_mir/battle.png", road_node_bbox) then
        return 2
    elseif Auto.find_feature_element("mirror/road_in_mir/risky_encounter.png", road_node_bbox) then
        return 1
    elseif Auto.find_feature_element("mirror/road_in_mir/focused_encounter.png", road_node_bbox) then
        return 0
    end
    return -5
end
M.get_node_weight = get_node_weight

-- Native Zig YOLO detector handle marker (games/limbus/core/yolo_nodes.zig).
local ort_session_handle = {
    native = true,
    model = "assets/model/best.onnx",
    provider = "neo-limbus-yolo_nodes",
}

local function get_ort_session()
    return ort_session_handle
end
M._get_ort_session = get_ort_session

local function identify_nodes(bus_x)
    local nodes = Auto.identify_nodes(bus_x)
    if nodes == nil or #nodes == 0 then
        return nil
    end
    return nodes
end
M.identify_nodes = identify_nodes

local ROAD_TEMPLATES = { [1] = "up", [0] = "mid", [-1] = "down" }

local function identify_road(bus_position, nodes_column, bus_row)
    if type(nodes_column) ~= "table" or #nodes_column == 0 then
        return {}
    end
    if Auto.take_screenshot() == nil then
        return {}
    end

    local win = tonumber(cfg.set_win_size) or 1080
    local scale = win / 1440
    local source_columns = { { { "bus", bus_position } } }
    local column_count = #nodes_column
    for i = 1, column_count - 1 do
        source_columns[#source_columns + 1] = nodes_column[i]
    end
    local connections = {}

    local col_gap = ROAD_COLUMN_GAP * scale
    local row_gap = ROAD_ROW_GAP * scale
    for column_number = 1, math.min(#source_columns, column_count) do
        local source_nodes = source_columns[column_number]
        local target_nodes = nodes_column[column_number]
        for _, source in ipairs(source_nodes) do
            local source_position = column_number == 1
                and bus_row
                or position_from_y(source[2][2], bus_position, bus_row)
            for _, target in ipairs(target_nodes) do
                local x_gap = target[2][1] - source[2][1]
                if math.abs(x_gap - col_gap) <= col_gap / 4 then
                    local target_position = position_from_y(target[2][2], bus_position, bus_row)
                    if source_position ~= nil and target_position ~= nil then
                        local template = ROAD_TEMPLATES[target_position.value - source_position.value]
                        if template ~= nil then
                            local midpoint_x = (source[2][1] + target[2][1]) / 2
                            local midpoint_y = (source[2][2] + target[2][2]) / 2
                            local crop = {
                                midpoint_x - col_gap / 2,
                                midpoint_y - row_gap / 2,
                                midpoint_x + col_gap / 2,
                                midpoint_y + row_gap / 2,
                            }
                            if Auto.find_element("mirror/road_in_mir/" .. template .. ".png", {
                                my_crop = crop,
                                model = "aggressive",
                            }) then
                                connections[#connections + 1] = { column_number, source_position, target_position }
                            end
                        end
                    end
                end
            end
        end
    end

    return connections
end
M.identify_road = identify_road

local function format_groups(groups)
    local column_parts = {}
    for _, group in ipairs(groups) do
        local node_parts = {}
        for _, item in ipairs(group) do
            node_parts[#node_parts + 1] = string.format(
                "['%s', (%s, %s)]",
                tostring(item[1]),
                tostring(item[2][1]),
                tostring(item[2][2])
            )
        end
        column_parts[#column_parts + 1] = "[" .. table.concat(node_parts, ", ") .. "]"
    end
    return "[" .. table.concat(column_parts, ", ") .. "]"
end

local function group_by_axis(data, axis_index, base_gap)
    local sorted_items = util.sorted(data, function(item) return item[2][axis_index] end)
    local win = tonumber(cfg.set_win_size) or 1080
    local tolerance = base_gap * win / 1440 / 4
    local groups = {}
    for _, item in ipairs(sorted_items) do
        local current = item[2][axis_index]
        local last_group = groups[#groups]
        if last_group == nil or current - last_group[#last_group][2][axis_index] > tolerance then
            groups[#groups + 1] = { item }
        else
            last_group[#last_group + 1] = item
        end
    end
    return groups
end

local function divide_the_area_by_y(data)
    return group_by_axis(data, 2, ROAD_ROW_GAP)
end
M.divide_the_area_by_y = divide_the_area_by_y

local function divide_the_area_by_x(data)
    local groups = group_by_axis(data, 1, ROAD_COLUMN_GAP)
    for _, group in ipairs(groups) do
        util.sort_inplace(group, function(item) return item[2][2] end)
    end
    log.debug("识别到的节点/线段分组后：" .. format_groups(groups))
    return groups
end
M.divide_the_area_by_x = divide_the_area_by_x

return M
