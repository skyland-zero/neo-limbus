-- shared/system/game_settings.lua
-- One-time cached check for Mirror Dungeon friendly in-game settings.
-- Operates strictly through Auto.* (Session 2 background input, never touches Session 1 cursor).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg = require("shared.runtime.limbus_cfg").cfg

local M = {}

local CACHE_KEY = "mirror_game_settings"
local CACHE_VERSION = 1
local MEM_GLOBAL_KEY = "__LIMBUS_GAME_SETTINGS_CACHE"

local RULES = {
    {
        id = "announcer_wait",
        desired = "off",
        patterns = { "播报员", "播報員", "等待播报", "等待播報", "announcer" },
        desc = "战斗结束时等待播报员语音播放完毕",
    },
    {
        id = "restore_mirror_order",
        desired = "on",
        patterns = { "编队顺序", "編隊順序", "镜像迷宫编队", "鏡像迷宮編隊", "自动恢复镜像", "自動恢復鏡像", "迷宫编队", "迷宮編隊", "编队顺", "編隊順", "formation order", "party order" },
        desc = "自动恢复镜像迷宫编队顺序",
    },
}

-- Measured from 1280x720 Basic Settings capture (ratios invariant on 16:9):
-- ON checkbox  x: [0.487, 0.509], center 0.498
-- OFF checkbox x: [0.667, 0.688], center 0.678
-- Checked checkmark pixels are bright warm cream (R~240, G~208, B~165; R-max(G,B)~33);
-- unchecked box interior is dark brown/black (R < 70).
local ON_COL_X1 = 0.491
local ON_COL_X2 = 0.505
local ON_COL_CX = 0.498
local OFF_COL_X1 = 0.671
local OFF_COL_X2 = 0.684
local OFF_COL_CX = 0.678

local function checkmark_mask()
    return {
        r_min = 220,
        rg_diff_min = 28,
        g_max = 255,
        b_max = 255,
        close_size = 3,
        close_iter = 1,
    }
end

local function frame_size()
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9 + 0.5)
    return w, h
end

local function is_valid_cache_entry(entry)
    return type(entry) == "table"
        and tonumber(entry.version) == CACHE_VERSION
        and entry.checked == true
end

local function read_mem_cache()
    local g = rawget(_G, MEM_GLOBAL_KEY)
    if type(g) == "table" then return g end
    return nil
end

local function write_mem_cache(entry)
    rawset(_G, MEM_GLOBAL_KEY, entry)
end

function M.reset_cache()
    rawset(_G, MEM_GLOBAL_KEY, nil)
end

function M.is_cached_ok()
    if is_valid_cache_entry(read_mem_cache()) then
        return true
    end
    if type(Auto.get_runtime_state) == "function" then
        local st, ok = Auto.get_runtime_state()
        if ok and type(st) == "table" and is_valid_cache_entry(st[CACHE_KEY]) then
            write_mem_cache(st[CACHE_KEY])
            return true
        end
    end
    return false
end

local function persist_cache(entry)
    write_mem_cache(entry)
    if type(Auto.set_runtime_state) == "function" then
        local ok = Auto.set_runtime_state({ [CACHE_KEY] = entry })
        if ok then
            log.info("[settings] 已持久化缓存游戏设置检查状态 (v" .. tostring(CACHE_VERSION) .. ")")
        else
            log.info("[settings] 运行态接口暂不可用（旧版 agent），已仅缓存在内存 (v" .. tostring(CACHE_VERSION) .. ")")
        end
    end
end

local function find_text_safe(patterns, crop)
    if type(Auto.find_text_element) ~= "function" then return nil end
    local ok, pos = pcall(Auto.find_text_element, patterns, crop)
    if not ok then
        if util.is_cancel(pos) then error(pos, 0) end
        return nil
    end
    if type(pos) == "table" and pos[1] ~= nil and pos[2] ~= nil then
        return pos
    end
    return nil
end

local function is_settings_open(w, h)
    return find_text_safe({ "基础设置", "基礎設置", "Basic", "General" }, {
        math.floor(w * 0.14),
        math.floor(h * 0.25),
        math.floor(w * 0.30),
        math.floor(h * 0.45),
    }) ~= nil
