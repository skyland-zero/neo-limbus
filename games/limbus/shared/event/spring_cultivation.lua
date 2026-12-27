-- shared/event/spring_cultivation.lua: Guide-backed 30-day Spring Cultivation (切磋琢春 8.5-4) runner.
-- Embeds the 19 verified Sinner Class Combos, morale/rest safety threshold,
-- +50% all-stat & Huge Success burst priorities, and teacher proficiency focus.
-- Handles: Day 1..30 curriculum, story skipping, random choice/result popups,
-- Day 6/12/18/24/30 exam battles (via team_formation + Battle:fight), and clear detection.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local battle_mod = require("shared.battle.battle")
local team_formation = require("shared.team.team_formation")
local lifecycle = require("shared.system.game_lifecycle")
local retry_mod = require("shared.system.retry")
local event_stages = require("shared.event.event_stages")

local M = {}

local is_enabled = util.is_enabled

local function bool_opt(v, default)
    if v == nil then return default end
    return is_enabled(v)
end

local function int_opt(v, default, min_v, max_v)
    local n = tonumber(v)
    if n == nil then n = default end
    n = math.floor(n)
    if min_v ~= nil and n < min_v then n = min_v end
    if max_v ~= nil and n > max_v then n = max_v end
    return n
end

local function frame_size()
    local h = tonumber(cfg.set_win_size)
    local img = Auto.screen_img()
    if not h or h <= 0 then
        h = (img and tonumber(img.height)) or 1080
    end
    local w = (img and tonumber(img.width) and tonumber(img.width) > 0)
        and tonumber(img.width)
        or math.floor(h * 16 / 9)
    return w, h
end

local function ratio_box(w, h, x1, y1, x2, y2)
    return {
        util.to_int(w * x1),
        util.to_int(h * y1),
        util.to_int(w * x2),
        util.to_int(h * y2),
    }
end

local function ratio_pt(w, h, xr, yr)
    return { util.to_int(w * xr), util.to_int(h * yr) }
end

