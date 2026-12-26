-- luxcavation.lua: enter EXP / thread luxcavation stages (native rewrite of
-- tasks/daily/luxcavation).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local back_init_menu_mod = require("shared.system.back_init_menu")
local cfg = cfg_mod.cfg

local M = {}

local function format_points(points)
    local parts = {}
    for i = 1, #points do
        local p = points[i]
        parts[i] = "(" .. tostring(p[1]) .. ", " .. tostring(p[2]) .. ")"
    end
    return "[" .. table.concat(parts, ", ") .. "]"
end

local function filter_right_half_sorted(points, min_x)
    local filtered = {}
    if points ~= nil then
        for i = 1, #points do
            if points[i][1] >= min_x then
                filtered[#filtered + 1] = points[i]
            end
        end
    end
    return util.sorted(filtered, function(p)
        return p[2]
    end, true)
end

local function _prepare_continuous_combat_count(combat_count, log_prefix, box_position)
    combat_count = math.floor(tonumber(combat_count) or 1)
    log_prefix = log_prefix or ""
    if box_position ~= nil then
        Auto.mouse_click({ box_position[1], box_position[2] })
    else
        local pos = Auto.find_element("luxcavation/thread_continuous_combat_show_box.png", { threshold = 0.85 })
        if not pos then
            log.debug(log_prefix .. "未找到连续战斗设置入口")
            return false
        end
        Auto.mouse_click({ pos[1], pos[2] })
    end

    local up_button = nil
    for attempt = 1, 2 do
        Auto.sleep(attempt == 1 and 0.4 or 0.2)
        up_button = Auto.find_element(
            "luxcavation/continuous_combat_up_box.png",
            { threshold = 0.85, take_screenshot = true }
        )
        if up_button then
            break
        end
    end

    if not up_button then
        log.debug(log_prefix .. "未找到连续战斗增加按钮")
        return false
    end

    for _ = 1, combat_count - 1 do
        Auto.mouse_click({ up_button[1], up_button[2] })
        Auto.sleep(0.1)
    end

    log.debug(log_prefix .. "连续战斗次数已设置为 " .. tostring(combat_count) .. " 次")
    return true
end

local function EXP_luxcavation(combat_count)
    combat_count = math.floor(tonumber(combat_count) or 1)
    local loop_count = 30
    Auto.set_model("clam")
    while true do
        local action = nil
        -- One pass of the main loop: returns "continue", "break", or nil (iteration finished).
        local function step()
            -- 自动截图
            if Auto.take_screenshot() == nil then
                return "continue"
            end
            if Auto.find_element("teams/identify_assets.png") then
                return "break"
            end
            if Auto.find_element("home/first_prompt_assets.png", { model = "clam" })
                and (Auto.find_element("home/back_assets.png", { model = "normal" })
                    or Auto.find_element("home/back2_assets.png", { model = "normal" }))
                and not Auto.find_element("luxcavation/exp_enter.png", { threshold = 0.85 }) then
                Auto.key_press("esc")
                return "continue"
            end
            if Auto.find_element("luxcavation/exp_enter.png", { threshold = 0.85, take_screenshot = true }) then
                local level = Auto.find_element("luxcavation/exp_enter.png", { find_type = "image_with_multiple_targets" })
                if level and #level > 0 then
                    level = util.sorted(level, function(x)
                        return x[1]
                    end, true)
                    local scale = (tonumber(cfg.set_win_size) or 1440) / 1440
                    log.debug("经验本检测到 " .. tostring(#level) .. " 个关卡入口: " .. format_points(level))
                    for lv_idx, lv in ipairs(level) do
                        local skip_level = false
                        if combat_count > 1 then
                            local box_position = { lv[1] + 300 * scale, lv[2] - 450 * scale }
                            if not _prepare_continuous_combat_count(combat_count, "EXP", box_position) then
                                log.debug("经验本第 " .. tostring(lv_idx) .. " 关连续战斗设置失败，降级尝试下一关")
                                skip_level = true
                            end
                        end

                        if not skip_level then
                            local select_team = false
                            for attempt = 1, 3 do
                                log.debug("经验本尝试第 " .. tostring(lv_idx) .. " 关 (x=" .. tostring(lv[1]) .. ", y=" .. tostring(lv[2]) .. "), 第 " .. tostring(attempt) .. "/3 次")
                                Auto.mouse_click({ lv[1], lv[2] })
                                Auto.sleep(1)
                                Auto.mouse_to_blank()
                                for _ = 1, 3 do
                                    if Auto.find_element("teams/identify_assets.png", { take_screenshot = true })
                                        or Auto.find_element("home/first_prompt_assets.png", { model = "clam", take_screenshot = true }) then
                                        log.debug("经验本第 " .. tostring(lv_idx) .. " 关点击成功，已进入编队界面")
                                        select_team = true
                                        break
                                    end
                                end
                                if select_team then
                                    break
                                end
                            end
                            if select_team then
                                break
                            end
                            log.debug("经验本第 " .. tostring(lv_idx) .. " 关 3 次尝试均未进入编队，降级尝试下一关")
                        end
                    end
                end
            end
            if Auto.click_element("home/luxcavation_assets.png") then
                return "continue"
            end
            if Auto.find_element("home/inferno_bus_assets.png") and not Auto.find_element("home/luxcavation_assets.png") then
                Auto.sleep(1)
                if not Auto.find_element("home/luxcavation_assets.png") then
                    Auto.click_element("home/window_assets.png")
                    return "continue"
                end
            end
            if Auto.find_element("base/renew_confirm_assets.png", { model = "clam" })
                and Auto.find_element("home/drive_assets.png", { model = "normal" }) then
                Auto.click_element("base/renew_confirm_assets.png")
                back_init_menu_mod.back_init_menu()
                return "continue"
            end
            if Auto.click_element("home/drive_assets.png") then
                Auto.sleep(0.5)
                return "continue"
            end
            Auto.mouse_to_blank()
            return nil
        end
        action = step()
        if action == "break" then
            break
        end
        if action ~= "continue" then
            loop_count = loop_count - 1
            if loop_count < 20 then
                Auto.set_model("normal")
            end
            if loop_count < 10 then
                Auto.set_model("aggressive")
            end
            if loop_count < 0 then
                log.error("无法进入经验本,不能进行下一步,此次经验本无效")
                break
            end
        end
    end
end

local function thread_luxcavation(combat_count)
    combat_count = math.floor(tonumber(combat_count) or 1)
    local function _click_level_targets(level, log_prefix)
        for lv_idx, lv in ipairs(level) do
            for attempt = 1, 3 do
                log.debug(log_prefix .. "尝试第 " .. tostring(lv_idx) .. " 关 (x=" .. tostring(lv[1]) .. ", y=" .. tostring(lv[2]) .. "), 第 " .. tostring(attempt) .. "/3 次")
                Auto.mouse_click({ lv[1], lv[2] })
                Auto.sleep(1)
                Auto.mouse_to_blank()
                for _ = 1, 3 do
                    if Auto.find_element("teams/identify_assets.png", { take_screenshot = true })
                        or Auto.find_element("home/first_prompt_assets.png", { model = "clam", take_screenshot = true }) then
                        log.debug(log_prefix .. "第 " .. tostring(lv_idx) .. " 关点击成功，已进入编队界面")
                        return true
                    end
                end
            end
            log.debug(log_prefix .. "第 " .. tostring(lv_idx) .. " 关 3 次尝试均未进入编队，降级尝试下一关")
        end
        return false
    end

    local loop_count = 30
    local continuous_combat_set = false
    Auto.set_model("clam")
    while true do
        local action = nil
        local function step()
            -- 自动截图
            if Auto.take_screenshot() == nil then
                return "continue"
            end
            if Auto.find_element("teams/identify_assets.png") then
                return "break"
            end
            if Auto.find_element("home/first_prompt_assets.png", { model = "clam" })
                and (Auto.find_element("home/back_assets.png", { model = "normal" })
                    or Auto.find_element("home/back2_assets.png", { model = "normal" }))
                and not Auto.find_element("luxcavation/thread_enter_up80_assets.png")
                and not Auto.find_element("luxcavation/thread_consume.png") then
                Auto.key_press("esc")
                return "continue"
            end
            local thread_enter = Auto.find_element("luxcavation/thread_enter_up80_assets.png")
            if thread_enter then
                local scale = (tonumber(cfg.set_win_size) or 1440) / 1440
                -- 纽本连战次数框位于外层纺锤卡片，需在进入关卡列表前设置。
                if combat_count > 1 and not continuous_combat_set then
                    if not _prepare_continuous_combat_count(combat_count, "Thread") then
                        log.debug("纽本连续战斗设置失败，重新检测")
                        return "continue"
                    end
                    continuous_combat_set = true
                end
                Auto.mouse_click({ thread_enter[1], thread_enter[2] + 80 * scale })
                -- 关卡列表弹出后光标正停在最下面一行上，悬停变深色会让模板匹配漏掉它；之后的拖动会把光标移回原处。
                Auto.mouse_to_blank()
                Auto.sleep(0.5)
                local pos = Auto.find_element("luxcavation/thread_consume.png", { take_screenshot = true })
                if pos then
                    local scroll_bar = Auto.find_element("luxcavation/thread_scroll_bar.png")
                    if scroll_bar then
                        Auto.mouse_drag_down({ scroll_bar[1], scroll_bar[2] }, { reverse = 2 })
                    else
                        log.debug("未找到滚动条，通过滑动下滑")
                        Auto.mouse_drag_down({ pos[1], pos[2] }, { reverse = -2 })
                    end

                    local level = Auto.find_element("luxcavation/thread_consume.png", {
                        find_type = "image_with_multiple_targets",
                        take_screenshot = true,
                    })
                    -- 只识别右半屏幕
                    local min_x = (tonumber(cfg.set_win_size) or 1440) / 2
                    level = filter_right_half_sorted(level, min_x)
                    if #level > 0 then
                        log.debug("纽本检测到 " .. tostring(#level) .. " 个关卡入口: " .. format_points(level))
                        _click_level_targets(level, "纽本")
                    else
                        -- 处理下方所有关卡未解锁的情况
                        level = nil
                        local slide_times = 0
                        local x = math.floor(1300 * scale)
                        local y = math.floor(960 * scale)
                        local dy = math.floor(200 * scale)

                        while not level do
                            Auto.mouse_drag({ x, y }, { drag_time = 0.5, dy = dy })
                            local found = Auto.find_element("luxcavation/thread_consume.png", {
                                find_type = "image_with_multiple_targets",
                                take_screenshot = true,
                            })
                            if found and #found > 0 then
                                local mx = (tonumber(cfg.set_win_size) or 1440) / 2
                                local filtered = filter_right_half_sorted(found, mx)
                                if #filtered > 0 then
                                    level = filtered
                                else
                                    level = nil
                                end
                            else
                                level = nil
                            end
                            if level then
                                break
                            end
                            slide_times = slide_times + 1
                            if slide_times > 10 then
                                break
                            end
                        end
                        if not level then
                            return "continue"
                        end

                        log.debug("纽本(滑动后)检测到 " .. tostring(#level) .. " 个关卡入口: " .. format_points(level))
                        _click_level_targets(level, "纽本(滑动后)")
                    end
                else
                    log.debug("纽本未找到关卡消耗锚点")
                end
                return "continue"
            end
            if Auto.click_element("luxcavation/thread_assets.png") then
                Auto.sleep(0.5)
                return "continue"
            end
            if Auto.click_element("home/luxcavation_assets.png") then
                return "continue"
            end
            if Auto.find_element("home/inferno_bus_assets.png") and not Auto.find_element("home/luxcavation_assets.png") then
                Auto.sleep(1)
                if not Auto.find_element("home/luxcavation_assets.png") then
                    Auto.click_element("home/window_assets.png")
                    return "continue"
                end
            end
            if Auto.find_element("base/renew_confirm_assets.png", { model = "clam" })
                and Auto.find_element("home/drive_assets.png", { model = "normal" }) then
                Auto.click_element("base/renew_confirm_assets.png")
                back_init_menu_mod.back_init_menu()
                return "continue"
            end
            if Auto.click_element("home/drive_assets.png") then
                Auto.sleep(0.5)
                return "continue"
            end
            Auto.mouse_to_blank()
            return nil
        end
        action = step()
        if action == "break" then
            break
        end
        if action ~= "continue" then
            loop_count = loop_count - 1
            if loop_count < 20 then
                Auto.set_model("normal")
            end
            if loop_count < 10 then
                Auto.set_model("aggressive")
            end
            if loop_count < 0 then
                log.error("无法进入纽本,不能进行下一步,此次纽本无效")
                break
            end
        end
    end
end

M._prepare_continuous_combat_count = _prepare_continuous_combat_count
M.EXP_luxcavation = EXP_luxcavation
M.thread_luxcavation = thread_luxcavation

util.register("shared.daily.luxcavation", M)
return M
