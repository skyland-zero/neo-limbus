-- Smoke tests for the native Lua task modules (run with `zig build lua-check -- --entry dev/lua/tests/run.lua`).
-- Returns `{ run = function() -> failed_count }`.

local util = require("shared.runtime.limbus_util")
local time = require("shared.runtime.limbus_time")
local cfg_mod = require("shared.runtime.limbus_cfg")
local auto_mod = require("shared.runtime.limbus_auto")

local failed = 0
local passed = 0

local function check(cond, msg)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        host.call("log", "FAIL: " .. tostring(msg))
    end
end

local function check_eq(a, b, msg)
    check(util.deep_eq(a, b), (msg or "eq") .. " got=" .. tostring(a) .. " want=" .. tostring(b))
end

-- Mock RPC layer: install a fake global Auto._rpc so limbus_auto calls can be recorded.
local rpc_calls = {}
local rpc_responder = function(op, args)
    return { ok = true }
end

local function install_mock_rpc()
    local g = rawget(_G, "Auto")
    if type(g) ~= "table" then
        g = {}
        rawset(_G, "Auto", g)
    end
    g.now_s = function() return 1000.0 end
    g.now_ms = function() return 1000000 end
    g.wall_s = function() return 1767225600 end
    g.sleep = function() end
    g._rpc = function(op, args)
        local a = args
        if type(a) == "string" then
            local ok, d = pcall(auto_mod.json.decode, a)
            if ok and d ~= nil then a = d end
        end
        rpc_calls[#rpc_calls + 1] = { op = op, args = a }
        return 0, auto_mod.json.encode(rpc_responder(op, a))
    end
end

install_mock_rpc()

-- Reload modules that captured the mock RPC at load time is not needed for util/time tests.

local function test_spiderweb_gate(check, prep, obs_mod, set_responder)
    local m_core = require("shared.mirror.core")
    local mirror_req = m_core.Mirror.new({
        team_number = 1,
        team_system = 4,
        strategy_id = "ryoshu_pseudo_solo",
        sinner_order = { 6, 0, 0, 1, 0, 3, 5, 0, 4, 7, 2, 0 },
        observe_ego_gift = true,
        observe_ego_gift_selected = { "spiderweb_entangled_in_red" },
        opening_bonus = { 1, 0, 1, 0, 0, 0, 0, 0, 0, 0 },
    }, 1)
    check(mirror_req.require_spiderweb == true and mirror_req.spiderweb_confirmed == false, "Mirror.new requires spiderweb unconfirmed")
    check(mirror_req.defense_for_solo_state.observer.no_revive == false, "Mirror.new keeps no_revive false until confirmed")
    mirror_req.entered_prepare = true -- fresh run: initial gift/observe flow was entered
    local ok_gate, err_gate = pcall(function() mirror_req:ensure_spiderweb_confirmed("team_page") end)
    check(not ok_gate and tostring(err_gate):find("赤红纠缠的蜘蛛巢", 1, true) ~= nil, "ensure_spiderweb_confirmed blocks unconfirmed battle")

    local confirm_clicked = false
    local toggle_off_clicks = 0
    local init_step = 0
    set_responder(function(op, a)
        if op == "screenshot" then
            init_step = init_step + 1
            return { ok = true, w = 1920, h = 1080 }
        end
        if op == "click_element" then
            if a.target == "mirror/road_to_mir/activate_gift_search_off_assets.png" then
                toggle_off_clicks = toggle_off_clicks + 1
                return { clicked = true }
            end
            if a.target == "mirror/road_to_mir/select_init_ego_gifts_confirm_assets.png" then
                confirm_clicked = true
                return { clicked = true }
            end
            return { clicked = false }
        end
        if op == "find_element" then
            if a.target == "mirror/road_to_mir/activate_gift_search_on_assets.png" then return { found = false } end
            if a.target == "mirror/theme_pack/feature_theme_pack_assets.png" and init_step >= 3 then
                return { found = true, x = 960, y = 100 }
            end
            return { found = false }
        end
        return { ok = true }
    end)
    mirror_req.observe_bbox = { 0, 0, 1920, 1080 }
    local ok_init_skip, err_init_skip = pcall(function() prep.select_init_ego_gift(mirror_req) end)
    check(not confirm_clicked and toggle_off_clicks >= 1, "select_init_ego_gift refuses to confirm while observe OFF")
    check(not ok_init_skip and tostring(err_init_skip):find("赤红纠缠的蜘蛛巢", 1, true) ~= nil, "select_init_ego_gift aborts if theme pack reached without observe")

    local star_calls = 0
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" then
            if a.target == "mirror/road_to_mir/dreaming_star/coins_assets.png" then
                return { found = true, x = 1700, y = 74 }
            end
            return { found = false }
        end
        if op == "ocr_canvas" then
            star_calls = star_calls + 1
            return { ok = true, txts = { "41" } }
        end
        return { ok = true }
    end)
    local ok_star, err_star = pcall(function() prep.enter_mir_with_star(mirror_req) end)
    check(not ok_star and star_calls >= 1 and tostring(err_star):find("星光不足", 1, true) ~= nil, "enter_mir_with_star aborts when starlight < 70")

    -- owned=116, avail=65 (cost conversion preview) must NOT false-abort before clicking enter
    local entered_clicked = false
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" then
            if a.target == "mirror/road_to_mir/dreaming_star/coins_assets.png" then return { found = true, x = 1700, y = 74 } end
            if a.target == "mirror/road_to_mir/dreaming_star/dreaming_star_enter_assets.png" then return { found = true, x = 1700, y = 980 } end
            if a.target == "mirror/road_to_mir/bleed_gift_assets.png" and entered_clicked then return { found = true, x = 300, y = 300 } end
            return { found = false }
        end
        if op == "click_element" then
            if a.target == "mirror/road_to_mir/dreaming_star/dreaming_star_enter_assets.png" then
                entered_clicked = true
                return { clicked = true }
            end
            return { clicked = false }
        end
        if op == "ocr_canvas" then
            if a.crop and a.crop[1] < 1300 then return { ok = true, txts = { "116" } } end
            return { ok = true, txts = { "65" } }
        end
        return { ok = true }
    end)
    local ok_star_hi, err_star_hi = pcall(function() prep.enter_mir_with_star(mirror_req) end)
    check(ok_star_hi and entered_clicked, "enter_mir_with_star allows owned=116 even when avail preview=65: " .. tostring(err_star_hi))

    -- starlight_auto_tier=true at owned=57 must abort pseudo-solo instead of running an unsafe 7-man fallback
    local m_auto = m_core.Mirror.new({
        team_number = 1,
        team_system = 4,
        strategy_id = "ryoshu_pseudo_solo",
        sinner_order = { 6, 0, 0, 1, 0, 3, 5, 0, 4, 7, 2, 0 },
        observe_ego_gift = true,
        observe_ego_gift_selected = { "spiderweb_entangled_in_red" },
        opening_bonus = { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 },
        use_starlight = true,
        starlight_auto_tier = true,
        ignore_shop = { 1, 1, 1, 1, 1 },
        shop_strategy = 0,
        do_not_buy = true,
        do_not_fuse = true,
        do_not_enhance = true,
        max_normal_refresh = 0,
        shop_allow_starlight_fuse = false,
    }, 1)
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" then
            if a.target == "mirror/road_to_mir/dreaming_star/coins_assets.png" then return { found = true, x = 1700, y = 74 } end
            if a.target == "mirror/road_to_mir/dreaming_star/dreaming_star_enter_assets.png" then return { found = true, x = 1700, y = 980 } end
            return { found = false }
        end
        if op == "click_element" then return { clicked = false } end
        if op == "ocr_canvas" then
            if a.crop and a.crop[1] < 1300 then return { ok = true, txts = { "57" } } end
            return { ok = true, txts = { "65" } }
        end
        return { ok = true }
    end)
    local ok_auto_low, err_auto_low = pcall(function() prep.enter_mir_with_star(m_auto) end)
    check(not ok_auto_low and tostring(err_auto_low):find("星光不足", 1, true) ~= nil, "auto_tier at owned=57 aborts pseudo-solo instead of downgrading: " .. tostring(err_auto_low))
    check(m_auto.observe_ego_gift == true and m_auto.require_spiderweb == true, "auto_tier abort keeps observe and spiderweb gate")
    check(m_auto.defense_for_solo == true and m_auto.defense_for_solo_state ~= nil, "auto_tier abort keeps defense state")
    check(m_auto.use_starlight == true and m_auto.opening_bonus[3] == 1, "auto_tier abort keeps configured bonuses")

    -- non-observing team in rotation must reserve 70 starlight for the pseudo-solo team
    local t_hold, b_hold, o_hold = prep.resolve_starlight_tier(85, false, { 1, 1, 0, 0, 0, 0, 0, 0, 0, 0 }, 70)
    check(t_hold == "reserve_hold" and b_hold[1] == 0 and b_hold[2] == 0 and o_hold == false, "reserve_hold skips opening bonus at 85 with 70 reserve")
    local t_keep, b_keep = prep.resolve_starlight_tier(100, false, { 1, 1, 0, 0, 0, 0, 0, 0, 0, 0 }, 70)
    check(t_keep == "sustainable" and b_keep[1] == 1 and b_keep[2] == 1, "reserve 70 still permits 20-cost bonus at 100")
    local t_boost, b_boost = prep.resolve_starlight_tier(130, false, { 1, 1, 0, 0, 0, 0, 0, 0, 0, 0 }, 70)
    check(t_boost == "boosted" and b_boost[8] == 1, "reserve 70 permits boosted at 130 (60 cost leaves 70)")

    local reject_clicked = false
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "get_bbox" then return { found = true, bbox = { 1933, 1093, 2520, 1253 } } end
        if op == "find_element" then
            if type(a.target) == "string" and a.target:find("burn.png", 1, true) then return { found = true, x = 200, y = 300 } end
            if type(a.target) == "string" and a.target:find("bleed.png", 1, true) then return { found = true, x = 350, y = 300 } end
            if type(a.target) == "string" and a.target:find("Level_III.png", 1, true) then return { found = true, x = 400, y = 400 } end
            return { found = false }
        end
        if op == "ocr_canvas" then return { ok = true, txts = { "选择 0/1" } } end
        if op == "find_language_text" then
            if a.zh == "拒绝" then
                reject_clicked = true
                return { found = true, x = 1200, y = 880, text = "拒绝", lang = "zh" }
            end
            return { found = false }
        end
        return { ok = true }
    end)
    local ok_obs_zero, err_obs_zero = pcall(function() obs_mod.select_observe_ego_gift(mirror_req) end)
    check(not ok_obs_zero and tostring(err_obs_zero):find("未能选中", 1, true) ~= nil and not mirror_req.spiderweb_confirmed and not reject_clicked, "observe aborts on 0/1 without confirming or rejecting: " .. tostring(err_obs_zero))
    check(mirror_req.defense_for_solo_state.observer.no_revive == false, "no_revive stays false after failed observe")

    local obs_confirmed_stage = false
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "get_bbox" then return { found = true, bbox = { 1933, 1093, 2520, 1253 } } end
        if op == "click_element" then
            if a.target == "mirror/shop/leave_shop_confirm_assets.png" then
                obs_confirmed_stage = true
                return { clicked = true }
            end
            return { clicked = false }
        end
        if op == "find_element" then
            if type(a.target) == "string" and (a.target:find("burn.png", 1, true) or a.target:find("bleed.png", 1, true)) then
                if obs_confirmed_stage then return { found = false } end
                if a.target:find("burn.png", 1, true) then return { found = true, x = 200, y = 300 } end
                return { found = true, x = 350, y = 300 }
            end
            if type(a.target) == "string" and a.target:find("Level_III.png", 1, true) then
                return { found = true, x = 400, y = 400 }
            end
            return { found = false }
        end
        if op == "ocr_canvas" then return { ok = true, txts = { "选择 1/1" } } end
        if op == "find_language_text" then
            if a.zh == "选择" then return { found = true, x = 1670, y = 880, text = "选择", lang = "zh" } end
            return { found = false }
        end
        return { ok = true }
    end)
    local ok_obs_win, obs_ret = pcall(function() return obs_mod.select_observe_ego_gift(mirror_req) end)
    check(ok_obs_win and obs_ret == true, "observe succeeds when 1/1 and confirmed ok=" .. tostring(ok_obs_win) .. " ret=" .. tostring(obs_ret))
    check(mirror_req.spiderweb_confirmed == true and mirror_req.defense_for_solo_state.observer.no_revive == true, "observe enables no_revive only after confirmation")
    check(mirror_req:ensure_spiderweb_confirmed("fight") == true, "ensure_spiderweb_confirmed passes after confirmation")
    check(mirror_req.observe_done == true, "observe marks observe_done=true after confirmation")
    local obs_reenter_calls = 0
    set_responder(function(op)
        if op == "find_element" then obs_reenter_calls = obs_reenter_calls + 1; return { found = false } end
        return { ok = true }
    end)
    check(obs_mod.select_observe_ego_gift(mirror_req) == true and obs_reenter_calls == 0, "select_observe_ego_gift skips duplicate re-entry once confirmed")
    set_responder(function() return { ok = true } end)
end

local function test_starlight_fallback(check, prep, set_responder)
    local m_core = require("shared.mirror.core")
    local cfg = cfg_mod.cfg
    local saved = {
        teams = rawget(cfg, "teams"),
        queue = rawget(cfg, "teams_active_queue"),
        sel = rawget(cfg, "teams_be_select"),
        ord = rawget(cfg, "teams_order"),
        num = rawget(cfg, "teams_be_select_num"),
        by_order = rawget(cfg, "select_team_by_order"),
    }
    local team1 = {
        team_number = 1,
        team_system = 4,
        strategy_id = "ryoshu_pseudo_solo",
        defense_for_solo = true,
        sinner_order = { 6, 0, 0, 1, 0, 3, 5, 0, 4, 7, 2, 0 },
        observe_ego_gift = true,
        observe_ego_gift_selected = { "spiderweb_entangled_in_red" },
        opening_bonus = { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 },
        use_starlight = true,
        starlight_auto_tier = true,
        starlight_reserve_floor = 70,
        shop_strategy = 0,
        ignore_shop = { 1, 1, 1, 1, 1 },
        do_not_buy = true,
        do_not_fuse = true,
        do_not_enhance = true,
        do_not_sell = true,
        do_not_heal = true,
        use_team_code = true,
        team_code = "CODE_1",
        route_id = "hos_ryoshu_solo_normal_route",
        reward_cards = true,
        reward_cards_select = 3,
    }
    local team4 = {
        team_number = 1,
        team_system = 6,
        strategy_id = "standard_winrate",
        defense_for_solo = false,
        sinner_order = { 4, 0, 1, 2, 0, 3, 0, 6, 5, 0, 0, 0 },
        observe_ego_gift = false,
        observe_ego_gift_selected = {},
        opening_bonus = { 1, 1, 0, 0, 0, 0, 0, 0, 0, 0 },
        use_starlight = true,
        starlight_auto_tier = true,
        starlight_reserve_floor = 70,
        shop_strategy = 1,
        ignore_shop = { 0, 0, 0, 0, 0 },
        do_not_buy = false,
        do_not_fuse = false,
        do_not_enhance = false,
        do_not_sell = true,
        do_not_heal = false,
        use_team_code = true,
        team_code = "CODE_4",
        route_id = "haute_couture_charge_tremor_route",
        second_system = true,
        second_system_select = 2,
        second_system_setting = 1,
        second_system_start_floor = 2,
        second_system_action = { 0, 1, 1, 0 },
        reward_cards = true,
        reward_cards_select = 3,
        skill_replacement = true,
        skill_replacement_select = 2,
        skill_replacement_mode = 3,
    }
    rawset(cfg, "teams", { ["1"] = team1, ["4"] = team4 })
    rawset(cfg, "teams_active_queue", { 1, 4 })
    rawset(cfg, "select_team_by_order", true)
    local ok, err = pcall(function()
        local screen = "star"
        local loaded_code = nil
        local back_clicks = 0
        local enter_clicked = false
        set_responder(function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "find_element" then
                local t = type(a.target) == "string" and a.target or ""
                if t:find("coins_assets.png", 1, true) then
                    if screen == "star" then return { found = true, x = 1700, y = 74 } end
                    return { found = false }
                end
                if t:find("select_team_confirm_assets.png", 1, true) then
                    if screen == "team" then return { found = true, x = 900, y = 900 } end
                    return { found = false }
                end
                if t:find("resume_assets.png", 1, true) then
                    if screen == "progress_dialog" then return { found = true, x = 960, y = 597 } end
                    return { found = false }
                end
                if t:find("teams/team_code_assets.png", 1, true) or t:find("teams/identify_assets.png", 1, true) then
                    if screen == "team" then return { found = true, x = 800, y = 500 } end
                    return { found = false }
                end
                if t:find("teams/team_code_cancel_button_assets.png", 1, true) then
                    if screen == "team" then return { found = true, x = 600, y = 500 } end
                    return { found = false }
                end
                if t:find("dreaming_star_enter_assets.png", 1, true) then
                    return { found = true, x = 1700, y = 980 }
                end
                if t:find("mirror/road_to_mir/enter_assets.png", 1, true) then
                    if screen == "lobby" then return { found = true, x = 1640, y = 742 } end
                    return { found = false }
                end
                if t:find("bleed_gift_assets.png", 1, true) and enter_clicked then
                    return { found = true, x = 300, y = 300 }
                end
                return { found = false }
            end
            if op == "click_element" then
                local t = type(a.target) == "string" and a.target or ""
                if t:find("home/back_assets.png", 1, true) or t:find("home/back2_assets.png", 1, true) then
                    if screen == "star" then
                        screen = "team"
                        back_clicks = back_clicks + 1
                        return { clicked = true }
                    end
                    return { clicked = false }
                end
                if t:find("teams/team_code_assets.png", 1, true)
                    or t:find("teams/load_team_code_button_assets.png", 1, true)
                    or t:find("teams/team_code_confirm_button_assets.png", 1, true)
                then
                    return { clicked = true }
                end
                if t:find("select_team_confirm_assets.png", 1, true) then
                    if screen == "team" then
                        screen = "star"
                        return { clicked = true }
                    end
                    return { clicked = false }
                end
                if t:find("level_confirm_assets.png", 1, true) then return { clicked = false } end
                if t:find("enter_mirror_assets.png", 1, true) then
                    if screen == "enter_dialog" then
                        screen = "team"
                        return { clicked = true }
                    end
                    return { clicked = false }
                end
                if t:find("mirror/road_to_mir/enter_assets.png", 1, true) then
                    if screen == "lobby" then
                        screen = "team"
                        return { clicked = true }
                    end
                    return { clicked = false }
                end
                if t:find("dreaming_star_enter_assets.png", 1, true) then
                    enter_clicked = true
                    return { clicked = true }
                end
                return { clicked = false }
            end
            if op == "input_text" or op == "paste_text" then
                loaded_code = a.text
                return { ok = true }
            end
            if op == "mouse_click" then
                local x = tonumber(a.x) or 0
                local y = tonumber(a.y) or 0
                if screen == "star" then
                    screen = "lobby_inprog"
                    back_clicks = back_clicks + 1
                elseif screen == "lobby_inprog" and y >= 700 then
                    screen = "progress_dialog"
                elseif screen == "progress_dialog" and y >= 640 and y <= 700 then
                    screen = "forfeit_confirm"
                elseif screen == "forfeit_confirm" and y >= 700 and y <= 780 then
                    screen = "reward_dialog"
                elseif screen == "reward_dialog" and y >= 780 and x < 800 then
                    screen = "lobby_clean"
                elseif screen == "lobby_clean" and y >= 700 then
                    screen = "enter_dialog"
                end
                return { ok = true }
            end
            if op == "ocr_canvas" then
                if a.crop and a.crop[1] < 1300 then return { ok = true, txts = { "54" } } end
                return { ok = true, txts = { "65" } }
            end
            return { ok = true }
        end)
        local m_auto = m_core.Mirror.new(team1, 1)
        local ok_run, err_run = pcall(function() prep.enter_mir_with_star(m_auto) end)
        check(ok_run, "starlight fallback run completes: " .. tostring(err_run))
        check(m_auto.system == "charge" and m_auto.route_id == "haute_couture_charge_tremor_route", "fallback switches to team4 system/route")
        check(m_auto.observe_ego_gift == false and m_auto.require_spiderweb == false, "fallback disables observation/spiderweb gate")
        check(m_auto.defense_for_solo == false and m_auto.defense_for_solo_state == nil, "fallback disables pseudo-solo defense")
        check(m_auto.second_system == true and m_auto.second_system_select == 2 and m_auto.second_system_start_floor == 2, "fallback carries second-system config")
        check(m_auto.shop.skill_replacement == true and m_auto.shop.skill_replacement_select == 2 and m_auto.shop.skill_replacement_mode == 3, "fallback carries skill replacement config")
        check(m_auto.team_order == 4 and m_auto.starlight_fallback_used == true, "fallback updates team_order and marks used")
        check(loaded_code == "CODE_4", "fallback loads team4 code in game")
        check(back_clicks >= 1 and enter_clicked, "fallback returns to team select and re-enters starlight flow")
        check(cfg.teams_active_queue[1] == 4 and cfg.teams_active_queue[2] == 1, "fallback promotes fallback slot before original team")
        check(m_auto.opening_bonus[1] == 0 and m_auto.opening_bonus[2] == 0, "fallback reserve_hold zeroes opening bonus at 54 starlight")
    end)
    rawset(cfg, "teams", saved.teams)
    rawset(cfg, "teams_active_queue", saved.queue)
    rawset(cfg, "teams_be_select", saved.sel)
    rawset(cfg, "teams_order", saved.ord)
    rawset(cfg, "teams_be_select_num", saved.num)
    rawset(cfg, "select_team_by_order", saved.by_order)
    if not ok then error(err, 0) end
    set_responder(function() return { ok = true } end)
end

