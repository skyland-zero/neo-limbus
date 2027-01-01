-- reward_card.lua: claim mirror dungeon reward cards.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")

local M = {}

local reward_card_model = {
    { "gain_starlight", "gain_ego", "gain_cost", "gain_cost_and_ego", "gain_ego_resource" },
    { "gain_starlight", "gain_cost", "gain_ego", "gain_cost_and_ego", "gain_ego_resource" },
    { "gain_cost", "gain_ego", "gain_cost_and_ego", "gain_ego_resource", "gain_starlight" },
    { "gain_ego", "gain_cost", "gain_cost_and_ego", "gain_ego_resource", "gain_starlight" },
}
local _CLAIM_RETRY_DELAY = 3.0

local function save_reward_debug(tag)
    if type(Auto.save_debug_crop) ~= "function" then return end
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local ok, path = pcall(Auto.save_debug_crop, tag, { 0, 0, w, h })
    if not ok then
        if util.is_cancel(path) then error(path, 0) end
        return
    end
    if path then
        log.info("奖励卡诊断截图已保存: " .. tostring(path))
    end
end

local function get_reward_card(model)
    if model == nil then model = 0 end
    local card_t0 = Auto.wall_s()
    local retries = 0
    local retry_debug_saved = false
    local loop_count = 40
    local claim_retry_at = 0.0
    local state = "select_reward"
    local last_card = ""
    -- @debug-begin
    local dbg_enter_saved = false
    -- @debug-end
    Auto.set_model("clam")
    local reward_card = reward_card_model[model + 1] or reward_card_model[1]

    -- Returns true/false when finished, nil to continue polling.
    local function loop_step()
        if Auto.take_screenshot() == nil then
            return nil
        end
        -- @debug-begin
        if not dbg_enter_saved and type(Auto.debug_capture) == "function" then
            dbg_enter_saved = true
            Auto.debug_capture("gift", "reward_card_enter", nil, { model = model }, nil)
        end
        -- @debug-end
        if not (state == "wait_result" and Auto.now_s() < claim_retry_at) then
            Auto.mouse_to_blank()
        end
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
        if state == "claim_reward" or (state == "select_reward" and loop_count < 28) then
            local confirm_position = Auto.find_element("mirror/get_reward_card/get_reward_card_confirm_assets.png", { threshold = 0.72, model = "clam" })
            if confirm_position then
                Auto.mouse_click({ confirm_position[1], confirm_position[2] })
                claim_retry_at = Auto.now_s() + _CLAIM_RETRY_DELAY
                state = "wait_result"
                log.debug("已点击奖励卡领取按钮，等待页面切换")
                return nil
            end
        elseif state == "wait_result" then
            local confirm_position = Auto.find_element("mirror/get_reward_card/get_reward_card_confirm_assets.png", { threshold = 0.72, model = "clam" })
            if confirm_position and Auto.now_s() >= claim_retry_at then
                if not retry_debug_saved and retries == 1 then
                    retry_debug_saved = true
                    save_reward_debug("reward_card_retry_2")
                end
                Auto.mouse_click({ confirm_position[1], confirm_position[2] })
                claim_retry_at = Auto.now_s() + _CLAIM_RETRY_DELAY
                retries = retries + 1
                log.debug("奖励卡领取按钮仍在原位置，重新点击")
                return nil
            end
        end
        if state == "select_reward" then
            for _, card in ipairs(reward_card) do
                if Auto.click_element("mirror/get_reward_card/" .. card .. ".png") then
                    last_card = card
                    state = "claim_reward"
                    Auto.sleep(0.25)
                    return nil
                end
            end
            if loop_count < 16 then
                for _, card in ipairs(reward_card) do
                    if Auto.click_element("mirror/get_reward_card/" .. card .. ".png", { threshold = 0.70, model = "normal" }) then
                        last_card = card
                        state = "claim_reward"
                        Auto.sleep(0.25)
                        return nil
                    end
                end
            end
        end
        if retry_mod.retry() == false then
            return false
        end
        if not (state == "wait_result" and Auto.now_s() < claim_retry_at) then
            loop_count = loop_count - 1
        end
        if loop_count < 24 then
            Auto.set_model("normal")
        end
        if loop_count < 12 then
            Auto.set_model("aggressive")
        end
        if loop_count < 0 then
            log.error(string.format("无法获取奖励卡 (state=%s last_card=%s)", tostring(state), tostring(last_card)))
            save_reward_debug("reward_card_timeout")
            return false
        end
        return nil
    end

    while true do
        local r = loop_step()
        if r ~= nil then
            log.info(string.format(
                "[reward_card] res=%s card='%s' model=%s state=%s retries=%d dt=%.2fs",
                r and "ok" or "fail", tostring(last_card), tostring(model), tostring(state), retries, Auto.wall_s() - card_t0
            ))
            return r
        end
    end
end

back_init_menu_mod.set_reward_card_handler(get_reward_card)

M.reward_card_model = reward_card_model
M._CLAIM_RETRY_DELAY = _CLAIM_RETRY_DELAY
M.get_reward_card = get_reward_card

return M
