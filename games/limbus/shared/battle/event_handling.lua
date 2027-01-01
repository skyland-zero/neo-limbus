-- event_handling.lua: "perform the check" event sinner selection and unknown-option avoidance.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

local black_out_red
local is_edit_distance_one
local extract_levels

local EventHandling = {}
EventHandling.__index = EventHandling

EventHandling.SUCCESS_LEVEL_ASSETS = {
    "event/very_high.png",
    "event/high.png",
    "event/normal.png",
}
EventHandling.WARN_LEVEL_ASSETS = {
    "event/low.png",
    "event/very_low.png",
}
EventHandling.SUCCESS_LEVEL_PRIORITY = { "very high", "high", "normal", "low", "very low" }
EventHandling.SUCCESS_LEVEL_THRESHOLD = 0.74
EventHandling.ACTION_RETRY_INTERVAL = 0.75
EventHandling.JUDGMENT_VERY_HIGH_THRESHOLD = 0.85
EventHandling.SINNER_COUNT = 12

function EventHandling.new()
    return setmetatable({
        last_action_time = -math.huge,
        fallback_offset = 0,
        sinner_bbox = nil,
    }, EventHandling)
end

function EventHandling:_can_retry(now)
    return now - self.last_action_time >= self.ACTION_RETRY_INTERVAL
end

function EventHandling:decision_event_handling()
    local now = Auto.now_s()
    if not self:_can_retry(now) then
        return false
    end

    local bbox_img = Auto.load_image("event/all_sinner_bbox.png")
    if bbox_img == nil then
        self.sinner_bbox = nil
        return false
    end
    local raw_bbox = Auto.get_bbox(bbox_img)
    if raw_bbox then
        -- event/very_low.png & sibling templates include ~10-12px top black margin above the text;
        -- expand y1 upward so 1080p crops don't slice off the template's top margin (NCC 0.09 -> 0.93).
        local pad_top = math.floor(16 * ((tonumber(cfg.set_win_size) or 1080) / 1440))
        self.sinner_bbox = { raw_bbox[1], math.max(0, raw_bbox[2] - pad_top), raw_bbox[3], raw_bbox[4] }
    else
        self.sinner_bbox = nil
    end

    -- Black out saturated red (low/very low) inside sinner_bbox before grayscale match.
    if Auto.take_screenshot(false) ~= nil then
        black_out_red(nil, self.sinner_bbox)
        if self:_click_first_hit(self.SUCCESS_LEVEL_ASSETS, now) then
            return true
        end
    end

    Auto.take_screenshot()
    if self:_click_first_hit(self.WARN_LEVEL_ASSETS, now) then
        return true
    end

    return self:decision_event_handling_ocr(now)
end

function EventHandling:_click_first_hit(assets, now)
    for _, asset in ipairs(assets) do
        local best_option = Auto.find_element(asset, {
            threshold = self.SUCCESS_LEVEL_THRESHOLD,
            my_crop = self.sinner_bbox,
        })
        if best_option then
            log.info("[event_check] tier=" .. tostring(asset))
            Auto.mouse_action_with_pos(best_option)
            self.last_action_time = now
            self.fallback_offset = 0
            return true
        end
    end
    return false
end

function EventHandling:decision_event_handling_ocr(now)
    if now == nil then
        now = Auto.now_s()
    end
    if not self:_can_retry(now) or self.sinner_bbox == nil then
        return false
    end

    local order = 0
    local level_count = 0
    local raw_text = ""
    local ok, err = pcall(function()
        local ocr_data = Auto.find_text_element("", self.sinner_bbox, { only_text = true })
        if type(ocr_data) == "table" then
            raw_text = table.concat(ocr_data.txts or ocr_data, " ")
        elseif type(ocr_data) == "string" then
            raw_text = ocr_data
        end
        local levels = extract_levels(ocr_data or {})
        level_count = #levels
        for _, level in ipairs(self.SUCCESS_LEVEL_PRIORITY) do
            local found_idx = nil
            for j = 1, #levels do
                if levels[j] == level then
                    found_idx = j
                    break
                end
            end
            if found_idx then
                order = found_idx - 1
                break
            end
        end
        if #levels == 0 then
            log.debug("OCR未识别到事件成功率，轮换点击底部罪人作为兜底")
        end
    end)
    if not ok then
        if util.is_cancel(err) then error(err, 0) end
        local emsg = type(err) == "table" and (err.message or tostring(err)) or tostring(err)
        log.debug("OCR识别事件成功率失败，错误信息：" .. emsg)
    end

    local scale = cfg.set_win_size / 1440
    local sinner_index = (order + self.fallback_offset) % self.SINNER_COUNT
    log.info(string.format(
        "[event_check] tier=ocr_fallback idx=%d offset=%d levels=%d raw='%s'",
        sinner_index, self.fallback_offset, level_count, util.utf8_trunc(raw_text, 60)
    ))
    -- @debug-begin
    if type(Auto.debug_capture) == "function" then
        local ev_meta = { idx = sinner_index, offset = self.fallback_offset, levels = level_count, raw = util.utf8_trunc(raw_text, 120) }
        Auto.debug_capture("ocr", "event_fallback_crop", self.sinner_bbox, ev_meta, nil)
        if self.fallback_offset == 0 or level_count == 0 then
            Auto.debug_capture("ocr", "event_fallback_full", nil, ev_meta, nil)
        end
    end
    -- @debug-end
    Auto.mouse_click({ (150 + 140 * sinner_index) * scale, 1300 * scale })
    self.last_action_time = now
    self.fallback_offset = (self.fallback_offset + 1) % self.SINNER_COUNT
    return true
