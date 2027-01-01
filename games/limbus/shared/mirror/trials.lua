-- shared/mirror/trials.lua
-- Mirror Dungeon Mounting Trial / Adversity (苦难 / 逆境 / 制约) parser,
-- risk-scoring engine, and achievement-mode policy helper.
-- Pure Lua (depends only on shared.runtime.limbus_util); safe to run offline.

local util = require("shared.runtime.limbus_util")

local M = {}

local STRATEGY_SET = {
    auto = true,
    safe = true,
    true_damage = true,
    evade_solo = true,
    speed = true,
    achievement_collect = true,
}

local ACHIEVEMENT_MODE_SET = {
    none = true,
    no_shop_refresh = true,
    collect_gifts = true,
    cost_hoard_3000 = true,
}

local TRUE_DAMAGE_ROUTES = {
    rupture_thrill_route = true,
    tremor_downpour_route = true,
    burn_glimpse_route = true,
    sinking_frost_route = true,
}

-- Per-point / per-percent penalty weights (negative = worse for the player).
-- Community baseline: 1 Clash/Base Power ~= 3 Offense Levels; Coin Power scales
-- across every coin on multi-coin skills so it is heavily avoided.
local WEIGHTS = {
    safe = {
        coin_power = 100.0,
        base_power = 45.0,
        final_power = 40.0,
        clash_power = 30.0,
        offense_level = 9.0,
        enemy_level = 5.0,
        damage_dealt = 3.0,
        damage_taken = 1.2,
        defense_level = 2.0,
        max_hp = 0.6,
        unowned_bonus = 6.0,
        primary_bonus = 12.0,
        secondary_bonus = 6.0,
    },
    true_damage = {
        coin_power = 120.0,
        base_power = 55.0,
        final_power = 48.0,
        clash_power = 36.0,
        offense_level = 11.0,
        enemy_level = 5.0,
        damage_dealt = 3.5,
        damage_taken = 0.3,
        defense_level = 0.3,
        max_hp = 0.1,
        unowned_bonus = 6.0,
        primary_bonus = 12.0,
        secondary_bonus = 6.0,
    },
    evade_solo = {
        coin_power = 120.0,
        base_power = 55.0,
        final_power = 48.0,
        clash_power = 40.0,
        offense_level = 12.0,
        enemy_level = 6.0,
        damage_dealt = 3.5,
        damage_taken = 1.0,
        defense_level = 1.5,
        max_hp = 0.4,
        unowned_bonus = 6.0,
        primary_bonus = 12.0,
        secondary_bonus = 6.0,
    },
    speed = {
        coin_power = 80.0,
        base_power = 35.0,
        final_power = 32.0,
        clash_power = 22.0,
        offense_level = 5.0,
        enemy_level = 4.0,
        damage_dealt = 2.0,
        damage_taken = 2.5,
        defense_level = 5.0,
        max_hp = 1.4,
        unowned_bonus = 4.0,
        primary_bonus = 10.0,
        secondary_bonus = 5.0,
    },
    achievement_collect = {
        coin_power = 60.0,
        base_power = 25.0,
        final_power = 22.0,
        clash_power = 15.0,
        offense_level = 4.0,
        enemy_level = 3.0,
        damage_dealt = 1.5,
        damage_taken = 0.8,
        defense_level = 1.0,
        max_hp = 0.3,
        unowned_bonus = 50.0,
        primary_bonus = 8.0,
        secondary_bonus = 4.0,
    },
}

-- Each pattern matches a keyword followed within a short span by an optional +/- sign and number.
local TRIAL_PATTERNS = {
    { kind = "coin_power", terms = { "硬币威力", "硬幣威力", "加算硬币", "加算硬幣", "coin power", "coinpower" }, default_val = 1 },
    { kind = "base_power", terms = { "基础威力", "基礎威力", "base power", "basepower" }, default_val = 1 },
    { kind = "final_power", terms = { "最终威力", "最終威力", "final power", "finalpower" }, default_val = 1 },
    { kind = "clash_power", terms = { "拼点威力", "拚點威力", "clash power", "clashpower" }, default_val = 1 },
    { kind = "offense_level", terms = { "攻击等级", "攻擊等級", "offense level", "offenselevel", "off. level" }, default_val = 3 },
    { kind = "enemy_level", terms = { "敌方等级", "敵方等級", "enemy level", "enemylevel" }, default_val = 1 },
    { kind = "defense_level", terms = { "防御等级", "防禦等級", "defense level", "defenselevel", "def. level" }, default_val = 3 },
    { kind = "damage_dealt", terms = { "造成的伤害", "造成的傷害", "造成伤害", "造成傷害", "伤害量", "傷害量", "damage dealt", "damagedealt" }, default_val = 15 },
    { kind = "damage_taken", terms = { "受到的伤害", "受到的傷害", "受到伤害", "受到傷害", "所受伤害", "所受傷害", "damage taken", "damagetaken", "damage received" }, default_val = 15 },
    { kind = "max_hp", terms = { "体力上限", "體力上限", "最大生命", "max hp", "maxhp" }, default_val = 15 },
}

