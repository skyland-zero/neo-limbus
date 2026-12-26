-- search_road/planner.lua: camera alignment and road-map route planning.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local base = require("shared.mirror.search_road.base")
local graph = require("shared.mirror.search_road.graph")
local identify = require("shared.mirror.search_road.identify")

local M = {}

local Row = base.Row
local RouteGraph = graph.RouteGraph
local ROW_DIRECTIONS = { [1] = "U", [0] = "M", [-1] = "D" }

-- Resolve facade methods so tests can override functions on `search_road`.
local function resolve(name, fallback)
    local ok, mod = pcall(util.mod, "shared.mirror.search_road")
    if ok and type(mod) == "table" and type(mod[name]) == "function" then
        return mod[name]
    end
    return fallback
end

local function back_init_menu()
    return back_init_menu_mod.back_init_menu()
end

local function format_str_list(list)
    local parts = {}
    for i = 1, #list do
        local v = list[i]
        if type(v) == "string" then
            parts[i] = "'" .. v .. "'"
        else
            parts[i] = tostring(v)
        end
    end
    return "[" .. table.concat(parts, ", ") .. "]"
end

local function search_road_from_road_map(hard_mode)
    hard_mode = hard_mode == true
    local start_time = Auto.wall_s()
    local win = tonumber(cfg.set_win_size) or 1080
    local scale = win / 1440
    local bus = nil

    local function find_bus_with_retry(attempts)
        local tries = attempts or 3
        for i = 1, tries do
            local p = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
            if p then return p end
            p = Auto.find_element("mirror/mybus_default_distance.png", { model = "normal", threshold = 0.70 })
            if p then return p end
            if i < tries then Auto.sleep(0.30) end
        end
        return nil
    end

    if Auto.click_element("mirror/mybus_default_distance.png", { take_screenshot = true }) then
        Auto.sleep(0.75)
        if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
            return true, true
        end
    end

    local bus_position = find_bus_with_retry(3)
    if bus_position then
        local last_bus = bus_position
        local change_times = 5
        while true do
            local restore_time = Auto.get_restore_time()
            if restore_time ~= nil and restore_time > start_time then
                start_time = restore_time
            end
            if retry_mod.check_times(start_time, nil, false) then
                back_init_menu()
                return false, {}
            end
            if 675 * scale < bus_position[2] and bus_position[2] < 700 * scale
                and 150 * scale > bus_position[1]
            then
                bus = bus_position
                break
            end
            local dx = 80 * scale - bus_position[1]
            local dy = 690 * scale - bus_position[2]
            Auto.mouse_drag({ bus_position[1], bus_position[2] }, { drag_time = 1.5, dx = dx, dy = dy })
            Auto.sleep(0.5)
            Auto.mouse_to_blank()
            local next_bus = find_bus_with_retry(2)
            if next_bus == nil then
                bus = last_bus
                break
            end
            bus_position = next_bus
            last_bus = next_bus
            change_times = change_times - 1
            if change_times <= 0 then
                bus = bus_position
                break
            end
        end
    end

    local bus_pos = Auto.find_element("mirror/mybus_default_distance.png") or find_bus_with_retry(2) or bus
    if bus == nil then
        bus = bus_pos
    end
    if bus == nil then
        error("bus position not found on road map", 0)
    end
    local all_nodes = resolve("identify_nodes", identify.identify_nodes)(bus[1])
    if all_nodes == nil or #all_nodes == 0 then
        log.warning("未识别到地图节点，无法规划路线")
        return {}, {}
    end
    local y_area = resolve("divide_the_area_by_y", identify.divide_the_area_by_y)(all_nodes)
    local reset_position = nil
    local bus_row = Row.MID
    if #y_area == 2 then
        if bus_pos == nil then
            error("bus position not found for row alignment", 0)
        end
        if bus_pos[2] > y_area[1][1][2][2] + 50 * scale then
            reset_position = "Bottom"
            bus_row = Row.BOTTOM
        else
            reset_position = "Top"
            bus_row = Row.TOP
        end
    elseif #y_area == 1 then
        local nodes_column = resolve("divide_the_area_by_x", identify.divide_the_area_by_x)(all_nodes)
        local connections = resolve("identify_road", identify.identify_road)(bus, { nodes_column[1] }, bus_row)
        if connections == nil or #connections == 0 then
            return {}, {}
        end
        local row_delta = connections[1][3].value - connections[1][2].value
        local direction = ROW_DIRECTIONS[row_delta]
        if direction == nil then
            error("invalid row delta: " .. tostring(row_delta), 0)
        end
        return { direction }, { "unknown" }
    end

    if reset_position ~= nil then
        local set_y = reset_position == "Bottom" and (1100 * scale) or (250 * scale)
        local reset_bus = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
        if reset_bus then
            bus_position = reset_bus
            while true do
                local restore_time = Auto.get_restore_time()
                if restore_time ~= nil and restore_time > start_time then
                    start_time = restore_time
                end
                if retry_mod.check_times(start_time, nil, false) then
                    back_init_menu()
                    return false, {}
                end
                if set_y - 50 * scale < bus_position[2] and bus_position[2] < set_y + 50 * scale
                    and 500 * scale < bus_position[1] and bus_position[1] < 600 * scale
                then
                    bus = bus_position
                    break
                end
                local dx = 550 * scale - bus_position[1]
                local dy = set_y - bus_position[2]
                Auto.mouse_drag({ bus_position[1], bus_position[2] }, { drag_time = 1.5, dx = dx, dy = dy })
                Auto.sleep(0.5)
                Auto.mouse_to_blank()
                bus_position = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
                if bus_position == nil then
                    break
                end
            end
        end
        all_nodes = resolve("identify_nodes", identify.identify_nodes)(bus[1])
        if all_nodes == nil or #all_nodes == 0 then
            log.warning("调整地图位置后未识别到节点")
            return {}, {}
        end
    end

    local nodes_column = resolve("divide_the_area_by_x", identify.divide_the_area_by_x)(all_nodes)
    local connections = resolve("identify_road", identify.identify_road)(bus, nodes_column, bus_row)

    local route_graph = RouteGraph.new(nodes_column, bus_row, bus, hard_mode)
    route_graph:init_road(connections)

    local min_weight, path = route_graph:find_min_weight_route()
    if path ~= nil and #path > 0 then
        local directions, road_class_list = route_graph:get_path_directions(path)
        log.info("寻路规划: 最小权重=" .. tostring(min_weight) .. " 方向=" .. format_str_list(directions) .. " 路径=" .. format_str_list(road_class_list))
        return directions, road_class_list
    end

    log.warning("未能检测到有效路径")
    return {}, {}
end

M.search_road_from_road_map = search_road_from_road_map

return M
