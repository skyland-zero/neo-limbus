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
local pseudo_solo = require("shared.battle.pseudo_solo")
local in_shop_mod = require("shared.mirror.in_shop")
local search_road_mod = require("shared.mirror.search_road")
local strategies = require("shared.battle.strategies")
local trials = require("shared.mirror.trials")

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

local function new_road_stats()
    return {
        calls = 0,
        planned = 0,
        fallback = 0,
        bus_miss = 0,
        left_timeout = 0,
        reclicks = 0,
        wait_s = 0,
    }
end

function Mirror.new(team_setting, team_num)
    local ts = util.deep_copy(team_setting)
    local strat = strategies.resolve(ts)
    local hard_mode = cfg.hard_mirror
    if hard_mode == nil then hard_mode = false end
    local raw_fc = tonumber(ts.floor_count)
    if raw_fc == nil and type(ts.mirror) == "table" then
        raw_fc = tonumber(ts.mirror.floorCount)
    end
    local floor_count = (raw_fc ~= nil and raw_fc >= 10) and 15 or 5
    local parallel_mode = floor_count >= 10
    if parallel_mode and not hard_mode then
        hard_mode = true
        log.info("[parallel] 15层平行叠加模式自动启用困难模式(hard_mode=true)")
    end
    local defense_for_solo_state = nil
    if is_enabled(strat.defense_for_solo) then
        local base = battle_mod.DefenseForSoloState.new(strat.solo_fallback_turns)
        local selected_count = pseudo_solo.count_selected_sinners(ts.sinner_order)
        if is_enabled(strat.dynamic_survivor_detection) and selected_count >= 2 then
            local want_spiderweb = pseudo_solo.has_spiderweb_observe_gift(ts.observe_ego_gift, ts.observe_ego_gift_selected)
            -- Only enable no_revive after observe.lua confirms spiderweb was actually acquired.
            defense_for_solo_state = pseudo_solo.PseudoSoloDefenseState.new(
                base,
                pseudo_solo.BattleRosterObserver.new(selected_count, false)
            )
            log.info(string.format(
                "启用伪单通动态守备: selected=%d require_spiderweb=%s no_revive=false(等待实拿确认) fallback=%d",
                selected_count, tostring(want_spiderweb), tonumber(strat.solo_fallback_turns) or 0
            ))
        else
            defense_for_solo_state = base
            log.info(string.format(
                "伪单通关闭存活人数识别，使用固定守备回合=%d",
                tonumber(strat.solo_fallback_turns) or 0
            ))
        end
    end

    local route_id = ts.route_id
    if (route_id == nil or route_id == "") and type(ts.mirror) == "table" then
        route_id = ts.mirror.routeId
    end
    if (route_id == nil or route_id == "") and strat.defense_for_solo and not hard_mode then
        route_id = "hos_ryoshu_solo_normal_route"
    end

    local require_spiderweb = pseudo_solo.has_spiderweb_observe_gift(
        ts.observe_ego_gift,
        ts.observe_ego_gift_selected
    )

    local trial_strategy = ts.trial_strategy
    if (trial_strategy == nil or trial_strategy == "") and type(ts.mirror) == "table" then
        trial_strategy = ts.mirror.trialStrategy
    end
    local achievement_mode = ts.achievement_mode
    if (achievement_mode == nil or achievement_mode == "") and type(ts.mirror) == "table" then
        achievement_mode = ts.mirror.achievementMode
    end
    local allow_coin_power_trial = ts.allow_coin_power_trial
    if allow_coin_power_trial == nil and type(ts.mirror) == "table" then
        allow_coin_power_trial = ts.mirror.allowCoinPowerTrial
    end

    local inst = setmetatable({
        team_order = team_num,
        sinner_team = ts.sinner_order,
        team_number = ts.team_number,
        shop = in_shop_mod.Shop.new(ts),
        system = K.all_systems[ts.team_system + 1],
        strategy_id = strat.id,
        route_id = route_id,
        floor_count = floor_count,
        parallel_mode = parallel_mode,
        trial_strategy = (trial_strategy ~= nil and trial_strategy ~= "") and tostring(trial_strategy) or "auto",
        achievement_mode = trials.normalize_achievement_mode(achievement_mode),
        allow_coin_power_trial = is_enabled(allow_coin_power_trial),
        use_damage_p = strat.use_damage_p,
        avoid_skill_3 = strat.avoid_skill_3,
        prioritize_skill_3 = strat.prioritize_skill_3,
        defense_all_time = strat.defense_all_time,
        normal_defense_turns = strat.normal_defense_turns,
        focused_defense_turns = strat.focused_defense_turns,
        defeat_limit = strat.defeat_limit,
        opening_bonus = ts.opening_bonus,
        use_starlight = ts.use_starlight,
        starlight_auto_tier = ts.starlight_auto_tier,
        fallback_strategy_id = ts.fallback_strategy_id,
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
        second_system_start_floor = tonumber(ts.second_system_start_floor) or 0,
        second_system_action = ts.second_system_action,
        observe_ego_gift = ts.observe_ego_gift,
        observe_ego_gift_selected = ts.observe_ego_gift_selected,
        starlight_reserve_floor = tonumber(ts.starlight_reserve_floor) or 0,
        require_spiderweb = require_spiderweb,
        spiderweb_confirmed = false,
        observe_done = false,
        starlight_configured = false,
        entered_prepare = false,
        defense_first_round = strat.defense_first_round,
        defense_for_solo = strat.defense_for_solo,
        defense_for_solo_turns = strat.solo_fallback_turns,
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
        battle_count = 0,
        shop_count = 0,
        floor = 0,
        floors_cleared = 0,
        floor_records = {},
        current_floor_pack = "",
        current_floor_shop_s = 0,
        last_stat_push_s = 0,
        theme_pack_timing_start_count = 0,
        current_floor_start_time = nil,
        current_floor_time_complete = false,
        floor_detect_failed = false,
        LOOP_COUNT = 250,
        mirror_map = search_road_mod.MirrorMap.new(1, hard_mode),
        pass_coins = nil,
        bequest_from_the_previous_game = false,
        _phase_s = {},
        _phase_n = {},
        _floor_phase_s = {},
        _floor_phase_n = {},
        _road_stats = new_road_stats(),
        battle_turns_total = 0,
        main_loop_miss_count = 0,
    }, Mirror)
    local applied_ach = trials.apply_achievement_mode(inst)
    if applied_ach ~= "none" then
        log.info(string.format(
            "[achievement] 启用镜牢成就模式=%s trial_strategy=%s reward_cards_select=%s",
            tostring(applied_ach), tostring(inst.trial_strategy), tostring(inst.reward_cards_select)
        ))
    end
    return inst
