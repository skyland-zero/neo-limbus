-- schemacraft/frame.lua: constants, SchemacraftFrame (over native sc_* bridge ops), NodeTiming and RewardChoice.

local auto_mod = require("shared.runtime.limbus_auto")
local log = auto_mod.log_obj
local rpc = require("shared.runtime.limbus_auto.rpc")
local call = rpc.call
local json = rpc.json
local util = require("shared.runtime.limbus_util")

local M = {}

local FRAME_SIZE = { 1280, 720 }
local MAP_SETTINGS = { 2442, 98 }
local REPORT_CONFIRM = { 2302, 1309 }
local RESULT_CONFIRM = { 2235, 1320 }
local PASS_CONFIRM = { 1280, 1024 }
local REWARD_CONFIRM = { 2257, 1314 }
local TEAM_LIMIT_CANCEL = { 1120, 1268 }
local SCHEMA_CONFIRM = { 2293, 1317 }
local START_CRAFT = { 2285, 1305 }
local ROLL_DICE = { 2138, 1086 }
local SCAN_MAP = { 1200, 740 }
local SCAN_MAP_UP = { 1200, 741 }
local CLEAR_MAP_HOVER = { 1920, 70 } -- 顶栏空白，避开地图节点和右侧功能按钮。
local LOBBY_WEEKLY_EXP_BOX = { 1950, 190, 2380, 250 }
local WEEKLY_EXP_CAP = 1000
local RESULT_LIMIT_BOXES = {
    { 1250, 120, 1750, 220 },
    { 1280, 100, 1720, 190 },
}

M.FRAME_SIZE = FRAME_SIZE
M.MAP_SETTINGS = MAP_SETTINGS
M.REPORT_CONFIRM = REPORT_CONFIRM
M.RESULT_CONFIRM = RESULT_CONFIRM
M.PASS_CONFIRM = PASS_CONFIRM
M.REWARD_CONFIRM = REWARD_CONFIRM
M.TEAM_LIMIT_CANCEL = TEAM_LIMIT_CANCEL
M.SCHEMA_CONFIRM = SCHEMA_CONFIRM
M.START_CRAFT = START_CRAFT
M.ROLL_DICE = ROLL_DICE
M.SCAN_MAP = SCAN_MAP
M.SCAN_MAP_UP = SCAN_MAP_UP
M.CLEAR_MAP_HOVER = CLEAR_MAP_HOVER
M.LOBBY_WEEKLY_EXP_BOX = LOBBY_WEEKLY_EXP_BOX
M.WEEKLY_EXP_CAP = WEEKLY_EXP_CAP
M.RESULT_LIMIT_BOXES = RESULT_LIMIT_BOXES

local function is_null(v)
    if v == nil then return true end
    if type(json) == "table" and type(json.is_null) == "function" and json.is_null(v) then
        return true
    end
    return type(json) == "table" and v == json.null
end
M.is_null = is_null

local function num(v, default)
    if is_null(v) then return default end
    return tonumber(v) or default
end
M.num = num

local function valid_box(b)
    return type(b) == "table" and not is_null(b) and tonumber(b[1]) ~= nil and tonumber(b[4]) ~= nil
end

local function pos_eq(a, b)
    if a == nil or b == nil then return a == b end
    return a[1] == b[1] and a[2] == b[2]
end
M.pos_eq = pos_eq

local Frame = {}
Frame.__index = Frame

function Frame.new(image, templates)
    local cap = call("sc_capture")
    local frame_id = 0
    if type(cap) == "table" and tonumber(cap.id) ~= nil then
        frame_id = tonumber(cap.id)
    end
    return setmetatable({
        image = image,
        templates = templates or {},
        matched_boxes = {},
        _template_boxes = {},
        frame_id = frame_id,
    }, Frame)
end
M.SchemacraftFrame = Frame

local function frame_args(self, args)
    args = args or {}
    args.frame_id = self.frame_id
    return args
end

local function box_center(box)
    if type(box) ~= "table" then return 0, 0 end
    local sx, sy, n = 0, 0, 0
    for i = 1, #box do
        local pt = box[i]
        if type(pt) == "table" then
            sx = sx + num(pt[1], 0)
            sy = sy + num(pt[2], 0)
            n = n + 1
        end
    end
    if n == 0 then return 0, 0 end
    return sx / n, sy / n
end

function Frame:box(name)
    local cached = self.matched_boxes[name]
    if cached ~= nil then return cached end
    local tbox = self._template_boxes[name]
    if tbox ~= nil then
        if tbox == false then return nil end
        return tbox
    end
    local info = call("sc_template_info", frame_args(self, { name = name }))
    if info == nil or info.found ~= true then
        error("template not found: " .. tostring(name), 0)
    end
    local b = info.box
    if not valid_box(b) then
        self._template_boxes[name] = false
        return nil
    end
    self._template_boxes[name] = b
    return b
