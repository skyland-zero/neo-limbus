-- search_road/strategies.lua: mirror map cache, keyboard and mouse road strategies.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local planner = require("shared.mirror.search_road.planner")
local identify = require("shared.mirror.search_road.identify")

local M = {}

local is_enabled = util.is_enabled

local function make_input_error(msg)
    return setmetatable({
        kind = "input_attribute",
        message = msg,
    }, {
        __tostring = function(self) return self.message end,
    })
end

-- Resolve facade methods so tests can override functions on `search_road`.
local function resolve(name, fallback)
    local ok, mod = pcall(util.mod, "shared.mirror.search_road")
    if ok and type(mod) == "table" and type(mod[name]) == "function" then
        return mod[name]
    end
    return fallback
end

local function keyboard_enter_succeeded()
    return Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true })
end
M._keyboard_enter_succeeded = keyboard_enter_succeeded

local function search_road_simple_keyboard()
    if not is_enabled(cfg.mirror_keyboard_navigation) then
        log.warning("简单键盘寻路需要启用键盘寻路模式")
        return false
    end

    Auto.mouse_to_blank()
    Auto.sleep(0.3)

    for attempt = 1, 2 do
        log.debug("简单键盘寻路: 第 " .. tostring(attempt) .. " 次尝试按↑")
        Auto.key_press("up")
        Auto.sleep(1)
        if resolve("_keyboard_enter_succeeded", keyboard_enter_succeeded)() then
            return true
        end
    end

    log.debug("简单键盘寻路失败，需回退到常规寻路")
    return false
end
M.search_road_simple_keyboard = search_road_simple_keyboard

