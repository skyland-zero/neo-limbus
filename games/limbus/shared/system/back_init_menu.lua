-- back_init_menu.lua: recover to the home screen from any game state.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local time = require("shared.runtime.limbus_time")
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local retry_mod = require("shared.system.retry")

local M = {}

local LOOP_COUNT = 30
local reward_card_handler = nil

local function set_reward_card_handler(fn)
    reward_card_handler = fn
end

local function update_model_for_retry(remaining, normal_at, aggressive_at)
    normal_at = normal_at or 20
    aggressive_at = aggressive_at or 10
    if remaining < aggressive_at then
        Auto.set_model("aggressive")
    elseif remaining < normal_at then
        Auto.set_model("normal")
    end
end

local function monotonic()
    return Auto.now_s()
end

local ATTENDANCE_CLOSE_RATIO = { 0.904, 0.229 }
local ATTENDANCE_HEADER_RATIO = { 0.08, 0.17, 0.38, 0.24 }
local ATTENDANCE_BUTTON_RATIO = { 0.49, 0.77, 0.66, 0.87 }
local ATTENDANCE_CENTER_RATIO = { 0.28, 0.30, 0.72, 0.68 }
local ATTENDANCE_GRID_COL_X0 = 287 / 1920
local ATTENDANCE_GRID_COL_STRIDE = 144.3 / 1920
local ATTENDANCE_GRID_ROW_Y0 = { 548 / 1080, 696 / 1080 }
local ATTENDANCE_TILE_HALF_W = 68 / 1920
local ATTENDANCE_TILE_HALF_H = 68 / 1080
local ATTENDANCE_SAFE_MAX_Y_RATIO = 0.76
local ATTENDANCE_LOCK_AREA_THRESHOLD = 100
local ATTENDANCE_MAX_CLAIMS_PER_POPUP = 3

local function sum_region_area(regions)
    local total = 0
    if type(regions) ~= "table" then return 0 end
    for i = 1, #regions do
        total = total + (tonumber(regions[i][3]) or 0)
    end
    return total
end

local function attendance_bright_mask()
    return { r_min = 240, rg_diff_min = 0, g_max = 255, b_max = 255, close_size = 3, close_iter = 1 }
end

local function attendance_orange_mask()
    return { r_min = 240, rg_diff_min = 45, g_max = 255, b_max = 255, close_size = 3, close_iter = 1 }
end

local function is_paid_catchup_dialog_text(text)
    local lower = string.lower(tostring(text or ""))
    if lower == "" then return false end
    return string.find(lower, "paid lunacy", 1, true) ~= nil
        or string.find(lower, "paid", 1, true) ~= nil
        or string.find(lower, "lunacy", 1, true) ~= nil
        or string.find(lower, "catch-up", 1, true) ~= nil
        or string.find(lower, "catchup", 1, true) ~= nil
        or string.find(lower, "spend", 1, true) ~= nil
        or string.find(lower, "付费", 1, true) ~= nil
        or string.find(lower, "狂气", 1, true) ~= nil
        or string.find(lower, "狂氣", 1, true) ~= nil
        or string.find(lower, "补签", 1, true) ~= nil
        or string.find(lower, "補簽", 1, true) ~= nil
        or string.find(lower, "유료", 1, true) ~= nil
        or string.find(lower, "광기", 1, true) ~= nil
end

local function is_tile_complete_text(text)
    local lower = string.lower(tostring(text or ""))
    if lower == "" then return false end
    return string.find(lower, "complete", 1, true) ~= nil
        or string.find(lower, "claimed", 1, true) ~= nil
        or string.find(lower, "已领", 1, true) ~= nil
        or string.find(lower, "已完成", 1, true) ~= nil
        or string.find(lower, "완료", 1, true) ~= nil
end

