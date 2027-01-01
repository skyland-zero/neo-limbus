-- in_shop/fuse_common.lua: Shop:enter_fuse, Shop:fuse_gift, Shop:after_fuse_IV.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local is_enabled = core.is_enabled

function Shop:enter_fuse(keyword_override)
    local loop_count = 20
    Auto.set_model("clam")
    Auto.mouse_to_blank()
    local target_kw = keyword_override
    if not target_kw or target_kw == "" then
        local use_second = self.fuse_IV
            and is_enabled(self.second_system)
            and not self.fuse_second_IV
            and is_enabled(self.second_system_action[1])
            and self.fuse_aggressive_switch
        target_kw = use_second and self.second_system_select or self.system
    end
    log.info("[shop:fuse] 进入合成界面 (sys=" .. tostring(target_kw) .. ")")
    while true do
        if Auto.take_screenshot() ~= nil then
            local kw_path = "mirror/shop/keyword/keyword_" .. target_kw .. ".png"
            if Auto.click_element(kw_path) then
                while Auto.take_screenshot() == nil do end
                if Auto.click_element("mirror/shop/fuse_gift_confirm_assets.png", { model = "normal" }) then
                    -- Do NOT check fuse_gift_confirm_assets.png directly to detect modal close:
                    -- it is the same tiny white checkmark as enhance_and_fuse_and_sell_confirm_assets.png
                    -- ("✓ 合成") right underneath (~19px apart), so checking it causes a false match
                    -- and re-clicks "✓ 合成" on empty slots ("至少需要2件E.G.O饰品").
                    local c_t0 = Auto.now_s()
                    local deadline = c_t0 + 2.5
                    local reclicked = false
                    local modal_closed = false
                    while Auto.now_s() < deadline do
                        Auto.sleep(0.20)
                        if Auto.take_screenshot() ~= nil then
                            local kw_still = Auto.find_element(kw_path)
                            if not kw_still then
                                local list_ready = Auto.find_element("mirror/shop/fuse_to_select_keyword_assets.png")
                                    or Auto.find_element("mirror/shop/gifts_list_block.png")
                                if list_ready then
                                    modal_closed = true
                                    break
                                end
                            elseif (not reclicked) and (Auto.now_s() - c_t0) >= 1.0 then
                                reclicked = true
                                log.debug("[shop:fuse] 关键词确认弹窗仍未关闭，补点一次确认 (sys=" .. tostring(target_kw) .. ")")
                                Auto.click_element("mirror/shop/fuse_gift_confirm_assets.png", { model = "normal" })
                            end
                        end
                    end
                    log.info(string.format(
                        "[shop:fuse] 确认关键词结果 sys=%s closed=%s reclicked=%s dt=%.2fs",
                        tostring(target_kw), tostring(modal_closed), tostring(reclicked), Auto.now_s() - c_t0
                    ))
                    if modal_closed then
                        break
                    end
                end
            end
            if not Auto.click_element("mirror/shop/fuse_to_select_keyword_assets.png") then
                loop_count = loop_count - 1
                if loop_count < 14 then Auto.set_model("normal") end
                if loop_count < 7 then Auto.set_model("aggressive") end
                if loop_count < 0 then
                    log.error("[shop:fuse] 进入合成界面超时，放弃合成")
                    if type(Auto.save_debug_crop) == "function" then
                        Auto.save_debug_crop("shop_fuse_enter_fail", nil)
                    end
                    return false
                end
                Auto.click_element("mirror/shop/fuse_gift_assets.png")
            end
        end
    end
    return true
end

function Shop:fuse_gift()
    local function maybe_final_enhance()
        if self.fuse_IV and is_enabled(self.after_level_IV) and self.after_level_IV_select == 3 then
            log.debug("合成四级后跳过商店，执行最后一次升级饰品")
            self:enhance_gifts()
        end
    end

    if self.fuse_aggressive_switch and not is_enabled(self.only_system_fuse) then
        log.debug("开始执行第一次激进合成")
        if self:enter_fuse() == false then return false end
        self:fuse_useless_gifts_aggressive()
        Auto.mouse_click_blank({ times = 1 })
    end
    if not self.fuse_switch then
        maybe_final_enhance()
        return
    end

    local do_system_fuse = not is_enabled(self.only_aggressive_fuse) and not is_enabled(self.do_not_system_fuse)
    local normal_fused = false
    if not is_enabled(self.only_aggressive_fuse) and not is_enabled(self.only_system_fuse) then
        log.debug("开始执行普通合成")
        if self:enter_fuse() == false then return false end
        normal_fused = self:fuse_useless_gifts() == true
        Auto.mouse_click_blank({ times = 1 })
    end

    -- The first aggressive pass already exhausted 90% fusions. Only re-run it if normal
    -- fusion actually changed the inventory; otherwise it is a guaranteed no-op scan.
    if self.fuse_aggressive_switch and not self.fuse_IV and not is_enabled(self.only_system_fuse)
        and normal_fused
    then
        log.debug("开始执行第二次激进合成")
        if self:enter_fuse() == false then return false end
        self:fuse_useless_gifts_aggressive()
        Auto.mouse_click_blank({ times = 1 })
    end
    if not self.fuse_switch then
        maybe_final_enhance()
        return
    end

    if do_system_fuse then
        self:fuse_system_gifts()
        Auto.mouse_click_blank({ times = 1 })
    end
end

function Shop:after_fuse_IV()
    self.fuse_IV = true
    if is_enabled(self.after_level_IV) then
        if self.after_level_IV_select == 0 then
            self.fuse_switch = false
            self.fuse_aggressive_switch = false
            log.info("合成四级，切换到出售模式")
        elseif self.after_level_IV_select == 1 then
            self.fuse_aggressive_switch = false
            log.info("合成四级，切换到非激进模式")
        elseif self.after_level_IV_select == 2
            and is_enabled(self.second_system)
            and not self.fuse_second_IV
            and is_enabled(self.second_system_action[1])
        then
            self.fuse_aggressive_switch = true
            log.debug("合成四级，切换到第二体系四级合成")
        elseif self.after_level_IV_select == 3 then
            log.info("合成四级，跳过之后商店")
            for i = 1, 5 do
                self.ignore_shop[i] = true
            end
        else
            self.fuse_switch = false
            self.fuse_aggressive_switch = false
            log.info("合成四级但设置出错，切换到出售模式")
        end
        return
    end
    self.fuse_aggressive_switch = false
    log.info("合成四级，切换到非激进模式")
end
