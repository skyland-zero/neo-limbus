-- in_shop/fuse_system.lua: Shop:fuse_system_gifts (built-in recipe + limbus_gifts.bin matcher).
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg = require("shared.runtime.limbus_cfg").cfg
local K = require("shared.mirror.mirror_const")
local recipes_data = require("shared.mirror.recipes_data")
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local RestartGame = core.RestartGame

-- Calibrated 1080p owned-gift grid inside 合成E.G.O饰品 (3 rows x 5 cols, 88px icon).
local FUSE_GRID_X0 = 1017
local FUSE_GRID_Y0 = 440
local FUSE_GRID_DX = 144
local FUSE_GRID_DY = 137
local FUSE_ICON_SZ = 88

local function build_candidate_recipes(self, target_sys)
    local out = {}
    local seen_res = {}
    local protected_mats = {}
    local active_recs = self:get_active_fusion_recipes(self.current_floor)
    local kw = string.lower(tostring(target_sys or ""))

    -- Priority 1: active route recipes matching target_sys (and protect their material IDs).
    for _, ar in ipairs(active_recs) do
        local ar_kw = string.lower(tostring(ar.keyword or ""))
        local rid = ar.resultGiftId
        local canon = rid and recipes_data.get_recipe(rid) or nil
        if canon then
            for _, variant in ipairs(canon.recipes) do
                for _, mid in ipairs(variant) do protected_mats[mid] = true end
            end
        elseif type(ar.materialIds) == "table" then
            for _, mid in ipairs(ar.materialIds) do protected_mats[mid] = true end
        end
        if ar_kw == kw or (canon and canon.keyword == kw) then
            local variants = canon and canon.recipes or (type(ar.materialIds) == "table" and { ar.materialIds } or {})
            if #variants > 0 and rid and not seen_res[rid] then
                seen_res[rid] = true
                out[#out + 1] = {
                    resultId = rid,
                    nameZh = tostring(ar.resultNameZh or (canon and canon.nameZh) or rid),
                    tier = canon and canon.tier or 4,
                    variants = variants,
                    is_route = true,
                }
            end
        end
    end

    -- Priority 2: all other official recipes for target_sys (tier descending).
    for _, rec in ipairs(recipes_data.get_recipes_for_keyword(kw)) do
        if not seen_res[rec.resultId] then
            seen_res[rec.resultId] = true
            out[#out + 1] = {
                resultId = rec.resultId,
                nameZh = rec.nameZh,
                tier = rec.tier,
                variants = rec.recipes,
                is_route = false,
            }
        end
    end
    return out, protected_mats
end

local function scan_fuse_grid(needed_ids, page)
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local sc = h / 1080
    local icon_sz = math.max(16, math.floor(FUSE_ICON_SZ * sc + 0.5))
    local half = 50 * sc
    local found = {} -- giftId -> { x, y, score, page }
    local matched_n = 0
    for r = 1, 3 do
        local cy = (FUSE_GRID_Y0 + (r - 1) * FUSE_GRID_DY) * sc
        for c = 1, 5 do
            local cx = (FUSE_GRID_X0 + (c - 1) * FUSE_GRID_DX) * sc
            local crop = {
                math.max(0, math.floor(cx - half)),
                math.max(0, math.floor(cy - half)),
                math.min(w, math.ceil(cx + half)),
                math.min(h, math.ceil(cy + half)),
            }
            local hits = Auto.match_gift({
                crop = crop,
                sizes = { icon_sz },
                candidate_ids = needed_ids,
                -- Thin/hollow icons like 9099 peak near 0.684 (negative slots score <0.24).
                min_score = 0.64,
                top_k = 1,
            })
            if type(hits) == "table" and hits[1] ~= nil then
                local h1 = hits[1]
                local prev = found[h1.id]
                local sc_val = tonumber(h1.score) or 0
                if prev == nil or sc_val > prev.score then
                    if prev == nil then matched_n = matched_n + 1 end
                    found[h1.id] = { x = cx, y = cy, score = sc_val, page = page or 1 }
                end
            end
        end
    end
    return found, matched_n
end

