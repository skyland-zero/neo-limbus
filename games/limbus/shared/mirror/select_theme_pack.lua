-- select_theme_pack.lua: select the mirror dungeon theme pack.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local theme_list = cfg_mod.theme_list
local back_init_menu_mod = require("shared.system.back_init_menu")
local routes_data = require("shared.mirror.routes_data")
local ocr_dict = require("shared.mirror.ocr_dict_data")

local M = {}

local is_enabled = util.is_enabled

local function format_point(p)
    if type(p) ~= "table" then return tostring(p) end
    return "(" .. tostring(p[1]) .. ", " .. tostring(p[2]) .. ")"
end

local function format_weight_pairs(names, weights)
    local parts = {}
    for i = 1, #names do
        parts[i] = "[" .. tostring(names[i]) .. ", " .. tostring(weights[i]) .. "]"
    end
    return "[" .. table.concat(parts, ", ") .. "]"
end

local function format_sorted_sig(names, weights)
    local items = {}
    for i = 1, #names do
        items[i] = tostring(names[i]) .. ":" .. tostring(weights[i])
    end
    table.sort(items)
    return table.concat(items, "|")
end

local function list_max(list)
    if #list == 0 then
        error("cannot find max of empty list", 0)
    end
    local best = list[1]
    for i = 2, #list do
        if list[i] > best then best = list[i] end
    end
    return best
end

local function list_index(list, value)
    for i = 1, #list do
        if list[i] == value then return i end
    end
    error("value not found in list: " .. tostring(value), 0)
end

local function should_select_immediately(max_weight, min_preferred, has_route_prefs, refresh_times)
    if max_weight >= min_preferred then return true end
    -- When a route has explicit preferred packs, allow spending a refresh on neutral w=0 packs.
    if has_route_prefs and max_weight == 0 and (tonumber(refresh_times) or 0) > 0 then
        return false
    end
    -- 全部都是 -5 及以下的高危慢包(如谋杀/伏行/魅惑)时，允许刷新换包避雷；
    -- 仅在最高权重处于 [-4, 0] 时直接选择，避免白等刷新反而刷出更差卡包。
    if max_weight <= -5 then return false end
    return max_weight <= 0
end

local function sort_packs(all_theme_pack)
    util.sort_inplace(all_theme_pack, function(pos)
        return { pos[1], pos[2] }
    end)
end

