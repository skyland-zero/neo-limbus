-- mirror/core.lua: Mirror class core (constructor, timing helpers, fight, hard mode, road_to_mir).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local K = require("shared.mirror.mirror_const")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local battle_mod = require("shared.battle.battle")
local in_shop_mod = require("shared.mirror.in_shop")
local search_road_mod = require("shared.mirror.search_road")

local M = {}

local is_enabled = util.is_enabled
M.is_enabled = is_enabled

-- Structured error constructors ---------------------------------------------

local function make_error_class(name, kind)
    local cls = { __name = name, kind = kind }
    cls.__index = cls
    cls.__tostring = function(self)
        return self.errorInfo or ""
    end
    function cls.new(msg)
        return setmetatable({
            kind = kind,
            errorInfo = msg,
            message = name .. ": " .. tostring(msg),
        }, cls)
    end
    setmetatable(cls, {
        __call = function(_, msg)
            return cls.new(msg)
        end,
    })
    return cls
end

local InputAttributeError = make_error_class("InputAttributeError", "input_attribute")
local backMainWinError = make_error_class("backMainWinError", "back_main_win")
local cannotOperateGameError = make_error_class("cannotOperateGameError", "cannot_operate_game")
local unableToFindTeamError = make_error_class("unableToFindTeamError", "unable_to_find_team")

M.InputAttributeError = InputAttributeError
M.backMainWinError = backMainWinError
M.cannotOperateGameError = cannotOperateGameError
M.unableToFindTeamError = unableToFindTeamError
M.make_error_class = make_error_class

local function raise_error(cls, msg)
    error(cls.new(msg), 0)
end
M.raise_error = raise_error

local function call_retry()
    return retry_mod.retry()
end

local function call_back_init_menu()
    return back_init_menu_mod.back_init_menu()
end

local function get_battle()
    return battle_mod.battle
end

local function to_log_with_time(msg, elapsed_time)
    log.info(tostring(msg) .. " 总耗时:" .. util.format_hms(elapsed_time))
end
M.to_log_with_time = to_log_with_time

-- Mirror class --------------------------------------------------------------

local Mirror = {}
Mirror.__index = Mirror
M.Mirror = Mirror

function Mirror.new(team_setting, team_num)
    local ts = util.deep_copy(team_setting)
    local hard_mode = cfg.hard_mirror
    if hard_mode == nil then hard_mode = false end
    local defense_for_solo_state = nil
    if is_enabled(ts.defense_for_solo) then
        local DefenseForSoloState = battle_mod.DefenseForSoloState
        defense_for_solo_state = DefenseForSoloState.new(ts.defense_for_solo_turns)
    end

    return setmetatable({
        team_order = team_num,
        sinner_team = ts.sinner_order,
        team_number = ts.team_number,
        shop = in_shop_mod.Shop.new(ts),
        system = K.all_systems[ts.team_system + 1],
        avoid_skill_3 = ts.avoid_skill_3,
        prioritize_skill_3 = ts.prioritize_skill_3,
        opening_bonus = ts.opening_bonus,
        use_starlight = ts.use_starlight,
        reward_cards = ts.reward_cards,
        reward_cards_select = ts.reward_cards_select,
        opening_items = ts.opening_items,
        opening_items_select = ts.opening_items_select,
        opening_items_system = ts.opening_items_system,
        re_formation_each_floor = ts.re_formation_each_floor,
        normal_to_hard_floor = ts.normal_to_hard_floor,
        second_system = ts.second_system,
        second_system_select = ts.second_system_select,
        second_system_setting = ts.second_system_setting,
        observe_ego_gift = ts.observe_ego_gift,
        observe_ego_gift_selected = ts.observe_ego_gift_selected,
        defense_first_round = ts.defense_first_round,
        defense_for_solo = ts.defense_for_solo,
        defense_for_solo_turns = ts.defense_for_solo_turns,
        defense_for_solo_state = defense_for_solo_state,
        solo_formation_attempts = 0,
        start_time = Auto.wall_s(),
        first_battle = true,
        hard_mode = hard_mode,
        hard_reward_eligible = hard_mode,
        use_custom_theme_pack_weight = ts.use_custom_theme_pack_weight,
        find_road_total_time = 0,
        battle_total_time = 0,
        shop_total_time = 0,
        event_total_time = 0,
        event_times = 0,
        floor = 0,
        theme_pack_timing_start_count = 0,
        current_floor_start_time = nil,
        current_floor_time_complete = false,
        floor_detect_failed = false,
        LOOP_COUNT = 250,
        mirror_map = search_road_mod.MirrorMap.new(1, hard_mode),
        pass_coins = nil,
        bequest_from_the_previous_game = false,
    }, Mirror)
end

