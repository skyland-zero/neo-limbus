-- battle_parts/to_battle.lua: enter-battle clicking and wait-for-battle-start helpers.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local team_formation = require("shared.team.team_formation")

local M = {}

local function to_battle()
    local loop_count = 15
    Auto.set_model("clam")
    local click = false
    while true do
        -- 自动截图
        if Auto.take_screenshot() ~= nil then
            if click and (
                Auto.find_element("battle/normal_to_battle_assets.png")
                or Auto.find_element("battle/chaim_to_battle_assets.png")
            ) then
                click = false
                team_formation.deal_with_spills()
            end
            if Auto.click_element("battle/normal_to_battle_assets.png") then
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
            Auto.sleep(0.5)
        end
    end
end

M.to_battle = to_battle
M.wait_battle_start = wait_battle_start

util.register("shared.battle.battle_parts.to_battle", M)
return M
