-- in_shop/cost.lua: remaining-money OCR helper (Shop:_get_cost).
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop

local M = {}

local _MONEY_OCR_TRANSLATION = {
    O = "0",
    o = "0",
    D = "0",
    Q = "0",
    I = "1",
    l = "1",
    Z = "2",
    S = "5",
    G = "6",
    B = "8",
    h = "4",
}

local function _translate_money_text(text)
    -- Iterate UTF-8 characters so multi-byte glyphs stay intact.
    local out = {}
    local i = 1
    while i <= #text do
        local cp, ni = util.utf8_decode(text, i)
        if cp ~= nil and cp < 0x80 then
            local ch = string.sub(text, i, ni - 1)
            local mapped = _MONEY_OCR_TRANSLATION[ch]
            out[#out + 1] = mapped or ch
        else
            out[#out + 1] = string.sub(text, i, ni - 1)
        end
        i = ni
    end
    return table.concat(out)
end

local function _is_digit_string(text)
    if text == "" then return false end
    local ascii = util.to_ascii_digits(text)
    return ascii ~= "" and string.match(ascii, "^%d+$") ~= nil
end

local function _extract_money_from_ocr_texts(texts)
    if type(texts) ~= "table" or #texts == 0 then
        return nil
    end

    local cleaned_texts = {}
    for _, text in ipairs(texts) do
        if text and text ~= "" then
            local s = text:match("^%s*(.-)%s*$")
            s = (string.gsub(s, " ", ""))
            s = (string.gsub(s, ",", ""))
            cleaned_texts[#cleaned_texts + 1] = s
        end
    end

    for _, text in ipairs(cleaned_texts) do
        if _is_digit_string(text) then
            return tonumber(util.to_ascii_digits(text))
        end
    end

    for _, text in ipairs(cleaned_texts) do
        local normalized = _translate_money_text(text)
        if _is_digit_string(normalized) then
            return tonumber(util.to_ascii_digits(normalized))
        end
    end

    return nil
end

local function _retry_money_ocr_with_scaled_crop(money_bbox, scale)
    if scale == nil then scale = 2 end
    if not Auto.has_screenshot() or money_bbox == nil then
        return {}
    end

    local ok, result = pcall(function()
        local crop = Auto.crop_screen(money_bbox)
        local size = crop.size
        local width, height = size[1], size[2]
        local enlarged = crop:resize({ width * scale, height * scale })
        local ocr_result = Auto.ocr_img(enlarged)
        local out = {}
        local txts = ocr_result and ocr_result.txts
        if txts then
            for i = 1, #txts do
                out[i] = txts[i]
            end
        end
        return out
    end)
    if ok then
        return result
    end
    if util.is_cancel(result) then
        error(result, 0)
    end
    log.debug("OCR 放大裁剪识别失败")
    return {}
end

function Shop:_get_cost(in_heal)
    if in_heal == nil then in_heal = false end
    local my_remaining_money = -1
    local ok, err = pcall(function()
        local money_bbox
        if in_heal then
            money_bbox = Auto.get_bbox("mirror/shop/my_money_heal_bbox.png")
        else
            money_bbox = Auto.get_bbox("mirror/shop/my_money_bbox.png")
        end
        -- @debug-begin
        local _dbg_cost_t0 = Auto.wall_s()
        local _dbg_cost_src = "primary"
        -- @debug-end
        local my_money = Auto.get_text_from_screenshot(money_bbox)
        -- @debug-begin
        if type(my_money) == "table" then
            log.debug(string.format("[shop:cost:dbg] in_heal=%s raw=[%s]", tostring(in_heal), table.concat(my_money, ", ")))
        else
            log.debug(string.format("[shop:cost:dbg] in_heal=%s raw=%s", tostring(in_heal), tostring(my_money)))
        end
        -- @debug-end
        local parsed_money = _extract_money_from_ocr_texts(my_money)
        if parsed_money == nil then
            local scaled_money = _retry_money_ocr_with_scaled_crop(money_bbox, 2)
            if type(scaled_money) == "table" and #scaled_money > 0 then
                log.debug("OCR 放大重试结果: [" .. table.concat(scaled_money, ", ") .. "]")
                parsed_money = _extract_money_from_ocr_texts(scaled_money)
                if parsed_money ~= nil then
                    my_money = scaled_money
                    -- @debug-begin
                    _dbg_cost_src = "scaled2x"
                    -- @debug-end
                end
            end
        end
        if parsed_money == nil and money_bbox ~= nil and type(Auto.ocr_rec_text) == "function" then
            -- 单数字（如 "0"/"1"）靠左对齐，整框右侧大面积留白容易导致 det/rec 漏检；依次回退整框 rec 与左半窄框 rec
            local rec_txt = Auto.ocr_rec_text(money_bbox)
            log.debug("[shop:cost:dbg] ocr_rec_text raw='" .. tostring(rec_txt) .. "'")
            if type(rec_txt) == "string" and rec_txt ~= "" then
                parsed_money = _extract_money_from_ocr_texts({ rec_txt })
                if parsed_money ~= nil then
                    -- @debug-begin
                    _dbg_cost_src = "rec"
                    -- @debug-end
                else
                    local rec_bin = Auto.ocr_rec_text(money_bbox, 120, false)
                    log.debug("[shop:cost:dbg] ocr_rec_text_bin raw='" .. tostring(rec_bin) .. "'")
                    if type(rec_bin) == "string" and rec_bin ~= "" then
                        parsed_money = _extract_money_from_ocr_texts({ rec_bin })
                        -- @debug-begin
                        if parsed_money ~= nil then
                            _dbg_cost_src = "rec_bin"
                        end
                        -- @debug-end
                    end
                end
            end
            if parsed_money == nil then
                local bw = money_bbox[3] - money_bbox[1]
                local tight_w = math.max(24, math.floor(bw * 0.36))
                local tight_bbox = { money_bbox[1], money_bbox[2], math.min(money_bbox[3], money_bbox[1] + tight_w), money_bbox[4] }
                local rec_tight = Auto.ocr_rec_text(tight_bbox)
                log.debug("[shop:cost:dbg] ocr_rec_tight raw='" .. tostring(rec_tight) .. "'")
                if type(rec_tight) == "string" and rec_tight ~= "" then
                    parsed_money = _extract_money_from_ocr_texts({ rec_tight })
                    -- @debug-begin
                    if parsed_money ~= nil then
                        _dbg_cost_src = "rec_tight"
                    end
                    -- @debug-end
                end
                if parsed_money == nil then
                    local rec_tight_inv = Auto.ocr_rec_text(tight_bbox, 120, true)
                    log.debug("[shop:cost:dbg] ocr_rec_tight_inv raw='" .. tostring(rec_tight_inv) .. "'")
                    if type(rec_tight_inv) == "string" and rec_tight_inv ~= "" then
                        parsed_money = _extract_money_from_ocr_texts({ rec_tight_inv })
                        -- @debug-begin
                        if parsed_money ~= nil then
                            _dbg_cost_src = "rec_tight_inv"
                        end
                        -- @debug-end
                    end
                end
            end
        end
        if parsed_money ~= nil then
            my_remaining_money = parsed_money
            if my_remaining_money >= 0 then
                self._last_known_money = my_remaining_money
            end
        end
        if parsed_money == nil or my_remaining_money < 0 then
            log.error("获取剩余金钱失败")
            -- @debug-begin
            if type(Auto.debug_capture) == "function" then
                Auto.debug_capture("ocr", "ocr_need_shop_cost_fail", money_bbox, { slot = "shop_cost", in_heal = in_heal }, self.current_floor)
            end
            -- @debug-end
        else
            -- @debug-begin
            if _dbg_cost_src ~= "primary" and type(Auto.debug_capture) == "function" then
                Auto.debug_capture("ocr", "ocr_need_shop_cost_fb", money_bbox, { slot = "shop_cost", src = _dbg_cost_src, val = parsed_money, in_heal = in_heal }, self.current_floor)
            end
            log.debug(string.format("[shop:cost:dbg] parsed=%d src=%s dt=%.2fs", my_remaining_money, _dbg_cost_src, Auto.wall_s() - _dbg_cost_t0))
            -- @debug-end
            log.debug("剩余金钱：" .. tostring(my_remaining_money))
        end
    end)
    if not ok then
        if util.is_cancel(err) then
            error(err, 0)
        end
        log.error("获取剩余金钱失败：" .. tostring(err))
    end
    return my_remaining_money
end

M._MONEY_OCR_TRANSLATION = _MONEY_OCR_TRANSLATION
M._extract_money_from_ocr_texts = _extract_money_from_ocr_texts
M._retry_money_ocr_with_scaled_crop = _retry_money_ocr_with_scaled_crop

return M
