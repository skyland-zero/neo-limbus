-- shared/event/event_exchange.lua: priority-based event Reward Exchange automation.
-- Works across BokGak / Intervallo events by reading the purchase modal title/stock/price
-- (no brittle item-icon templates required), supporting:
--   - priority_mode: "practical" | "cosmetics_first" | "resources_only" | "all_max"
--   - reserve_for_welfare: holds currency until welfare ID / E.G.O is affordable (default true)
--   - skip_cosmetics: skips banners / decos / ticket frames
--   - reserve_currency: minimum leftover event currency floor
--   - dry_run: scan & print prioritized exchange plan without spending currency

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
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

-- Pure helpers (unit-tested in dev/lua/tests/run.lua) -------------------------

local function parse_price_text(text)
    local s = tostring(text or "")
    local digits = string.match(s, "[xX×*]%s*(%d+)")
    if digits then return tonumber(digits) end
    -- Tolerate bare numeric price button if 'x' glyph was dropped.
    local bare = string.match(s, "^%s*(%d+)%s*$")
    if bare then return tonumber(bare) end
    return nil
end
M.parse_price_text = parse_price_text

local function parse_remaining_text(text)
    local s = tostring(text or "")
    local rem, cap = string.match(s, "(%d+)%s*/%s*(%d+)")
    if rem and cap then
        return tonumber(rem), tonumber(cap)
    end
    local single = string.match(s, "剩余[^%d]*(%d+)")
        or string.match(string.lower(s), "remain[^%d]*(%d+)")
        or string.match(string.lower(s), "left[^%d]*(%d+)")
    if single then
        local n = tonumber(single)
        return n, n
    end
    return nil, nil
end
M.parse_remaining_text = parse_remaining_text

local function parse_balance(text)
    local s = tostring(text or "")
    s = string.gsub(s, ",", "")
    local d = string.match(s, "(%d+)")
    return d and tonumber(d) or nil
end
M.parse_balance = parse_balance

local function classify_item(name)
    local raw = tostring(name or "")
    local lower = string.lower(raw)
    -- Cosmetics first so "名片装饰" / "特别车票" / "横幅" don't hit ticket/ID rules.
    if string.find(raw, "装饰", 1, true)
        or string.find(raw, "横幅", 1, true)
        or string.find(raw, "名片", 1, true)
        or string.find(raw, "边框", 1, true)
        or string.find(raw, "背景", 1, true)
        or string.find(raw, "车票", 1, true)
        or string.find(raw, "票券", 1, true)
        or string.find(lower, "banner", 1, true)
        or string.find(lower, "deco", 1, true)
        or string.find(lower, "frame", 1, true)
        or string.find(lower, "ticket deco", 1, true)
    then
        return "cosmetic"
    end
    if string.find(raw, "脑啡肽", 1, true) or string.find(lower, "enkephalin", 1, true) then
        return "enkephalin_box"
    end
    if string.find(raw, "提取券", 1, true) or string.find(lower, "extraction ticket", 1, true) then
        return "extraction_ticket"
    end
    if string.find(raw, "自选", 1, true) or string.find(lower, "nominable", 1, true) then
        return "shard_crate_select"
    end
    if string.find(raw, "碎片", 1, true) or string.find(lower, "shard crate", 1, true) or string.find(lower, "egoshard", 1, true) then
        return "shard_crate"
    end
    if string.find(raw, "训练券", 1, true) or string.find(raw, "经验", 1, true) or string.find(lower, "training ticket", 1, true) then
        return "training_ticket"
    end
    if string.find(raw, "纺锤", 1, true) or string.find(raw, "丝线", 1, true) or string.find(raw, "纽", 1, true) or string.find(lower, "thread", 1, true) then
        return "thread"
    end
    -- Welfare ID / E.G.O detection (e.g. 黑兽 - 酉 辛克莱, sinner names, E.G.O).
    local id_tokens = {
        "黑兽", "辛克莱", "堂吉诃德", "鸿璐", "良秀", "默尔索", "希斯克利夫",
        "李箱", "浮士德", "罗佳", "以实玛利", "奥提斯", "格里高尔", "E.G.O", "EGO",
        "sinclair", "don quixote", "hong lu", "ryoshu", "meursault", "heathcliff",
        "yi sang", "faust", "rodion", "ishmael", "outis", "gregor", "heishou",
    }
    for _, tok in ipairs(id_tokens) do
        if string.find(raw, tok, 1, true) or string.find(lower, string.lower(tok), 1, true) then
            return "welfare_id"
        end
    end
    return "unknown"