end

function Frame:is_lobby()
    -- 不用右上角的 [i]：撕裂特效会把它打乱到和编队页的小 i 分不开，“Lv”字样不受影响。
    return self:find("schemacraft_lv_assets", nil, 0.7) ~= nil
end

function Frame:find(name, area, threshold, scale)
    if threshold == nil then threshold = 0.84 end
    if scale == nil then scale = 1 end
    if area == nil then
        -- 新版这两个标题在 720p 画面上移约 72 像素，超出默认的 30 像素搜索范围。
        local model = "clam"
        if name == "battle_reward_pack_choice_assets" or name == "respite_title_assets" then
            model = "normal"
        end
        local res = call("sc_find", frame_args(self, {
            name = name,
            threshold = threshold,
            scale = scale,
            model = model,
        }))
        if res == nil then return nil end
        if res.missing == true then
            error("template not found: " .. tostring(name), 0)
        end
        if res.found == true then
            if valid_box(res.box) then
                self.matched_boxes[name] = res.box
            end
            if type(res.pos) == "table" and res.pos[1] ~= nil then
                return { res.pos[1], res.pos[2] }
            end
        end
        return nil
    end
    local res = call("sc_find", frame_args(self, {
        name = name,
        area = area,
        threshold = threshold,
        scale = scale,
        model = "clam",
    }))
    if res == nil then return {} end
    if res.missing == true then
        error("template not found: " .. tostring(name), 0)
    end
    if res.found == true and type(res.items) == "table" then
        return res.items
    end
    return {}
end

function Frame:blue_fraction(box)
    local res = call("sc_blue_fraction", frame_args(self, { box = box }))
    return num(res and res.value, 0)
end

function Frame:blue_button_center(box)
    local args = frame_args(self)
    if box ~= nil then args.box = box end
    local res = call("sc_blue_button_center", args)
    if res ~= nil and res.found == true then
        return { num(res.x, 0), num(res.y, 0) }
    end
    return nil
end

function Frame:bottom_right_button_ready(box)
    if box ~= nil then
        return self:blue_fraction(box) > 0.35
    end
    return self:blue_fraction({ 2110, 1240, 2450, 1360 }) > 0.35 or self:blue_button_center() ~= nil
end

function Frame:bright_fraction(name)
    local b = self:box(name)
    local res = call("sc_bright_fraction", frame_args(self, { box = b }))
    return num(res and res.value, 0)
end

function Frame:selected_tab(box)
    local res = call("sc_mean_blue_minus_red", frame_args(self, { box = box }))
    return num(res and res.value, 0) > 9
end

function Frame:_pill_metrics(center)
    local res = call("sc_pill_metrics", frame_args(self, { cx = center[1], cy = center[2] }))
    if res == nil then return 0, 0 end
    return num(res.blue, 0), num(res.rim, 0)
end

function Frame:card_tab_selected(target, other)
    local target_blue, target_rim = self:_pill_metrics(target)
    local other_blue, other_rim = self:_pill_metrics(other)
    return target_blue - other_blue > 9 or target_rim > other_rim + 8
end

function Frame:read_ocr(box)
    local res = call("sc_ocr_lines", frame_args(self, { box = box }))
    local items = {}
    if res ~= nil and type(res.items) == "table" then
        items = res.items
    end
    local txts, boxes, lines = {}, {}, {}
    for i = 1, #items do
        local it = items[i]
        local t = (type(it) == "table" and it.t) or ""
        local x = num(it and it.x, 0)
        local y = num(it and it.y, 0)
        local w = num(it and it.w, 0)
        local h = num(it and it.h, 0)
        txts[i] = t
        lines[i] = { t = t, x = x, y = y, w = w, h = h }
        local x1, y1 = x - w / 2, y - h / 2
        local x2, y2 = x + w / 2, y + h / 2
        boxes[i] = { { x1, y1 }, { x2, y1 }, { x2, y2 }, { x1, y2 } }
    end
    return { txts = txts, boxes = boxes, lines = lines }
end

-- Upstream merges rows within 30 px of the 3x OCR crop; here boxes are in 2560-base coords.
local OCR_ROW_MERGE = 30 * 2 / 3

