-- collection/scan.lua: scan owned identities / E.G.O via Sinners -> All pages.
--
-- Flow (calibrated at 1920x1080, coordinates are scaled to the actual client):
--   main menu -> 罪人 -> 全人格 -> 已拥有 (owned-only view)
--   for each sinner slot on the left panel: open 人格 list, OCR each card title,
--   fuzzy-match against that sinner's identities; then switch to E.G.O tab and do
--   the same for E.G.O. Results are merged into config/collection.json (union).

local amod = require("shared.runtime.limbus_auto")
local Auto = amod.Auto
local log = amod.log_obj
local catalog = require("shared.collection.catalog_data")

local M = {}

local BASE_W = 1920
local BASE_H = 1080

-- Calibrated UI geometry (1920x1080 base).
local UI = {
    home_sinners = { 1340, 948 },
    all_identities = { 1800, 282 },
    tab_identity = { 665, 90 },
    tab_ego = { 805, 90 },
    owned_checkbox = { 1708, 91 },
    sinner_col_x = { 100, 190 },
    sinner_row_y0 = 284,
    sinner_row_pitch = 94,
    identity = {
        cols = 6,
        left0 = 287,
        col_pitch = 206.5,
        row_top0 = 150,
        row_pitch = 286,
        crop_dx0 = 6,
        crop_dx1 = 198,
        crop_dy0 = 140,
        crop_dy1 = 282,
        scroll_dy = -572,
        max_pages = 4,
    },
    ego = {
        cols = 5,
        center0 = 400,
        col_pitch = 247,
        row_top0 = 152,
        row_pitch = 277,
        crop_half = 95,
        crop_dy0 = 202,
        crop_dy1 = 272,
        scroll_dy = -554,
        max_pages = 3,
    },
}

local screen = { w = BASE_W, h = BASE_H }

local function refresh_dims()
    local w = Auto.width()
    local h = Auto.height()
    if type(w) == "number" and w > 0 then screen.w = w end
    if type(h) == "number" and h > 0 then screen.h = h end
end

local function px(v)
    return math.floor(v * screen.w / BASE_W + 0.5)
end

local function py(v)
    return math.floor(v * screen.h / BASE_H + 0.5)
end

local function sleep(s)
    Auto.sleep(s)
end

local function log_info(msg)
    log.info("[collection] " .. msg)
end

local function log_warn(msg)
    log.warning("[collection] " .. msg)
end

local function log_debug(msg)
    log.debug("[collection] " .. msg)
end

-- ---------------------------------------------------------------- text utils

local STRIP_CJK = {
    "：", "·", "，", "。", "！", "？", "、", "「", "」", "『", "』",
    "【", "】", "（", "）", "《", "》", "—", "…", "～", "・", "“", "”", "‘", "’", "；", "＋",
}