end

local function read_checkbox_checked(col_x1_r, col_x2_r, row_y_r)
    if type(Auto.find_regions_by_color) ~= "function" then return nil end
    -- Row-to-row pitch in Basic Settings is ~0.060; keep the ROI strictly narrower (~0.042)
    -- so wrapped 2-line labels never bleed into adjacent rows' checkmarks while giving margin.
    local y1_r = math.max(0.27, row_y_r - 0.020)
    local y2_r = math.min(0.71, row_y_r + 0.022)
    local roi1440 = {
        math.floor(2560 * col_x1_r),
        math.floor(1440 * y1_r),
        math.floor(2560 * col_x2_r),
        math.floor(1440 * y2_r),
    }
    local regs = Auto.find_regions_by_color(roi1440, {
        min_area = 80,
        min_dist = 16,
        retry_screenshot = false,
        mask_fn = checkmark_mask,
    })
    if type(regs) ~= "table" then return nil, -1 end
    return #regs > 0, #regs
end

local function read_row_state(label_pos, h)
    local row_y_r = label_pos[2] / h
    local on_checked, on_n = read_checkbox_checked(ON_COL_X1, ON_COL_X2, row_y_r)
    local off_checked, off_n = read_checkbox_checked(OFF_COL_X1, OFF_COL_X2, row_y_r)
    if on_checked == nil or off_checked == nil then
        return "unknown", on_n, off_n
    end
    if on_checked and not off_checked then
        return "on", on_n, off_n
    end
    if off_checked and not on_checked then
        return "off", on_n, off_n
    end
    return "ambiguous", on_n, off_n
end

local function click_box(w, h, col_cx_r, row_y)
    Auto.mouse_click({ math.floor(w * col_cx_r), math.floor(row_y) })
end

local function dismiss_pause_menu(w, h)
    local resume_crop = {
        math.floor(w * 0.34),
        math.floor(h * 0.38),
        math.floor(w * 0.66),
        math.floor(h * 0.54),
    }
    for _ = 1, 2 do
        Auto.take_screenshot()
        local resume_btn = find_text_safe({ "继续游戏", "繼續遊戲", "Continue", "Resume" }, resume_crop)
        if resume_btn then
            Auto.mouse_click({ resume_btn[1], resume_btn[2] })
            Auto.sleep(0.45)
        elseif type(auto_mod.key_press) == "function" then
            auto_mod.key_press("esc")
            Auto.sleep(0.35)
        else
            break
        end
        Auto.take_screenshot()
        if not find_text_safe({ "继续游戏", "繼續遊戲", "Continue", "Resume" }, resume_crop) then
            return true
        end
    end
    return false
end

local function open_settings_modal(w, h, entry)
    if is_settings_open(w, h) then
        return true, false -- already open, did not open pause menu
    end
    local opened_pause = false
    local gear_tpl = entry == "road"
        and "mirror/road_in_mir/setting_assets.png"
        or "battle/setting_assets.png"
    if Auto.click_element(gear_tpl, { take_screenshot = true }) then
        opened_pause = true
        Auto.sleep(0.35)
    else
        return false, false
    end

    local settings_crop = {
        math.floor(w * 0.34),
        math.floor(h * 0.27),
        math.floor(w * 0.66),
        math.floor(h * 0.45),
    }
    local settings_btn = nil
    util.poll_until(Auto, function()
        settings_btn = find_text_safe({ "设置", "設置", "Settings", "Setting" }, settings_crop)
        return settings_btn ~= nil
    end, 1.2, 0.25)
    if settings_btn then
        Auto.mouse_click({ settings_btn[1], settings_btn[2] })
    else
        -- Fallback to measured pause-menu top button center (1280x720: 640, 260)
        Auto.mouse_click({ math.floor(w * 0.50), math.floor(h * 0.361) })
    end
    local opened = util.poll_until(Auto, function()
        return is_settings_open(w, h)
    end, 1.6, 0.25)
    if opened then
        return true, opened_pause
    end
    return false, opened_pause
end