local function is_attendance_grid_point_safe(x, y, w, h)
    if w <= 0 or h <= 0 then return false end
    local rx = x / w
    local ry = y / h
    -- Hard whitelist inside the 14-day stamp grid; strictly excludes Attendance Catch-up (y >= 0.77).
    return rx >= 0.11 and rx <= 0.64 and ry >= 0.50 and ry <= ATTENDANCE_SAFE_MAX_Y_RATIO
end

local function check_tile_lock_area(corner_roi)
    if type(Auto.find_regions_by_color) ~= "function" then
        return nil
    end
    local all_regs = Auto.find_regions_by_color(corner_roi, {
        min_area = 20,
        min_dist = 10,
        retry_screenshot = false,
        mask_fn = attendance_bright_mask,
    })
    if all_regs == nil then return nil end
    local org_regs = Auto.find_regions_by_color(corner_roi, {
        min_area = 20,
        min_dist = 10,
        retry_screenshot = false,
        mask_fn = attendance_orange_mask,
    })
    if org_regs == nil then return nil end
    return math.max(0, sum_region_area(all_regs) - sum_region_area(org_regs))
end

local function ocr_text_in_crop(crop)
    if type(Auto.ocr_canvas) ~= "function" then return "" end
    local ok, res = pcall(Auto.ocr_canvas, { crop = crop, invert = false })
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
        return ""
    end
    if type(res) == "table" then
        return table.concat(res.txts or res, " ")
    elseif type(res) == "string" then
        return res
    end
    return ""
end

