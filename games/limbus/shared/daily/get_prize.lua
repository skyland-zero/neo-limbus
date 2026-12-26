-- get_prize.lua: claim pass missions / pass rewards / mailbox rewards (native rewrite of
-- tasks/daily/get_prize).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local path_manager = auto_mod.path_manager
local util = require("shared.runtime.limbus_util")
local retry_mod = require("shared.system.retry")

local M = {}

-- 徽章区域以 2560×1440 为基准，随截图尺寸缩放。
local PASS_DAILY_DOT_ROI = { 520, 365, 615, 440 }
local PASS_WEEKLY_DOT_ROI = { 520, 650, 615, 735 }
local PASS_SEASONAL_DOT_ROI = { 520, 935, 615, 1020 }
local MAIL_DOT_ROI = { 2245, 155, 2340, 220 }
local REWARD_DOT_MIN_AREA = 500
local PASS_MISSION_PAGE_HEIGHT = 5 * 174

local function with_task_log(task_name, fn)
    log.info("开始执行 " .. task_name)
    local ok, result = pcall(fn)
    if not ok then
        error(result, 0)
    end
    log.info("结束执行 " .. task_name)
    return result
end

-- Upstream: max(start_time, auto.get_restore_time() or start_time)
local function update_start_time(start_time)
    local restore_time = Auto.get_restore_time()
    if restore_time ~= nil and restore_time ~= false and restore_time ~= 0 then
        if restore_time > start_time then
            return restore_time
        end
    end
    return start_time
end

local function current_theme_is_dark()
    if path_manager.current_theme == "dark" then
        return true
    end
    if type(path_manager.get_current_theme) == "function" then
        return path_manager.get_current_theme() == "dark"
    end
    return false
end

local function reward_red_dot_mask(roi_rgb)
    -- Bridge spec consumed by Auto.find_regions_by_color (upstream computes the mask from ROI RGB).
    return { r_min = 110, rg_diff_min = 100, g_max = 30, b_max = 30, close_size = 3, close_iter = 2 }
end

local function _claim_pass_missions(start_time)
    -- 领取通行证经验
    while true do
        start_time = update_start_time(start_time)
        if retry_mod.check_times(start_time) then
            log.error("等待通行证任务截图超时")
            return false
        end
        if Auto.take_screenshot() ~= nil then
            break
        end
    end
    local positions = Auto.find_element("pass/pass_coin.png", { find_type = "image_with_multiple_targets" }) or {}
    local sorted_positions = util.sorted(positions, function(position)
        return position[2]
    end, false)
    for _, position in ipairs(sorted_positions) do
        Auto.mouse_click({ position[1], position[2] })
    end
    return retry_mod.retry() ~= false
end

local function _scroll_pass_missions()
    -- 向上拖动五张卡片的距离，进入赛季第二页。
    local scale = (tonumber(Auto.screen_img().height) or 1080) / 1440
    Auto.mouse_swipe_for_scroll({ util.round(1000 * scale), util.round(1200 * scale) }, {
        dy = -util.round(PASS_MISSION_PAGE_HEIGHT * scale),
    })
    Auto.sleep(0.5)
end

local is_enabled = util.is_enabled

local function parse_pass_prize_args(opts)
    local req = opts or {}
    local claim_missions = true
    local claim_rewards = true
    if req.claim_missions ~= nil then
        claim_missions = is_enabled(req.claim_missions)
    end
    if req.claim_rewards ~= nil then
        claim_rewards = is_enabled(req.claim_rewards)
    end
    return claim_missions, claim_rewards
end