local function scroll_fuse_to_page(fallback_block, target_page, cur_page)
    if target_page == cur_page then return cur_page end
    local function current_block()
        return Auto.find_element("mirror/shop/gifts_list_block.png") or fallback_block
    end
    local function drag_thumb(dy)
        local block = current_block()
        if not block then return false end
        Auto.mouse_drag({ block[1], block[2] }, { drag_time = 0.45, dy = dy })
        Auto.sleep(0.20)
        return true
    end
    -- Reset to top first when coming from a lower page so page offsets remain deterministic.
    -- When already on page 1 the list is at top, so skip the redundant reset drag.
    if cur_page ~= 1 then
        if not drag_thumb(-500) then return target_page end
        Auto.take_screenshot()
    end
    local before = current_block()
    if target_page == 2 then
        if not drag_thumb(120) then return target_page end
    elseif target_page == 3 then
        if not drag_thumb(350) then return target_page end
    end
    if Auto.take_screenshot() == nil then
        return target_page
    end
    local after = Auto.find_element("mirror/shop/gifts_list_block.png")
    -- A one-page inventory cannot scroll: thumb stays put, so skip rescanning the same page as "page 3/2".
    if before and after
        and math.abs(after[1] - before[1]) <= 2
        and math.abs(after[2] - before[2]) <= 2
    then
        return cur_page
    end
    return target_page
end