end
M.classify_item = classify_item

local PRIORITY_TABLES = {
    practical = {
        welfare_id = 1,
        enkephalin_box = 2,
        extraction_ticket = 3,
        shard_crate_select = 4,
        shard_crate = 5,
        thread = 6,
        training_ticket = 7,
        unknown = 8,
        cosmetic = 9,
    },
    cosmetics_first = {
        welfare_id = 1,
        cosmetic = 2,
        enkephalin_box = 3,
        extraction_ticket = 4,
        shard_crate_select = 5,
        shard_crate = 6,
        thread = 7,
        training_ticket = 8,
        unknown = 9,
    },
    resources_only = {
        welfare_id = 1,
        enkephalin_box = 2,
        extraction_ticket = 3,
        shard_crate_select = 4,
        shard_crate = 5,
        thread = 6,
        training_ticket = 7,
        unknown = 8,
        cosmetic = 99,
    },
    all_max = {
        welfare_id = 1,
        enkephalin_box = 2,
        extraction_ticket = 3,
        shard_crate_select = 4,
        shard_crate = 5,
        thread = 6,
        training_ticket = 7,
        cosmetic = 8,
        unknown = 9,
    },
}

local function item_priority(kind, mode)
    local tbl = PRIORITY_TABLES[mode] or PRIORITY_TABLES.practical
    return tbl[kind] or 9
end
M.item_priority = item_priority

