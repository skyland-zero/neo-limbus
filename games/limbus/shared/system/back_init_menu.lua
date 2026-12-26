-- back_init_menu.lua: recover to the home screen from any game state.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local time = require("shared.runtime.limbus_time")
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
            if Auto.click_element("home/close_anniversary_event_assets.png") then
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
M.set_reward_card_handler = set_reward_card_handler
M.back_init_menu = back_init_menu

return M
