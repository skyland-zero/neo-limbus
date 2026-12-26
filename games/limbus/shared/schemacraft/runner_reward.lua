-- schemacraft/runner_reward.lua: weekly limit parsing and reward choice logic for SchemacraftRunner.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local util = require("shared.runtime.limbus_util")
local F = require("shared.schemacraft.frame")
local Runner = require("shared.schemacraft.runner_core").Runner

local function monotonic()
    return Auto.now_s()
end

local function sort_positions(list)
    local items = {}
    for i = 1, #list do
        local p = list[i]
        items[i] = { v = { p[1], p[2] }, x = p[1], y = p[2], idx = i }
    end
    table.sort(items, function(a, b)
        if a.x ~= b.x then return a.x < b.x end
        if a.y ~= b.y then return a.y < b.y end
        return a.idx < b.idx
    end)
    local out = {}
    for i = 1, #items do out[i] = items[i].v end
    return out
end

local function replace_plain(s, from, to)
    local out = {}
    local pos = 1
    while true do
        local a, b = string.find(s, from, pos, true)
        if a == nil then
            out[#out + 1] = string.sub(s, pos)
            break
        end
        out[#out + 1] = string.sub(s, pos, a - 1)
        out[#out + 1] = to
        pos = b + 1
    end
    return table.concat(out)
end

local function matches_ego_pattern(lower)
    -- e \.? g \.? [o0]
    local i = 1
    while true do
        local s = string.find(lower, "e", i, true)
        if s == nil then return false end
        local p = s + 1
        if string.sub(lower, p, p) == "." then p = p + 1 end
        if string.sub(lower, p, p) == "g" then
            p = p + 1
            if string.sub(lower, p, p) == "." then p = p + 1 end
            local c = string.sub(lower, p, p)
            if c == "o" or c == "0" then return true end
        end
        i = s + 1
    end
end

local function parse_digit_prefix(s, i)
    local p = i
    local ok = false
    while p <= #s do
        local cp, ni = util.utf8_decode(s, p)
        if cp ~= nil and util.is_unicode_digit_cp(cp) then
            ok = true
            p = ni
        else
            break
        end
    end
    if not ok then return nil, p - i end
    return util.to_ascii_digits(string.sub(s, i, p - 1)), p - i
end

local function match_reward_counter(text, i)
    local sub = string.sub(text, i)
    local category = nil
    local plen = 0
    if string.sub(sub, 1, 2) == "ID" then
        category = "ID"
        plen = 2
    elseif string.sub(sub, 1, #"人格") == "人格" then
        category = "人格"
        plen = #"人格"
    elseif string.sub(sub, 1, 2) == "EG" then
        local c3 = string.sub(sub, 3, 3)
        if c3 == "O" or c3 == "0" then
            category = string.sub(sub, 1, 3)
            plen = 3
        end
    end
    if category == nil then return nil end
    local rest = string.sub(text, i + plen)
    local d1, len1 = parse_digit_prefix(rest, 1)
    if d1 == nil then return nil end
    local after1 = string.sub(rest, len1 + 1)
    local sep_len = 0
    if string.sub(after1, 1, 1) == "/" then
        sep_len = 1
    elseif string.sub(after1, 1, 1) == "／" then
        sep_len = #"／"
    else
        return nil
    end
    local rest2 = string.sub(after1, sep_len + 1)
    local d2, len2 = parse_digit_prefix(rest2, 1)
    if d2 == nil then return nil end
    local key = (category == "ID" or category == "人格") and "ID" or "EGO"
    local total_len = plen + len1 + sep_len + len2
    return key, d1, d2, total_len
end

local function has_literal(text, needle)
    return string.find(text, needle, 1, true) ~= nil
end

function Runner:parse_weekly_limit(text)
    local compact = replace_plain(text, " ", "")
    compact = replace_plain(compact, ",", "")
    compact = replace_plain(compact, "，", "")
    local slashes = { "／", "∕", "⁄", "|", "｜" }
    for i = 1, #slashes do
        compact = replace_plain(compact, slashes[i], "/")
    end
    local pairs_found = {}
    local i = 1
    while i <= #compact do
        local cp, ni = util.utf8_decode(compact, i)
        if cp ~= nil and util.is_unicode_digit_cp(cp) then
            local d1, len1 = parse_digit_prefix(compact, i)
            local p = i + len1
            if string.sub(compact, p, p) == "/" then
                local c3 = util.utf8_decode(compact, p + 1)
                if c3 ~= nil and util.is_unicode_digit_cp(c3) then
                    local d2, len2 = parse_digit_prefix(compact, p + 1)
                    pairs_found[#pairs_found + 1] = { d1, d2 }
                    i = p + 1 + len2
                else
                    i = p + 1
                end
            else
                i = p
            end
        else
            i = ni
        end
    end
    if #pairs_found ~= 1 then
        return nil
    end
    local current = tonumber(pairs_found[1][1])
    local total = tonumber(pairs_found[1][2])
    if total <= 0 or current > total then
        return nil
    end
    return current, total
end

function Runner:weekly_limit_status(frame, boxes)
    local pairs_list = {}
    for i = 1, #boxes do
        local text = frame:read_text(boxes[i])
        local current, total = self:parse_weekly_limit(text)
        if current == nil then
            return nil
        end
        pairs_list[i] = { current, total }
    end
    if #pairs_list == 0 then return nil end
    for i = 2, #pairs_list do
        if pairs_list[i][1] ~= pairs_list[1][1] or pairs_list[i][2] ~= pairs_list[1][2] then
            return nil
        end
    end
    local current, total = pairs_list[1][1], pairs_list[1][2]
    if current >= total then return "reached" end
    return "below"
end

function Runner:reset_reward_choices()
    for k in pairs(self.reward_picks) do self.reward_picks[k] = nil end
    for k in pairs(self.missed_reward_picks) do self.missed_reward_picks[k] = nil end
    self.pending_reward = nil
    self.pending_sliver_tab = nil
    self.reward_team_full = false
    self.keep_existing_team = false
    self.team_sliver_tab = nil
    self.keep_existing_ego = false
    self.ego_sliver_tab = nil
end

function Runner:skip_pending_reward()
    local pr = self.pending_reward
    if pr ~= nil then
        local key = tostring(pr.label) .. "\0" .. tostring(pr.position[1])
        self.missed_reward_picks[key] = { label = pr.label, x = pr.position[1] }
        self.pending_reward = nil
    end
end

function Runner:_id_tab_area(frame, ego_pips)
    if ego_pips == nil then
        local raw_ego = frame:find("ego_reward_pips", { 1100, 410, 2350, 690 }, 0.83)
        if type(raw_ego) == "table" then
            ego_pips = sort_positions(raw_ego)
        else
            ego_pips = {}
        end
    end
    local min_x = nil
    for i = 1, #ego_pips do
        local x = ego_pips[i][1]
        if min_x == nil or x < min_x then min_x = x end
    end
    if min_x == nil then min_x = 2200 end
    return { 280, 340, min_x, 414 }
end

function Runner:_id_sliver_tabs(frame, id_area)
    local raw = frame:find("sliver_tab", id_area, 0.84)
    local tabs = {}
    if type(raw) == "table" then
        tabs = sort_positions(raw)
    end
    if self.pending_sliver_tab ~= nil then
        local px, pyc = self.pending_sliver_tab[1], self.pending_sliver_tab[2]
        if id_area[1] <= px and px <= id_area[3] then
            local duplicate = false
            for i = 1, #tabs do
                if math.abs(px - tabs[i][1]) < 40 then
                    duplicate = true
                    break
                end
            end
            if not duplicate then
                table.insert(tabs, 1, { px, pyc })
            end
        end
    end
    if #tabs == 0 then
        local found = {}
        local positions = frame:text_positions(id_area)
        for i = 1, #positions do
            local text = positions[i][1]
            local pos = positions[i][2]
            local lower = string.lower(text)
            if (has_literal(lower, "sliver") or has_literal(text, "残片"))
                and not matches_ego_pattern(lower) then
                found[#found + 1] = { pos[1], pos[2] }
            end
        end
        tabs = sort_positions(found)
    end
    return tabs
end

function Runner:_reward_candidates(frame, label, id_area, ego_pips)
    if label == "招募新的人格" then
        if self.reward_team_full then
            return {}
        end
        local raw = frame:find("team_tab", id_area, 0.82)
        if type(raw) == "table" then
            return sort_positions(raw)
        end
        return {}
    end
    if label == "选取 E.G.O." then
        return ego_pips
    end
    return self:_id_sliver_tabs(frame, id_area)
end

function Runner:choose_reward(frame)
    local counts = {}
    if frame:has_empty_counter("id") then counts.ID = { 0, 1 } end
    if frame:has_empty_counter("ego") then counts.EGO = { 0, 1 } end
    local pending = self.pending_reward
    if next(counts) == nil or (pending ~= nil and counts[pending.category] == nil) then
        local text = string.upper(frame:read_text({ 2344, 1276, 2497, 1358 }))
        text = replace_plain(text, ".", "")
        text = replace_plain(text, " ", "")
        local i = 1
        local n = #text
        while i <= n do
            local key, d1, d2, total_len = match_reward_counter(text, i)
            if key ~= nil then
                counts[key] = { tonumber(d1), tonumber(d2) }
                i = i + total_len
            else
                i = i + 1
            end
        end
    end
    if pending ~= nil then
        local counter = counts[pending.category]
        if counter ~= nil and counter[1] > pending.count_before then
            self.reward_picks[pending.position[1]] = true
            self.pending_reward = nil
        elseif monotonic() < pending.deadline then
            if counter ~= nil then
                return { pending.label, pending.position }
            end
            return nil
        else
            self:skip_pending_reward()
        end
    end

    local raw_ego = frame:find("ego_reward_pips", { 1100, 410, 2350, 690 }, 0.83)
    local ego_pips = {}
    if type(raw_ego) == "table" then
        ego_pips = sort_positions(raw_ego)
    end
    local id_area = self:_id_tab_area(frame, ego_pips)
    local labels = {
        { "招募新的人格", "ID", 83 },
        { "选取 E.G.O.", "EGO", 95 },
        { "选取人格碎片", "ID", -83 },
    }
    for i = 1, #labels do
        local label, category, x_offset = labels[i][1], labels[i][2], labels[i][3]
        local counter = counts[category]
        local count, total = 0, 0
        if counter ~= nil then count, total = counter[1], counter[2] end
        if count < total then
            local candidates = self:_reward_candidates(frame, label, id_area, ego_pips)
            for j = 1, #candidates do
                local x, y = candidates[j][1], candidates[j][2]
                local position = { x + x_offset, 600 }
                local skip = false
                for picked in pairs(self.reward_picks) do
                    if math.abs(position[1] - picked) < 170 then
                        skip = true
                        break
                    end
                end
                if not skip then
                    for _, item in pairs(self.missed_reward_picks) do
                        if label == item.label and math.abs(position[1] - item.x) < 30 then
                            skip = true
                            break
                        end
                    end
                end
                if not skip and frame:blue_fraction({ position[1] - 110, 405, position[1] + 110, 427 }) > 0.15 then
                    skip = true
                end
                if not skip then
                    if label == "选取人格碎片" then
                        if not frame:card_tab_selected({ x, y }, { x - 144, y }) then
                            self.pending_sliver_tab = { x, y }
                            return { "切换到碎片奖励", { x, y } }
                        end
                        if self.pending_sliver_tab ~= nil and math.abs(x - self.pending_sliver_tab[1]) < 40 then
                            self.pending_sliver_tab = nil
                        end
                    end
                    self.pending_reward = F.RewardChoice.new(label, position, category, count, monotonic() + 8)
                    return { label, position }
                end
            end
        end
    end
    return nil
end


util.register("shared.schemacraft.runner_reward", { Runner = Runner })
return { Runner = Runner }