local function test_run12_log_optimizations(check, set_responder)
    -- 1) MirrorMap peek/consume preserves queue on failed enter_next_node
    local sr = require("shared.mirror.search_road")
    local road = require("shared.mirror.road")
    local mm = sr.MirrorMap.new(3, false)
    mm.floor_map = { "D", "M", "U" }
    check(mm:peek_next_step() == "D" and #mm.floor_map == 3, "peek_next_step keeps queue length intact")
    local orig_enter = mm.enter_next_node
    local fake_mirror = { mirror_map = mm }
    mm.enter_next_node = function() return false end
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" and type(a.target) == "string" and a.target:find("legend_assets.png", 1, true) then
            return { found = false }
        end
        return { found = false }
    end)
    local r_trans = road.search_road(fake_mirror)
    check(r_trans == true and mm.floor_map[1] == "D" and #mm.floor_map == 3, "search_road skips fallback and keeps queue when map vanished")
    mm.enter_next_node = function(_, dir) return dir == "D" end
    local r_ok = road.search_road(fake_mirror)
    check(r_ok == true and mm.floor_map[1] == "M" and #mm.floor_map == 2, "search_road consumes step only after enter_next_node succeeds")
    mm.enter_next_node = orig_enter

    -- 1b) enter_next_node retries enter click when panel/button remains visible (stale click during slide-in)
    local mm3 = sr.MirrorMap.new(1, false)
    mm3.floor_map = { "M" }
    mm3._get_next_position = function() return { 440, 537 } end
    local panel_open = false
    local enter_clicks = 0
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "mouse_click" then panel_open = true; return { ok = true } end
        if op == "find_element" and type(a.target) == "string" and a.target:find("enter_assets.png", 1, true) then
            return panel_open and { found = true, x = 1655, y = 813 } or { found = false }
        end
        if op == "click_element" and type(a.target) == "string" and a.target:find("enter_assets.png", 1, true) then
            enter_clicks = enter_clicks + 1
            if enter_clicks >= 2 then panel_open = false end
            return { clicked = true }
        end
        return { found = false, ok = true }
    end)
    local ok_enter, enter_src = mm3:enter_next_node("M")
    check(ok_enter == true and enter_src == "node" and enter_clicks == 2, "enter_next_node retries enter click until panel closes")

    -- 1c) enter_next_node clicks an already-open enter panel directly without bus lookup
    local mm4 = sr.MirrorMap.new(1, false)
    mm4.floor_map = { "M" }
    local bus_lookup_calls = 0
    mm4._get_next_position = function() bus_lookup_calls = bus_lookup_calls + 1; return nil end
    panel_open = true
    enter_clicks = 0
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" and type(a.target) == "string" and a.target:find("enter_assets.png", 1, true) then
            return panel_open and { found = true, x = 1655, y = 813 } or { found = false }
        end
        if op == "click_element" and type(a.target) == "string" and a.target:find("enter_assets.png", 1, true) then
            enter_clicks = enter_clicks + 1
            panel_open = false
            return { clicked = true }
        end
        return { found = false, ok = true }
    end)
    local ok_panel, panel_src = mm4:enter_next_node("M")
    check(ok_panel == true and panel_src == "panel" and enter_clicks == 1 and bus_lookup_calls == 0, "enter_next_node clicks already-open enter panel directly")

    -- 2) get_floor title ratio covers measured 1080p band and retries transient miss once
    local gf = require("shared.mirror.get_floor")
    check(gf.THEME_PACK_TITLE_RATIO[2] <= 0.14 and gf.THEME_PACK_TITLE_RATIO[4] >= 0.20, "THEME_PACK_TITLE_RATIO covers measured y=[0.147,0.182]")
    local title_calls = 0
    local gear_clicked = false
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "ocr_canvas" then
            title_calls = title_calls + 1
            if title_calls == 1 then return { ok = true, txts = { "" } } end
            return { ok = true, txts = { "选择2层主题卡包" } }
        end
        if op == "mouse_click" or op == "mouse_action_with_pos" then gear_clicked = true end
        return { ok = true }
    end)
    local gf_retry = gf.get_floor(1, "mirror/theme_pack/theme_pack_setting_assets.png")
    check(gf_retry == 2 and title_calls >= 2 and not gear_clicked, "get_floor retries title OCR once before settings fallback")

    -- 3) team_page fade-in retry succeeds on second pass without saving unknown crop
    local ps = require("shared.battle.pseudo_solo")
    local obs = ps.BattleRosterObserver.new(7, false)
    local tp_calls = 0
    local saved_crop = false
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "get_bbox" then return { found = false } end
        if op == "find_element" then return { found = false } end
        if op == "ocr_canvas" then
            tp_calls = tp_calls + 1
            if tp_calls <= 2 then return { ok = true, txts = { "" } } end
            return { ok = true, txts = { "1 / 6" } }
        end
        if op == "get_text_from_screenshot" then return { ok = true, txts = { "" } } end
        if op == "save_debug_crop" then saved_crop = true; return { ok = true } end
        return { ok = true }
    end)
    local tp_live = obs:read_team_page_live_count()
    check(tp_live == 1 and not saved_crop, "team page retries fade-in OCR before saving unknown crop")

    -- 4) mybus fallback does not consume queue while map stays visible
    local mm2 = sr.MirrorMap.new(2, false)
    mm2.floor_map = { "M", "D" }
    mm2.enter_next_node = function() return true, "mybus" end
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" and type(a.target) == "string" and a.target:find("legend_assets.png", 1, true) then
            return { found = true, x = 100, y = 100 }
        end
        return { found = false }
    end)
    road.search_road({ mirror_map = mm2 })
    check(mm2.floor_map[1] == "M" and #mm2.floor_map == 2, "mybus fallback preserves queue if legend stays visible")
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        return { found = false }
    end)
    road.search_road({ mirror_map = mm2 })
    check(mm2.floor_map[1] == "D" and #mm2.floor_map == 1, "mybus fallback consumes queue after leaving map")

    -- 4b) node & panel enter preserve queue when map stays visible, and re-click enter if it reappears
    local mm_keep = sr.MirrorMap.new(2, false)
    mm_keep.floor_map = { "U", "M" }
    mm_keep.enter_next_node = function() return true, "node" end
    local enter_reclicks = 0
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" and type(a.target) == "string" and a.target:find("legend_assets.png", 1, true) then
            return { found = true, x = 100, y = 100 }
        end
        if op == "click_element" and type(a.target) == "string" and a.target:find("enter_assets.png", 1, true) then
            enter_reclicks = enter_reclicks + 1
            return { clicked = true }
        end
        return { found = false }
    end)
    road.search_road({ mirror_map = mm_keep })
    check(mm_keep.floor_map[1] == "U" and #mm_keep.floor_map == 2, "node enter preserves queue when legend stays visible")
    check(enter_reclicks == 2, "road wait loop re-clicks lingering enter_assets up to 2 times")

    mm_keep.enter_next_node = function() return true, "panel" end
    road.search_road({ mirror_map = mm_keep })
    check(mm_keep.floor_map[1] == "U" and #mm_keep.floor_map == 2, "panel enter preserves queue when legend stays visible")

    -- 4c) planner exits cleanly when not on road map (transition frame)
    local planner_mod = require("shared.mirror.search_road.planner")
    local bus_checked = false
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" and type(a.target) == "string" then
            if a.target:find("legend_assets.png", 1, true) then return { found = false } end
            if a.target:find("mybus_default_distance.png", 1, true) then bus_checked = true end
        end
        return { found = false }
    end)
    local p_dirs, p_cls = planner_mod.search_road_from_road_map(false)
    check(type(p_dirs) == "table" and #p_dirs == 0 and #p_cls == 0 and not bus_checked, "planner skips off-map frame before bus search")

    -- 4d) peek_next_step()==false must not fall through to get_next_step(); 2x wait_timeout clears stale queue; mybus requires enter button
    do
        local gns_called = false
        local mm_f = {
            peek_next_step = function() return false end,
            consume_next_step = function() return nil end,
            get_next_step = function() gns_called = true; return "U" end,
        }
        local orig_def = sr.search_road_default_distance
        sr.search_road_default_distance = function() return true end
        set_responder(function(op)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            return { found = false }
        end)
        road.search_road({ mirror_map = mm_f })
        sr.search_road_default_distance = orig_def
        check(not gns_called, "road.search_road does not fall through to get_next_step when peek returns false")

        local mm_st = sr.MirrorMap.new(3, false)
        mm_st.floor_map = { "M", "U" }
        mm_st.enter_next_node = function() return true, "node" end
        local self_st = { mirror_map = mm_st }
        set_responder(function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "find_element" and type(a.target) == "string" and a.target:find("legend_assets.png", 1, true) then
                return { found = true, x = 100, y = 100 }
            end
            return { found = false }
        end)
        road.search_road(self_st)
        check(#mm_st.floor_map == 2, "first wait_timeout keeps queue")
        road.search_road(self_st)
        check(#mm_st.floor_map == 0, "second consecutive wait_timeout clears stale queue for replan")

        local mm_mb = sr.MirrorMap.new(3, false)
        mm_mb._get_next_position = function() return nil end
        set_responder(function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "click_element" and type(a.target) == "string" and a.target:find("mybus_default_distance.png", 1, true) then
                return { clicked = true }
            end
            return { found = false, clicked = false }
        end)
        local mb_ok = mm_mb:enter_next_node("M")
        check(mb_ok == false, "mybus fallback returns false when enter button never appears")
    end

    -- 5) Attendance popup OCR dismiss + free-only claim (never catch-up / paid lunacy)
    local bim = require("shared.system.back_init_menu")
    check(bim.is_attendance_popup_text("Christmas Attendance Check Event") == true, "attendance popup en header match")
    check(bim.is_attendance_popup_text("活动签到") == true, "attendance popup zh match")
    check(bim.is_attendance_popup_text("Mirror Dungeon") == false, "attendance popup rejects non-attendance text")
    check(bim.is_attendance_grid_point_safe(720, 616, 1920, 1080) == true, "grid point Day 4 is safe")
    check(bim.is_attendance_grid_point_safe(1100, 885, 1920, 1080) == false, "Attendance Catch-up button is blocked by safe clamp")
    check(bim.is_paid_catchup_dialog_text("Spend 130 Paid Lunacy?") == true, "paid lunacy guard catches en dialog")
    check(bim.is_paid_catchup_dialog_text("是否消耗130付费狂气补签？") == true, "paid lunacy guard catches zh dialog")
    check(bim.is_paid_catchup_dialog_text("Christmas Attendance Check Event") == false, "paid lunacy guard ignores normal banner")

    local clicks = {}
    local esc_count = 0
    local day4_claimed = false
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" then return { found = false } end
        if op == "find_regions_by_color" then
            -- Day 4 (x ~ 735..782, y ~ 552..600) has low lock area (33); all others locked (200)
            local roi = a.roi or { 0, 0, 0, 0 }
            local is_day4 = roi[1] >= 720 and roi[1] <= 760 and roi[2] >= 540 and roi[2] <= 570
            if a.rg_diff_min == 0 then
                return { ok = true, items = { { roi[1] + 5, roi[2] + 5, is_day4 and 99 or 210 } } }
            end
            return { ok = true, items = { { roi[1] + 5, roi[2] + 5, is_day4 and 66 or 10 } } }
        end
        if op == "ocr_canvas" then
            local c = a.crop or { 0, 0, 0, 0 }
            if c[2] >= 800 then return { ok = true, txts = { "Attendance Catch-up" } } end
            if c[1] >= 220 and c[1] <= 640 and c[2] >= 570 and c[2] <= 610 then
                return { ok = true, txts = { "COMPLETE" } }
            end
            if day4_claimed and c[1] >= 650 and c[1] <= 700 and c[2] >= 570 and c[2] <= 610 then
                return { ok = true, txts = { "COMPLETE" } }
            end
            return { ok = true, txts = { "" } }
        end
        if op == "mouse_click" then
            clicks[#clicks + 1] = { a.x, a.y }
            if a.x >= 680 and a.x <= 760 and a.y >= 580 and a.y <= 660 then
                day4_claimed = true
            end
            return { ok = true }
        end
        if op == "key_press" and a.key == "esc" then esc_count = esc_count + 1; return { ok = true } end
        return { ok = true }
    end)
    local dismissed = bim.dismiss_event_popup()
    check(dismissed == true and day4_claimed == true and #clicks >= 3, "dismiss_event_popup claims Day 4 then closes")
    check(clicks[#clicks][1] > 1700 and clicks[#clicks][2] > 220 and clicks[#clicks][2] < 280, "dismiss_event_popup closes yellow X last")
    local hit_catchup = false
    for _, pt in ipairs(clicks) do
        if pt[2] >= 830 then hit_catchup = true end
    end
    check(not hit_catchup and esc_count == 0, "dismiss_event_popup never touches Catch-up row")

    -- Post-click paid lunacy kill switch test
    local paid_clicks = 0
    local paid_esc = 0
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "find_element" then return { found = false } end
        if op == "find_regions_by_color" then
            local roi = a.roi or { 0, 0, 0, 0 }
            local is_day4 = roi[1] >= 720 and roi[1] <= 760 and roi[2] >= 540 and roi[2] <= 570
            if a.rg_diff_min == 0 then
                return { ok = true, items = { { roi[1] + 5, roi[2] + 5, is_day4 and 99 or 210 } } }
            end
            return { ok = true, items = { { roi[1] + 5, roi[2] + 5, is_day4 and 66 or 10 } } }
        end
        if op == "ocr_canvas" then
            local c = a.crop or { 0, 0, 0, 0 }
            if paid_clicks > 0 and c[1] >= 500 and c[2] >= 300 and c[2] <= 360 then
                return { ok = true, txts = { "Spend 130 Paid Lunacy?" } }
            end
            return { ok = true, txts = { "" } }
        end
        if op == "mouse_click" then paid_clicks = paid_clicks + 1; return { ok = true } end
        if op == "key_press" and a.key == "esc" then paid_esc = paid_esc + 1; return { ok = true } end
        return { ok = true }
    end)
    local paid_claimed, paid_aborted = bim.claim_free_attendance_tiles()
    check(paid_claimed == 0 and paid_aborted == true and paid_esc >= 2, "paid lunacy dialog triggers immediate ESC abort")

    set_responder(function() return { ok = true } end)
end

local function test_mirror_trials(check, set_responder)
    local trials = require("shared.mirror.trials")
    local reward_mod = require("shared.mirror.reward")
    local stp = require("shared.mirror.select_theme_pack")

    -- 1) Parsing ZH / EN / fullwidth modifiers
    local p_zh = trials.parse_trials("硬币威力提升 +１ 体力上限 +20%")
    check(#p_zh == 2 and p_zh[1].kind == "coin_power" and p_zh[1].value == 1 and p_zh[2].kind == "max_hp" and p_zh[2].value == 20, "trials parse zh coin_power + max_hp")
    local p_en = trials.parse_trials("Offense Level +6, Defense Level +3, Damage Taken -15%")
    check(#p_en == 3, "trials parse en offense/defense/damage_taken")
    local p_bp = trials.parse_trials("Base Power +2 / Final Power +1 / Clash Power +1")
    check(#p_bp == 3 and p_bp[1].kind == "base_power" and p_bp[1].value == 2, "trials parse base/final/clash power")

    -- 2) Strategy resolution
    check(trials.resolve_strategy("auto", { hard_mode = false, floor = 3 }) == "speed", "auto resolves normal 5F to speed")
    check(trials.resolve_strategy("auto", { hard_mode = true, floor = 12 }) == "safe", "auto resolves hard 12F to safe")
    check(trials.resolve_strategy("auto", { defense_for_solo = true }) == "evade_solo", "auto resolves solo to evade_solo")
    check(trials.resolve_strategy("auto", { route_id = "rupture_thrill_route" }) == "true_damage", "auto resolves rupture route to true_damage")
    check(trials.resolve_strategy("auto", { achievement_mode = "collect_gifts" }) == "achievement_collect", "auto resolves collect_gifts")

    -- 3) Scoring priority guarantees
    local s_coin_sys = trials.score_card({ text = "硬币威力 +1", is_owned = false, system_match = true }, "safe")
    local s_hp_neu = trials.score_card({ text = "体力上限 +25%", is_owned = false, system_match = false }, "safe")
    check(s_hp_neu > s_coin_sys, "safe avoids Coin Power +1 even when system matches")

    local s_td_hp = trials.score_card({ text = "Max HP +35%, Defense Level +6", is_owned = false }, "true_damage")
    local s_td_off = trials.score_card({ text = "Offense Level +3", is_owned = false }, "true_damage")
    check(s_td_hp > s_td_off, "true_damage prefers HP/Def over Offense Level")

    local s_evade_off = trials.score_card({ text = "Offense Level +3", is_owned = false }, "evade_solo")
    local s_safe_off = trials.score_card({ text = "Offense Level +3", is_owned = false }, "safe")
    check(s_evade_off < s_safe_off, "evade_solo penalizes Offense Level harder than safe")
    local s_blank_pen = trials.score_card({ text = "", is_owned = false }, "speed", { unknown_trial_penalty = 12.0 })
    local s_hp5 = trials.score_card({ text = "体力上限 +5%", is_owned = false }, "speed", { unknown_trial_penalty = 12.0 })
    check(s_hp5 > s_blank_pen, "unknown_trial_penalty prevents blank OCR card beating known mild trial")

    local s_ach_new = trials.score_card({ text = "体力上限 +20%", is_owned = false }, "achievement_collect")
    local s_ach_owned = trials.score_card({ text = "体力上限 +20%", is_owned = true }, "achievement_collect")
    local s_ach_coin = trials.score_card({ text = "硬币威力 +1", is_owned = false }, "achievement_collect")
    local s_ach_coin_ok = trials.score_card({ text = "硬币威力 +1", is_owned = false }, "achievement_collect", { allow_coin_power = true })
    check(s_ach_new > s_ach_owned and s_ach_new > s_ach_coin and s_ach_coin_ok > s_ach_coin, "achievement_collect favors unowned and respects coin guard")

    -- 4) Achievement mode overrides
    local m_noshop = { achievement_mode = "no_shop_refresh", shop = { max_keyword_refresh = 2, max_normal_refresh = 2, do_not_fuse = false, fuse_switch = true, fuse_aggressive_switch = true } }
    trials.apply_achievement_mode(m_noshop)
    check(m_noshop.shop.max_keyword_refresh == 0 and m_noshop.shop.max_normal_refresh == 0 and m_noshop.shop.do_not_fuse == true, "no_shop_refresh locks refreshes and fusion")

    local m_col = { achievement_mode = "collect_gifts", trial_strategy = "auto", shop = { do_not_buy = true } }
    trials.apply_achievement_mode(m_col)
    check(m_col.trial_strategy == "achievement_collect" and m_col.reward_cards_select == 3 and m_col.shop.do_not_buy == false, "collect_gifts prioritizes unowned and gain_ego")

    local m_hoard = { achievement_mode = "cost_hoard_3000", shop = { ignore_shop = { 0, 0, 0, 0, 0 }, do_not_buy = true, do_not_fuse = false, do_not_enhance = false, do_not_sell = false } }
    trials.apply_achievement_mode(m_hoard)
    check(m_hoard.reward_cards_select == 2 and m_hoard.shop.ignore_shop[1] == 1 and m_hoard.shop.ignore_shop[4] == 0 and m_hoard.shop.do_not_enhance == true, "cost_hoard_3000 skips F1-3 shops and picks cost cards")

    -- 5) High-floor (>=10 hard) dangerous pack avoidance
    local ov_zh12, ov_en12 = stp._build_route_pack_overrides("hos_ryoshu_solo_route", 12, true)
    check(ov_zh12 ~= nil and ov_zh12["电羊"] == -5 and ov_zh12["不思观望"] == -5 and ov_en12["electric sheep"] == -5, "hard F12 avoids electric sheep and unthinking packs")

    -- 6) reward.acquire_ego_gift selects safe neutral card over Coin Power +1 system card
    local clicked_pts = {}
    local fake_mirror = {
        system = "poise",
        second_system = false,
        trial_strategy = "safe",
        hard_mode = true,
        floor = 11,
        allow_coin_power_trial = false,
        shop = { fuse_IV = false },
    }
    set_responder(function(op, a)
        if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
        if op == "get_bbox" then return { found = true, bbox = { 1400, 900, 1700, 1000 } } end
        if op == "find_element" then
            if type(a.target) == "string" and a.target:find("acquire_ego_gift_card.png", 1, true) then
                return { found = true, items = { { 300, 400 }, { 850, 400 }, { 1400, 400 } } }
            end
            if type(a.target) == "string" and a.target:find("poise.png", 1, true) then
                if a.my_crop and a.my_crop[1] < 400 then return { found = true, x = 350, y = 300 } end
                return { found = false }
            end
            return { found = false }
        end
        if op == "find_language_text" then return { found = false } end
        if op == "find_text_element" then return { found = true, text = "0/1" } end
        if op == "ocr_canvas" then
            local c = a.crop or { 0, 0, 0, 0 }
            if c[1] < 400 then return { ok = true, txts = { "硬币威力 +1" } } end
            if c[1] < 1000 then return { ok = true, txts = { "基础威力 +2" } } end
            return { ok = true, txts = { "体力上限 +20%" } }
        end
        if op == "mouse_click" then clicked_pts[#clicked_pts + 1] = { a.x, a.y }; return { ok = true } end
        return { ok = true }
    end)
    reward_mod.acquire_ego_gift(fake_mirror, 1)
    check(#clicked_pts >= 1 and clicked_pts[1][1] == 1400, "acquire_ego_gift picks safe card #3 over Coin/Base Power trials")

    -- 7) second system reward semantics: setting=1 + action[3]=1 from start floor, independent of fuse IV
    do
        local clicked_sec = {}
        local fake_sec = {
            system = "charge",
            second_system = true,
            second_system_select = 2,
            second_system_setting = 1,
            second_system_start_floor = 2,
            second_system_action = { 0, 1, 1, 0 },
            trial_strategy = "safe",
            hard_mode = false,
            floor = 2,
            allow_coin_power_trial = false,
            shop = { fuse_IV = false },
        }
        set_responder(function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "get_bbox" then return { found = true, bbox = { 1400, 900, 1700, 1000 } } end
            if op == "find_element" then
                if type(a.target) == "string" and a.target:find("acquire_ego_gift_card.png", 1, true) then
                    return { found = true, items = { { 300, 400 }, { 850, 400 } } }
                end
                if type(a.target) == "string" and a.target:find("charge.png", 1, true) then
                    return { found = false }
                end
                if type(a.target) == "string" and a.target:find("tremor.png", 1, true) then
                    if a.my_crop and a.my_crop[1] > 400 then return { found = true, x = 850, y = 400 } end
                    return { found = false }
                end
                return { found = false }
            end
            if op == "find_language_text" then return { found = false } end
            if op == "find_text_element" then return { found = true, text = "0/1" } end
            if op == "ocr_canvas" then return { ok = true, txts = { "体力上限 +20%" } } end
            if op == "mouse_click" then clicked_sec[#clicked_sec + 1] = { a.x, a.y }; return { ok = true } end
            return { ok = true }
        end)
        reward_mod.acquire_ego_gift(fake_sec, 1)
        check(#clicked_sec >= 1 and clicked_sec[1][1] == 850, "second system reward prefers tremor card from start floor without fuse IV")
        clicked_sec = {}
        fake_sec.floor = 1
        reward_mod.acquire_ego_gift(fake_sec, 1)
        check(#clicked_sec >= 1 and clicked_sec[1][1] == 300, "second system reward ignores tremor card before start floor")
        clicked_sec = {}
        fake_sec.floor = 2
        fake_sec.second_system_action = { 0, 1, 0, 0 }
        reward_mod.acquire_ego_gift(fake_sec, 1)
        check(#clicked_sec >= 1 and clicked_sec[1][1] == 300, "second system reward disabled when action[3]=0")
    end

    set_responder(function() return { ok = true } end)
end

local function run_tests()
    -- util
    local full_ws = string.char(0xE3, 0x80, 0x80) -- U+3000
    local d1, d2 = string.char(0xEF, 0xBC, 0x91), string.char(0xEF, 0xBC, 0x92)
    local full_slash = string.char(0xEF, 0xBC, 0x8F)
    local full_plus = string.char(0xEF, 0xBC, 0x8B)
    check(util.find_word_ws_word_ci("alreadyvisited", "already", "visited", 0) == true, "word_ws zero spaces")
    check(util.find_word_ws_word_ci("alreadyvisited", "already", "visited", 1) == false, "word_ws needs space")
    check(util.find_word_ws_word_ci("already" .. full_ws .. "visited", "already", "visited", 1) == true, "word_ws unicode space")
    check(util.find_word_space_digits("TURN " .. d1 .. d2, "turn") == "12", "turn unicode digits/space")
    check(util.find_plus_digits("EXP " .. full_plus .. full_ws .. d1 .. d2) == "12", "plus unicode digits/space")
    check(util.to_ascii_digits(d1 .. "3") == "13", "to_ascii_digits")
    check(util.remove_unicode_spaces(" a" .. full_ws .. "b ") == "ab", "remove_unicode_spaces")
    check(util.is_enabled(true) and util.is_enabled(1) and util.is_enabled("x"), "is_enabled truthy")
    check(not util.is_enabled(nil) and not util.is_enabled(false) and not util.is_enabled(0) and not util.is_enabled(""), "is_enabled falsy")
    check(util.find_phrase_optional_space("进入" .. full_ws .. "事件", "进入", "事件"), "phrase optional space")
    check(util.deep_eq({ 1, { 2, 3 } }, { 1, { 2, 3 } }), "deep_eq nested")
    check(not util.deep_eq({ 1, 2 }, { 1, 3 }), "deep_eq different")
    check_eq(util.sorted({ "a", "b", "c" }, function(x) return x end, false), { "a", "b", "c" }, "sorted")
    local pts = { { 30, 2 }, { 10, 5 }, { 20, 1 } }
    local s = util.sorted(pts, function(p) return { p[1], p[2] } end, false)
    check(s[1][1] == 10 and s[3][1] == 30, "sorted tuple key")
    check(util.round(2.5) == 2 and util.round(3.5) == 4, "round half even")
    check(util.to_int("42") == 42 and util.to_int(-1.9) == -1, "to_int")
    check_eq(util.split("a,b,c", ","), { "a", "b", "c" }, "split")
    check(util.format_hms(3661) == "01:01:01", "format_hms")
    check(util.format_hms(-5) == "00:00:00", "format_hms clamp")

    -- time
    local isow, h, m, sec = time.parts(1767225600)
    check(isow == 4 and h == 9 and m == 0 and sec == 0, "seoul parts")
    local replaced = time.replace_time(1767225600, 12, 0, 0)
    check(replaced - 1767225600 == 3 * 3600, "replace_time")
    check(time.strftime("%H:%M:%S", 1767225600) == "09:00:00", "strftime")
    check(time.get_day_of_week() == 4, "get_day_of_week thursday")
    check(time.calculate_the_teams() == "3_4", "calculate_the_teams")
    check(time.check_hard_mirror_time(1767225600 - 2 * 86400) == true, "hard mirror time true")
    check(time.check_hard_mirror_time(1767225600 - 3600) == false, "hard mirror time false")

    -- cfg
    check(type(cfg_mod.cfg) == "table", "cfg table")
    check(type(cfg_mod.get_value) == "function", "cfg accessor")
    check(type(cfg_mod.theme_list.get_effective_theme_pack_list) == "function", "theme_list")
    local merged = cfg_mod.theme_list.get_effective_theme_pack_list(true, "zh_cn", 1, false)
    check(type(merged.weights) == "table" and merged.weights["地狱鸡"] ~= nil and merged.weights["凤皇"] ~= nil, "theme list merged")
    check(type(merged.entries) == "table" and merged.entries[1] ~= nil, "theme list ordered")

    -- limbus_auto facade & image helpers
    check(type(auto_mod.Auto.find_element) == "function", "Auto.find_element")
    check(type(auto_mod.auto.key_press) == "function", "auto.key_press")
    check(auto_mod.path_manager ~= nil and type(auto_mod.json.encode) == "function", "facade exports")
    check(not auto_mod.is_dict_like({}), "is_dict_like empty table false")
    check(not auto_mod.is_dict_like({ 1, 2, 3 }), "is_dict_like number array false")
    check(not auto_mod.is_dict_like({ "a", "b" }), "is_dict_like string array false")
    check(auto_mod.is_dict_like({ a = 1 }), "is_dict_like map true")

    -- get_floor (mock RPC)
    rpc_responder = function(op, a)
        if op == "find_element" then
            if type(a.target) == "string" and (a.target:find("setting_assets", 1, true) or a.target:find("to_window_assets", 1, true)) then
                return { found = true, x = 100, y = 200 }
            end
            return { found = false }
        end
        if op == "find_regions_by_color" then
            return { ok = true, items = { { 10, 20, 300 }, { 30, 40, 300 }, { 50, 60, 300 } } }
        end
        return { ok = true }
    end
    local get_floor_mod = require("shared.mirror.get_floor")
    local f = get_floor_mod.get_floor(2)
    check(f == 4, "get_floor counts regions + 1, got " .. tostring(f))
    rpc_responder = function(op, a)
        if op == "find_feature" then
            if a.target == "hit.png" then return { ok = true, found = true, pos = { 5, 6 } } end
            return { ok = true, found = false }
        end
        if op == "get_model" then return { ok = true, model = "clam" } end
        return { ok = true }
    end
    local feat_ok, feat_pos = auto_mod.Auto.find_element("hit.png", { find_type = "feature" })
    check(feat_ok == true and type(feat_pos) == "table" and feat_pos[1] == 5 and feat_pos[2] == 6, "find_element feature bool + pos")
    check(auto_mod.Auto.find_element("miss.png", { find_type = "feature" }) == nil, "find_element feature miss")
    rpc_responder = function() return { ok = true } end

    -- reward_card / back_init_menu load
    local rc = require("shared.mirror.reward_card")
    check(type(rc.get_reward_card) == "function", "reward_card export")
    check(rc.reward_card_model[1][1] == "gain_starlight", "reward_card_model")
    local bim = require("shared.system.back_init_menu")
    check(type(bim.back_init_menu) == "function" and bim.LOOP_COUNT == 30, "back_init_menu export")

    -- retry
    do
        local retry = require("shared.system.retry")
        check(type(retry.retry) == "function" and type(retry.check_times) == "function" and type(retry.kill_game) == "function", "retry exports")
        check(type(retry.ensure_simulator_game_started) == "function" and type(retry.click_title_screen_safely) == "function", "retry more exports")
        check(retry.get_task_stall_timeout() == 90, "retry stall timeout default")
        check(retry.check_times(1767225600, 90, false) == false, "retry check_times fresh")
        retry.reset_restart_guard()
        local orig_kill, orig_restart = retry.kill_game, retry.restart_game
        local killed, restarted = false, false
        retry.kill_game = function() killed = true end
        retry.restart_game = function() restarted = true end
        check(retry.check_times(1767225600 - 100, 90, false) == true and killed and restarted, "retry check_times timeout")
        -- Rolling window guard: second restart allowed, third blocked; re-entrancy blocked.
        local killed2, restarted2 = false, false
        retry.kill_game = function() killed2 = true end
        retry.restart_game = function() restarted2 = true end
        check(retry.check_times(1767225600 - 100, 90, false) == true and killed2 and restarted2, "retry check_times allows 2nd restart")
        local killed3, restarted3 = false, false
        retry.kill_game = function() killed3 = true end
        retry.restart_game = function() restarted3 = true end
        check(retry.check_times(1767225600 - 100, 90, false) == true and not killed3 and not restarted3, "retry check_times blocks 3rd restart in window")
        retry.reset_restart_guard()
        retry._in_recovery = true
        local ok_rec, reason_rec = retry.can_auto_restart(1767225600)
        check(ok_rec == false and reason_rec == "in_recovery", "retry blocks recursive restart during recovery")
        retry.reset_restart_guard()
        retry.kill_game, retry.restart_game = orig_kill, orig_restart
        rpc_calls = {}
        retry._last_title_screen_tap_time = 0
        retry.click_title_screen_safely()
        check(#rpc_calls >= 1 and rpc_calls[#rpc_calls].op == "mouse_click" and rpc_calls[#rpc_calls].args.y > 700, "retry title tap pc clicks TOUCH TO START")
    end

    -- task_hooks
    local th = require("shared.runtime.task_hooks")
    local seen = nil
    local custom_hooks = {
        on_mirror_progress = function(a, b) seen = { a, b } end,
    }
    th.set_task_hooks(custom_hooks)
    check(th.get_task_hooks() == custom_hooks, "task_hooks set/get")
    th.get_task_hooks().on_mirror_progress(1, 3)
    check(seen ~= nil and seen[1] == 1 and seen[2] == 3, "task_hooks callback")
    th.set_task_hooks(nil)
    check(type(th.get_task_hooks()) == "table", "task_hooks reset")

    -- system_actions
    local sa = require("shared.runtime.system_actions")
    check_eq(sa.normalize_after_actions({ "exit_aalc", "exit_game", "exit_game" }), { "exit_game", "exit_aalc" }, "actions normalized order/dedupe")
    check_eq(sa.normalize_after_actions("exit_aalc"), { "exit_aalc" }, "actions single string")
    check(sa.normalize_power_action("bogus") == sa.POWER_ACTION_NONE, "power action fallback")
    local auto_days = sa.autodaily_exit_to_after_completion_config({ true, false, false, false, false, false, false })
    check_eq(auto_days, { "exit_game" }, "autodaily legacy 7-len actions")
    local auto_days_short = sa.autodaily_exit_to_after_completion_config({ true })
    check_eq(auto_days_short, { "exit_game", "exit_emulator" }, "autodaily legacy short actions")
    local _, pw = sa.autodaily_exit_to_after_completion_config({ false, false, false, false, false, true })
    check(pw == sa.POWER_ACTION_LOCK, "autodaily power lock priority")
    rpc_responder = function(op, a)
        if op == "keep_awake" then return { ok = true, applied = true, prev = (a.enable and 0 or 1), cur = (a.enable and 1 or 0) } end
        if op == "power_action" then return { ok = true, done = true } end
        return { ok = true }
    end
    rpc_calls = {}
    sa.apply_power_keep_awake(true)
    sa.apply_power_keep_awake(false)
    check(#rpc_calls >= 2 and rpc_calls[1].op == "keep_awake" and rpc_calls[1].args.enable == true, "keep_awake rpc")
    local exited = sa.execute_after_completion({ "exit_aalc" }, "none")
    check(exited == true, "after completion exit_aalc flag")
    sa.suspend_completion_actions(true)
    check(sa.execute_after_completion({ "exit_aalc" }, "sleep") == false, "after completion suspended")
    sa.suspend_completion_actions(false)
    rpc_responder = function() return { ok = true } end

    -- utility tool modules exports
    local gp = require("shared.daily.get_prize")
    check(type(gp.get_pass_prize) == "function" and type(gp.get_mail_prize) == "function", "get_prize exports")
    local mask = gp.reward_red_dot_mask(nil)
    check(type(mask) == "table" and mask.r_min == 110 and mask.rg_diff_min == 100, "get_prize mask spec")
    local me = require("shared.daily.make_enkephalin_module")
    check(type(me.make_enkephalin_module) == "function" and type(me.lunacy_to_enkephalin) == "function" and type(me.get_the_timing) == "function", "enkephalin module exports")
    local lux = require("shared.daily.luxcavation")
    check(type(lux.EXP_luxcavation) == "function" and type(lux.thread_luxcavation) == "function", "luxcavation exports")
    local stp = require("shared.mirror.select_theme_pack")
    check(type(stp.select_theme_pack) == "function" and type(stp.switch_theme_pack_difficulty) == "function", "select_theme_pack exports")
    local eh = require("shared.battle.event_handling")
    check(eh.is_edit_distance_one("abc", "abd") == true and eh.is_edit_distance_one("abc", "abcdef") == false, "is_edit_distance_one")
    local levels = eh.extract_levels({ "very high", "normal", "low" })
    check_eq(levels, { "very high", "normal", "low" }, "extract_levels")
    local team = require("shared.team.team_formation")
    check(type(team.team_formation) == "function" and type(team.select_battle_team) == "function" and type(team.deal_with_spills) == "function", "team_formation exports")

    -- battle
    local battle_mod = require("shared.battle.battle")
    check(battle_mod.DEFENSE_FOR_SOLO_TURN_LIMIT == 5 and type(battle_mod.Battle) == "table", "battle exports")
    check(type(battle_mod.battle.fight) == "function" and type(battle_mod.wait_battle_start) == "function", "battle singleton")
    local solo = battle_mod.DefenseForSoloState.new()
    check(solo.remaining_turns == 5, "DefenseForSoloState default turns")
    solo:consume_turn()
    check(solo.remaining_turns == 4, "DefenseForSoloState consume")
    battle_mod.battle.fail_times = 0
    check(battle_mod.battle:reached_defeat_limit(nil) == false, "reached_defeat_limit false")
    battle_mod.battle.fail_times = 5
    check(battle_mod.battle:reached_defeat_limit(nil) == true, "reached_defeat_limit true")
    check(battle_mod.battle:reached_defeat_limit(solo) == true, "reached_defeat_limit solo")
    battle_mod.battle.fail_times = 0
    local lower = battle_mod.Battle._get_lower_row_skill_indexes({ [1] = true, [3] = true }, 4, false)
    check(lower[1] == true and lower[3] == true and lower[2] == nil, "lower row avoid mode")
    local lower2 = battle_mod.Battle._get_lower_row_skill_indexes({ [1] = true, [3] = true }, 4, true)
    check(lower2[2] == true and lower2[4] == true and lower2[1] == nil, "lower row prioritize mode")
    local positions = {}
    battle_mod.Battle._calculate_skills_position(positions, { 100, 200 }, 2, nil, 220, 250)
    check(#positions == 2 and positions[1][1] > 100, "calculate skills position")
    check(battle_mod.Battle._update_wait_time(nil) == 1.5, "update_wait_time initial")

    -- search_road
    local sr = require("shared.mirror.search_road")
    check(sr.ROAD_COLUMN_GAP == 520 and sr.ROAD_ROW_GAP == 437, "search_road constants")
    check(sr.Row.TOP.value == 1 and sr.Row.BOTTOM.value == -1, "search_road Row enum")
    local node = sr.Node.new("battle", 4)
    check(node.node_class == "battle" and node.weight == 4 and #node.next_nodes == 0, "search_road Node")
    local row = sr._position_from_y(1000, { 2000, 1200 }, sr.Row.MID)
    check(row == sr.Row.TOP, "position_from_y top")
    local h = require("shared.runtime.limbus_util").mod("shared.mirror.search_road")
    check(h == sr, "util.mod returns registered module")
    check(type(bim.set_reward_card_handler) == "function", "back_init_menu reward_card hook")
    check(type(require("shared.system.retry").set_recovery_handler) == "function", "retry recovery hook")

    -- in_shop
    local defs = require("shared.runtime.cfg_defaults")
    local ts = defs.make_team_setting(nil)
    local in_shop = require("shared.mirror.in_shop")
    local shop = in_shop.Shop.new(ts)
    check(shop.system ~= nil and shop.fuse_switch ~= nil, "in_shop Shop.new")
    check(in_shop._extract_money_from_ocr_texts({ "123" }) == 123, "in_shop money parse")

    -- mirror
    local mirror_mod = require("shared.mirror.mirror")
    check(type(mirror_mod.Mirror) == "table" and type(mirror_mod.to_log_with_time) == "function", "mirror exports")
    local mts = defs.make_team_setting({ team_number = 2, defense_for_solo = true, defense_for_solo_turns = 3 })
    local mir = mirror_mod.Mirror.new(mts, 4)
    check(mir.team_order == 4 and mir.team_number == 2, "Mirror.new team")
    check(mir.defense_for_solo_state ~= nil and mir.defense_for_solo_state.remaining_turns == 3, "Mirror defense state")
    check(mir.mirror_map ~= nil and mir.mirror_map.hard_mode == mir.hard_mode, "Mirror mirror_map")
    check(mir.LOOP_COUNT == 250 and mir.floor == 0, "Mirror fields")
    local merr = mirror_mod.InputAttributeError.new("boom")
    check(tostring(merr) == "boom" and merr.message == "InputAttributeError: boom" and merr.kind == "input_attribute", "Mirror error class")
    local mresult, melapsed = mir:_time_call(function(a, b) return a + b end, 2, 3)
    check(mresult == 5 and type(melapsed) == "number", "Mirror _time_call")
    mir.normal_to_hard_floor = 2
    mir.hard_mode = false
    mir.floor = 2
    mir:_enter_hard_mode_if_needed()
    check(mir.hard_mode == true and mir.mirror_map.hard_mode == true and mir.hard_reward_eligible == false, "Mirror hard mode transition")
    mir.normal_to_hard_floor = 1
    mir.hard_mode = false
    mir.floor = 1
    mir:_enter_hard_mode_if_needed()
    check(mir.hard_mode == true and mir.hard_reward_eligible == true, "Mirror hard mode floor1 eligible")
    mirror_mod.to_log_with_time("测试", 3661)

    -- schemacraft_map (pure route logic)
    local scmap = require("shared.schemacraft.schemacraft_map")
    check(scmap.MAP_AREA[1] == 64 and scmap.MAP_AREA[4] == 1160 and scmap.GRID_SPACING == 328, "schemacraft_map constants")
    check_eq(scmap.cell_key({ -2, 3 }), "-2,3", "schemacraft_map cell_key")
    local view_boss = scmap.MapView.new({
        ["0,0"] = scmap.MapNode.new("cleared_node", { 0, 0 }, true),
        ["1,0"] = scmap.MapNode.new("regular_encounter_node", { 100, 0 }, true),
        ["2,0"] = scmap.MapNode.new("boss_node", { 200, 0 }, true),
    }, {
        { a = "0,0", b = "1,0", lit = true },
        { a = "1,0", b = "2,0", lit = true },
    })
    local fm = scmap.FloorMap.new()
    check_eq(fm:choose(view_boss), { 2, 0 }, "schemacraft_map boss reachable via lit path")
    check(fm.kinds["2,0"] == "boss_node", "schemacraft_map kinds updated")
    local fm2 = scmap.FloorMap.new()
    local view2 = scmap.MapView.new({
        ["0,0"] = scmap.MapNode.new("cleared_node", { 0, 0 }, false),
        ["0,1"] = scmap.MapNode.new("event_node", { 0, 100 }, true),
        ["1,0"] = scmap.MapNode.new("regular_encounter_node", { 100, 0 }, true),
    }, {
        { a = "0,0", b = "0,1", lit = true },
        { a = "0,0", b = "1,0", lit = true },
    })
    check_eq(fm2:choose(view2), { 1, 0 }, "schemacraft_map prefers regular encounter")
    fm2.target = { 1, 0 }
    fm2.entered = true
    fm2:arrive()
    check_eq(fm2.current, { 1, 0 }, "schemacraft_map arrive updates current")
    check(fm2.kinds["1,0"] == "cleared_node", "schemacraft_map arrive marks cleared")
    fm2.target = { 2, 0 }
    fm2.rejected[scmap.cell_key({ 2, 0 })] = true
    fm2:reject_target()
    check(fm2.target == nil and fm2.rejected[scmap.cell_key({ 2, 0 })] == true, "schemacraft_map reject_target")
    fm2.rejected:clear()
    check(next(fm2.rejected) == nil, "schemacraft_map rejected clear")
    check(fm2:choose(scmap.MapView.new({}, {})) == nil, "schemacraft_map choose empty")
    local mock_frame = {
        find = function(self, name, area, threshold, scale)
            if name == "player_marker" then return { { 1000, 1000 } } end
            if name == "event_node" then return { { 1328, 1000 } } end
            return {}
        end,
        blue_fraction = function(self, box) return 0 end,
        _road = function(self, a, b, scale) return true end,
    }
    local mv = scmap.read_map(mock_frame, { 0, 0 })
    check(mv ~= nil and mv.nodes["0,0"] ~= nil and mv.nodes["0,0"].kind == "cleared_node", "schemacraft_map read_map current node")
    check(mv.nodes["1,0"] ~= nil and mv.nodes["1,0"].kind == "event_node", "schemacraft_map read_map event node")
    check(#mv.roads == 1 and mv.roads[1].lit == true and mv.roads[1].a == "0,0" and mv.roads[1].b == "1,0", "schemacraft_map read_map road")

    -- schemacraft (frame mock RPC + runner state)
    rpc_responder = function(op, a)
        if op == "sc_capture" then
            return { ok = true, id = 7 }
        end
        if op == "sc_template_info" then
            return { ok = true, found = true, tw = 10, th = 10, box = { 1, 2, 3, 4 } }
        end
        if op == "sc_find" then
            if a.area == nil then
                return { ok = true, found = true, pos = { 20, 30 }, score = 0.9, box = { 2, 4, 8, 12 } }
            end
            return { ok = true, found = true, items = { { 100, 200 } } }
        end
        if op == "sc_ocr_lines" then
            return {
                ok = true,
                items = {
                    { t = "hello", x = 60, y = 50, w = 10, h = 10 },
                    { t = "world", x = 100, y = 52, w = 10, h = 10 },
                    { t = "next", x = 50, y = 90, w = 10, h = 10 },
                },
            }
        end
        if op == "sc_blue_fraction" then return { ok = true, value = 0.5 } end
        return { ok = true }
    end
    local sc = require("shared.schemacraft.schemacraft")
    check(type(sc.SchemacraftRunner) == "table" and type(sc.new) == "function", "schemacraft exports")
    local sframe = sc.SchemacraftFrame.new(nil, {})
    check(sframe.frame_id == 7, "schemacraft frame snapshot id")
    check_eq(sframe:find("foo_assets"), { 20, 30 }, "schemacraft frame find single")
    check(rpc_calls[#rpc_calls].args.frame_id == 7, "schemacraft frame ops pass frame_id")
    check_eq(sframe:find("foo_assets", { 0, 0, 100, 100 }), { { 100, 200 } }, "schemacraft frame find multi")
    check_eq(sframe:box("foo_assets"), { 2, 4, 8, 12 }, "schemacraft frame matched box")
    check_eq(sframe:read_text({ 0, 0, 10, 10 }), "hello world next", "schemacraft frame read_text rows")
    local rocr = sframe:read_ocr({ 0, 0, 10, 10 })
    check(#rocr.boxes == 3 and rocr.boxes[1][1][1] == 55 and rocr.boxes[1][2][2] == 45, "schemacraft frame read_ocr boxes")
    local spos = sframe:text_positions({ 0, 0, 10, 10 })
    check(#spos == 3 and spos[1][1] == "hello" and spos[1][2][1] == 60 and spos[1][2][2] == 50, "schemacraft frame text_positions")
    local srunner = sc.SchemacraftRunner.new(function() end)
    check(srunner.completed_rounds == 0 and srunner.route ~= nil and srunner.stop_requested:is_set() == false, "SchemacraftRunner.new")
    srunner:stop()
    check(srunner.stop_requested:is_set() == true, "SchemacraftRunner stop")
    local cur, tot = srunner:parse_weekly_limit(" 12 / 20 ")
    check(cur == 12 and tot == 20, "SchemacraftRunner parse_weekly_limit")
    local ucur, utot = srunner:parse_weekly_limit(d1 .. full_slash .. d2)
    check(ucur == 1 and utot == 2, "SchemacraftRunner parse_weekly_limit unicode digits")
    local bad = srunner:parse_weekly_limit("n/a")
    check(bad == nil, "SchemacraftRunner parse_weekly_limit invalid")
    local old_responder = rpc_responder
    rpc_responder = function(op, a)
        if op == "sc_counter_score" then return { ok = true, missing = true, score = -1 } end
        return { ok = true }
    end
    local ok_missing = pcall(function() return sframe:has_empty_counter("id") end)
    check(ok_missing == false, "schemacraft has_empty_counter missing raises")
    rpc_responder = old_responder
    srunner.boss_encounter = false
    srunner.reward_counted = false
    srunner.schema = 2
    srunner:record_regular_win()
    check(srunner.regular_wins == 1 and srunner.reward_counted == true, "SchemacraftRunner record_regular_win")
    local id_area = srunner:_id_tab_area(sframe, { { 100, 10 }, { 2400, 20 } })
    check_eq(id_area, { 280, 340, 100, 414 }, "SchemacraftRunner _id_tab_area")
    rpc_responder = function() return { ok = true } end

    -- tool runners (AALC tasks/tools)
    local ib = require("shared.battle.infinite_battle")
    local runner = ib.InfiniteBattleRunner.new({ defense = true, defense_on_turn1 = true, choice_event_handling = false, prioritize_skill_3 = true })
    check(runner.defense == true and runner.defense_on_turn1 == true and runner.choice_event_handling == false, "InfiniteBattleRunner options")
    check(runner.use_damage_p == false and runner.prioritize_skill_3 == true and runner.avoid_skill_3 == false, "InfiniteBattleRunner defaults winrate P and forwards skill flags")
    check(runner.battle ~= nil and runner.battle.is_tool == true and runner.battle.use_damage_p == false, "InfiniteBattleRunner tool battle")
    local captured_fight_opts = nil
    local orig_fight = runner.battle.fight
    runner.initialized = true
    runner.battle.fight = function(_, opts) captured_fight_opts = opts end
    runner:run()
    runner.battle.fight = orig_fight
    check(captured_fight_opts ~= nil and captured_fight_opts.infinite_battle == true and captured_fight_opts.use_damage_p == false and captured_fight_opts.prioritize_skill_3 == true and captured_fight_opts.avoid_skill_3 == false, "InfiniteBattleRunner forwards battle opts to fight")
    runner:stop()
    check(runner.battle.running == false, "InfiniteBattleRunner stop")
    local shot = require("shared.tools.screenshot_tool")
    check(type(shot.capture_game_screenshot) == "function", "screenshot_tool export")
    local ea = require("shared.tools.enkephalin_assembly")
    local prod = ea.ProductionRunner.new({ kill_game_enabled = true })
    check(prod.kill_game_enabled == true and prod:production_running() == true, "ProductionRunner start")
    prod:stop()
    check(prod:production_running() == false and prod.stop_event:is_set() == true, "ProductionRunner stop")

    -- regression tests: lock down core behavior before syntax refactor
    -- 1) retry stall timeout parsing & loop exit
    do
        local retry = require("shared.system.retry")
        local saved_timeout = rawget(cfg_mod.cfg, "task_stall_timeout")
        rawset(cfg_mod.cfg, "task_stall_timeout", "45")
        check(retry.get_task_stall_timeout() == 45, "retry timeout string parse")
        rawset(cfg_mod.cfg, "task_stall_timeout", 5)
        check(retry.get_task_stall_timeout() == 30, "retry timeout min clamp")
        rawset(cfg_mod.cfg, "task_stall_timeout", "bad")
        check(retry.get_task_stall_timeout() == 90, "retry timeout invalid fallback")
        rawset(cfg_mod.cfg, "task_stall_timeout", 0)
        check(retry.get_task_stall_timeout() == 30, "retry timeout zero clamps to min")
        rawset(cfg_mod.cfg, "task_stall_timeout", saved_timeout)

        local hits = 0
        rpc_responder = function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "find_element" then
                if a.target == "base/connecting_assets.png" and hits == 0 then
                    hits = hits + 1
                    return { found = true, x = 10, y = 10 }
                end
                return { found = false }
            end
            return { ok = true }
        end
        retry.retry()
        check(hits == 1, "retry loops past connecting then exits cleanly")
        rpc_responder = function() return { ok = true } end
    end

    -- 2) script_task_scheme batching & mirror queue rotation
    do
        local sts = require("shared.flows.script_task_scheme")
        local calls = {}
        sts._batch_combat(function(n) calls[#calls + 1] = n end, 7, 3)
        check_eq(calls, { 3, 3, 1 }, "_batch_combat splits 7 by 3")
        local calls_zero = {}
        sts._batch_combat(function(n) calls_zero[#calls_zero + 1] = n end, 0, 3)
        check_eq(calls_zero, {}, "_batch_combat handles zero times")

        local saved_q = rawget(cfg_mod.cfg, "teams_active_queue")
        local saved_sel = rawget(cfg_mod.cfg, "teams_be_select")
        local saved_ord = rawget(cfg_mod.cfg, "teams_order")
        local saved_teams = rawget(cfg_mod.cfg, "teams")
        rawset(cfg_mod.cfg, "teams", {
            ["1"] = defs.make_team_setting({ team_number = 1 }),
            ["2"] = defs.make_team_setting({ team_number = 2 }),
        })
        rawset(cfg_mod.cfg, "teams_active_queue", { 1, 2 })
        cfg_mod.normalize_and_sync_team_state()
        check_eq(cfg_mod.cfg.teams_be_select, { true, true }, "sync team select flags")
        cfg_mod.rotate_team_queue()
        check_eq(cfg_mod.cfg.teams_active_queue, { 2, 1 }, "rotate team queue")
        rawset(cfg_mod.cfg, "teams_active_queue", saved_q)
        rawset(cfg_mod.cfg, "teams_be_select", saved_sel)
        rawset(cfg_mod.cfg, "teams_order", saved_ord)
        rawset(cfg_mod.cfg, "teams", saved_teams)
    end

    -- 3) search_road graph build, dedup, route & directions
    do
        local n1 = sr.Node.new("event", 1)
        local n2 = sr.Node.new("battle", 4)
        n1:add_next_node(n2)
        n1:add_next_node(n2)
        check(#n1.next_nodes == 1, "Node add_next_node deduplicates")

        local bus_pos = { 100, 720 }
        local cols = {
            { { "event", { 500, 720 } }, { "battle", { 500, 1100 } } },
            { { "shop", { 1000, 720 } } },
        }
        local rg = sr.RouteGraph.new(cols, sr.Row.MID, bus_pos, true)
        rg:init_road({
            { 1, sr.Row.MID, sr.Row.MID },
            { 1, sr.Row.MID, sr.Row.BOTTOM },
            { 2, sr.Row.MID, sr.Row.MID },
            { 2, sr.Row.BOTTOM, sr.Row.MID },
        })
        local min_w, path = rg:find_min_weight_route()
        check(min_w == 4 and path ~= nil and #path == 3, "RouteGraph min weight route")
        local dirs, cls_list = rg:get_path_directions(path)
        check_eq(dirs, { "M", "M" }, "RouteGraph directions")
        check_eq(cls_list, { "bus", "event", "shop" }, "RouteGraph class list")

        local rg_norm = sr.RouteGraph.new({
            { { "event", { 500, 720 } } },
            { { "shop", { 1000, 720 } } },
        }, sr.Row.MID, bus_pos, false)
        check(#rg_norm.columns == 4, "RouteGraph normal mode appends boss_battle column")
        check(rg_norm.columns[4][sr.Row.MID].node_class == "boss_battle", "RouteGraph normal mode last col is boss_battle")
    end

    -- 4) in_shop after_fuse_IV mode 3 marks all 5 shops ignored
    do
        local s_ts = defs.make_team_setting({ after_level_IV = true, after_level_IV_select = 3 })
        local s = in_shop.Shop.new(s_ts)
        s:after_fuse_IV()
        check(s.fuse_IV == true, "after_fuse_IV sets fuse_IV")
        check_eq(s.ignore_shop, { true, true, true, true, true }, "after_fuse_IV mode 3 ignores 5 floors")
    end

    -- 5) battle.fight exits cleanly on legend_assets and detects EXP reward
    do
        local saved_win = rawget(cfg_mod.cfg, "set_win_size")
        rawset(cfg_mod.cfg, "set_win_size", 1080)
        local phase = 0
        rpc_responder = function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "find_element" then
                if phase == 0 and a.target == "mirror/road_in_mir/legend_assets.png" then
                    return { found = true, x = 50, y = 50 }
                end
                if phase == 1 then
                    if a.target == "battle/battle_finish_confirm_assets.png" then
                        return { found = true, x = 100, y = 100 }
                    end
                    if a.target == "battle/clear_rewards_EXP_1_assets.png" then
                        return { found = true, x = 200, y = 200 }
                    end
                end
                return { found = false }
            end
            return { ok = true }
        end
        battle_mod.battle.first_battle = true
        local res0 = battle_mod.battle:fight({ combat_count = 1 })
        check(res0 == false, "battle.fight returns false on legend")
        phase = 1
        local res1 = battle_mod.battle:fight({ combat_count = 1 })
        check(res1 == "EXP", "battle.fight returns EXP reward marker")
        rawset(cfg_mod.cfg, "set_win_size", saved_win)
        rpc_responder = function() return { ok = true } end
    end

    -- 6) mirror.road_to_mir detects previous clear bequest
    do
        rpc_responder = function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "find_element" and a.target == "mirror/claim_reward/clear_assets.png" then
                return { found = true, x = 100, y = 100 }
            end
            return { ok = true }
        end
        local m2 = mirror_mod.Mirror.new(defs.make_team_setting(nil), 1)
        check(m2:road_to_mir() == true and m2.bequest_from_the_previous_game == true, "road_to_mir detects bequest")
        rpc_responder = function() return { ok = true } end
    end

    -- 7) limbus_util UTF-8 / regex parity helpers
    check(util.has_word_ci("turn 1 start", "turn"), "has_word_ci positive")
    check(not util.has_word_ci("return 1", "turn"), "has_word_ci boundary")
    check(util.find_word_ws_word_ci("very  high", "very", "high", 1), "find_word_ws_word_ci positive")
    check(util.find_word_space_digits("Lv 42!", "lv") == "42", "find_word_space_digits")
    check(util.find_plus_digits("ATK ＋ 15") == "15", "find_plus_digits fullwidth")
    check_eq(util.find_digit_runs("a１2b34"), { "12", "34" }, "find_digit_runs unicode")
    check(util.to_ascii_digits("０１９") == "019", "to_ascii_digits")
    check(util.remove_unicode_spaces(" a\227\128\128b\tc ") == "abc", "remove_unicode_spaces")

    -- 8) find_language_text must not leak weights/entries keys for empty theme pack lists
    do
        rpc_calls = {}
        rpc_responder = function(op)
            if op == "find_language_text" then return { found = false } end
            return { ok = true }
        end
        auto_mod.Auto.find_language_text(
            { weights = { ["甲"] = 2 }, entries = { { "甲", 2 } } },
            { weights = {}, entries = {} },
            { 0, 0, 100, 100 }
        )
        auto_mod.Auto.find_language_text(
            { weights = { ["甲"] = 2 }, entries = {} },
            { weights = {}, entries = {} },
            { 0, 0, 100, 100 }
        )
        local c1, c2 = nil, nil
        for _, c in ipairs(rpc_calls) do
            if c.op == "find_language_text" then
                if c1 == nil then c1 = c.args else c2 = c.args end
            end
        end
        check(c1 ~= nil and util.deep_eq(c1.zh_pairs, { { "甲", 2 } }), "find_language_text sends zh_pairs")
        check(c1 ~= nil and c1.en_pairs == nil, "find_language_text omits en_pairs for empty theme list")
        check(c2 ~= nil and c2.zh_pairs == nil and c2.en_pairs == nil, "find_language_text omits pairs when entries empty")
        rpc_responder = function() return { ok = true } end
    end

    -- 9) neo_task_runner detects cancellation from rpc.call("cancelled")
    do
        local runner_mod = require("shared.runtime.neo_task_runner")
        rpc_responder = function(op)
            if op == "cancelled" then return { cancelled = true } end
            return { ok = true }
        end
        local t1 = runner_mod.make({ entry = function() return true end })
        t1.start("{}")
        check(t1.step() == 3, "neo_task_runner sees cancelled=true")

        local saved_rpc = _G.Auto._rpc
        _G.Auto._rpc = function(op)
            if op == "cancelled" then return -9, '{"cancelled":true}' end
            return 0, '{"ok":true}'
        end
        local t2 = runner_mod.make({ entry = function() return true end })
        t2.start("{}")
        check(t2.step() == 3, "neo_task_runner sees rc=-9 cancelled")
        _G.Auto._rpc = saved_rpc
        rpc_responder = function() return { ok = true } end
    end

    -- 10) rpc.base_sleep does not recurse when Auto.sleep is missing or points to rpc.sleep/base_sleep
    do
        local rpc_mod = require("shared.runtime.limbus_auto.rpc")
        local saved_sleep = _G.Auto.sleep
        local sleep_ms_calls = 0
        rpc_responder = function(op)
            if op == "sleep_ms" then sleep_ms_calls = sleep_ms_calls + 1 end
            return { ok = true }
        end
        _G.Auto.sleep = nil
        rpc_mod.base_sleep(0.01)
        _G.Auto.sleep = rpc_mod.sleep
        rpc_mod.base_sleep(0.01)
        _G.Auto.sleep = rpc_mod.base_sleep
        rpc_mod.base_sleep(0.01)
        _G.Auto.sleep = saved_sleep
        rpc_responder = function() return { ok = true } end
        check(sleep_ms_calls == 3, "rpc.base_sleep falls back to sleep_ms without recursion")
    end

    -- 11) Shop: aggressive_also_enhance only skips enhance when explicitly false
    do
        local function run_shop_case(flag)
            local enhanced = false
            local ts = defs.make_team_setting({
                shop_strategy = 2,
                do_not_heal = true,
                do_not_sell = true,
                do_not_buy = true,
                do_not_fuse = true,
                do_not_enhance = false,
            })
            ts.aggressive_also_enhance = flag
            local s = in_shop.Shop.new(ts)
            s.enhance_gifts = function() enhanced = true end
            rpc_responder = function(op, a)
                if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
                if op == "find_element" and a.target == "mirror/road_in_mir/legend_assets.png" then
                    return { found = true, x = 50, y = 50 }
                end
                return { ok = true }
            end
            s:in_shop(1)
            rpc_responder = function() return { ok = true } end
            return enhanced
        end
        check(run_shop_case(nil) == true, "shop aggressive_also_enhance=nil still enhances")
        check(run_shop_case(false) == false, "shop aggressive_also_enhance=false skips enhance")
    end

    -- 12) uncropped img handle size/width/height/copy/crop must not hit img_mt.crop method
    do
        rpc_responder = function(op)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "screen_size" then return { ok = true, w = 1920, h = 1080 } end
            return { ok = true }
        end
        local sc = auto_mod.Auto.screen_img()
        check_eq(sc.size, { 1920, 1080 }, "uncropped img.size")
        check(sc.width == 1920 and sc.height == 1080, "uncropped img.width/height")
        check_eq(sc:copy().size, { 1920, 1080 }, "uncropped img:copy().size")
        check_eq(sc:convert("L").size, { 1920, 1080 }, "uncropped img:convert().size")
        check_eq(sc:crop({ 10, 20, 110, 70 }).size, { 100, 50 }, "cropped img:crop().size")
        rpc_responder = function() return { ok = true } end
    end

    -- 13) skilled-user speed defaults + shop home skip + disabled power_up_confirm early exit
    do
        check(defs.cfg.screenshot_interval == 0.20, "default screenshot_interval=0.20")
        check(defs.cfg.mouse_action_interval == 0.06, "default mouse_action_interval=0.06")
        check(defs.cfg.mouse_down_duration == 0.13, "default mouse_down_duration=0.13")

        local blank_clicks = 0
        local return_clicks = 0
        local ts = defs.make_team_setting({
            do_not_heal = true,
            do_not_sell = true,
            do_not_buy = true,
            do_not_fuse = true,
            do_not_enhance = true,
        })
        local s = in_shop.Shop.new(ts)
        rpc_responder = function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "mouse_click_blank" then blank_clicks = blank_clicks + 1; return { ok = true } end
            if op == "click_element" and a.target == "mirror/shop/return_assets.png" then
                return_clicks = return_clicks + 1
                return { ok = true, clicked = false }
            end
            if op == "find_element" and (a.target == "mirror/shop/shop_coins_assets.png" or a.target == "mirror/road_in_mir/legend_assets.png") then
                return { found = true, x = 50, y = 50 }
            end
            return { ok = true }
        end
        s:in_shop(1)
        check(blank_clicks == 0 and return_clicks == 0, "shop skips blank/return when already on shop home")

        local power_checks = 0
        rpc_responder = function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "find_element" and a.target == "mirror/shop/power_up_confirm_assets.png" then
                power_checks = power_checks + 1
                if (tonumber(a.threshold) or 0.8) <= 0.65 then
                    return { found = true, x = 1200, y = 900 }
                end
                return { found = false }
            end
            return { ok = true, clicked = false }
        end
        local ok_pu = s:ego_gift_to_power_up()
        check(ok_pu == false and power_checks < 10, "ego_gift_to_power_up exits early on dimmed confirm")

        -- single-digit coin OCR fallback to rec-only when det+rec misses
        rpc_responder = function(op)
            if op == "get_bbox" then return { found = true, bbox = { 100, 100, 200, 140 } } end
            if op == "get_text_from_screenshot" then return { ok = true, items = {} } end
            if op == "ocr_rec_text" then return { ok = true, text = "1" } end
            return { ok = true }
        end
        check(s:_get_cost(false) == 1, "cost rec-only fallback parses single digit 1")

        -- single-digit '0' tight-left crop fallback when full-box rec returns empty
        local seen_full_w = nil
        local seen_tight_w = nil
        rpc_responder = function(op, a)
            if op == "get_bbox" then return { found = true, bbox = { 856, 170, 987, 241 } } end
            if op == "get_text_from_screenshot" then return { ok = true, items = {} } end
            if op == "ocr_rec_text" then
                local c = a and a.crop
                local cw = c and (c[3] - c[1]) or 0
                if seen_full_w == nil then
                    seen_full_w = cw
                    return { ok = true, text = "" }
                end
                seen_tight_w = cw
                return { ok = true, text = "0" }
            end
            return { ok = true }
        end
        check(s:_get_cost(false) == 0 and seen_tight_w ~= nil and seen_full_w ~= nil and seen_tight_w < seen_full_w * 0.5,
            "cost tight-left rec fallback parses single digit 0")

        -- sell_gifts resets aggressive model back to clam and caps stuck sell_gift_confirm clicks
        local models_seen = {}
        local sell_confirm_hits = 0
        rpc_responder = function(op, a)
            if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
            if op == "set_model" then models_seen[#models_seen + 1] = a.model; return { ok = true } end
            if op == "click_element" and a.target == "mirror/shop/sell_gift_confirm_assets.png" then
                sell_confirm_hits = sell_confirm_hits + 1
                check(a.model == "clam", "sell_gift_confirm uses clam model")
                return { ok = true, clicked = true }
            end
            return { ok = true, clicked = false }
        end
        auto_mod.Auto.set_model("aggressive")
        models_seen = {}
        s:sell_gifts()
        check(sell_confirm_hits == 6, "sell_gifts breaks after 5 stuck confirm retries, got=" .. tostring(sell_confirm_hits))
        check(models_seen[1] == "clam", "sell_gifts resets model to clam")
        rpc_responder = function() return { ok = true } end
    end

    -- 14) mirror & daily stats instrumentation payload shape, dense floors, defeated reset
    do
        local mirror_mod = require("shared.mirror.mirror")
        local ts = defs.make_team_setting({ team_system = 0, team_number = 2 })
        local m = mirror_mod.Mirror.new(ts, 2)
        m.start_time = 1000
        m.battle_total_time = 180
        m.battle_count = 3
        m.event_total_time = 20
        m.event_times = 2
        m.shop_total_time = 40
        m.shop_count = 2
        m.find_road_total_time = 15
        m.pass_coins = 45
        m.floor = 2
        m.current_floor_start_time = 1100
        m.current_floor_time_complete = true
        m.current_floor_pack = "钉与锤"
        m.current_floor_shop_s = 18
        m:_log_floor_time(1300, 1)
        local p_empty = m:_build_stat_payload("cleared", false, 300, 0)
        check(p_empty.kind == "mirror" and p_empty.status == "cleared", "stat payload kind/status")
        check(p_empty.complete == false, "stat payload complete=false")
        check(p_empty.team_number == 2 and p_empty.pass_coins == 45, "stat payload team_number/pass_coins")
        check(p_empty.other_s == 45, "stat payload other_s=300-255")
        check(type(p_empty.floors) == "table" and #p_empty.floors == 1 and p_empty.floors[1].pack == "钉与锤", "stat payload dense floors")
        check(p_empty.floors[1].shop_s == 18 and p_empty.floors[1].total_s == 200, "stat payload floor shop_s/total_s")

        local recorded = {}
        rpc_responder = function(op, a)
            if op == "record_stat" then recorded[#recorded + 1] = a; return { ok = true, id = 1 } end
            if op == "stat_progress" then return { ok = true } end
            if op == "click_element" and a.target == "mirror/road_in_mir/towindow&forfeit_confirm_assets.png" then
                return { ok = true, clicked = true }
            end
            return { ok = true, clicked = false }
        end
        m.current_floor_start_time = 1300
        m.current_floor_time_complete = true
        m.floor = 2
        m:re_start()
        check(#recorded == 1, "re_start emits defeated stat record")
        check(recorded[1].status == "defeated" and recorded[1].complete == false and recorded[1].fail_floor == 2, "defeated stat flags")
        check(recorded[1].floors[2] ~= nil and recorded[1].floors[2].complete == false, "defeated floor marked incomplete")
        check(m.battle_total_time == 0 and m.shop_count == 0 and m.battle_count == 0 and m.pass_coins == nil, "re_start resets stat accumulators")

        local empty_m = mirror_mod.Mirror.new(ts, 2)
        local p_no_floors = empty_m:_build_stat_payload("cleared", false, 10, 0)
        check(p_no_floors.floors == nil, "empty floors omitted from payload")
        rpc_responder = function() return { ok = true } end
    end

    -- 15) battle strategies, double-P auto mode, defeat_limit, and observe aliases
    do
        local strat_mod = require("shared.battle.strategies")
        local ids = strat_mod.list_ids()
        check(#ids == 8, "strategies count == 8, got=" .. tostring(#ids))

        local solo_cfg = strat_mod.resolve({ strategy_id = "ryoshu_pseudo_solo" })
        check(solo_cfg.defense_for_solo == true and solo_cfg.dynamic_survivor_detection == true and solo_cfg.defeat_limit == 1 and solo_cfg.use_damage_p == false, "resolve ryoshu_pseudo_solo")
        local solo_no_cv = strat_mod.resolve({ strategy_id = "ryoshu_pseudo_solo", dynamic_survivor_detection = false })
        check(solo_no_cv.defense_for_solo == true and solo_no_cv.dynamic_survivor_detection == false, "dynamic_survivor_detection can be turned off")

        local dmg_cfg = strat_mod.resolve({ strategy_id = "fast_damage_p" })
        check(dmg_cfg.use_damage_p == true and dmg_cfg.dynamic_survivor_detection == false and dmg_cfg.defeat_limit == 5, "resolve fast_damage_p disables survivor detection")

        local split_cfg = strat_mod.resolve({ strategy_id = "opening_defense_split" })
        check(split_cfg.normal_defense_turns == 1 and split_cfg.focused_defense_turns == 2 and split_cfg.defeat_limit == 1, "resolve opening_defense_split")
        check(strat_mod.should_split_defend(1, false, 1, 2) == true, "split defend normal T1")
        check(strat_mod.should_split_defend(2, false, 1, 2) == false, "split defend normal T2 off")
        check(strat_mod.should_split_defend(2, true, 1, 2) == true, "split defend focused T2 on")
        check(strat_mod.should_split_defend(3, true, 1, 2) == false, "split defend focused T3 off")

        local ts_override = {}
        strat_mod.apply_to_team_setting(ts_override, "fast_damage_p", { use_damage_p = false, defeat_limit = 1 })
        check(ts_override.use_damage_p == false and ts_override.defeat_limit == 1, "apply_to_team_setting explicit false override")

        local battle_mod = require("shared.battle.battle")
        battle_mod.battle.fail_times = 1
        check(battle_mod.battle:reached_defeat_limit(nil, 1) == true, "defeat_limit=1 triggers on 1 fail")
        check(battle_mod.battle:reached_defeat_limit(nil, 5) == false, "defeat_limit=5 ignores 1 fail")
        battle_mod.battle.fail_times = 0

        local op_mod = require("shared.battle.battle_parts.operation")
        rpc_calls = {}
        op_mod._press_auto_p(false)
        local p_single = 0
        for _, c in ipairs(rpc_calls) do
            if c.op == "key_press" and c.args.key == "p" then p_single = p_single + 1 end
        end
        check(p_single == 1, "press_auto_p(false) presses p once, got=" .. tostring(p_single))

        rpc_calls = {}
        op_mod._press_auto_p(true)
        local p_double = 0
        for _, c in ipairs(rpc_calls) do
            if c.op == "key_press" and c.args.key == "p" then p_double = p_double + 1 end
        end
        check(p_double == 2, "press_auto_p(true) presses p twice, got=" .. tostring(p_double))

        local obs_mod = require("shared.mirror.observe")
        local c1, e1 = obs_mod.resolve_observe_gift_coord("spiderweb_entangled_in_red")
        check(c1 == "general_3_4_8" and e1 == nil, "observe alias spiderweb_entangled_in_red")
        local c2, e2 = obs_mod.resolve_observe_gift_coord("赤红纠缠的蜘蛛巢")
        check(c2 == "general_3_4_8" and e2 == nil, "observe alias zh spiderweb")
        local c3, e3 = obs_mod.resolve_observe_gift_coord("stone_tomb")
        check(c3 == nil and e3 == "pending_calibration", "observe unverified stone_tomb skips")
        local c4, e4 = obs_mod.resolve_observe_gift_coord("general_3_4_8")
        check(c4 == "general_3_4_8" and e4 == nil, "observe raw coord passthrough")
        local c5, e5 = obs_mod.resolve_observe_gift_coord("no_such_gift")
        check(c5 == nil and e5 == "unknown_alias", "observe unknown alias")

        -- pseudo_solo dynamic survivor counting & defense budgeting
        local ps = require("shared.battle.pseudo_solo")
        check(ps.count_selected_sinners({ 0, 1, 2, 0, 3, 0, 0, 4, 0, 5, 6, 7 }) == 7, "count_selected_sinners 7")
        check(ps.has_spiderweb_observe_gift(true, { "spiderweb_entangled_in_red" }) == true, "has_spiderweb true")
        check(ps.has_spiderweb_observe_gift(false, { "spiderweb_entangled_in_red" }) == false, "has_spiderweb disabled")
        check(ps.has_spiderweb_observe_gift(true, { "stone_tomb" }) == false, "has_spiderweb other gift")

        local p1, k1 = ps.parse_team_page_text("2 / 4", 7)
        check(p1 == 2 and k1 == "slash", "parse_team_page_text '2 / 4'")
        local p2, k2 = ps.parse_team_page_text("1/3", 7)
        check(p2 == 1 and k2 == "slash", "parse_team_page_text '1/3'")
        local p3, k3 = ps.parse_team_page_text("7", 7)
        check(p3 == 7 and k3 == "bare", "parse_team_page_text '7'")
        local p4, k4 = ps.parse_team_page_text("3in", 7)
        check(p4 == nil and k4 == "no_match", "parse_team_page_text rejects '3in'")
        local p5, k5 = ps.parse_team_page_text("backup 2/4", 7)
        check(p5 == nil and k5 == "deployment_hint", "parse_team_page_text rejects backup")
        local p6, k6 = ps.parse_team_page_text("10/9", 12)
        check(p6 == nil and k6 == "invalid_fraction", "parse_team_page_text rejects 10/9")
        local p7, k7 = ps.parse_team_page_text("123/4", 12)
        check(p7 == nil and k7 == "invalid_fraction", "parse_team_page_text rejects 123/4")

        local ledger = ps.SurvivorLedger.new(1, { "team_page_asset", "team_page_ocr" })
        local l1 = ledger:record(5, "team_page_ocr")
        check(l1.accepted and l1.changed and l1.confirmed == 5, "ledger confirms initial 5")
        local l2 = ledger:record(6, "team_page_ocr")
        check(not l2.accepted and l2.reason == "impossible_increase" and l2.confirmed == 5, "ledger rejects increase 6")
        local l3 = ledger:record(2, "battle_portrait")
        check(l3.confirmed == 5 and l3.reason == "decrease_needs_authoritative_source", "ledger ignores non-auth decrease")
        local l4 = ledger:record(2, "team_page_asset")
        check(l4.accepted and l4.changed and l4.confirmed == 2, "ledger accepts auth decrease 2")

        -- Method 1: team-page authoritative state
        local orig_ocr_items = {}
        rpc_responder = function(op, a)
            if op == "find_element" then
                if type(a.target) == "string" and a.target:find("sinner_live_assets", 1, true) then
                    return { found = false }
                end
                return { found = false }
            end
            if op == "get_bbox" then return { ok = true, bbox = { 2300, 1000, 2480, 1120 } } end
            if op == "get_text_from_screenshot" then return { ok = true, items = orig_ocr_items } end
            return { ok = true }
        end
        local base1 = battle_mod.DefenseForSoloState.new(5)
        local obs1 = ps.BattleRosterObserver.new(7, true)
        local dyn1 = ps.PseudoSoloDefenseState.new(base1, obs1)
        orig_ocr_items = { "4 / 7" }
        check(dyn1:observe_team_page(2) == true, "dyn1 observe_team_page floor 2")
        check(dyn1:live_count() == 4 and dyn1.remaining_turns == 3, "dyn1 budget X-1=3")
        dyn1:begin_battle()
        check(dyn1:should_defend() == true and dyn1.remaining_turns == 3, "dyn1 should_defend true")
        dyn1:consume_turn()
        check(dyn1.remaining_turns == 2, "dyn1 consume_turn -> 2")
        orig_ocr_items = { "6 / 7" }
        check(dyn1:observe_team_page(3) == false and dyn1:live_count() == 4, "dyn1 ledger ignores jump 4->6")
        orig_ocr_items = { "1 / 7" }
        check(dyn1:observe_team_page(4) == true and dyn1:live_count() == 1 and dyn1.remaining_turns == 0, "dyn1 stops at 1 survivor")
        check(dyn1:should_defend() == false, "dyn1 no defense when 1 left")
        dyn1:reset_for_run()
        check(dyn1:live_count() == nil and dyn1.remaining_turns == 5, "dyn1 reset_for_run clears ledger")

        -- Method 2: BattleRosterObserver 2-sample center-tolerance stability lock
        local sample_seq = {
            { live_count = 3, width = 1920, centers = { 500, 700, 900 } },
            { live_count = 2, width = 1920, centers = { 500, 900 } },
            { live_count = 2, width = 1920, centers = { 505, 895 } },
        }
        local sample_idx = 0
        rpc_responder = function(op, a)
            if op == "count_battle_live_portraits" then
                sample_idx = sample_idx + 1
                local s = sample_seq[sample_idx] or sample_seq[#sample_seq]
                return { ok = true, live_count = s.live_count, color = "blue", reason = "ok", width = s.width, height = 1080, blue_ratio = 0.0, centers = s.centers }
            end
            return { ok = true }
        end
        local base2 = battle_mod.DefenseForSoloState.new(5)
        local obs2 = ps.BattleRosterObserver.new(7, false)
        local dyn2 = ps.PseudoSoloDefenseState.new(base2, obs2)
        dyn2:begin_battle()
        check(dyn2:should_defend() == true and dyn2.battle_live_count == 2 and dyn2.remaining_turns == 1, "dyn2 locks 2 survivors after 2 stable samples -> 1 defense turn")
        check(sample_idx == 3, "dyn2 stopped sampling on match #3, got=" .. tostring(sample_idx))

        -- Center mismatch (>1% of 1920 = 19.2px) prevents premature lock
        sample_seq = {
            { live_count = 2, width = 1920, centers = { 500, 900 } },
            { live_count = 2, width = 1920, centers = { 500, 960 } },
        }
        sample_idx = 0
        rpc_responder = function(op, a)
            if op == "count_battle_live_portraits" then
                sample_idx = sample_idx + 1
                local s = sample_seq[((sample_idx - 1) % #sample_seq) + 1]
                return { ok = true, live_count = s.live_count, color = "blue", reason = "ok", width = s.width, height = 1080, blue_ratio = 0.0, centers = s.centers }
            end
            return { ok = true }
        end
        obs2:begin_battle()
        check(obs2:read_battle_live_count() == nil, "obs2 rejects unstable center jitter")

        -- Dynamic operation.lua defers cleanly when anchors are missing
        local fake_now = 100.0
        local orig_now = auto_mod.Auto.now_s
        auto_mod.Auto.now_s = function() return fake_now end
        rpc_responder = function(op, a)
            if op == "screenshot" then
                fake_now = fake_now + 1.2
                return { ok = true, w = 1920, h = 1080 }
            end
            if op == "find_element" then return { found = false } end
            return { ok = true }
        end
        rpc_calls = {}
        local fake_battle = setmetatable({ use_damage_p = false, defense_all_time = false, mouse_click_rate = false }, { __index = battle_mod.Battle })
        local lim_ok, deferred = op_mod.battle_operation(fake_battle, {
            first_turn = true,
            turn_index = 1,
            defense_for_solo_state = dyn1,
            defense_for_solo_used_this_turn = false,
            anchor_wait_s = 1.0,
        })
        auto_mod.Auto.now_s = orig_now
        local pressed_p = false
        for _, c in ipairs(rpc_calls) do
            if c.op == "key_press" and c.args.key == "p" then pressed_p = true end
        end
        check(lim_ok == false and deferred == true and not pressed_p, "operation defers without pressing P when anchors missing")

        -- P0/P1/P2: per-turn anchor slot classification + monotonic solo lock + ocr_canvas t35
        local ocr_canvas_calls = 0
        rpc_responder = function(op, a)
            if op == "ocr_canvas" then
                ocr_canvas_calls = ocr_canvas_calls + 1
                if a.threshold == 35 then return { ok = true, txts = { "3 / 7" } } end
                return { ok = true, txts = {} }
            end
            if op == "get_bbox" then return { ok = true, bbox = { 2300, 1000, 2480, 1120 } } end
            return { ok = true }
        end
        local base3 = battle_mod.DefenseForSoloState.new(5)
        local obs3 = ps.BattleRosterObserver.new(7, true)
        local dyn3 = ps.PseudoSoloDefenseState.new(base3, obs3)
        check(dyn3:observe_team_page(1) == true and dyn3:live_count() == 3 and ocr_canvas_calls >= 1, "team page uses ocr_canvas t35")

        local slot_geo = { centers = { 668, 790, 911, 1033, 1154 }, center_y = 995.5, source = "gear" }
        local slot_res_seq = {
            { live_count = 2, slot_count = 5, extra_count = 3, unknown_count = 0, reason = "ok",
              slots = {
                  { kind = "alive", hp_org = 523, sp_wh = 158 },
                  { kind = "empty_extra", hp_org = 52, sp_wh = 0 },
                  { kind = "empty_extra", hp_org = 50, sp_wh = 0 },
                  { kind = "alive", hp_org = 375, sp_wh = 156 },
                  { kind = "empty_extra", hp_org = 0, sp_wh = 0 },
              } },
            { live_count = 2, slot_count = 5, extra_count = 3, unknown_count = 0, reason = "ok", slots = {} },
        }
        local slot_call = 0
        rpc_responder = function(op, a)
            if op == "classify_battle_slots" then
                slot_call = slot_call + 1
                return slot_res_seq[((slot_call - 1) % #slot_res_seq) + 1]
            end
            return { ok = true }
        end
        dyn3:begin_battle()
        check(dyn3:should_defend(slot_geo) == true and dyn3.battle_live_count == 2 and dyn3.remaining_turns == 1, "slot classifier defends when 2 alive")
        check(dyn3.last_decision_source == "battle_slots(gear)", "slot decision source recorded")

        -- Transition to 1 survivor with 4 dark empty extra slots -> stops immediately AND locks run cache
        slot_res_seq = {
            { live_count = 1, slot_count = 5, extra_count = 4, unknown_count = 0, reason = "ok", slots = {} },
        }
        slot_call = 0
        check(dyn3:should_defend(slot_geo) == false and dyn3.battle_live_count == 1 and dyn3.stop_confirmed == true, "slot classifier stops immediately at 1 survivor")
        check(obs3:run_live_count() == 1, "no_revive run cache locked at 1 after confirmed solo slots")
        -- Even next battle skips defending immediately from cache
        dyn3:begin_battle()
        slot_call = 0
        check(dyn3:should_defend(slot_geo) == false and slot_call == 0, "locked solo skips slot RPC on next battle")
        slot_call = 0
        rpc_responder = function(op, a)
            if op == "ocr_canvas" or op == "get_text_from_screenshot" then slot_call = slot_call + 1 end
            if op == "find_element" and type(a.target) == "string" and a.target:find("sinner_live_assets", 1, true) then
                slot_call = slot_call + 1
            end
            return { ok = true, found = false }
        end
        check(dyn3:observe_team_page(2) == true and slot_call == 0, "observe_team_page skips OCR once run cache locked at 1")
        dyn3:reset_for_run()
        check(dyn3.team_page_cache_skip_logged == false and obs3:run_live_count() == nil, "reset_for_run clears team page cache skip")

        -- Duplicate action slots of one survivor must count as a single living Sinner.
        do
            local base4 = battle_mod.DefenseForSoloState.new(5)
            local obs4 = ps.BattleRosterObserver.new(7, true)
            local dyn4 = ps.PseudoSoloDefenseState.new(base4, obs4)
            local slot_multi = {
                { live_count = 3, unique_alive = 2, slot_count = 3, extra_count = 0, unknown_count = 0, reason = "ok", slots = {} },
                { live_count = 3, unique_alive = 2, slot_count = 3, extra_count = 0, unknown_count = 0, reason = "ok", slots = {} },
            }
            local slot_multi_idx = 0
            rpc_responder = function(op, a)
                if op == "classify_battle_slots" then
                    slot_multi_idx = slot_multi_idx + 1
                    return slot_multi[((slot_multi_idx - 1) % #slot_multi) + 1]
                end
                return { ok = true }
            end
            check(dyn4:should_defend(slot_geo) == true and dyn4.battle_live_count == 2, "duplicate slots: 2 unique alive -> still defend")
            local slot_solo_dup = {
                { live_count = 2, unique_alive = 1, slot_count = 3, extra_count = 1, unknown_count = 0, reason = "ok", slots = {} },
                { live_count = 2, unique_alive = 1, slot_count = 3, extra_count = 1, unknown_count = 0, reason = "ok", slots = {} },
            }
            slot_multi_idx = 0
            rpc_responder = function(op, a)
                if op == "classify_battle_slots" then
                    slot_multi_idx = slot_multi_idx + 1
                    return slot_solo_dup[((slot_multi_idx - 1) % #slot_solo_dup) + 1]
                end
                return { ok = true }
            end
            check(dyn4:should_defend(slot_geo) == false and dyn4.battle_live_count == 1 and dyn4.stop_confirmed == true, "duplicate slots: 1 unique alive with empty extra -> stop defend")
            check(obs4:run_live_count() == 1, "duplicate slots: solo locks run cache")
        end

        -- Lua fallback grouping works when Zig binary lacks unique_alive field.
        do
            local base6 = battle_mod.DefenseForSoloState.new(5)
            local obs6 = ps.BattleRosterObserver.new(7, true)
            local dyn6 = ps.PseudoSoloDefenseState.new(base6, obs6)
            local same_slots = {
                slots = {
                    { kind = "alive", hp_org = 523, hp_hi = 200, sp_wh = 158, mean_sat = 0.55, luma_std = 60 },
                    { kind = "alive", hp_org = 525, hp_hi = 198, sp_wh = 160, mean_sat = 0.54, luma_std = 61 },
                    { kind = "empty_extra", hp_org = 0, hp_hi = 0, sp_wh = 0, mean_sat = 0.2, luma_std = 10 },
                },
            }
            local resp6 = {
                live_count = 2, slot_count = 3, extra_count = 1, unknown_count = 0, reason = "ok", slots = same_slots.slots,
            }
            rpc_responder = function(op, a)
                if op == "classify_battle_slots" then return resp6 end
                return { ok = true }
            end
            check(dyn6:should_defend(slot_geo) == false and dyn6.last_decision_source == "battle_slots(gear)", "fallback slot grouping treats duplicate action slots as solo")
        end

        -- Fallback defense cap when slot geometry is unavailable for too many turns.
        do
            local base5 = battle_mod.DefenseForSoloState.new(5)
            local obs5 = ps.BattleRosterObserver.new(7, true)
            local dyn5 = ps.PseudoSoloDefenseState.new(base5, obs5)
            dyn5.max_defense_turns = 3
            obs5:enable_run_cache()
            obs5:_record_run_count(7, "team_page_ocr")
            dyn5:begin_battle()
            local defended_turns = 0
            for _ = 1, 3 do
                if dyn5:should_defend(nil) then
                    dyn5:consume_turn()
                    defended_turns = defended_turns + 1
                end
            end
            check(defended_turns == 3, "fallback cap allows 3 defense turns, got=" .. tostring(defended_turns))
            check(dyn5:should_defend(nil) == false and dyn5.last_decision_source == "fallback_cap", "fallback cap stops defending after limit")
        end

        -- Slot summary formatting sanity
        local sum_txt = ps.format_slot_summary({
            live_count = 2, slot_count = 2, extra_count = 0, unknown_count = 0, reason = "ok",
            slots = { { kind = "alive", hp_org = 400, sp_wh = 150 }, { kind = "empty_extra", hp_org = 10, sp_wh = 0 } },
        })
        check(string.find(sum_txt, "A:400/150", 1, true) ~= nil and string.find(sum_txt, "E:10/0", 1, true) ~= nil, "format_slot_summary includes slot tags")

        local patched_zh = stp._apply_pack_overrides({ weights = { ["地狱鸡"] = 1, ["落泪"] = 0, ["钉与锤"] = 0 }, entries = {} }, stp.FAST_NORMAL_PACK_OVERRIDES_ZH)
        check(patched_zh.weights["地狱鸡"] == 3 and patched_zh.weights["落泪"] == -4 and patched_zh.weights["无慈悲"] == -5, "fast normal pack overrides applied")
        check(patched_zh.entries[1][1] == "地狱鸡" and patched_zh.entries[1][2] == 3, "fast normal pack entries sorted desc")
        check(stp._should_select_immediately(2, 1) == true and stp._should_select_immediately(1, 1) == true, "theme pack immediate select for preferred weight")
        check(stp._should_select_immediately(0, 1) == true and stp._should_select_immediately(-4, 1) == true, "theme pack immediate select when all candidates <=0")
        check(stp._should_select_immediately(-5, 1) == false and stp._should_select_immediately(-8, 1) == false, "theme pack refreshes when all candidates are severe traps <=-5")
        check(stp._should_select_immediately(1, 2) == false, "theme pack keeps refresh when positive weight below custom threshold")
        do
            local cfg_def = require("shared.runtime.cfg_defaults")
            check(cfg_def._zh_normal["魅惑"] == -5 and cfg_def._zh_normal["仿徨"] == -5 and cfg_def._zh_normal["猜疑"] == -5, "cfg_defaults maps 魅惑/仿徨/猜疑 to -5")
            check(cfg_def._zh_normal["切琢"] == -5 and cfg_def._zh_normal["琢春"] == -5, "cfg_defaults marks 切琢/琢春 as -5 refreshable traps")
        end

        -- get_floor title OCR fast path
        local gf = require("shared.mirror.get_floor")
        check(gf.parse_floor_title("选择1层主题卡包") == 1, "parse_floor_title zh 1")
        check(gf.parse_floor_title("選擇12層主題卡包") == 12, "parse_floor_title cht 12")
        check(gf.parse_floor_title("Choose Floor 3 Theme Pack") == 3, "parse_floor_title en 3")
        check(gf.parse_floor_title("16层") == nil, "parse_floor_title rejects >15")
        rpc_calls = {}
        rpc_responder = function(op, a)
            if op == "ocr_canvas" then return { ok = true, txts = { "选择4层主题卡包" } } end
            return { ok = true }
        end
        local gf_hit = gf.get_floor(3, "mirror/theme_pack/theme_pack_setting_assets.png")
        local clicked_setting = false
        for _, c in ipairs(rpc_calls) do
            if c.op == "mouse_click" or c.op == "mouse_action_with_pos" then clicked_setting = true end
        end
        check(gf_hit == 4 and not clicked_setting, "get_floor theme pack uses title OCR with zero clicks")

        -- Full route/shop/skill/starlight coverage tests
        local rd = require("shared.mirror.routes_data")
        local r15_prot = rd.get_protected_gifts("hos_ryoshu_solo_route", 12)
        check(#r15_prot >= 1 and r15_prot[1].id == "mid_range_k_corp_ampule", "routes_data 15F protected gift")
        local rburn_rec = rd.get_active_fusion_recipes("burn_glimpse_route", 2)
        check(#rburn_rec >= 1, "routes_data burn_glimpse_route fusion recipe active")
        do
            local r4p = rd.get_floor_packs("haute_couture_charge_tremor_route", 2)
            check(#r4p > 0 and r4p[1] == "chick", "routes_data charge-tremor F2 picks Hell's Chicken")
            local r4p15 = rd.get_floor_packs("haute_couture_charge_tremor_15f_route", 8)
            local has_time = false
            local has_creed = false
            for _, p in ipairs(r4p15) do
                if p == "时间杀人" then has_time = true end
                if p == "保存的" then has_creed = true end
            end
            check(has_time and has_creed, "routes_data charge-tremor 15F F8 includes Time-killing and Creed of Preservation")
            local r4gifts = rd.get_protected_gifts("haute_couture_charge_tremor_15f_route", 8)
            check(#r4gifts >= 1 and r4gifts[1].id == "downpour", "routes_data charge-tremor 15F protects Downpour")
        end
        local ov_zh_b, ov_en_b = stp._build_route_pack_overrides("burn_glimpse_route", 2)
        check(ov_zh_b ~= nil and (ov_zh_b["地狱鸡"] or 0) >= 2, "route pack overrides work for burn_glimpse_route F2")
        local ov_zh_r, ov_en_r = stp._build_route_pack_overrides("hos_ryoshu_solo_normal_route", 1)
        check(ov_zh_r ~= nil and ov_zh_r["地狱鸡"] == 3 and ov_zh_r["无慈悲"] == -5 and ov_zh_r["宅邸"] == -3 and ov_en_r.dregs == -3, "ryoshu route keeps slow penalties and avoids manor/dregs")

        do
            -- Ensure _log_floor_time keeps complete F5 record over incomplete fallback
            local mc = require("shared.mirror.core")
            local fm = {
                current_floor_start_time = 100,
                current_floor_time_complete = true,
                current_floor_pack = "某个世界",
                current_floor_shop_s = 0,
                floor_records = {},
                floors_cleared = 0,
            }
            mc.Mirror._log_floor_time(fm, 450, 5)
            check(fm.floor_records[5].total_s == 350 and fm.floor_records[5].complete == true, "_log_floor_time records complete F5")
            fm.current_floor_start_time = 0
            fm.current_floor_time_complete = false
            mc.Mirror._log_floor_time(fm, 1996, 5)
            check(fm.floor_records[5].total_s == 350 and fm.floor_records[5].complete == true, "_log_floor_time does not overwrite complete floor with incomplete fallback")

            -- Telemetry phase breakdown & summary reset
            local tm = setmetatable({
                floor = 5,
                floors_cleared = 5,
                pass_coins = 30,
                current_floor_pack = "遗忘",
                current_floor_shop_s = 12.5,
                current_floor_start_time = 100,
                current_floor_time_complete = true,
                battle_total_time = 600,
                battle_count = 6,
                battle_turns_total = 18,
                find_road_total_time = 50,
                event_total_time = 20,
                event_times = 3,
                shop_total_time = 30,
                shop_count = 2,
                main_loop_miss_count = 4,
                _road_stats = { calls = 10, planned = 9, fallback = 1, bus_miss = 0, left_timeout = 0, reclicks = 1, wait_s = 14.2 },
            }, { __index = mc.Mirror })
            mc.Mirror._add_phase_time(tm, "prep", 18.0, 0)
            mc.Mirror._add_phase_time(tm, "pack", 6.5, 1)
            mc.Mirror._add_phase_time(tm, "form", 11.2, 1)
            mc.Mirror._add_phase_time(tm, "load", 8.4, 2)
            mc.Mirror._add_phase_time(tm, "gift", 9.0, 2)
            mc.Mirror._add_phase_time(tm, "card", 3.3, 1)
            mc.Mirror._add_phase_time(tm, "claim", 15.0, 1)
            mc.Mirror._add_phase_time(tm, "r2m", 4.0, 1)
            check(tm._phase_s.pack == 6.5 and tm._phase_n.gift == 2 and tm._floor_phase_s.form == 11.2 and tm._phase_s.load == 8.4 and tm._phase_n.load == 2, "telemetry _add_phase_time tracks run and floor buckets")
            mc.Mirror._log_floor_time(tm, 400, 5)
            mc.Mirror._log_run_summary(tm, "cleared", 800, 0)
            mc.Mirror._reset_telemetry(tm)
            check(next(tm._phase_s) == nil and tm.battle_turns_total == 0 and tm._road_stats.calls == 0 and tm.main_loop_miss_count == 0, "telemetry _reset_telemetry clears all counters")
        end

        local shop_core = require("shared.mirror.in_shop.core")
        require("shared.mirror.in_shop.skill")
        local shop_default = shop_core.Shop.new({ team_system = 4, shop_strategy = 2 })
        check(shop_default.allow_starlight_fuse == false and shop_default.fuse_aggressive_switch == true, "aggressive fuse does not burn starlight by default")
        local shop_allow = shop_core.Shop.new({ team_system = 4, shop_strategy = 2, shop_allow_starlight_fuse = true })
        check(shop_allow.allow_starlight_fuse == true, "allow_starlight_fuse opt-in works")

        local plan = shop_core.Shop._parse_skill_plan("1/1/4")
        check(plan ~= nil and plan.s1 == 1 and plan.s2 == 1 and plan.s3 == 4, "parse_skill_plan 1/1/4")
        local m1 = shop_core.Shop._pick_modes_for_plan(plan, { s1 = 3, s2 = 2, s3 = 1 })
        check(m1[1] == 1 and m1[2] == 0, "pick_modes_for_plan wants S1->S3 and S2->S3")
        local m_done = shop_core.Shop._pick_modes_for_plan(plan, { s1 = 1, s2 = 1, s3 = 4 })
        check(#m_done == 0, "pick_modes_for_plan stops when 1/1/4 satisfied")

        local prep = require("shared.mirror.prepare")
        local t0, b0, o0, down0 = prep.resolve_starlight_tier(50, true, { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 })
        check(t0 == "zero" and o0 == false and down0 == true and b0[3] == 0, "starlight_auto_tier zero downgrades solo")
        local t1, b1, o1, down1 = prep.resolve_starlight_tier(75, true, { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 })
        check(t1 == "observe_only" and o1 == true and down1 == false and b1[3] == 0, "starlight_auto_tier observe_only")
        t1, b1, o1, down1 = prep.resolve_starlight_tier(98, true, { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 })
        check(t1 == "observe_only" and o1 == true and down1 == false and b1[3] == 0, "starlight_auto_tier 98 keeps observe_only to avoid dropping below 70")
        local t2, b2, o2, _ = prep.resolve_starlight_tier(150, true, { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 })
        check(t2 == "sustainable" and o2 == true and b2[3] == 1 and b2[8] == 0, "starlight_auto_tier sustainable")
        local t3, b3, o3, _ = prep.resolve_starlight_tier(200, true, { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 })
        check(t3 == "boosted" and o3 == true and b3[3] == 1 and b3[8] == 1, "starlight_auto_tier boosted unlocks slot 8")
        t1, b1, o1, down1 = prep.resolve_starlight_tier(100, false, { 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 })
        check(t1 == "sustainable" and o1 == false and down1 == false and b1[3] == 1, "starlight_auto_tier non-observe keeps sustainable at 100")
        check(prep.resolve_owned_starlight(nil, 65, true) == nil, "resolve_owned_starlight never falls back to avail when observe is enabled")
        check(prep.resolve_owned_starlight(122, 65, true) == 122, "resolve_owned_starlight prefers owned over avail")
        check(prep.resolve_owned_starlight(nil, 65, false) == 65, "resolve_owned_starlight allows avail fallback when observe is disabled")
        do
            local rc = require("shared.mirror.reward_card")
            check(rc._CLAIM_RETRY_DELAY == 3.0, "reward_card claim retry delay set to 3.0s to clear ~2.5s flip animation")
        end

        -- Mandatory spiderweb acquisition & hard-gate tests
        test_spiderweb_gate(check, prep, obs_mod, function(fn) rpc_responder = fn end)
        test_starlight_fallback(check, prep, function(fn) rpc_responder = fn end)
        test_run12_log_optimizations(check, function(fn) rpc_responder = fn end)
        test_mirror_trials(check, function(fn) rpc_responder = fn end)

        -- Event stages (BokGak / Intervallo) pure helpers & safety guards
        do
            local ev = require("shared.event.event_stages")
            check(ev.parse_stage_code("8.5-1 家主的证明") == "8.5-1", "event parse_stage_code 8.5-1")
            check(ev.parse_stage_code("8.5-12 证明") == "8.5-12", "event parse_stage_code 8.5-12")
            check(ev.parse_stage_code("B.5-I") == "8.5-1", "event parse_stage_code ocr typo B.5-I")
            check(ev.parse_stage_code("48.5-1") == "8.5-1", "event parse_stage_code strips icon digit 48.5-1")
            check(ev.parse_stage_code("8,5-5") == "8.5-5", "event parse_stage_code comma 8,5-5")
            check(ev.parse_stage_code("8.5-S") == "8.5-5", "event parse_stage_code ocr typo 8.5-S")
            check(ev.parse_stage_code("3-14") == "3-14", "event parse_stage_code 3-14")
            check(ev.parse_stage_order("8.5-3") > ev.parse_stage_order("8.5-2"), "event stage order 8.5-3 > 8.5-2")
            check(ev.parse_stage_order("8.5-12") > ev.parse_stage_order("8.5-3"), "event stage order 8.5-12 > 8.5-3")
            check(ev.parse_stage_code("no code here") == nil, "event parse_stage_code nil")

            check(ev.classify_popup("服务器发生错误。请稍后再试。") == "server_error", "event classify server_error zh")
            check(ev.classify_popup("Server error, please try again later") == "server_error", "event classify server_error en")
            check(ev.classify_popup("狂气不足，是否购买") == "stamina_guard", "event classify stamina_guard lunacy")
            check(ev.classify_popup("Not enough Enkephalin. Refill?") == "stamina_guard", "event classify stamina_guard en")
            check(ev.classify_popup("服务器发生错误 狂气") == "server_error", "event server error wins over stamina")
            check(ev.classify_popup("是否跳过剧情？") == "skip_confirm", "event classify skip_confirm")
            check(ev.classify_popup("已领取奖励 40 确认") == "reward_modal", "event classify reward_modal zh")
            check(ev.classify_popup("Rewards Obtained") == "reward_modal", "event classify reward_modal en")
            check(ev.classify_popup("所有课程都结束了。成长记录将被覆盖。") == "minigame_reset_confirm", "event classify minigame_reset_confirm")
            check(ev.classify_popup("正常文本") == "none", "event classify none")

            check(ev.is_event_home_text("奖励兑换 480 活动加成角色") == true, "event home text zh")
            check(ev.is_event_home_text("Reward Exchange") == true, "event home text en")
            check(ev.is_event_home_text("玻璃窗 罪人 驾驶席 放映室 提取 自动贩卖") == false, "event home rejects lobby nav bar")
            check(ev.is_event_home_text("镜像迷宫") == false, "event home text negative")
            check(ev.is_drive_screen_text("采光 镜像迷宫 折射轨道") == true, "event drive screen text zh")
            check(ev.is_drive_screen_text("布隆布隆，可以吗？ SEASON 7") == false, "event drive screen rejects lobby")

            check(ev.is_minigame_text("三十日课程 确认成长") == true, "event minigame text zh")
            check(ev.is_minigame_text("Ordinary Battle") == false, "event minigame text negative")

            local nx, ny = ev.pick_difficulty_ratio("normal")
            local hx, hy = ev.pick_difficulty_ratio("hard")
            local ax, ay = ev.pick_difficulty_ratio("auto")
            check(nx ~= nil and hx ~= nil and hx > nx and ny == hy, "event difficulty toggle coords")
            check(ax == nil and ay == nil, "event difficulty auto ratio nil")

            local runner = ev.new({ difficulty = "hard", max_stages = 99, team_number = 0 })
            check(runner.difficulty == "hard" and runner.max_stages == 50 and runner.team_number == 1, "event runner clamps opts")
            check(runner.use_damage_p == false and runner.skip_story == true and runner.claim_ex_rewards == true, "event runner defaults")

            -- Guard check: stamina/lunacy popup stops without confirming
            local clicked = {}
            rpc_responder = function(op, a)
                if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
                if op == "get_text_from_screenshot" then return { ok = true, items = { "狂气不足", "是否消耗狂气补充" } } end
                if op == "find_language_text" then return { ok = true, found = true, x = 700, y = 700, lang = "zh_cn" } end
                if op == "click" or op == "mouse_click" then
                    clicked[#clicked + 1] = a
                    return { ok = true }
                end
                return { ok = true }
            end
            local res = runner:check_blocking_popup()
            check(res == "stop" and runner.stopped_reason == "stamina_guard", "event runner stops on stamina_guard")
            -- Ensure is_in_battle forward declarations work and reject stage map
            rpc_responder = function(op)
                if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
                if op == "get_text_from_screenshot" then return { ok = true, items = { "NORMAL", "HARD" } } end
                if op == "find_element" then return { ok = true, found = true, x = 100, y = 100 } end
                return { ok = true }
            end
            check(ev.is_in_battle(1920, 1080) == false, "event is_in_battle rejects stage map")
            local tb = require("shared.battle.battle_parts.to_battle")
            check(tb.is_underleveled_battle_popup("当前编队的平均等级低于推荐配置。是否进行战斗？") == true, "to_battle detects underleveled popup zh")
            check(tb.is_underleveled_battle_popup("Average level is lower than recommended.") == true, "to_battle detects underleveled popup en")
            check(tb.is_underleveled_battle_popup("当前编队已准备就绪") == false, "to_battle rejects unrelated text")
            rpc_responder = function() return { ok = true } end
        end

        -- Event reward exchange (pure planning, classification, parsers)
        do
            local ex = require("shared.event.event_exchange")
            check(ex.parse_price_text("x1000") == 1000, "exchange parse_price x1000")
            check(ex.parse_price_text("×25") == 25, "exchange parse_price ×25")
            check(ex.parse_price_text("750") == 750, "exchange parse_price bare 750")
            check(ex.parse_price_text("abc") == nil, "exchange parse_price nil")

            local r1, c1 = ex.parse_remaining_text("剩余 6/6")
            check(r1 == 6 and c1 == 6, "exchange parse_remaining 6/6")
            local r2 = ex.parse_remaining_text("剩余兑换次数 1")
            check(r2 == 1, "exchange parse_remaining modal single")

            check(ex.parse_balance("1,240") == 1240, "exchange parse_balance comma")
            check(ex.classify_item("黑兽 - 酉 辛克莱") == "welfare_id", "exchange classify welfare id")
            check(ex.classify_item("脑啡肽盒子") == "enkephalin_box", "exchange classify enkephalin")
            check(ex.classify_item("提取券") == "extraction_ticket", "exchange classify ticket")
            check(ex.classify_item("切磋琢春特别票券装饰") == "cosmetic", "exchange classify ticket deco as cosmetic")
            check(ex.classify_item("切琢春-特别车票") == "cosmetic", "exchange classify special ticket as cosmetic")
            check(ex.classify_item("切磋琢春横幅") == "cosmetic", "exchange classify banner")
            check(ex.classify_item("自选自我碎片箱") == "shard_crate_select", "exchange classify shard select")

            local sample = {
                { name = "黑兽 - 酉 辛克莱", cost = 1000, remaining = 1, page = 1, row = 1, col = 1 },
                { name = "脑啡肽盒子", cost = 25, remaining = 6, page = 1, row = 2, col = 3 },
                { name = "提取券", cost = 20, remaining = 20, page = 1, row = 2, col = 4 },
                { name = "切磋琢春横幅", cost = 200, remaining = 1, page = 1, row = 2, col = 2 },
            }
            local p_hold, reason_hold, wf = ex.plan_purchases(sample, 480, { priority_mode = "practical", reserve_for_welfare = true })
            check(reason_hold == "reserved_for_welfare" and #p_hold == 0 and wf ~= nil and wf.cost == 1000, "exchange reserves for welfare id")

            local p_buy, reason_buy = ex.plan_purchases(sample, 480, { priority_mode = "practical", reserve_for_welfare = false, skip_cosmetics = true })
            check(reason_buy == "ok" and #p_buy == 2, "exchange buys boxes + tickets when reserve off")
            check(p_buy[1].name == "脑啡肽盒子" and p_buy[1].qty == 6 and p_buy[1].total_cost == 150, "exchange prioritizes enkephalin boxes x6")
            check(p_buy[2].name == "提取券" and p_buy[2].qty == 16 and p_buy[2].total_cost == 320, "exchange fills remaining with tickets x16")

            local p_floor = ex.plan_purchases(sample, 200, { priority_mode = "resources_only", reserve_for_welfare = false, reserve_currency = 100 })
            check(#p_floor == 1 and p_floor[1].qty == 4, "exchange respects reserve_currency floor")

            local p_cos = ex.plan_purchases(sample, 260, { priority_mode = "cosmetics_first", reserve_for_welfare = false, skip_cosmetics = false })
            check(p_cos[1].name == "切磋琢春横幅", "exchange cosmetics_first picks banner first")
        end

        -- Spring Cultivation (8.5-4) guide heuristics & combo engine
        do
            local cult = require("shared.event.spring_cultivation")
            check(#cult.COMBOS == 19, "cultivation embeds all 19 verified combos")
            check(cult.parse_day("第1天") == 1 and cult.parse_day("第30天") == 30, "cultivation parse_day zh")
            check(cult.parse_day("Day 12") == 12, "cultivation parse_day en")
            local sv, sc = cult.parse_stat_pair("420/1000")
            check(sv == 420 and sc == 1000, "cultivation parse_stat_pair 420/1000")
            check(cult.identify_sinner("黑兽良秀") == "ryoshu", "cultivation identify_sinner zh")
            check(cult.identify_sinner("Hong Lu") == "honglu", "cultivation identify_sinner en")

            -- High morale picks Omniscient Artist (Hong Lu + Ryoshu) + Courage (Yi Sang + Hong Lu)
            local high_triple, high_hits = cult.choose_best_triple(
                { "honglu", "ryoshu", "yisang", "outis", "meursault" },
                { zhi = 200, yong = 200, ren = 200, morale = 90, combos_seen = {} },
                "balanced_900"
            )
            local has_hr = false
            for _, cid in ipairs(high_hits) do
                if cid == "omniscient_artist" then has_hr = true end
            end
            check(#high_triple == 3 and has_hr == true, "cultivation high morale picks HongLu+Ryoshu +50% burst")

            -- Low morale (<45) prioritizes morale-recovery combos (e.g. Gregor+Outis / Heathcliff+Ryoshu)
            local low_triple, low_hits = cult.choose_best_triple(
                { "gregor", "outis", "ryoshu", "faust", "yisang" },
                { zhi = 200, yong = 200, ren = 200, morale = 25, combos_seen = {} },
                "balanced_900"
            )
            local has_heal = false
            for _, cid in ipairs(low_hits) do
                if cid == "drill_sergeants" or cid == "hotboxed" then has_heal = true end
            end
            check(#low_triple == 3 and has_heal == true, "cultivation low morale prioritizes recovery combos")

            -- combo_collect boosts unseen combo heavily
            local unseen_score = cult.score_combo(cult.COMBOS[1], { morale = 80, combos_seen = {} }, "combo_collect")
            local seen_score = cult.score_combo(cult.COMBOS[1], { morale = 80, combos_seen = { [cult.COMBOS[1].id] = true } }, "combo_collect")
            check(unseen_score > seen_score + 80, "cultivation combo_collect boosts unseen combo")
        end

        -- Collection scan matching (owned identities / E.G.O)
        do
            local scan = require("shared.collection.scan")
            scan._build_catalog()
            local ids9 = {}
            for _, it in ipairs(scan._catalog.identities) do
                if it.sinner == 9 then
                    ids9[#ids9 + 1] = {
                        id = it.id,
                        keys = { scan._normalize(it.title_zh), scan._normalize(it.name_en) },
                    }
                end
            end
            local t1 = scan._title_from_lines({ "lv:20lcb罪人" })
            check(t1 == "lv20lcb罪人", "collection title normalizes merged level prefix")
            local m1, s1 = scan._best_match(ids9, t1)
            check(m1 ~= nil and m1.id == "10901" and s1 > 0.99, "collection matches LCB sinner base identity")

            local m2 = scan._best_match(ids9, scan._title_from_lines({ "lvoglcb罪人" }))
            check(m2 ~= nil and m2.id == "10901", "collection matches OCR-garbled level prefix")

            local ids1 = {}
            for _, it in ipairs(scan._catalog.identities) do
                if it.sinner == 1 then
                    ids1[#ids1 + 1] = {
                        id = it.id,
                        keys = { scan._normalize(it.title_zh), scan._normalize(it.name_en) },
                    }
                end
            end
            local m3 = scan._best_match(ids1, scan._title_from_lines({ "LV 60", "蜘蛛巢", "食指父辈" }))
            check(m3 ~= nil and m3.id == "10115", "collection matches multi-line identity title")

            local m4 = scan._best_match(ids1, scan._title_from_lines({ "Lv 01", "N公司E.G.O", "凶弹" }))
            check(m4 ~= nil and m4.id == "10113", "collection matches identity with E.G.O tag")

            local m5 = scan._best_match(ids1, scan._title_from_lines({ "Lv 50", "脑叶公司E.G.O::", "庄严哀悼" }))
            check(m5 ~= nil and m5.id == "10110", "collection matches identity with E.G.O:: title")

            local egos1 = {}
            for _, it in ipairs(scan._catalog.egos) do
                if it.sinner == 1 then
                    egos1[#egos1 + 1] = {
                        id = it.id,
                        keys = { scan._normalize(it.name_zh), scan._normalize(it.name_en) },
                    }
                end
            end
            local m6 = scan._best_match(egos1, scan._title_from_lines({ "Lv 01", "乌刀" }))
            check(m6 ~= nil and m6.id == "20101", "collection fuzzy matches truncated E.G.O name")
        end
    end

    -- mirror_dungeon rotation_teams multi-strategy builder
    do
        local team_config = require("shared.mirror.team_config")
        local saved_teams = cfg.teams
        local saved_q = cfg.teams_active_queue
        local saved_cnt = cfg.set_mirror_count
        local saved_sel = cfg.teams_be_select
        local saved_ord = cfg.teams_order
        local saved_num = cfg.teams_be_select_num
        local ok_rot, err_rot = pcall(function()
            local used_rotation = team_config.apply_mirror_opts(cfg, nil, {
                set_mirror_count = 4,
                rotation_teams = {
                    {
                        team_number = 1,
                        team_system = 4,
                        strategy_id = "ryoshu_pseudo_solo",
                        route_id = "hos_ryoshu_solo_normal_route",
                        defense_for_solo = true,
                        observe_ego_gift = true,
                        observe_ego_gift_selected = { "spiderweb_entangled_in_red" },
                        ignore_shop = { 1, 1, 1, 1, 1 },
                        use_starlight = true,
                        starlight_auto_tier = true,
                        team_code = "CODE_A",
                    },
                    {
                        team_number = 1,
                        team_system = 4,
                        strategy_id = "standard_winrate",
                        route_id = "spiderweb_family_normal_farm_route",
                        defense_for_solo = false,
                        observe_ego_gift = false,
                        observe_ego_gift_selected = {},
                        ignore_shop = { 0, 0, 0, 1, 1 },
                        use_starlight = false,
                        starlight_auto_tier = false,
                        shop_strategy = 2,
                        only_system_fuse = true,
                        skill_replacement = true,
                        skill_replacement_mode = 3,
                        second_system = true,
                        second_system_select = 2,
                        second_system_setting = 1,
                        second_system_start_floor = 2,
                        second_system_action = { 0, 1, 1, 0 },
                        reward_cards = true,
                        reward_cards_select = 3,
                        difficulty_limit = "all",
                        team_code = "CODE_B",
                    },
                },
            })
            check(used_rotation == true, "rotation_teams activates rotation mode")
            check(cfg.set_mirror_count == 4, "rotation sets mirror count")
            check(#cfg.teams_active_queue == 2 and cfg.teams_active_queue[1] == 1 and cfg.teams_active_queue[2] == 2, "rotation assigns unique queue slots 1,2")
            check(cfg.teams["1"].team_number == 1 and cfg.teams["2"].team_number == 1, "rotation keeps shared game slot #1 for team_code")
            check(cfg.teams["1"].strategy_id == "ryoshu_pseudo_solo" and cfg.teams["1"].defense_for_solo == true, "rotation slot1 solo strategy")
            check(cfg.teams["2"].strategy_id == "standard_winrate" and cfg.teams["2"].defense_for_solo == false, "rotation slot2 standard winrate")
            check(cfg.teams["1"].observe_ego_gift == true and cfg.teams["2"].observe_ego_gift == false, "rotation observe flags isolated")
            check(cfg.teams["1"].team_code == "CODE_A" and cfg.teams["2"].team_code == "CODE_B", "rotation team codes isolated")
            check(cfg.teams["1"].ignore_shop[1] == 1 and cfg.teams["2"].ignore_shop[1] == 0, "rotation shop flags isolated")
            check(cfg.teams["2"].shop_strategy == 2 and cfg.teams["2"].skill_replacement == true, "rotation slot2 shop/skill settings")
            check(cfg.teams["2"].second_system == true and cfg.teams["2"].second_system_select == 2 and cfg.teams["2"].second_system_setting == 1, "rotation slot2 second system fields applied")
            check(cfg.teams["2"].second_system_action[2] == 1 and cfg.teams["2"].second_system_action[3] == 1, "rotation slot2 second system actions applied")
            check(cfg.teams["2"].reward_cards == true and cfg.teams["2"].reward_cards_select == 3, "rotation slot2 reward cards applied")
            check(cfg.teams["1"].starlight_reserve_floor == 70 and cfg.teams["2"].starlight_reserve_floor == 70, "rotation with observing team reserves 70 starlight for all teams")
            local m_core_rot = require("shared.mirror.core")
            local mir_rot = m_core_rot.Mirror.new(cfg.teams["2"], 2)
            check(mir_rot.second_system_start_floor == 2 and mir_rot.second_system_action[3] == 1, "Mirror.new carries second system start floor and action flags")
            cfg.rotate_team_queue()
            check(cfg.teams_active_queue[1] == 2 and cfg.teams_active_queue[2] == 1, "rotation queue advances 1->2")
            cfg.rotate_team_queue()
            check(cfg.teams_active_queue[1] == 1 and cfg.teams_active_queue[2] == 2, "rotation queue wraps 2->1")
        end)
        cfg.teams = saved_teams
        cfg.teams_active_queue = saved_q
        cfg.set_mirror_count = saved_cnt
        cfg.teams_be_select = saved_sel
        cfg.teams_order = saved_ord
        cfg.teams_be_select_num = saved_num
        if not ok_rot then error(err_rot, 0) end
    end

    -- rotation difficulty filtering + skill replacement target order
    do
        local team_config = require("shared.mirror.team_config")
        local saved_teams = cfg.teams
        local saved_q = cfg.teams_active_queue
        local saved_sel = cfg.teams_be_select
        local saved_ord = cfg.teams_order
        local saved_num = cfg.teams_be_select_num
        local saved_hard = cfg.hard_mirror
        local ok_f, err_f = pcall(function()
            team_config.apply_mirror_opts(cfg, nil, {
                hard_mirror = true,
                rotation_teams = {
                    {
                        team_number = 1,
                        team_system = 4,
                        strategy_id = "ryoshu_pseudo_solo",
                        defense_for_solo = true,
                        observe_ego_gift = true,
                        use_starlight = true,
                        difficulty_limit = "normal",
                        team_code = "NORMAL_ONLY",
                    },
                    {
                        team_number = 1,
                        team_system = 6,
                        strategy_id = "standard_winrate",
                        defense_for_solo = false,
                        observe_ego_gift = false,
                        use_starlight = true,
                        difficulty_limit = "all",
                        team_code = "ALL_TEAM",
                    },
                },
            })
            check(#cfg.teams_active_queue == 1 and cfg.teams_active_queue[1] == 2, "hard mode filters out normal-only rotation team")
            check(cfg.teams["2"] ~= nil and cfg.teams["2"].team_code == "ALL_TEAM", "hard mode keeps compatible rotation team")
            check(cfg.teams["2"].starlight_reserve_floor == nil, "no reserve when observing team was filtered out")
        end)
        cfg.teams = saved_teams
        cfg.teams_active_queue = saved_q
        cfg.teams_be_select = saved_sel
        cfg.teams_order = saved_ord
        cfg.teams_be_select_num = saved_num
        cfg.hard_mirror = saved_hard
        if not ok_f then error(err_f, 0) end

        local shop_core = require("shared.mirror.in_shop.core")
        require("shared.mirror.in_shop.skill")
        local sinner_order = { 4, 0, 1, 2, 0, 3, 0, 6, 5, 0, 0, 0 } -- order: Don(3), Ryoshu(4), HongLu(6), YiSang(1), Rodion(9), Ishmael(8)
        local sh0 = shop_core.Shop.new({ team_system = 6, sinner_order = sinner_order, skill_replacement_select = 0 })
        local sh1 = shop_core.Shop.new({ team_system = 6, sinner_order = sinner_order, skill_replacement_select = 1 })
        local sh2 = shop_core.Shop.new({ team_system = 6, sinner_order = sinner_order, skill_replacement_select = 2 })
        local t0 = sh0:_target_sinner_ids()
        local t1 = sh1:_target_sinner_ids()
        local t2 = sh2:_target_sinner_ids()
        check(#t0 == 1 and t0[1] == 3, "skill select 0 targets first deployed Don, not sinner id 1")
        check(#t1 == 3 and t1[1] == 3 and t1[2] == 4 and t1[3] == 6, "skill select 1 targets first 3 deployed")
        check(#t2 == 6 and t2[4] == 1 and t2[5] == 9, "skill select 2 targets first 7 deployed (6 present)")
    end

    -- Run #41 log fixes: road not_on_map skip/retry & shop skill compact OCR fallback
    do
        local road_mod = require("shared.mirror.road")
        local Auto_r = require("shared.runtime.limbus_auto").Auto
        local saved_resp = rpc_responder
        local saved_find = Auto_r.find_element
        local saved_take = Auto_r.take_screenshot
        local saved_sleep = Auto_r.sleep
        local saved_blank = Auto_r.mouse_to_blank
        local saved_lang = Auto_r.find_language_text
        local saved_txt = Auto_r.get_text_from_screenshot
        local saved_click = Auto_r.mouse_click
        local ok_r41, err_r41 = pcall(function()
            local legend_seq = { false, false, false }
            local legend_idx = 0
            local entered_fb = false
            Auto_r.take_screenshot = function() return {} end
            Auto_r.sleep = function() end
            Auto_r.mouse_to_blank = function() end
            Auto_r.find_element = function(path)
                if path == "mirror/road_in_mir/legend_assets.png" then
                    legend_idx = legend_idx + 1
                    return legend_seq[legend_idx] or false
                end
                if path == "mirror/mybus_default_distance.png" then
                    entered_fb = true
                end
                return nil
            end
            local fake_mirror = {
                mirror_map = {
                    floor_map = {},
                    peek_next_step = function() return nil end,
                    consume_next_step = function() end,
                },
                _road_stats = { calls = 0, planned = 0, fallback = 0, bus_miss = 0, left_timeout = 0, reclicks = 0, wait_s = 0 },
            }
            local res_skip = road_mod.search_road(fake_mirror)
            check(res_skip == false and not entered_fb, "road skips fb_default when still not on map")
            check(fake_mirror._last_road_stat.src == "not_on_map" and fake_mirror._road_stats.fallback == 0, "road records not_on_map without counting fallback")

            -- Now simulate legend becoming visible on retry 1 and planning succeeding
            legend_seq = { false, true, false }
            legend_idx = 0
            local peeks = 0
            local entered_dir = nil
            fake_mirror.mirror_map.peek_next_step = function()
                peeks = peeks + 1
                return peeks >= 2 and "M" or nil
            end
            fake_mirror.mirror_map.enter_next_node = function(_, dir)
                entered_dir = dir
                return true, "node"
            end
            local res_retry = road_mod.search_road(fake_mirror)
            check(res_retry == true and entered_dir == "M" and fake_mirror._last_road_stat.src == "node_retry", "road retries planning once map fades in")

            -- Shop skill replacement: compact whitespace fallback matches "良 秀"
            local shop_core = require("shared.mirror.in_shop.core")
            require("shared.mirror.in_shop.skill")
            local clicked = 0
            local replaced = 0
            Auto_r.find_element = function(path)
                if path == "mirror/shop/skill_replacement_assets.png" then return { 1000, 500 } end
                return nil
            end
            Auto_r.find_language_text = function() return false end
            Auto_r.get_text_from_screenshot = function() return { "良 秀" } end
            Auto_r.mouse_click = function() clicked = clicked + 1 end
            local sh = shop_core.Shop.new({
                team_system = 4,
                shop_strategy = 2,
                sinner_order = { 2, 8, 4, 1, 0, 5, 7, 9, 3, 10, 6, 0 },
                skill_replacement = true,
                skill_replacement_select = 0,
                skill_replacement_mode = 3,
            })
            sh._replace_selected_skill = function() replaced = replaced + 1 end
            sh:id_skill_replacement("mirror/shop/skill_replacement_assets.png")
            check(clicked == 1 and replaced == 1, "shop skill replacement matches whitespace-split OCR name")

            -- Shop skill replacement: successful normal-shop replacement is not re-checked after refreshes on same floor
            local rp_calls = 0
            Auto_r.find_element = function(_, opts)
                if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                return nil
            end
            sh.current_floor = 1
            sh._skill_replaced_floor = nil
            sh._skill_last_confirmed = nil
            sh.id_skill_replacement = function()
                rp_calls = rp_calls + 1
                sh._skill_last_confirmed = true
            end
            sh:replacement_skill()
            check(rp_calls == 1 and sh._skill_replaced_floor == 1, "shop skill replacement records successful replacement floor")
            sh:replacement_skill()
            check(rp_calls == 1 and sh.replacement == 3, "shop skill replacement skips repeated checks on same floor")
            sh.current_floor = 2
            sh:replacement_skill()
            check(rp_calls == 2 and sh._skill_replaced_floor == 2, "shop skill replacement resumes on next floor")
            sh.current_floor = 3
            sh.id_skill_replacement = function() end
            sh:replacement_skill()
            check(rp_calls == 2 and sh._skill_replaced_floor == 2, "shop skill replacement does not reuse stale confirm flag when no replacement performed")

            -- Shop heal exit: heal screen also shows shop coin icon; must wait until heal markers disappear after clicking return
            require("shared.mirror.in_shop.heal_enhance")
            local heal_state = "home"
            local heal_all_clicks = 0
            local heal_coord_clicks = 0
            local saved_set_model = Auto_r.set_model
            local saved_wall = Auto_r.wall_s
            local saved_click_heal = Auto_r.click_element
            local saved_mouse_click_heal = Auto_r.mouse_click
            Auto_r.set_model = function() end
            Auto_r.wall_s = function() return 0 end
            Auto_r.sleep = function() end
            Auto_r.take_screenshot = function()
                if heal_state == "leaving" then heal_state = "home" end
                return {}
            end
            Auto_r.mouse_click = function(pos)
                if (heal_state == "heal_done" or heal_state == "leaving") and pos and pos[1] == 1675 and pos[2] == 968 then
                    heal_coord_clicks = heal_coord_clicks + 1
                    heal_state = "leaving"
                end
            end
            Auto_r.click_element = function(path)
                if path == "mirror/shop/heal_sinner/heal_sinner_assets.png" and heal_state == "home" then
                    heal_state = "heal"
                    return true
                end
                if path == "mirror/shop/heal_sinner/heal_all_sinner_assets.png" and heal_state == "heal" then
                    heal_all_clicks = heal_all_clicks + 1
                    heal_state = "heal_done"
                    return true
                end
                if path == "mirror/shop/heal_sinner/heal_sinner_return_assets.png" then
                    -- simulate custom-language button text mismatch: template click fails
                    return false
                end
                return false
            end
            Auto_r.find_element = function(path)
                if path == "mirror/shop/shop_coins_assets.png" then
                    return { 100, 100 }
                end
                if path == "mirror/shop/heal_sinner/heal_all_sinner_assets.png" then
                    if heal_state == "heal" or heal_state == "heal_done" or heal_state == "leaving" then
                        return { 200, 200 }
                    end
                    return nil
                end
                return nil
            end
            local sh_heal = shop_core.Shop.new({
                team_system = 4,
                shop_strategy = 2,
                sinner_order = { 2, 8, 4, 1, 0, 5, 7, 9, 3, 10, 6, 0 },
            })
            sh_heal:heal_sinner()
            check(heal_state == "home" and heal_all_clicks == 1 and heal_coord_clicks == 1,
                "shop heal falls back to coordinate leave button and waits for heal screen to close")
            Auto_r.set_model = saved_set_model
            Auto_r.wall_s = saved_wall
            Auto_r.click_element = saved_click_heal
            Auto_r.mouse_click = saved_mouse_click_heal

            -- Shop system fuse: only_system_fuse must enter fuse UI; fuse_label false positive on shop home must not skip enter_fuse
            local saved_set_model_f = Auto_r.set_model
            local saved_wall_f = Auto_r.wall_s
            local saved_now_f = Auto_r.now_s
            local saved_click_f = Auto_r.click_element
            local saved_find_f = Auto_r.find_element
            local saved_take_f = Auto_r.take_screenshot
            local saved_sleep_f = Auto_r.sleep
            local saved_blank_f = Auto_r.mouse_click_blank
            local saved_to_blank_f = Auto_r.mouse_to_blank
            local fuse_screen = "home"
            local fuse_enters = 0
            local home_label_probes = 0
            local fuse_now = 0.0
            Auto_r.set_model = function() end
            Auto_r.wall_s = function() return fuse_now end
            Auto_r.now_s = function() return fuse_now end
            Auto_r.sleep = function(dt) fuse_now = fuse_now + (dt or 0.1) end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.mouse_to_blank = function() end
            Auto_r.mouse_click_blank = function() end
            Auto_r.click_element = function(path)
                if path == "mirror/shop/fuse_gift_assets.png" then
                    if fuse_screen == "home" then
                        fuse_screen = "keyword_select"
                        return true
                    end
                    return false
                end
                if path == "mirror/shop/keyword/keyword_charge.png" then
                    if fuse_screen == "keyword_select" or fuse_screen == "fuse" then
                        fuse_screen = "keyword_chosen"
                        return true
                    end
                    return false
                end
                if path == "mirror/shop/fuse_gift_confirm_assets.png" then
                    if fuse_screen == "keyword_chosen" then
                        fuse_screen = "fuse"
                        fuse_enters = fuse_enters + 1
                        return true
                    end
                    return false
                end
                if path == "mirror/shop/fuse_to_select_keyword_assets.png" then
                    if fuse_screen == "fuse" then
                        fuse_screen = "keyword_select"
                        return true
                    end
                    return false
                end
                return false
            end
            Auto_r.find_element = function(path, opts)
                local ft = opts and opts.find_type or "image"
                if path == "mirror/shop/gifts_list_block.png" and fuse_screen == "fuse" then
                    return { 400, 300 }
                end
                if path == "mirror/shop/fuse_label.png" then
                    if ft == "image_with_multiple_targets" then
                        if fuse_screen == "fuse" then return { { 100, 100 } } end
                        home_label_probes = home_label_probes + 1
                        return { { 100, 100 }, { 100, 200 } }
                    end
                    -- simulate false positive: fuse_label matches on shop home
                    return { 100, 100 }
                end
                return nil
            end
            local sh_fuse = shop_core.Shop.new({
                team_system = 6,
                shop_strategy = 1,
                only_system_fuse = true,
                do_not_fuse = false,
            })
            sh_fuse:fuse_gift()
            check(fuse_enters == 1 and fuse_screen == "fuse" and home_label_probes == 0,
                "only_system_fuse enters fuse UI instead of trusting fuse_label probe")

            -- Normal fuse then system fuse: must still call enter_fuse even if fuse_label is on screen
            local normal_calls = 0
            fuse_screen = "home"
            fuse_enters = 0
            local sh_fuse2 = shop_core.Shop.new({
                team_system = 6,
                shop_strategy = 1,
                only_system_fuse = false,
                do_not_fuse = false,
            })
            local real_enter_fuse = sh_fuse2.enter_fuse
            sh_fuse2.enter_fuse = function(self)
                normal_calls = normal_calls + 1
                if normal_calls == 1 then
                    fuse_screen = "fuse"
                    fuse_enters = fuse_enters + 1
                    return true
                end
                return real_enter_fuse(self)
            end
            sh_fuse2.fuse_useless_gifts = function()
                -- simulate normal fuse leaving the fuse page back at shop home
                fuse_screen = "home"
            end
            sh_fuse2:fuse_gift()
            check(normal_calls == 2 and fuse_enters == 2 and fuse_screen == "fuse",
                "normal fuse then system fuse still enters fuse UI instead of trusting fuse_label probe")
            Auto_r.set_model = saved_set_model_f
            Auto_r.wall_s = saved_wall_f
            Auto_r.now_s = saved_now_f
            Auto_r.click_element = saved_click_f
            Auto_r.find_element = saved_find_f
            Auto_r.take_screenshot = saved_take_f
            Auto_r.sleep = saved_sleep_f
            Auto_r.mouse_click_blank = saved_blank_f
            Auto_r.mouse_to_blank = saved_to_blank_f

            -- aggressive_fuse: skip the redundant second aggressive pass when normal fuse changed nothing
            do
                local saved_blk = Auto_r.mouse_click_blank
                Auto_r.mouse_click_blank = function() end
                local function run_case(normal_fused)
                    local calls = { aggressive = 0, normal = 0, system = 0, enters = 0 }
                    local sh = in_shop.Shop.new(defs.make_team_setting({
                        team_system = 6,
                        shop_strategy = 2,
                        do_not_fuse = false,
                    }))
                    sh.enter_fuse = function() calls.enters = calls.enters + 1; return true end
                    sh.fuse_useless_gifts_aggressive = function() calls.aggressive = calls.aggressive + 1 end
                    sh.fuse_useless_gifts = function() calls.normal = calls.normal + 1; return normal_fused end
                    sh.fuse_system_gifts = function() calls.system = calls.system + 1; return true end
                    sh:fuse_gift()
                    return calls
                end
                local c0 = run_case(false)
                check(c0.aggressive == 1 and c0.normal == 1 and c0.system == 1 and c0.enters == 2,
                    "aggressive_fuse skips redundant second aggressive pass when normal fuse is a no-op")
                local c1 = run_case(true)
                check(c1.aggressive == 2 and c1.normal == 1 and c1.system == 1 and c1.enters == 3,
                    "aggressive_fuse reruns aggressive pass after normal fuse actually fuses")
                Auto_r.mouse_click_blank = saved_blk
            end

            -- fuse_system_gifts: when authoritative built-in recipe scan finds no recipe, do not
            -- fall back to legacy result templates (which caused a false-positive 6s confirm loop),
            -- and stop scanning pages when the gift list thumb does not move.
            do
                local saved_m = {
                    set_model = Auto_r.set_model,
                    wall_s = Auto_r.wall_s,
                    now_s = Auto_r.now_s,
                    sleep = Auto_r.sleep,
                    take_ss = Auto_r.take_screenshot,
                    find_el = Auto_r.find_element,
                    match_gift = Auto_r.match_gift,
                    mouse_click = Auto_r.mouse_click,
                    mouse_drag = Auto_r.mouse_drag,
                    mouse_blank = Auto_r.mouse_click_blank,
                    click_el = Auto_r.click_element,
                }
                local match_calls = 0
                local legacy_probes = 0
                local drag_calls = 0
                local confirm_clicks = 0
                local mock_now = 0.0
                Auto_r.set_model = function() end
                Auto_r.wall_s = function() mock_now = mock_now + 0.01; return mock_now end
                Auto_r.now_s = function() return mock_now end
                Auto_r.sleep = function(dt) mock_now = mock_now + (dt or 0.1) end
                Auto_r.take_screenshot = function() return {} end
                Auto_r.mouse_click_blank = function() end
                Auto_r.mouse_click = function() end
                Auto_r.mouse_drag = function() drag_calls = drag_calls + 1 end
                Auto_r.click_element = function(path)
                    if path == "mirror/road_in_mir/ego_gift_get_confirm_assets.png"
                        or path == "mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png"
                    then
                        confirm_clicks = confirm_clicks + 1
                    end
                    return false
                end
                Auto_r.match_gift = function()
                    match_calls = match_calls + 1
                    return {}
                end
                Auto_r.find_element = function(path, opts)
                    if type(path) == "string" and string.find(path, "fusion_result/", 1, true) then
                        legacy_probes = legacy_probes + 1
                        return { 800, 500 }
                    end
                    if path == "mirror/shop/fuse_label.png" then
                        return { { 100, 100 }, { 200, 200 } }
                    end
                    if path == "mirror/shop/gifts_list_block.png" then
                        -- Static thumb position: simulates a one-page inventory that cannot scroll.
                        return { 400, 300 }
                    end
                    return nil
                end
                local sh_sys = in_shop.Shop.new(defs.make_team_setting({
                    team_system = 4,
                    shop_strategy = 2,
                    do_not_fuse = false,
                }))
                sh_sys.enter_fuse = function() return true end
                local ok_sys = sh_sys:fuse_system_gifts()
                check(ok_sys == true and legacy_probes == 0 and confirm_clicks == 0,
                    "fuse_system_gifts skips legacy fallback when built-in matcher available")
                check(match_calls == 15 and drag_calls == 2,
                    "fuse_system_gifts stops page scans when inventory list cannot scroll")
                Auto_r.set_model = saved_m.set_model
                Auto_r.wall_s = saved_m.wall_s
                Auto_r.now_s = saved_m.now_s
                Auto_r.sleep = saved_m.sleep
                Auto_r.take_screenshot = saved_m.take_ss
                Auto_r.find_element = saved_m.find_el
                Auto_r.match_gift = saved_m.match_gift
                Auto_r.mouse_click = saved_m.mouse_click
                Auto_r.mouse_drag = saved_m.mouse_drag
                Auto_r.mouse_click_blank = saved_m.mouse_blank
                Auto_r.click_element = saved_m.click_el
            end

            -- Reward gift_pick post-select wait clicks confirm popup then exits cleanly
            local rw = require("shared.mirror.reward")
            local confirm_hits = 0
            local confirm_shown = 1
            local saved_click_el = Auto_r.click_element
            local saved_now = Auto_r.now_s
            local fake_now = 100.0
            Auto_r.now_s = function()
                fake_now = fake_now + 0.1
                return fake_now
            end
            Auto_r.click_element = function(path)
                if path == "mirror/road_in_mir/ego_gift_get_confirm_assets.png" and confirm_shown > 0 then
                    confirm_shown = confirm_shown - 1
                    confirm_hits = confirm_hits + 1
                    return true
                end
                return false
            end
            Auto_r.find_element = function(_, opts)
                if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                return nil
            end
            local w_ok = rw._wait_after_gift_select()
            check(w_ok == true and confirm_hits == 1, "reward _wait_after_gift_select dismisses confirm popup and exits")
            Auto_r.click_element = saved_click_el
            Auto_r.now_s = saved_now

            -- Module (饼) shortage detection helpers: never forfeit and stop cleanly
            local mk = require("shared.daily.make_enkephalin_module")
            check(mk._parse_modules_text("8") == 8 and mk._parse_modules_text(" 123 ") == 123 and mk._parse_modules_text("13/136") == nil, "parse_modules_text parses strict module integers only")
            check(mk.required_mirror_modules(false, false, false, false) == 5, "normal MD requires 5 modules")
            check(mk.required_mirror_modules(true, false, false, false) == 18, "hard MD weekly requires 18 modules")
            check(mk.required_mirror_modules(true, false, true, false) == 6, "hard MD single bonus requires 6 modules")
            check(mk.required_mirror_modules(true, true, false, false) == 5, "hard MD no weekly requires 5 modules")
            check(mk.required_mirror_modules(true, false, false, true) == 0, "hard MD save_rewards skips module gate")
            local cl = require("shared.mirror.claim")
            check(cl._is_insufficient_module_text("脑啡肽模块不足，无法领取") == true and cl._is_insufficient_module_text("Not enough Enkephalin Modules") == true, "claim detects zh/en insufficient module popups")
            check(cl._is_insufficient_module_text("获得 30 通行证经验") == false, "claim ignores normal reward text")

            -- Event handling Chinese success level extraction (preserving unavailable slot offsets)
            local eh = require("shared.battle.event_handling")
            local zh_levels = eh.extract_levels({ "不可选中 极低 极高 股 不可选中不可选中 极街" })
            check(#zh_levels == 7 and zh_levels[1] == "unavailable" and zh_levels[2] == "very low" and zh_levels[3] == "very high" and zh_levels[4] == "normal" and zh_levels[5] == "unavailable" and zh_levels[6] == "unavailable" and zh_levels[7] == "very high", "extract_levels parses zh tiers, ocr typos, and keeps unavailable offsets")
            local zh_mix = eh.extract_levels({ "极高 普通 高 低 极低 极作 收代" })
            check(#zh_mix == 7 and zh_mix[1] == "very high" and zh_mix[2] == "normal" and zh_mix[3] == "high" and zh_mix[4] == "low" and zh_mix[5] == "very low" and zh_mix[6] == "very low" and zh_mix[7] == "very low", "extract_levels handles all 5 zh tiers and conservative very-low OCR typos")

            -- Shop skill recheck short-circuit: skip normal shop already replaced on same floor, keep super shop / next floor
            local sh_sk = require("shared.mirror.in_shop.core").Shop.new({
                team_system = 6,
                skill_replacement = true,
                skill_replacement_select = 2,
                skill_replacement_mode = 3,
                sinner_order = { 4, 0, 1, 2, 0, 3, 0, 6, 5, 0, 0, 0 },
            })
            local saved_find_sk = Auto_r.find_element
            sh_sk.current_floor = 1
            sh_sk._skill_replaced_floor = 1
            Auto_r.find_element = function(path)
                if path == "mirror/shop/super_shop_assets.png" then return nil end
                return nil
            end
            sh_sk:replacement_skill()
            check(sh_sk:_should_recheck_skill_after_refresh() == false, "normal shop replaced on same floor skips refresh skill recheck")
            sh_sk.current_floor = 2
            check(sh_sk:_should_recheck_skill_after_refresh() == true, "next floor re-enables refresh skill recheck")
            Auto_r.find_element = function(path)
                if path == "mirror/shop/super_shop_assets.png" then return { 100, 100 } end
                return nil
            end
            local saved_sel = sh_sk.selected_id_skill_replacement
            local saved_id_sk = sh_sk.id_skill_replacement
            sh_sk.selected_id_skill_replacement = function() end
            sh_sk.id_skill_replacement = function() end
            sh_sk.current_floor = 1
            sh_sk:replacement_skill()
            check(sh_sk:_should_recheck_skill_after_refresh() == true, "super shop keeps refresh skill recheck enabled")
            sh_sk.selected_id_skill_replacement = saved_sel
            sh_sk.id_skill_replacement = saved_id_sk
            Auto_r.find_element = saved_find_sk

            -- Shop heal timeout stuck on heal UI returns false and saves debug crop; in_shop skips buy/fuse/enhance
            local saved_set_model_ht = Auto_r.set_model
            local saved_wall_ht = Auto_r.wall_s
            local saved_click_ht = Auto_r.click_element
            local saved_mclick_ht = Auto_r.mouse_click
            local saved_dbg_ht = Auto_r.save_debug_crop
            local heal_dbg_tags = {}
            Auto_r.set_model = function() end
            Auto_r.wall_s = function() return 0 end
            Auto_r.sleep = function() end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.mouse_click = function() end
            Auto_r.click_element = function() return false end
            Auto_r.save_debug_crop = function(tag) heal_dbg_tags[#heal_dbg_tags + 1] = tag; return tag end
            Auto_r.find_element = function(path)
                if path == "mirror/shop/heal_sinner/heal_all_sinner_assets.png" then return { 200, 200 } end
                return nil
            end
            local sh_ht = require("shared.mirror.in_shop.core").Shop.new({
                team_system = 6,
                ignore_shop = { 0, 0, 0, 0, 0 },
                do_not_heal = false,
                do_not_buy = false,
                do_not_fuse = false,
                do_not_enhance = false,
                do_not_sell = true,
                skill_replacement = false,
            })
            local ht_ok = sh_ht:heal_sinner()
            check(ht_ok == false and heal_dbg_tags[1] == "shop_heal_leave_fail", "heal_sinner returns false and saves crop when stuck on heal screen")
            local buy_called, fuse_called, enh_called = 0, 0, 0
            local saved_hs_in = sh_ht.heal_sinner
            local saved_buy_in = sh_ht.buy_gifts
            local saved_fuse_in = sh_ht.fuse_gift
            local saved_enh_in = sh_ht.enhance_gifts
            sh_ht.heal_sinner = function() return false end
            sh_ht.buy_gifts = function() buy_called = buy_called + 1 end
            sh_ht.fuse_gift = function() fuse_called = fuse_called + 1 end
            sh_ht.enhance_gifts = function() enh_called = enh_called + 1 end
            Auto_r.find_element = function(path)
                if path == "mirror/road_in_mir/legend_assets.png" then return { 50, 50 } end
                if path == "mirror/shop/heal_sinner/heal_sinner_return_assets.png" then return { 100, 100 } end
                return nil
            end
            sh_ht:in_shop(1)
            check(buy_called == 0 and fuse_called == 0 and enh_called == 0, "in_shop skips buy/fuse/enhance cascade when heal fails to return home")
            sh_ht.heal_sinner = saved_hs_in
            sh_ht.buy_gifts = saved_buy_in
            sh_ht.fuse_gift = saved_fuse_in
            sh_ht.enhance_gifts = saved_enh_in
            Auto_r.set_model = saved_set_model_ht
            Auto_r.wall_s = saved_wall_ht
            Auto_r.click_element = saved_click_ht
            Auto_r.mouse_click = saved_mclick_ht
            Auto_r.save_debug_crop = saved_dbg_ht

            -- Shop dual-system formula fuse: primary runs on F1, secondary runs only when floor >= start_floor and action[1] == 1
            local fused_kws = {}
            local sh_dual = require("shared.mirror.in_shop.core").Shop.new({
                team_system = 6, -- charge
                shop_strategy = 1,
                only_system_fuse = true,
                do_not_fuse = false,
                second_system = true,
                second_system_select = 2, -- tremor (0-based)
                second_system_start_floor = 2,
                second_system_action = { 1, 1, 1, 0 },
                route_id = "haute_couture_charge_tremor_route",
            })
            local saved_ef_d = sh_dual.enter_fuse
            local saved_find_d = Auto_r.find_element
            sh_dual.enter_fuse = function(_, kw)
                fused_kws[#fused_kws + 1] = tostring(kw)
                return true
            end
            Auto_r.find_element = function(_, opts)
                if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                return nil
            end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.mouse_click_blank = function() end
            sh_dual.current_floor = 1
            sh_dual:fuse_system_gifts()
            check(#fused_kws == 1 and fused_kws[1] == "charge", "dual-system formula fuse skips second system before start floor")
            fused_kws = {}
            sh_dual.current_floor = 2
            sh_dual:fuse_system_gifts()
            check(#fused_kws == 2 and fused_kws[1] == "charge" and fused_kws[2] == "tremor", "dual-system formula fuse enters charge then tremor on floor >= start_floor")
            sh_dual.enter_fuse = saved_ef_d
            Auto_r.find_element = saved_find_d

            -- Shop buy after refresh: buys refreshed gifts BEFORE calling replacement_skill
            local order_log = {}
            local sh_ord = require("shared.mirror.in_shop.core").Shop.new({
                team_system = 6,
                shopping_strategy = false,
                do_not_buy = false,
                skill_replacement = true,
                max_keyword_refresh = 0,
                max_normal_refresh = 1,
                ignore_shop = { 0, 0, 0, 0, 0 },
            })
            local ref_done = false
            local saved_cost_o = sh_ord._get_cost
            local saved_rs_o = sh_ord.replacement_skill
            local saved_click_o = Auto_r.click_element
            local saved_find_o = Auto_r.find_element
            local saved_mact_o = Auto_r.mouse_action_with_pos
            local saved_mblk_o = Auto_r.mouse_click_blank
            sh_ord._get_cost = function() return ref_done and 140 or 308 end
            sh_ord.replacement_skill = function() order_log[#order_log + 1] = "skill" end
            Auto_r.mouse_action_with_pos = function() end
            Auto_r.mouse_click_blank = function() end
            Auto_r.find_element = function(path, opts)
                if ref_done and path == "mirror/shop/enhance_gifts/shop_charge.png" then
                    return { { 400, 300 } }
                end
                if path == "mirror/shop/shop_coins_assets.png" then return { 100, 100 } end
                if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                return nil
            end
            Auto_r.click_element = function(path)
                if path == "mirror/shop/refresh_assets.png" and not ref_done then
                    ref_done = true
                    order_log[#order_log + 1] = "refresh"
                    return true
                end
                if path == "mirror/shop/purchase_assets.png" then
                    order_log[#order_log + 1] = "buy"
                    return true
                end
                return false
            end
            sh_ord:buy_gifts()
            check(#order_log == 3 and order_log[1] == "refresh" and order_log[2] == "buy" and order_log[3] == "skill",
                "buy_gifts buys refreshed gift before calling replacement_skill")
            sh_ord._get_cost = saved_cost_o
            sh_ord.replacement_skill = saved_rs_o
            Auto_r.click_element = saved_click_o
            Auto_r.find_element = saved_find_o
            Auto_r.mouse_action_with_pos = saved_mact_o
            Auto_r.mouse_click_blank = saved_mblk_o

            -- Reward card saves diagnostic screenshot once on retry #2 and skips mouse_to_blank while cooling down
            local rc_t = require("shared.mirror.reward_card")
            local saved_now_rc = Auto_r.now_s
            local saved_wall_rc = Auto_r.wall_s
            local saved_click_rc = Auto_r.click_element
            local saved_mclick_rc = Auto_r.mouse_click
            local saved_setm_rc = Auto_r.set_model
            local saved_dbg_rc = Auto_r.save_debug_crop
            local rc_now = 0.0
            local rc_blanks = 0
            local rc_dbg = {}
            local rc_clicks = 0
            Auto_r.now_s = function() return rc_now end
            Auto_r.wall_s = function() return rc_now end
            Auto_r.set_model = function() end
            Auto_r.sleep = function(dt) rc_now = rc_now + (dt or 0.1) end
            Auto_r.take_screenshot = function() rc_now = rc_now + 0.6; return {} end
            Auto_r.mouse_to_blank = function() rc_blanks = rc_blanks + 1 end
            Auto_r.mouse_click = function() rc_clicks = rc_clicks + 1 end
            Auto_r.save_debug_crop = function(tag) rc_dbg[#rc_dbg + 1] = tag; return tag end
            Auto_r.click_element = function(path)
                if path == "mirror/get_reward_card/gain_ego.png" then return true end
                return false
            end
            Auto_r.find_element = function(path)
                if path == "mirror/get_reward_card/get_reward_card_confirm_assets.png" and rc_clicks < 4 then
                    return { 1200, 900 }
                end
                if path == "mirror/road_in_mir/legend_assets.png" and rc_clicks >= 4 then
                    return { 50, 50 }
                end
                return nil
            end
            local rc_ok = rc_t.get_reward_card(3)
            check(rc_ok == true and #rc_dbg == 2 and rc_dbg[1] == "reward_card_enter" and rc_dbg[2] == "reward_card_retry_2" and rc_clicks == 4, "reward_card saves enter once and retry #2 diagnostic screenshot once")
            Auto_r.now_s = saved_now_rc
            Auto_r.wall_s = saved_wall_rc
            Auto_r.click_element = saved_click_rc
            Auto_r.mouse_click = saved_mclick_rc
            Auto_r.set_model = saved_setm_rc
            Auto_r.save_debug_crop = saved_dbg_rc

            -- Debug capture API: forwards category/floor/meta and short-circuits when __LIMBUS_DEBUG_LOGS == false
            local cap_calls = {}
            local prev_dbg_flag = rawget(_G, "__LIMBUS_DEBUG_LOGS")
            rpc_responder = function(op, args)
                if op == "save_debug_crop" then
                    cap_calls[#cap_calls + 1] = args
                    return { ok = true, path = "debug/captures/run1/shop/0001_test.png" }
                end
                return { ok = true }
            end
            _G.__LIMBUS_DEBUG_LOGS = true
            local cap_p = Auto_r.debug_capture("shop", "test_tag", { 1, 2, 3, 4 }, { hit = 2 }, 3)
            check(cap_p == "debug/captures/run1/shop/0001_test.png" and #cap_calls == 1 and cap_calls[1].category == "shop" and cap_calls[1].floor == 3 and cap_calls[1].meta.hit == 2,
                "debug_capture forwards category/floor/meta to save_debug_crop RPC")
            -- Re-test short-circuit behavior using raw save_debug_crop guard
            _G.__LIMBUS_DEBUG_LOGS = false
            local cap_off = Auto_r.save_debug_crop("test_tag", { 1, 2, 3, 4 }, { category = "ocr" })
            check(cap_off == nil and #cap_calls == 1, "save_debug_crop short-circuits with zero RPC when __LIMBUS_DEBUG_LOGS == false")
            _G.__LIMBUS_DEBUG_LOGS = prev_dbg_flag

            -- Empty info log suppression
            local rpc_mod = require("shared.runtime.limbus_auto.rpc")
            local logged_empty = 0
            rpc_responder = function(op)
                if op == "log" then logged_empty = logged_empty + 1 end
                return { ok = true }
            end
            rpc_mod.log("info", "")
            check(logged_empty == 0, "rpc.log drops empty messages")

            -- UTF-8 safe truncation never splits multi-byte characters
            local s_zh = "受到的伤害"
            local t5 = util.utf8_trunc(s_zh, 5)
            local t6 = util.utf8_trunc(s_zh, 6)
            check(t5 == "受" and t6 == "受到", "util.utf8_trunc cuts on UTF-8 codepoint boundaries")

            -- Trials parser handles "受到的伤害", "造成的伤害", and "敌方等级"
            local tr_mod = require("shared.mirror.trials")
            local tr_parsed = tr_mod.parse_trials("敌方等级增加 +2 受到的伤害 -7.5%，造成的伤害 +7.5%")
            local tr_map = {}
            for _, item in ipairs(tr_parsed) do tr_map[item.kind] = item.value end
            check(tr_map.enemy_level == 2 and tr_map.damage_taken == 7.5 and tr_map.damage_dealt == 7.5,
                "trials.parse_trials parses enemy_level, damage_taken(的), damage_dealt(的)")

            -- team_config single-team team_number > 1 auto-clones missing team entry
            local tc_mod = require("shared.mirror.team_config")
            local tc_cfg = {
                teams = { ["1"] = defs.make_team_setting({ team_system = 0 }) },
                teams_active_queue = {},
            }
            tc_mod.apply_mirror_opts(tc_cfg, nil, { team_number = 4, team_system = 5 })
            check(type(tc_cfg.teams["4"]) == "table" and tc_cfg.teams["4"].team_system == 5
                and util.deep_eq(tc_cfg.teams_active_queue, { 4 })
                and tc_cfg.teams_be_select[4] == true,
                "team_config creates missing slot for single-team team_number=4")

            -- enter_fuse waits until keyword modal closes (via keyword_<sys>.png disappearing,
            -- NOT fuse_gift_confirm_assets.png which collides with "✓ 合成" underneath) and re-clicks once
            local sh_fc = in_shop.Shop.new(defs.make_team_setting({ team_system = 5 }))
            local fc_now = 0.0
            local fc_clicks = 0
            local fc_modal_open = true
            local saved_fc_now = Auto_r.now_s
            local saved_fc_click = Auto_r.click_element
            local saved_fc_find = Auto_r.find_element
            local saved_fc_mclick = Auto_r.mouse_click
            local saved_fc_setm = Auto_r.set_model
            Auto_r.now_s = function() return fc_now end
            Auto_r.sleep = function(dt) fc_now = fc_now + (dt or 0.1) end
            Auto_r.set_model = function() end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.mouse_to_blank = function() end
            Auto_r.mouse_click = function() fc_clicks = fc_clicks + 100 end -- must NOT blind-click confirm_still
            Auto_r.click_element = function(path)
                if path == "mirror/shop/keyword/keyword_charge.png" then return true end
                if path == "mirror/shop/fuse_gift_confirm_assets.png" then
                    fc_clicks = fc_clicks + 1
                    if fc_clicks >= 2 then fc_modal_open = false end
                    return true
                end
                return false
            end
            Auto_r.find_element = function(path)
                if path == "mirror/shop/keyword/keyword_charge.png" and fc_modal_open then
                    return { 800, 600 }
                end
                -- Simulate underlying "✓ 合成" colliding with fuse_gift_confirm_assets.png even after close.
                if path == "mirror/shop/fuse_gift_confirm_assets.png" then
                    return { 1120, 870 }
                end
                if path == "mirror/shop/fuse_to_select_keyword_assets.png" and not fc_modal_open then
                    return { 550, 500 }
                end
                return nil
            end
            local fc_ok = sh_fc:enter_fuse("charge")
            check(fc_ok == true and fc_clicks == 2 and not fc_modal_open,
                "enter_fuse detects close via keyword_<sys>.png and ignores colliding checkmark")

            -- Also verify immediate close with colliding underlying checkmark does NOT re-click "✓ 合成"
            fc_now = 0.0
            fc_clicks = 0
            fc_modal_open = false
            local fc_ok2 = sh_fc:enter_fuse("charge")
            check(fc_ok2 == true and fc_clicks == 1,
                "enter_fuse returns immediately without re-clicking underlying checkmark after close")
            Auto_r.now_s = saved_fc_now
            Auto_r.click_element = saved_fc_click
            Auto_r.find_element = saved_fc_find
            Auto_r.mouse_click = saved_fc_mclick
            Auto_r.set_model = saved_fc_setm

            -- buy_gifts prioritizes Tier III gift over Tier II gift and avoids shifting earlier grid items
            local sh_pri = in_shop.Shop.new(defs.make_team_setting({
                team_system = 6,
                max_keyword_refresh = 0,
                max_normal_refresh = 0,
                ignore_shop = { 0, 0, 0, 0, 0 },
            }))
            local clicked_pos = {}
            local saved_p_cost = sh_pri._get_cost
            local saved_p_find = Auto_r.find_element
            local saved_p_click = Auto_r.click_element
            local saved_p_mact = Auto_r.mouse_action_with_pos
            local saved_p_mblk = Auto_r.mouse_click_blank
            local buy_step = 0
            sh_pri._get_cost = function() return buy_step == 0 and 334 or 66 end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.sleep = function() end
            Auto_r.mouse_click_blank = function() end
            Auto_r.mouse_action_with_pos = function(pos) clicked_pos[#clicked_pos + 1] = { pos[1], pos[2] } end
            Auto_r.find_element = function(path, opts)
                if path == "mirror/shop/enhance_gifts/shop_charge.png" then
                    return { { 400, 300 }, { 700, 520 } }
                end
                if path == "mirror/shop/level_III_to_buy.png" then
                    return { { 700, 500 } }
                end
                if path == "mirror/shop/shop_coins_assets.png" then return { 100, 100 } end
                if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                return nil
            end
            Auto_r.click_element = function(path)
                if path == "mirror/shop/purchase_assets.png" then
                    buy_step = buy_step + 1
                    return buy_step == 1
                end
                return false
            end
            sh_pri:buy_gifts()
            check(#clicked_pos >= 2 and clicked_pos[1][1] == 700 and clicked_pos[2][1] == 400,
                "buy_gifts buys Tier III before Tier II without shifting earlier slot coordinates")
            sh_pri._get_cost = saved_p_cost
            Auto_r.find_element = saved_p_find
            Auto_r.click_element = saved_p_click
            Auto_r.mouse_action_with_pos = saved_p_mact
            Auto_r.mouse_click_blank = saved_p_mblk

            -- shop skips duplicate replacement_skill when buy already checked it with no further refresh
            local sh_dup = in_shop.Shop.new(defs.make_team_setting({
                team_system = 5,
                skill_replacement = true,
                do_not_heal = true,
                do_not_sell = true,
                do_not_fuse = true,
                do_not_enhance = true,
                do_not_buy = false,
            }))
            local skill_calls = 0
            sh_dup.buy_gifts = function(self) self._skill_post_buy_checked_floor = self.current_floor end
            sh_dup.replacement_skill = function() skill_calls = skill_calls + 1 end
            rpc_responder = function(op, a)
                if op == "screenshot" then return { ok = true, w = 1920, h = 1080 } end
                if op == "find_element" and a.target == "mirror/road_in_mir/legend_assets.png" then
                    return { found = true, x = 50, y = 50 }
                end
                return { ok = true }
            end
            sh_dup:in_shop(2)
            check(skill_calls == 0, "shop skips duplicate replacement_skill after unrefreshed post-buy check")

            -- event_handling pads sinner_bbox top upward without going below 0
            local ev_pad = require("shared.battle.event_handling")
            local saved_load_ev = Auto_r.load_image
            local saved_bbox_ev = Auto_r.get_bbox
            local saved_win_ev = rawget(cfg_mod.cfg, "set_win_size")
            local seen_crop_y1 = nil
            rawset(cfg_mod.cfg, "set_win_size", 1080)
            Auto_r.load_image = function() return {} end
            Auto_r.get_bbox = function() return { 1, 915, 1413, 1080 } end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.black_out_red = function() end
            Auto_r.mouse_action_with_pos = function() end
            Auto_r.find_element = function(path, opts)
                if path == "event/very_low.png" then
                    seen_crop_y1 = opts and opts.my_crop and opts.my_crop[2]
                    return { 120, 920 }
                end
                return nil
            end
            local ev_inst = ev_pad.EventHandling.new()
            check(ev_inst:decision_event_handling() == true and seen_crop_y1 == 903,
                "event_handling expands sinner_bbox top edge by 12px at 1080p")
            Auto_r.load_image = saved_load_ev
            Auto_r.get_bbox = saved_bbox_ev
            rawset(cfg_mod.cfg, "set_win_size", saved_win_ev)

            -- Wiki/catalog integration tests (Phases 1–3)
            local rd_mod = require("shared.mirror.routes_data")
            do
                local hc_pri = rd_mod.get_priority_gift_ids("haute_couture_charge_tremor_15f_route", 2)
                local hc_pri_set = {}
                for _, gid in ipairs(hc_pri) do hc_pri_set[gid] = true end
                check(hc_pri_set["9055"] and hc_pri_set["9091"] and hc_pri_set["9182"] and hc_pri_set["9703"] and hc_pri_set["9152"] and hc_pri_set["9024"],
                    "routes_data 15F resolves target and recipe material IDs (9055/9091/9182/9703/9152/9024)")
                local hc_5f_pri = rd_mod.get_priority_gift_ids("haute_couture_charge_tremor_route", 2)
                local hc_5f_set = {}
                for _, gid in ipairs(hc_5f_pri) do hc_5f_set[gid] = true end
                check(hc_5f_set["9055"] and hc_5f_set["9075"] and hc_5f_set["9182"] and hc_5f_set["9152"] and hc_5f_set["9024"] and not hc_5f_set["9091"],
                    "routes_data Normal 5F drops forced tremor T4 material 9091 while keeping core targets")
                local hc_prot = rd_mod.get_protected_gift_ids("haute_couture_charge_tremor_15f_route", 2)
                local hc_prot_set = {}
                for _, gid in ipairs(hc_prot) do hc_prot_set[gid] = true end
                check(hc_prot_set["9055"] and hc_prot_set["9092"] and hc_prot_set["9100"] and not hc_prot_set["9091"],
                    "routes_data.get_protected_gift_ids returns only protected target IDs")
            end

            -- buy_gifts prioritizes route priority gift (via match_gift) above generic Tier III
            local sh_gid = in_shop.Shop.new(defs.make_team_setting({
                team_system = 2, -- tremor
                route_id = "haute_couture_charge_tremor_15f_route",
                max_keyword_refresh = 0,
                max_normal_refresh = 0,
                ignore_shop = { 0, 0, 0, 0, 0 },
            }))
            sh_gid.current_floor = 2
            local gid_clicked = {}
            local saved_g_cost = sh_gid._get_cost
            local saved_g_find = Auto_r.find_element
            local saved_g_click = Auto_r.click_element
            local saved_g_mact = Auto_r.mouse_action_with_pos
            local saved_g_mblk = Auto_r.mouse_click_blank
            local saved_g_mg = Auto_r.match_gift
            local g_step = 0
            sh_gid._get_cost = function() return g_step == 0 and 300 or 32 end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.sleep = function() end
            Auto_r.mouse_click_blank = function() end
            Auto_r.mouse_action_with_pos = function(pos) gid_clicked[#gid_clicked + 1] = { pos[1], pos[2] } end
            Auto_r.match_gift = function(opts)
                if opts and opts.crop and opts.crop[3] >= 900 then
                    return { { id = "9091", score = 0.88, x = 900, y = 400, size = 64, tier = 3 } }
                end
                return {}
            end
            Auto_r.find_element = function(path, opts)
                if path == "mirror/shop/enhance_gifts/shop_tremor.png" then
                    return { { 400, 300 }, { 900, 400 } }
                end
                if path == "mirror/shop/level_III_to_buy.png" then
                    return { { 400, 295 } }
                end
                if path == "mirror/shop/shop_coins_assets.png" then return { 100, 100 } end
                if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                return nil
            end
            Auto_r.click_element = function(path)
                if path == "mirror/shop/purchase_assets.png" then
                    g_step = g_step + 1
                    return g_step == 1
                end
                return false
            end
            sh_gid:buy_gifts()
            check(#gid_clicked >= 2 and gid_clicked[1][1] == 900 and gid_clicked[2][1] == 400,
                "buy_gifts buys match_gift priority ID 9091 before generic Tier III")
            sh_gid._get_cost = saved_g_cost
            Auto_r.find_element = saved_g_find
            Auto_r.click_element = saved_g_click
            Auto_r.mouse_action_with_pos = saved_g_mact
            Auto_r.mouse_click_blank = saved_g_mblk
            Auto_r.match_gift = saved_g_mg

            -- buy_gifts skips White Gossypium (9020) via match_gift without OCR
            local sh_wg = in_shop.Shop.new(defs.make_team_setting({
                team_system = 1, -- bleed
                max_keyword_refresh = 0,
                max_normal_refresh = 0,
            }))
            local wg_ocr_calls = 0
            local wg_bought = false
            local saved_wg_cost = sh_wg._get_cost
            local saved_wg_find = Auto_r.find_element
            local saved_wg_click = Auto_r.click_element
            local saved_wg_mact = Auto_r.mouse_action_with_pos
            local saved_wg_mblk = Auto_r.mouse_click_blank
            local saved_wg_mg = Auto_r.match_gift
            local saved_wg_lang = Auto_r.find_language_text
            sh_wg._get_cost = function() return 200 end
            Auto_r.take_screenshot = function() return {} end
            Auto_r.sleep = function() end
            Auto_r.mouse_click_blank = function() end
            Auto_r.mouse_action_with_pos = function() end
            Auto_r.find_language_text = function() wg_ocr_calls = wg_ocr_calls + 1; return false end
            Auto_r.match_gift = function(opts)
                if opts and opts.candidate_ids and opts.candidate_ids[1] == "9020" then
                    return { { id = "9020", score = 0.94, x = 600, y = 400, size = 160, tier = 2 } }
                end
                return {}
            end
            Auto_r.find_element = function(path, opts)
                if path == "mirror/shop/enhance_gifts/shop_bleed.png" then return { { 500, 350 } } end
                if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                return nil
            end
            Auto_r.click_element = function(path)
                if path == "mirror/shop/purchase_assets.png" then wg_bought = true; return true end
                return false
            end
            sh_wg:buy_gifts()
            check(wg_ocr_calls == 0 and wg_bought == true,
                "buy_gifts detects White Gossypium 9020 via match_gift without OCR")
            sh_wg._get_cost = saved_wg_cost
            Auto_r.find_element = saved_wg_find
            Auto_r.click_element = saved_wg_click
            Auto_r.mouse_action_with_pos = saved_wg_mact
            Auto_r.mouse_click_blank = saved_wg_mblk
            Auto_r.match_gift = saved_wg_mg
            Auto_r.find_language_text = saved_wg_lang

            -- sell_gifts protects ID via match_gift without OCR, and fuzzy OCR catches 1-char typo
            local sh_sp = in_shop.Shop.new(defs.make_team_setting({
                team_system = 6, -- charge
                route_id = "haute_couture_charge_tremor_route",
            }))
            sh_sp.shop_sell_list = { "tremor" }
            sh_sp.current_floor = 2
            local sp_ocr_calls = 0
            local sp_sold = 0
            local sp_mode = 1
            local saved_sp_find = Auto_r.find_element
            local saved_sp_click = Auto_r.click_element
            local saved_sp_mclick = Auto_r.mouse_click
            local saved_sp_mblk = Auto_r.mouse_click_blank
            local saved_sp_mg = Auto_r.match_gift
            local saved_sp_lang = Auto_r.find_language_text
            local saved_sp_txt = Auto_r.get_text_from_screenshot
            Auto_r.take_screenshot = function() return {} end
            Auto_r.sleep = function() end
            Auto_r.mouse_click = function() end
            Auto_r.mouse_click_blank = function() end
            Auto_r.find_language_text = function() sp_ocr_calls = sp_ocr_calls + 1; return false end
            Auto_r.get_text_from_screenshot = function() return { "震颤耦命" } end
            Auto_r.match_gift = function()
                if sp_mode == 1 then return { { id = "9092", score = 0.91, x = 800, y = 400, size = 160, tier = 4 } } end
                return {}
            end
            Auto_r.find_element = function(path)
                if path == "mirror/shop/enhance_gifts/tremor.png" then return { 400, 400 } end
                return nil
            end
            Auto_r.click_element = function(path)
                if path == "mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png" then sp_sold = sp_sold + 1; return true end
                return false
            end
            sp_mode = 1
            sh_sp:sell_gifts()
            check(sp_sold == 0 and sp_ocr_calls == 0,
                "sell_gifts protects via match_gift without calling OCR")
            sp_mode = 2
            sh_sp:sell_gifts()
            check(sp_sold == 0 and sp_ocr_calls == 1,
                "sell_gifts catches 1-char OCR typo via fuzzy_best_match fallback")
            Auto_r.find_element = saved_sp_find
            Auto_r.click_element = saved_sp_click
            Auto_r.mouse_click = saved_sp_mclick
            Auto_r.mouse_click_blank = saved_sp_mblk
            Auto_r.match_gift = saved_sp_mg
            Auto_r.find_language_text = saved_sp_lang
            Auto_r.get_text_from_screenshot = saved_sp_txt

            -- skill.lua id_skill_replacement uses match_portrait for hit/miss and falls back to OCR
            local sh_sk = in_shop.Shop.new(defs.make_team_setting({
                team_system = 5,
                sinner_order = { 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0 }, -- Ryoshu (4)
                skill_replacement = true,
                skill_replacement_select = 0,
            }))
            local sk_replaced = 0
            local sk_ocr = 0
            local sk_case = 1
            local saved_sk_find = Auto_r.find_element
            local saved_sk_mclick = Auto_r.mouse_click
            local saved_sk_mp = Auto_r.match_portrait
            local saved_sk_lang = Auto_r.find_language_text
            local saved_sk_rep = sh_sk._replace_selected_skill
            local saved_sk_txt = Auto_r.get_text_from_screenshot
            sh_sk._replace_selected_skill = function() sk_replaced = sk_replaced + 1 end
            Auto_r.sleep = function() end
            Auto_r.mouse_click = function() end
            Auto_r.find_element = function() return { 935, 470 } end
            Auto_r.find_language_text = function() sk_ocr = sk_ocr + 1; return sk_case == 3 end
            Auto_r.get_text_from_screenshot = function() return {} end
            Auto_r.match_portrait = function()
                if sk_case == 1 then return { { id = "10401", score = 0.96, x = 935, y = 396, size = 72, tier = 1 } } end
                if sk_case == 2 then return { { id = "10201", score = 0.97, x = 935, y = 396, size = 72, tier = 1 } } end
                return {}
            end
            sk_case = 1; sh_sk:id_skill_replacement("mirror/shop/skill_replacement_assets.png")
            sk_case = 2; sh_sk:id_skill_replacement("mirror/shop/skill_replacement_assets.png")
            sk_case = 3; sh_sk:id_skill_replacement("mirror/shop/skill_replacement_assets.png")
            check(sk_replaced == 2 and sk_ocr == 1,
                "skill.lua match_portrait hits target(10401) and skips non-target(10201) without OCR, falls back on miss")
            sh_sk._replace_selected_skill = saved_sk_rep
            Auto_r.find_element = saved_sk_find
            Auto_r.mouse_click = saved_sk_mclick
            Auto_r.match_portrait = saved_sk_mp
            Auto_r.find_language_text = saved_sk_lang
            Auto_r.get_text_from_screenshot = saved_sk_txt

            -- util.levenshtein, fuzzy_best_match, select_theme_pack fuzzy, and trials fuzzy
            check(util.levenshtein("地狱鸡", "地狱鸣") == 1, "util.levenshtein UTF-8 edit distance")
            local stp_mod = require("shared.mirror.select_theme_pack")
            local fz_pack = stp_mod._fuzzy_match_theme_pack({ "地狱鸣" }, { weights = { ["地狱鸡"] = 3 }, entries = { { "地狱鸡", 3 } } })
            check(fz_pack ~= nil and fz_pack.canonical == "地狱鸡" and fz_pack.value == 3,
                "select_theme_pack fuzzy snaps '地狱鸣' -> '地狱鸡' (w=3)")
            local fz_pack2 = stp_mod._fuzzy_match_theme_pack({ "被遗忘老们" }, { weights = { ["遗忘"] = 2 }, entries = { { "遗忘", 2 } } })
            check(fz_pack2 ~= nil and fz_pack2.canonical == "被遗忘者们" and fz_pack2.value == 2,
                "select_theme_pack fuzzy snaps '被遗忘老们' -> '被遗忘者们' (w=2)")
            local tr_fz = tr_mod.parse_trials("硬币威刀 +1")
            check(#tr_fz == 1 and tr_fz[1].kind == "coin_power" and tr_fz[1].value == 1,
                "trials.parse_trials fuzzy matches 1-char CJK OCR typo '硬币威刀'")

            -- Built-in fusion recipes + fuse_system candidate priority and material protection
            do
                local rec_mod = require("shared.mirror.recipes_data")
                local r9100 = rec_mod.get_recipe("9100")
                local r9092 = rec_mod.get_recipe("9092")
                local r9090 = rec_mod.get_recipe("9090")
                local ch_recs = rec_mod.get_recipes_for_keyword("charge")
                check(r9100 ~= nil and #r9100.recipes == 1 and table.concat(r9100.recipes[1], "+") == "9069+9099+9182",
                    "recipes_data contains 9100 (9069+9099+9182)")
                check(r9092 ~= nil and #r9092.recipes == 1 and table.concat(r9092.recipes[1], "+") == "9031+9091+9165",
                    "recipes_data contains 9092 (9031+9091+9165)")
                check(r9090 ~= nil and #r9090.recipes == 2 and #ch_recs >= 3,
                    "recipes_data preserves multi-variant recipes (9090) and keyword index (charge)")

                local sh_fs = in_shop.Shop.new(defs.make_team_setting({
                    team_system = 6, -- charge
                    route_id = "haute_couture_charge_tremor_route",
                }))
                sh_fs.current_floor = 2
                local fs_cands, fs_prot = sh_fs:_build_candidate_recipes("charge")
                check(#fs_cands > 0 and fs_cands[1].resultId == "9100" and fs_cands[1].is_route == true
                    and fs_prot["9069"] and fs_prot["9099"] and fs_prot["9182"],
                    "fuse_system prioritizes active route recipe 9100 and protects its materials")
                local fs_owned_prot = {
                    ["9069"] = { x = 1017, y = 440, score = 0.90 },
                    ["9099"] = { x = 1161, y = 440, score = 0.90 },
                    ["9182"] = { x = 1305, y = 440, score = 0.90 },
                }
                local hit_rec, hit_mats, hit_slots = sh_fs._find_ready_recipe(fs_cands, fs_owned_prot, fs_prot)
                check(hit_rec ~= nil and hit_rec.resultId == "9100" and #hit_mats == 3 and #hit_slots == 3,
                    "fuse_system matches ready route recipe 9100 with 3 slots")
                local fake_generic = {
                    { resultId = "9999", nameZh = "mock", tier = 3, variants = { { "9069", "9132" } }, is_route = false },
                }
                local blocked_rec = sh_fs._find_ready_recipe(fake_generic, {
                    ["9069"] = { x = 1017, y = 440, score = 0.90 },
                    ["9132"] = { x = 1161, y = 440, score = 0.90 },
                }, fs_prot)
                check(blocked_rec == nil,
                    "fuse_system blocks lower-tier generic recipe from consuming protected route material 9069")
            end

            -- ocr_dict_data.IDENTITY_IDS covers all 200 identities and skill.lua passes them to match_portrait
            do
                local dict_mod = require("shared.mirror.ocr_dict_data")
                local has_10117 = false
                for _, iid in ipairs(dict_mod.IDENTITY_IDS or {}) do
                    if iid == "10117" then has_10117 = true break end
                end
                check(type(dict_mod.IDENTITY_IDS) == "table" and #dict_mod.IDENTITY_IDS == 200 and has_10117,
                    "ocr_dict_data.IDENTITY_IDS contains all 200 identities including 10117")
                local seen_id_count = 0
                local seen_10117 = false
                local saved_sk2_find = Auto_r.find_element
                local saved_sk2_mclick = Auto_r.mouse_click
                local saved_sk2_mp = Auto_r.match_portrait
                local saved_sk2_rep = sh_sk._replace_selected_skill
                sh_sk._replace_selected_skill = function() end
                Auto_r.find_element = function() return { 935, 470 } end
                Auto_r.mouse_click = function() end
                Auto_r.match_portrait = function(opts)
                    local cids = opts and opts.candidate_ids or {}
                    seen_id_count = #cids
                    for _, iid in ipairs(cids) do
                        if iid == "10117" then seen_10117 = true break end
                    end
                    return { { id = "10117", score = 0.95, x = 935, y = 396, size = 72, tier = 1 } }
                end
                sh_sk:id_skill_replacement("mirror/shop/skill_replacement_assets.png")
                check(seen_id_count == 200 and seen_10117 == true,
                    "skill.lua passes all 200 IDENTITY_IDS (incl. 10117) to match_portrait")
                sh_sk._replace_selected_skill = saved_sk2_rep
                Auto_r.find_element = saved_sk2_find
                Auto_r.mouse_click = saved_sk2_mclick
                Auto_r.match_portrait = saved_sk2_mp
            end

            -- select_theme_pack refreshes neutral w=0 packs when route has preferred packs and refreshes remain
            check(stp_mod._should_select_immediately(0, 1, true, 2) == false,
                "select_theme_pack refreshes w=0 when route has preferred packs and refreshes remain")
            check(stp_mod._should_select_immediately(0, 1, false, 2) == true,
                "select_theme_pack keeps immediate select on w=0 without route prefs")
            check(stp_mod._should_select_immediately(0, 1, true, 0) == true,
                "select_theme_pack selects w=0 immediately when no refreshes remain")

            -- buy_gifts waits for base/connecting_assets.png to clear after purchase confirm
            do
                local sh_conn = in_shop.Shop.new(defs.make_team_setting({
                    team_system = 6,
                    max_keyword_refresh = 0,
                    max_normal_refresh = 0,
                }))
                local conn_now = 0.0
                local conn_polls = 0
                local saved_c_cost = sh_conn._get_cost
                local saved_c_find = Auto_r.find_element
                local saved_c_click = Auto_r.click_element
                local saved_c_mact = Auto_r.mouse_action_with_pos
                local saved_c_mblk = Auto_r.mouse_click_blank
                local saved_c_now = Auto_r.now_s
                local saved_c_sleep = Auto_r.sleep
                local saved_c_take = Auto_r.take_screenshot
                sh_conn._get_cost = function() return 100 end
                Auto_r.now_s = function() return conn_now end
                Auto_r.sleep = function(dt) conn_now = conn_now + (dt or 0.1) end
                Auto_r.take_screenshot = function() return {} end
                Auto_r.mouse_action_with_pos = function() end
                Auto_r.mouse_click_blank = function() end
                Auto_r.find_element = function(path, opts)
                    if path == "mirror/shop/enhance_gifts/shop_charge.png" then return { { 500, 350 } } end
                    if path == "base/connecting_assets.png" then
                        conn_polls = conn_polls + 1
                        return conn_polls <= 2 and { 1700, 108 } or nil
                    end
                    if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                    return nil
                end
                Auto_r.click_element = function(path)
                    return path == "mirror/shop/purchase_assets.png"
                end
                sh_conn:buy_gifts()
                check(conn_polls >= 3 and conn_now >= 0.5,
                    "buy_gifts waits for CONNECTING indicator to clear after purchase")
                sh_conn._get_cost = saved_c_cost
                Auto_r.find_element = saved_c_find
                Auto_r.click_element = saved_c_click
                Auto_r.mouse_action_with_pos = saved_c_mact
                Auto_r.mouse_click_blank = saved_c_mblk
                Auto_r.now_s = saved_c_now
                Auto_r.sleep = saved_c_sleep
                Auto_r.take_screenshot = saved_c_take
            end

            -- ego_gift_to_power_up + enhance_gifts coin-box arrow/red pre-check (no extra clicks on maxed/unaffordable)
            do
                local sh_pu = in_shop.Shop.new(defs.make_team_setting({ team_system = 6 }))
                sh_pu.enhance_gifts_list = { { 1100, 400 } }
                local saved_pu_find = Auto_r.find_element
                local saved_pu_click = Auto_r.click_element
                local saved_pu_reg = Auto_r.find_regions_by_color
                local saved_pu_mclick = Auto_r.mouse_click
                local saved_pu_sleep = Auto_r.sleep
                local saved_pu_take = Auto_r.take_screenshot
                local saved_pu_mblk = Auto_r.mouse_to_blank
                local pu_slot = 0
                local pu_clicks = 0
                local pu_confirms = 0
                local pu_slot_clicks = {}
                local pu_stage = 0 -- slot 1 upgrades twice then no_arrow; slot 2 red; slot 3 no_arrow
                Auto_r.take_screenshot = function() return {} end
                Auto_r.sleep = function() end
                Auto_r.mouse_to_blank = function() end
                Auto_r.mouse_click = function(pos)
                    pu_slot_clicks[#pu_slot_clicks + 1] = { pos[1], pos[2] }
                    if pos[1] == 1100 then pu_slot = 1
                    elseif pos[1] == 1244 then pu_slot = 2
                    elseif pos[1] == 1388 then pu_slot = 3
                    end
                end
                Auto_r.find_element = function(path)
                    if path == "mirror/shop/sort_button_assets.png" then return { 1600, 238 } end
                    if path == "mirror/shop/enhance_gifts/charge.png" then
                        return { { 1100, 400 }, { 1244, 400 }, { 1388, 400 } }
                    end
                    if path == "mirror/shop/enhance_cost_arrow.png" then
                        if pu_slot == 1 and pu_stage < 2 then return { 1560, 154 } end
                        if pu_slot == 2 then return { 1560, 154 } end
                        return nil
                    end
                    if path == "mirror/shop/power_up_confirm_assets.png" then return nil end
                    return nil
                end
                local seen_red_roi = nil
                Auto_r.find_regions_by_color = function(roi)
                    seen_red_roi = roi
                    if pu_slot == 2 then return { { 1595, 160, 791 } } end
                    return {}
                end
                Auto_r.click_element = function(path)
                    if path == "mirror/shop/power_up_assets.png" then
                        pu_clicks = pu_clicks + 1
                        return true
                    end
                    if path == "mirror/shop/power_up_confirm_assets.png" then
                        pu_confirms = pu_confirms + 1
                        pu_stage = pu_stage + 1
                        return true
                    end
                    return false
                end
                sh_pu:enhance_gifts()
                check(pu_slot == 3 and pu_clicks == 2 and pu_confirms == 2
                    and seen_red_roi ~= nil and seen_red_roi[1] == 2000 and seen_red_roi[3] == 2320,
                    "enhance_gifts upgrades twice then skips red & no_arrow slots with 1440p red_roi")
                Auto_r.find_element = saved_pu_find
                Auto_r.click_element = saved_pu_click
                Auto_r.find_regions_by_color = saved_pu_reg
                Auto_r.mouse_click = saved_pu_mclick
                Auto_r.sleep = saved_pu_sleep
                Auto_r.take_screenshot = saved_pu_take
                Auto_r.mouse_to_blank = saved_pu_mblk
            end

            -- operation.lua: retry popup does not latch click_rate=true; click_rate clicks gear_right & checks retry
            do
                local op_mod = require("shared.battle.battle_parts.operation")
                local retry_mod = require("shared.system.retry")
                local saved_op_retry = retry_mod.retry
                local saved_op_find = Auto_r.find_element
                local saved_op_click = Auto_r.click_element
                local saved_op_mclick = Auto_r.mouse_click
                local saved_op_key = Auto_r.key_press
                local saved_op_sleep = Auto_r.sleep
                local saved_op_now = Auto_r.now_s
                local saved_op_wall = Auto_r.wall_s
                local saved_op_take = Auto_r.take_screenshot
                local saved_op_blk = Auto_r.mouse_click_blank
                local op_now = 0.0
                local op_retry_calls = 0
                local op_gear_clicks = 0
                retry_mod.retry = function() op_retry_calls = op_retry_calls + 1; return true end
                Auto_r.now_s = function() return op_now end
                Auto_r.wall_s = function() return op_now end
                Auto_r.sleep = function(dt) op_now = op_now + (dt or 0.1) end
                Auto_r.take_screenshot = function() return {} end
                Auto_r.mouse_click_blank = function() end
                Auto_r.mouse_click = function() end
                Auto_r.key_press = function() end
                Auto_r.click_element = function(path)
                    if path == "battle/gear_right.png" then op_gear_clicks = op_gear_clicks + 1; return true end
                    return false
                end
                Auto_r.find_element = function(path)
                    if path == "base/retry_countdown.png" then return { 1044, 701 } end
                    return nil
                end
                local fake_b = {
                    use_damage_p = false,
                    mouse_click_rate = false,
                    defense_all_time = false,
                }
                op_mod.battle_operation(fake_b, { first_turn = false, turn_index = 2 })
                check(op_retry_calls == 1 and fake_b.mouse_click_rate == false,
                    "operation.lua calls retry() on server error popup without latching click_rate=true")

                fake_b.mouse_click_rate = true
                op_retry_calls = 0
                op_gear_clicks = 0
                op_mod.battle_operation(fake_b, { first_turn = false, turn_index = 3 })
                check(op_gear_clicks == 1 and op_retry_calls == 1,
                    "operation.lua click_rate mode still clicks gear_right and invokes retry() on popup")

                retry_mod.retry = saved_op_retry
                Auto_r.find_element = saved_op_find
                Auto_r.click_element = saved_op_click
                Auto_r.mouse_click = saved_op_mclick
                Auto_r.key_press = saved_op_key
                Auto_r.sleep = saved_op_sleep
                Auto_r.now_s = saved_op_now
                Auto_r.wall_s = saved_op_wall
                Auto_r.take_screenshot = saved_op_take
                Auto_r.mouse_click_blank = saved_op_blk
            end

            -- buy_gifts waits until ego_gift_get_confirm_assets.png actually disappears
            do
                local sh_bm = in_shop.Shop.new(defs.make_team_setting({
                    team_system = 6,
                    max_keyword_refresh = 0,
                    max_normal_refresh = 0,
                }))
                local bm_now = 0.0
                local bm_conf_clicks = 0
                local saved_bm_cost = sh_bm._get_cost
                local saved_bm_find = Auto_r.find_element
                local saved_bm_click = Auto_r.click_element
                local saved_bm_mact = Auto_r.mouse_action_with_pos
                local saved_bm_mblk = Auto_r.mouse_click_blank
                local saved_bm_now = Auto_r.now_s
                local saved_bm_sleep = Auto_r.sleep
                local saved_bm_take = Auto_r.take_screenshot
                sh_bm._get_cost = function() return 100 end
                Auto_r.now_s = function() return bm_now end
                Auto_r.sleep = function(dt) bm_now = bm_now + (dt or 0.1) end
                Auto_r.take_screenshot = function() return {} end
                Auto_r.mouse_action_with_pos = function() end
                Auto_r.mouse_click_blank = function() end
                Auto_r.click_element = function(path)
                    if path == "mirror/shop/purchase_assets.png" then return true end
                    if path == "mirror/road_in_mir/ego_gift_get_confirm_assets.png" then
                        bm_conf_clicks = bm_conf_clicks + 1
                        return bm_conf_clicks <= 2
                    end
                    return false
                end
                Auto_r.find_element = function(path, opts)
                    if path == "mirror/shop/enhance_gifts/shop_charge.png" then return { { 500, 350 } } end
                    if path == "mirror/road_in_mir/ego_gift_get_confirm_assets.png" then
                        return bm_conf_clicks < 2 and { 902, 798 } or nil
                    end
                    if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                    return nil
                end
                sh_bm:buy_gifts()
                check(bm_conf_clicks == 2,
                    "buy_gifts re-clicks ego_gift_get_confirm_assets until popup closes")
                sh_bm._get_cost = saved_bm_cost
                Auto_r.find_element = saved_bm_find
                Auto_r.click_element = saved_bm_click
                Auto_r.mouse_action_with_pos = saved_bm_mact
                Auto_r.mouse_click_blank = saved_bm_mblk
                Auto_r.now_s = saved_bm_now
                Auto_r.sleep = saved_bm_sleep
                Auto_r.take_screenshot = saved_bm_take
            end

            -- skill._replace_selected_skill waits for shop_coins_assets after confirm
            ;(function()
                local sh_sw = in_shop.Shop.new(defs.make_team_setting({
                    team_system = 6,
                    skill_replacement_mode = 1,
                }))
                local sw_now = 0.0
                local sw_polls = 0
                local saved_sw_find = Auto_r.find_element
                local saved_sw_click = Auto_r.click_element
                local saved_sw_mclick = Auto_r.mouse_click
                local saved_sw_now = Auto_r.now_s
                local saved_sw_sleep = Auto_r.sleep
                Auto_r.now_s = function() return sw_now end
                Auto_r.sleep = function(dt) sw_now = sw_now + (dt or 0.1) end
                Auto_r.mouse_click = function() end
                Auto_r.click_element = function(path)
                    return path == "mirror/shop/skill_replacement_confirm_assets.png"
                end
                Auto_r.find_element = function(path, opts)
                    if path == "mirror/shop/skill_replacement_coins.png" and opts and opts.find_type == "image_with_multiple_targets" then
                        return { { 700, 500 }, { 900, 500 }, { 1100, 500 } }
                    end
                    if path == "mirror/shop/shop_coins_assets.png" then
                        sw_polls = sw_polls + 1
                        return sw_polls >= 2 and { 800, 200 } or nil
                    end
                    return nil
                end
                sh_sw:_replace_selected_skill()
                check(sh_sw._skill_last_confirmed == true and sw_polls == 2,
                    "skill replace waits for shop_coins_assets after modal confirm")
                Auto_r.find_element = saved_sw_find
                Auto_r.click_element = saved_sw_click
                Auto_r.mouse_click = saved_sw_mclick
                Auto_r.now_s = saved_sw_now
                Auto_r.sleep = saved_sw_sleep
            end)()

            -- fuse_system fuses recipe 9100 when materials span page 1 (9099, 9182) and bottom page 3 (9069)
            ;(function()
                local cfg_xp = require("shared.runtime.limbus_cfg").cfg
                local saved_xp_win = rawget(cfg_xp, "set_win_size")
                rawset(cfg_xp, "set_win_size", 1080)
                local sh_xp = in_shop.Shop.new(defs.make_team_setting({
                    team_system = 6,
                    route_id = "haute_couture_charge_tremor_route",
                    only_system_fuse = true,
                    do_not_fuse = false,
                }))
                sh_xp.current_floor = 2
                local xp_page = 1
                local xp_clicks = {}
                local xp_drags = {}
                local xp_confirmed = false
                local saved_xp_ef = sh_xp.enter_fuse
                local saved_xp_find = Auto_r.find_element
                local saved_xp_drag = Auto_r.mouse_drag
                local saved_xp_match = Auto_r.match_gift
                local saved_xp_mclick = Auto_r.mouse_click
                local saved_xp_click = Auto_r.click_element
                local saved_xp_take = Auto_r.take_screenshot
                local saved_xp_blk = Auto_r.mouse_click_blank
                local saved_xp_mto = Auto_r.mouse_to_blank
                local saved_xp_sleep = Auto_r.sleep
                local saved_xp_setm = Auto_r.set_model
                sh_xp.enter_fuse = function() return true end
                Auto_r.set_model = function() end
                Auto_r.sleep = function() end
                Auto_r.take_screenshot = function() return {} end
                Auto_r.mouse_click_blank = function() end
                Auto_r.mouse_to_blank = function() end
                Auto_r.mouse_drag = function(_, opts)
                    local dy = opts and opts.dy or 0
                    xp_drags[#xp_drags + 1] = dy
                    if dy <= -300 then xp_page = 1
                    elseif dy >= 300 then xp_page = 3
                    elseif dy > 0 then xp_page = 2 end
                end
                Auto_r.find_element = function(path, opts)
                    if path == "mirror/shop/gifts_list_block.png" then return { 1700, 440 + xp_page * 40 } end
                    if path == "mirror/shop/fuse_label.png" and opts and opts.find_type == "image_with_multiple_targets" then
                        return { { 1000, 400 }, { 1144, 400 } }
                    end
                    return nil
                end
                Auto_r.match_gift = function(opts)
                    if xp_confirmed then return {} end
                    local c = opts and opts.crop or { 0, 0, 0, 0 }
                    local cx = math.floor((c[1] + c[3]) / 2)
                    local cy = math.floor((c[2] + c[4]) / 2)
                    if xp_page == 1 then
                        if math.abs(cx - 1017) < 20 and math.abs(cy - 440) < 20 then return { { id = "9099", score = 0.90 } } end
                        if math.abs(cx - 1161) < 20 and math.abs(cy - 440) < 20 then return { { id = "9182", score = 0.90 } } end
                    elseif xp_page == 3 then
                        if math.abs(cx - 1305) < 20 and math.abs(cy - 577) < 20 then return { { id = "9069", score = 0.90 } } end
                    end
                    return {}
                end
                Auto_r.mouse_click = function(pos)
                    xp_clicks[#xp_clicks + 1] = string.format("p%d:%d,%d", xp_page, math.floor(pos[1]), math.floor(pos[2]))
                end
                Auto_r.click_element = function(path)
                    if path == "mirror/road_in_mir/ego_gift_get_confirm_assets.png" then
                        xp_confirmed = true
                        return true
                    end
                    return false
                end
                sh_xp:fuse_system_gifts()
                check(xp_confirmed and #xp_clicks == 3
                    and xp_clicks[1] == "p3:1305,577"
                    and (xp_clicks[2] == "p1:1017,440" or xp_clicks[3] == "p1:1017,440")
                    and (xp_clicks[2] == "p1:1161,440" or xp_clicks[3] == "p1:1161,440"),
                    "fuse_system clicks cross-page 9100 materials (page 3 then page 1) and confirms")
                sh_xp.enter_fuse = saved_xp_ef
                Auto_r.find_element = saved_xp_find
                Auto_r.mouse_drag = saved_xp_drag
                Auto_r.match_gift = saved_xp_match
                Auto_r.mouse_click = saved_xp_mclick
                Auto_r.click_element = saved_xp_click
                Auto_r.take_screenshot = saved_xp_take
                Auto_r.mouse_click_blank = saved_xp_blk
                Auto_r.mouse_to_blank = saved_xp_mto
                Auto_r.sleep = saved_xp_sleep
                Auto_r.set_model = saved_xp_setm
                rawset(cfg_xp, "set_win_size", saved_xp_win)
            end)()

            -- buy_gifts records pre-purchase money_start and waits for shop_coins_assets after post-refresh skill replace
            ;(function()
                local sh_ms = in_shop.Shop.new(defs.make_team_setting({
                    team_system = 6,
                    shopping_strategy = false,
                    do_not_buy = false,
                    skill_replacement = true,
                    max_keyword_refresh = 0,
                    max_normal_refresh = 1,
                }))
                local ms_bought = false
                local ms_ref = false
                local ms_coin_wait = 0
                local ms_after_skill = false
                local ms_cost_calls = 0
                local saved_ms_cost = sh_ms._get_cost
                local saved_ms_rs = sh_ms.replacement_skill
                local saved_ms_find = Auto_r.find_element
                local saved_ms_click = Auto_r.click_element
                local saved_ms_mact = Auto_r.mouse_action_with_pos
                local saved_ms_mblk = Auto_r.mouse_click_blank
                local saved_ms_now = Auto_r.now_s
                local saved_ms_sleep = Auto_r.sleep
                local saved_ms_take = Auto_r.take_screenshot
                local ms_now = 0.0
                sh_ms._get_cost = function()
                    ms_cost_calls = ms_cost_calls + 1
                    if not ms_bought then return 350 end
                    if not ms_ref then return 250 end
                    return 120
                end
                sh_ms.replacement_skill = function()
                    ms_after_skill = true
                    ms_coin_wait = 0
                end
                Auto_r.now_s = function() return ms_now end
                Auto_r.sleep = function(dt) ms_now = ms_now + (dt or 0.1) end
                Auto_r.take_screenshot = function() return {} end
                Auto_r.mouse_action_with_pos = function() end
                Auto_r.mouse_click_blank = function() end
                Auto_r.find_element = function(path, opts)
                    if path == "mirror/shop/shop_coins_assets.png" then
                        if ms_after_skill then
                            ms_coin_wait = ms_coin_wait + 1
                            return ms_coin_wait >= 2 and { 800, 200 } or nil
                        end
                        return { 800, 200 }
                    end
                    if not ms_bought and path == "mirror/shop/enhance_gifts/shop_charge.png" then
                        return { { 500, 350 } }
                    end
                    if opts and opts.find_type == "image_with_multiple_targets" then return {} end
                    return nil
                end
                Auto_r.click_element = function(path)
                    if path == "mirror/shop/purchase_assets.png" then
                        ms_bought = true
                        return true
                    end
                    if path == "mirror/shop/refresh_assets.png" and not ms_ref then
                        ms_ref = true
                        return true
                    end
                    return false
                end
                sh_ms:buy_gifts()
                check(ms_cost_calls >= 3 and ms_after_skill and ms_coin_wait == 2,
                    "buy_gifts samples pre-buy money_start and waits for shop_coins_assets after post-refresh skill replace")
                sh_ms._get_cost = saved_ms_cost
                sh_ms.replacement_skill = saved_ms_rs
                Auto_r.find_element = saved_ms_find
                Auto_r.click_element = saved_ms_click
                Auto_r.mouse_action_with_pos = saved_ms_mact
                Auto_r.mouse_click_blank = saved_ms_mblk
                Auto_r.now_s = saved_ms_now
                Auto_r.sleep = saved_ms_sleep
                Auto_r.take_screenshot = saved_ms_take
            end)()

            -- Low-starlight 15F Ryoshu route prefers check-up on F6-7, penalizes it on F8+, avoids electric sheep on F10+
            ;(function()
                local rd = require("shared.mirror.routes_data")
                local stp = require("shared.mirror.select_theme_pack")
                local r15 = rd.get_route("hos_ryoshu_solo_15f_low_starlight_route")
                local has_9280 = false
                for _, rec in ipairs(r15 and r15.fusionRecipes or {}) do
                    if rec.resultGiftId == "9280" and rec.materialIds and #rec.materialIds == 3 then
                        has_9280 = true
                        break
                    end
                end
                local ov7 = stp._build_route_pack_overrides("hos_ryoshu_solo_15f_low_starlight_route", 7, true)
                local ov8 = stp._build_route_pack_overrides("hos_ryoshu_solo_15f_low_starlight_route", 8, true)
                local ov10 = stp._build_route_pack_overrides("hos_ryoshu_solo_15f_low_starlight_route", 10, true)
                check(r15 ~= nil and has_9280 and ov7 ~= nil and (ov7["体检"] or 0) > 0
                    and ov8 ~= nil and ov8["定期体检"] == -5 and ov8["体检"] == -5
                    and ov10 ~= nil and ov10["电羊"] == -5 and ov10["不思观望"] == -5 and ov10["定期体检"] == -5,
                    "hos_ryoshu_solo_15f_low_starlight_route resolves 9280 and avoids check-up on F8+ and wipe packs on F10+")
            end)()

            -- 15F parallel stacking mode: auto-enables hard_mode, toggles ON once, confirms extreme popup, guards risky events
            ;(function()
                local saved_hm = rawget(cfg_mod.cfg, "hard_mirror")
                rawset(cfg_mod.cfg, "hard_mirror", false)
                local mc = require("shared.mirror.core")
                local mr = require("shared.mirror.run")
                local mrd = require("shared.mirror.road")
                local m15 = mc.Mirror.new(defs.make_team_setting({
                    team_system = 4,
                    strategy_id = "ryoshu_pseudo_solo",
                    defense_for_solo = true,
                    route_id = "hos_ryoshu_solo_15f_low_starlight_route",
                    floor_count = 15,
                    observe_ego_gift = true,
                    observe_ego_gift_selected = { "spiderweb_entangled_in_red" },
                }), 5)
                local m5 = mc.Mirror.new(defs.make_team_setting({
                    team_system = 4,
                    floor_count = 5,
                }), 1)
                check(m15.floor_count == 15 and m15.parallel_mode == true and m15.hard_mode == true
                    and m5.floor_count == 5 and m5.parallel_mode == false and m5.hard_mode == false,
                    "Mirror.new enables parallel_mode and hard_mode for floor_count=15 while keeping 5F normal")

                -- Toggle logic: ON when want_parallel=true and OFF detected, no flap after already toggled
                local saved_gb = Auto_r.get_bbox
                local saved_fte = Auto_r.find_text_element
                local saved_ce = Auto_r.click_element
                local saved_mc = Auto_r.mouse_click
                local saved_sl = Auto_r.sleep
                local toggle_clicks = 0
                local popup_clicks = 0
                Auto_r.sleep = function() end
                Auto_r.get_bbox = function() return { 1500, 480, 1680, 520 } end
                Auto_r.find_text_element = function(terms, _)
                    if type(terms) == "table" and terms[1] == "极限" then
                        return { 960, 720 }
                    end
                    return true -- "off" matched
                end
                Auto_r.click_element = function(path)
                    if path == "mirror/road_to_mir/infinity_mirror_enter_assets.png" then
                        toggle_clicks = toggle_clicks + 1
                        return true
                    end
                    return false
                end
                local tog1, act1 = mc._ensure_parallel_toggle(true, false)
                local tog2, act2 = mc._ensure_parallel_toggle(true, tog1)
                check(tog1 == true and act1 == true and tog2 == true and act2 == false and toggle_clicks == 1,
                    "ensure_parallel_toggle flips ON once for 15F mode without flapping")

                Auto_r.mouse_click = function() popup_clicks = popup_clicks + 1 end
                local ok_pop = mr._handle_parallel_popup(m15)
                check(ok_pop == true and popup_clicks == 1,
                    "handle_parallel_popup clicks extreme button for 15F mode")

                local saved_fte_pop = Auto_r.find_text_element
                Auto_r.find_text_element = function(terms, crop)
                    if type(terms) == "table" and terms[1] == "平行叠加" then
                        return { 900, 400 }
                    end
                    return saved_fte_pop(terms, crop)
                end
                check(mr._has_parallel_popup() == true,
                    "has_parallel_popup detects parallel stacking dialog text")
                Auto_r.find_text_element = function() return false end
                check(mr._has_parallel_popup() == false,
                    "has_parallel_popup ignores non-popup screens")
                local before_fallback = popup_clicks
                ok_pop = mr._handle_parallel_popup(m15)
                check(ok_pop == true and popup_clicks == before_fallback + 1,
                    "handle_parallel_popup falls back to coordinate click when OCR misses confirm button")
                Auto_r.find_text_element = saved_fte_pop

                -- 10F extreme-mode constraint setup screen: detect title OCR and click 挑战 button
                local saved_fte_con = Auto_r.find_text_element
                local saved_mc_con = Auto_r.mouse_click
                local con_clicks = {}
                Auto_r.mouse_click = function(pt)
                    con_clicks[#con_clicks + 1] = { pt[1], pt[2] }
                end
                Auto_r.find_text_element = function(terms)
                    if type(terms) == "table" and terms[1] == "设置制约" then
                        return { 228, 117 }
                    end
                    if type(terms) == "table" and terms[1] == "挑战" then
                        return { 1703, 977 }
                    end
                    return false
                end
                check(mr._handle_constraint_setup_screen(m15) == true and #con_clicks == 1
                    and con_clicks[1][1] == 1703 and con_clicks[1][2] == 977,
                    "handle_constraint_setup_screen clicks challenge button on constraint setup page")
                con_clicks = {}
                Auto_r.find_text_element = function(terms)
                    if type(terms) == "table" and terms[1] == "设置制约" then
                        return { 228, 117 }
                    end
                    return false
                end
                local cw_con = math.floor(((tonumber(cfg_mod.cfg.set_win_size) or 1080)) * 16 / 9)
                local ch_con = tonumber(cfg_mod.cfg.set_win_size) or 1080
                check(mr._handle_constraint_setup_screen(m15) == true and #con_clicks == 1
                    and con_clicks[1][1] == math.floor(cw_con * 0.909)
                    and con_clicks[1][2] == math.floor(ch_con * 0.904),
                    "handle_constraint_setup_screen falls back to coordinate click when OCR misses challenge")
                con_clicks = {}
                Auto_r.find_text_element = function() return false end
                check(mr._handle_constraint_setup_screen(m15) == false and #con_clicks == 0,
                    "handle_constraint_setup_screen ignores other screens")
                Auto_r.find_text_element = saved_fte_con
                Auto_r.mouse_click = saved_mc_con

                -- Less-than-100% exploration end reward popup: OCR title and click popup 领取 button
                local saved_fte_pop2 = Auto_r.find_text_element
                local saved_mc_pop2 = Auto_r.mouse_click
                local saved_sl_pop2 = Auto_r.sleep
                local pop_clicks = {}
                Auto_r.mouse_click = function(pt)
                    pop_clicks[#pop_clicks + 1] = { pt[1], pt[2] }
                end
                Auto_r.sleep = function() end
                Auto_r.find_text_element = function(terms)
                    if type(terms) == "table" and terms[1] == "探索结束奖励" then
                        return { 960, 182 }
                    end
                    if type(terms) == "table" and terms[1] == "领取" then
                        return { 1291, 818 }
                    end
                    return false
                end
                local claim_mod_t = require("shared.mirror.claim")
                check(claim_mod_t._click_explore_end_reward_popup() == true and #pop_clicks == 1
                    and pop_clicks[1][1] == 1291 and pop_clicks[1][2] == 818,
                    "explore end reward popup clicks OCR-detected 领取 button")
                pop_clicks = {}
                Auto_r.find_text_element = function(terms)
                    if type(terms) == "table" and terms[1] == "探索结束奖励" then
                        return { 960, 182 }
                    end
                    return false
                end
                local pop_h = tonumber(cfg_mod.cfg.set_win_size) or 1080
                local pop_w = math.floor(pop_h * 16 / 9)
                check(claim_mod_t._click_explore_end_reward_popup() == true and #pop_clicks == 1
                    and pop_clicks[1][1] == math.floor(pop_w * 0.672)
                    and pop_clicks[1][2] == math.floor(pop_h * 0.757),
                    "explore end reward popup falls back to coordinate click when button OCR misses")
                pop_clicks = {}
                Auto_r.find_text_element = function() return false end
                check(claim_mod_t._click_explore_end_reward_popup() == false and #pop_clicks == 0,
                    "explore end reward popup handler ignores non-popup screens")
                Auto_r.find_text_element = saved_fte_pop2
                Auto_r.mouse_click = saved_mc_pop2
                Auto_r.sleep = saved_sl_pop2

                check(mrd._detect_risky_event_keyword("你遇到了卡米拉") == "卡米拉"
                    and mrd._detect_risky_event_keyword("Crown of Roses") == "crown of roses"
                    and mrd._detect_risky_event_keyword("普通的休整房间") == nil,
                    "road.detect_risky_event_keyword flags Camilla/Rose and ignores safe events")

                -- Exercise real event_handling() path (catches unbound globals like is_enabled)
                local saved_fe_eh = Auto_r.find_element
                local saved_gt_eh = Auto_r.get_text_from_screenshot
                local saved_ts_eh = Auto_r.take_screenshot
                local saved_sm_eh = Auto_r.set_model
                local ev_safe_clicked = false
                local ev_steps = 0
                Auto_r.set_model = function() end
                Auto_r.take_screenshot = function() return {} end
                Auto_r.get_text_from_screenshot = function() return { txts = { "你遇到了卡米拉" } } end
                Auto_r.find_text_element = function(terms)
                    if type(terms) == "table" and terms[1] == "拒绝" then return { 1300, 620 } end
                    return nil
                end
                Auto_r.find_element = function(path)
                    ev_steps = ev_steps + 1
                    if path == "mirror/road_in_mir/legend_assets.png" and (ev_safe_clicked or ev_steps > 40) then
                        return { 100, 100 }
                    end
                    if path == "event/choices_assets.png" then return { 1200, 400 } end
                    return nil
                end
                Auto_r.mouse_click = function(pos)
                    if pos and pos[1] == 1300 and pos[2] == 620 then ev_safe_clicked = true end
                end
                mrd.event_handling(m15)
                check(ev_safe_clicked == true,
                    "road.event_handling runs risky-event safe exit end-to-end without nil global errors")

                -- Mid-run resume: team_page gate warns instead of aborting when not entered_prepare,
                -- while a fresh run that skipped observe still fails closed.
                local mid_resume_ok, mid_resume_err = pcall(function()
                    return m15:ensure_spiderweb_confirmed("team_page")
                end)
                check(mid_resume_ok == true and mid_resume_err == true,
                    "ensure_spiderweb_confirmed allows mid-run resume without aborting")
                m15.entered_prepare = true
                local fresh_ok = pcall(function()
                    return m15:ensure_spiderweb_confirmed("team_page")
                end)
                check(fresh_ok == false,
                    "ensure_spiderweb_confirmed still aborts a fresh run that skipped observe")
                Auto_r.find_element = saved_fe_eh
                Auto_r.get_text_from_screenshot = saved_gt_eh
                Auto_r.take_screenshot = saved_ts_eh
                Auto_r.set_model = saved_sm_eh

                Auto_r.get_bbox = saved_gb
                Auto_r.find_text_element = saved_fte
                Auto_r.click_element = saved_ce
                Auto_r.mouse_click = saved_mc
                Auto_r.sleep = saved_sl
                rawset(cfg_mod.cfg, "hard_mirror", saved_hm)
            end)()
        end)
        rpc_responder = saved_resp
        Auto_r.find_element = saved_find
        Auto_r.take_screenshot = saved_take
        Auto_r.sleep = saved_sleep
        Auto_r.mouse_to_blank = saved_blank
        Auto_r.find_language_text = saved_lang
        Auto_r.get_text_from_screenshot = saved_txt
        Auto_r.mouse_click = saved_click
        if not ok_r41 then error(err_r41, 0) end
    end

    -- 42) dead_all dialog dismissal and re_start residual-modal / timeout recovery
    do
        local common_t = require("shared.battle.battle_parts.common")
        local battle_t = require("shared.battle.battle")
        local road_t = require("shared.mirror.road")
        local retry_t = require("shared.system.retry")
        local back_t = require("shared.system.back_init_menu")
        local mirror_t = require("shared.mirror.core")
        local Auto_t = auto_mod.Auto

        local saved_win = rawget(cfg_mod.cfg, "set_win_size")
        local saved_fe = Auto_t.find_element
        local saved_ce = Auto_t.click_element
        local saved_mc = Auto_t.mouse_click
        local saved_ts = Auto_t.take_screenshot
        local saved_sl = Auto_t.sleep
        local saved_ws = Auto_t.wall_s
        local saved_grt = Auto_t.get_restore_time
        local saved_kp = Auto_t.key_press
        local saved_bim = back_t.back_init_menu
        local saved_retry = retry_t.retry
        local saved_timeout = retry_t.get_task_stall_timeout
        local saved_resp = rpc_responder

        local ok_d, err_d = pcall(function()
            rawset(cfg_mod.cfg, "set_win_size", 1080)
            Auto_t.sleep = function() end
            Auto_t.get_restore_time = function() return nil end
            Auto_t.take_screenshot = function() return {} end
            Auto_t.key_press = function() return true end
            retry_t.retry = function() return nil end
            retry_t.get_task_stall_timeout = function() return 30 end

            -- 42a) resolve_dead_all_option_pos: multi-target sorting, confirm_offset, clamp, missing
            Auto_t.find_element = function(target, opts)
                if target == "battle/dead_all.png" and opts and opts.find_type == "image_with_multiple_targets" then
                    return { { 946, 669 }, { 946, 393 }, { 946, 531 } }
                end
                return nil
            end
            local p1, b1 = common_t.resolve_dead_all_option_pos(1)
            local p2, b2 = common_t.resolve_dead_all_option_pos(2)
            local p3, b3 = common_t.resolve_dead_all_option_pos(3)
            check(b1 == "multi" and p1[1] == 1193 and p1[2] == 393, "dead_all multi pos #1")
            check(b2 == "multi" and p2[1] == 1193 and p2[2] == 531, "dead_all multi pos #2")
            check(b3 == "multi" and p3[1] == 1193 and p3[2] == 669, "dead_all multi pos #3")

            Auto_t.find_element = function(target)
                if target == "battle/dead_all_confirm_assets.png" then return { 933, 790 } end
                return nil
            end
            local o1, ob1 = common_t.resolve_dead_all_option_pos(1)
            local o2, ob2 = common_t.resolve_dead_all_option_pos(2)
            local o3, ob3 = common_t.resolve_dead_all_option_pos(3)
            check(ob1 == "confirm_offset" and o1[1] == 1195 and o1[2] == 392, "dead_all offset pos #1")
            check(ob2 == "confirm_offset" and o2[1] == 1195 and o2[2] == 531, "dead_all offset pos #2")
            check(ob3 == "confirm_offset" and o3[1] == 1195 and o3[2] == 670, "dead_all offset pos #3")

            Auto_t.find_element = function() return nil end
            local onil, obnil = common_t.resolve_dead_all_option_pos(1)
            check(onil == nil and obnil == "no_confirm", "dead_all missing confirm returns nil")

            -- 42b) dismiss_dead_all retries when modal remains open after attempt 1
            local clicks = {}
            local confirms = 0
            local dead_open = true
            Auto_t.find_element = function(target, opts)
                if target == "battle/dead_all.png" then
                    if opts and opts.find_type == "image_with_multiple_targets" then
                        return dead_open and { { 946, 393 }, { 946, 531 }, { 946, 669 } } or {}
                    end
                    return dead_open and { 946, 531 } or nil
                end
                return nil
            end
            Auto_t.mouse_click = function(pos) clicks[#clicks + 1] = { pos[1], pos[2] } end
            Auto_t.click_element = function(target)
                if target == "battle/dead_all_confirm_assets.png" then
                    confirms = confirms + 1
                    if confirms >= 2 then dead_open = false end
                    return true
                end
                return false
            end
            local dres = common_t.dismiss_dead_all({ option_index = 1, max_attempts = 3, settle_s = 0, after_option_s = 0, after_confirm_s = 0 })
            check(dres.closed == true and dres.attempts == 2 and #clicks == 2 and confirms == 2, "dismiss_dead_all retries until closed")
            check(clicks[1][2] == 393 and clicks[2][2] == 393, "dismiss_dead_all clicks requested option #1")

            -- Already closed after settle
            dead_open = false
            clicks = {}
            local dres_gone = common_t.dismiss_dead_all({ option_index = 1, max_attempts = 3, settle_s = 0, after_option_s = 0, after_confirm_s = 0 })
            check(dres_gone.closed == true and dres_gone.branch == "already_closed" and dres_gone.attempts == 0 and #clicks == 0,
                "dismiss_dead_all exits without clicking if already closed")

            -- 42c) flow.fight with defeat_limit=1 picks option #1 and does not count fail_times until closed
            local b_inst = battle_t.Battle.new()
            local flow_clicks = {}
            local flow_confirms = 0
            local flow_dead = true
            local flow_stage = 0
            Auto_t.find_element = function(target, opts)
                if target == "battle/dead_all.png" then
                    if opts and opts.find_type == "image_with_multiple_targets" then
                        return flow_dead and { { 946, 393 }, { 946, 531 }, { 946, 669 } } or {}
                    end
                    return flow_dead and { 946, 531 } or nil
                end
                return nil
            end
            Auto_t.mouse_click = function(pos)
                flow_clicks[#flow_clicks + 1] = { pos[1], pos[2] }
            end
            Auto_t.click_element = function(target)
                if target == "battle/dead_all_confirm_assets.png" then
                    flow_confirms = flow_confirms + 1
                    -- Stay open through the first full dismiss cycle (3 attempts), close on poll 2 attempt 1
                    if flow_confirms >= 4 then
                        flow_dead = false
                    end
                    return true
                end
                return false
            end
            Auto_t.wall_s = function() return 1767225600 end
            local f_ret = b_inst:fight({ defeat_limit = 1, choice_event_handling = false })
            check(f_ret == false and b_inst.fail_times == 1, "flow.fight defeat_limit=1 waits until dead_all closes then returns false")
            check(b_inst.last_battle_stats and b_inst.last_battle_stats.end_reason == "defeat", "flow.fight end_reason=defeat")
            check(flow_confirms == 4 and flow_clicks[1][2] == 393 and flow_clicks[4][2] == 393,
                "flow.fight defeat_limit=1 selects option #1 and retries across polls")

            -- 42d) flow.fight with defeat_limit=5 picks option #2 and continues to legend
            local b_multi = battle_t.Battle.new()
            local m_dead = true
            local m_clicks = {}
            Auto_t.find_element = function(target, opts)
                if target == "battle/dead_all.png" then
                    if opts and opts.find_type == "image_with_multiple_targets" then
                        return m_dead and { { 946, 393 }, { 946, 531 }, { 946, 669 } } or {}
                    end
                    return m_dead and { 946, 531 } or nil
                end
                if target == "mirror/road_in_mir/legend_assets.png" and not m_dead then
                    return { 100, 100 }
                end
                return nil
            end
            Auto_t.mouse_click = function(pos) m_clicks[#m_clicks + 1] = { pos[1], pos[2] } end
            Auto_t.click_element = function(target)
                if target == "battle/dead_all_confirm_assets.png" then
                    m_dead = false
                    return true
                end
                return false
            end
            local fm_ret = b_multi:fight({ defeat_limit = 5, choice_event_handling = false })
            check(fm_ret == false and b_multi.fail_times == 1 and b_multi.last_battle_stats.end_reason == "legend",
                "flow.fight defeat_limit=5 continues after single dead_all")
            check(#m_clicks >= 1 and m_clicks[1][2] == 531, "flow.fight defeat_limit=5 selects retry option #2")

            -- 42e) re_start handles residual dead_all (falls back from option #1 to #3) then forfeits
            local rs_recorded = {}
            rpc_responder = function(op, a)
                if op == "record_stat" then rs_recorded[#rs_recorded + 1] = a; return { ok = true, id = 1 } end
                if op == "stat_progress" then return { ok = true } end
                return { ok = true, clicked = false }
            end
            local rs_m = mirror_t.Mirror.new({ team_number = 1, team_system = 4, strategy_id = "ryoshu_pseudo_solo" }, 1)
            rs_m.floor = 5
            local rs_dead = true
            local rs_opt_clicks = {}
            local rs_confirms = 0
            Auto_t.find_element = function(target, opts)
                if target == "battle/dead_all.png" then
                    if opts and opts.find_type == "image_with_multiple_targets" then
                        return rs_dead and { { 946, 393 }, { 946, 531 }, { 946, 669 } } or {}
                    end
                    return rs_dead and { 946, 531 } or nil
                end
                return nil
            end
            Auto_t.mouse_click = function(pos) rs_opt_clicks[#rs_opt_clicks + 1] = { pos[1], pos[2] } end
            Auto_t.click_element = function(target)
                if target == "battle/dead_all_confirm_assets.png" then
                    rs_confirms = rs_confirms + 1
                    -- Fail first 2 attempts (option #1), succeed on option #3
                    if rs_confirms >= 3 then rs_dead = false end
                    return true
                end
                if target == "mirror/road_in_mir/towindow&forfeit_confirm_assets.png" and not rs_dead then
                    return true
                end
                return false
            end
            local rs_ret = road_t.re_start(rs_m)
            check(rs_ret == nil and #rs_recorded == 1 and rs_recorded[1].status == "defeated",
                "re_start clears residual dead_all and completes forfeit")
            check(#rs_opt_clicks >= 3 and rs_opt_clicks[1][2] == 393 and rs_opt_clicks[3][2] == 669,
                "re_start alternates from option #1 to option #3 when option #1 fails")

            -- 42f) re_start times out instead of spinning forever and calls back_init_menu
            local fake_now = 1000
            local bim_calls = 0
            rs_recorded = {}
            Auto_t.wall_s = function()
                fake_now = fake_now + 10
                return fake_now
            end
            Auto_t.find_element = function() return nil end
            Auto_t.click_element = function() return false end
            back_t.back_init_menu = function()
                bim_calls = bim_calls + 1
                return true
            end
            local rs_to = road_t.re_start(rs_m)
            check(rs_to == false and bim_calls == 1 and #rs_recorded == 0,
                "re_start times out cleanly, calls back_init_menu, and avoids fake defeated stat")
        end)

        rawset(cfg_mod.cfg, "set_win_size", saved_win)
        Auto_t.find_element = saved_fe
        Auto_t.click_element = saved_ce
        Auto_t.mouse_click = saved_mc
        Auto_t.take_screenshot = saved_ts
        Auto_t.sleep = saved_sl
        Auto_t.wall_s = saved_ws
        Auto_t.get_restore_time = saved_grt
        Auto_t.key_press = saved_kp
        back_t.back_init_menu = saved_bim
        retry_t.retry = saved_retry
        retry_t.get_task_stall_timeout = saved_timeout
        rpc_responder = saved_resp
        if not ok_d then error(err_d, 0) end
    end

    -- 43) observe shop guard, road fade-in retry, F5 slow pack avoid, shop skill low-money skip, slot geo refresh, P+Enter transition guard
    do
        local obs_t = require("shared.mirror.observe")
        local road_t = require("shared.mirror.road")
        local tp_t = require("shared.mirror.select_theme_pack")
        local shop_core = require("shared.mirror.in_shop.core")
        require("shared.mirror.in_shop.skill")
        local pseudo_t = require("shared.battle.pseudo_solo")
        local op_t = require("shared.battle.battle_parts.operation")
        local mirror_t = require("shared.mirror.core")
        local Auto_t = auto_mod.Auto

        local saved_fe = Auto_t.find_element
        local saved_ce = Auto_t.click_element
        local saved_mc = Auto_t.mouse_click
        local saved_mb = Auto_t.mouse_click_blank
        local saved_mtb = Auto_t.mouse_to_blank
        local saved_ts = Auto_t.take_screenshot
        local saved_sl = Auto_t.sleep
        local saved_kp = Auto_t.key_press
        local saved_cbs = Auto_t.classify_battle_slots
        local saved_ns = Auto_t.now_s
        local saved_ws = Auto_t.wall_s
        local saved_dbg = Auto_t.debug_capture
        local saved_save_dbg = Auto_t.save_debug_crop

        local ok_43, err_43 = pcall(function()
            Auto_t.sleep = function() end
            Auto_t.take_screenshot = function() return {} end
            Auto_t.mouse_click = function() end
            Auto_t.mouse_click_blank = function() end
            Auto_t.mouse_to_blank = function() end
            Auto_t.key_press = function() return true end
            Auto_t.debug_capture = function() end
            Auto_t.save_debug_crop = function() return nil end

            -- 43a) observe returns false (does not abort) when mistakenly invoked on shop screen
            local m_obs = mirror_t.Mirror.new({
                team_number = 1,
                team_system = 4,
                strategy_id = "ryoshu_pseudo_solo",
                observe_ego_gift = true,
                observe_ego_gift_selected = { "spiderweb_entangled_in_red" },
            }, 1)
            Auto_t.find_element = function(target)
                if target == "mirror/shop/shop_coins_assets.png" then return { 880, 190 } end
                return nil
            end
            local ok_o, res_o = pcall(function() return obs_t.select_observe_ego_gift(m_obs) end)
            check(ok_o == true and res_o == false, "observe returns false instead of aborting on shop screen")

            -- 43b) road.search_road retries planning across floor-entry fade-in before falling back
            local peek_calls = 0
            local entered_dir = nil
            local consumed = 0
            local m_road = {
                floor = 5,
                find_road_total_time = 0,
                mirror_map = {
                    peek_next_step = function()
                        peek_calls = peek_calls + 1
                        if peek_calls == 1 then return nil end
                        return "U"
                    end,
                    consume_next_step = function()
                        consumed = consumed + 1
                    end,
                    enter_next_node = function(_, dir)
                        entered_dir = dir
                        return true, "node"
                    end,
                },
            }
            Auto_t.find_element = function(target)
                if target == "mirror/road_in_mir/legend_assets.png" and entered_dir == nil then
                    return { 100, 100 }
                end
                return nil
            end
            local r_ok = road_t.search_road(m_road)
            check(r_ok == true and entered_dir == "U" and peek_calls == 2 and consumed == 1 and m_road._last_road_stat.src == "node_retry",
                "road.search_road retries planning after fade-in and avoids plan_empty fallback")

            -- 43c) F5 normal slow packs penalized on charge-tremor route; time-killing removed from F5 preferred
            local ov_zh, ov_en = tp_t._build_route_pack_overrides("haute_couture_charge_tremor_route", 5, false)
            check(ov_zh["压抑的"] == -5 and ov_zh["落泪"] == -5 and ov_zh["清扫"] == -5 and ov_zh["时间杀人"] == -5 and ov_zh["沉迷的"] == -5,
                "F5 normal charge route avoids slow packs including addict")
            check(ov_zh["某个世界"] ~= nil and ov_zh["某个世界"] >= 2 and ov_zh["穿刺者"] ~= nil and ov_zh["穿刺者"] >= 2
                and ov_en["timekilling"] == -5 and ov_en["addict"] == -5,
                "F5 normal charge route keeps fast preferred packs and EN slow avoids")
            local ov_zh_f6, ov_en_f6 = tp_t._build_route_pack_overrides("haute_couture_charge_tremor_15f_route", 6, true)
            check(ov_zh_f6["保存的"] == 3 and ov_en_f6["creed"] == 3 and ov_zh_f6["时间杀人"] ~= nil and ov_zh_f6["时间杀人"] >= 2,
                "F6 hard mode 15F route prioritizes Creed of Preservation and time-killing")

            -- 43d) Shop:replacement_skill skips OCR check when _last_known_money < 50
            local skill_find_calls = 0
            Auto_t.find_element = function(target)
                skill_find_calls = skill_find_calls + 1
                return nil
            end
            local s_inst = shop_core.Shop.new({
                team_system = 6,
                skill_replacement = true,
                skill_replacement_select = 0,
                skill_replacement_mode = 1,
                sinner_order = { 1, 2, 3, 4, 5, 6, 0, 0, 0, 0, 0, 0 },
            })
            s_inst.current_floor = 2
            s_inst._last_known_money = 30
            s_inst:replacement_skill()
            check(skill_find_calls == 0 and s_inst._skill_checked_floor == 2,
                "Shop:replacement_skill skips checks when remaining money < 50")

            -- 43e) BattleRosterObserver:read_battle_slots refreshes geometry on no_alive_slot and locks
            local obs_br = pseudo_t.BattleRosterObserver.new(7, true)
            local cls_calls = 0
            local refresh_calls = 0
            Auto_t.classify_battle_slots = function(centers, cy)
                cls_calls = cls_calls + 1
                if cy == 999 then
                    return { live_count = nil, reason = "no_alive_slot", slot_count = 7, extra_count = 7, unknown_count = 0, slots = {} }
                end
                return { live_count = 6, unique_alive = 6, reason = "ok", slot_count = 7, extra_count = 1, unknown_count = 0, slots = {} }
            end
            local live_cnt = obs_br:read_battle_slots(
                { centers = { 500, 600, 700 }, center_y = 999, source = "gear" },
                function()
                    refresh_calls = refresh_calls + 1
                    return { centers = { 500, 600, 700 }, center_y = 950, source = "gear" }
                end
            )
            check(live_cnt == 6 and refresh_calls == 1 and cls_calls == 3,
                "read_battle_slots refreshes slot geometry on no_alive_slot and locks settled frame")

            -- 43f) P+Enter wait does not flip mouse_click_rate=true when command bar disappeared (loading screen)
            local fake_t = 100
            Auto_t.now_s = function() fake_t = fake_t + 1.0; return fake_t end
            Auto_t.wall_s = function() return fake_t end
            Auto_t.find_element = function() return nil end
            Auto_t.click_element = function() return false end
            local op_self = {
                mouse_click_rate = false,
                defense_all_time = false,
                _defense_this_round = function() return true end,
                _defense_this_round_creature = function() return true end,
            }
            op_t.battle_operation(op_self, { first_turn = false, turn_index = 1, use_damage_p = false })
            check(op_self.mouse_click_rate == false,
                "P+Enter keeps keyboard mode when command anchors left screen (loading transition)")

            -- Still on command bar after P+Enter timeout -> flips to click_rate
            fake_t = 200
            Auto_t.find_element = function(target)
                if target == "battle/win_rate_card.png" then return { 1600, 900 } end
                return nil
            end
            op_t.battle_operation(op_self, { first_turn = false, turn_index = 2, use_damage_p = false })
            check(op_self.mouse_click_rate == true,
                "P+Enter switches to click_rate mode when command bar remains visible")
        end)

        Auto_t.find_element = saved_fe
        Auto_t.click_element = saved_ce
        Auto_t.mouse_click = saved_mc
        Auto_t.mouse_click_blank = saved_mb
        Auto_t.mouse_to_blank = saved_mtb
        Auto_t.take_screenshot = saved_ts
        Auto_t.sleep = saved_sl
        Auto_t.key_press = saved_kp
        Auto_t.classify_battle_slots = saved_cbs
        Auto_t.now_s = saved_ns
        Auto_t.wall_s = saved_ws
        Auto_t.debug_capture = saved_dbg
        Auto_t.save_debug_crop = saved_save_dbg
        if not ok_43 then error(err_43, 0) end
    end

    -- 44) dead-game early restart, recovery retry loop, bounded init_game, and run nil-screenshot guard
    do
        local retry_t = require("shared.system.retry")
        local lifecycle_t = require("shared.system.game_lifecycle")
        local back_menu_t = require("shared.system.back_init_menu")
        local run_t = require("shared.mirror.run")
        local Auto_t = require("shared.runtime.limbus_auto").Auto
        local time_t = require("shared.runtime.limbus_time")

        local saved_ts = Auto_t.take_screenshot
        local saved_cgr = Auto_t.check_game_running
        local saved_gh = Auto_t.get_hwnd
        local saved_grt = Auto_t.get_restore_time
        local saved_sl = Auto_t.sleep
        local saved_fe = Auto_t.find_element
        local saved_gb = Auto_t.get_bbox
        local saved_init_h = Auto_t.init_handle
        local saved_init_in = Auto_t.init_input
        local saved_launch = Auto_t.launch
        local saved_ws = time_t.wall_s
        local saved_kill = retry_t.kill_game
        local saved_restart = retry_t.restart_game
        local saved_init_game = lifecycle_t.init_game
        local saved_grace = retry_t.GAME_EXIT_GRACE_SECONDS
        local saved_backoff = retry_t.RECOVERY_RETRY_BACKOFF_SECONDS
        local saved_back_menu = back_menu_t.back_init_menu

        local ok_44, err_44 = pcall(function()
            -- 44a) retry() triggers early restart/return when game process exited for >= grace seconds
            retry_t.reset_restart_guard()
            retry_t.GAME_EXIT_GRACE_SECONDS = 10
            local fake_now = 1000
            time_t.wall_s = function() return fake_now end
            Auto_t.get_hwnd = function() return 123 end
            Auto_t.get_restore_time = function() return nil end
            Auto_t.take_screenshot = function() return nil end
            Auto_t.check_game_running = function() return false end
            Auto_t.sleep = function(dt) fake_now = fake_now + (tonumber(dt) or 0) end
            local killed_44a, restarted_44a = false, false
            retry_t.kill_game = function() killed_44a = true end
            retry_t.restart_game = function() restarted_44a = true end
            local ret_44a = retry_t.retry()
            check(ret_44a == false and killed_44a and restarted_44a and (fake_now - 1000) < 30,
                "retry triggers early restart when game process exited instead of waiting 90s")

            -- 44b) restart_game() retries once when recovery_handler returns false on attempt 1
            retry_t.reset_restart_guard()
            retry_t.RECOVERY_RETRY_BACKOFF_SECONDS = 0
            local init_calls, rec_calls = 0, 0
            lifecycle_t.init_game = function() init_calls = init_calls + 1; return true end
            retry_t.set_recovery_handler(function()
                rec_calls = rec_calls + 1
                return rec_calls >= 2
            end)
            retry_t.kill_game = saved_kill
            retry_t.restart_game = saved_restart
            local rec_ok = retry_t.restart_game()
            check(rec_ok == true and init_calls == 2 and rec_calls == 2 and retry_t._in_recovery == false,
                "restart_game retries recovery after transient exit and clears _in_recovery")

            -- 44c) restart_game() stops cleanly after max attempts when recovery keeps failing
            retry_t.reset_restart_guard()
            init_calls, rec_calls = 0, 0
            retry_t.set_recovery_handler(function()
                rec_calls = rec_calls + 1
                return false
            end)
            local rec_fail = retry_t.restart_game()
            check(rec_fail == false and init_calls == 2 and rec_calls == 2 and retry_t._in_recovery == false,
                "restart_game stops after max attempts and clears _in_recovery")

            -- 44d) init_game() returns false after bounded hwnd wait timeout
            lifecycle_t.init_game = saved_init_game
            Auto_t.init_input = function() end
            Auto_t.check_game_running = function() return true end
            Auto_t.init_handle = function() return 0 end
            local init_sleeps = 0
            Auto_t.sleep = function() init_sleeps = init_sleeps + 1 end
            local init_ret = lifecycle_t.init_game()
            check(init_ret == false and init_sleeps == 12,
                "init_game times out cleanly instead of hanging forever when window never appears")

            -- 44e) run.run() invokes call_retry on nil screenshot and aborts after 3 consecutive failures
            local retry_calls_44e = 0
            local orig_retry_fn = retry_t.retry
            retry_t.retry = function()
                retry_calls_44e = retry_calls_44e + 1
                return false
            end
            Auto_t.take_screenshot = function() return nil end
            Auto_t.get_bbox = function() return { 0, 0, 100, 100 } end
            Auto_t.sleep = function() end
            Auto_t.find_element = function() return nil end
            local run_self = {
                LOOP_COUNT = 250,
                floor = 1,
                floor_detect_failed = false,
                first_battle = false,
                defense_for_solo = false,
                defense_for_solo_state = {},
                defeat_limit = 5,
                entered_prepare = false,
                find_road_total_time = 0,
                main_loop_miss_count = 0,
                _floor_phase_s = {},
            }
            local run_ok, run_err = pcall(function() return run_t.run(run_self) end)
            retry_t.retry = orig_retry_fn
            check(not run_ok and retry_calls_44e == 3 and string.find(tostring(run_err), "无法获取游戏画面", 1, true) ~= nil,
                "run.run calls retry on nil screenshot and aborts after 3 failures")
        end)

        retry_t.set_recovery_handler(saved_back_menu)
        retry_t.GAME_EXIT_GRACE_SECONDS = saved_grace
        retry_t.RECOVERY_RETRY_BACKOFF_SECONDS = saved_backoff
        retry_t.kill_game = saved_kill
        retry_t.restart_game = saved_restart
        retry_t.reset_restart_guard()
        lifecycle_t.init_game = saved_init_game
        Auto_t.take_screenshot = saved_ts
        Auto_t.check_game_running = saved_cgr
        Auto_t.get_hwnd = saved_gh
        Auto_t.get_restore_time = saved_grt
        Auto_t.sleep = saved_sl
        Auto_t.find_element = saved_fe
        Auto_t.get_bbox = saved_gb
        Auto_t.init_handle = saved_init_h
        Auto_t.init_input = saved_init_in
        Auto_t.launch = saved_launch
        time_t.wall_s = saved_ws
        if not ok_44 then error(err_44, 0) end
    end

    -- 45) theme pack sorted signature & refresh miss guard, shop low-money enhance skip, buy_gifts keeps bought_by_sys across refresh
    do
        local stp_t = require("shared.mirror.select_theme_pack")
        local shop_core_t = require("shared.mirror.in_shop.core")
        local Shop_t = shop_core_t.Shop
        require("shared.mirror.in_shop.shop")
        require("shared.mirror.in_shop.buy")
        local Auto_t = require("shared.runtime.limbus_auto").Auto

        local saved_ts = Auto_t.take_screenshot
        local saved_fe = Auto_t.find_element
        local saved_ce = Auto_t.click_element
        local saved_flt = Auto_t.find_language_text
        local saved_sl = Auto_t.sleep
        local saved_mtb = Auto_t.mouse_to_blank
        local saved_mc = Auto_t.mouse_click
        local saved_mcb = Auto_t.mouse_click_blank
        local saved_drag_down = Auto_t.mouse_drag_down
        local saved_drag_move = Auto_t.mouse_drag_move
        local saved_drag_up = Auto_t.mouse_drag_up
        local saved_ns = Auto_t.now_s
        local saved_ws = Auto_t.wall_s
        local saved_dbg = Auto_t.debug_capture
        local saved_map = Auto_t.mouse_action_with_pos

        local ok_45, err_45 = pcall(function()
            -- 45a) sorted signature ignores detection order
            local sig1 = stp_t._format_sorted_sig({ "信仰", "无归属", "无法去爱", "工坊" }, { 0, -1, -5, 0 })
            local sig2 = stp_t._format_sorted_sig({ "工坊", "无法去爱", "信仰", "无归属" }, { 0, -5, 0, -1 })
            check(sig1 == sig2, "theme_pack sorted signature matches regardless of card detection order")

            -- 45b) refresh button missing twice stops scanning and selects best pack immediately
            local scan_n = 0
            local dragged = false
            local fake_t = 100
            Auto_t.take_screenshot = function() return true end
            Auto_t.sleep = function(dt) fake_t = fake_t + (tonumber(dt) or 0.5) end
            Auto_t.mouse_to_blank = function() end
            Auto_t.mouse_click = function() end
            Auto_t.mouse_click_blank = function() end
            Auto_t.mouse_drag_down = function() dragged = true end
            Auto_t.mouse_drag_move = function() end
            Auto_t.mouse_drag_up = function() end
            Auto_t.now_s = function() fake_t = fake_t + 0.5; return fake_t end
            Auto_t.wall_s = function() return fake_t end
            Auto_t.debug_capture = function() end
            local card_orders = {
                { { 100, 300 }, { 400, 300 } },
                { { 400, 300 }, { 100, 300 } },
                { { 100, 300 }, { 400, 300 } },
            }
            Auto_t.find_element = function(target)
                if target == "mirror/road_in_mir/legend_assets.png" then return dragged and { 100, 100 } or nil end
                if target == "mirror/theme_pack/theme_pack_features.png" then
                    if dragged then return nil end
                    scan_n = scan_n + 1
                    return card_orders[math.min(scan_n, #card_orders)]
                end
                return nil
            end
            Auto_t.click_element = function(target)
                if target == "mirror/theme_pack/refresh_assets.png" then return false end
                return false
            end
            Auto_t.find_language_text = function(_, _, crop)
                if crop[1] < 50 then
                    return { _is_text_match = true, text = "信仰", value = 0 }
                end
                return { _is_text_match = true, text = "无法去爱", value = -5 }
            end
            stp_t.select_theme_pack(false, 1, 1, false, "haute_couture_charge_tremor_route")
            check(dragged and scan_n == 2,
                "theme_pack stops repeated scans on reordered identical set (scan_n=" .. tostring(scan_n) .. ")")

            -- 45c) Shop:in_shop skips enhance when _last_known_money < 100
            local enhance_called = false
            local leave_seen = 0
            local mock_shop = setmetatable({
                ignore_shop = { 0, 0, 0, 0, 0 },
                do_not_heal = true,
                do_not_sell = true,
                do_not_buy = false,
                do_not_fuse = true,
                do_not_enhance = false,
                skill_replacement = false,
                fuse_switch = false,
                _get_cost = function() return 49 end,
                buy_gifts = function(self) self._last_known_money = 49 end,
                enhance_gifts = function() enhance_called = true end,
            }, { __index = Shop_t })
            Auto_t.find_element = function(target)
                if target == "mirror/road_in_mir/legend_assets.png" and leave_seen >= 1 then
                    return { 100, 100 }
                end
                if target == "mirror/shop/shop_coins_assets.png" then return { 100, 100 } end
                return nil
            end
            Auto_t.click_element = function(target)
                if target == "mirror/shop/leave_assets.png" then
                    leave_seen = leave_seen + 1
                    return true
                end
                return false
            end
            mock_shop:in_shop(3)
            check(enhance_called == false and leave_seen >= 1, "Shop:in_shop skips enhance when last known money < 100")

            -- 45d) Shop:buy_gifts keeps bought_by_sys across refresh so sold-out gift isn't re-clicked
            local buy_clicks = 0
            local ref_done = false
            local round_idx = 0
            Auto_t.mouse_action_with_pos = function() buy_clicks = buy_clicks + 1 end
            Auto_t.find_element = function(target)
                if target == "mirror/shop/shop_coins_assets.png" then return { 400, 100 } end
                if target == "mirror/shop/enhance_gifts/shop_charge.png" then
                    return { { 900, 600 } }
                end
                return nil
            end
            Auto_t.click_element = function(target)
                if target == "mirror/shop/purchase_assets.png" then return round_idx == 1 end
                if target == "mirror/shop/refresh_assets.png" and not ref_done then
                    ref_done = true
                    return true
                end
                return false
            end
            local buy_shop = setmetatable({
                system = "charge",
                current_floor = 4,
                shopping_strategy = false,
                shopping_strategy_select = 2,
                max_keyword_refresh = 0,
                max_normal_refresh = 1,
                second_system_enabled = false,
                skill_replacement = false,
                _get_cost = function()
                    round_idx = round_idx + 1
                    return (round_idx <= 2) and 400 or 238
                end,
            }, { __index = Shop_t })
            buy_shop:buy_gifts()
            check(buy_clicks == 1 and ref_done == true,
                "Shop:buy_gifts preserves bought_by_sys across refresh (clicks=" .. tostring(buy_clicks) .. ")")
        end)

        Auto_t.take_screenshot = saved_ts
        Auto_t.find_element = saved_fe
        Auto_t.click_element = saved_ce
        Auto_t.find_language_text = saved_flt
        Auto_t.sleep = saved_sl
        Auto_t.mouse_to_blank = saved_mtb
        Auto_t.mouse_click = saved_mc
        Auto_t.mouse_click_blank = saved_mcb
        Auto_t.mouse_drag_down = saved_drag_down
        Auto_t.mouse_drag_move = saved_drag_move
        Auto_t.mouse_drag_up = saved_drag_up
        Auto_t.now_s = saved_ns
        Auto_t.wall_s = saved_ws
        Auto_t.debug_capture = saved_dbg
        Auto_t.mouse_action_with_pos = saved_map
        if not ok_45 then error(err_45, 0) end
    end

    -- 46) One-time cached mirror game settings checker (Session 2 only, persistent state)
    do
        local gs = require("shared.system.game_settings")
        local Auto_s = require("shared.runtime.limbus_auto").Auto
        local cfg_s = require("shared.runtime.limbus_cfg").cfg
        local saved_win = rawget(cfg_s, "set_win_size")
        local saved_ts = Auto_s.take_screenshot
        local saved_ce = Auto_s.click_element
        local saved_fte = Auto_s.find_text_element
        local saved_fr = Auto_s.find_regions_by_color
        local saved_mc = Auto_s.mouse_click
        local saved_sl = Auto_s.sleep
        local saved_ns = Auto_s.now_s
        local saved_grs = Auto_s.get_runtime_state
        local saved_srs = Auto_s.set_runtime_state

        local ok_46, err_46 = pcall(function()
            rawset(cfg_s, "set_win_size", 720)
            Auto_s.take_screenshot = function() return {} end
            Auto_s.sleep = function() end
            Auto_s.now_s = function() return 1798897000 end

            local persisted = {}
            local clicks = {}
            local state_map = {}
            local text_calls = 0

            Auto_s.get_runtime_state = function() return persisted, true end
            Auto_s.set_runtime_state = function(patch)
                for k, v in pairs(patch) do persisted[k] = v end
                return true
            end
            Auto_s.mouse_click = function(pos)
                clicks[#clicks + 1] = { pos[1], pos[2] }
            end
            Auto_s.click_element = function(path)
                return path == "battle/setting_assets.png"
            end
            Auto_s.find_text_element = function(pats, crop)
                text_calls = text_calls + 1
                local first = type(pats) == "table" and pats[1] or pats
                if first == "基础设置" then return { 280, 240 } end
                if first == "设置" then return { 640, 260 } end
                if first == "取消" then return { 430, 555 } end
                if first == "确认" then return { 840, 555 } end
                if first == "继续游戏" then return { 640, 320 } end
                if first == "播报员" then return { 460, 324 } end
                if first == "编队顺序" then return { 460, 372 } end
                return nil
            end
            Auto_s.find_regions_by_color = function(roi, opts)
                local col_on = roi[1] < 1500
                local row = (roi[2] < 1440 * 0.48) and "announcer_wait" or "restore_mirror_order"
                local st = state_map[row]
                if st == "on" then return col_on and { { 640, 330, 100 } } or {} end
                if st == "off" then return (not col_on) and { { 870, 330, 100 } } or {} end
                return {}
            end

            -- 46a) Already optimal -> clicks Cancel (not Confirm), resumes, persists cache
            gs.reset_cache()
            persisted = {}
            clicks = {}
            state_map = { announcer_wait = "off", restore_mirror_order = "on" }
            local ok1, reason1 = gs.ensure_mirror_settings({ entry = "battle" })
            local hit_cancel = false
            local hit_confirm = false
            for _, p in ipairs(clicks) do
                if p[1] == 430 and p[2] == 555 then hit_cancel = true end
                if p[1] == 840 and p[2] == 555 then hit_confirm = true end
            end
            check(ok1 == true and reason1 == "already_ok" and hit_cancel and not hit_confirm
                and persisted.mirror_game_settings ~= nil and persisted.mirror_game_settings.checked == true,
                "game_settings verifies already-optimal settings via Cancel and caches state")

            -- 46b) Cache hit skips OCR/clicks completely (even after clearing memory cache)
            gs.reset_cache()
            text_calls = 0
            clicks = {}
            local ok2, reason2 = gs.ensure_mirror_settings({ entry = "battle" })
            check(ok2 == true and reason2 == "cached" and text_calls == 0 and #clicks == 0,
                "game_settings loads persistent cache with zero OCR/clicks")

            -- 46c) Announcer wait ON -> clicks OFF box, re-verifies OFF, clicks Confirm, caches
            gs.reset_cache()
            persisted = {}
            clicks = {}
            state_map = { announcer_wait = "on", restore_mirror_order = "on" }
            local orig_click = Auto_s.mouse_click
            Auto_s.mouse_click = function(pos)
                clicks[#clicks + 1] = { pos[1], pos[2] }
                if pos[1] >= 840 and pos[1] <= 890 and pos[2] >= 315 and pos[2] <= 345 then
                    state_map.announcer_wait = "off"
                end
            end
            local ok3, reason3 = gs.ensure_mirror_settings({ entry = "battle" })
            Auto_s.mouse_click = orig_click
            local hit_conf3 = false
            for _, p in ipairs(clicks) do
                if p[1] == 840 and p[2] == 555 then hit_conf3 = true end
            end
            check(ok3 == true and reason3 == "updated" and hit_conf3
                and persisted.mirror_game_settings ~= nil and persisted.mirror_game_settings.applied.announcer_wait == "changed_on_to_off",
                "game_settings flips announcer wait OFF, verifies, confirms, and caches")

            -- 46d) Ambiguous checkbox state -> does not blindly click or persist checked=true
            gs.reset_cache()
            persisted = {}
            clicks = {}
            state_map = { announcer_wait = "ambiguous", restore_mirror_order = "on" }
            local orig_scroll = Auto_s.mouse_scroll
            Auto_s.mouse_scroll = nil
            local ok4, reason4 = gs.ensure_mirror_settings({ entry = "battle" })
            Auto_s.mouse_scroll = orig_scroll
            check(ok4 == false and reason4 == "incomplete" and persisted.mirror_game_settings == nil,
                "game_settings refuses to cache ambiguous checkbox reads")

            -- 46e) Older agent without runtime_state RPC falls back cleanly to memory cache
            gs.reset_cache()
            Auto_s.get_runtime_state = function() return nil, false end
            Auto_s.set_runtime_state = function() return false end
            state_map = { announcer_wait = "off", restore_mirror_order = "on" }
            local ok5, reason5 = gs.ensure_mirror_settings({ entry = "battle" })
            text_calls = 0
            local ok6, reason6 = gs.ensure_mirror_settings({ entry = "battle" })
            check(ok5 == true and reason5 == "already_ok" and ok6 == true and reason6 == "cached" and text_calls == 0,
                "game_settings falls back to in-memory cache when RPC unavailable")

            -- 46f) Failed open after opening pause menu takes fresh frame and dismisses pause via Resume or Esc
            gs.reset_cache()
            clicks = {}
            local ts_calls_46f = 0
            local esc_calls_46f = 0
            local resume_shown_once = false
            local orig_kp = require("shared.runtime.limbus_auto").key_press
            local orig_ce_46f = Auto_s.click_element
            Auto_s.click_element = function(path) return path == "mirror/road_in_mir/setting_assets.png" end
            Auto_s.take_screenshot = function() ts_calls_46f = ts_calls_46f + 1 return {} end
            Auto_s.find_text_element = function(patterns)
                for _, p in ipairs(patterns) do
                    if p == "设置" then return { 640, 260 } end
                    if p == "继续游戏" and not resume_shown_once then
                        resume_shown_once = true
                        return { 640, 440 }
                    end
                end
                return nil
            end
            require("shared.runtime.limbus_auto").key_press = function(k)
                if k == "esc" then esc_calls_46f = esc_calls_46f + 1 end
            end
            local ok7, reason7 = gs.ensure_mirror_settings({ entry = "road" })
            Auto_s.click_element = orig_ce_46f
            require("shared.runtime.limbus_auto").key_press = orig_kp
            local clicked_resume = false
            for _, pt in ipairs(clicks) do
                if pt[2] == 440 then clicked_resume = true end
            end
            check(ok7 == false and reason7 == "open_failed" and ts_calls_46f >= 2 and clicked_resume and esc_calls_46f == 0,
                "game_settings takes fresh screenshot and dismisses pause menu on open_failed")

            -- 46g) Wheel scroll unavailable -> falls back to drag scrolling and still finds both rows
            gs.reset_cache()
            persisted = {}
            clicks = {}
            local drag_calls_46g = 0
            local revealed_46g = false
            local orig_ms_46g = Auto_s.mouse_scroll
            local orig_md_46g = Auto_s.mouse_drag_link
            Auto_s.mouse_scroll = function() return false end
            Auto_s.mouse_drag_link = function()
                drag_calls_46g = drag_calls_46g + 1
                revealed_46g = true
                return true
            end
            state_map = { announcer_wait = "off", restore_mirror_order = "on" }
            Auto_s.find_text_element = function(patterns, _, opts)
                if opts and opts.only_text then return { "dummy" } end
                if type(patterns) ~= "table" then return nil end
                for _, p in ipairs(patterns) do
                    if p == "基础设置" or p == "设置" then return { 240, 260 } end
                    if p == "取消" then return { 430, 555 } end
                    if p == "确认" then return { 840, 555 } end
                    if revealed_46g and (p == "播报员" or p == "播報員") then return { 500, 320 } end
                    if revealed_46g and (p == "编队顺序" or p == "編隊順序") then return { 500, 370 } end
                end
                return nil
            end
            local ok8, reason8 = gs.ensure_mirror_settings({ entry = "battle" })
            Auto_s.mouse_scroll = orig_ms_46g
            Auto_s.mouse_drag_link = orig_md_46g
            check(ok8 == true and reason8 == "already_ok" and drag_calls_46g >= 1,
                "game_settings falls back to drag scrolling when mouse_scroll returns false")

            -- 46h) Checkmark ROI stays narrow (< 0.04) so neighbor rows (pitch ~0.06) never bleed in
            local orig_fr_46h = Auto_s.find_regions_by_color
            local seen_h = {}
            Auto_s.find_regions_by_color = function(roi)
                seen_h[#seen_h + 1] = (roi[4] - roi[2]) / 1440
                return roi[1] >= 1500 and { { 870, 330, 120 } } or {}
            end
            local st_46h = gs._read_row_state({ 460, 372 }, 720)
            Auto_s.find_regions_by_color = orig_fr_46h
            check(st_46h == "off" and #seen_h == 2 and seen_h[1] < 0.05 and seen_h[2] < 0.05,
                "game_settings checkmark ROI stays strictly smaller than row pitch")
        end)

        rawset(cfg_s, "set_win_size", saved_win)
        Auto_s.take_screenshot = saved_ts
        Auto_s.click_element = saved_ce
        Auto_s.find_text_element = saved_fte
        Auto_s.find_regions_by_color = saved_fr
        Auto_s.mouse_click = saved_mc
        Auto_s.sleep = saved_sl
        Auto_s.now_s = saved_ns
        Auto_s.get_runtime_state = saved_grs
        Auto_s.set_runtime_state = saved_srs
        gs.reset_cache()
        if not ok_46 then error(err_46, 0) end
    end

    -- 47) Sweet-spot util.poll_until helper (fast exit, frozen clock guard, cancel propagation)
    do
        local u_p = require("shared.runtime.limbus_util")
        local sleep_calls = 0
        local fake_now = 100
        local fake_auto = {
            now_s = function() return fake_now end,
            sleep = function(dt)
                sleep_calls = sleep_calls + 1
                fake_now = fake_now + dt
            end,
            take_screenshot = function() return {} end,
        }
        -- 47a) Exits as soon as predicate succeeds on poll #2 (0.3s instead of full 1.0s sleep)
        local n_chk = 0
        local hit = u_p.poll_until(fake_auto, function()
            n_chk = n_chk + 1
            return n_chk == 2 and "ok" or nil
        end, 1.0, 0.15)
        check(hit == "ok" and sleep_calls == 2, "poll_until exits early on predicate hit")

        -- 47b) Terminates cleanly even when now_s() is frozen
        sleep_calls = 0
        fake_auto.now_s = function() return 100 end
        fake_auto.sleep = function() sleep_calls = sleep_calls + 1 end
        local miss = u_p.poll_until(fake_auto, function() return false end, 0.6, 0.15)
        check(miss == nil and sleep_calls > 0 and sleep_calls <= 6, "poll_until bounds iterations under frozen clock")

        -- 47c) Propagates __neo_cancelled__ instead of swallowing
        local ok_c, err_c = pcall(u_p.poll_until, fake_auto, function()
            error("__neo_cancelled__", 0)
        end, 0.6, 0.15)
        check(not ok_c and u_p.is_cancel(err_c), "poll_until rethrows cancellation")
    end

    return failed
end

return {
    run = function()
        local ok, res = pcall(run_tests)
        if not ok then
            host.call("log", "ERROR: " .. tostring(res))
            return 1
        end
        host.call("log", "passed=" .. passed .. " failed=" .. res)
        return res
    end,
}