local function plan_purchases(catalog, balance, opts)
    local req = opts or {}
    local mode = tostring(req.priority_mode or "practical")
    if PRIORITY_TABLES[mode] == nil then mode = "practical" end
    local skip_cosmetics = req.skip_cosmetics
    if skip_cosmetics == nil then
        skip_cosmetics = (mode == "resources_only" or mode == "practical")
    else
        skip_cosmetics = bool_opt(skip_cosmetics, true)
    end
    if mode == "cosmetics_first" or mode == "all_max" then
        if req.skip_cosmetics == nil then skip_cosmetics = false end
    end
    local reserve_for_welfare = bool_opt(req.reserve_for_welfare, true)
    local reserve_currency = int_opt(req.reserve_currency, 0, 0, 999999)
    local avail = math.max(0, math.floor(tonumber(balance) or 0))

    -- Copy & score in-stock items.
    local scored = {}
    local unpaid_welfare = nil
    for _, item in ipairs(catalog or {}) do
        local rem = math.floor(tonumber(item.remaining) or 0)
        local cost = math.floor(tonumber(item.cost) or 0)
        local kind = item.kind or classify_item(item.name)
        if rem > 0 and cost > 0 then
            if kind == "welfare_id" and avail - reserve_currency < cost then
                if unpaid_welfare == nil or cost < unpaid_welfare.cost then
                    unpaid_welfare = { name = item.name, cost = cost, remaining = rem }
                end
            end
            local prio = item_priority(kind, mode)
            if not (skip_cosmetics and kind == "cosmetic") and prio < 99 then
                scored[#scored + 1] = {
                    item = item,
                    kind = kind,
                    prio = prio,
                    cost = cost,
                    remaining = rem,
                }
            end
        end
    end

    if reserve_for_welfare and unpaid_welfare ~= nil then
        return {}, "reserved_for_welfare", unpaid_welfare
    end

    table.sort(scored, function(a, b)
        if a.prio ~= b.prio then return a.prio < b.prio end
        if a.cost ~= b.cost then return a.cost < b.cost end
        return tostring(a.item.name or "") < tostring(b.item.name or "")
    end)

    local plan = {}
    local left = avail - reserve_currency
    for _, entry in ipairs(scored) do
        if left >= entry.cost then
            local max_qty = math.min(entry.remaining, math.floor(left / entry.cost))
            if max_qty >= 1 then
                plan[#plan + 1] = {
                    name = entry.item.name,
                    kind = entry.kind,
                    cost = entry.cost,
                    qty = max_qty,
                    total_cost = max_qty * entry.cost,
                    page = entry.item.page,
                    col = entry.item.col,
                    row = entry.item.row,
                    price_x = entry.item.price_x,
                    price_y = entry.item.price_y,
                }
                left = left - max_qty * entry.cost
            end
        end
    end
    return plan, (#plan > 0 and "ok" or "nothing_affordable"), nil
end
M.plan_purchases = plan_purchases

-- Screen readers & navigation ------------------------------------------------

local function is_exchange_screen(w, h)
    local left_txt = ocr_text(ratio_box(w, h, 0.06, 0.42, 0.36, 0.72))
    if string.find(left_txt, "奖励兑换", 1, true)
        or string.find(left_txt, "花费", 1, true)
        or string.find(string.lower(left_txt), "reward exchange", 1, true)
    then
        return true
    end
    return false
end

local function is_buy_modal_open(w, h)
    local txt = ocr_text(ratio_box(w, h, 0.38, 0.50, 0.68, 0.76))
    if string.find(txt, "剩余兑换次数", 1, true)
        or string.find(string.lower(txt), "remaining", 1, true)
    then
        return true
    end
    return false
end

local function dismiss_buy_modal(w, h)
    local cancel_pt = Auto.find_language_text("取消", "cancel", ratio_box(w, h, 0.28, 0.62, 0.72, 0.78))
    if cancel_pt then
        Auto.mouse_click(cancel_pt)
    else
        Auto.mouse_click(ratio_pt(w, h, 0.50, 0.688))
    end
    Auto.sleep(0.8)
end

local function read_balance(w, h)
    local txt = ocr_text(ratio_box(w, h, 0.20, 0.73, 0.31, 0.83))
    local v = parse_balance(txt)
    if v == nil then
        txt = ocr_text(ratio_box(w, h, 0.20, 0.73, 0.31, 0.83), 120)
        v = parse_balance(txt)
    end
    return v, txt
end

local function clean_modal_title(raw)
    local s = tostring(raw or "")
    s = string.gsub(s, "持有数.*$", "")
    s = string.gsub(s, "持有量.*$", "")
    s = string.gsub(s, "剩余.*$", "")
    s = string.gsub(s, "^%s+", "")
    s = string.gsub(s, "%s+$", "")
    return s
end

local function read_buy_modal_info(w, h)
    -- Read standard title row first (avoids catching top "EFFECT" badges on cosmetics);
    -- only fall back to the raised crop when a consumable shows "持有数" / "持有量".
    local raw_lower = ocr_text(ratio_box(w, h, 0.41, 0.24, 0.72, 0.37))
    local title_txt = clean_modal_title(raw_lower)
    if title_txt == ""
        or string.find(raw_lower, "持有数", 1, true)
        or string.find(raw_lower, "持有量", 1, true)
    then
        local upper_txt = clean_modal_title(ocr_text(ratio_box(w, h, 0.41, 0.16, 0.72, 0.31)))
        if upper_txt ~= "" then title_txt = upper_txt end
    end
    local rem_crop = ratio_box(w, h, 0.36, 0.49, 0.68, 0.58)
    local rem_txt = ocr_text(rem_crop)
    local rem, cap = parse_remaining_text(rem_txt)
    if rem == nil then
        local rem_t = ocr_text(rem_crop, 120)
        if rem_t ~= "" then rem_txt = rem_t end
        rem, cap = parse_remaining_text(rem_txt)
    end
    return {
        name = title_txt,
        remaining = rem,
        cap = cap,
        raw_rem = rem_txt,
    }
end

local function scroll_grid_down(w, h)
    local sx = util.to_int(w * 0.68)
    Auto.mouse_swipe_for_scroll({ sx, util.to_int(h * 0.78) }, {
        dy = -util.to_int(h * 0.46),
    })
    Auto.sleep(1.0)
end

local function scroll_grid_top(w, h, steps)
    local sx = util.to_int(w * 0.68)
    for _ = 1, (steps or 3) do
        Auto.mouse_swipe_for_scroll({ sx, util.to_int(h * 0.30) }, {
            dy = util.to_int(h * 0.50),
        })
        Auto.sleep(0.5)
    end
    Auto.sleep(0.5)
end

-- Find clickable "x<cost>" price buttons and card "剩余 X/Y" stock on the right-hand 4-column grid.
local function find_visible_price_buttons(w, h)
    local col_xs = { 0.468, 0.608, 0.748, 0.888 }
    local col_half = 0.064
    local found = {}
    local row_bands = {
        { 0.40, 0.56 },
        { 0.80, 0.96 },
    }
    for r_idx, band in ipairs(row_bands) do
        for c_idx, cx_r in ipairs(col_xs) do
            local crop = ratio_box(w, h, cx_r - col_half, band[1], cx_r + col_half, band[2])
            local txt = ocr_text(crop)
            local cost = parse_price_text(txt)
            if cost == nil then
                txt = ocr_text(crop, 120)
                cost = parse_price_text(txt)
            end
            if cost and cost > 0 then
                -- Read "剩余 X/Y" directly above the price button as reliable stock fallback.
                local stock_y1 = math.max(0.10, band[1] - 0.11)
                local stock_y2 = math.max(stock_y1 + 0.04, band[1] + 0.01)
                local stock_crop = ratio_box(w, h, cx_r - col_half, stock_y1, cx_r + col_half, stock_y2)
                local stock_txt = ocr_text(stock_crop)
                local card_rem, card_cap = parse_remaining_text(stock_txt)
                if card_rem == nil then
                    stock_txt = ocr_text(stock_crop, 120)
                    card_rem, card_cap = parse_remaining_text(stock_txt)
                end
                found[#found + 1] = {
                    row = r_idx,
                    col = c_idx,
                    cost = cost,
                    card_rem = card_rem,
                    card_cap = card_cap,
                    price_x = util.to_int(w * cx_r),
                    price_y = util.to_int(h * ((band[1] + band[2]) / 2)),
                    raw = txt,
                    raw_stock = stock_txt,
                }
            end
        end
    end
    return found
end

-- EventExchangeRunner ---------------------------------------------------------

local EventExchangeRunner = {}
EventExchangeRunner.__index = EventExchangeRunner

function EventExchangeRunner.new(opts)
    local req = opts or {}
    local mode = tostring(req.priority_mode or "practical")
    if PRIORITY_TABLES[mode] == nil then mode = "practical" end
    local skip_cos = req.skip_cosmetics
    if skip_cos == nil then
        skip_cos = (mode == "practical" or mode == "resources_only")
    else
        skip_cos = bool_opt(skip_cos, true)
    end
    return setmetatable({
        priority_mode = mode,
        reserve_for_welfare = bool_opt(req.reserve_for_welfare, true),
        skip_cosmetics = skip_cos,
        reserve_currency = int_opt(req.reserve_currency, 0, 0, 999999),
        max_scroll_pages = int_opt(req.max_scroll_pages, 3, 1, 8),
        dry_run = bool_opt(req.dry_run, false),
        purchased = {},
        stopped_reason = nil,
    }, EventExchangeRunner)
end

function EventExchangeRunner:check_server_popup(w, h)
    local txt = ocr_text(ratio_box(w, h, 0.28, 0.28, 0.72, 0.72))
    if event_stages.classify_popup(txt) == "server_error" then
        log.warning("[shop] 检测到服务器错误弹窗，等待后重试")
        Auto.sleep(2.5)
        local rp = Auto.find_language_text("重试", "retry", ratio_box(w, h, 0.48, 0.56, 0.72, 0.74))
        Auto.mouse_click(rp or ratio_pt(w, h, 0.59, 0.64))
        Auto.sleep(2.0)
        return true
    end
    if event_stages.classify_popup(txt) == "reward_modal" then
        local cp = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.36, 0.56, 0.64, 0.78))
        Auto.mouse_click(cp or ratio_pt(w, h, 0.50, 0.655))
        Auto.sleep(1.0)
        return true
    end
    return false
