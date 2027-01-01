-- shared/mirror/team_config.lua: pure team/rotation option hydration for mirror_dungeon.

local strategies = require("shared.battle.strategies")
local util = require("shared.runtime.limbus_util")

local M = {}

local function to_bool(v)
    return v == true or v == "true" or v == "True" or v == "1" or v == 1
end

local function parse_int_list(raw, expected_len, min_val, max_val)
    local out = {}
    if type(raw) == "table" then
        for _, v in ipairs(raw) do
            local n = math.floor(tonumber(v) or 0)
            if min_val ~= nil and n < min_val then n = min_val end
            if max_val ~= nil and n > max_val then n = max_val end
            out[#out + 1] = n
        end
    elseif type(raw) == "string" and raw ~= "" then
        for num in string.gmatch(raw, "%d+") do
            local n = math.floor(tonumber(num) or 0)
            if min_val ~= nil and n < min_val then n = min_val end
            if max_val ~= nil and n > max_val then n = max_val end
            out[#out + 1] = n
        end
    else
        return nil
    end
    if expected_len and #out > 0 then
        while #out < expected_len do out[#out + 1] = 0 end
        while #out > expected_len do out[#out] = nil end
    end
    return #out > 0 and out or nil
end

local function resolve_active_team(cfg_tbl, opts)
    if type(cfg_tbl.teams) ~= "table" then return nil, 1 end
    local team_num = nil
    if opts.team_number ~= nil then
        local tn = tonumber(opts.team_number)
        if tn and tn >= 1 then team_num = math.floor(tn) end
    end
    if team_num == nil and type(cfg_tbl.teams_active_queue) == "table" and #cfg_tbl.teams_active_queue > 0 then
        local first = tonumber(cfg_tbl.teams_active_queue[1])
        if first and first >= 1 then team_num = math.floor(first) end
    end
    if team_num == nil then team_num = 1 end
    local target = cfg_tbl.teams[tostring(team_num)] or cfg_tbl.teams["1"]
    return target, team_num
end

local function apply_team_opts(t, opts, fallback_num)
    if opts.team_number ~= nil then
        local tn = tonumber(opts.team_number)
        if tn and tn >= 1 then t.team_number = math.floor(tn) end
    elseif t.team_number == nil then
        t.team_number = fallback_num
    end
    if opts.team_system ~= nil then
        local ts = tonumber(opts.team_system)
        if ts and ts >= 0 then t.team_system = math.floor(ts) end
    end
    if type(opts.strategy_id) == "string" and opts.strategy_id ~= "" then
        strategies.apply_to_team_setting(t, opts.strategy_id, opts)
    end
    -- Hydrate flat fields from nested TeamRecord.mirror when present (UI / teams.json shape).
    if type(t.mirror) == "table" then
        local m = t.mirror
        if t.route_id == nil and type(m.routeId) == "string" then t.route_id = m.routeId end
        if t.second_system == nil and m.secondSystemEnabled ~= nil then t.second_system = to_bool(m.secondSystemEnabled) end
        if t.second_system_start_floor == nil and m.secondSystemStartFloor ~= nil then
            t.second_system_start_floor = math.floor(tonumber(m.secondSystemStartFloor) or 0)
        end
        if t.shop_allow_starlight_fuse == nil and m.shopAllowStarlightFuse ~= nil then
            t.shop_allow_starlight_fuse = to_bool(m.shopAllowStarlightFuse)
        end
        if t.skill_replacement_plan == nil and m.skillReplacementPlan ~= nil then
            t.skill_replacement_plan = m.skillReplacementPlan
        end
        if t.starlight_auto_tier == nil and m.starlightAutoTier ~= nil then
            t.starlight_auto_tier = to_bool(m.starlightAutoTier)
        end
        if t.floor_count == nil and m.floorCount ~= nil then
            local fc = tonumber(m.floorCount)
            if fc ~= nil then t.floor_count = fc >= 10 and 15 or 5 end
        end
        if type(m.discardSystems) == "table" then
            for k, v in pairs(m.discardSystems) do
                if type(k) == "string" and to_bool(v) then
                    t["system_" .. k] = true
                elseif type(k) == "number" and type(v) == "string" and v ~= "" then
                    t["system_" .. v] = true
                end
            end
        end
    end
    for _, tbk in ipairs({
        "avoid_skill_3", "prioritize_skill_3", "use_damage_p",
        "defense_first_round", "defense_all_time", "defense_for_solo",
        "dynamic_survivor_detection",
        "use_custom_theme_pack_weight", "only_system_fuse", "only_aggressive_fuse",
        "do_not_system_fuse", "aggressive_also_enhance", "aggressive_save_systems",
        "do_not_buy", "do_not_fuse", "do_not_sell", "do_not_enhance", "do_not_heal",
        "use_starlight", "starlight_auto_tier", "opening_items", "skill_replacement",
        "observe_ego_gift", "use_team_code", "re_formation_each_floor",
        "second_system", "reward_cards", "after_level_IV", "shopping_strategy",
        "shop_allow_starlight_fuse", "allow_coin_power_trial",
    }) do
        if opts[tbk] ~= nil then
            t[tbk] = to_bool(opts[tbk])
        end
    end
    for _, tik in ipairs({
        "defense_for_solo_turns", "normal_defense_turns", "focused_defense_turns",
        "defeat_limit", "shop_strategy", "max_keyword_refresh", "max_normal_refresh",
        "opening_items_select", "opening_items_system",
        "skill_replacement_select", "skill_replacement_mode",
        "second_system_select", "second_system_setting", "second_system_start_floor",
        "after_level_IV_select", "shopping_strategy_select", "reward_cards_select",
        "normal_to_hard_floor", "floor_count",
    }) do
        if opts[tik] ~= nil then
            local n = tonumber(opts[tik])
            if n ~= nil then t[tik] = math.floor(n) end
        end
    end
    if t.floor_count ~= nil then
        t.floor_count = (tonumber(t.floor_count) or 5) >= 10 and 15 or 5
    end
    for _, tsk in ipairs({ "route_id", "skill_replacement_plan", "fallback_strategy_id", "trial_strategy", "achievement_mode" }) do
        if type(opts[tsk]) == "string" and opts[tsk] ~= "" then
            t[tsk] = opts[tsk]
        end
    end
    local parsed_second_action = parse_int_list(opts.second_system_action, 4, 0, 1)
    if parsed_second_action then t.second_system_action = parsed_second_action end
    if type(opts.discard_systems) == "table" then
        for k, v in pairs(opts.discard_systems) do
            if type(k) == "string" then
                t["system_" .. k] = to_bool(v)
            elseif type(k) == "number" and type(v) == "string" and v ~= "" then
                t["system_" .. v] = true
            end
        end
    end
    if type(opts.team_code) == "string" then
        t.team_code = opts.team_code
    end
    if type(t.team_code) == "string" and t.team_code ~= "" and opts.use_team_code == nil then
        t.use_team_code = true
    end
    local parsed_order = parse_int_list(opts.sinner_order, 12, 0, 12)
    if parsed_order then
        t.sinner_order = parsed_order
    elseif type(t.sinner_order) == "table" then
        local has_any = false
        for _, v in ipairs(t.sinner_order) do
            if tonumber(v) and tonumber(v) > 0 then has_any = true; break end
        end
        if not has_any then
            -- Default to the first 6 deployed sinners so team_formation never leaves 0/12.
            t.sinner_order = { 1, 2, 3, 4, 5, 6, 0, 0, 0, 0, 0, 0 }
        end
    end
    local parsed_ignore = parse_int_list(opts.ignore_shop, 5, 0, 1)
    if parsed_ignore then t.ignore_shop = parsed_ignore end
    local parsed_bonus = parse_int_list(opts.opening_bonus, 10, 0, 3)
    if parsed_bonus then t.opening_bonus = parsed_bonus end
    if type(opts.observe_ego_gift_selected) == "table" then
        local out = {}
        for _, g in ipairs(opts.observe_ego_gift_selected) do
            if type(g) == "string" and g ~= "" then out[#out + 1] = g end
        end
        t.observe_ego_gift_selected = out
    end
end

local function log_team_cfg(auto_tbl, t, slot)
    if type(t) ~= "table" or type(auto_tbl) ~= "table" or type(auto_tbl.log) ~= "function" then return end
    local order_s = type(t.sinner_order) == "table" and table.concat(t.sinner_order, ",") or ""
    local shop_s = type(t.ignore_shop) == "table" and table.concat(t.ignore_shop, ",") or ""
    local bonus_s = type(t.opening_bonus) == "table" and table.concat(t.opening_bonus, ",") or ""
    local obs_s = type(t.observe_ego_gift_selected) == "table" and table.concat(t.observe_ego_gift_selected, ",") or ""
    local slot_prefix = slot ~= nil and ("slot=#" .. tostring(slot) .. " ") or ""
    auto_tbl.log("info", string.format(
        "[mirror_cfg] %steam=#%s sys=%s strat=%s route=%s fc=%s solo=%s(%s) defeat=%s dmg_p=%s shop_strat=%s skill_rep=%s/%s/%s code=%s order=[%s] ignore_shop=[%s] bonus=[%s] obs=%s[%s]",
        slot_prefix, tostring(t.team_number), tostring(t.team_system), tostring(t.strategy_id), tostring(t.route_id or ""),
        tostring(t.floor_count or 5),
        tostring(t.defense_for_solo), tostring(t.defense_for_solo_turns), tostring(t.defeat_limit),
        tostring(t.use_damage_p), tostring(t.shop_strategy),
        tostring(t.skill_replacement), tostring(t.skill_replacement_select), tostring(t.skill_replacement_mode),
        tostring(t.use_team_code and #(t.team_code or "") > 0),
        order_s, shop_s, bonus_s, tostring(t.observe_ego_gift), obs_s
    ))
end

function M.apply_mirror_opts(cfg_tbl, auto_tbl, opts)
    if type(opts) ~= "table" then opts = {} end
    if opts.set_mirror_count ~= nil then
        rawset(cfg_tbl, "set_mirror_count", math.max(1, math.floor(tonumber(opts.set_mirror_count) or 1)))
    end
    if opts.screenshot_interval_ms ~= nil then
        local ms = tonumber(opts.screenshot_interval_ms)
        if ms and ms >= 50 then rawset(cfg_tbl, "screenshot_interval", ms / 1000.0) end
    end
    if opts.mouse_action_interval_ms ~= nil then
        local ms = tonumber(opts.mouse_action_interval_ms)
        if ms and ms >= 0 then rawset(cfg_tbl, "mouse_action_interval", ms / 1000.0) end
    end
    if type(auto_tbl) == "table" and type(auto_tbl.sync_settings) == "function" then
        auto_tbl.sync_settings()
    end
    for _, bk in ipairs({
        "hard_mirror", "infinite_dungeons", "no_weekly_bonuses", "floor_3_exit",
        "save_rewards", "hard_mirror_single_bonuses", "select_event_pack",
        "skip_event_pack", "re_claim_rewards", "not_skip_whitegossypium",
        "fight_to_last_man", "skip_enkephalin", "auto_hard_mirror",
    }) do
        if opts[bk] ~= nil then
            rawset(cfg_tbl, bk, to_bool(opts[bk]))
        end
    end

    -- Multi-team rotation mode: opts.rotation_teams = { { team_number=1, strategy_id=..., ... }, ... }.
    -- Each entry gets a unique queue slot key in cfg.teams while preserving its in-game team_number
    -- so two strategies sharing use_team_code=true can both safely load into game slot #1.
    if type(opts.rotation_teams) == "table" and #opts.rotation_teams > 0 then
        local base_team = (type(cfg_tbl.teams) == "table" and (cfg_tbl.teams["1"] or select(2, next(cfg_tbl.teams)))) or {}
        local next_teams = {}
        local queue = {}
        local used_slots = {}
        local want_hard = to_bool(cfg_tbl.hard_mirror)
        for i, entry in ipairs(opts.rotation_teams) do
            if type(entry) == "table" then
                local diff = tostring(entry.difficulty_limit or "")
                local eligible = not ((want_hard and diff == "normal") or ((not want_hard) and diff == "hard"))
                if eligible then
                    local slot = tonumber(entry.queue_slot)
                    if slot and slot >= 1 then
                        slot = math.floor(slot)
                    else
                        slot = i
                    end
                    while used_slots[slot] do
                        slot = slot + 1
                    end
                    used_slots[slot] = true
                    local t = util.deep_copy(base_team)
                    t.fixed_team_use = false
                    t.team_number = 1
                    apply_team_opts(t, entry, 1)
                    next_teams[tostring(slot)] = t
                    queue[#queue + 1] = slot
                end
            end
        end
        if #queue > 0 then
            local needs_observe_reserve = false
            for _, slot in ipairs(queue) do
                local t = next_teams[tostring(slot)]
                if to_bool(t.use_starlight) and to_bool(t.observe_ego_gift) then
                    needs_observe_reserve = true
                    break
                end
            end
            if needs_observe_reserve then
                for _, slot in ipairs(queue) do
                    next_teams[tostring(slot)].starlight_reserve_floor = 70
                end
            end
            rawset(cfg_tbl, "teams", next_teams)
            rawset(cfg_tbl, "teams_active_queue", queue)
            if type(cfg_tbl.normalize_and_sync_team_state) == "function" then
                cfg_tbl.normalize_and_sync_team_state()
            end
            if type(auto_tbl) == "table" and type(auto_tbl.log) == "function" then
                auto_tbl.log("info", string.format(
                    "[mirror_rotation] count=%d queue=[%s]",
                    #queue, table.concat(queue, ",")
                ))
            end
            for _, slot in ipairs(queue) do
                log_team_cfg(auto_tbl, next_teams[tostring(slot)], slot)
            end
            return true
        end
    end

    -- Ensure teams_active_queue points to a valid configured team (defaults to #1 if empty).
    local req_num = tonumber(opts.team_number)
    local req_tn = (req_num and req_num >= 1) and math.floor(req_num) or nil
    if req_tn ~= nil then
        if type(cfg_tbl.teams) ~= "table" then
            cfg_tbl.teams = {}
        end
        local key = tostring(req_tn)
        if type(cfg_tbl.teams[key]) ~= "table" then
            local base = cfg_tbl.teams["1"] or select(2, next(cfg_tbl.teams)) or {}
            cfg_tbl.teams[key] = util.deep_copy(base)
        end
    end
    if req_tn ~= nil or type(cfg_tbl.teams_active_queue) ~= "table" or #cfg_tbl.teams_active_queue == 0 then
        local tn = req_tn or 1
        local sel, ord = {}, {}
        for i = 1, tn do
            sel[i] = (i == tn)
            ord[i] = (i == tn) and 1 or 0
        end
        rawset(cfg_tbl, "teams_active_queue", { tn })
        rawset(cfg_tbl, "teams_be_select", sel)
        rawset(cfg_tbl, "teams_order", ord)
        rawset(cfg_tbl, "teams_be_select_num", 1)
    end
    local t, active_num = resolve_active_team(cfg_tbl, opts)
    if type(t) == "table" then
        apply_team_opts(t, opts, active_num)
    end
    if type(cfg_tbl.normalize_and_sync_team_state) == "function" then
        cfg_tbl.normalize_and_sync_team_state()
    end
    log_team_cfg(auto_tbl, t)
    return false
end

M.apply_team_opts = apply_team_opts
util.register("shared.mirror.team_config", M)
return M
