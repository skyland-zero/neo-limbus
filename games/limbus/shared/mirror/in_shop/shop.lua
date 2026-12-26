-- in_shop/shop.lua: Shop:in_shop main shop flow (RestartGame handling + leave loop).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local back_init_menu_mod = require("shared.system.back_init_menu")
local Shop = core.Shop
local RestartGame = core.RestartGame
local is_enabled = core.is_enabled

function Shop:in_shop(layer)
    local heal, sell, buy, fuse, enhance, skill = false, false, false, false, false, false

    local function first_step()
        if layer >= 1 and layer <= 5 and is_enabled(self.ignore_shop[layer]) then
            log.info("第" .. tostring(layer) .. "楼层商店被忽略")
            return false
        end
        if Auto.take_screenshot() == nil then
            return true
        end

        Auto.mouse_click_blank({ times = 3 })
        Auto.click_element("mirror/shop/return_assets.png")
        Auto.sleep(1)

        if is_enabled(self.skill_replacement) and not skill then
            self:replacement_skill()
            skill = true
            return true
        end
        if not heal then
            heal = true
            if not is_enabled(self.do_not_heal) then
                self:heal_sinner()
                return true
            end
        end
        if not sell then
            sell = true
            if not is_enabled(self.do_not_sell) then
                if not self.fuse_switch then
                    self:sell_gifts()
                end
                return true
            end
        end
        if not buy then
            buy = true
            if not is_enabled(self.do_not_buy) then
                self:buy_gifts()
                return true
            end
        end
        if not fuse then
            fuse = true
            if not is_enabled(self.do_not_fuse) then
                if self.fuse_switch then
                    self:fuse_gift()
                end
                return true
            end
        end
        if not enhance then
            enhance = true
            if not is_enabled(self.do_not_enhance)
                and not (self.fuse_aggressive_switch and self.aggressive_also_enhance == false)
            then
                self:enhance_gifts()
                return true
            end
        end
        return false
    end

    local ok, err = pcall(function()
        while first_step() do end

        Auto.mouse_click_blank({ times = 3 })
        local loop_count = 30
        Auto.set_model("clam")

        local function leave_step()
            if Auto.take_screenshot() == nil then return true end
            if retry_mod.retry() == false then error(RestartGame, 0) end
            if Auto.find_element("mirror/road_in_mir/legend_assets.png") then return false end
            if Auto.click_element("mirror/shop/leave_shop_confirm_assets.png") then return true end
            if Auto.click_element("mirror/shop/leave_assets.png") then
                Auto.sleep(1)
                return true
            end
            if Auto.click_element("mirror/shop/heal_sinner/heal_sinner_return_assets.png") then
                return true
            end
            loop_count = loop_count - 1
            if loop_count < 20 then Auto.set_model("normal") end
            if loop_count < 10 then
                Auto.set_model("aggressive")
                Auto.mouse_click_blank({ times = 3 })
            end
            if loop_count < 0 then
                log.error("无法退出商店,尝试回到初始界面")
                back_init_menu_mod.back_init_menu()
                return false
            end
            return true
        end

        while leave_step() do end
    end)

    if not ok then
        if err == RestartGame then
            log.error("执行商店操作期间出现错误，尝试重启游戏")
            return
        end
        error(err, 0)
    end
end