local function normalize_text(text)
    local s = util.to_ascii_digits(tostring(text or ""))
    s = string.gsub(s, "＋", "+")
    s = string.gsub(s, "－", "-")
    s = string.gsub(s, "％", "%%")
    s = string.lower(s)
    return s
end

local function extract_number_near(norm, end_pos, default_val)
    local tail = string.sub(norm, end_pos + 1, end_pos + 28)
    for _, filler in ipairs({ "提升", "增加", "减少", "降低", "提高", "上升", "下降", "至", "为", "為", "：", ":", "up", "by", "of", "to", "for" }) do
        tail = string.gsub(tail, filler, " ")
    end
    local n_str = string.match(tail, "^[%s+-]*([%d]+%.?%d*)")
        or string.match(tail, "[%s+-]+([%d]+%.?%d*)")
    if n_str ~= nil then
        local n = tonumber(n_str)
        if n ~= nil and n > 0 and n <= 500 then
            return n
        end
    end
    return default_val
end

local function find_fuzzy_term_end(norm, term)
    -- Only allow 1-codepoint fuzzy match for non-ASCII CJK terms >= 4 codepoints.
    if string.byte(term, 1) == nil or string.byte(term, 1) < 0x80 then return nil end
    local term_cps = util.utf8_chars(term)
    local tlen = #term_cps
    if tlen < 4 then return nil end
    local norm_cps = util.utf8_chars(norm)
    local nlen = #norm_cps
    if nlen < tlen then return nil end
    local starts = {}
    local p = 1
    while p <= #norm do
        starts[#starts + 1] = p
        local _, np = util.utf8_decode(norm, p)
        p = np
    end
    local win = {}
    for i = 1, nlen - tlen + 1 do
        for k = 1, tlen do win[k] = norm_cps[i + k - 1] end
        if util.levenshtein(win, term_cps, false) <= 1 then
            local end_idx = i + tlen - 1
            local end_byte = starts[end_idx + 1] and (starts[end_idx + 1] - 1) or #norm
            return starts[i], end_byte
        end
    end
    return nil
end

local function parse_trials(text)
    local norm = normalize_text(text)
    if norm == "" then return {} end
    local found = {}
    for _, spec in ipairs(TRIAL_PATTERNS) do
        local best_val = nil
        local search_from = 1
        while search_from <= #norm do
            local s, e = nil, nil
            for _, term in ipairs(spec.terms) do
                local ts, te = string.find(norm, term, search_from, true)
                if ts ~= nil and (s == nil or ts < s) then
                    s, e = ts, te
                end
            end
            if s == nil then break end
            local val = extract_number_near(norm, e, spec.default_val)
            best_val = (best_val or 0) + val
            search_from = e + 1
        end
        if best_val == nil then
            for _, term in ipairs(spec.terms) do
                local fs, fe = find_fuzzy_term_end(norm, term)
                if fs ~= nil and fe ~= nil then
                    best_val = extract_number_near(norm, fe, spec.default_val)
                    break
                end
            end
        end
        if best_val ~= nil then
            found[#found + 1] = { kind = spec.kind, value = best_val }
        end
    end
    return found
end

local function format_summary(parsed)
    if type(parsed) ~= "table" or #parsed == 0 then return "" end
    local parts = {}
    for i = 1, #parsed do
        local t = parsed[i]
        local suffix = (t.kind == "max_hp" or t.kind == "damage_dealt" or t.kind == "damage_taken") and "%" or ""
        local sign = t.kind == "damage_taken" and "-" or "+"
        parts[i] = string.format("%s%s%g%s", tostring(t.kind), sign, tonumber(t.value) or 0, suffix)
    end
    return table.concat(parts, ",")
end

local function resolve_strategy(raw, ctx)
    local name = tostring(raw or "auto")
    if name == "" or name == "auto" or not STRATEGY_SET[name] then
        local c = ctx or {}
        if c.achievement_mode == "collect_gifts" then
            return "achievement_collect"
        end
        if util.is_enabled(c.defense_for_solo) or c.strategy_id == "opening_defense_split" then
            return "evade_solo"
        end
        if type(c.route_id) == "string" and TRUE_DAMAGE_ROUTES[c.route_id] then
            return "true_damage"
        end
        local hard = util.is_enabled(c.hard_mode)
        local floor = tonumber(c.floor) or 0
        if (not hard) and floor <= 5 then
            return "speed"
        end
        return "safe"
    end
    return name
end

local function score_card(info, strategy, opts)
    local strat = WEIGHTS[strategy] and strategy or "safe"
    local w = WEIGHTS[strat]
    local req = opts or {}
    local allow_coin = util.is_enabled(req.allow_coin_power)
    local parsed = info.parsed
    if parsed == nil then
        parsed = parse_trials(info.text or "")
    end

    local penalty = 0.0
    local has_coin_power = false
    for i = 1, #parsed do
        local t = parsed[i]
        local val = tonumber(t.value) or 0
        if t.kind == "coin_power" then
            has_coin_power = true
            if not allow_coin then
                penalty = penalty + val * w.coin_power
            end
        elseif w[t.kind] ~= nil then
            penalty = penalty + val * w[t.kind]
        end
    end

    local bonus = 0.0
    if info.is_owned == false then
        bonus = bonus + w.unowned_bonus
    end
    if info.system_match then
        bonus = bonus + w.primary_bonus
    elseif info.secondary_match then
        bonus = bonus + w.secondary_bonus
    end

    -- Optional guard against OCR-missed blank trial text beating a known mild card solely on bonus.
    local unknown_pen = tonumber(req.unknown_trial_penalty) or 0
    if #parsed == 0 and unknown_pen > 0 then
        penalty = penalty + unknown_pen
    end

    return bonus - penalty, parsed, has_coin_power
end

local function normalize_achievement_mode(raw)
    local s = tostring(raw or "none")
    if s == "" or not ACHIEVEMENT_MODE_SET[s] then
        return "none"
    end
    return s
end

local function apply_achievement_mode(mirror_obj)
    if type(mirror_obj) ~= "table" then return "none" end
    local mode = normalize_achievement_mode(mirror_obj.achievement_mode)
    mirror_obj.achievement_mode = mode
    if mode == "none" then
        return mode
    end
    local shop = mirror_obj.shop
    if mode == "no_shop_refresh" then
        if type(shop) == "table" then
            shop.max_keyword_refresh = 0
            shop.max_normal_refresh = 0
            shop.do_not_fuse = true
            shop.fuse_switch = false
            shop.fuse_aggressive_switch = false
        end
    elseif mode == "collect_gifts" then
        if mirror_obj.trial_strategy == nil or mirror_obj.trial_strategy == "" or mirror_obj.trial_strategy == "auto" then
            mirror_obj.trial_strategy = "achievement_collect"
        end
        mirror_obj.reward_cards = true
        if (tonumber(mirror_obj.reward_cards_select) or 0) == 0 then
            mirror_obj.reward_cards_select = 3 -- gain_ego first
        end
        if type(shop) == "table" then
            shop.do_not_buy = false
        end
    elseif mode == "cost_hoard_3000" then
        mirror_obj.reward_cards = true
        mirror_obj.reward_cards_select = 2 -- gain_cost first
        if type(shop) == "table" then
            shop.ignore_shop = { 1, 1, 1, 0, 0 }
            shop.do_not_buy = false
            shop.do_not_fuse = true
            shop.do_not_enhance = true
            shop.do_not_sell = true
            shop.fuse_switch = false
            shop.fuse_aggressive_switch = false
            shop.max_keyword_refresh = 0
            shop.max_normal_refresh = 0
        end
    end
    return mode
end

M.STRATEGY_SET = STRATEGY_SET
M.ACHIEVEMENT_MODE_SET = ACHIEVEMENT_MODE_SET
M.TRUE_DAMAGE_ROUTES = TRUE_DAMAGE_ROUTES
M.WEIGHTS = WEIGHTS
M.parse_trials = parse_trials
M.format_summary = format_summary
M.resolve_strategy = resolve_strategy
M.score_card = score_card
M.normalize_achievement_mode = normalize_achievement_mode
M.apply_achievement_mode = apply_achievement_mode

util.register("shared.mirror.trials", M)
return M