function Frame:read_text(box)
    local result = self:read_ocr(box)
    if #result.txts == 0 then
        return ""
    end
    if result.boxes == nil then
        return table.concat(result.txts, " ")
    end
    local items = {}
    for i = 1, #result.txts do
        local cx, cy = box_center(result.boxes[i])
        items[i] = { y = cy, x = cx, text = result.txts[i] }
    end
    local sorted = util.sorted(items, function(item) return { item.y, item.x } end)
    local rows = {}
    for i = 1, #sorted do
        local item = sorted[i]
        if #rows > 0 and math.abs(item.y - rows[#rows][1].y) <= OCR_ROW_MERGE then
            local row = rows[#rows]
            row[#row + 1] = item
        else
            rows[#rows + 1] = { item }
        end
    end
    local texts = {}
    for i = 1, #rows do
        local row = util.sorted(rows[i], function(item) return item.x end)
        for j = 1, #row do
            texts[#texts + 1] = row[j].text
        end
    end
    return table.concat(texts, " ")
end

function Frame:text_positions(box)
    local result = self:read_ocr(box)
    if #result.txts == 0 or result.boxes == nil then
        return {}
    end
    local out = {}
    for i = 1, #result.txts do
        local cx, cy = box_center(result.boxes[i])
        local bx = util.to_int(util.round(cx))
        local by = util.to_int(util.round(cy))
        out[i] = { result.txts[i], { bx, by } }
    end
    return out
end

function Frame:read_lobby_weekly_exp()
    -- 首页的撕裂特效会打乱“/1000”和说明文字，但没有打乱过蓝色的当前值，所以只读蓝色像素。
    local res = call("sc_ocr_blue_mask", frame_args(self, { box = LOBBY_WEEKLY_EXP_BOX }))
    local txts = {}
    if res ~= nil and type(res.txts) == "table" then txts = res.txts end
    local txt = table.concat(txts)
    local digits = util.find_digit_runs(txt)
    if #digits == 1 then
        return tonumber(digits[1])
    end
    return nil
end

local function parse_schema_title(title)
    local pos = 1
    while true do
        local s = string.find(title, "第", pos, true)
        if s == nil then return nil end
        local p = util.skip_unicode_spaces(title, s + #"第")
        local rest = string.sub(title, p)
        local c1 = string.sub(rest, 1, 1)
        if c1 == "1" then return 1 end
        if c1 == "2" then return 2 end
        if c1 == "3" then return 3 end
        local c3 = string.sub(rest, 1, 3)
        if c3 == "一" then return 1 end
        if c3 == "二" then return 2 end
        if c3 == "三" then return 3 end
        pos = s + #"第"
    end
end

function Frame:schema_number()
    local res = call("sc_schema_scores", frame_args(self))
    local scores = {}
    if res ~= nil and type(res.scores) == "table" then scores = res.scores end
    local best = 1
    for i = 2, #scores do
        if scores[i] > scores[best] then best = i end
    end
    local top = tonumber(scores[best])
    local second = -math.huge
    if #scores >= 2 then
        local sorted = {}
        for i = 1, #scores do sorted[i] = tonumber(scores[i]) or -1 end
        table.sort(sorted)
        second = sorted[#sorted - 1]
    end
    if top ~= nil and top > 0.55 and (top - second) > 0.12 then
        return best
    end
    if self:find("map_info_assets", nil, 0.92) ~= nil then
        local title = self:read_text({ 60, 60, 385, 190 })
        local parsed = parse_schema_title(title)
        if parsed ~= nil then return parsed end
    end
    return nil
end

function Frame:has_empty_counter(category)
    local name = "reward_" .. tostring(category) .. "_zero_assets"
    local res = call("sc_counter_score", frame_args(self, { name = name }))
    if res ~= nil and res.missing == true then
        error("template not found: " .. tostring(name), 0)
    end
    if res == nil then return false end
    local score = res.score
    if is_null(score) then return false end
    return (tonumber(score) or -1) > 0.9
end

function Frame:map_route_above()
    -- 蓝色竖线抵达画面上边时，优先把上方节点拉进显示区域。
    local res = call("sc_map_route_above", frame_args(self))
    return res ~= nil and res.above == true
end

function Frame:_road(a, b, scale)
    local res = call("sc_road_check", frame_args(self, { a = a, b = b, scale = scale }))
    if res == nil then return nil end
    local r = tonumber(res.result) or 0
    if r == 1 then return true end
    if r == 2 then return false end
    return nil
end

local NodeTiming = {}
function NodeTiming.new(floor, started_at, route_seconds)
    return {
        floor = floor,
        started_at = started_at,
        route_seconds = route_seconds,
        kind = "未确认",
        outcome = nil,
        battle_started_at = nil,
        battle_ended_at = nil,
        foreground_wait = 0,
    }
end
M.NodeTiming = NodeTiming

local RewardChoice = {}
function RewardChoice.new(label, position, category, count_before, deadline)
    return {
        label = label,
        position = position,
        category = category,
        count_before = count_before,
        deadline = deadline,
    }
end
M.RewardChoice = RewardChoice

M.log = log

util.register("shared.schemacraft.frame", M)
return M