end

-- Hot-swap team-dependent fields in place (used when a pseudo-solo run lacks
-- starlight for observation and falls back to another rotation team before entry).
function Mirror:apply_team_setting(team_setting, team_num)
    if type(team_setting) ~= "table" then return false end
    local fresh = Mirror.new(team_setting, team_num or self.team_order)
    local fields = {
        "team_order", "sinner_team", "team_number", "shop", "system",
        "strategy_id", "route_id", "floor_count", "parallel_mode", "trial_strategy", "achievement_mode",
        "allow_coin_power_trial", "use_damage_p", "avoid_skill_3", "prioritize_skill_3",
        "defense_all_time", "normal_defense_turns", "focused_defense_turns", "defeat_limit",
        "opening_bonus", "use_starlight", "starlight_auto_tier", "fallback_strategy_id",
        "reward_cards", "reward_cards_select", "opening_items", "opening_items_select",
        "opening_items_system", "re_formation_each_floor", "normal_to_hard_floor",
        "second_system", "second_system_select", "second_system_setting",
        "second_system_start_floor", "second_system_action",
        "observe_ego_gift", "observe_ego_gift_selected", "starlight_reserve_floor",
        "require_spiderweb", "defense_first_round", "defense_for_solo",
        "defense_for_solo_turns", "defense_for_solo_state", "use_custom_theme_pack_weight",
    }
    for _, key in ipairs(fields) do
        self[key] = fresh[key]
    end
    self.spiderweb_confirmed = false
    self.observe_done = false
    self.starlight_configured = false
    self.entered_prepare = true
    self.solo_formation_attempts = 0
    self.first_battle = true
    self.starlight_fallback_used = true
    return true
end

local PHASE_ORDER = { "prep", "pack", "form", "load", "gift", "card", "claim", "r2m" }