local function ocr_lines(crop, threshold)
    local opts = { only_text = true }
    if threshold ~= nil then
        opts.threshold = threshold
        opts.invert = false
    end
    local items = Auto.get_text_from_screenshot(crop, opts)
    if type(items) ~= "table" then return {} end
    local out = {}
    for _, it in ipairs(items) do
        local s = tostring(it or "")
        if s ~= "" then out[#out + 1] = s end
    end
    return out
end

local function ocr_text(crop, threshold)
    return table.concat(ocr_lines(crop, threshold), " ")
end

-- Embedded Spring Cultivation Guide Knowledge (19 verified Sinner combos) ---

local SINNER_META = {
    yisang = { zh = "李箱", en = "Yi Sang", tier = 1 },
    faust = { zh = "浮士德", en = "Faust", tier = 2 },
    don = { zh = "堂吉诃德", en = "Don Quixote", tier = 2 },
    ryoshu = { zh = "良秀", en = "Ryoshu", tier = 1 },
    meursault = { zh = "默尔索", en = "Meursault", tier = 2 },
    honglu = { zh = "鸿璐", en = "Hong Lu", tier = 1 },
    heathcliff = { zh = "希斯克利夫", en = "Heathcliff", tier = 1 },
    ishmael = { zh = "以实玛利", en = "Ishmael", tier = 2 },
    rodion = { zh = "罗佳", en = "Rodion", tier = 1 },
    sinclair = { zh = "辛克莱", en = "Sinclair", tier = 2 },
    outis = { zh = "奥提斯", en = "Outis", tier = 2 },
    gregor = { zh = "格里高尔", en = "Gregor", tier = 1 },
}
M.SINNER_META = SINNER_META

-- Each combo: pair={a,b}, id, name, stat_mult, morale_delta, huge_success, stat_bonus={zhi,yong,ren}
local COMBOS = {
    { id = "taxidermied_geniuses", pair = { "yisang", "faust" }, stat_bonus = { zhi = 4, ren = 4 } },
    { id = "fixer_for_dummies", pair = { "faust", "don" }, stat_bonus = { zhi = 4 }, rate_delta = 40 },
    { id = "morning_papers", pair = { "don", "meursault" }, rate_delta = 80 },
    { id = "nine_to_five", pair = { "ishmael", "meursault" }, stat_bonus = { zhi = 2, yong = 2, ren = 2 } },
    { id = "shared_pain", pair = { "ishmael", "heathcliff" }, morale_delta = 40, stat_bonus = { zhi = 1, yong = 1, ren = 1 }, rate_delta = -10 },
    { id = "fafo", pair = { "ryoshu", "heathcliff" }, all_plus_50 = 1, morale_delta = 40, rate_delta = -20 },
    { id = "omniscient_artist", pair = { "honglu", "ryoshu" }, all_plus_50 = 2 },
    { id = "needs_kindness", pair = { "honglu", "rodion" }, stat_bonus = { ren = 7 }, huge_success = 1 },
    { id = "comedy_duo", pair = { "gregor", "rodion" }, morale_delta = 20, huge_success = 1 },
    { id = "drill_sergeants", pair = { "outis", "gregor" }, morale_delta = 40 },
    { id = "never_surrender", pair = { "ishmael", "outis" }, morale_delta = 20, stat_bonus = { zhi = 1, yong = 1, ren = 1 } },
    { id = "prep_time", pair = { "faust", "ishmael" }, stat_bonus = { zhi = 1, yong = 1, ren = 5 } },
    { id = "pretty_similar", pair = { "faust", "heathcliff" }, morale_delta = -20, stat_bonus = { zhi = 4 }, huge_success = 1 },
    { id = "family_matters", pair = { "yisang", "heathcliff" }, morale_delta = -20, stat_bonus = { ren = 4 }, huge_success = 1 },
    { id = "courage_to_confront", pair = { "yisang", "honglu" }, all_plus_50 = 1, stat_bonus = { yong = 7 } },
    { id = "take_acts", pair = { "don", "ryoshu" }, stat_bonus = { yong = 7 }, huge_success = 1 },
    { id = "hotboxed", pair = { "gregor", "ryoshu" }, morale_delta = 40, stat_bonus = { ren = 7 } },
    { id = "wing_employees", pair = { "gregor", "meursault" }, morale_delta = 20, stat_bonus = { zhi = 1, yong = 1, ren = 1 } },
    { id = "chains_of_command", pair = { "meursault", "outis" }, morale_delta = 20, stat_bonus = { zhi = 1, yong = 1, ren = 1 } },
}
M.COMBOS = COMBOS

local REST_MORALE_THRESHOLD = 45
local BURST_MORALE_THRESHOLD = 65
M.REST_MORALE_THRESHOLD = REST_MORALE_THRESHOLD
M.BURST_MORALE_THRESHOLD = BURST_MORALE_THRESHOLD

local function pair_matches(combo, a, b)
    local p1, p2 = combo.pair[1], combo.pair[2]
    return (a == p1 and b == p2) or (a == p2 and b == p1)
end

local function parse_day(text)
    local s = tostring(text or "")
    local d = string.match(s, "第%s*(%d+)%s*天")
        or string.match(string.lower(s), "day%s*(%d+)")
    return d and tonumber(d) or nil
end
M.parse_day = parse_day

local function parse_stat_pair(text)
    local s = tostring(text or "")
    local cur, cap = string.match(s, "(%d+)%s*/%s*(%d+)")
    if cur and cap then
        return tonumber(cur), tonumber(cap)
    end
    local bare = string.match(s, "(%d+)")
    return bare and tonumber(bare) or nil, nil
end
M.parse_stat_pair = parse_stat_pair

local function identify_sinner(text)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    for id, meta in pairs(SINNER_META) do
        if string.find(raw, meta.zh, 1, true) or string.find(lower, string.lower(meta.en), 1, true) then
            return id
        end
    end
    return nil
end
M.identify_sinner = identify_sinner

local function stat_deficit_bonus(stat_bonus, state)
    if type(stat_bonus) ~= "table" then return 0 end
    local zhi = tonumber(state.zhi) or 0
    local yong = tonumber(state.yong) or 0
    local ren = tonumber(state.ren) or 0
    local z_w = zhi >= 1000 and 0.1 or (1.0 + (1000 - zhi) / 1000.0)
    local y_w = yong >= 1000 and 0.1 or (1.0 + (1000 - yong) / 1000.0)
    local r_w = ren >= 1000 and 0.1 or (1.0 + (1000 - ren) / 1000.0)
    return (tonumber(stat_bonus.zhi) or 0) * 3.0 * z_w
        + (tonumber(stat_bonus.yong) or 0) * 3.0 * y_w
        + (tonumber(stat_bonus.ren) or 0) * 3.0 * r_w
end

local function score_combo(combo, state, mode)
    local morale = tonumber(state.morale) or 80
    local seen = type(state.combos_seen) == "table" and state.combos_seen or {}
    local score = 0
    local md = tonumber(combo.morale_delta) or 0

    -- Unseen combo bonus drives the 15/22 combos achievement naturally.
    if not seen[combo.id] then
        score = score + (mode == "combo_collect" and 90 or 25)
    end

    if morale < REST_MORALE_THRESHOLD then
        -- Low morale zone: heavily prioritize +20~+40 morale recovery, penalize morale drain.
        if md > 0 then
            score = score + md * 3.0
        elseif md < 0 then
            score = score + md * 4.0
        end
    elseif morale >= BURST_MORALE_THRESHOLD then
        -- High morale (绝佳): push +50% stat multipliers & Huge Success combos hard.
        score = score + (tonumber(combo.all_plus_50) or 0) * 65
        score = score + (tonumber(combo.huge_success) or 0) * 45
        if md > 0 then score = score + md * 0.5 end
    else
        -- Mid morale: balance burst and sustainability.
        score = score + (tonumber(combo.all_plus_50) or 0) * 45
        score = score + (tonumber(combo.huge_success) or 0) * 30
        score = score + md * 1.2
    end

    score = score + stat_deficit_bonus(combo.stat_bonus, state)
    score = score + (tonumber(combo.rate_delta) or 0) * 0.3
    return score
end
M.score_combo = score_combo

local function choose_best_triple(available, state, mode)
    if type(available) ~= "table" or #available < 3 then
        return available or {}, {}, 0
    end
    local best_score = -1e9
    local best_triple = { available[1], available[2], available[3] }
    local best_combos = {}
    local n = #available
    for i = 1, n - 2 do
        for j = i + 1, n - 1 do
            for k = j + 1, n do
                local a, b, c = available[i], available[j], available[k]
                local total = 0
                local hits = {}
                for _, combo in ipairs(COMBOS) do
                    if pair_matches(combo, a, b) or pair_matches(combo, a, c) or pair_matches(combo, b, c) then
                        total = total + score_combo(combo, state, mode)
                        hits[#hits + 1] = combo.id
                    end
                end
                -- Slight preference for S-tier teachers to reach Master proficiency faster.
                for _, sid in ipairs({ a, b, c }) do
                    local meta = SINNER_META[sid]
                    if meta and meta.tier == 1 then total = total + 6 end
                end
                if total > best_score then
                    best_score = total
                    best_triple = { a, b, c }
                    best_combos = hits
                end
            end
        end
    end
    return best_triple, best_combos, best_score
end
M.choose_best_triple = choose_best_triple

-- Screen helpers --------------------------------------------------------------

local function is_cultivation_screen(w, h)
    local top_left = ocr_text(ratio_box(w, h, 0.01, 0.01, 0.24, 0.14))
    local right_btn = ocr_text(ratio_box(w, h, 0.78, 0.86, 0.98, 0.98))
    if string.find(top_left, "养成", 1, true)
        or string.find(top_left, "课程开始", 1, true)
        or parse_day(top_left) ~= nil
    then
        return true
    end
    if string.find(right_btn, "课程开始", 1, true) then
        return true
    end
    return false
end

local function read_cultivation_state(w, h, prev)
    local st = prev or {
        day = 1,
        zhi = 0,
        yong = 0,
        ren = 0,
        morale = 100,
        combos_seen = {},
    }
    local day_txt = ocr_text(ratio_box(w, h, 0.12, 0.07, 0.25, 0.14))
    local d = parse_day(day_txt)
    if d then st.day = d end

    local zhi_cur = parse_stat_pair(ocr_text(ratio_box(w, h, 0.22, 0.175, 0.278, 0.220)))
    local yong_cur = parse_stat_pair(ocr_text(ratio_box(w, h, 0.22, 0.238, 0.278, 0.282)))
    local ren_cur = parse_stat_pair(ocr_text(ratio_box(w, h, 0.22, 0.300, 0.278, 0.344)))
    local morale_cur = parse_stat_pair(ocr_text(ratio_box(w, h, 0.27, 0.448, 0.320, 0.495)))
    if zhi_cur and zhi_cur <= 1000 then st.zhi = math.max(st.zhi or 0, zhi_cur) end
    if yong_cur and yong_cur <= 1000 then st.yong = math.max(st.yong or 0, yong_cur) end
    if ren_cur and ren_cur <= 1000 then st.ren = math.max(st.ren or 0, ren_cur) end
    if morale_cur and morale_cur <= 100 then st.morale = morale_cur end
    return st
end

local function is_exam_duel_screen(w, h)
    local tl = string.upper(ocr_text(ratio_box(w, h, 0.00, 0.01, 0.08, 0.15)))
    if string.find(tl, "WAVE", 1, true) and string.find(tl, "TURN", 1, true) then
        return true
    end
    return false
end

local function is_in_battle(w, h)
    if is_cultivation_screen(w, h) then return false end
    if Auto.find_element("battle/win_rate_assets.png", { threshold = 0.85 }) ~= nil then
        return true
    end
    if Auto.find_element("battle/gear_left.png", { threshold = 0.85 }) ~= nil
        and Auto.find_element("battle/gear_right.png", { threshold = 0.85 }) ~= nil
    then
        return true
    end
    return Auto.find_element("battle/pause_assets.png", { threshold = 0.88 }) ~= nil
end

local function is_team_formation_visible()
    return Auto.find_element("teams/identify_assets.png", { threshold = 0.80 }) ~= nil
        or Auto.find_element("battle/normal_to_battle_assets.png", { threshold = 0.80 }) ~= nil
        or Auto.find_element("battle/chaim_to_battle_assets.png", { threshold = 0.80 }) ~= nil
end

local function is_back_on_stage_map(w, h)
    local bottom = string.upper(ocr_text(ratio_box(w, h, 0.01, 0.77, 0.20, 0.86)))
    return string.find(bottom, "NORMAL", 1, true) ~= nil
        or string.find(bottom, "HARD", 1, true) ~= nil
end

-- SpringCultivationRunner -----------------------------------------------------

local SpringCultivationRunner = {}
SpringCultivationRunner.__index = SpringCultivationRunner

function SpringCultivationRunner.new(opts)
    local req = opts or {}
    local mode = tostring(req.strategy_mode or "balanced_900")
    if mode ~= "balanced_900" and mode ~= "combo_collect" and mode ~= "fast_clear" then
        mode = "balanced_900"
    end
    local battle = battle_mod.Battle.new(false)
    battle.use_damage_p = bool_opt(req.use_damage_p, false)
    return setmetatable({
        strategy_mode = mode,
        team_number = int_opt(req.team_number, 1, 1, 40),
        skip_story = bool_opt(req.skip_story, true),
        max_minutes = int_opt(req.max_minutes, 20, 3, 60),
        use_damage_p = bool_opt(req.use_damage_p, false),
        battle = battle,
        state = {
            day = 1,
            zhi = 0,
            yong = 0,
            ren = 0,
            morale = 100,
            combos_seen = {},
        },
        lessons_started = 0,
        battles_fought = 0,
        last_day_seen = -1,
        stopped_reason = nil,
    }, SpringCultivationRunner)
end

local function is_slot_empty(w, h, slot_idx)
    -- Right schedule panel holds 3 vertical columns at x ~ 0.728, 0.800, 0.872.
    local ranges = {
        { 0.692, 0.764 },
        { 0.764, 0.836 },
        { 0.836, 0.908 },
    }
    local xr = ranges[slot_idx]
    if not xr then return false end
    local txt = ocr_text(ratio_box(w, h, xr[1], 0.22, xr[2], 0.38))
    return string.find(txt, "选择", 1, true) ~= nil
        or string.find(txt, "时间段", 1, true) ~= nil
        or string.find(txt, "一门", 1, true) ~= nil
        or string.find(string.lower(txt), "select", 1, true) ~= nil
end

-- Fill empty schedule slots by clicking each slot's top '+' button (y=0.162)
-- and picking an unassigned teacher card from the 2-row x 6-col bottom tray.
-- Verified live on 1920x1080 Day 3 (Slot 2/3 '+' at x=1536/1685, y=175).
function SpringCultivationRunner:try_optimize_schedule(w, h)
    local slot_xs = { 0.728, 0.800, 0.878 }
    local slot_plus_y = 0.162
    local tray_cells = {}
    local tray_xs = { 0.098, 0.200, 0.302, 0.404, 0.506, 0.608 }
    local tray_ys = { 0.798, 0.915 }
    for _, cx in ipairs(tray_xs) do
        for _, cy in ipairs(tray_ys) do
            tray_cells[#tray_cells + 1] = { cx, cy }
        end
    end

    local empty_slots = {}
    for i = 1, 3 do
        if is_slot_empty(w, h, i) then
            empty_slots[#empty_slots + 1] = i
        end
    end
    if #empty_slots == 0 then
        return false
    end

    -- Rotate starting tray cell by day (and shift when 状态 < 45) to cycle Sinners & Combos.
    local start_i = ((tonumber(self.state.day) or 1) - 1) % #tray_cells
    if (tonumber(self.state.morale) or 100) < REST_MORALE_THRESHOLD then
        start_i = (start_i + 3) % #tray_cells
    end

    local used_cells = {}
    local filled = 0
    for _, slot_i in ipairs(empty_slots) do
        local placed = false
        Auto.mouse_click(ratio_pt(w, h, slot_xs[slot_i], slot_plus_y))
        Auto.sleep(0.25)
        for step = 1, #tray_cells do
            local idx = ((start_i + step - 1) % #tray_cells) + 1
            if not used_cells[idx] then
                local cell = tray_cells[idx]
                Auto.mouse_click(ratio_pt(w, h, cell[1], cell[2]))
                Auto.sleep(0.32)
                if Auto.take_screenshot() ~= nil and not is_slot_empty(w, h, slot_i) then
                    used_cells[idx] = true
                    filled = filled + 1
                    placed = true
                    break
                end
            end
        end
        if not placed then
            -- Retry full tray without rotation exclusion (in case a slot accepts a different unlocked card).
            Auto.mouse_click(ratio_pt(w, h, slot_xs[slot_i], slot_plus_y))
            Auto.sleep(0.20)
            for idx, cell in ipairs(tray_cells) do
                if not used_cells[idx] then
                    Auto.mouse_click(ratio_pt(w, h, cell[1], cell[2]))
                    Auto.sleep(0.28)
                    if Auto.take_screenshot() ~= nil and not is_slot_empty(w, h, slot_i) then
                        used_cells[idx] = true
                        filled = filled + 1
                        break
                    end
                end
            end
        end
    end

    if filled > 0 then
        log.info(string.format(
            "[cult] 第%d天已填充 %d/%d 个空槽位 (状态=%d mode=%s)",
            self.state.day, filled, #empty_slots, self.state.morale, self.strategy_mode
        ))
        return true
    end
    return false
end

function SpringCultivationRunner:handle_story_or_popup(w, h)
    -- Server errors & reward modals via shared event_stages classifier.
    local popup_txt = ocr_text(ratio_box(w, h, 0.25, 0.26, 0.75, 0.74))
    local kind = event_stages.classify_popup(popup_txt)
    if kind == "server_error" then
        log.warning("[cult] 服务器错误，等待后重试")
        Auto.sleep(2.5)
        local rp = Auto.find_language_text("重试", "retry", ratio_box(w, h, 0.48, 0.56, 0.72, 0.74))
        Auto.mouse_click(rp or ratio_pt(w, h, 0.59, 0.64))
        Auto.sleep(1.5)
        return true
    end
    if kind == "reward_modal" then
        log.info("[cult] 关闭奖励弹窗")
        local cp = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.36, 0.56, 0.64, 0.78))
        Auto.mouse_click(cp or ratio_pt(w, h, 0.50, 0.655))
        Auto.sleep(0.8)
        return true
    end

    -- Story skip / confirm controls.
    if self.skip_story then
        -- 1) Confirm skip popup ("要跳过吗？") first.
        if Auto.click_element("scenes/story_skip_confirm_assets.png", { threshold = 0.72 }) then
            Auto.sleep(0.8)
            return true
        end
        if string.find(popup_txt, "跳过", 1, true) or string.find(string.lower(popup_txt), "skip", 1, true) then
            local skip_confirm = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.48, 0.60, 0.72, 0.76))
            log.info("[cult] 确认跳过剧情弹窗")
            Auto.mouse_click(skip_confirm or ratio_pt(w, h, 0.594, 0.671))
            Auto.sleep(1.0)
            return true
        end
        -- 2) If toolbar is already expanded (AUTO / >> visible), tap >> directly.
        local top_bar = string.upper(ocr_text(ratio_box(w, h, 0.66, 0.02, 0.90, 0.12)))
        if string.find(top_bar, "AUTO", 1, true) then
            log.info("[cult] 剧情工具栏已展开，点击跳过 (>>)")
            Auto.mouse_click(ratio_pt(w, h, 0.690, 0.063))
            Auto.sleep(0.6)
            return true
        end
        if Auto.click_element("scenes/story_skip_assets.png", { threshold = 0.72 })
            or Auto.click_element("event/skip_assets.png", { threshold = 0.72 })
        then
            Auto.sleep(0.6)
            return true
        end
        -- 3) Expand top-right story hamburger menu (☰) so >> becomes visible.
        if Auto.click_element("scenes/story_meun_assets.png", { threshold = 0.68 }) then
            log.info("[cult] 展开剧情跳过菜单 (template)")
            Auto.sleep(0.6)
            return true
        end
        -- Fallback: in Spring Cultivation cutscenes, top-left shows a location plaque and
        -- top-right ☰ sits at (0.932, 0.063) — never fires on cultivation/battle screens.
        local has_dialogue = ocr_text(ratio_box(w, h, 0.20, 0.80, 0.80, 0.96)) ~= ""
        local has_loc = ocr_text(ratio_box(w, h, 0.01, 0.02, 0.20, 0.12)) ~= ""
        if has_dialogue and has_loc then
            log.info("[cult] 展开剧情跳过菜单 (0.932, 0.063)")
            Auto.mouse_click(ratio_pt(w, h, 0.932, 0.063))
            Auto.sleep(0.6)
            Auto.mouse_click(ratio_pt(w, h, 0.690, 0.063))
            Auto.sleep(0.6)
            return true
        end
    end

    -- Cultivation day-result / continue / event-choice confirm buttons.
    if Auto.click_element("battle/battle_finish_confirm_assets.png", { threshold = 0.75 }) then
        Auto.sleep(0.8)
        return true
    end
    local confirm_btn = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.32, 0.55, 0.78, 0.92))
        or Auto.find_language_text("继续", "continue", ratio_box(w, h, 0.32, 0.55, 0.78, 0.92))
        or Auto.find_language_text("下一天", "next", ratio_box(w, h, 0.62, 0.76, 0.96, 0.96))
        or Auto.find_language_text("完成", "complete", ratio_box(w, h, 0.36, 0.66, 0.72, 0.92))
    if confirm_btn then
        Auto.mouse_click(confirm_btn)
        Auto.sleep(0.8)
        return true
    end
    return false