local function get_pass_prize(opts)
    local claim_missions, claim_rewards = parse_pass_prize_args(opts)
    return with_task_log("收取任务及通行证奖励", function()
        if not (claim_missions or claim_rewards) then
            return true
        end
        Auto.set_model("clam")
        local season_position = Auto.get_template_position("home/season_assets.png", "center")
        local start_time = Auto.wall_s()
        while true do
            start_time = update_start_time(start_time)
            if retry_mod.check_times(start_time) then
                log.error("无法收取任务奖励：进入任务页面超时")
                return false
            end
            if Auto.take_screenshot() ~= nil then
                if Auto.find_element("pass/daily_assets.png") or Auto.find_element("pass/daily2_assets.png") then
                    break
                end
                if not Auto.click_element("pass/pass_missions_assets.png") then
                    if Auto.find_element("home/mail_assets.png", { model = "normal" }) then
                        if season_position == nil then
                            log.error("无法收取任务奖励：赛季入口模板没有有效坐标")
                            return false
                        end
                        Auto.mouse_click({ season_position[1], season_position[2] })
                    else
                        Auto.mouse_to_blank()
                    end
                end
            end
        end

        if claim_missions then
            local tabs = {
                { name = "Daily", target = "pass/daily_assets.png", alternate = "pass/daily2_assets.png", roi = PASS_DAILY_DOT_ROI },
                { name = "Weekly", target = "pass/weekly_assets.png", alternate = "pass/weekly2_assets.png", roi = PASS_WEEKLY_DOT_ROI },
                { name = "Seasonal", target = "pass/seasonal_assets.png", alternate = "pass/seasonal2_assets.png", roi = PASS_SEASONAL_DOT_ROI },
            }
            for _, tab in ipairs(tabs) do
                local name = tab.name
                local target = tab.target
                local alternate = tab.alternate
                local tab_roi = tab.roi
                log.info("正在领取 " .. name .. " 任务奖励")
                start_time = Auto.wall_s()
                while true do
                    start_time = update_start_time(start_time)
                    if retry_mod.check_times(start_time) then
                        log.error("无法收取 " .. name .. " 任务奖励：领取超时")
                        return false
                    end
                    local tab_dots = Auto.find_regions_by_color(tab_roi, {
                        mask_fn = reward_red_dot_mask,
                        min_area = REWARD_DOT_MIN_AREA,
                        min_dist = 80,
                    })
                    if tab_dots ~= nil then
                        if #tab_dots == 0 then
                            break
                        end
                        local ok = true
                        if name == "Seasonal" then
                            if not (Auto.click_element("pass/weekly_assets.png")
                                or Auto.click_element("pass/weekly2_assets.png"))
                            then
                                ok = false
                            end
                        end
                        if ok and not (Auto.click_element(target) or Auto.click_element(alternate)) then
                            ok = false
                        end
                        if ok then
                            if not _claim_pass_missions(start_time) then
                                return false
                            end
                            if name == "Seasonal" then
                                _scroll_pass_missions()
                                if not _claim_pass_missions(start_time) then
                                    return false
                                end
                            end
                        end
                    end
                end
            end
        end

        if not claim_rewards then
            return true
        end

        log.info("正在领取通行证奖励")
        start_time = Auto.wall_s()
        while true do
            start_time = update_start_time(start_time)
            if retry_mod.check_times(start_time) then
                log.error("无法收取通行证奖励：进入奖励页面超时")
                return false
            end
            if Auto.take_screenshot() ~= nil then
                if Auto.click_element("pass/battle_pass_assets.png") then
                    break
                end
            end
        end
        Auto.sleep(0.5)
        if retry_mod.retry() == false then
            return false
        end
        if Auto.click_element("pass/claim_all_assets.png") then
            if Auto.click_element("mirror/claim_reward/rewards_acquired_assets.png", {
                model = "normal",
                take_screenshot = true,
                max_retries = 5,
                offset = false,
            }) then
                return true
            end
            log.error("无法确认领取通行证奖励")
            return false
        end
        log.info("暂无可领取的通行证奖励")
        return true
    end)
end

local function _mail_close_position()
    return Auto.find_element("mail/close_assets.png", { model = "normal", threshold = 0.7 })