local function format_phase_breakdown(phase_s, phase_n, total_other_s)
    local ps = type(phase_s) == "table" and phase_s or {}
    local pn = type(phase_n) == "table" and phase_n or {}
    local parts = {}
    local accounted = 0
    for _, key in ipairs(PHASE_ORDER) do
        local v = tonumber(ps[key]) or 0
        local n = tonumber(pn[key]) or 0
        accounted = accounted + v
        if v > 0 or n > 0 then
            if n > 0 then
                parts[#parts + 1] = string.format("%s=%.1fs(%d)", key, v, n)
            else
                parts[#parts + 1] = string.format("%s=%.1fs", key, v)
            end
        end
    end
    local misc = math.max(0, (tonumber(total_other_s) or 0) - accounted)
    if misc > 0.05 then
        parts[#parts + 1] = string.format("misc=%.1fs", misc)
    end
    return table.concat(parts, " ")
end

function Mirror:_reset_telemetry()
    self._phase_s = {}
    self._phase_n = {}
    self._floor_phase_s = {}
    self._floor_phase_n = {}
    self._road_stats = new_road_stats()
    self.battle_turns_total = 0
    self.main_loop_miss_count = 0
end

function Mirror:_add_phase_time(key, elapsed, count_inc)
    local dt = math.max(0, tonumber(elapsed) or 0)
    local inc = count_inc == nil and 1 or (tonumber(count_inc) or 0)
    if type(self._phase_s) ~= "table" then self._phase_s = {} end
    if type(self._phase_n) ~= "table" then self._phase_n = {} end
    self._phase_s[key] = (tonumber(self._phase_s[key]) or 0) + dt
    if inc > 0 then
        self._phase_n[key] = (tonumber(self._phase_n[key]) or 0) + inc
    end
    if type(self.floor) == "number" and self.floor >= 1 and self.floor <= 15 then
        if type(self._floor_phase_s) ~= "table" then self._floor_phase_s = {} end
        if type(self._floor_phase_n) ~= "table" then self._floor_phase_n = {} end
        self._floor_phase_s[key] = (tonumber(self._floor_phase_s[key]) or 0) + dt
        if inc > 0 then
            self._floor_phase_n[key] = (tonumber(self._floor_phase_n[key]) or 0) + inc
        end
    end
end

function Mirror:_log_run_summary(status, elapsed_s, fail_floor)
    local total = tonumber(elapsed_s) or math.max(0, Auto.wall_s() - (tonumber(self.start_time) or 0))
    local battle_s = tonumber(self.battle_total_time) or 0
    local event_s = tonumber(self.event_total_time) or 0
    local shop_s = tonumber(self.shop_total_time) or 0
    local road_s = tonumber(self.find_road_total_time) or 0
    local other_s = math.max(0, total - battle_s - event_s - shop_s - road_s)
    local b_cnt = tonumber(self.battle_count) or 0
    local b_turns = tonumber(self.battle_turns_total) or 0
    local e_cnt = tonumber(self.event_times) or 0
    local s_cnt = tonumber(self.shop_count) or 0
    local miss = tonumber(self.main_loop_miss_count) or 0
    local detail = format_phase_breakdown(self._phase_s, self._phase_n, other_s)
    log.info(string.format(
        "[summary] status=%s F=%s fail_f=%s coins=%s dur=%.1fs | battle=%.1fs(%d,%dt) road=%.1fs event=%.1fs(%d) shop=%.1fs(%d) other=%.1fs [%s miss=%d]",
        tostring(status or "unknown"),
        tostring(self.floors_cleared or self.floor or 0),
        tostring(fail_floor or 0),
        tostring(self.pass_coins or 0),
        total,
        battle_s, b_cnt, b_turns,
        road_s,
        event_s, e_cnt,
        shop_s, s_cnt,
        other_s,
        detail,
        miss
    ))
    local rs = self._road_stats
    if type(rs) == "table" and (tonumber(rs.calls) or 0) > 0 then
        local calls = tonumber(rs.calls) or 0
        local fb = tonumber(rs.fallback) or 0
        log.info(string.format(
            "[road_stats] calls=%d planned=%d fallback=%d(%.1f%%) bus_miss=%d timeout=%d reclick=%d wait_sum=%.1fs",
            calls,
            tonumber(rs.planned) or 0,
            fb,
            (fb / calls) * 100,
            tonumber(rs.bus_miss) or 0,
            tonumber(rs.left_timeout) or 0,
            tonumber(rs.reclicks) or 0,
            tonumber(rs.wait_s) or 0
        ))
    end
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
    local dur = math.max(0, end_time - self.current_floor_start_time)
    local pack = tostring(self.current_floor_pack or "")
    local msg = floor > 0 and ("第" .. tostring(floor) .. "层") or "楼层未知"
    if pack ~= "" then
        msg = msg .. "(" .. pack .. ")"
    end
    if not self.current_floor_time_complete then
        msg = msg .. "，计时不完整"
    end
    to_log_with_time(msg, dur)
    local fps = self._floor_phase_s
    local fpn = self._floor_phase_n
    if floor > 0 and type(fps) == "table" and next(fps) ~= nil then
        local fb = tonumber(fps.battle) or 0
        local fr = tonumber(fps.road) or 0
        local fe = tonumber(fps.event) or 0
        local fs = tonumber(self.current_floor_shop_s) or 0
        local fother = math.max(0, dur - fb - fr - fe - fs)
        local detail = format_phase_breakdown(fps, fpn, fother)
        local b_n = type(fpn) == "table" and (tonumber(fpn.battle) or 0) or 0
        local b_t = type(fpn) == "table" and (tonumber(fpn.battle_turns) or 0) or 0
        local e_n = type(fpn) == "table" and (tonumber(fpn.event) or 0) or 0
        log.info(string.format(
            "[floor F%d] pack='%s' total=%.1fs | battle=%.1fs(%d,%dt) road=%.1fs event=%.1fs(%d) shop=%.1fs other=%.1fs [%s]",
            floor, pack, dur, fb, b_n, b_t, fr, fe, e_n, fs, fother, detail
        ))
    end
    if type(floor) == "number" and floor >= 1 and floor <= 5 then
        if type(self.floor_records) ~= "table" then self.floor_records = {} end
        local existing = self.floor_records[floor]
        -- 避免领奖兜底的不完整计时覆盖已记录完整的该层耗时（如 #2 F5 写成整局 1996s）。
        if not (existing and existing.complete == true and self.current_floor_time_complete ~= true) then
            self.floor_records[floor] = {
                floor = floor,
                pack = tostring(self.current_floor_pack or ""),
                total_s = dur,
                shop_s = tonumber(self.current_floor_shop_s) or 0,
                complete = self.current_floor_time_complete == true,
            }
        end
        if floor > (tonumber(self.floors_cleared) or 0) then
            self.floors_cleared = floor
        end
    end
end

function Mirror:_build_stat_payload(status, complete, elapsed_s, fail_floor)
    local total = tonumber(elapsed_s) or math.max(0, Auto.wall_s() - (tonumber(self.start_time) or 0))
    local battle_s = tonumber(self.battle_total_time) or 0
    local event_s = tonumber(self.event_total_time) or 0
    local shop_s = tonumber(self.shop_total_time) or 0
    local road_s = tonumber(self.find_road_total_time) or 0
    local other_s = math.max(0, total - battle_s - event_s - shop_s - road_s)
    local floors = {}
    if type(self.floor_records) == "table" then
        for f = 1, 5 do
            local rec = self.floor_records[f]
            if rec ~= nil then floors[#floors + 1] = rec end
        end
    end
    local mode = self.hard_reward_eligible and "hard" or "normal"
    local payload = {
        kind = "mirror",
        mode = mode,
        status = status or "cleared",
        complete = complete == true,
        team = tostring(self.system or ""),
        team_number = tonumber(self.team_order) or tonumber(self.team_number) or 0,
        duration_s = total,
        battle_s = battle_s,
        event_s = event_s,
        shop_s = shop_s,
        road_s = road_s,
        other_s = other_s,
        battle_count = tonumber(self.battle_count) or 0,
        event_count = tonumber(self.event_times) or 0,
        shop_count = tonumber(self.shop_count) or 0,
        pass_coins = tonumber(self.pass_coins) or 0,
        floors_cleared = tonumber(self.floors_cleared) or 0,
        fail_floor = tonumber(fail_floor) or 0,
        screenshot_interval_ms = math.floor((tonumber(cfg.screenshot_interval) or 0.28) * 1000 + 0.5),
        mouse_action_interval_ms = math.floor((tonumber(cfg.mouse_action_interval) or 0.18) * 1000 + 0.5),
    }
    -- Omit empty floors so Lua JSON encoders that serialize {} as an object never break Zig array parsing.
    if #floors > 0 then payload.floors = floors end
    return payload
end

function Mirror:_push_live_stat(phase, force)
    if type(Auto.stat_progress) ~= "function" then return end
    local now = Auto.wall_s()
    if not force and (now - (tonumber(self.last_stat_push_s) or 0)) < 2 then return end
    self.last_stat_push_s = now
    Auto.stat_progress({
        phase = tostring(phase or "other"),
        mode = self.hard_reward_eligible and "hard" or "normal",
        team = tostring(self.system or ""),
        team_number = tonumber(self.team_order) or tonumber(self.team_number) or 0,
        floor = tonumber(self.floor) or 0,
        elapsed_s = math.max(0, now - (tonumber(self.start_time) or now)),
        battle_s = tonumber(self.battle_total_time) or 0,
        event_s = tonumber(self.event_total_time) or 0,
        shop_s = tonumber(self.shop_total_time) or 0,
        road_s = tonumber(self.find_road_total_time) or 0,
        battle_count = tonumber(self.battle_count) or 0,
        event_count = tonumber(self.event_times) or 0,
        shop_count = tonumber(self.shop_count) or 0,
    })
end

function Mirror:ensure_spiderweb_confirmed(stage_label)
    if not self.require_spiderweb or self.spiderweb_confirmed then
        return true
    end
    -- Mid-run resume: the observe/initial-gift flow ran in an earlier task instance
    -- (or the user entered the dungeon manually). Fresh runs must still pass the
    -- observe confirmation in prepare.lua/observe.lua before reaching these stages;
    -- do not abort an already-running dungeon. Keep no_revive=false so the dynamic
    -- surviving-sinner detection (designed for mid-run resumes) tracks revivals.
    if not self.entered_prepare then
        log.warning(string.format(
            "[%s] 中途接手镜牢，未能确认本局观测饰品「赤红纠缠的蜘蛛巢」，沿用动态存活识别继续（未启用整局不复活缓存）",
            tostring(stage_label or "spiderweb_gate")
        ))
        return true
    end
    if type(Auto.save_debug_crop) == "function" then
        local h = tonumber(cfg.set_win_size) or 1080
        local w = math.floor(h * 16 / 9)
        pcall(Auto.save_debug_crop, "spiderweb_missing_" .. tostring(stage_label or "gate"), { 0, 0, w, h })
    end
    local msg = string.format(
        "[%s] 未确认获取必需观测饰品「赤红纠缠的蜘蛛巢」，已中止任务，禁止继续战斗",
        tostring(stage_label or "spiderweb_gate")
    )
    log.error(msg)
    error(cannotOperateGameError(msg), 0)
end

function Mirror:_fight()
    self:ensure_spiderweb_confirmed("fight")
    self.solo_formation_attempts = 0
    local battle_obj = get_battle()
    local _, elapsed = self:_time_call(function()
        return battle_obj:fight({
            avoid_skill_3 = self.avoid_skill_3,
            prioritize_skill_3 = self.prioritize_skill_3,
            use_damage_p = self.use_damage_p,
            defense_all_time = self.defense_all_time,
            defense_first_round = self.defense_first_round,
            pseudo_solo = is_enabled(self.defense_for_solo) or self.strategy_id == "ryoshu_pseudo_solo",
            normal_defense_turns = self.normal_defense_turns,
            focused_defense_turns = self.focused_defense_turns,
            defeat_limit = self.defeat_limit,
            defense_for_solo_state = self.defense_for_solo_state,
        })
    end)
    local turns = 0
    if type(battle_obj.last_battle_stats) == "table" then
        turns = tonumber(battle_obj.last_battle_stats.turns) or 0
    end
    self.battle_turns_total = (tonumber(self.battle_turns_total) or 0) + turns
    self.battle_total_time = self.battle_total_time + elapsed
    self.battle_count = (tonumber(self.battle_count) or 0) + 1
    if type(self.floor) == "number" and self.floor >= 1 and self.floor <= 15 then
        if type(self._floor_phase_s) ~= "table" then self._floor_phase_s = {} end
        if type(self._floor_phase_n) ~= "table" then self._floor_phase_n = {} end
        self._floor_phase_s.battle = (tonumber(self._floor_phase_s.battle) or 0) + elapsed
        self._floor_phase_n.battle = (tonumber(self._floor_phase_n.battle) or 0) + 1
        self._floor_phase_n.battle_turns = (tonumber(self._floor_phase_n.battle_turns) or 0) + turns
    end
    self:_push_live_stat("battle", true)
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

local function ensure_parallel_toggle(want_parallel, already_toggled)
    local infinity_bbox = Auto.get_bbox("mirror/road_to_mir/infinity_mirror_bbox.png")
    if not infinity_bbox then return already_toggled, false end
    infinity_bbox = {
        infinity_bbox[3] - 70,
        infinity_bbox[2],
        infinity_bbox[3] + 100,
        infinity_bbox[4],
    }
    if not want_parallel then
        if not Auto.find_text_element({ "off", "ff", "of" }, infinity_bbox) then
            Auto.click_element("mirror/road_to_mir/infinity_mirror_enter_assets.png", { take_screenshot = true })
            return true, true
        end
        return already_toggled, false
    end
    local is_off = Auto.find_text_element({ "off", "ff", "of", "关", "關" }, infinity_bbox)
    local is_on = Auto.find_text_element({ "on", "开", "開", "极限", "極限", "extreme" }, infinity_bbox)
    if (is_off or not is_on) and not already_toggled then
        local clicked = Auto.click_element("mirror/road_to_mir/infinity_mirror_enter_assets.png", { take_screenshot = true })
        if clicked then
            Auto.sleep(0.25)
            Auto.take_screenshot()
            log.info("[parallel] 检测到平行叠加开关未开启，已点击切换 (want=15F)")
            -- @debug-begin
            if type(Auto.debug_capture) == "function" then
                Auto.debug_capture("misc", "parallel_toggle", nil, { want = 15, was_off = is_off ~= nil and is_off ~= false }, 0)
            end
            -- @debug-end
            return true, true
        end
    end
    return already_toggled, false
end

function Mirror:road_to_mir()
    local loop_count = 30
    local parallel_toggled = false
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
        local want_parallel = is_enabled(self.parallel_mode) or (tonumber(self.floor_count) or 5) >= 10
        parallel_toggled = ensure_parallel_toggle(want_parallel, parallel_toggled)
        if Auto.click_element("mirror/road_to_mir/enter_assets.png") then
            util.poll_until(Auto, function()
                return not Auto.find_element("mirror/road_to_mir/enter_assets.png")
            end, 0.6, 0.15)
            return nil
        end
        if Auto.click_element("home/mirror_dungeons_assets.png") then
            return nil
        end
        if Auto.find_element("home/inferno_bus_assets.png")
            and not Auto.find_element("home/mirror_dungeons_assets.png")
        then
            if not util.poll_until(Auto, function()
                return Auto.find_element("home/mirror_dungeons_assets.png")
            end, 1.0, 0.15) then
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
        if Auto.find_element("home/drive_assets.png", { model = "normal" })
            or Auto.find_element("home/window_assets.png", { model = "normal" })
        then
            if back_init_menu_mod.dismiss_event_popup() then
                return nil
            end
        end
        if Auto.click_element("home/drive_assets.png", { model = "normal" }) then
            util.poll_until(Auto, function()
                return not Auto.find_element("home/drive_assets.png", { model = "normal" })
            end, 0.6, 0.15)
            return nil
        end
        if Auto.find_element("mirror/road_to_mir/select_team_stars_assets.png")
            or Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png")
            or Auto.find_element("mirror/road_to_mir/activate_gift_search_on_assets.png")
            or Auto.find_element("mirror/road_to_mir/activate_gift_search_off_assets.png")
            or Auto.find_element("mirror/road_to_mir/observe_ego_gift/bleed.png", { my_crop = self.observe_bbox })
            or Auto.find_element("mirror/road_to_mir/observe_ego_gift/burn.png", { my_crop = self.observe_bbox })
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
M._ensure_parallel_toggle = ensure_parallel_toggle

return M
