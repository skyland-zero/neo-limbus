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
            local prot_ids = type(self.get_protected_gift_ids) == "function" and self:get_protected_gift_ids(self.current_floor) or {}
            local h = tonumber(cfg.set_win_size) or 1080
            local w = math.floor(h * 16 / 9)
            local sc1080 = h / 1080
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
                        if #prot_ids > 0 and type(Auto.match_gift) == "function" then
                            local modal_crop = {
                                math.floor(w * 0.22),
                                math.floor(h * 0.18),
                                math.floor(w * 0.82),
                                math.floor(h * 0.70),
                            }
                            local hits = Auto.match_gift({
                                crop = modal_crop,
                                sizes = { math.max(16, math.floor(160 * sc1080 + 0.5)) },
                                candidate_ids = prot_ids,
                                min_score = 0.75,
                                top_k = 1,
                            })
                            if type(hits) == "table" and hits[1] ~= nil then
                                protected = true
                                log.info(string.format("[gift_match] slot=sell_protect id=%s score=%.3f sys=%s", tostring(hits[1].id), tonumber(hits[1].score) or 0, tostring(sell_system)))
                                Auto.mouse_click_blank({ times = 1 })
                            end
                        end
                        if not protected and (#prot.zh > 0 or #prot.en > 0) and Auto.find_language_text(prot.zh, prot.en) then
                            protected = true
                            log.info("[shop:protect] 跳过出售路线目标饰品: " .. tostring(sell_system))
                            -- @debug-begin
                            if type(Auto.debug_capture) == "function" then
                                Auto.debug_capture("ocr", "ocr_need_sell_protect", nil, { slot = "sell_protect", sys = tostring(sell_system) }, self.current_floor)
                            end
                            -- @debug-end
                            Auto.mouse_click_blank({ times = 1 })
                        end
                        if not protected and (#prot.zh > 0 or #prot.en > 0) and type(Auto.get_text_from_screenshot) == "function" then
                            local ok_r, raw_items = pcall(Auto.get_text_from_screenshot, nil, { only_text = true })
                            if not ok_r then
                                if util.is_cancel(raw_items) then error(raw_items, 0) end
                            elseif type(raw_items) == "table" then
                                local lines = raw_items.txts or raw_items
                                for _, line in ipairs(lines) do
                                    local snapped, dist = util.fuzzy_best_match(line, prot.zh)
                                    if not snapped then snapped, dist = util.fuzzy_best_match(line, prot.en) end
                                    if snapped ~= nil then
                                        protected = true
                                        log.info(string.format("[ocr_fuzzy] slot=sell_protect raw='%s' -> '%s' (d=%s)", util.utf8_trunc(line, 48), snapped, tostring(dist)))
                                        -- @debug-begin
                                        if type(Auto.debug_capture) == "function" then
                                            Auto.debug_capture("ocr", "ocr_need_sell_protect", nil, { slot = "sell_protect_fuzzy", raw = util.utf8_trunc(line, 48), snapped = snapped }, self.current_floor)
                                        end
                                        -- @debug-end
                                        Auto.mouse_click_blank({ times = 1 })
                                        break
                                    end
                                end
                            end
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