end

function EventExchangeRunner:navigate_to_exchange()
    local start_time = Auto.wall_s()
    while true do
        if (Auto.wall_s() - start_time) >= 60 then
            log.error("[shop] 进入活动奖励兑换页面超时")
            self.stopped_reason = "enter_timeout"
            return false
        end
        if Auto.take_screenshot() ~= nil then
            local w, h = frame_size()
            if self:check_server_popup(w, h) then
                -- retry
            elseif is_buy_modal_open(w, h) then
                dismiss_buy_modal(w, h)
            elseif is_exchange_screen(w, h) then
                log.info("[shop] 已进入活动奖励兑换页面")
                return true
            else
                -- Try top-right 奖励兑换 (stage map) first, then bottom-left (event home).
                local top_crop = ratio_box(w, h, 0.91, 0.03, 0.995, 0.16)
                local top_btn = Auto.find_language_text("奖励兑换", "reward exchange", top_crop)
                    or Auto.find_text_element("兑换", top_crop)
                local top_map = string.upper(ocr_text(ratio_box(w, h, 0.01, 0.77, 0.20, 0.86)))
                local on_map = string.find(top_map, "NORMAL", 1, true) ~= nil
                    or string.find(top_map, "HARD", 1, true) ~= nil
                    or string.find(ocr_text(ratio_box(w, h, 0.42, 0.02, 0.85, 0.14)), "EX", 1, true) ~= nil
                if top_btn then
                    log.info(string.format("[shop] 点击地图右上奖励兑换(OCR): %d,%d", util.to_int(top_btn[1]), util.to_int(top_btn[2])))
                    Auto.mouse_click(top_btn)
                    Auto.sleep(2.0)
                elseif on_map then
                    local pt = ratio_pt(w, h, 0.956, 0.080)
                    log.info(string.format("[shop] 点击地图右上奖励兑换(兜底): %d,%d", pt[1], pt[2]))
                    Auto.mouse_click(pt)
                    Auto.sleep(2.0)
                else
                    local home_crop = ratio_box(w, h, 0.08, 0.80, 0.28, 0.96)
                    local home_btn = Auto.find_language_text("奖励兑换", "reward exchange", home_crop)
                        or Auto.find_text_element("兑换", home_crop)
                    if home_btn then
                        log.info(string.format("[shop] 点击活动主页奖励兑换(OCR): %d,%d", util.to_int(home_btn[1]), util.to_int(home_btn[2])))
                        Auto.mouse_click(home_btn)
                        Auto.sleep(2.0)
                    else
                        local helper = event_stages.new({ claim_ex_rewards = false })
                        if not helper:navigate_to_stage_map() then
                            self.stopped_reason = helper.stopped_reason or "enter_timeout"
                            return false
                        end
                        Auto.sleep(0.6)
                    end
                end
            end
        end
    end
