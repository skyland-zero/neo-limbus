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
    local bus_drags = 0

    -- 非路线图帧（如刚进入战斗/事件转场中）直接放弃规划，避免误拖动或误判 bus 缺失。
    if not Auto.find_element("mirror/road_in_mir/legend_assets.png", { take_screenshot = true }) then
        log.info("当前不在路线图界面，跳过路线规划")
        return {}, {}
    end

    local function find_bus_with_retry(attempts)
        local tries = attempts or 3
        for i = 1, tries do
            local p = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
            if p then
                log.debug(string.format("[plan:dbg] find_bus hit=clam try=%d/%d pos=(%.0f,%.0f)", i, tries, p[1], p[2]))
                return p
            end
            p = Auto.find_element("mirror/mybus_default_distance.png", {
                model = "normal",
                threshold = 0.74,
                take_screenshot = true,
            })
            if p then
                log.debug(string.format("[plan:dbg] find_bus hit=normal:0.74 try=%d/%d pos=(%.0f,%.0f)", i, tries, p[1], p[2]))
                return p
            end
            log.debug(string.format("[plan:dbg] find_bus miss try=%d/%d", i, tries))
            if i < tries then Auto.sleep(0.35) end
        end
        return nil
    end

    -- 节点面板/「进入」已显示（例如相机聚焦选中节点后的缩放地图）时直接进入，避免 bus 模板失配。
    if Auto.find_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
        for _ = 1, 3 do
            if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
                Auto.sleep(0.45)
                if not Auto.find_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
                    return true, true
                end
            else
                break
            end
        end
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
            log.debug(string.format("[plan:dbg] drag_align #%d bus=(%.0f,%.0f) dx=%.0f dy=%.0f", bus_drags + 1, bus_position[1], bus_position[2], dx, dy))
            Auto.mouse_drag({ bus_position[1], bus_position[2] }, { drag_time = 0.55, dx = dx, dy = dy })
            bus_drags = bus_drags + 1
            Auto.sleep(0.25)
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

    local bus_pos = find_bus_with_retry(2) or bus
    if bus == nil then
        bus = bus_pos
    end
    if bus_pos == nil then
        bus_pos = bus
    end
    if bus == nil then
        log.warning(string.format("未找到地图bus位置，无法规划路线 (drags=%d dt=%.2fs)", bus_drags, Auto.wall_s() - start_time))
        return {}, {}
    end
    -- @debug-begin
    local _dbg_id_t0 = Auto.wall_s()
    -- @debug-end
    local all_nodes = resolve("identify_nodes", identify.identify_nodes)(bus[1])
    -- @debug-begin
    log.debug(string.format(
        "[plan:dbg] identify_nodes count=%d dt=%.2fs",
        all_nodes and #all_nodes or 0, Auto.wall_s() - _dbg_id_t0
    ))
    -- @debug-end
    if all_nodes == nil or #all_nodes == 0 then
        log.warning(string.format("未识别到地图节点，无法规划路线 (drags=%d dt=%.2fs)", bus_drags, Auto.wall_s() - start_time))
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
                log.debug(string.format("[plan:dbg] drag_row=%s bus=(%.0f,%.0f) dx=%.0f dy=%.0f", tostring(reset_position), bus_position[1], bus_position[2], dx, dy))
                Auto.mouse_drag({ bus_position[1], bus_position[2] }, { drag_time = 0.55, dx = dx, dy = dy })
                bus_drags = bus_drags + 1
                Auto.sleep(0.25)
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
    -- @debug-begin
    local _dbg_rd_t0 = Auto.wall_s()
    -- @debug-end
    local connections = resolve("identify_road", identify.identify_road)(bus, nodes_column, bus_row)
    -- @debug-begin
    local _dbg_cols = {}
    for ci = 1, #nodes_column do
        _dbg_cols[ci] = tostring(#nodes_column[ci])
    end
    log.debug(string.format(
        "[plan:dbg] y_areas=%d bus_row=%s reset=%s col_sizes=[%s] conns=%d road_dt=%.2fs",
        #y_area, tostring(bus_row and bus_row.value or bus_row), tostring(reset_position),
        table.concat(_dbg_cols, ","), #(connections or {}), Auto.wall_s() - _dbg_rd_t0
    ))
    -- @debug-end

    local route_graph = RouteGraph.new(nodes_column, bus_row, bus, hard_mode)
    route_graph:init_road(connections)

    local min_weight, path = route_graph:find_min_weight_route()
    if path ~= nil and #path > 0 then
        local directions, road_class_list = route_graph:get_path_directions(path)
        log.info(string.format(
            "寻路规划: 最小权重=%s 方向=%s 路径=%s [nodes=%d cols=%d conns=%d drags=%d dt=%.2fs]",
            tostring(min_weight), format_str_list(directions), format_str_list(road_class_list),
            #all_nodes, #nodes_column, #(connections or {}), bus_drags, Auto.wall_s() - start_time
        ))
        return directions, road_class_list
    end

    log.warning(string.format(
        "未能检测到有效路径 [nodes=%d cols=%d conns=%d drags=%d dt=%.2fs]",
        #all_nodes, #nodes_column, #(connections or {}), bus_drags, Auto.wall_s() - start_time
    ))
    return {}, {}
end

M.search_road_from_road_map = search_road_from_road_map

return M
