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
    local retry = require("shared.system.retry")
    check(type(retry.retry) == "function" and type(retry.check_times) == "function" and type(retry.kill_game) == "function", "retry exports")
    check(type(retry.ensure_simulator_game_started) == "function" and type(retry.click_title_screen_safely) == "function", "retry more exports")
    check(retry.get_task_stall_timeout() == 90, "retry stall timeout default")
    check(retry.check_times(1767225600, 90, false) == false, "retry check_times fresh")
    local orig_kill, orig_restart = retry.kill_game, retry.restart_game
    local killed, restarted = false, false
    retry.kill_game = function() killed = true end
    retry.restart_game = function() restarted = true end
    check(retry.check_times(1767225600 - 100, 90, false) == true and killed and restarted, "retry check_times timeout")
    retry.kill_game, retry.restart_game = orig_kill, orig_restart
    rpc_calls = {}
    retry.click_title_screen_safely()
    check(#rpc_calls >= 1 and rpc_calls[#rpc_calls].op == "mouse_click_blank", "retry title tap pc path")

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
    check(type(retry.set_recovery_handler) == "function", "retry recovery hook")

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
    local runner = ib.InfiniteBattleRunner.new({ defense = true, defense_on_turn1 = true, choice_event_handling = false })
    check(runner.defense == true and runner.defense_on_turn1 == true and runner.choice_event_handling == false, "InfiniteBattleRunner options")
    check(runner.battle ~= nil and runner.battle.is_tool == true, "InfiniteBattleRunner tool battle")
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
