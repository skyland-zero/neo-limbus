-- make_enkephalin_module.lua: convert stamina into enkephalin modules (native rewrite of
-- tasks/base/make_enkephalin_module).
--
-- Public API:
--   get_the_timing(return_time)            -- return_time: bool (optional)
--   get_current_enkephalin()               -- number or nil
--   make_enkephalin_module(opts)           -- opts: { cancel=, skip=, task_name=, on_stall= }
--   lunacy_to_enkephalin(times)            -- number

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local task_hooks_mod = require("shared.runtime.task_hooks")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local cfg = cfg_mod.cfg

local M = {}

local function with_task_log(task_name, fn)
    log.info("开始执行 " .. task_name)
    local ok, result = pcall(fn)
    if not ok then
        error(result, 0)
    end
    log.info("结束执行 " .. task_name)
    return result
end

local function parse_int(s)
    s = tostring(s or "")
    local trimmed = string.match(s, "^%s*(.-)%s*$") or ""
    if not string.match(trimmed, "^[+-]?%d+$") then
        error("invalid integer: '" .. tostring(s) .. "'", 0)
    end
    return tonumber(trimmed)
end

local function get_task_hooks()
    local hooks = task_hooks_mod.get_task_hooks()
    if type(hooks) == "table" then
        return hooks
    end
    return {}
end

local is_enabled = util.is_enabled

local function get_the_timing(return_time)
    return_time = return_time == true
    local module_position = Auto.find_element("enkephalin/lunacy_assets.png", { take_screenshot = true })
    if module_position then
        local my_scale = (tonumber(cfg.set_win_size) or 1440) / 1440
        local bbox = {
            module_position[1] - 200 * my_scale,
            module_position[2] + 150 * my_scale,
            module_position[1] + 600 * my_scale,
            module_position[2] + 220 * my_scale,
        }
        local ocr_result = Auto.find_text_element(nil, bbox, { only_text = true })
        local s = ""
        if ocr_result ~= nil then
            local ok, result = pcall(function()
                for _, ocr in ipairs(ocr_result) do
                    s = s .. tostring(ocr)
                end
                if string.find(s, ":", 1, true) then
                    local parts = util.split(s, ":")
                    local minute = parse_int(string.sub(parts[1] or "", -2))
                    local seconds = parse_int(string.sub(parts[2] or "", 1, 2))
                    if return_time then
                        return { minute * 60 + seconds }
                    end
                    if minute >= 5 and seconds >= 20 then
                        log.debug("生成下一点体力的时间为" .. tostring(minute) .. "分" .. tostring(seconds) .. "秒，符合葛朗台模式操作")
                        return { true }
                    end
                end
                return nil
            end)
            if not ok then
                if util.is_cancel(result) then error(result, 0) end
                return false
            end
            if result ~= nil then
                return result[1]
            end
        end
        return false
    end
end

local function get_current_enkephalin()
    local enkephalin_bbox = Auto.get_bbox("enkephalin/enkephalin_now_bbox.png")
    if enkephalin_bbox == nil then
        return nil
    end
    -- 二值化可能抹掉斜杠或深色数字。先用同一帧的灰度图重试，省去等待下一帧的时间。
    local schedule = { { 110, false }, { 110, false }, { 150 } }
    for _, thresholds in ipairs(schedule) do
        local ok, result = pcall(function()
            local screenshot = Auto.take_screenshot()
            if screenshot == nil then
                return nil
            end
            local crop_img = { __img = true, crop = enkephalin_bbox, gray = true }
            for _, threshold in ipairs(thresholds) do
                local image = crop_img
                if threshold ~= false then
                    image = Auto.threshold_img(crop_img, threshold)[2]
                end
                local ocr_res = Auto.ocr_img(image)
                local texts = (ocr_res and ocr_res.txts) or {}
                local text = table.concat(texts, "")
                text = string.gsub(text, " ", "")
                -- 只取斜杠左边的完整数字，容忍斜杠前的杂点和右侧的箭头。
                local match = string.match(text, "^(%d+)%.?[/／]")
                if match then
                    return { util.to_int(match) }
                end
                -- 高阈值下可能只剩当前值。拒绝把漏掉斜杠的两组数字拼成一个值。
                if threshold == 150 and #texts == 1 then
                    local first = util.strip(texts[1] or "")
                    if string.match(first, "^%d%d?%d?$") then
                        return { parse_int(text) }
                    end
                end
            end
            return nil
        end)
        if not ok then
            if util.is_cancel(result) then error(result, 0) end
            log.debug("读取当前体力失败，尝试下一帧")
        elseif result ~= nil then
            return result[1]
        end
    end
    return nil
