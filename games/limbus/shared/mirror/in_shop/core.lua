-- in_shop/core.lua: Shop class core, RestartGame sentinel and shared helpers.

local util = require("shared.runtime.limbus_util")
local K = require("shared.mirror.mirror_const")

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

    return setmetatable({
        system = system,
        sinner_team = team_setting.sinner_order,
        shop_sell_list = shop_sell_list,
        fuse_switch = not (shop_strategy == 0 or shop_strategy == false),
        fuse_aggressive_switch = (shop_strategy == 2),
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
        second_system_action = team_setting.second_system_action,
        skill_replacement = team_setting.skill_replacement,
        skill_replacement_select = team_setting.skill_replacement_select,
        skill_replacement_mode = team_setting.skill_replacement_mode,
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

return M
