-- in_shop/skill.lua: skill replacement flows (_replace_selected_skill, id/selected replacement, replacement_skill).
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg = require("shared.runtime.limbus_cfg").cfg
local K = require("shared.mirror.mirror_const")
local ocr_dict = require("shared.mirror.ocr_dict_data")
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local RestartGame = core.RestartGame

local function selection_limit_for(select)
    if select == 0 then
        return 1
    elseif select == 1 then
        return 3
    elseif select == 2 then
        return 7
    end
    return 12
end

function Shop:_target_sinner_ids()
    local ordered = {}
    local team = type(self.sinner_team) == "table" and self.sinner_team or {}
    for sinner_id = 1, 12 do
        local order = tonumber(team[sinner_id]) or 0
        if order > 0 then
            ordered[#ordered + 1] = { id = sinner_id, order = order }
        end
    end
    table.sort(ordered, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.id < b.id
    end)
    local limit = selection_limit_for(tonumber(self.skill_replacement_select) or 0)
    local out = {}
    for i = 1, math.min(limit, #ordered) do
        out[#out + 1] = ordered[i].id
    end
    return out
end
Shop._selection_limit_for = selection_limit_for

local function parse_skill_plan(plan)
    if type(plan) == "string" and plan ~= "" then
        local a, b, c = string.match(plan, "^%s*(%d+)%s*/%s*(%d+)%s*/%s*(%d+)%s*$")
        if a and b and c then
            local n1, n2, n3 = tonumber(a), tonumber(b), tonumber(c)
            if n1 + n2 + n3 == 6 then
                return { s1 = n1, s2 = n2, s3 = n3 }
            end
        end
    elseif type(plan) == "table" then
        local n1 = tonumber(plan.s1 or plan[1])
        local n2 = tonumber(plan.s2 or plan[2])
        local n3 = tonumber(plan.s3 or plan[3])
        if n1 and n2 and n3 and (n1 + n2 + n3 == 6) then
            return { s1 = math.floor(n1), s2 = math.floor(n2), s3 = math.floor(n3) }
        end
    end
    return nil
end

local function pick_modes_for_plan(target, deck)
    local out = {}
    if target == nil or deck == nil then return out end
    if deck.s1 > target.s1 and deck.s3 < target.s3 then out[#out + 1] = 1 end -- S1 -> S3
    if deck.s2 > target.s2 and deck.s3 < target.s3 then out[#out + 1] = 0 end -- S2 -> S3
    if deck.s1 > target.s1 and deck.s2 < target.s2 then out[#out + 1] = 2 end -- S1 -> S2
    return out
end

local function apply_mode_to_deck(deck, mode)
    if not deck then return end
    if mode == 1 and deck.s1 > 0 then
        deck.s1 = deck.s1 - 1
        deck.s3 = deck.s3 + 1
    elseif mode == 0 and deck.s2 > 0 then
        deck.s2 = deck.s2 - 1
        deck.s3 = deck.s3 + 1
    elseif mode == 2 and deck.s1 > 0 then
        deck.s1 = deck.s1 - 1
        deck.s2 = deck.s2 + 1
    end
end

function Shop:_replace_selected_skill()
    -- 按配置或目标配比（如 1/1/4）尝试技能替换；每次重新识别，避免购买后点击旧坐标。
    self._skill_last_confirmed = false
    local plan = parse_skill_plan(self.skill_replacement_plan)
    local modes
    if plan ~= nil then
        modes = pick_modes_for_plan(plan, self.skill_deck)
        if #modes == 0 then
            log.info(string.format(
                "[shop:skill] 已达成技能配比目标 %d/%d/%d，跳过本次替换",
                plan.s1, plan.s2, plan.s3
            ))
            return
        end
    elseif self.skill_replacement_mode == 3 then
        modes = { 1, 0 }
    elseif self.skill_replacement_mode == 4 then
        modes = { 0, 1 }
    else
        modes = { self.skill_replacement_mode }
    end
    for _, mode in ipairs(modes) do
        if mode ~= 0 and mode ~= 1 and mode ~= 2 then
            return
        end
        local coins = Auto.find_element(
            "mirror/shop/skill_replacement_coins.png",
            { find_type = "image_with_multiple_targets", take_screenshot = true }
        )
        -- 购买成功关闭界面或识别不完整时停止，不猜测选项位置。
        if not coins or #coins ~= 3 then
            return
        end
        coins = util.sorted(coins, function(x) return x[1] end)
        local select_mode = 2 - mode
        local coin = coins[select_mode + 1]
        Auto.mouse_click({ coin[1], coin[2] })
        Auto.sleep(0.2)
        local confirmed = Auto.click_element("mirror/shop/skill_replacement_confirm_assets.png")
        confirmed = Auto.click_element("mirror/shop/skill_replacement_confirm_assets.png") or confirmed
        if confirmed then
            self._skill_last_confirmed = true
            apply_mode_to_deck(self.skill_deck, mode)
            log.info(string.format(
                "[shop:skill] 执行替换 mode=%d %s=%d/%d/%d",
                mode, plan ~= nil and "当前配比" or "累计配比",
                self.skill_deck.s1, self.skill_deck.s2, self.skill_deck.s3
            ))
            -- Wait for skill replacement modal to finish closing so caller doesn't OCR the modal header.
            local close_deadline = Auto.now_s() + 2.5
            for _ = 1, 13 do
                Auto.sleep(0.2)
                if Auto.find_element("mirror/shop/shop_coins_assets.png", { take_screenshot = true }) then
                    break
                end
                if Auto.now_s() >= close_deadline then
                    break
                end
            end
            break
        end
        if retry_mod.retry() == false then
            error(RestartGame, 0)
        end
        Auto.sleep(0.2)
    end
end

Shop._parse_skill_plan = parse_skill_plan
Shop._pick_modes_for_plan = pick_modes_for_plan

local BASE_PORTRAIT_IDS = {
    "10101", "10201", "10301", "10401", "10501", "10601",
    "10701", "10801", "10901", "11001", "11101", "11201",
}

function Shop:id_skill_replacement(image_path)
    -- 处理普通技能替换选项。
    local module_position = Auto.find_element(image_path)
    if module_position then
        local my_scale = cfg.set_win_size / 1440
        local sc1080 = (tonumber(cfg.set_win_size) or 1080) / 1080
        local h = tonumber(cfg.set_win_size) or 1080
        local w = math.floor(h * 16 / 9)
        local bbox = {
            module_position[1] - 150 * my_scale,
            module_position[2] + 20 * my_scale,
            module_position[1] + 150 * my_scale,
            module_position[2] + 100 * my_scale,
        }
        local target_ids = self:_target_sinner_ids()
        local target_set = {}
        local sinner_en = {}
        local sinner_zh = {}
        for _, sinner_id in ipairs(target_ids) do
            target_set[sinner_id] = true
            sinner_en[#sinner_en + 1] = K.all_sinners_name[sinner_id]
            sinner_zh[#sinner_zh + 1] = K.all_sinners_name_zh[sinner_id]
        end
        local hit = false
        local portrait_decided = false
        if type(Auto.match_portrait) == "function" then
            local all_ids = (ocr_dict and type(ocr_dict.IDENTITY_IDS) == "table" and #ocr_dict.IDENTITY_IDS > 0)
                and ocr_dict.IDENTITY_IDS
                or BASE_PORTRAIT_IDS
            local portrait_crop = {
                math.max(0, math.floor(module_position[1] - 75 * sc1080)),
                math.max(0, math.floor(module_position[2] - 140 * sc1080)),
                math.min(w, math.ceil(module_position[1] + 75 * sc1080)),
                math.min(h, math.ceil(module_position[2] - 10 * sc1080)),
            }
            local p_hits = Auto.match_portrait({
                crop = portrait_crop,
                sizes = { math.max(16, math.floor(72 * sc1080 + 0.5)) },
                candidate_ids = all_ids,
                margin = 0.15,
                min_score = 0.80,
                top_k = 1,
            })
            if type(p_hits) == "table" and p_hits[1] ~= nil then
                local pid = tonumber(p_hits[1].id)
                local matched_sinner = pid and math.floor((pid - 10000) / 100) or nil
                if matched_sinner and matched_sinner >= 1 and matched_sinner <= 12 then
                    portrait_decided = true
                    hit = target_set[matched_sinner] == true
                    log.info(string.format(
                        "[portrait_match] slot=skill_replace id=%s sinner=%d score=%.3f hit=%s",
                        tostring(p_hits[1].id), matched_sinner, tonumber(p_hits[1].score) or 0, tostring(hit)
                    ))
                end
            end
        end
        local raw_text = ""
        if not portrait_decided then
            hit = Auto.find_language_text(sinner_zh, sinner_en, bbox)
            if not hit and type(Auto.get_text_from_screenshot) == "function" then
                local ok_r, raw_items = pcall(Auto.get_text_from_screenshot, bbox, { only_text = true })
                if not ok_r then
                    if util.is_cancel(raw_items) then error(raw_items, 0) end
                elseif type(raw_items) == "table" then
                    raw_text = table.concat(raw_items.txts or raw_items, " ")
                elseif type(raw_items) == "string" then
                    raw_text = raw_items
                end
                local compact = string.lower((string.gsub(raw_text, "%s+", "")))
                if compact ~= "" then
                    for _, name in ipairs(sinner_zh) do
                        if name ~= "" and string.find(compact, string.lower(name), 1, true) then
                            hit = true
                            break
                        end
                    end
                    if not hit then
                        for _, name in ipairs(sinner_en) do
                            if name ~= "" and string.find(compact, string.lower(name), 1, true) then
                                hit = true
                                break
                            end
                        end
                    end
                end
            end
        end
        if hit then
            log.info(string.format("[shop:skill] 命中目标罪人替换槽位 (%s)，执行替换", table.concat(sinner_zh, "/")))
            Auto.mouse_click({ module_position[1], module_position[2] - 100 * my_scale })
            Auto.sleep(0.2)
            -- @debug-begin
            if type(Auto.debug_capture) == "function" then
                Auto.take_screenshot()
                Auto.debug_capture("shop", "shop_skill_modal_f" .. tostring(self.current_floor), nil, { floor = self.current_floor, mode = self.skill_replacement_mode }, self.current_floor)
            end
            -- @debug-end
            self:_replace_selected_skill()
        else
            log.info(string.format(
                "[shop:skill] 槽位罪人不在目标列表中 (期望=%s src=%s raw='%s' bbox=[%.0f,%.0f,%.0f,%.0f])",
                table.concat(sinner_zh, "/"), portrait_decided and "portrait" or "ocr",
                util.utf8_trunc(raw_text, 48),
                bbox[1], bbox[2], bbox[3], bbox[4]
            ))
            -- @debug-begin
            if type(Auto.debug_capture) == "function" then
                Auto.debug_capture("shop", "shop_skill_miss_f" .. tostring(self.current_floor), nil, { raw = util.utf8_trunc(raw_text, 64), bbox = bbox }, self.current_floor)
            end
            -- @debug-end
        end
    else
        log.info("[shop:skill] 未识别到技能替换入口: " .. tostring(image_path))
    end
end

function Shop:selected_id_skill_replacement(image_path)
    -- 处理超级商店中的 "ID 技能替换" 功能。
    local my_scale = cfg.set_win_size / 1440
    local base_x = { 198, 353, 510, 663, 818, 968, 1121, 1277, 1428, 1581, 1737, 1889 }
    local sinner_x = {}
    for i = 1, #base_x do
        sinner_x[i] = base_x[i] * my_scale
    end  -- 人格图像位置硬编码
    local sinner_y = 1299 * my_scale
    local sinner_indices = self:_target_sinner_ids()
    for _, sinner_id in ipairs(sinner_indices) do
        if Auto.find_element("mirror/shop/ID_skill_replace_0_purchased_assets.png") then
            return
        end
        Auto.click_element(image_path)
        Auto.sleep(0.2)
        Auto.mouse_click({ sinner_x[sinner_id], sinner_y })
        Auto.sleep(0.2)
        self:_replace_selected_skill()
    end
    -- 如果所有优先罪人都没有技能可替换，则点击返回按钮退出该界面
    Auto.click_element("mirror/shop/ID_skill_replace_search_return_assets.png")
end

function Shop:_should_recheck_skill_after_refresh()
    return not (
        self._skill_checked_floor == self.current_floor
        and self._skill_is_super_shop == false
        and self._skill_replaced_floor == self.current_floor
    )
end

function Shop:replacement_skill()
    if self._last_known_money ~= nil and self._last_known_money < 50 then
        log.info(string.format(
            "[shop:skill] 已知剩余经费过低(%d < 50)，跳过技能替换检查",
            self._last_known_money
        ))
        self._skill_checked_floor = self.current_floor
        self._skill_post_buy_checked_floor = self.current_floor
        return
    end
    log.info(string.format(
        "[shop:skill] 开始技能替换 select=%s mode=%s",
        tostring(self.skill_replacement_select), tostring(self.skill_replacement_mode)
    ))
    self.replacement = 0
    self._skill_last_confirmed = false
    -- 检查是否在超级商店
    local is_super_shop = Auto.find_element("mirror/shop/super_shop_assets.png")
    self._skill_checked_floor = self.current_floor
    self._skill_is_super_shop = is_super_shop ~= nil
    if is_super_shop then
        log.info("[shop:skill] 检测到超级商店")

        -- 1. 超级商店存在两个普通技能替换
        if not Auto.find_element("mirror/shop/ID_skill_replace_1_purchased_assets.png") then
            self:id_skill_replacement("mirror/shop/super_shop_skill_replacement_1_assets.png")
        else
            self.replacement = self.replacement + 1
        end
        if not Auto.find_element("mirror/shop/ID_skill_replace_2_purchased_assets.png") then
            self:id_skill_replacement("mirror/shop/super_shop_skill_replacement_2_assets.png")
        else
            self.replacement = self.replacement + 1
        end

        if not Auto.find_element("mirror/shop/ID_skill_replace_0_purchased_assets.png") then
            self:selected_id_skill_replacement("mirror/shop/ID_skill_search_assets.png")
        else
            self.replacement = self.replacement + 1
        end
    -- 普通商店流程
    else
        log.info("[shop:skill] 普通商店")
        if self._skill_replaced_floor == self.current_floor then
            log.info(string.format("[shop:skill] 本店(F%s)已完成普通技能替换，跳过重复检查", tostring(self.current_floor)))
            self.replacement = 3
        elseif not Auto.find_element("mirror/shop/ID_skill_replace_0_purchased_assets.png") then
            self:id_skill_replacement("mirror/shop/skill_replacement_assets.png")
            if self._skill_last_confirmed then
                self._skill_replaced_floor = self.current_floor
            end
        else
            self.replacement = 3
        end
    end
end