end

local function parse_modules_text(text)
    if type(text) ~= "string" then return nil end
    local clean = string.gsub(util.to_ascii_digits(text), "%s+", "")
    if string.match(clean, "^%d%d?%d?%d?$") then
        return tonumber(clean)
    end
    return nil
end

local function get_current_modules()
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local box_pos = Auto.find_element("home/enkephalin_box_assets.png", { threshold = 0.72, take_screenshot = true })
    if not box_pos then
        return nil
    end
    local mod_bbox = {
        math.floor(w * 0.330),
        math.floor(h * 0.872),
        math.floor(w * 0.378),
        math.floor(h * 0.913),
    }
    for _ = 1, 2 do
        local ok, val = pcall(function()
            if Auto.take_screenshot() == nil then return nil end
            local res = Auto.ocr_canvas({ crop = mod_bbox, invert = false })
            local txts = (type(res) == "table" and (res.txts or res)) or {}
            local joined = {}
            for i = 1, #txts do joined[i] = tostring(txts[i]) end
            return parse_modules_text(table.concat(joined, ""))
        end)
        if not ok then
            if util.is_cancel(val) then error(val, 0) end
        elseif val ~= nil then
            return val
        end
    end
    return nil
end

local function required_mirror_modules(hard_mode, no_weekly_bonuses, hard_single_bonus, save_rewards)
    if is_enabled(hard_mode) and is_enabled(save_rewards) then
        return 0
    end
    if is_enabled(no_weekly_bonuses) then
        return 5
    end
    if is_enabled(hard_mode) then
        return is_enabled(hard_single_bonus) and 6 or 18
    end
    return 5
end

local function make_enkephalin_module(opts)
    local req = opts or {}
    local cancel = req.cancel ~= false
    local skip = req.skip ~= false
    local task_name = req.task_name or "体力换饼"
    local on_stall = req.on_stall

    return with_task_log("体力换饼", function()
        if skip and is_enabled(cfg.skip_enkephalin) then
            return
        end
        local start_time = Auto.wall_s()
        local last_log_time = nil
        local first_popup_warning = true
        local use_lunacy_threshold = 0.8
        local all_in_threshold = 0.8
        local popup_marker_threshold = 0.7
        local open_panel_click_cooldown = 0.5
        local last_open_panel_click_time = 0.0

        while true do
            local now_time = Auto.wall_s()
            local restore_time = Auto.get_restore_time()
            if restore_time ~= nil then
                start_time = math.max(start_time, restore_time)
            end
            local elapsed = now_time - start_time
            if elapsed > 20 and elapsed < 60 and util.to_int(elapsed) % 10 == 0 then
                if last_log_time == nil or now_time - last_log_time > 5 then
                    local msg = "已尝试" .. tostring(task_name) .. "超过" .. tostring(util.to_int(elapsed)) .. "秒，如果非电脑硬件配置不足，请确认是否执行了正确的语言配置"
                    log.warning(msg)
                    last_log_time = now_time
                end
            end
            if elapsed > 60 then
                if first_popup_warning and (last_log_time == nil or now_time - last_log_time > 5) then
                    -- only do it once
                    first_popup_warning = false
                    log.warning("已尝试" .. tostring(task_name) .. "超过1分钟，脚本将停止运行，请先检查语言配置，或检查电脑配置是否支持")
                    local message = "脚本卡死在" .. tostring(task_name) .. "，请检查语言配置，或检查电脑配置是否支持"
                    local stall_callback = on_stall
                    if not stall_callback then
                        stall_callback = get_task_hooks().on_enkephalin_stall
                    end
                    if stall_callback ~= nil then
                        stall_callback(message)
                    end
                end
            end
            -- 自动截图
            if Auto.take_screenshot() ~= nil then
                Auto.mouse_to_blank()
                if Auto.find_element("base/update_close_assets.png", { model = "clam" })
                    and Auto.find_element("home/drive_assets.png", { model = "normal" }) then
                    Auto.click_element("base/update_close_assets.png")
                    back_init_menu_mod.back_init_menu()
                    start_time = Auto.wall_s()
                elseif Auto.find_element("base/renew_confirm_assets.png", { model = "clam" })
                    and Auto.find_element("home/drive_assets.png", { model = "normal" }) then
                    Auto.click_element("base/renew_confirm_assets.png")
                    back_init_menu_mod.back_init_menu()
                    start_time = Auto.wall_s()
                else
                    local panel_visible = (
                        Auto.find_element("enkephalin/use_lunacy_assets.png", { threshold = use_lunacy_threshold })
                        or Auto.find_element("enkephalin/enkephalin_cancel_assets.png", { threshold = popup_marker_threshold })
                        or Auto.find_element("enkephalin/all_in_assets.png", { threshold = all_in_threshold })
                    ) and true or false
                    if not panel_visible then
                        if now_time - last_open_panel_click_time >= open_panel_click_cooldown
                            and Auto.click_element("home/enkephalin_box_assets.png", { threshold = 0.75, offset = false }) then
                            last_open_panel_click_time = now_time
                            Auto.sleep(0.5)
                        end
                    elseif Auto.click_element("enkephalin/all_in_assets.png", { threshold = all_in_threshold }) then
                        Auto.sleep(0.2)
                        if Auto.take_screenshot() ~= nil then
                            Auto.click_element("enkephalin/enkephalin_confirm_assets.png")
                            Auto.sleep(0.4)
                            if retry_mod.retry() == false then
                                log.error(tostring(task_name) .. "时因网络原因执行失败")
                                return false
                            end
                            if cancel then
                                Auto.click_element("enkephalin/enkephalin_cancel_assets.png")
                            end
                            if type(Auto.record_stat) == "function" then
                                Auto.record_stat({
                                    kind = "daily",
                                    daily_type = "enkephalin",
                                    count = 1,
                                    duration_s = math.max(0, Auto.wall_s() - start_time),
                                })
                            end
                            return true
                        end
                    else
                        -- 如果可见换体界面但不可见全换按钮, 则说明上次操作未恢复初始界面
                        if not Auto.click_element("enkephalin/enkephalin_cancel_assets.png") then
                            Auto.mouse_click_blank({ times = 1 })
                        end
                        Auto.sleep(0.2)
                    end
                end
            end
        end
    end)