local function ocr_text_in_ratio(ratio)
    local h = tonumber(cfg_mod.cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    return ocr_text_in_crop({
        math.max(0, math.floor(w * ratio[1])),
        math.max(0, math.floor(h * ratio[2])),
        math.min(w, math.ceil(w * ratio[3])),
        math.min(h, math.ceil(h * ratio[4])),
    })
end

local function claim_free_attendance_tiles()
    if type(Auto.find_regions_by_color) ~= "function" then
        return 0, false
    end
    local h = tonumber(cfg_mod.cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local scale = h / 1080
    local lock_thresh = ATTENDANCE_LOCK_AREA_THRESHOLD * scale * scale
    local claimed = 0
    local tried_days = {}

    for _ = 1, ATTENDANCE_MAX_CLAIMS_PER_POPUP do
        if type(Auto.take_screenshot) == "function" then
            Auto.take_screenshot()
        end
        local clicked_any = false
        for r = 1, 2 do
            local ty0 = math.floor(h * ATTENDANCE_GRID_ROW_Y0[r])
            local cy = ty0 + math.floor(h * ATTENDANCE_TILE_HALF_H)
            for col = 1, 7 do
                local c = col - 1
                local day = (r - 1) * 7 + col
                local cx = math.floor(w * (ATTENDANCE_GRID_COL_X0 + c * ATTENDANCE_GRID_COL_STRIDE))
                if (not tried_days[day]) and is_attendance_grid_point_safe(cx, cy, w, h) then
                    local corner_roi = {
                        cx + math.floor(15 * scale),
                        ty0 + math.floor(4 * scale),
                        cx + math.floor(62 * scale),
                        ty0 + math.floor(52 * scale),
                    }
                    local lock_area = check_tile_lock_area(corner_roi)
                    if lock_area ~= nil and lock_area < lock_thresh then
                        local tile_crop = {
                            math.max(0, cx - math.floor(w * ATTENDANCE_TILE_HALF_W * 0.85)),
                            math.max(0, cy - math.floor(h * 0.030)),
                            math.min(w, cx + math.floor(w * ATTENDANCE_TILE_HALF_W * 0.85)),
                            math.min(h, cy + math.floor(h * 0.030)),
                        }
                        local tile_txt = ocr_text_in_crop(tile_crop)
                        if not is_tile_complete_text(tile_txt) then
                            tried_days[day] = true
                            log.info(string.format(
                                "活动签到: 点击免费未领格 第%d天 (%d,%d) lock_area=%.0f text='%s'",
                                day, cx, cy, lock_area, tile_txt
                            ))
                            Auto.mouse_click({ cx, cy })
                            Auto.sleep(0.6)
                            if type(Auto.take_screenshot) == "function" then
                                Auto.take_screenshot()
                            end
                            local center_txt = ocr_text_in_ratio(ATTENDANCE_CENTER_RATIO)
                            if is_paid_catchup_dialog_text(center_txt) then
                                log.warn("活动签到: 检测到付费狂气/补签弹窗，立即按 ESC 取消，绝不补签！ text='" .. tostring(center_txt) .. "'")
                                Auto.key_press("esc")
                                Auto.sleep(0.3)
                                Auto.key_press("esc")
                                Auto.sleep(0.3)
                                return claimed, true
                            end
                            if Auto.click_element("mirror/claim_reward/rewards_acquired_assets.png", { take_screenshot = false }) then
                                Auto.sleep(0.4)
                            else
                                Auto.mouse_click({ math.floor(w * 0.05), math.floor(h * 0.50) })
                                Auto.sleep(0.35)
                            end
                            claimed = claimed + 1
                            clicked_any = true
                            break
                        end
                    end
                end
            end
            if clicked_any then break end
        end
        if not clicked_any then break end
    end
    return claimed, false
end

local function is_attendance_popup_text(text)
    local lower = string.lower(tostring(text or ""))
    if lower == "" then return false end
    return string.find(lower, "attendance", 1, true) ~= nil
        or string.find(lower, "catch-up", 1, true) ~= nil
        or string.find(lower, "check event", 1, true) ~= nil
        or string.find(lower, "签到", 1, true) ~= nil
        or string.find(lower, "出席", 1, true) ~= nil
        or string.find(lower, "补签", 1, true) ~= nil
        or string.find(lower, "補簽", 1, true) ~= nil
        or string.find(lower, "출석", 1, true) ~= nil
end

local function dismiss_event_popup()
    if Auto.click_element("home/close_anniversary_event_assets.png") then
        return true
    end
    local matched = nil
    local header_txt = ocr_text_in_ratio(ATTENDANCE_HEADER_RATIO)
    if is_attendance_popup_text(header_txt) then
        matched = header_txt
    else
        local btn_txt = ocr_text_in_ratio(ATTENDANCE_BUTTON_RATIO)
        if is_attendance_popup_text(btn_txt) then
            matched = btn_txt
        end
    end
    if matched ~= nil then
        local claimed, aborted_paid = claim_free_attendance_tiles()
        if claimed > 0 or aborted_paid then
            log.info(string.format("活动签到处理完成: 领取=%d 拦截补签=%s", claimed, tostring(aborted_paid)))
        end
        local h = tonumber(cfg_mod.cfg.set_win_size) or 1080
        local w = math.floor(h * 16 / 9)
        local cx = math.floor(w * ATTENDANCE_CLOSE_RATIO[1])
        local cy = math.floor(h * ATTENDANCE_CLOSE_RATIO[2])
        log.info(string.format("检测到活动签到弹窗('%s')，点击右上角关闭按钮(%d,%d)", matched, cx, cy))
        Auto.mouse_click({ cx, cy })
        Auto.sleep(0.4)
        return true
    end
    return false
end

local function back_init_menu(allow_restart)
    if allow_restart == nil then allow_restart = true end
    local loop_count = LOOP_COUNT
    local recovery_started_at = monotonic()
    local recovery_timeout = retry_mod.get_task_stall_timeout()
    Auto.set_model("clam")
    while true do
        loop_count = math.max(0, loop_count - 1)
        update_model_for_retry(loop_count, 20, 10)
        repeat
            if monotonic() - recovery_started_at >= recovery_timeout then
                if not allow_restart then
                    log.warn("无法返回主界面，本次调用禁用内部重启，返回失败")
                    return false
                end
                log.error("返回主界面等待超过" .. tostring(recovery_timeout) .. "秒，尝试重启游戏")
                retry_mod.kill_game()
                retry_mod.restart_game()
                recovery_started_at = monotonic()
                loop_count = LOOP_COUNT
                Auto.set_model("clam")
                Auto.sleep(1)
                break
            end
            if retry_mod.ensure_simulator_game_started() then
                recovery_started_at = monotonic()
                break
            end
            if retry_mod.retry() == false then
                return false
            end
            if dismiss_event_popup() then
                break
            end
            if Auto.click_element("home/window_assets.png") and Auto.find_element("home/mail_assets.png", { model = "normal" }) then
                return true
            end
            if Auto.find_element("base/notification_close_assets.png") then
                retry_mod.kill_game()
                if time.get_day_of_week() == 4 then
                    local now_time = time.now()
                    local today_10am = time.replace_time(now_time, 10, 0, 0)
                    local today_12pm = time.replace_time(now_time, 12, 0, 0)
                    if today_10am <= now_time and now_time <= today_12pm then
                        local total_seconds = math.floor(today_12pm - now_time)
                        log.info("当前时间为Limbus周常维护时间，距离正常维护时间结束还有" .. tostring(total_seconds) .. "秒，脚本程序将暂停同样时间")
                        Auto.sleep(total_seconds)
                    end
                end
                if not allow_restart then
                    log.warn("检测到维护提示且本次调用禁用内部重启，返回失败")
                    return false
                end
                retry_mod.restart_game()
                recovery_started_at = monotonic()
                loop_count = LOOP_COUNT
                break
            end
            if Auto.click_element("mirror/road_in_mir/towindow&forfeit_confirm_assets.png")
                or Auto.click_element("mirror/road_in_mir/to_window_assets.png", { threshold = 0.75 })
            then
                break
            end
            if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
                Auto.click_element("mirror/road_in_mir/setting_assets.png")
                break
            end
            if Auto.find_element("mirror/road_in_mir/select_encounter_reward_card_assets.png") then
                if reward_card_handler ~= nil then
                    reward_card_handler()
                else
                    log.warn("检测到奖励卡界面，但未注册 reward_card 处理器")
                end
            end
            if Auto.click_element("scenes/story_skip_confirm_assets.png")
                or Auto.click_element("scenes/story_skip_assets.png")
                or Auto.click_element("scenes/story_meun_assets.png")
            then
                break
            end
            if Auto.find_element("base/waiting_assets.png") or Auto.find_element("base/waiting_2_assets.png") then
                recovery_started_at = monotonic()
                break
            end
            if Auto.click_element("home/back_assets.png") or Auto.click_element("home/back2_assets.png") then
                break
            end
            if Auto.click_element("battle/setting_assets.png") then
                Auto.sleep(1)
                Auto.click_element("battle/give_up_assets.png", { take_screenshot = true })
                Auto.click_element("battle/normal_give_up_assets.png")
                break
            end
            if Auto.find_element("base/clear_all_caches_assets.png", { model = "clam" }) then
                if Auto.click_element("base/update_confirm_assets.png") then
                    recovery_started_at = monotonic()
                else
                    retry_mod.click_title_screen_safely()
                    loop_count = LOOP_COUNT
                end
                break
            end
            if Auto.click_element("base/only_option_assets.png", { model = "clam" }) then
                break
            end
            Auto.mouse_click_blank({ times = 1 })
            auto_mod.key_press("esc")
        until true
    end
end

retry_mod.set_recovery_handler(back_init_menu)

M.update_model_for_retry = update_model_for_retry
M.LOOP_COUNT = LOOP_COUNT
M.ATTENDANCE_CLOSE_RATIO = ATTENDANCE_CLOSE_RATIO
M.is_attendance_popup_text = is_attendance_popup_text
M.is_paid_catchup_dialog_text = is_paid_catchup_dialog_text
M.is_attendance_grid_point_safe = is_attendance_grid_point_safe
M.claim_free_attendance_tiles = claim_free_attendance_tiles
M.dismiss_event_popup = dismiss_event_popup
M.set_reward_card_handler = set_reward_card_handler
M.back_init_menu = back_init_menu

return M
