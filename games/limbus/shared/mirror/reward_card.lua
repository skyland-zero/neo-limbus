-- reward_card.lua: claim mirror dungeon reward cards.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")

local M = {}

local reward_card_model = {
    { "gain_starlight", "gain_ego", "gain_cost", "gain_cost_and_ego", "gain_ego_resource" },
    { "gain_starlight", "gain_cost", "gain_ego", "gain_cost_and_ego", "gain_ego_resource" },
    { "gain_cost", "gain_ego", "gain_cost_and_ego", "gain_ego_resource", "gain_starlight" },
    { "gain_ego", "gain_cost", "gain_cost_and_ego", "gain_ego_resource", "gain_starlight" },
}
local _CLAIM_RETRY_DELAY = 5.0

local function get_reward_card(model)
    if model == nil then model = 0 end
    local loop_count = 30
    local claim_retry_at = 0.0
    local state = "select_reward"
    Auto.set_model("clam")
    local reward_card = reward_card_model[model + 1]

    -- Returns true/false when finished, nil to continue polling.
    local function loop_step()
        if Auto.take_screenshot() == nil then
            return nil
        end
        Auto.mouse_to_blank()
        if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
            return true
        end
        if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png", { model = "clam" }) then
            log.debug("奖励卡领取后识别到EGO确认，领取流程结束")
            return true
        end
        if Auto.find_element("mirror/road_in_mir/acquire_ego_gift_card.png") then
            log.debug("奖励卡领取后进入饰品选择，交回镜牢主循环处理")
            return true
        end
        if Auto.click_element("mirror/get_reward_card/continue_choosing_assets.png", { model = "clam" }) then
            state = "select_reward"
            return nil
        end
        if state == "claim_reward" then
            local confirm_position = Auto.find_element("mirror/get_reward_card/get_reward_card_confirm_assets.png", { threshold = 0.75, model = "clam" })
            if confirm_position then
                Auto.mouse_click({ confirm_position[1], confirm_position[2] })
                claim_retry_at = Auto.now_s() + _CLAIM_RETRY_DELAY
                state = "wait_result"
                log.debug("已点击奖励卡领取按钮，等待页面切换")
                return nil
            end
        elseif state == "wait_result" then
            local confirm_position = Auto.find_element("mirror/get_reward_card/get_reward_card_confirm_assets.png", { threshold = 0.75, model = "clam" })
            if confirm_position and Auto.now_s() >= claim_retry_at then
                Auto.mouse_click({ confirm_position[1], confirm_position[2] })
                claim_retry_at = Auto.now_s() + _CLAIM_RETRY_DELAY
                log.debug("奖励卡领取按钮仍在原位置，重新点击")
                return nil
            end
        end
        if state == "select_reward" then
            for _, card in ipairs(reward_card) do
                if Auto.click_element("mirror/get_reward_card/" .. card .. ".png") then
                    state = "claim_reward"
                    return nil
                end
            end
        end
        if retry_mod.retry() == false then
            return false
        end
        loop_count = loop_count - 1
        if loop_count < 20 then
            Auto.set_model("normal")
        end
        if loop_count < 10 then
            Auto.set_model("aggressive")
        end
        if loop_count < 0 then
            log.error("无法获取奖励卡")
            return false
        end
        return nil
    end

    while true do
        local r = loop_step()
        if r ~= nil then return r end
    end
end

back_init_menu_mod.set_reward_card_handler(get_reward_card)

M.reward_card_model = reward_card_model
M._CLAIM_RETRY_DELAY = _CLAIM_RETRY_DELAY
M.get_reward_card = get_reward_card

return M