end

local function lunacy_to_enkephalin(times)
    times = tonumber(times) or 0
    return with_task_log("狂气换体", function()
        make_enkephalin_module({ cancel = false, skip = false, task_name = "狂气换体" })
        Auto.click_element("enkephalin/use_lunacy_assets.png")
        Auto.sleep(0.5)
        local Grandet = false
        local lunacy_map = { [1] = "26", [2] = "52", [3] = "78" }
        local forward = true
        -- 前向模式标识 处于判断当前换体次数时
        local time = 1
        while time < times + 1 do
            local broke = false
            if Auto.take_screenshot() == nil then
                Auto.sleep(0.5)
                if Auto.take_screenshot() == nil then
                    log.error("狂气换体时截图失败")
                    broke = true
                end
            end
            if not broke then
                local used_lunacy = lunacy_map[time]
                if not used_lunacy then
                    log.error("无法识别的狂气换体次数: " .. tostring(time))
                    broke = true
                else
                    local lunacy_asset = "enkephalin/lunacy_spend_" .. used_lunacy .. "_assets.png"
                    local continued = false
                    if Auto.find_element(lunacy_asset) then
                        forward = false
                        -- 葛朗台模式
                        if is_enabled(cfg.Dr_Grandet_mode) then
                            while get_the_timing() == false do
                                if Grandet then break end
                                Auto.sleep(2)
                            end
                            Grandet = true
                        end
                        Auto.click_element("enkephalin/enkephalin_confirm_assets.png")
                        Auto.sleep(1)
                        if retry_mod.retry() == false then
                            log.error("狂气换体时重试失败")
                            broke = true
                        end
                    elseif not forward then
                        forward = true
                        -- 非前向模式时, 遇到寻找失败可能是上一次点击时出错
                        -- 回退至上次换体并重复执行一次
                        time = time - 1
                        continued = true
                    end
                    if not broke and not continued then
                        if time == times then
                            -- 最后一步时, 检查是否成功换体
                            if forward then
                                -- 如果是前向模式, 则说明换体成功, 直接退出
                                broke = true
                            elseif Auto.find_element(lunacy_asset) then
                                -- 如果仍然可见, 则说明换体失败, 继续尝试
                                continued = true
                            end
                        end
                        if not broke and not continued then
                            time = time + 1
                        end
                    end
                end
            end
            if broke then break end
        end
        Auto.click_element("enkephalin/enkephalin_cancel_assets.png")
        Auto.sleep(1)
        make_enkephalin_module({ skip = false })
    end)
end

M.get_the_timing = get_the_timing
M.get_current_enkephalin = get_current_enkephalin
M.get_current_modules = get_current_modules
M._parse_modules_text = parse_modules_text
M.required_mirror_modules = required_mirror_modules
M.make_enkephalin_module = make_enkephalin_module
M.lunacy_to_enkephalin = lunacy_to_enkephalin

util.register("shared.daily.make_enkephalin_module", M)
return M