local function find_ready_recipe(candidates, owned_map, protected_mats)
    for _, rec in ipairs(candidates) do
        for _, mats in ipairs(rec.variants) do
            if #mats >= 2 then
                local ok = true
                local slots = {}
                for _, mid in ipairs(mats) do
                    if (not rec.is_route) and protected_mats[mid] then
                        ok = false
                        break
                    end
                    local slot = owned_map[mid]
                    if not slot then
                        ok = false
                        break
                    end
                    slots[#slots + 1] = slot
                end
                if ok then
                    return rec, mats, slots
                end
            end
        end
    end
    return nil, nil, nil
end

local function fuse_system_for(self, target_sys)
    Auto.set_model("clam")
    log.info("[shop:fuse_sys] 开始体系公式合成 (sys=" .. tostring(target_sys) .. ")")

    local candidates, protected_mats = build_candidate_recipes(self, target_sys)
    local needed_ids, seen_id = {}, {}
    for _, rec in ipairs(candidates) do
        for _, mats in ipairs(rec.variants) do
            for _, mid in ipairs(mats) do
                if not seen_id[mid] then
                    seen_id[mid] = true
                    needed_ids[#needed_ids + 1] = mid
                end
            end
        end
    end

    -- Legacy formula template list (fallback when recipes_data / limbus_gifts.bin misses).
    local system_gifts = {}
    for _, gift in ipairs(K.fusion_result) do
        local path_parts = util.split(gift, "/")
        local gift_name = path_parts[#path_parts]
        local g = util.split(gift_name, "_")
        if g[1] == target_sys then
            system_gifts[#system_gifts + 1] = gift
        end
    end

    if self:enter_fuse(target_sys) == false then
        log.warning("[shop:fuse_sys] 进入合成界面失败，跳过体系合成 (sys=" .. tostring(target_sys) .. ")")
        return false
    end

    local max_iters = 6
    local iter = 0
    local captured_enter = false
    local can_match_gift = type(Auto.match_gift) == "function" and #needed_ids > 0
    while iter < max_iters do
        iter = iter + 1
        local list_block = Auto.find_element("mirror/shop/gifts_list_block.png", { take_screenshot = true })
        if list_block then
            Auto.mouse_drag({ list_block[1], list_block[2] }, { drag_time = 0.45, dy = -500 })
            Auto.sleep(0.20)
            Auto.take_screenshot()
        end
        local points = Auto.find_element("mirror/shop/fuse_label.png", {
            find_type = "image_with_multiple_targets",
            threshold = 0.85,
        })
        -- @debug-begin
        if not captured_enter and type(Auto.debug_capture) == "function" then
            captured_enter = true
            Auto.debug_capture(
                "shop",
                "shop_fuse_enter_" .. tostring(target_sys) .. "_f" .. tostring(self.current_floor),
                nil,
                { sys = tostring(target_sys), labels = #points, has_list_block = list_block ~= nil, recipes = #candidates },
                self.current_floor
            )
        end
        -- @debug-end
        if #points < 2 then
            log.info(string.format(
                "[shop:fuse_sys] 可合成标签不足2个(sys=%s iter=%d labels=%d list_block=%s)，结束体系合成",
                tostring(target_sys), iter, #points, tostring(list_block ~= nil)
            ))
            Auto.mouse_click_blank({ times = 1 })
            return true
        end

        local fusion = false
        local fusion_gift = nil

        -- Priority A: built-in official recipe table + limbus_gifts.bin grid matcher.
        if can_match_gift then
            local scan_t0 = Auto.wall_s()
            local scanned_pages = 1
            local cur_page = 1
            local owned, matched_n = scan_fuse_grid(needed_ids, 1)
            local rec, mats, slots = find_ready_recipe(candidates, owned, protected_mats)
            if not rec and list_block then
                -- Scan bottom (page 3) then mid (page 2) so 4-6 row inventories never miss split materials.
                for _, scan_page in ipairs({ 3, 2 }) do
                    local moved_page = scroll_fuse_to_page(list_block, scan_page, cur_page)
                    if moved_page == cur_page then
                        log.debug(string.format(
                            "[shop:fuse_sys:dbg] list cannot scroll to page=%d (cur=%d), stop page scan",
                            scan_page, cur_page
                        ))
                        break
                    end
                    cur_page = moved_page
                    scanned_pages = scanned_pages + 1
                    local owned_p, matched_p = scan_fuse_grid(needed_ids, cur_page)
                    for id, slot in pairs(owned_p) do
                        local prev = owned[id]
                        if prev == nil then
                            matched_n = matched_n + 1
                            owned[id] = slot
                        elseif slot.score > prev.score then
                            owned[id] = slot
                        end
                    end
                    rec, mats, slots = find_ready_recipe(candidates, owned, protected_mats)
                    log.debug(string.format("[shop:fuse_sys:dbg] page=%d matched=%d ready=%s", cur_page, matched_p, tostring(rec ~= nil)))
                    if rec then break end
                end
            end
            log.info(string.format(
                "[shop:fuse_sys] 扫描结束 sys=%s iter=%d pages=%d matched=%d ready=%s dt=%.2fs",
                tostring(target_sys), iter, scanned_pages, matched_n, tostring(rec ~= nil), Auto.wall_s() - scan_t0
            ))
            if rec and slots and #slots >= 2 then
                local pages_seen = {}
                local page_order = { cur_page }
                for _, slot in ipairs(slots) do
                    local sp = slot.page or cur_page
                    if not pages_seen[sp] then
                        pages_seen[sp] = true
                        if sp ~= cur_page then page_order[#page_order + 1] = sp end
                    end
                end
                local p_strs = {}
                for _, sp in ipairs(page_order) do
                    if pages_seen[sp] then p_strs[#p_strs + 1] = tostring(sp) end
                end
                log.info(string.format(
                    "[shop:fuse_sys] 命中内置配方 result=%s(%s) route=%s mats=%s pages=%s",
                    tostring(rec.resultId), tostring(rec.nameZh), tostring(rec.is_route), table.concat(mats, "+"), table.concat(p_strs, ",")
                ))
                -- Clicking a gift keeps it selected in the left hexagon across scroll changes;
                -- click current page first to avoid unnecessary scrolls.
                for _, target_page in ipairs(page_order) do
                    if pages_seen[target_page] then
                        if target_page ~= cur_page then
                            cur_page = scroll_fuse_to_page(list_block, target_page, cur_page)
                        end
                        for _, slot in ipairs(slots) do
                            if (slot.page or cur_page) == target_page then
                                Auto.mouse_click({ slot.x, slot.y })
                                Auto.sleep(0.15)
                            end
                        end
                    end
                end
                fusion = true
                fusion_gift = rec.resultId .. "(" .. rec.nameZh .. ")"
            else
                local m_list = {}
                for mid in pairs(owned) do m_list[#m_list + 1] = mid end
                table.sort(m_list)
                log.info(string.format(
                    "[shop:fuse_sys] 内置配方暂无凑齐材料(sys=%s iter=%d matched=%d [%s])",
                    tostring(target_sys), iter, matched_n, table.concat(m_list, ",")
                ))
            end
        end

        -- Priority B: legacy formula result template check (never blindly eats protected recipe mats).
        -- Only use it when the authoritative built-in recipe matcher is unavailable; otherwise a
        -- recipe miss must not click a false-positive result icon and burn the confirm retry loop.
        if not fusion and not can_match_gift then
            util.sort_inplace(points, function(c) return { c[2], c[1] } end)
            local dividing_line = points[#points][2]
            for _, gift in ipairs(system_gifts) do
                local pos = Auto.find_element(gift)
                if pos and pos[2] <= dividing_line then
                    Auto.mouse_click({ pos[1], pos[2] })
                    fusion = true
                    local gift_parts = util.split(gift, "_")
                    fusion_gift = gift_parts[#gift_parts]
                    break
                end
            end
        end

        if not fusion then
            Auto.mouse_click_blank({ times = 1 })
            return true
        end

        -- @debug-begin
        if type(Auto.debug_capture) == "function" then
            Auto.debug_capture(
                "shop",
                "shop_fuse_pick_" .. tostring(target_sys) .. "_f" .. tostring(self.current_floor),
                nil,
                { sys = tostring(target_sys), gift = tostring(fusion_gift or ""), labels = #points },
                self.current_floor
            )
        end
        -- @debug-end

        local chance = 6
        local confirmed = false
        while chance >= 0 do
            if Auto.take_screenshot() ~= nil then
                retry_mod.retry()
                chance = chance - 1
                Auto.mouse_to_blank()
                if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
                    confirmed = true
                    Auto.sleep(0.25)
                    break
                end
                if not Auto.click_element("mirror/shop/enhance_and_fuse_and_sell_confirm_assets.png", { model = "normal" })
                    and retry_mod.retry() == false
                then
                    error(RestartGame, 0)
                end
                Auto.sleep(0.25)
            end
        end
        if confirmed then
            log.info("[shop:fuse_sys] 成功合成" .. tostring(target_sys) .. "体系配方饰品 " .. tostring(fusion_gift or ""))
        else
            log.warning("[shop:fuse_sys] 未确认到合成结果弹窗，退出 (sys=" .. tostring(target_sys) .. " gift=" .. tostring(fusion_gift or "") .. ")")
            Auto.mouse_click_blank({ times = 1 })
            return true
        end
    end
    if iter >= max_iters then
        log.warning("[shop:fuse_sys] 达到最大合成次数 " .. tostring(max_iters) .. "，强制退出 (sys=" .. tostring(target_sys) .. ")")
        Auto.mouse_click_blank({ times = 1 })
    end
    return true
end

function Shop:fuse_system_gifts()
    local active_recipes = self:get_active_fusion_recipes(self.current_floor)
    if #active_recipes > 0 then
        local names = {}
        for i = 1, #active_recipes do
            names[i] = tostring(active_recipes[i].resultNameZh or active_recipes[i].nameZh or active_recipes[i].resultId or active_recipes[i].id or "?")
        end
        log.info("[shop:fuse_sys] 当前层目标配方: " .. table.concat(names, ", "))
    end

    local ok_primary = fuse_system_for(self, self.system)
    local sec_action = type(self.second_system_action) == "table" and self.second_system_action or {}
    local floor_ok = (tonumber(self.current_floor) or 1) >= (tonumber(self.second_system_start_floor) or 0)
    if util.is_enabled(self.second_system)
        and self.second_system_select
        and self.second_system_select ~= self.system
        and util.is_enabled(sec_action[1])
        and floor_ok
    then
        fuse_system_for(self, self.second_system_select)
    end
    return ok_primary
end

Shop._build_candidate_recipes = build_candidate_recipes
Shop._find_ready_recipe = find_ready_recipe