local function coord_dict_set(entries, x, y, value)
    for i = 1, #entries do
        local e = entries[i]
        if e[1] == x and e[2] == y then
            e[3] = value
            return
        end
    end
    entries[#entries + 1] = { x, y, value }
end

local function coord_dict_values(entries)
    local values = {}
    for i = 1, #entries do values[i] = entries[i][3] end
    return values
end

local function coord_dict_sorted_desc(entries)
    return util.sorted(entries, function(e) return e[3] end, true)
end

local function search_road_default_distance()
    local start_time = Auto.wall_s()
    local win = tonumber(cfg.set_win_size) or 1080
    local scale = win / 1440
    local three_roads = {
        { 500 * scale, 50 * scale },
        { 500 * scale, 450 * scale },
        { 500 * scale, -400 * scale },
    }

    Auto.mouse_to_blank()
    while Auto.take_screenshot() == nil do end
    if retry_mod.retry() == false then
        return false
    end

    local node_weight = {}
    local bus_position = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
    if bus_position then
        for i = 1, 2 do
            local road = three_roads[i]
            local node_x = bus_position[1] + road[1]
            local node_y = bus_position[2] + road[2]
            local weight = resolve("get_node_weight", identify.get_node_weight)(node_x, node_y)
            coord_dict_set(node_weight, node_x, node_y, weight)
        end
        local max_weight = node_weight[1][3]
        for i = 2, #node_weight do
            if node_weight[i][3] > max_weight then
                max_weight = node_weight[i][3]
            end
        end
        if max_weight == 3 then
            local road = coord_dict_sorted_desc(node_weight)[1]
            if 0 < road[1] and road[1] < win * 16 / 9 and 0 < road[2] and road[2] < win then
                Auto.mouse_click({ road[1], road[2] })
                Auto.sleep(0.75)
                if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
                    return true
                end
            end
        end
    end

    bus_position = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
    if bus_position then
        while true do
            local restore_time = Auto.get_restore_time()
            if restore_time ~= nil and restore_time > start_time then
                start_time = restore_time
            end
            if retry_mod.check_times(start_time, nil, false) then
                back_init_menu_mod.back_init_menu()
                return false
            end
            if 600 * scale < bus_position[2] and bus_position[2] < 700 * scale then
                break
            end
            local dy = 650 * scale - bus_position[2]
            Auto.mouse_drag({ bus_position[1], bus_position[2] }, { drag_time = 1.5, dx = 0, dy = dy })
            Auto.sleep(1)
            Auto.mouse_to_blank()
            bus_position = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
            if bus_position == nil then
                break
            end
        end
    end

    bus_position = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
    if bus_position then
        local node_list = {}
        for i = 1, 2 do
            local road = three_roads[i]
            node_list[#node_list + 1] = {
                bus_position[1] + road[1],
                bus_position[2] + road[2],
            }
        end
        local old_weight = coord_dict_values(node_weight)
        local all_weight_entries = {}
        for i = 1, math.min(#node_list, #old_weight) do
            coord_dict_set(all_weight_entries, node_list[i][1], node_list[i][2], old_weight[i])
        end
        for i = 3, #three_roads do
            local road = three_roads[i]
            local node_x = bus_position[1] + road[1]
            local node_y = bus_position[2] + road[2]
            local weight = resolve("get_node_weight", identify.get_node_weight)(node_x, node_y)
            coord_dict_set(all_weight_entries, node_x, node_y, weight)
        end
        coord_dict_set(all_weight_entries, bus_position[1], bus_position[2], -6)
        local road_list = coord_dict_sorted_desc(all_weight_entries)
        for _, road in ipairs(road_list) do
            if 0 < road[1] and road[1] < win * 16 / 9 and 0 < road[2] and road[2] < win then
                Auto.mouse_click({ road[1], road[2] })
                Auto.sleep(0.75)
                if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
                    return true
                end
            end
        end
    end
    return false
end
M.search_road_default_distance = search_road_default_distance

local function search_road_farthest_distance()
    local win = tonumber(cfg.set_win_size) or 1080
    local scale = win / 1440
    Auto.mouse_click_blank({ times = 1 })
    if not Auto.mouse_scroll() then
        error(make_input_error("后台输入不支持滚轮操作!"), 0)
    end
    while Auto.take_screenshot() == nil do end
    if retry_mod.retry() == false then
        return false
    end
    local three_roads = {
        { 250 * scale, -200 * scale },
        { 250 * scale, 0 },
        { 250 * scale, 225 * scale },
    }
    local bus_position = Auto.find_element("mirror/mybus_maximum_distance.png")
    if bus_position then
        for _, road in ipairs(three_roads) do
            local x = road[1] + bus_position[1]
            local y = road[2] + bus_position[2]
            if 0 < x and x < win * 16 / 9 and 0 < y and y < win then
                Auto.mouse_click({ x, y })
                Auto.sleep(0.75)
                if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
                    return true
                end
            end
        end
        Auto.mouse_click({ bus_position[1], bus_position[2] })
        if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
            return true
        end
    end
    return false
end
M.search_road_farthest_distance = search_road_farthest_distance

-- MirrorMap -----------------------------------------------------------------

local MirrorMap = {}
MirrorMap.__index = MirrorMap

local DIRECTION_KEYS = { U = "up", D = "down", M = "right" }
local DIRECTION_INDEX = { M = 1, D = 2, U = 3 }

function MirrorMap.new(floor, hard_mode)
    return setmetatable({
        floor = floor == nil and 1 or floor,
        floor_map = {},
        map = {},
        hard_mode = hard_mode == true,
    }, MirrorMap)
end

local function copy_array(src)
    local out = {}
    for i = 1, #src do out[i] = src[i] end
    return out
end

function MirrorMap:peek_next_step()
    if #self.floor_map > 0 then
        return self.floor_map[1]
    end

    local search_fn = resolve("search_road_from_road_map", planner.search_road_from_road_map)
    local floor_map, floor_nodes = search_fn(self.hard_mode)
    self.floor_map = floor_map
    self.floor_nodes = floor_nodes
    if self.floor_map == true and self.floor_nodes == true then
        self.floor_map = {}
        self.floor_nodes = {}
        return true
    end
    if self.floor_map == false then
        self.floor_map = {}
        return false
    end
    if type(self.floor_map) ~= "table" then
        if type(self.floor_map) == "string" then
            local chars = {}
            for i = 1, #self.floor_map do chars[i] = string.sub(self.floor_map, i, i) end
            self.floor_map = chars
        else
            self.floor_map = {}
        end
    end
    if self.floor_nodes == nil then
        self.floor_nodes = {}
    end
    self.map["floor" .. tostring(self.floor)] = {
        copy_array(self.floor_map),
        copy_array(self.floor_nodes),
    }

    if #self.floor_map > 0 then
        return self.floor_map[1]
    end
    return false
end

function MirrorMap:consume_next_step()
    if type(self.floor_map) == "table" and #self.floor_map > 0 then
        return table.remove(self.floor_map, 1)
    end
    return nil
end

function MirrorMap:get_next_step()
    local next_step = self:peek_next_step()
    if type(next_step) == "string" then
        return self:consume_next_step()
    end
    return next_step
end

function MirrorMap:enter_next_node(next_step)
    if is_enabled(cfg.mirror_keyboard_navigation) then
        log.debug("通过键盘按键寻路: " .. tostring(next_step))
        local key = DIRECTION_KEYS[next_step]
        if key ~= nil then
            Auto.key_press(key)
        end
        Auto.sleep(1)
        return resolve("_keyboard_enter_succeeded", keyboard_enter_succeeded)()
    end

    local next_position = self:_get_next_position(next_step)
    if next_position then
        Auto.mouse_click({ next_position[1], next_position[2] })
        Auto.sleep(1.25)
        if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
            log.debug("enter_next_node(" .. tostring(next_step) .. ") 命中节点点击")
            return true, "node"
        end
    end
    if Auto.click_element("mirror/mybus_default_distance.png", { take_screenshot = true }) then
        Auto.sleep(1.25)
        if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
            log.info("enter_next_node(" .. tostring(next_step) .. ") 命中 mybus 原地兜底点击")
            return true, "mybus"
        end
    end
    return false, "miss"
end

function MirrorMap:_get_next_position(direction)
    local win = tonumber(cfg.set_win_size) or 1080
    local scale = win / 1440
    local three_roads = {
        { 500 * scale, 50 * scale },
        { 500 * scale, 450 * scale },
        { 500 * scale, -400 * scale },
    }
    local position = DIRECTION_INDEX[direction]
    for _ = 1, 3 do
        local bus_position = Auto.find_element("mirror/mybus_default_distance.png", { take_screenshot = true })
        if bus_position then
            if position == nil then
                error("unknown direction: " .. tostring(direction), 0)
            end
            local road = three_roads[position]
            return {
                bus_position[1] + road[1],
                bus_position[2] + road[2],
            }
        end
        Auto.sleep(0.35)
    end
    return nil
end

function MirrorMap:refresh_floor(floor, reset)
    if self.floor == floor and not is_enabled(reset) then
        return
    end
    log.debug("镜牢地图楼层缓存更新: " .. tostring(self.floor) .. " -> " .. tostring(floor))
    self.floor = floor
    self.floor_map = {}
end

M.MirrorMap = MirrorMap

return M