local function drag_select_pack(pack, timeout, interval)
    if timeout == nil then timeout = 6.0 end
    if interval == nil then interval = 0.5 end

    Auto.mouse_drag_down({ pack[1], pack[2] })
    local deadline = Auto.now_s() + timeout
    local confirmed_frames = 0
    while Auto.now_s() < deadline do
        local screenshot = Auto.take_screenshot(nil, interval)
        if Auto.now_s() >= deadline then
            break
        end
        if screenshot == nil then
            confirmed_frames = 0
        else
            local packs = Auto.find_element("mirror/theme_pack/theme_pack_features.png", {
                find_type = "image_with_multiple_targets",
            })
            local selected = false
            if (packs == nil or #packs == 0)
                and not Auto.find_element("mirror/theme_pack/feature_theme_pack_assets.png")
            then
                selected = Auto.find_element("mirror/road_in_mir/legend_assets.png")
                    or Auto.find_element("mirror/road_in_mir/event_effect_button.png", { threshold = 0.75 })
                    or Auto.find_element("mirror/road_in_mir/select_encounter_reward_card_assets.png")
            end
            confirmed_frames = selected and (confirmed_frames + 1) or 0
            if confirmed_frames >= 3 then
                return true
            end
        end
        Auto.sleep(math.min(interval, math.max(0, deadline - Auto.now_s())))
    end
    log.info("未能确认卡包选择成功，重试")
    return false
end

local function get_theme_pack_difficulty()
    if Auto.find_element("mirror/theme_pack/normal_assets.png", { take_screenshot = true }) then
        return "normal"
    end
    if Auto.find_element("mirror/theme_pack/hard_assets.png") then
        return "hard"
    end
    return nil
end

local function switch_theme_pack_difficulty(hard_mode)
    local target = is_enabled(hard_mode) and "hard" or "normal"
    local current = get_theme_pack_difficulty()
    if current == nil then
        log.info("无法确认当前镜牢主题包难度，继续选择主题包")
        return
    end
    if current == target then
        return
    end
    if not Auto.click_element("mirror/theme_pack/" .. current .. "_assets.png") then
        log.info("无法确认当前镜牢主题包难度，继续选择主题包")
        return
    end
    Auto.sleep(2)
    local switched = get_theme_pack_difficulty()
    local result_word = switched == target and "成功" or "失败"
    log.info("镜牢主题包难度切换" .. result_word .. ": " .. tostring(current) .. " -> " .. tostring(switched))
end

local function lookup_weight(pack_list, key)
    if type(pack_list) ~= "table" then return nil end
    if type(pack_list.weights) == "table" then
        return pack_list.weights[key]
    end
    return pack_list[key]
end

local FAST_NORMAL_PACK_OVERRIDES_ZH = {
    ["地狱鸡"] = 3,
    ["某个世界"] = 2,
    ["宅邸"] = -3,
    ["自动"] = 2,
    ["赌徒"] = 2,
    ["遗忘"] = 2,
    ["句点"] = 2,
    ["区的奇"] = 2,
    ["当斩"] = 1,
    ["钉与锤"] = -4,
    ["情感屈从"] = -4,
    ["吞噬的"] = -4,
    ["落泪"] = -4,
    ["无慈悲"] = -5,
    ["无法去爱"] = -5,
}

local FAST_NORMAL_PACK_OVERRIDES_EN = {
    chick = 3,
    certain = 2,
    dregs = -3,
    automated = 2,
    gambl = 2,
    forgot = 2,
    bullet = 2,
    miracle = 2,
    cleaved = 1,
    nagel = -4,
    nag = -4,
    subserv = -4,
    devoured = -4,
    dev = -4,
    tearful = -4,
    unloving = -5,
}

local function apply_pack_overrides(pack_list, overrides)
    if type(pack_list) ~= "table" or type(overrides) ~= "table" then return pack_list end
    local copy = { weights = {}, entries = {} }
    local src_w = type(pack_list.weights) == "table" and pack_list.weights or pack_list
    for k, v in pairs(src_w) do
        copy.weights[k] = v
    end
    for k, v in pairs(overrides) do
        copy.weights[k] = v
    end
    -- Keep entries sorted highest-weight first so substring matching prefers fast packs over generic keys.
    local keys = {}
    for k in pairs(copy.weights) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        local wa = tonumber(copy.weights[a]) or 0
        local wb = tonumber(copy.weights[b]) or 0
        if wa ~= wb then return wa > wb end
        return tostring(a) < tostring(b)
    end)
    for i = 1, #keys do
        local k = keys[i]
        copy.entries[i] = { k, copy.weights[k] }
    end
    return copy
end

local function is_ascii_key(s)
    return type(s) == "string" and string.match(s, "^[%w%s_%.'-]+$") ~= nil
end

local function match_weight_for_canonical(pack_list, canonical_name)
    if type(pack_list) ~= "table" or type(canonical_name) ~= "string" or canonical_name == "" then
        return nil, nil
    end
    if type(pack_list.entries) == "table" then
        for i = 1, #pack_list.entries do
            local entry = pack_list.entries[i]
            local key = entry and entry[1]
            if type(key) == "string" and key ~= "" and key ~= "未知" and string.find(canonical_name, key, 1, true) then
                return key, entry[2]
            end
        end
    end
    local weights = type(pack_list.weights) == "table" and pack_list.weights or pack_list
    for key, val in pairs(weights) do
        if type(key) == "string" and key ~= "" and key ~= "未知" and string.find(canonical_name, key, 1, true) then
            return key, val
        end
    end
    return nil, nil
end

