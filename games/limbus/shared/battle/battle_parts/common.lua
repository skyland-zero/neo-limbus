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

-- 全灭弹窗（dead_all）卡片几何（1440p 基准像素偏移，按 win_size/1440 等比缩放）。
-- 1920x1080 实测：三张卡片 x=[933..1463]（中心 1198），y=[336..450]/[473..590]/[611..728]，
-- dead_all_confirm_assets.png 勾图标中心 (933.4, 790.1)。
local DEAD_ALL_CONFIRM_DX = 350
local DEAD_ALL_EDGE_DX = 330
local DEAD_ALL_CONFIRM_DY = {
    [1] = -530, -- 前往关卡入场界面
    [2] = -345, -- 重试关卡
    [3] = -160, -- 接受结果并前往关卡入场界面
}

local function clamp_point(x, y)
    local h = M.win_size()
    local w = math.floor(h * 16 / 9)
    local cx = math.max(0, math.min(w - 1, math.floor(x)))
    local cy = math.max(0, math.min(h - 1, math.floor(y)))
    return { cx, cy }
end

function M.resolve_dead_all_option_pos(option_index)
    local idx = math.floor(tonumber(option_index) or 2)
    if idx < 1 then idx = 1 elseif idx > 3 then idx = 3 end
    local my_scale = M.scale()
    local dead_select = Auto.find_element("battle/dead_all.png", { find_type = "image_with_multiple_targets" })
    if type(dead_select) == "table" and #dead_select == 3 then
        local sorted = util.sorted(dead_select, function(p) return p[2] end)
        local target = sorted[idx]
        if type(target) == "table" and target[1] and target[2] then
            return clamp_point(target[1] + DEAD_ALL_EDGE_DX * my_scale, target[2]), "multi"
        end
    end
    local confirm_button = Auto.find_element("battle/dead_all_confirm_assets.png")
    if type(confirm_button) == "table" and confirm_button[1] and confirm_button[2] then
        local dy = DEAD_ALL_CONFIRM_DY[idx] or DEAD_ALL_CONFIRM_DY[2]
        return clamp_point(
            confirm_button[1] + DEAD_ALL_CONFIRM_DX * my_scale,
            confirm_button[2] + dy * my_scale
        ), "confirm_offset"
    end
    return nil, "no_confirm"
end

function M.dismiss_dead_all(opts)
    local req = opts or {}
    local option_index = math.floor(tonumber(req.option_index) or 2)
    if option_index < 1 then option_index = 1 elseif option_index > 3 then option_index = 3 end
    local max_attempts = math.max(1, math.floor(tonumber(req.max_attempts) or 3))
    local settle_s = tonumber(req.settle_s)
    if settle_s == nil then settle_s = 0.5 end
    local after_option_s = tonumber(req.after_option_s)
    if after_option_s == nil then after_option_s = 0.3 end
    local after_confirm_s = tonumber(req.after_confirm_s)
    if after_confirm_s == nil then after_confirm_s = 0.8 end
    local prefix = tostring(req.log_prefix or "[battle]")

    if settle_s > 0 then
        Auto.sleep(settle_s)
    end

    local last_branch = "none"
    local last_confirm_clicked = false
    for attempt = 1, max_attempts do
        if Auto.take_screenshot() == nil then
            last_branch = "no_frame"
            if attempt < max_attempts then
                Auto.sleep(0.2)
            end
        elseif not Auto.find_element("battle/dead_all.png") then
            return {
                closed = true,
                branch = "already_closed",
                option = option_index,
                confirm_clicked = last_confirm_clicked,
                attempts = attempt - 1,
            }
        else
            local opt_pos, branch = M.resolve_dead_all_option_pos(option_index)
            last_branch = branch
            if not opt_pos then
                log.warning(string.format(
                    "%s 全灭弹窗定位失败 attempt=%d/%d option=%d branch=%s",
                    prefix, attempt, max_attempts, option_index, tostring(branch)
                ))
                if attempt < max_attempts then
                    Auto.sleep(0.2)
                end
            else
                Auto.mouse_click(opt_pos)
                if after_option_s > 0 then
                    Auto.sleep(after_option_s)
                end
                local confirm_clicked = Auto.click_element("battle/dead_all_confirm_assets.png") == true
                last_confirm_clicked = confirm_clicked
                if after_confirm_s > 0 then
                    Auto.sleep(after_confirm_s)
                end
                local shot_ok = Auto.take_screenshot() ~= nil
                local closed = shot_ok and not Auto.find_element("battle/dead_all.png")
                log.info(string.format(
                    "%s 全灭弹窗处理 attempt=%d/%d option=%d branch=%s click=(%d,%d) confirm=%s shot=%s closed=%s",
                    prefix, attempt, max_attempts, option_index, tostring(branch),
                    opt_pos[1], opt_pos[2], tostring(confirm_clicked), tostring(shot_ok), tostring(closed)
                ))
                if closed then
                    return {
                        closed = true,
                        branch = branch,
                        option = option_index,
                        x = opt_pos[1],
                        y = opt_pos[2],
                        confirm_clicked = confirm_clicked,
                        attempts = attempt,
                    }
                end
            end
        end
    end

    return {
        closed = false,
        branch = last_branch,
        option = option_index,
        confirm_clicked = last_confirm_clicked,
        attempts = max_attempts,
    }
end

util.register("shared.battle.battle_parts.common", M)
return M