local function close_settings_and_resume(w, h, changed, opened_pause)
    if changed then
        local confirm_btn = find_text_safe({ "确认", "確認", "Confirm" }, {
            math.floor(w * 0.50),
            math.floor(h * 0.72),
            math.floor(w * 0.85),
            math.floor(h * 0.84),
        })
        if confirm_btn then
            Auto.mouse_click({ confirm_btn[1], confirm_btn[2] })
        else
            Auto.mouse_click({ math.floor(w * 0.66), math.floor(h * 0.77) })
        end
    else
        local cancel_btn = find_text_safe({ "取消", "Cancel" }, {
            math.floor(w * 0.16),
            math.floor(h * 0.72),
            math.floor(w * 0.50),
            math.floor(h * 0.84),
        })
        if cancel_btn then
            Auto.mouse_click({ cancel_btn[1], cancel_btn[2] })
        else
            Auto.mouse_click({ math.floor(w * 0.34), math.floor(h * 0.77) })
        end
    end
    util.poll_until(Auto, function()
        return not is_settings_open(w, h)
    end, 1.0, 0.2)

    if opened_pause then
        dismiss_pause_menu(w, h)
    end
end

local function read_crop_texts(crop)
    if type(Auto.find_text_element) ~= "function" then return {} end
    local ok, items = pcall(Auto.find_text_element, "", crop, { only_text = true })
    if not ok then
        if util.is_cancel(items) then error(items, 0) end
        return {}
    end
    if type(items) == "table" then return items end
    return {}
end

local function scroll_settings_list(w, h, dir)
    if type(Auto.mouse_move) == "function" and type(Auto.mouse_scroll) == "function" then
        Auto.mouse_move({ math.floor(w * 0.55), math.floor(h * 0.50) })
        Auto.sleep(0.1)
        local ok, scrolled = pcall(Auto.mouse_scroll, dir)
        if ok and scrolled ~= false then
            Auto.sleep(0.35)
            return true, "wheel"
        end
    end
    -- Fallback when wheel scroll isn't supported in the active input mode (e.g. background).
    if type(Auto.mouse_drag_link) == "function" then
        local cx = math.floor(w * 0.55)
        local y_from = dir < 0 and math.floor(h * 0.62) or math.floor(h * 0.34)
        local y_to = dir < 0 and math.floor(h * 0.34) or math.floor(h * 0.62)
        local ok = pcall(Auto.mouse_drag_link, { { cx, y_from }, { cx, y_to } }, { drag_time = 0.25, move_back = false })
        if ok then
            -- Unity ScrollRect inertia takes ~0.6-0.8s to fully settle after drag release.
            Auto.sleep(0.8)
            return true, "drag"
        end
    end
    return false, "none"
end