local function utf8_chars(s)
    local t = {}
    for ch in tostring(s or ""):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        t[#t + 1] = ch
    end
    return t
end

local function normalize(s)
    s = tostring(s or ""):lower()
    s = s:gsub("%[.-%]", " "):gsub("%(.-%)", " "):gsub("（.-）", " "):gsub("【.-】", " ")
    s = s:gsub("[%s%p]", "")
    for _, sep in ipairs(STRIP_CJK) do
        s = s:gsub(sep, "")
    end
    s = s:gsub("未拥有", ""):gsub("未获得", ""):gsub("未獲", "")
    return s
end

local function levenshtein(a, b)
    local ca, cb = utf8_chars(a), utf8_chars(b)
    local la, lb = #ca, #cb
    if la == 0 then return lb end
    if lb == 0 then return la end
    local prev, cur = {}, {}
    for j = 1, lb + 1 do prev[j] = j - 1 end
    for i = 1, la do
        cur[1] = i
        local ai = ca[i]
        for j = 1, lb do
            local cost = (ai == cb[j]) and 0 or 1
            local del = prev[j + 1] + 1
            local ins = cur[j] + 1
            local sub = prev[j] + cost
            local m = del
            if ins < m then m = ins end
            if sub < m then m = sub end
            cur[j + 1] = m
        end
        prev, cur = cur, prev
    end
    return prev[lb + 1]
end

local function similarity(a, b)
    if a == b then return 1.0 end
    local ca, cb = utf8_chars(a), utf8_chars(b)
    local m = math.max(#ca, #cb)
    if m == 0 then return 0.0 end
    local d = levenshtein(a, b)
    local sc = 1.0 - d / m
    if #ca >= 2 and #cb >= 2 and (a:find(b, 1, true) or b:find(a, 1, true)) then
        local sub = math.min(#ca, #cb) / m
        if sub > sc then sc = sub end
    end
    return sc
end

local function is_noise_line(s)
    local t = tostring(s or ""):lower()
    if t:match("^%s*$") then return true end
    if t:match("^%s*lv?%.?%s*[0-9oOil]+%s*$") then return true end
    if t:match("^%s*selected%s*$") then return true end
    if t:match("^%s*(zayin|teth|he|waw|aleph)%s*$") then return true end
    if t:match("^%s*[ivx]+%s*$") then return true end
    if t:match("^%s*[0-9oOil]+%s*$") then return true end
    if t:find("未拥有", 1, true) or t:find("未获得", 1, true) or t:find("unobtained", 1, true) then return true end
    if t:find("unowned", 1, true) or t:find("obtained", 1, true) then return true end
    return false
end

local function title_from_lines(lines)
    local kept = {}
    for _, raw in ipairs(lines or {}) do
        local s = tostring(raw or "")
        -- OCR sometimes merges "Lv 60" with the first title line; drop it.
        s = s:gsub("[Ll][VvV]%.?%s*%d+", " ")
        if not is_noise_line(s) then
            kept[#kept + 1] = s
        end
    end
    return normalize(table.concat(kept, " "))
end

-- ---------------------------------------------------------------- catalog

local ids_by_sinner = {}
local egos_by_sinner = {}
local identity_by_id = {}
local ego_by_id = {}

local function build_catalog()
    for _, it in ipairs(catalog.identities or {}) do
        local entry = {
            id = it.id,
            sinner = it.sinner,
            rarity = it.rarity,
            title_zh = it.title_zh,
            name_en = it.name_en,
            keys = { normalize(it.title_zh), normalize(it.name_en) },
            kind = "identity",
        }
        identity_by_id[it.id] = entry
        local list = ids_by_sinner[it.sinner]
        if not list then list = {}; ids_by_sinner[it.sinner] = list end
        list[#list + 1] = entry
    end
    for _, it in ipairs(catalog.egos or {}) do
        local entry = {
            id = it.id,
            sinner = it.sinner,
            rank = it.rank,
            name_zh = it.name_zh,
            name_en = it.name_en,
            keys = { normalize(it.name_zh), normalize(it.name_en) },
            kind = "ego",
        }
        ego_by_id[it.id] = entry
        local list = egos_by_sinner[it.sinner]
        if not list then list = {}; egos_by_sinner[it.sinner] = list end
        list[#list + 1] = entry
    end
end

-- OCR sometimes merges the "Lv 20" label into the title line, or inserts
-- punctuation between "Lv" and the digits (which normalize() removes), e.g.
-- "lv:20lcb罪人" -> "lv20lcb罪人", or misreads digits as letters ("lvoglcb罪人").
local function query_variants(title)
    local out = { title }
    local seen = { [title] = true }
    local function add(v)
        if v and v ~= "" and not seen[v] then
            seen[v] = true
            out[#out + 1] = v
        end
    end
    add((title:gsub("^lv%d+", "")))
    add((title:gsub("^lv%w%w", "")))
    add((title:gsub("^lv%w%w%w", "")))
    return out
end

local function best_match(cands, title_norm)
    if not cands or #cands == 0 or title_norm == nil or title_norm == "" then return nil, 0 end
    local queries = query_variants(title_norm)
    local best_item, best_score, second_score = nil, 0, 0
    for _, c in ipairs(cands) do
        local score = 0
        for _, key in ipairs(c.keys) do
            if key and key ~= "" then
                for _, q in ipairs(queries) do
                    local sc = similarity(q, key)
                    if sc > score then score = sc end
                end
            end
        end
        if score > best_score then
            if best_item then
                if best_score > second_score then second_score = best_score end
            end
            best_item, best_score = c, score
        elseif score > second_score then
            second_score = score
        end
    end
    if not best_item then return nil, 0 end
    if best_score < 0.62 then return nil, best_score end
    if best_score < 0.86 and (best_score - second_score) < 0.08 then
        return nil, best_score
    end
    return best_item, best_score
end

-- ---------------------------------------------------------------- UI actions

local function click_at(x, y, wait_s)
    Auto.take_screenshot()
    Auto.sleep(0.15)
    Auto.mouse_move({ px(x), py(y) })
    Auto.sleep(0.12)
    Auto.mouse_action_with_pos({ px(x), py(y) }, { offset = false })
    sleep(wait_s or 0.8)
end

local function sinner_slot_pos(sinner_id)
    local idx = math.max(0, math.min(11, (tonumber(sinner_id) or 1) - 1))
    local row = math.floor(idx / 2)
    local col = idx % 2
    return UI.sinner_col_x[col + 1], UI.sinner_row_y0 + row * UI.sinner_row_pitch
end

local function click_sinner(sinner_id)
    local x, y = sinner_slot_pos(sinner_id)
    click_at(x, y, 0.65)
end

local function ocr_lines_raw(crop)
    local res = Auto.ocr_canvas({ crop = crop })
    if type(res) == "table" then
        if type(res.txts) == "table" and #res.txts > 0 then return res.txts end
        if type(res.lines) == "table" then
            local out = {}
            for _, ln in ipairs(res.lines) do
                if type(ln) == "table" and ln.text ~= nil then out[#out + 1] = tostring(ln.text) end
            end
            return out
        end
    end
    return {}
end

local function ocr_lines_scaled(crop)
    local items = Auto.get_text_from_screenshot(crop, { scale = 1.5 })
    if type(items) == "table" then return items end
    return {}
end

local function cell_crop(kind, r, c)
    local g = UI[kind]
    if kind == "identity" then
        local left = g.left0 + c * g.col_pitch
        local top = g.row_top0 + r * g.row_pitch
        return {
            px(left + g.crop_dx0), py(top + g.crop_dy0),
            px(left + g.crop_dx1), py(top + g.crop_dy1),
        }
    end
    local cx = g.center0 + c * g.col_pitch
    local top = g.row_top0 + r * g.row_pitch
    return {
        px(cx - g.crop_half), py(top + g.crop_dy0),
        px(cx + g.crop_half), py(top + g.crop_dy1),
    }
end

local function scan_cell(kind, r, c, cands)
    local crop = cell_crop(kind, r, c)
    local lines = ocr_lines_raw(crop)
    local title = title_from_lines(lines)
    local item, score = best_match(cands, title)
    if item then return item, score, title end
    local lines2 = ocr_lines_scaled(crop)
    local title2 = title_from_lines(lines2)
    if title2 ~= "" then
        local item2, score2 = best_match(cands, title2)
        if item2 then return item2, score2, title2 end
        if title == "" then return nil, 0, title2 end
        -- keep the more informative text for the failure log
        if #title2 > #title then title = title2 end
    end
    return nil, score or 0, title
end

local function drag_list(kind)
    local dy = UI[kind].scroll_dy
    Auto.mouse_swipe_for_scroll(
        { px(900), py(830) },
        { dx = 0, dy = py(830 + dy) - py(830), duration = 0.3 }
    )
    sleep(0.8)
end

local function scan_sinner_kind(kind, sinner_id)
    local cands = kind == "identity" and ids_by_sinner[sinner_id] or egos_by_sinner[sinner_id]
    local found = {}
    local order = {}
    local failures = {}
    local g = UI[kind]
    local pages = 0
    for page = 1, g.max_pages do
        pages = page
        Auto.take_screenshot()
        local new_on_page = 0
        local ended = false
        local r = 0
        while r < 3 and not ended do
            local c = 0
            while c < g.cols do
                local item, score, title = scan_cell(kind, r, c, cands)
                if item then
                    if not found[item.id] then
                        found[item.id] = item
                        order[#order + 1] = item.id
                        new_on_page = new_on_page + 1
                        log_debug(string.format("%s s%d r%d c%d -> %s (%.2f)", kind, sinner_id, r, c, item.id, score))
                    end
                elseif title == "" then
                    ended = true
                    break
                else
                    failures[#failures + 1] = string.format("s%d r%d c%d [%s]", sinner_id, r, c, title)
                end
                c = c + 1
            end
            if not ended then r = r + 1 end
        end
        if ended then break end
        if page > 1 and new_on_page == 0 then break end
        if page < g.max_pages then
            drag_list(kind)
        end
    end
    return order, found, failures, pages
end

local function ensure_owned_mode()
    -- "已拥有" / "ALL" behave like radio toggles: clicking 已拥有 always leaves it checked.
    click_at(UI.owned_checkbox[1], UI.owned_checkbox[2], 0.5)
end

local function switch_tab(kind)
    local p = kind == "identity" and UI.tab_identity or UI.tab_ego
    click_at(p[1], p[2], 0.7)
end

local function scan_kind(kind)
    local all_order = {}
    local seen = {}
    local all_failures = {}
    local pages_total = 0
    switch_tab(kind)
    ensure_owned_mode()
    for sinner_id = 1, 12 do
        click_sinner(sinner_id)
        local order, found, failures, pages = scan_sinner_kind(kind, sinner_id)
        pages_total = pages_total + pages
        for _, id in ipairs(order) do
            if not seen[id] then
                seen[id] = true
                all_order[#all_order + 1] = id
            end
        end
        for _, f in ipairs(failures) do
            all_failures[#all_failures + 1] = f
        end
        local label = kind == "ego" and "E.G.O" or "人格"
        local sinner = catalog.sinners and catalog.sinners[sinner_id]
        local sname = sinner and (sinner.name_zh or sinner.name_en) or tostring(sinner_id)
        local ids_text = #order > 0 and table.concat(order, ",") or "-"
        log_info(string.format("%s %s(%d): %d 个%s [%s]", label, sname, sinner_id, #order,
            #failures > 0 and ("，未识别 " .. tostring(#failures)) or "", ids_text))
        if #failures > 0 then
            log_warn(string.format("%s %s 未识别单元格: %s", label, sname, table.concat(failures, "; ")))
        end
        sleep(0.1)
    end
    return all_order, all_failures, pages_total
end

-- ---------------------------------------------------------------- public API

function M.scan(scope)
    build_catalog()
    refresh_dims()
    local do_identity = scope ~= "egos" and scope ~= "ego"
    local do_ego = scope ~= "identities" and scope ~= "identity"
    if scope == "identity" or scope == "identities" then do_identity = true; do_ego = false end
    if scope == "egos" or scope == "ego" then do_identity = false; do_ego = true end

    local bim = require("shared.system.back_init_menu")
    local ok_home = bim.back_init_menu(false)
    if ok_home == false then
        log_warn("无法回到游戏主界面，跳过识别")
        return false
    end
    sleep(0.5)
    refresh_dims()

    -- 主界面 -> 罪人 -> 全人格
    click_at(UI.home_sinners[1], UI.home_sinners[2], 1.5)
    click_at(UI.all_identities[1], UI.all_identities[2], 1.3)

    local identity_order, ego_order = {}, {}
    local failures = 0
    if do_identity then
        local ids, fails = scan_kind("identity")
        identity_order = ids
        failures = failures + #fails
    end
    if do_ego then
        local egos, fails = scan_kind("ego")
        ego_order = egos
        failures = failures + #fails
    end

    log_info(string.format("识别完成：人格 %d 个，E.G.O %d 个，未识别 %d 格", #identity_order, #ego_order, failures))
    log_info("COLLECTION_SCAN_RESULT|identities=" .. table.concat(identity_order, ",") ..
        "|egos=" .. table.concat(ego_order, ",") .. "|failures=" .. tostring(failures))

    local res = Auto.collection_save(identity_order, ego_order, false)
    if type(res) == "table" and res.ok == true and res.identities ~= nil then
        log_info(string.format("已保存收藏：人格 %d（新增 %d），E.G.O %d（新增 %d）",
            tonumber(res.identities) or #identity_order,
            tonumber(res.added_identities) or 0,
            tonumber(res.egos) or #ego_order,
            tonumber(res.added_egos) or 0))
    else
        log_warn("保存收藏失败: " .. tostring(type(res) == "table" and (res.error or res.reason) or res))
    end

    local ok_back = bim.back_init_menu(false)
    if ok_back == false then
        log_warn("识别完成，但未能返回主界面")
        return false
    end
    return failures == 0
end

function M.run(scope)
    return M.scan(scope or "both")
end

-- Exposed for offline unit tests.
M._normalize = normalize
M._similarity = similarity
M._title_from_lines = title_from_lines
M._best_match = best_match
M._build_catalog = build_catalog
M._catalog = catalog

return M
