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
    self.current_floor = tonumber(layer) or 1
    local shop_t0 = Auto.wall_s()
    local phase_times = {}
    local shop_ignored = layer >= 1 and layer <= 5 and is_enabled(self.ignore_shop[layer])
    if (not shop_ignored) and self.route_id and self.route_id ~= "" then
        local prot = self:get_protected_gift_names(self.current_floor)
        local recs = self:get_active_fusion_recipes(self.current_floor)
        if #prot.raw > 0 or #recs > 0 then
            log.info(string.format(
                "[shop F%s] 路线=%s 保护目标饰品=%d 激活合成配方=%d",
                tostring(layer), tostring(self.route_id), #prot.raw, #recs
            ))
        end
    end

    local function run_phase(name, fn)
        local t0 = Auto.wall_s()
        local ok_p, res_p = pcall(fn)
        local dt = Auto.wall_s() - t0
        phase_times[#phase_times + 1] = string.format("%s=%.1fs", name, dt)
        if not ok_p then
            if util.is_cancel(res_p) then error(res_p, 0) end
            log.warning(string.format("[shop F%s] 阶段 %s 异常(%.1fs): %s", tostring(layer), name, dt, tostring(res_p)))
            error(res_p, 0)
        end
        log.info(string.format("[shop F%s] 阶段 %s 完成 (%.1fs)", tostring(layer), name, dt))
        return res_p
    end

    local function dump_shop_debug(tag)
        if type(Auto.save_debug_crop) == "function" then
            local p = Auto.save_debug_crop(tag, nil)
            if p then
                log.info(string.format("[shop F%s] 已保存诊断图: %s", tostring(layer), tostring(p)))
            end
        end
    end

    local function ensure_shop_home()
        Auto.set_model("clam")
        if Auto.find_element("mirror/shop/shop_coins_assets.png") then
            return
        end
        Auto.mouse_click_blank({ times = 1 })
        if not Auto.click_element("mirror/shop/return_assets.png") then
            Auto.click_element("mirror/shop/heal_sinner/heal_sinner_return_assets.png")
        end
        Auto.sleep(0.25)
    end

    local function first_step()
        Auto.set_model("clam")
        if layer >= 1 and layer <= 5 and is_enabled(self.ignore_shop[layer]) then
            log.info("第" .. tostring(layer) .. "楼层商店被忽略")
            return false
        end
        if Auto.take_screenshot() == nil then
            return true
        end

        ensure_shop_home()

        if is_enabled(self.skill_replacement) and not skill then
            run_phase("skill", function() self:replacement_skill() end)
            skill = true
            return true
        end
        if not heal then
            heal = true
            if not is_enabled(self.do_not_heal) then
                run_phase("heal", function() self:heal_sinner() end)
                return true
            end
        end
        if not sell then
            sell = true
            if not is_enabled(self.do_not_sell) then
                if not self.fuse_switch then
                    run_phase("sell", function() self:sell_gifts() end)
                end
                return true
            end
        end
        if not buy then
            buy = true
            if not is_enabled(self.do_not_buy) then
                run_phase("buy", function() self:buy_gifts() end)
                return true
            end
        end
        if not fuse then
            fuse = true
            if not is_enabled(self.do_not_fuse) then
                if self.fuse_switch then
                    run_phase("fuse", function() self:fuse_gift() end)
                end
                return true
            end
        end
        if not enhance then
            enhance = true
            if not is_enabled(self.do_not_enhance)
                and not (self.fuse_aggressive_switch and self.aggressive_also_enhance == false)
            then
                run_phase("enhance", function() self:enhance_gifts() end)
                return true
            end
        end
        return false
    end

    local ok, err = pcall(function()
        local ready_tries = 18
        while ready_tries > 0 do
            if Auto.take_screenshot() ~= nil then
                if Auto.find_element("mirror/shop/shop_coins_assets.png")
                    or Auto.find_element("mirror/shop/heal_sinner/heal_sinner_return_assets.png")
                    or Auto.find_element("mirror/shop/return_assets.png")
                then
                    break
                end
            end
            ready_tries = ready_tries - 1
        end
        if ready_tries <= 0 then
            log.warning(string.format("[shop F%s] 等待商店界面就绪超时", tostring(layer)))
            dump_shop_debug("shop_ready_timeout")
        end

        while first_step() do end

        if not Auto.find_element("mirror/shop/shop_coins_assets.png") then
            Auto.mouse_click_blank({ times = 1 })
        end
        local loop_count = 35
        local leave_t0 = Auto.wall_s()
        Auto.set_model("clam")

        local function leave_step()
            if Auto.take_screenshot() == nil then return true end
            if retry_mod.retry() == false then error(RestartGame, 0) end
            if Auto.find_element("mirror/road_in_mir/legend_assets.png") then return false end
            if Auto.click_element("mirror/shop/leave_shop_confirm_assets.png") then return true end
            if Auto.click_element("mirror/shop/leave_assets.png") then
                Auto.sleep(0.35)
                return true
            end
            if Auto.click_element("mirror/shop/heal_sinner/heal_sinner_return_assets.png") then
                return true
            end
            loop_count = loop_count - 1
            if loop_count == 25 then
                log.warning(string.format("[shop F%s] 离店重试超过10次，切换 normal 识别模式", tostring(layer)))
                Auto.set_model("normal")
            elseif loop_count < 25 then
                Auto.set_model("normal")
            end
            if loop_count == 12 then
                log.warning(string.format("[shop F%s] 离店重试超过23次，保存诊断图并切换 aggressive", tostring(layer)))
                dump_shop_debug("shop_leave_stuck")
                Auto.set_model("aggressive")
                Auto.mouse_click_blank({ times = 2 })
            elseif loop_count < 12 then
                Auto.set_model("aggressive")
                Auto.mouse_click_blank({ times = 2 })
            end
            if loop_count < 0 then
                log.error("无法退出商店,尝试回到初始界面")
                dump_shop_debug("shop_leave_fail")
                back_init_menu_mod.back_init_menu()
                return false
            end
            return true
        end

        while leave_step() do end
        if #phase_times > 0 then
            phase_times[#phase_times + 1] = string.format("leave=%.1fs", Auto.wall_s() - leave_t0)
            log.info(string.format(
                "[shop F%s] 汇总(%.1fs): %s",
                tostring(layer), Auto.wall_s() - shop_t0, table.concat(phase_times, " ")
            ))
        end
    end)

    if not ok then
        if err == RestartGame then
            log.error("执行商店操作期间出现错误，尝试重启游戏")
            return
        end
        error(err, 0)
    end
end
