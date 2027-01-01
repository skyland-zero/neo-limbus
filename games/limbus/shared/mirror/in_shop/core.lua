-- in_shop/core.lua: Shop class core, RestartGame sentinel and shared helpers.

local util = require("shared.runtime.limbus_util")
local K = require("shared.mirror.mirror_const")
local routes_data = require("shared.mirror.routes_data")

local M = {}

local RestartGame = setmetatable({ kind = "restart_game" }, {
    __tostring = function() return "RestartGame" end,
})
M.RestartGame = RestartGame

local is_enabled = util.is_enabled
M.is_enabled = is_enabled

local function list_index_of(list, value)
    for i = 1, #list do
        if util.deep_eq(list[i], value) then
            return i
        end
    end
    return nil
end

local function in_list(list, value)
    return list_index_of(list, value) ~= nil
end

M.list_index_of = list_index_of
M.in_list = in_list

local Shop = {}
Shop.__index = Shop
Shop.RestartGame = RestartGame
M.Shop = Shop

function Shop.new(team_setting)
    local team_system = team_setting.team_system or 0
    local system = K.all_systems[team_system + 1]
    local shop_sell_list = {}
    for _, sys_name in ipairs(K.all_systems) do
        if sys_name ~= system and is_enabled(team_setting["system_" .. sys_name]) then
            shop_sell_list[#shop_sell_list + 1] = sys_name
        end
    end
    local shop_strategy = team_setting.shop_strategy
    local second_select = team_setting.second_system_select or 0

    local route_id = team_setting.route_id
    if (route_id == nil or route_id == "") and type(team_setting.mirror) == "table" then
        route_id = team_setting.mirror.routeId
    end

    return setmetatable({
        system = system,
        route_id = route_id,
        current_floor = 1,
        sinner_team = team_setting.sinner_order,
        shop_sell_list = shop_sell_list,
        fuse_switch = not (shop_strategy == 0 or shop_strategy == false),
        fuse_aggressive_switch = (shop_strategy == 2),
        allow_starlight_fuse = is_enabled(team_setting.shop_allow_starlight_fuse),
        do_not_heal = team_setting.do_not_heal,
        do_not_buy = team_setting.do_not_buy,
        do_not_fuse = team_setting.do_not_fuse,
        do_not_sell = team_setting.do_not_sell,
        do_not_enhance = team_setting.do_not_enhance,
        aggressive_save_systems = team_setting.aggressive_save_systems,
        only_aggressive_fuse = team_setting.only_aggressive_fuse,
        do_not_system_fuse = team_setting.do_not_system_fuse,
        only_system_fuse = team_setting.only_system_fuse,
        after_level_IV = team_setting.after_level_IV,
        after_level_IV_select = team_setting.after_level_IV_select,
        shopping_strategy = team_setting.shopping_strategy,
        shopping_strategy_select = team_setting.shopping_strategy_select,
        second_system = team_setting.second_system,
        second_system_select = K.all_systems[second_select + 1],
        second_system_setting = team_setting.second_system_setting,
        second_system_start_floor = tonumber(team_setting.second_system_start_floor) or 0,
        second_system_action = team_setting.second_system_action or { 0, 0, 0, 0 },
        skill_replacement = team_setting.skill_replacement,
        skill_replacement_select = team_setting.skill_replacement_select,
        skill_replacement_mode = team_setting.skill_replacement_mode,
        skill_replacement_plan = team_setting.skill_replacement_plan,
        skill_deck = { s1 = 3, s2 = 2, s3 = 1 },
        max_keyword_refresh = team_setting.max_keyword_refresh,
        max_normal_refresh = team_setting.max_normal_refresh,
        ignore_shop = team_setting.ignore_shop,
        aggressive_also_enhance = team_setting.aggressive_also_enhance,
        fuse_IV = false,
        fuse_second_IV = false,
        fuse_system_gift_1 = false,
        fuse_system_gift_2 = false,
        the_first_line_position = nil,
        replacement = 0,
        enhance_gifts_list = {},
        first_gift_enhance = false,
    }, Shop)
end

function Shop:get_protected_gift_names(floor)
    local list = routes_data.get_protected_gifts(self.route_id, floor or self.current_floor)
    local zh, en = {}, {}
    for _, g in ipairs(list) do
        if type(g.nameZh) == "string" and g.nameZh ~= "" then zh[#zh + 1] = g.nameZh end
        if type(g.nameEn) == "string" and g.nameEn ~= "" then en[#en + 1] = g.nameEn end
    end
    return { zh = zh, en = en, raw = list }
end

function Shop:get_protected_gift_ids(floor)
    return routes_data.get_protected_gift_ids(self.route_id, floor or self.current_floor)
end

function Shop:get_priority_gift_ids(floor)
    return routes_data.get_priority_gift_ids(self.route_id, floor or self.current_floor)
end

function Shop:get_active_fusion_recipes(floor)
    return routes_data.get_active_fusion_recipes(self.route_id, floor or self.current_floor)
end

function Shop:get_active_target_gifts(floor)
    return routes_data.get_target_gifts(self.route_id, floor or self.current_floor)
end

return M