end

function EventExchangeRunner:scan_catalog()
    local w, h = frame_size()
    local catalog = {}
    local seen_keys = {}
    for page = 1, self.max_scroll_pages do
        if Auto.take_screenshot() == nil then break end
        self:check_server_popup(w, h)
        local btns = find_visible_price_buttons(w, h)
        local new_on_page = 0
        for _, b in ipairs(btns) do
            Auto.mouse_click({ b.price_x, b.price_y })
            Auto.sleep(1.0)
            if Auto.take_screenshot() ~= nil and is_buy_modal_open(w, h) then
                local info = read_buy_modal_info(w, h)
                dismiss_buy_modal(w, h)
                local rem = info.remaining
                local cap = info.cap
                if (rem == nil or rem <= 0) and b.card_rem ~= nil then
                    rem = b.card_rem
                    cap = b.card_cap or b.card_rem
                end
                rem = rem or 0
                cap = cap or rem
                local key = tostring(info.name) .. "|" .. tostring(b.cost)
                if info.name ~= "" and not seen_keys[key] then
                    seen_keys[key] = true
                    new_on_page = new_on_page + 1
                    catalog[#catalog + 1] = {
                        page = page,
                        row = b.row,
                        col = b.col,
                        price_x = b.price_x,
                        price_y = b.price_y,
                        cost = b.cost,
                        name = info.name,
                        kind = classify_item(info.name),
                        remaining = rem,
                        cap = cap,
                    }
                    log.info(string.format(
                        "[shop] p%d r%dc%d: '%s' kind=%s cost=%d rem=%d/%d (modal='%s' card='%s')",
                        page, b.row, b.col, info.name, classify_item(info.name),
                        b.cost, rem, cap, tostring(info.raw_rem or ""), tostring(b.raw_stock or "")
                    ))
                end
            elseif Auto.take_screenshot() ~= nil then
                -- Dismiss tooltip if a tap hit an icon instead of price button.
                Auto.mouse_click(ratio_pt(w, h, 0.18, 0.25))
                Auto.sleep(0.3)
            end
        end
        if page < self.max_scroll_pages then
            if page > 1 and new_on_page == 0 then
                break
            end
            scroll_grid_down(w, h)
        end
    end
    scroll_grid_top(w, h, self.max_scroll_pages)
    return catalog
