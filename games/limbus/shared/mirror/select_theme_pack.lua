-- select_theme_pack.lua: select the mirror dungeon theme pack.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local theme_list = cfg_mod.theme_list
local back_init_menu_mod = require("shared.system.back_init_menu")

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

local function select_theme_pack_impl(hard_mode, floor, team_num, use_custom_theme_pack_weight)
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
                    else
                        weight_list[#weight_list + 1] = unknown_weight
                        pack_name[#pack_name + 1] = "unknown"
                    end
                end

                local max_weight = list_max(weight_list)
                log.debug("当前主题包权重列表：" .. format_weight_pairs(pack_name, weight_list))
                if max_weight >= util.to_int(theme_list.preferred_thresholds) then
                    local max_index = list_index(weight_list, max_weight)
                    local pack = all_theme_pack[max_index]
                    log.debug("选择卡包: " .. format_point(pack))
                    if not drag_select_pack(pack) then
                        back_init_menu_mod.back_init_menu()
                    else
                        log.info("此次选择卡包关键词：" .. tostring(pack_name[max_index]))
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

        if refresh_times >= 0 and Auto.click_element("mirror/theme_pack/refresh_assets.png") then
            refresh_times = refresh_times - 1
            Auto.mouse_to_blank()
            Auto.sleep(1)
            return nil
        end
        if refresh_times >= 0 and loop_count < 15 then
            Auto.mouse_to_blank({ move_back = false })
        end

        if refresh_times <= 0 then
            local ok_b, err_b = pcall(function()
                local max_weight = list_max(weight_list)
                local max_index = list_index(weight_list, max_weight)
                local pack = all_theme_pack[max_index]
                log.debug("选择卡包: " .. format_point(pack))
                if not drag_select_pack(pack) then
                    back_init_menu_mod.back_init_menu()
                    return
                end
                log.debug("无匹配最低阈值的主题包，选择最高权重主题包")
                log.info("无匹配最低阈值的主题包，选择最高权重主题包\n此次选择卡包关键词：" .. tostring(pack_name[max_index]))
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
            log.error("无法选取主题包,尝试回到初始界面")
            back_init_menu_mod.back_init_menu()
            return DONE
        end
        return nil
    end

    while step() ~= DONE do end
end

local function select_theme_pack(hard_mode, floor, team_num, use_custom_theme_pack_weight)
    log.info("开始执行 选择镜牢主题包")
    local start_time = Auto.wall_s()
    local result = select_theme_pack_impl(
        hard_mode == true,
        floor,
        team_num,
        use_custom_theme_pack_weight == true
    )
    local msg = "结束执行 选择镜牢主题包"
    log.info(msg)
    log.debug(msg .. " 耗时:" .. util.format_hms(Auto.wall_s() - start_time))
    return result
end

M._drag_select_pack = drag_select_pack
M.get_theme_pack_difficulty = get_theme_pack_difficulty
M.switch_theme_pack_difficulty = switch_theme_pack_difficulty
M.select_theme_pack = select_theme_pack

util.register("shared.mirror.select_theme_pack", M)
return M