function M.ensure_mirror_settings(opts)
    local req = type(opts) == "table" and opts or {}
    if (not req.force) and M.is_cached_ok() then
        return true, "cached"
    end
    local w, h = frame_size()
    local opened, opened_pause = open_settings_modal(w, h, req.entry or "battle")
    if not opened then
        Auto.take_screenshot()
        if is_settings_open(w, h) then
            close_settings_and_resume(w, h, false, opened_pause)
        elseif opened_pause then
            dismiss_pause_menu(w, h)
        end
        log.warning("[settings] 未能打开设置弹窗，已尝试关闭暂停菜单并稍后重试")
        return false, "open_failed"
    end

    -- Slightly wider right edge (0.492) avoids clipping the trailing glyph of long Chinese labels
    -- while staying strictly left of the ON checkbox center (0.498).
    local label_crop = {
        math.floor(w * 0.280),
        math.floor(h * 0.260),
        math.floor(w * 0.492),
        math.floor(h * 0.720),
    }
    local results = {}
    local changed_any = false
    local remaining = #RULES
    local scroll_plan = { -6, -6, 6, 6, 6 }
    local last_scroll_ok = false
    local last_scroll_via = "none"

    for step_idx = 1, (#scroll_plan + 1) do
        Auto.take_screenshot()
        for i = 1, #RULES do
            local rule = RULES[i]
            if results[rule.id] == nil then
                local pos = find_text_safe(rule.patterns, label_crop)
                if pos then
                    local cur, on_n, off_n = read_row_state(pos, h)
                    if cur == rule.desired then
                        results[rule.id] = "already_" .. rule.desired
                        remaining = remaining - 1
                        log.info(string.format("[settings] %s 已为 %s", rule.desc, rule.desired))
                    elseif (cur == "on" and rule.desired == "off") or (cur == "off" and rule.desired == "on") then
                        local target_cx = rule.desired == "on" and ON_COL_CX or OFF_COL_CX
                        click_box(w, h, target_cx, pos[2] + h * 0.008)
                        Auto.sleep(0.25)
                        Auto.take_screenshot()
                        local after, a_on, a_off = read_row_state(pos, h)
                        if after == rule.desired then
                            changed_any = true
                            results[rule.id] = "changed_" .. cur .. "_to_" .. after
                            remaining = remaining - 1
                            log.info(string.format("[settings] 已调整 %s: %s -> %s", rule.desc, cur, after))
                        else
                            results[rule.id] = "verify_failed_" .. tostring(after)
                            log.warning(string.format("[settings] 调整后校验失败 %s: before=%s after=%s y_r=%.3f on=%d off=%d", rule.desc, cur, tostring(after), pos[2] / h, tonumber(a_on) or -1, tonumber(a_off) or -1))
                        end
                    else
                        log.warning(string.format("[settings] 无法判定开关状态 %s: state=%s y_r=%.3f on=%d off=%d", rule.desc, tostring(cur), pos[2] / h, tonumber(on_n) or -1, tonumber(off_n) or -1))
                        results[rule.id] = "ambiguous"
                    end
                end
            end
        end
        if remaining <= 0 or step_idx > #scroll_plan then
            break
        end
        local scrolled, via = scroll_settings_list(w, h, scroll_plan[step_idx])
        last_scroll_ok = scrolled
        last_scroll_via = via
        if not scrolled then
            break
        end
    end

    local missing_desc = {}
    local sample_ocr = ""
    if remaining > 0 then
        for i = 1, #RULES do
            local r = RULES[i]
            local st = results[r.id]
            if st == nil or st == "ambiguous" or string.sub(tostring(st), 1, 14) == "verify_failed_" then
                missing_desc[#missing_desc + 1] = r.id .. "=" .. tostring(st or "not_found")
            end
        end
        local items = read_crop_texts(label_crop)
        if #items > 0 then
            local keep = {}
            for i = 1, math.min(#items, 6) do
                keep[#keep + 1] = tostring(items[i])
            end
            sample_ocr = table.concat(keep, " | ")
        end
        -- @debug-begin
        if type(Auto.debug_capture) == "function" then
            Auto.debug_capture("misc", "settings_incomplete", nil, {
                remaining = remaining,
                missing = table.concat(missing_desc, ","),
                scroll_ok = last_scroll_ok,
                scroll_via = last_scroll_via,
                w = w,
                h = h,
                ocr = sample_ocr,
            }, 0)
        end
        -- @debug-end
    end

    close_settings_and_resume(w, h, changed_any, opened_pause)

    local all_ok = (remaining == 0)
    if all_ok then
        persist_cache({
            version = CACHE_VERSION,
            checked = true,
            checked_at_s = Auto.now_s and math.floor(Auto.now_s()) or 0,
            applied = results,
        })
        return true, changed_any and "updated" or "already_ok"
    end
    log.warning(string.format(
        "[settings] 未完整确认所有设置项（remaining=%d missing=[%s] scroll_ok=%s via=%s res=%dx%d ocr='%s'），不写入已检查缓存",
        remaining, table.concat(missing_desc, ","), tostring(last_scroll_ok), tostring(last_scroll_via), w, h, sample_ocr
    ))
    return false, "incomplete"
end

function M.is_settings_open()
    local w, h = frame_size()
    return is_settings_open(w, h)
end

M._CACHE_KEY = CACHE_KEY
M._CACHE_VERSION = CACHE_VERSION
M._RULES = RULES
M._read_row_state = read_row_state

util.register("shared.system.game_settings", M)
return M