end

function EventExchangeRunner:execute_plan(plan)
    local w, h = frame_size()
    local cur_page = 1
    for _, step in ipairs(plan) do
        while cur_page < step.page do
            scroll_grid_down(w, h)
            cur_page = cur_page + 1
        end
        while cur_page > step.page do
            scroll_grid_top(w, h, cur_page - 1)
            cur_page = 1
            while cur_page < step.page do
                scroll_grid_down(w, h)
                cur_page = cur_page + 1
            end
        end
        Auto.mouse_click({ step.price_x, step.price_y })
        Auto.sleep(1.0)
        if Auto.take_screenshot() ~= nil and is_buy_modal_open(w, h) then
            local info = read_buy_modal_info(w, h)
            if info.name == "" or info.remaining <= 0 then
                dismiss_buy_modal(w, h)
            else
                -- Tap >> (max affordable quantity), then confirm button ONLY if present.
                Auto.mouse_click(ratio_pt(w, h, 0.653, 0.475))
                Auto.sleep(0.5)
                local buy_pt = Auto.find_language_text("兑换", "exchange", ratio_box(w, h, 0.48, 0.62, 0.72, 0.76))
                    or Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.48, 0.62, 0.72, 0.76))
                if buy_pt then
                    Auto.mouse_click(buy_pt)
                    Auto.sleep(1.2)
                    self:check_server_popup(w, h)
                    self.purchased[#self.purchased + 1] = step
                    log.info(string.format("[shop] 已兑换: '%s' x%d (耗费 %d)", step.name, step.qty, step.total_cost))
                else
                    log.info(string.format("[shop] '%s' 余额不足以兑换，跳过", step.name))
                    dismiss_buy_modal(w, h)
                end
            end
        end
    end
end

function EventExchangeRunner:run()
    lifecycle.init_game()
    Auto.set_win()
    auto_mod.path_manager.initialize_paths(false)
    Auto.clear_img_cache()
    self.purchased = {}
    self.stopped_reason = nil

    log.info(string.format(
        "开始执行活动奖励兑换: mode=%s reserve_welfare=%s skip_cos=%s reserve=%d dry_run=%s",
        self.priority_mode,
        tostring(self.reserve_for_welfare),
        tostring(self.skip_cosmetics),
        self.reserve_currency,
        tostring(self.dry_run)
    ))

    if not self:navigate_to_exchange() then
        return false
    end

    local w, h = frame_size()
    local balance, raw_bal = read_balance(w, h)
    if balance == nil then
        log.error("[shop] 无法读取当前活动代币余额: raw='" .. tostring(raw_bal) .. "'")
        self.stopped_reason = "balance_ocr_failed"
        return false
    end
    log.info(string.format("[shop] 当前活动代币余额: %d", balance))

    local catalog = self:scan_catalog()
    local plan, reason, welfare = plan_purchases(catalog, balance, {
        priority_mode = self.priority_mode,
        skip_cosmetics = self.skip_cosmetics,
        reserve_for_welfare = self.reserve_for_welfare,
        reserve_currency = self.reserve_currency,
    })

    if reason == "reserved_for_welfare" and welfare then
        log.info(string.format(
            "[shop] 暂存代币等待福利人格/E.G.O [%s]（当前 %d / 需要 %d），本次不兑换其他物品",
            welfare.name, balance, welfare.cost
        ))
        self.stopped_reason = "reserved_for_welfare"
        return true
    end

    if #plan == 0 then
        log.info(string.format("[shop] 暂无可按策略兑换的物品 (reason=%s balance=%d)", reason, balance))
        return true
    end

    for i, step in ipairs(plan) do
        log.info(string.format(
            "[shop] 兑换计划 #%d: '%s' (%s) x%d = %d",
            i, step.name, step.kind, step.qty, step.total_cost
        ))
    end

    if self.dry_run then
        log.info("[shop] dry_run=true，仅输出计划不执行兑换")
        self.stopped_reason = "dry_run"
        return true
    end

    self:execute_plan(plan)
    log.info(string.format("[shop] 活动奖励兑换结束: count=%d", #self.purchased))
    return true
end

M.EventExchangeRunner = EventExchangeRunner
M.new = EventExchangeRunner.new

util.register("shared.event.event_exchange", M)
return M