end

local function _close_mailbox()
    local close_position = _mail_close_position()
    if not close_position and current_theme_is_dark() then
        -- 仅在已确认进入邮箱后使用。深色主题按钮反色，但位置与默认主题相同。
        close_position = Auto.get_template_position("mail/close_assets.png", "center")
    end
    if not close_position then
        log.error("无法定位邮箱关闭按钮")
        return false
    end
    return Auto.mouse_action_with_pos(close_position, { offset = false })
end

local function get_mail_prize()
    return with_task_log("收取邮件奖励", function()
        Auto.set_model("clam")
        local start_time = Auto.wall_s()
        local entry_checked = false
        local close_seen = false
        while true do
            start_time = update_start_time(start_time)
            if retry_mod.check_times(start_time) then
                log.error("无法收取邮件奖励：领取超时")
                return false
            end
            if retry_mod.retry() == false then
                return false
            end

            local skip_rest = false
            if not entry_checked then
                -- 颜色识别后保留同一帧的灰度图，避免跨帧判断红标和邮箱入口。
                local mail_dots = Auto.find_regions_by_color(MAIL_DOT_ROI, {
                    mask_fn = reward_red_dot_mask,
                    min_area = REWARD_DOT_MIN_AREA,
                    retry_screenshot = false,
                })
                if mail_dots == nil then
                    skip_rest = true
                else
                    local mail_position = Auto.find_element("home/mail_assets.png", { model = "normal" })
                    local mailbox_open = _mail_close_position() or Auto.find_element("mail/claim_all_assets.png")
                    if not (mail_position or mailbox_open) then
                        skip_rest = true
                    elseif #mail_dots == 0 then
                        log.info("邮箱无红色提示，跳过邮件领取")
                        return true
                    else
                        entry_checked = true
                        if not mailbox_open then
                            if not Auto.mouse_action_with_pos(mail_position, { offset = false }) then
                                return false
                            end
                            skip_rest = true
                        end
                    end
                end
            end

            -- 邮箱弹窗下仍可能识别到信封；点击过入口后只处理弹窗，不再点击入口。
            if not skip_rest then
                if Auto.click_element("mail/claim_all_assets.png") then
                    Auto.sleep(3)
                    if retry_mod.retry() == false then
                        return false
                    end
                    break
                end
                local close_position = _mail_close_position()
                if close_position then
                    -- 加载时关闭按钮可能先出现，连续两帧没有全部领取按钮才退出。
                    if not close_seen then
                        close_seen = true
                    else
                        log.info("邮箱已打开，未识别到全部领取按钮")
                        return Auto.mouse_action_with_pos(close_position, { offset = false })
                    end
                else
                    close_seen = false
                    Auto.mouse_to_blank()
                end
            end
        end

        if Auto.click_element("mail/get_mail_prize_confirm.png") and retry_mod.retry() == false then
            return false
        end
        return _close_mailbox()
    end)
end

M.PASS_DAILY_DOT_ROI = PASS_DAILY_DOT_ROI
M.PASS_WEEKLY_DOT_ROI = PASS_WEEKLY_DOT_ROI
M.PASS_SEASONAL_DOT_ROI = PASS_SEASONAL_DOT_ROI
M.MAIL_DOT_ROI = MAIL_DOT_ROI
M.REWARD_DOT_MIN_AREA = REWARD_DOT_MIN_AREA
M.PASS_MISSION_PAGE_HEIGHT = PASS_MISSION_PAGE_HEIGHT
M.reward_red_dot_mask = reward_red_dot_mask
M._claim_pass_missions = _claim_pass_missions
M._scroll_pass_missions = _scroll_pass_missions
M.get_pass_prize = get_pass_prize
M._mail_close_position = _mail_close_position
M._close_mailbox = _close_mailbox
M.get_mail_prize = get_mail_prize

util.register("shared.daily.get_prize", M)
return M
