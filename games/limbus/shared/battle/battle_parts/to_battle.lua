-- battle_parts/to_battle.lua: enter-battle clicking and wait-for-battle-start helpers.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local team_formation = require("shared.team.team_formation")

local M = {}

local function frame_size()
    local h = tonumber(cfg.set_win_size)
    local img = Auto.screen_img()
    if not h or h <= 0 then
        h = (img and tonumber(img.height)) or 1080
    end
    local w = (img and tonumber(img.width)) or 0
    if w <= 0 then
        w = math.floor(h * 16 / 9)
    end
    return w, h
end

local function is_underleveled_battle_popup(text)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    if string.find(raw, "低于推荐配置", 1, true)
        or string.find(raw, "关卡推荐等级", 1, true)
        or (string.find(raw, "当前平均等级", 1, true) and string.find(raw, "是否进行战斗", 1, true))
        or (string.find(raw, "面临艰难的战斗", 1, true) and string.find(raw, "战斗", 1, true))
    then
        return true
    end
    if string.find(lower, "average level", 1, true)
        and (string.find(lower, "recommended", 1, true) or string.find(lower, "lower than", 1, true))
    then
        return true
    end
    return false
end
M.is_underleveled_battle_popup = is_underleveled_battle_popup

local function confirm_underleveled_battle_popup()
    local w, h = frame_size()
    local pop_crop = {
        util.to_int(w * 0.28),
        util.to_int(h * 0.28),
        util.to_int(w * 0.72),
        util.to_int(h * 0.60),
    }
    local items = Auto.get_text_from_screenshot(pop_crop, { only_text = true })
    if type(items) ~= "table" or #items == 0 then return false end
    local txt = table.concat(items, " ")
    if not is_underleveled_battle_popup(txt) then
        return false
    end
    local btn_crop = {
        util.to_int(w * 0.50),
        util.to_int(h * 0.62),
        util.to_int(w * 0.72),
        util.to_int(h * 0.74),
    }
    local enter_pt = Auto.find_language_text("进入", "enter", btn_crop)
    log.info("检测到编队平均等级低于推荐等级确认框，自动点击进入继续战斗")
    -- @debug-begin
    if type(Auto.debug_capture) == "function" then
        Auto.debug_capture("ocr", "ocr_need_low_lvl_enter", btn_crop, { slot = "low_lvl_enter" }, nil)
    end
    -- @debug-end
    Auto.mouse_click(enter_pt or { util.to_int(w * 0.602), util.to_int(h * 0.676) })
    Auto.sleep(1.5)
    return true
end
M.confirm_underleveled_battle_popup = confirm_underleveled_battle_popup

local function to_battle()
    local loop_count = 15
    Auto.set_model("clam")
    local click = false
    local confirmed_warning = false
    while true do
        -- 自动截图
        if Auto.take_screenshot() ~= nil then
            -- Handle low-level team warning modal BEFORE checking/re-clicking the dimmed 开始战斗 button.
            if confirm_underleveled_battle_popup() then
                click = true
                confirmed_warning = true
            elseif confirmed_warning then
                -- After confirming the warning modal, the scene transitions to battle loading.
                return true
            elseif click and (
                Auto.find_element("battle/normal_to_battle_assets.png")
                or Auto.find_element("battle/chaim_to_battle_assets.png")
            ) then
                click = false
                team_formation.deal_with_spills()
            elseif Auto.click_element("battle/normal_to_battle_assets.png") then
                click = true
                Auto.sleep(2)
            elseif Auto.click_element("battle/chaim_to_battle_assets.png") then
                click = true
                Auto.sleep(2)
            else
                loop_count = loop_count - 1
                if loop_count < 10 then
                    Auto.set_model("normal")
                    log.debug("识别模式切换到正常模式")
                end
                if loop_count < 5 then
                    Auto.set_model("aggressive")
                    log.debug("识别模式切换到激进模式")
                end
                if loop_count < 0 then
                    local msg = "超出最大尝试次数,未能进入战斗"
                    log.error(msg)
                    return false
                end
                if click then
                    break
                end
            end
        end
    end
end

local function wait_battle_start(on_battle_start)
    local BATTLE_START_IDLE_TIMEOUT = 5.0
    local BATTLE_START_TOTAL_TIMEOUT = 20.0

    local started = Auto.now_s()
    local last_progress = started
    while true do
        if Auto.take_screenshot() ~= nil then
            local now = Auto.now_s()
            if now - last_progress >= BATTLE_START_IDLE_TIMEOUT or now - started >= BATTLE_START_TOTAL_TIMEOUT then
                return false
            end

            if Auto.find_element("battle/more_information_assets.png")
                or Auto.find_element("battle/in_mirror_assets.png")
                or Auto.find_element("battle/turn_assets.png")
                or (Auto.find_element("battle/win_rate_card.png") and Auto.find_element("battle/gear_right.png")) then
                on_battle_start()
                return true
            end
            if Auto.click_element("battle/battle_finish_confirm_assets.png") then
                return true
            end
            if Auto.find_element("base/waiting_assets.png") or Auto.find_element("base/waiting_2_assets.png") then
                last_progress = now
            end
            Auto.sleep(0.25)
        end
    end
end

M.to_battle = to_battle
M.wait_battle_start = wait_battle_start

util.register("shared.battle.battle_parts.to_battle", M)
return M
