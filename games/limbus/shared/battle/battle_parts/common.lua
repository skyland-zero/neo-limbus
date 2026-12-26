-- battle_parts/common.lua: shared helpers for the battle module parts.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

local MAX_WAITING = 3.0
local MIN_WAITING = 0.5
local INIT_WAITING = 1.5
local FAIL_ADJUST = 0.5
local SUCCESS_ADJUST = -0.2

function M.win_size()
    return tonumber(cfg.set_win_size) or 1080
end

function M.scale()
    return M.win_size() / 1440
end

function M.update_wait_time(wait_time, fail_flag, total_count)
    if wait_time == nil then
        return INIT_WAITING
    end
    if fail_flag == nil then fail_flag = false end
    if total_count == nil or total_count <= 0 then total_count = 1 end

    local adjust = fail_flag and FAIL_ADJUST or SUCCESS_ADJUST
    local new_time = wait_time + adjust / (total_count ^ 0.5)
    if new_time > MAX_WAITING then new_time = MAX_WAITING end
    if new_time < MIN_WAITING then new_time = MIN_WAITING end
    if fail_flag then
        log.debug(string.format("匹配失败，等待时间从%.3f调整为%.3f", wait_time, new_time))
    end
    return new_time
end

function M.crop_current_frame(bbox)
    local img = Auto.screen_img()
    local ok, cropped = pcall(function()
        return img:crop(bbox)
    end)
    if ok and type(cropped) == "table" then
        return cropped
    end
    if type(Auto.img_crop) == "function" then
        return Auto.img_crop(img, bbox)
    end
    if type(Auto.crop_screen) == "function" then
        return Auto.crop_screen(bbox)
    end
    error("cannot crop screenshot", 0)
end

function M.ocr_turn_assets_text()
    local ocr_result = ""
    local ok, err = pcall(function()
        local turn_bbox = Auto.get_bbox("battle/turn_assets.png")
        if turn_bbox == nil then
            error("turn_bbox is nil", 0)
        end
        local sc = M.crop_current_frame(turn_bbox)
        sc = Auto.in_range_img(sc, 50, 255)[2]
        local result = Auto.ocr_img(sc)
        local txts = (result and result.txts) or {}
        ocr_result = string.lower(table.concat(txts))
    end)
    if not ok then
        if util.is_cancel(err) then error(err, 0) end
        return ""
    end
    return ocr_result
end

M.Auto = Auto
M.log = log
M.util = util
M.cfg = cfg

util.register("shared.battle.battle_parts.common", M)
return M