function Mirror:_time_call(fn, ...)
    local start = Auto.wall_s()
    local result = fn(...)
    return result, Auto.wall_s() - start
end

function Mirror:_log_floor_time(end_time, floor)
    if self.current_floor_start_time == nil then
        return
    end
    local msg = floor > 0 and ("第" .. tostring(floor) .. "层") or "楼层未知"
    if not self.current_floor_time_complete then
        msg = msg .. "，计时不完整"
    end
    to_log_with_time(msg, end_time - self.current_floor_start_time)
end

function Mirror:_fight()
    self.solo_formation_attempts = 0
    local _, elapsed = self:_time_call(function()
        return get_battle():fight({
            avoid_skill_3 = self.avoid_skill_3,
            prioritize_skill_3 = self.prioritize_skill_3,
            defense_first_round = self.defense_first_round,
            defense_for_solo_state = self.defense_for_solo_state,
        })
    end)
    self.battle_total_time = self.battle_total_time + elapsed
end

function Mirror:_enter_hard_mode_if_needed()
    if self.normal_to_hard_floor > 0 and self.floor >= self.normal_to_hard_floor then
        self.hard_mode = true
        self.mirror_map.hard_mode = true
        if self.floor == 1 then
            self.hard_reward_eligible = true
        end
    end
end

function Mirror:road_to_mir()
    local loop_count = 30
    Auto.set_model("clam")
    self.first_battle = true

    local BREAK = {}
    local function step()
        if Auto.take_screenshot() == nil then return nil end
        Auto.mouse_to_blank()
        if call_retry() == false then return false end
        if Auto.find_element("home/first_prompt_assets.png", { model = "clam", threshold = 0.9 }) then
            local back_button = Auto.find_element("home/back_assets.png", { model = "normal" })
                or Auto.find_element("home/back2_assets.png", { model = "normal" })
            if back_button then
                Auto.mouse_click({ back_button[1], back_button[2] })
            end
            return nil
        end
        if Auto.find_element("mirror/claim_reward/clear_assets.png") then
            self.bequest_from_the_previous_game = true
            return true
        end
        if Auto.find_element("mirror/shop/shop_coins_assets.png")
            or Auto.find_element("mirror/road_in_mir/legend_assets.png")
            or Auto.find_element("event/skip_assets.png")
            or Auto.find_element("mirror/road_in_mir/select_encounter_reward_card_assets.png")
            or Auto.click_element("mirror/road_to_mir/resume_assets.png")
            or Auto.click_element("mirror/road_to_mir/enter_mirror_assets.png", { threshold = 0.78 })
        then
            return BREAK
        end
        local infinity_bbox = Auto.get_bbox("mirror/road_to_mir/infinity_mirror_bbox.png")
        infinity_bbox = {
            infinity_bbox[3] - 70,
            infinity_bbox[2],
            infinity_bbox[3] + 100,
            infinity_bbox[4],
        }
        if not Auto.find_text_element({ "off", "ff", "of" }, infinity_bbox) then
            Auto.click_element("mirror/road_to_mir/infinity_mirror_enter_assets.png", { take_screenshot = true })
        end
        if Auto.click_element("mirror/road_to_mir/enter_assets.png") then
            Auto.sleep(0.5)
            return nil
        end
        if Auto.click_element("home/mirror_dungeons_assets.png") then
            return nil
        end
        if Auto.find_element("home/inferno_bus_assets.png")
            and not Auto.find_element("home/mirror_dungeons_assets.png")
        then
            Auto.sleep(1)
            if not Auto.find_element("home/mirror_dungeons_assets.png") then
                Auto.click_element("home/window_assets.png")
                return nil
            end
        end
        if Auto.find_element("base/renew_confirm_assets.png", { model = "clam" })
            and Auto.find_element("home/drive_assets.png", { model = "normal" })
        then
            Auto.click_element("base/renew_confirm_assets.png")
            call_back_init_menu()
            return nil
        end
        if Auto.click_element("home/drive_assets.png", { model = "normal" }) then
            Auto.sleep(0.5)
            return nil
        end
        if Auto.find_element("mirror/road_to_mir/select_team_stars_assets.png")
            or Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png")
            or Auto.find_element("mirror/theme_pack/feature_theme_pack_assets.png")
        then
            return BREAK
        end
        loop_count = loop_count - 1
        if loop_count < 20 then Auto.set_model("normal") end
        if loop_count < 10 then Auto.set_model("aggressive") end
        if loop_count < 0 then
            log.error("无法进入镜牢,尝试回到初始界面")
            call_back_init_menu()
            return BREAK
        end
        return nil
    end

    while true do
        local action = step()
        if action == false or action == true then return action end
        if action == BREAK then break end
    end
end

return M
