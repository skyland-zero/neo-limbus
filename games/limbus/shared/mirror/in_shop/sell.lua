-- in_shop/sell.lua: Shop:sell_gifts.
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg = require("shared.runtime.limbus_cfg").cfg
local K = require("shared.mirror.mirror_const")
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local RestartGame = core.RestartGame
local is_enabled = core.is_enabled

function Shop:sell_gifts()
    local scale = cfg.set_win_size / 1440

    local function protect_coordinates(my_gift, coordinates, threshold)
        -- 将需要保护的坐标移除出列表
        if threshold == nil then threshold = 50 end
        if math.abs(my_gift[1] - coordinates[1]) <= threshold * scale
            and math.abs(my_gift[2] - coordinates[2]) <= threshold * scale then
            return true
        end
        return false
    end

    local list_block = false
    local system_sell = true
    local sell_chance = 20
    local confirm_retries = 0
    local second = nil
    Auto.set_model("clam")
    log.debug("开始执行饰品出售模块")

    local function loop_iteration()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        local gift_sell = false

        if retry_mod.retry() == false then
            error(RestartGame, 0)
        end

        if is_enabled(self.second_system) and is_enabled(self.second_system_action[1]) and second == nil then
            local protect_gift = Auto.find_element(
                "mirror/shop/level_IV_gifts/" .. self.second_system_select .. "_level_IV.png"
            )
            if protect_gift then
                second = protect_gift
            end
        end

        if Auto.click_element("mirror/shop/sell_gift_assets.png") then
            return "continue"
        end

        if Auto.click_element("mirror/shop/sell_gift_confirm_assets.png", { model = "clam" }) then
            confirm_retries = confirm_retries + 1
            if confirm_retries > 5 then
                log.warning("出售确认按钮连续点击未生效，退出出售模块")
                return "break"
            end
            Auto.sleep(0.25)
            return "continue"
        end
        confirm_retries = 0

        if system_sell then
            local prot = self:get_protected_gift_names(self.current_floor)
            for _, sell_system in ipairs(self.shop_sell_list) do
                local my_sell_system = "mirror/shop/enhance_gifts/" .. sell_system .. ".png"
                local sell_gift = Auto.find_element(my_sell_system)
                if sell_gift then
                    local protected = false
                    if second ~= nil and protect_coordinates(sell_gift, second) then
                        protected = true
                    else
                        Auto.mouse_click({ sell_gift[1], sell_gift[2] })
                        Auto.sleep(tonumber(cfg.mouse_action_interval) or 0.18)
                        if (#prot.zh > 0 or #prot.en > 0) and Auto.find_language_text(prot.zh, prot.en) then
                            protected = true
                            log.info("[shop:protect] 跳过出售路线目标饰品: " .. tostring(sell_system))
                            Auto.mouse_click_blank({ times = 1 })
                        end
                    end
                    if not protected then
                        Auto.click_element(
                            "mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png",
                            { model = "normal" }
                        )
                        Auto.sleep(0.25)
                        if retry_mod.retry() == false then
                            error(RestartGame, 0)
                        end
                        gift_sell = true
                        sell_chance = sell_chance - 1
                        break
                    end
                end
            end
        end

        if gift_sell then
            if sell_chance < 0 then
                return "return"
            end
            return "continue"
        end

        if list_block == false and Auto.find_element("mirror/shop/gifts_list_block.png") then
            local block_position = Auto.find_element("mirror/shop/gifts_list_block.png")
            Auto.mouse_drag({ block_position[1], block_position[2] }, { drag_time = 1, dy = 500 })
            list_block = true
            second = nil
            return "continue"
        end

        system_sell = false

        for _, commodity in ipairs(K.must_be_abandoned) do
            if Auto.click_element(commodity) then
                Auto.click_element(
                    "mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png",
                    { model = "normal" }
                )
                Auto.sleep(0.25)
                gift_sell = true
                sell_chance = sell_chance - 1
                break
            end
        end

        if gift_sell then
            if sell_chance < 0 then
                return "return"
            end
            return "continue"
        end

        Auto.mouse_click_blank({ times = 1 })
        Auto.sleep(0.25)
        return "break"
    end

    while true do
        local action = loop_iteration()
        if action == "break" then
            break
        elseif action == "return" then
            return
        end
    end
end