end

function SpringCultivationRunner:run()
    lifecycle.init_game()
    Auto.set_win()
    auto_mod.path_manager.initialize_paths(false)
    Auto.clear_img_cache()
    self.lessons_started = 0
    self.battles_fought = 0
    self.stopped_reason = nil
    self.last_day_seen = -1

    log.info(string.format(
        "开始执行切磋琢春养成: mode=%s team=%d skip_story=%s max_min=%d",
        self.strategy_mode, self.team_number, tostring(self.skip_story), self.max_minutes
    ))

    local deadline = Auto.wall_s() + self.max_minutes * 60
    local entered_cult = false
    local tap_advance_cd = 0

    while Auto.wall_s() < deadline do
        if Auto.take_screenshot() ~= nil then
            local w, h = frame_size()
            if entered_cult and is_back_on_stage_map(w, h) then
                log.info(string.format(
                    "[cult] 养成完成，已返回活动地图 (lessons=%d battles=%d final_day=%d 智=%d 勇=%d 仁=%d)",
                    self.lessons_started, self.battles_fought, self.state.day,
                    self.state.zhi, self.state.yong, self.state.ren
                ))
                return true
            end

            if is_cultivation_screen(w, h) then
                entered_cult = true
                self.state = read_cultivation_state(w, h, self.state)
                if self.state.day ~= self.last_day_seen then
                    self.last_day_seen = self.state.day
                    log.info(string.format(
                        "[cult] 第%d天 智=%d 勇=%d 仁=%d 状态=%d",
                        self.state.day, self.state.zhi, self.state.yong, self.state.ren, self.state.morale
                    ))
                end
                self:try_optimize_schedule(w, h)
                local start_btn = Auto.find_language_text("课程开始", "start", ratio_box(w, h, 0.74, 0.84, 0.98, 0.98))
                if start_btn then
                    Auto.mouse_click(start_btn)
                else
                    Auto.mouse_click(ratio_pt(w, h, 0.88, 0.92))
                end
                self.lessons_started = self.lessons_started + 1
                Auto.sleep(2.0)
            elseif is_team_formation_visible() then
                entered_cult = true
                log.info(string.format("[cult] 进入考核战斗编队页，选择编队 #%d", self.team_number))
                team_formation.select_battle_team(self.team_number)
                Auto.sleep(0.8)
                if self.battle:to_battle() == false then
                    log.warning("[cult] 考核战斗未能进入")
                else
                    self.battles_fought = self.battles_fought + 1
                    self.battle:fight({ use_damage_p = self.use_damage_p })
                end
                Auto.sleep(1.5)
            elseif is_in_battle(w, h) then
                entered_cult = true
                self.battles_fought = self.battles_fought + 1
                log.info(string.format("[cult] 开始考核战斗 #%d", self.battles_fought))
                self.battle:fight({ use_damage_p = self.use_damage_p })
                Auto.sleep(1.5)
            elseif is_exam_duel_screen(w, h) then
                entered_cult = true
                log.info("[cult] 考核单挑界面，点击开战铜锣")
                Auto.mouse_click(ratio_pt(w, h, 0.515, 0.900))
                Auto.sleep(0.3)
                Auto.key_press("enter")
                Auto.sleep(2.0)
            elseif self:handle_story_or_popup(w, h) then
                -- handled
            else
                -- Periodically tap center during dialogue/lesson animations to advance smoothly.
                tap_advance_cd = tap_advance_cd + 1
                if tap_advance_cd >= 2 then
                    tap_advance_cd = 0
                    Auto.mouse_click(ratio_pt(w, h, 0.50, 0.62))
                end
                Auto.sleep(0.6)
            end
        else
            if retry_mod.retry() == false then break end
        end
    end

    self.stopped_reason = "timeout"
    log.warning(string.format("[cult] 养成任务超时结束 (lessons=%d battles=%d)", self.lessons_started, self.battles_fought))
    return false
end

M.SpringCultivationRunner = SpringCultivationRunner
M.new = SpringCultivationRunner.new

util.register("shared.event.spring_cultivation", M)
return M