end

local function closest_by_y(candidates, target_y)
    local best = candidates[1]
    local best_dist = math.abs(best[2] - target_y)
    for i = 2, #candidates do
        local d = math.abs(candidates[i][2] - target_y)
        if d < best_dist then
            best_dist = d
            best = candidates[i]
        end
    end
    return best
end

function EventHandling:click_option_avoiding_unknown()
    local unknown_pos = Auto.find_element("event/unknown_event.png")
    if not unknown_pos then
        return false
    end
    local positions = Auto.find_element("event/select_first_option_assets.png", {
        find_type = "image_with_multiple_targets",
        threshold = 0.75,
    })
    if not positions or #positions == 0 then
        return false
    end
    local above = {}
    for i = 1, #positions do
        if positions[i][2] <= unknown_pos[2] then
            above[#above + 1] = positions[i]
        end
    end
    local owner
    if #above > 0 then
        owner = above[1]
        for i = 2, #above do
            if above[i][2] > owner[2] then owner = above[i] end
        end
    else
        owner = closest_by_y(positions, unknown_pos[2])
    end
    local others = {}
    for i = 1, #positions do
        if positions[i] ~= owner then others[#others + 1] = positions[i] end
    end
    local target = #others > 0 and closest_by_y(others, unknown_pos[2]) or owner
    log.info("小指良单通模式：跳过“？？？”选项，规避诅咒饰品")
    Auto.mouse_click({ target[1], target[2] })
    return true
end

function black_out_red(frame_rgb, bbox)
    if bbox == nil then bbox = frame_rgb end
    Auto.black_out_red(bbox)
end

function is_edit_distance_one(s1, s2)
    local len1, len2 = #s1, #s2
    if math.abs(len1 - len2) > 1 then
        return false
    end
    if len1 == len2 then
        local diff = 0
        for i = 1, len1 do
            if string.sub(s1, i, i) ~= string.sub(s2, i, i) then
                diff = diff + 1
                if diff > 1 then return false end
            end
        end
        return diff == 1
    end
    if len1 > len2 then
        s1, s2 = s2, s1
        len1, len2 = len2, len1
    end
    local i, j = 1, 1
    while i <= len1 and j <= len2 do
        if string.sub(s1, i, i) == string.sub(s2, j, j) then
            i = i + 1
            j = j + 1
        else
            if j > i then return false end
            j = j + 1
        end
    end
    return (len2 - j + 1) <= 1
end

local EXACT_MATCH = {
    { "不可选中", "unavailable" },
    { "不可選中", "unavailable" },
    { "不可选", "unavailable" },
    { "极高", "very high" },
    { "極高", "very high" },
    { "极街", "very high" },
    { "极低", "very low" },
    { "極低", "very low" },
    { "极作", "very low" },
    { "收代", "very low" },
    { "普通", "normal" },
    { "一般", "normal" },
    { "股", "normal" },
    { "中等", "normal" },
    { "高", "high" },
    { "低", "low" },
    { "low", "low" },
}
local FUZZY_MATCH = {
    { "veryhigh", "very high" },
    { "high", "high" },
    { "normal", "normal" },
    { "verylow", "very low" },
}

function extract_levels(data)
    local levels = {}
    for _, item in ipairs(data or {}) do
        local s = string.gsub(string.lower(tostring(item)), " ", "")
        local i = 1
        local slen = #s
        while i <= slen do
            local matched = false
            for _, pair in ipairs(EXACT_MATCH) do
                local token, label = pair[1], pair[2]
                if string.sub(s, i, i + #token - 1) == token then
                    levels[#levels + 1] = label
                    i = i + #token
                    matched = true
                    break
                end
            end
            if not matched then
                for _, pair in ipairs(FUZZY_MATCH) do
                    local token, label = pair[1], pair[2]
                    local tlen = #token
                    for sub_len = tlen - 1, tlen + 1 do
                        if sub_len > 0 and i + sub_len - 1 <= slen then
                            local substr = string.sub(s, i, i + sub_len - 1)
                            if substr == token or is_edit_distance_one(substr, token) then
                                levels[#levels + 1] = label
                                i = i + sub_len
                                matched = true
                                break
                            end
                        end
                    end
                    if matched then break end
                end
            end
            if not matched then i = i + 1 end
        end
    end
    return levels
end

local event_handling = EventHandling.new()

M.EventHandling = EventHandling
M.event_handling = event_handling
M.__singleton = event_handling
M.decision_event_handling = function()
    return event_handling:decision_event_handling()
end
M.click_option_avoiding_unknown = function()
    return event_handling:click_option_avoiding_unknown()
end
M.decision_event_handling_ocr = function(now)
    return event_handling:decision_event_handling_ocr(now)
end
M.black_out_red = black_out_red
M.is_edit_distance_one = is_edit_distance_one
M.extract_levels = extract_levels

util.register("shared.battle.event_handling", M)
return M
