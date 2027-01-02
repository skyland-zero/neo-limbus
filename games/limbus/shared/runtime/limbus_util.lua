-- limbus_util.lua: shared pure-Lua helpers for Limbus task modules.
-- Compatible with Lua 5.1 / LuaJIT (no goto, no table.unpack mutation, no bit ops).

local U = {}

-- UTF-8 character and text-matching helpers (Lua patterns are byte/ASCII based).
local function utf8_decode(s, i)
    local b = string.byte(s, i)
    if not b then return nil, i end
    if b < 0x80 then return b, i + 1 end
    if b >= 0xF0 and i + 3 <= #s then
        local b2, b3, b4 = string.byte(s, i + 1, i + 3)
        if b2 and b3 and b4 then
            return (b - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + (b4 - 0x80), i + 4
        end
    elseif b >= 0xE0 and i + 2 <= #s then
        local b2, b3 = string.byte(s, i + 1, i + 2)
        if b2 and b3 then
            return (b - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80), i + 3
        end
    elseif b >= 0xC0 and i + 1 <= #s then
        local b2 = string.byte(s, i + 1)
        if b2 then
            return (b - 0xC0) * 64 + (b2 - 0x80), i + 2
        end
    end
    return b, i + 1
end

local function utf8_prev_start(s, i)
    local p = i - 1
    while p > 1 do
        local b = string.byte(s, p)
        if b < 0x80 or b >= 0xC0 then break end
        p = p - 1
    end
    if p < 1 then return nil end
    return p
end

local function is_unicode_space_cp(cp)
    if cp == nil then return false end
    return cp == 0x20 or (cp >= 0x09 and cp <= 0x0D) or (cp >= 0x1C and cp <= 0x1F)
        or cp == 0x85 or cp == 0xA0 or cp == 0x1680
        or (cp >= 0x2000 and cp <= 0x200A) or cp == 0x2028 or cp == 0x2029
        or cp == 0x202F or cp == 0x205F or cp == 0x3000
end

local function is_unicode_word_cp(cp)
    if cp == nil then return false end
    if cp < 0x80 then
        return (cp >= 48 and cp <= 57) or (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122) or cp == 95
    end
    if is_unicode_space_cp(cp) then return false end
    if (cp >= 0x2000 and cp <= 0x206F) or (cp >= 0x2E00 and cp <= 0x2E7F)
        or (cp >= 0x3000 and cp <= 0x303F) or (cp >= 0xFE10 and cp <= 0xFE1F)
        or (cp >= 0xFE30 and cp <= 0xFE6F) or (cp >= 0xFF00 and cp <= 0xFF0F)
        or (cp >= 0xFF1A and cp <= 0xFF20) or (cp >= 0xFF3B and cp <= 0xFF40)
        or (cp >= 0xFF5B and cp <= 0xFF65) or (cp >= 0xFFF0 and cp <= 0xFFFF)
        or (cp >= 0x1F000 and cp <= 0x1FAFF) then
        return false
    end
    return true
end

-- Unicode Nd (decimal digit) ranges: { first_codepoint, number_of_sets }.
local DIGIT_RANGES = {
    { 0x0030, 1 }, { 0x0660, 1 }, { 0x06F0, 1 }, { 0x07C0, 1 }, { 0x0966, 1 },
    { 0x09E6, 1 }, { 0x0A66, 1 }, { 0x0AE6, 1 }, { 0x0B66, 1 }, { 0x0BE6, 1 },
    { 0x0C66, 1 }, { 0x0CE6, 1 }, { 0x0D66, 1 }, { 0x0DE6, 1 }, { 0x0E50, 1 },
    { 0x0ED0, 1 }, { 0x0F20, 1 }, { 0x1040, 1 }, { 0x1090, 1 }, { 0x17E0, 1 },
    { 0x1810, 1 }, { 0x1946, 1 }, { 0x19D0, 1 }, { 0x1A80, 1 }, { 0x1A90, 1 },
    { 0x1B50, 1 }, { 0x1BB0, 1 }, { 0x1C40, 1 }, { 0x1C50, 1 }, { 0xA620, 1 },
    { 0xA8D0, 1 }, { 0xA900, 1 }, { 0xA9D0, 1 }, { 0xA9F0, 1 }, { 0xAA50, 1 },
    { 0xABF0, 1 }, { 0xFF10, 1 }, { 0x104A0, 1 }, { 0x10D30, 1 }, { 0x11066, 1 },
    { 0x110F0, 1 }, { 0x11136, 1 }, { 0x111D0, 1 }, { 0x112F0, 1 }, { 0x11450, 1 },
    { 0x114D0, 1 }, { 0x11650, 1 }, { 0x116C0, 1 }, { 0x11730, 1 }, { 0x118E0, 1 },
    { 0x11950, 1 }, { 0x11C50, 1 }, { 0x11D50, 1 }, { 0x11DA0, 1 }, { 0x16A60, 1 },
    { 0x16AC0, 1 }, { 0x16B50, 1 }, { 0x1D7CE, 5 }, { 0x1E140, 1 }, { 0x1E2F0, 1 },
    { 0x1E4F0, 1 }, { 0x1E950, 1 }, { 0x1FBF0, 1 },
}

local function digit_value_cp(cp)
    if cp == nil then return nil end
    for i = 1, #DIGIT_RANGES do
        local r = DIGIT_RANGES[i]
        local span = 10 * r[2]
        if cp >= r[1] and cp < r[1] + span then
            return (cp - r[1]) % 10
        end
    end
    return nil
end

local function is_unicode_digit_cp(cp)
    return digit_value_cp(cp) ~= nil
end

function U.utf8_decode(s, i) return utf8_decode(s, i) end
function U.utf8_chars(s)
    local out = {}
    s = tostring(s or "")
    local i = 1
    while i <= #s do
        local cp, ni = utf8_decode(s, i)
        if cp == nil then break end
        out[#out + 1] = cp
        i = ni
    end
    return out
end

local function ascii_lower_cp(cp)
    if cp >= 65 and cp <= 90 then return cp + 32 end
    return cp
end

function U.levenshtein(a, b, case_insensitive)
    local ca = type(a) == "table" and a or U.utf8_chars(a)
    local cb = type(b) == "table" and b or U.utf8_chars(b)
    local la, lb = #ca, #cb
    if la == 0 then return lb end
    if lb == 0 then return la end
    local prev = {}
    local curr = {}
    for j = 1, lb + 1 do prev[j] = j - 1 end
    for i = 1, la do
        local ai = case_insensitive and ascii_lower_cp(ca[i]) or ca[i]
        curr[1] = i
        for j = 1, lb do
            local bj = case_insensitive and ascii_lower_cp(cb[j]) or cb[j]
            local cost = (ai == bj) and 0 or 1
            local del = prev[j + 1] + 1
            local ins = curr[j] + 1
            local sub = prev[j] + cost
            local m = del < ins and del or ins
            curr[j + 1] = sub < m and sub or m
        end
        prev, curr = curr, prev
    end
    return prev[lb + 1]
end

local function normalize_fuzzy_text(s)
    s = U.remove_unicode_spaces(tostring(s or ""))
    -- Strip common OCR punctuation noise without touching CJK/alnum.
    s = string.gsub(s, "[%.,:;!%?%(%)%[%]%{%}\"'`~@#%$%%%^&%*_+=|/<>\\，。：；！？（）【】《》“”‘’·—-]", "")
    return string.lower(s)
end

-- Snap noisy OCR text to the closest canonical name in `dict`.
-- Conservative default distance: 1 for <=4 codepoints, 2 for >=5 codepoints (0 disables).
function U.fuzzy_best_match(raw, dict, max_dist)
    if type(raw) ~= "string" or type(dict) ~= "table" or #dict == 0 then return nil, nil end
    local norm_raw = normalize_fuzzy_text(raw)
    if norm_raw == "" then return nil, nil end
    local raw_cps = U.utf8_chars(norm_raw)
    local rlen = #raw_cps
    if rlen < 2 then return nil, nil end
    local best_name = nil
    local best_dist = nil
    for i = 1, #dict do
        local cand = dict[i]
        if type(cand) == "string" and cand ~= "" then
            local norm_cand = normalize_fuzzy_text(cand)
            if norm_cand ~= "" then
                local cand_cps = U.utf8_chars(norm_cand)
                local clen = #cand_cps
                local allowed = max_dist
                if allowed == nil then
                    if math.max(rlen, clen) <= 2 then
                        allowed = 0
                    elseif math.max(rlen, clen) <= 4 then
                        allowed = 1
                    else
                        allowed = 2
                    end
                end
                if math.abs(rlen - clen) <= allowed then
                    local d = U.levenshtein(raw_cps, cand_cps, true)
                    if d <= allowed and (best_dist == nil or d < best_dist) then
                        best_name = cand
                        best_dist = d
                        if d == 0 then return best_name, 0 end
                    end
                end
            end
        end
    end
    return best_name, best_dist
end
function U.utf8_trunc(s, max_bytes)
    s = tostring(s or "")
    local n = math.floor(tonumber(max_bytes) or 0)
    if n <= 0 then return "" end
    if #s <= n then return s end
    local cut = n
    -- Walk back past any UTF-8 continuation bytes (0x80..0xBF) or split lead byte.
    while cut > 0 do
        local b = string.byte(s, cut)
        if b < 0x80 then
            return string.sub(s, 1, cut)
        end
        if b >= 0xC0 then
            local len = (b >= 0xF0) and 4 or ((b >= 0xE0) and 3 or 2)
            if cut + len - 1 <= n then
                return string.sub(s, 1, cut + len - 1)
            end
            return string.sub(s, 1, cut - 1)
        end
        cut = cut - 1
    end
    return ""
end
function U.is_unicode_space_cp(cp) return is_unicode_space_cp(cp) end
function U.is_unicode_word_cp(cp) return is_unicode_word_cp(cp) end
function U.is_unicode_digit_cp(cp) return is_unicode_digit_cp(cp) end

function U.to_ascii_digits(s)
    s = tostring(s or "")
    local out = {}
    local i = 1
    while i <= #s do
        local cp, ni = utf8_decode(s, i)
        local dv = digit_value_cp(cp)
        if dv ~= nil then
            out[#out + 1] = string.char(48 + dv)
        else
            out[#out + 1] = string.sub(s, i, ni - 1)
        end
        i = ni
    end
    return table.concat(out)
end

-- Unicode-aware Python regex `\bword\b` search (case-sensitive on already-lowered text).
function U.find_word_ci(lower_text, word, init)
    local pos = init or 1
    if type(lower_text) ~= "string" or type(word) ~= "string" or word == "" then return nil end
    local first_cp = utf8_decode(word, 1)
    local last_start = utf8_prev_start(word, #word + 1)
    local last_cp = last_start and utf8_decode(word, last_start) or nil
    local first_word = is_unicode_word_cp(first_cp)
    local last_word = is_unicode_word_cp(last_cp)
    while true do
        local s, e = string.find(lower_text, word, pos, true)
        if s == nil then return nil end
        local before_cp = nil
        if s > 1 then
            local pb = utf8_prev_start(lower_text, s)
            before_cp = pb and utf8_decode(lower_text, pb) or nil
        end
        local after_cp = nil
        if e < #lower_text then after_cp = utf8_decode(lower_text, e + 1) end
        local before_word = before_cp ~= nil and is_unicode_word_cp(before_cp)
        local after_word = after_cp ~= nil and is_unicode_word_cp(after_cp)
        if before_word ~= first_word and after_word ~= last_word then
            return s, e
        end
        pos = s + 1
    end
end

function U.has_word_ci(lower_text, word)
    return U.find_word_ci(lower_text, word, 1) ~= nil
end

-- Python regex leading `\bword` (only the left boundary is asserted; used before
-- `\s*...` / `\s+...` tails where the word may be followed by another word char).
local function find_word_left_ci(lower_text, word, init)
    local pos = init or 1
    if type(lower_text) ~= "string" or type(word) ~= "string" or word == "" then return nil end
    local first_cp = utf8_decode(word, 1)
    local first_word = is_unicode_word_cp(first_cp)
    while true do
        local s, e = string.find(lower_text, word, pos, true)
        if s == nil then return nil end
        local before_cp = nil
        if s > 1 then
            local pb = utf8_prev_start(lower_text, s)
            before_cp = pb and utf8_decode(lower_text, pb) or nil
        end
        local before_word = before_cp ~= nil and is_unicode_word_cp(before_cp)
        if before_word ~= first_word then return s, e end
        pos = s + 1
    end
end

-- Python regex `\bw1\s+w2\b` with minimum whitespace count (0 allows zero spaces).
function U.find_word_ws_word_ci(lower_text, w1, w2, min_spaces)
    min_spaces = min_spaces or 0
    local init = 1
    while true do
        local s, e = find_word_left_ci(lower_text, w1, init)
        if s == nil then return false end
        local p = e + 1
        local spaces = 0
        while true do
            local cp, ni = utf8_decode(lower_text, p)
            if cp ~= nil and is_unicode_space_cp(cp) then
                spaces = spaces + 1
                p = ni
            else
                break
            end
        end
        if spaces >= min_spaces and string.sub(lower_text, p, p + #w2 - 1) == w2 then
            local e2 = p + #w2 - 1
            local after_cp = nil
            if e2 < #lower_text then after_cp = utf8_decode(lower_text, e2 + 1) end
            local last_start = utf8_prev_start(w2, #w2 + 1)
            local last_cp = last_start and utf8_decode(w2, last_start) or nil
            local last_word = is_unicode_word_cp(last_cp)
            local after_word = after_cp ~= nil and is_unicode_word_cp(after_cp)
            if after_word ~= last_word then return true end
        end
        init = s + 1
    end
end

-- Literal prefix + Python `\s*` + literal suffix search.
function U.find_phrase_optional_space(text, prefix, suffix)
    if type(text) ~= "string" then return false end
    local init = 1
    while true do
        local s, e = string.find(text, prefix, init, true)
        if s == nil then return false end
        local p = e + 1
        while true do
            local cp, ni = utf8_decode(text, p)
            if cp ~= nil and is_unicode_space_cp(cp) then p = ni else break end
        end
        if string.sub(text, p, p + #suffix - 1) == suffix then return true end
        init = s + 1
    end
end

-- Python regex `\bword\s*(\d+)\b`; returns ASCII-normalized digit string.
function U.find_word_space_digits(text, word)
    if type(text) ~= "string" then return nil end
    local lower = string.lower(text)
    local init = 1
    while true do
        local s, e = find_word_left_ci(lower, word, init)
        if s == nil then return nil end
        local p = e + 1
        while true do
            local cp, ni = utf8_decode(text, p)
            if cp ~= nil and is_unicode_space_cp(cp) then p = ni else break end
        end
        local digits = {}
        while true do
            local cp, ni = utf8_decode(text, p)
            local dv = digit_value_cp(cp)
            if dv == nil then break end
            digits[#digits + 1] = string.char(48 + dv)
            p = ni
        end
        if #digits > 0 then
            local after_cp = nil
            if p <= #text then after_cp = utf8_decode(text, p) end
            if after_cp == nil or not is_unicode_word_cp(after_cp) then
                return table.concat(digits)
            end
        end
        init = s + 1
    end
end

-- Python regex `[+＋]\s*(\d+)`; returns ASCII-normalized digit string.
function U.find_plus_digits(text)
    if type(text) ~= "string" then return nil end
    local i = 1
    while i <= #text do
        local cp, ni = utf8_decode(text, i)
        if cp == 43 or cp == 0xFF0B then
            local p = ni
            while true do
                local c2, n2 = utf8_decode(text, p)
                if c2 ~= nil and is_unicode_space_cp(c2) then p = n2 else break end
            end
            local digits = {}
            while true do
                local c3, n3 = utf8_decode(text, p)
                local dv = digit_value_cp(c3)
                if dv == nil then break end
                digits[#digits + 1] = string.char(48 + dv)
                p = n3
            end
            if #digits > 0 then return table.concat(digits) end
        end
        i = ni
    end
    return nil
end

function U.find_digit_runs(text)
    local out = {}
    local s = tostring(text or "")
    local i = 1
    while i <= #s do
        local cp, ni = utf8_decode(s, i)
        local dv = digit_value_cp(cp)
        if dv ~= nil then
            local buf = { string.char(48 + dv) }
            i = ni
            while i <= #s do
                local c2, n2 = utf8_decode(s, i)
                local d2 = digit_value_cp(c2)
                if d2 == nil then break end
                buf[#buf + 1] = string.char(48 + d2)
                i = n2
            end
            out[#out + 1] = table.concat(buf)
        else
            i = ni
        end
    end
    return out
end

-- Skip Python Unicode whitespace starting at 1-based byte index `pos`; returns next index.
function U.skip_unicode_spaces(text, pos)
    local p = pos or 1
    while p <= #text do
        local cp, ni = utf8_decode(text, p)
        if cp ~= nil and is_unicode_space_cp(cp) then p = ni else break end
    end
    return p
end

-- Python `"".join(s.split())`: drop all Unicode whitespace characters.
function U.remove_unicode_spaces(s)
    s = tostring(s or "")
    local out = {}
    local i = 1
    while i <= #s do
        local cp, ni = utf8_decode(s, i)
        if cp == nil or not is_unicode_space_cp(cp) then
            out[#out + 1] = string.sub(s, i, ni - 1)
        end
        i = ni
    end
    return table.concat(out)
end

function U.is_enabled(v)
    return v ~= nil and v ~= false and v ~= 0 and v ~= ""
end

function U.deep_eq(a, b)
    if a == b then return true end
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    for k, v in pairs(a) do
        if not U.deep_eq(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

function U.copy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    return out
end

function U.deep_copy(v, seen)
    if type(v) ~= "table" then return v end
    seen = seen or {}
    if seen[v] ~= nil then return seen[v] end
    local out = {}
    seen[v] = out
    for k, val in pairs(v) do
        out[U.deep_copy(k, seen)] = U.deep_copy(val, seen)
    end
    return out
end

local function key_lt(a, b)
    if type(a) == "table" and type(b) == "table" then
        local n = math.max(#a, #b)
        for i = 1, n do
            local x, y = a[i], b[i]
            if x == nil then return y ~= nil end
            if y == nil then return false end
            if not U.deep_eq(x, y) then return key_lt(x, y) end
        end
        return false
    end
    if type(a) == type(b) then return a < b end
    return tostring(a) < tostring(b)
end

-- Stable sorted copy of an array. key_fn maps an element to a comparable key.
function U.sorted(list, key_fn, reverse)
    local src = list or {}
    local items = {}
    for i = 1, #src do
        items[i] = { v = src[i], k = key_fn and key_fn(src[i]) or src[i], idx = i }
    end
    table.sort(items, function(a, b)
        if not U.deep_eq(a.k, b.k) then
            if reverse then return key_lt(b.k, a.k) end
            return key_lt(a.k, b.k)
        end
        return a.idx < b.idx
    end)
    local out = {}
    for i = 1, #items do out[i] = items[i].v end
    return out
end

function U.sort_inplace(list, key_fn, reverse)
    local out = U.sorted(list, key_fn, reverse)
    for i = 1, #list do list[i] = nil end
    for i = 1, #out do list[i] = out[i] end
    return list
end

function U.min_list(list, key_fn)
    local best, best_k
    for i = 1, #list do
        local v = list[i]
        local k = key_fn and key_fn(v) or v
        if best == nil or key_lt(k, best_k) then best, best_k = v, k end
    end
    return best
end

function U.max_list(list, key_fn)
    local best, best_k
    for i = 1, #list do
        local v = list[i]
        local k = key_fn and key_fn(v) or v
        if best == nil or key_lt(best_k, k) then best, best_k = v, k end
    end
    return best
end

-- Round half to even (same as upstream round()).
function U.round(x, n)
    x = tonumber(x) or 0
    local f = 10 ^ (n or 0)
    local scaled = x * f
    local fl = math.floor(scaled)
    local frac = scaled - fl
    local r
    if frac < 0.5 then
        r = fl
    elseif frac > 0.5 then
        r = fl + 1
    else
        r = (fl % 2 == 0) and fl or (fl + 1)
    end
    return r / f
end

function U.to_int(v)
    if type(v) == "string" then
        local s = v:gsub("^%s+", ""):gsub("%s+$", "")
        local n = tonumber(s)
        if n == nil then error("to_int: invalid integer '" .. v .. "'", 0) end
        v = n
    elseif v == nil then
        error("to_int: argument is nil", 0)
    elseif type(v) == "boolean" then
        v = v and 1 or 0
    end
    v = tonumber(v) or 0
    if v ~= v then return 0 end
    if v >= 0 then return math.floor(v) end
    return math.ceil(v)
end

function U.num(v)
    if type(v) == "number" then return v end
    if v == true then return 1 end
    if v == false or v == nil then return 0 end
    if type(v) == "string" then
        local n = tonumber(v)
        if n then return n end
        local s = string.match(v, "^%-?%d+%.?%d*") or string.match(v, "%-?%d+")
        if s then return tonumber(s) or 0 end
    end
    return 0
end

function U.split(s, sep, maxsplit)
    s = tostring(s or "")
    local out = {}
    if sep == nil then
        for word in s:gmatch("%S+") do out[#out + 1] = word end
        return out
    end
    sep = tostring(sep)
    if sep == "" then
        for i = 1, #s do out[i] = string.sub(s, i, i) end
        return out
    end
    local pos, count = 1, 0
    while true do
        local st, en = string.find(s, sep, pos, true)
        if not st or (maxsplit ~= nil and count >= maxsplit) then break end
        out[#out + 1] = string.sub(s, pos, st - 1)
        pos = en + 1
        count = count + 1
    end
    out[#out + 1] = string.sub(s, pos)
    return out
end

function U.strip(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function U.format_hms(elapsed_s)
    local total = math.max(0, math.floor(tonumber(elapsed_s) or 0))
    local hours = math.floor(total / 3600)
    local rem = total - hours * 3600
    local minutes = math.floor(rem / 60)
    local seconds = rem - minutes * 60
    return string.format("%02d:%02d:%02d", hours, minutes, seconds)
end

function U.is_cancel(err)
    if err == nil then return false end
    if type(err) == "table" and err.__neo_passthrough then return false end
    local s = type(err) == "string" and err or ((type(err) == "table" and err.message) or tostring(err))
    return string.find(s, "__neo_cancelled__", 1, true) ~= nil or string.find(s, "flow lua: cancelled", 1, true) ~= nil
end

-- Poll a lightweight predicate after taking a fresh screenshot, exiting as soon as it succeeds.
-- Bounded by both wall deadline and max_iters so frozen mock clocks cannot spin forever.
function U.poll_until(auto, cond_fn, timeout_s, interval_s)
    local step_s = math.max(0.05, tonumber(interval_s) or 0.15)
    local max_s = math.max(step_s, tonumber(timeout_s) or 0.8)
    local max_iters = math.max(1, math.ceil(max_s / step_s) + 1)
    local deadline = auto.now_s() + max_s
    for _ = 1, max_iters do
        local remain = deadline - auto.now_s()
        if remain <= 0 then break end
        auto.sleep(math.min(step_s, remain))
        if auto.take_screenshot() ~= nil then
            local ok, res = pcall(cond_fn)
            if not ok then
                if U.is_cancel(res) then error(res, 0) end
            elseif res then
                return res
            end
        end
    end
    return nil
end

-- Module registry for genuine cyclic dependencies (e.g. retry <-> back_init_menu).
local registry = {}
function U.register(name, mod)
    registry[name] = mod
    return mod
end
function U.mod(name)
    local m = registry[name]
    if m ~= nil then return m end
    local ok, res = pcall(require, name)
    if ok and res ~= nil then
        registry[name] = res
        return res
    end
    error("lua module not registered: " .. tostring(name), 0)
end

return U