local function fuzzy_match_theme_pack(raw_items, pack_list_zh)
    local dict = ocr_dict and ocr_dict.THEME_PACKS_ZH
    if type(dict) ~= "table" or #dict == 0 then return nil end
    local candidates = {}
    if type(raw_items) == "table" then
        local arr = raw_items.txts or raw_items
        for i = 1, #arr do
            if type(arr[i]) == "string" and arr[i] ~= "" then
                candidates[#candidates + 1] = arr[i]
            end
        end
        if #candidates > 1 then
            candidates[#candidates + 1] = table.concat(candidates, "")
        end
    elseif type(raw_items) == "string" and raw_items ~= "" then
        candidates[1] = raw_items
    end
    for i = 1, #candidates do
        local seg = candidates[i]
        local snapped, dist = util.fuzzy_best_match(seg, dict)
        if snapped ~= nil then
            local key, weight = match_weight_for_canonical(pack_list_zh, snapped)
            if key ~= nil and weight ~= nil then
                return {
                    raw = seg,
                    canonical = snapped,
                    dist = dist,
                    text = key,
                    value = weight,
                }
            end
        end
    end
    return nil
end

local HIGH_FLOOR_AVOID_PACKS_ZH = {
    ["电羊"] = -5,
    ["電羊"] = -5,
    ["不思观望"] = -5,
    ["不思觀望"] = -5,
}

local HIGH_FLOOR_AVOID_PACKS_EN = {
    ["electric sheep"] = -5,
    unthinking = -5,
}

local CHECKUP_AVOID_PACKS_ZH = {
    ["定期体检"] = -5,
    ["定期體檢"] = -5,
    ["体检"] = -5,
    ["體檢"] = -5,
}

local CHECKUP_AVOID_PACKS_EN = {
    ["check-up"] = -5,
    ["checkup"] = -5,
}

local NORMAL_F5_SLOW_PACK_AVOID_ZH = {
    ["压抑的"] = -5,
    ["壓抑的"] = -5,
    ["落泪"] = -5,
    ["落淚"] = -5,
    ["深夜清扫"] = -5,
    ["深夜清掃"] = -5,
    ["清扫"] = -5,
    ["清掃"] = -5,
    ["时间杀人"] = -5,
    ["時間殺人"] = -5,
    ["沉迷的"] = -5,
}

local NORMAL_F5_SLOW_PACK_AVOID_EN = {
    oppress = -5,
    tearful = -5,
    sweeping = -5,
    timekilling = -5,
    ["time killing"] = -5,
    addict = -5,
}

local function build_route_pack_overrides(route_id, floor, hard_mode)
    local packs = routes_data.get_floor_packs(route_id, floor)
    local ov_zh, ov_en = nil, nil
    if #packs > 0 then
        ov_zh, ov_en = {}, {}
        for idx, p in ipairs(packs) do
            local w = idx <= 2 and 3 or 2
            if is_ascii_key(p) then
                ov_en[p] = w
            else
                ov_zh[p] = w
            end
        end
    end
    if (not is_enabled(hard_mode)) and (tonumber(floor) or 0) == 5 then
        ov_zh = ov_zh or {}
        ov_en = ov_en or {}
        for k, v in pairs(NORMAL_F5_SLOW_PACK_AVOID_ZH) do
            if ov_zh[k] == nil then ov_zh[k] = v end
        end
        for k, v in pairs(NORMAL_F5_SLOW_PACK_AVOID_EN) do
            if ov_en[k] == nil then ov_en[k] = v end
        end
    end
    if route_id == "hos_ryoshu_solo_normal_route" then
        ov_zh = ov_zh or {}
        ov_en = ov_en or {}
        for k, v in pairs(FAST_NORMAL_PACK_OVERRIDES_ZH) do
            if ov_zh[k] == nil or v < 0 then ov_zh[k] = v end
        end
        for k, v in pairs(FAST_NORMAL_PACK_OVERRIDES_EN) do
            if ov_en[k] == nil or v < 0 then ov_en[k] = v end
        end
    end
    -- Low-starlight 15F pseudo-solo: avoid Regular Check-up reflect packs from F8 onward.
    if route_id == "hos_ryoshu_solo_15f_low_starlight_route" and (tonumber(floor) or 0) >= 8 then
        ov_zh = ov_zh or {}
        ov_en = ov_en or {}
        for k, v in pairs(CHECKUP_AVOID_PACKS_ZH) do ov_zh[k] = v end
        for k, v in pairs(CHECKUP_AVOID_PACKS_EN) do ov_en[k] = v end
    end
    -- F10–F15 extreme/high-adversity: avoid zero-frame unclashable AoE wipe packs.
    if is_enabled(hard_mode) and (tonumber(floor) or 0) >= 10 then
        ov_zh = ov_zh or {}
        ov_en = ov_en or {}
        for k, v in pairs(HIGH_FLOOR_AVOID_PACKS_ZH) do ov_zh[k] = v end
        for k, v in pairs(HIGH_FLOOR_AVOID_PACKS_EN) do ov_en[k] = v end
    end
    return ov_zh, ov_en
end

local function select_theme_pack_impl(hard_mode, floor, team_num, use_custom_theme_pack_weight, route_id)
    local loop_count = 30
    Auto.set_model("clam")
    local scale = cfg.set_win_size / 1080
    local current_language = auto_mod.path_manager.current_language
    local empty_list = { weights = {}, entries = {} }
    local theme_pack_list_zh = empty_list
    local theme_pack_list_en = empty_list
    if current_language == "zh_cn" then
        theme_pack_list_zh = theme_list.get_effective_theme_pack_list(hard_mode, "zh_cn", team_num, use_custom_theme_pack_weight)
    elseif current_language == "en" then
        theme_pack_list_en = theme_list.get_effective_theme_pack_list(hard_mode, "en", team_num, use_custom_theme_pack_weight)
    else
        theme_pack_list_zh = theme_list.get_effective_theme_pack_list(hard_mode, "zh_cn", team_num, use_custom_theme_pack_weight)
        theme_pack_list_en = theme_list.get_effective_theme_pack_list(hard_mode, "en", team_num, use_custom_theme_pack_weight)
    end
    local min_preferred = util.to_int(theme_list.preferred_thresholds)
    local ov_zh, ov_en = build_route_pack_overrides(route_id, floor, hard_mode)
    if ov_zh ~= nil then
        theme_pack_list_zh = apply_pack_overrides(theme_pack_list_zh, ov_zh)
        theme_pack_list_en = apply_pack_overrides(theme_pack_list_en, ov_en)
        min_preferred = math.max(min_preferred, 1)
    elseif not hard_mode and route_id == "hos_ryoshu_solo_normal_route" then
        theme_pack_list_zh = apply_pack_overrides(theme_pack_list_zh, FAST_NORMAL_PACK_OVERRIDES_ZH)
        theme_pack_list_en = apply_pack_overrides(theme_pack_list_en, FAST_NORMAL_PACK_OVERRIDES_EN)
        min_preferred = math.max(min_preferred, 1)
    end

    local unknown_raw = lookup_weight(theme_pack_list_zh, "未知")
    if unknown_raw == nil then unknown_raw = lookup_weight(theme_pack_list_en, "unknown") end
    if unknown_raw == nil then unknown_raw = -5 end
    local unknown_weight = util.to_int(unknown_raw)
    local refresh_times = 3
    if Auto.find_element("mirror/road_in_mir/legend_assets.png", { take_screenshot = true }) then
        return
    end

    local all_theme_pack = nil
    local weight_list = {}
    local pack_name = {}
    local chosen_pack = nil
    local chosen_weight = nil
    local prev_sig = nil
    local same_sig_count = 0
    local scans = 0
    local refreshes = 0
    local refresh_miss_count = 0
    local unknowns = 0
    local select_reason = "none"
    local DONE = {}

    local function step()
        if Auto.take_screenshot() == nil then
            return nil
        end

        local finished = false
        local ok, err = pcall(function()
            if floor == 5 and is_enabled(cfg.select_event_pack) then
                local packs = Auto.find_element("mirror/theme_pack/theme_pack_features.png", {
                    find_type = "image_with_multiple_targets",
                })
                all_theme_pack = packs
                if packs ~= nil and #packs > 0 then
                    sort_packs(all_theme_pack)
                    log.debug("选择卡包: " .. format_point(all_theme_pack[1]))
                    if not drag_select_pack(all_theme_pack[1]) then
                        back_init_menu_mod.back_init_menu()
                    else
                        log.info("此次主题包选择了最左边的（活动）卡包")
                        chosen_pack = "活动卡包"
                        select_reason = "event_pack"
                    end
                    finished = true
                    return
                end
            end
            weight_list = {}
            pack_name = {}
            local packs = Auto.find_element("mirror/theme_pack/theme_pack_features.png", {
                find_type = "image_with_multiple_targets",
                take_screenshot = true,
            })
            all_theme_pack = packs or {}
            if #all_theme_pack > 0 then
                scans = scans + 1
                -- @debug-begin
                local _dbg_scan_t0 = Auto.wall_s()
                log.debug(string.format("[theme_pack:dbg] scan=#%d packs=%d refresh_left=%d min_pref=%d", scans, #all_theme_pack, refresh_times, min_preferred))
                -- @debug-end
                if floor == 5 and is_enabled(cfg.skip_event_pack) then
                    sort_packs(all_theme_pack)
                    table.remove(all_theme_pack, 1)
                end
                for _, pack in ipairs(all_theme_pack) do
                    local px, py = pack[1], pack[2]
                    local win_size = cfg.set_win_size
                    local crop = {
                        math.max(px - 210 * scale, 0),
                        math.max(py - 60 * scale, 0),
                        math.min(px + 60 * scale, win_size * 16 / 9),
                        math.min(py + 390 * scale, win_size),
                    }
                    local result = Auto.find_language_text(theme_pack_list_zh, theme_pack_list_en, crop)
                    if type(result) == "table" and result._is_text_match == true then
                        weight_list[#weight_list + 1] = result.value
                        pack_name[#pack_name + 1] = result.text
                        log.debug(string.format("[theme_pack:dbg] card crop=[%.0f,%.0f,%.0f,%.0f] match='%s' w=%s", crop[1], crop[2], crop[3], crop[4], tostring(result.text), tostring(result.value)))
                    else
                        local fuzzy_hit = nil
                        local raw_items = nil
                        if type(Auto.get_text_from_screenshot) == "function" then
                            local ok_r, res_r = pcall(Auto.get_text_from_screenshot, crop, { only_text = true })
                            if not ok_r then
                                if util.is_cancel(res_r) then error(res_r, 0) end
                            else
                                raw_items = res_r
                                if current_language ~= "en" then
                                    fuzzy_hit = fuzzy_match_theme_pack(raw_items, theme_pack_list_zh)
                                end
                            end
                        end
                        if fuzzy_hit ~= nil then
                            weight_list[#weight_list + 1] = fuzzy_hit.value
                            pack_name[#pack_name + 1] = fuzzy_hit.text
                            log.info(string.format(
                                "[ocr_fuzzy] slot=theme_pack raw='%s' -> '%s' (d=%s) key='%s' w=%s",
                                util.utf8_trunc(fuzzy_hit.raw, 48), fuzzy_hit.canonical,
                                tostring(fuzzy_hit.dist), tostring(fuzzy_hit.text), tostring(fuzzy_hit.value)
                            ))
                        else
                            unknowns = unknowns + 1
                            weight_list[#weight_list + 1] = unknown_weight
                            pack_name[#pack_name + 1] = "unknown"
                            if type(raw_items) == "table" then
                                log.info("[theme_pack] unknown raw='" .. util.utf8_trunc(table.concat(raw_items.txts or raw_items, " "), 80) .. "'")
                            elseif type(raw_items) == "string" and raw_items ~= "" then
                                log.info("[theme_pack] unknown raw='" .. util.utf8_trunc(raw_items, 80) .. "'")
                            end
                        end
                    end
                end

                local max_weight = list_max(weight_list)
                local cur_sig = format_weight_pairs(pack_name, weight_list)
                local norm_sig = format_sorted_sig(pack_name, weight_list)
                if norm_sig == prev_sig then
                    same_sig_count = same_sig_count + 1
                else
                    prev_sig = norm_sig
                    same_sig_count = 1
                end
                log.info(string.format(
                    "第%s层候选卡包权重(%s): %s",
                    tostring(floor), tostring(route_id or "default"), cur_sig
                ))
                -- @debug-begin
                log.debug(string.format(
                    "[theme_pack:dbg] scan=#%d ocr_dt=%.2fs max_w=%s same_sig=%d",
                    scans, Auto.wall_s() - _dbg_scan_t0, tostring(max_weight), same_sig_count
                ))
                -- @debug-end
                local repeated_suboptimal = max_weight < min_preferred and same_sig_count >= 2
                local has_route_prefs = ov_zh ~= nil and #routes_data.get_floor_packs(route_id, floor) > 0
                if should_select_immediately(max_weight, min_preferred, has_route_prefs, refresh_times) or repeated_suboptimal then
                    local max_index = list_index(weight_list, max_weight)
                    local pack = all_theme_pack[max_index]
                    local preview_name = tostring(pack_name[max_index])
                    -- @debug-begin
                    if (not repeated_suboptimal or (max_weight > 0 and max_weight < min_preferred))
                        and max_weight < min_preferred
                        and type(Auto.debug_capture) == "function"
                    then
                        Auto.debug_capture("misc", "pack_low_weight_f" .. tostring(floor), nil, { chosen = preview_name, max_weight = max_weight, reason = "pre_drag" }, floor)
                    end
                    -- @debug-end
                    log.debug("选择卡包: " .. format_point(pack))
                    if not drag_select_pack(pack) then
                        select_reason = "drag_fail"
                        back_init_menu_mod.back_init_menu()
                    else
                        chosen_pack = preview_name
                        chosen_weight = max_weight
                        if repeated_suboptimal and (max_weight > 0 or max_weight <= -5) then
                            select_reason = "repeated_suboptimal"
                            log.info(string.format(
                                "第%s层候选连续%d次未变化(最高权重=%s)，直接选择最高权重主题包\n此次选择卡包关键词：%s",
                                tostring(floor), same_sig_count, tostring(max_weight), chosen_pack
                            ))
                        elseif max_weight < min_preferred then
                            select_reason = repeated_suboptimal and "repeated_suboptimal" or "all_le_zero"
                            log.info(string.format(
                                "第%s层候选卡包权重全部≤0，直接选择最高权重主题包\n此次选择卡包关键词：%s",
                                tostring(floor), chosen_pack
                            ))
                        else
                            select_reason = "preferred"
                            log.info("此次选择卡包关键词：" .. chosen_pack)
                        end
                    end
                    finished = true
                    return
                end
            end
        end)
        if not ok then
            if util.is_cancel(err) then error(err, 0) end
            log.error("识别主题包出错:" .. tostring(err))
            return nil
        end
        if finished then return DONE end

        if refresh_times > 0 then
            if Auto.click_element("mirror/theme_pack/refresh_assets.png") then
                refresh_times = refresh_times - 1
                refreshes = refreshes + 1
                refresh_miss_count = 0
                Auto.mouse_to_blank()
                Auto.sleep(1.2)
                local c_deadline = Auto.now_s() + 3.0
                while Auto.now_s() < c_deadline do
                    if Auto.take_screenshot() ~= nil and Auto.find_element("base/connecting_assets.png", { threshold = 0.80 }) then
                        Auto.sleep(0.25)
                    else
                        break
                    end
                end
                return nil
            end
            refresh_miss_count = refresh_miss_count + 1
            if refresh_miss_count >= 2 then
                log.info(string.format(
                    "[theme_pack F%s] 连续%d次未命中刷新按钮，停止空扫直接选择最高权重主题包",
                    tostring(floor), refresh_miss_count
                ))
                refresh_times = 0
            end
        end
        if refresh_times > 0 and loop_count < 15 then
            Auto.mouse_to_blank({ move_back = false })
        end

        if refresh_times <= 0 then
            local ok_b, err_b = pcall(function()
                local max_weight = list_max(weight_list)
                local max_index = list_index(weight_list, max_weight)
                local pack = all_theme_pack[max_index]
                log.debug("选择卡包: " .. format_point(pack))
                if not drag_select_pack(pack) then
                    select_reason = "drag_fail"
                    back_init_menu_mod.back_init_menu()
                    return
                end
                chosen_pack = tostring(pack_name[max_index])
                chosen_weight = max_weight
                select_reason = "exhausted"
                log.debug("无匹配最低阈值的主题包，选择最高权重主题包")
                log.info("无匹配最低阈值的主题包，选择最高权重主题包\n此次选择卡包关键词：" .. chosen_pack)
            end)
            if not ok_b then
                if util.is_cancel(err_b) then error(err_b, 0) end
                log.error("选择主题包出错:" .. tostring(err_b) .. ",尝试回到初始界面")
                back_init_menu_mod.back_init_menu()
            end
            return DONE
        end

        loop_count = loop_count - 1
        if loop_count < 20 then Auto.set_model("normal") end
        if loop_count < 10 then Auto.set_model("aggressive") end
        if loop_count < 0 then
            select_reason = "timeout"
            log.error("无法选取主题包,尝试回到初始界面")
            back_init_menu_mod.back_init_menu()
            return DONE
        end
        return nil
    end

    while step() ~= DONE do end
    return chosen_pack, {
        weight = chosen_weight,
        reason = select_reason,
        scans = scans,
        refreshes = refreshes,
        unknowns = unknowns,
    }
end

local function select_theme_pack(hard_mode, floor, team_num, use_custom_theme_pack_weight, route_id)
    log.info("开始执行 选择镜牢主题包")
    local start_time = Auto.wall_s()
    local result, stats = select_theme_pack_impl(
        hard_mode == true,
        floor,
        team_num,
        use_custom_theme_pack_weight == true,
        route_id
    )
    local dt = Auto.wall_s() - start_time
    if type(stats) == "table" then
        log.info(string.format(
            "[theme_pack F%s] chosen='%s' w=%s reason=%s scans=%d refreshes=%d unknowns=%d dt=%.2fs",
            tostring(floor or 0),
            tostring(result or ""),
            tostring(stats.weight),
            tostring(stats.reason or "none"),
            tonumber(stats.scans) or 0,
            tonumber(stats.refreshes) or 0,
            tonumber(stats.unknowns) or 0,
            dt
        ))
    end
    local msg = "结束执行 选择镜牢主题包"
    log.info(msg)
    log.debug(msg .. " 耗时:" .. util.format_hms(dt))
    return result
end

M._drag_select_pack = drag_select_pack
M._format_sorted_sig = format_sorted_sig
M._apply_pack_overrides = apply_pack_overrides
M._build_route_pack_overrides = build_route_pack_overrides
M._fuzzy_match_theme_pack = fuzzy_match_theme_pack
M._should_select_immediately = should_select_immediately
M.FAST_NORMAL_PACK_OVERRIDES_ZH = FAST_NORMAL_PACK_OVERRIDES_ZH
M.FAST_NORMAL_PACK_OVERRIDES_EN = FAST_NORMAL_PACK_OVERRIDES_EN
M.get_theme_pack_difficulty = get_theme_pack_difficulty
M.switch_theme_pack_difficulty = switch_theme_pack_difficulty
M.select_theme_pack = select_theme_pack

util.register("shared.mirror.select_theme_pack", M)
return M
