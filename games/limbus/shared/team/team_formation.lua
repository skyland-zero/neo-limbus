-- team_formation.lua: team cleaning/formation, selection, spill handling and team code loading.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

local WINDOWS_ORDERED_TEAM_PAGE_SWIPE_DISTANCE = 400
local NAMED_TEAM_PAGE_SWIPE_DISTANCE = 385
local TEAM_LIST_RESET_BOTTOM_MARGIN = 60
local ORDERED_TEAM_PAGE_SIZE = 5
local ORDERED_TEAM_COUNT = 40
local ORDERED_TEAM_VISIBLE_ROWS = 6
local ORDERED_TEAM_ROW_HEIGHT = 72.5
local SIMULATOR_ORDERED_TEAM_PAGE_SWIPE_DISTANCE = 375
local ORDERED_TEAM_LAST_PAGE_INDEX = math.floor((ORDERED_TEAM_COUNT - 1) / ORDERED_TEAM_PAGE_SIZE)
local ORDERED_TEAM_LAST_PAGE_START = ORDERED_TEAM_COUNT - ORDERED_TEAM_VISIBLE_ROWS + 1
local ORDERED_TEAM_BOTTOM_PAGE_OFFSET = ORDERED_TEAM_ROW_HEIGHT / 2
local ORDERED_TEAM_PAGE_SWIPE_DISTANCE = ORDERED_TEAM_ROW_HEIGHT * ORDERED_TEAM_PAGE_SIZE
local ORDERED_TEAM_LAST_PAGE_SWIPE_DISTANCE = (
    (ORDERED_TEAM_LAST_PAGE_START - 1 - (ORDERED_TEAM_LAST_PAGE_INDEX - 1) * ORDERED_TEAM_PAGE_SIZE)
    * ORDERED_TEAM_ROW_HEIGHT
    - ORDERED_TEAM_BOTTOM_PAGE_OFFSET
)

local is_enabled = util.is_enabled

local function with_time_log(task_name, fn)
    return function(...)
        log.info("开始执行 " .. task_name)
        local start_time = Auto.wall_s()
        local result = fn(...)
        local msg = "结束执行 " .. task_name
        log.info(msg)
        log.debug(msg .. " 耗时:" .. util.format_hms(Auto.wall_s() - start_time))
        return result
    end
end

local function clean_team()
    local scale = cfg.set_win_size / 1440
    while true do
        if Auto.take_screenshot() ~= nil then
            if Auto.click_element("teams/clear_selection_confirm_assets.png") then
                break
            end
            local identify_position = Auto.find_element("teams/identify_assets.png")
            if identify_position and Auto.mouse_action_with_pos({
                identify_position[1],
                identify_position[2] + 600 * scale,
            }) then
                Auto.sleep(0.5)
                Auto.take_screenshot()
                if Auto.find_element("teams/clear_selection_confirm_assets.png") == nil then
                    break
                end
            end
        end
    end
end

local function team_formation_impl(sinner_team)
    local scale = cfg.set_win_size / 1440

    clean_team()
    while Auto.take_screenshot() == nil do end
    local reset_team = Auto.find_element("teams/identify_assets.png")
    if not reset_team then
        log.error("无法找到罪人编队的起始位置")
        return
    end
    local first_sinner = { reset_team[1] - 1800 * scale, reset_team[2] + 130 * scale }
    Auto.sleep(0.5)

    for i = 1, 12 do
        local sinner = nil
        for j = 1, #sinner_team do
            if sinner_team[j] == i then
                sinner = j - 1
                break
            end
        end
        if sinner == nil then
            return
        end
        if sinner <= 5 then
            Auto.mouse_click({ first_sinner[1] + 270 * sinner * scale, first_sinner[2] })
        else
            Auto.mouse_click({
                first_sinner[1] + 270 * (sinner - 6) * scale,
                first_sinner[2] + 500 * scale,
            })
        end
        Auto.sleep(cfg.mouse_action_interval)
    end
end

local function ordered_team_page_swipe_distance(page_index)
    if not is_enabled(cfg.simulator) then
        return WINDOWS_ORDERED_TEAM_PAGE_SWIPE_DISTANCE
    end
    local sim_type = cfg.simulator_type == nil and 10 or cfg.simulator_type
    if sim_type == 0 then
        if page_index == ORDERED_TEAM_LAST_PAGE_INDEX then
            return ORDERED_TEAM_LAST_PAGE_SWIPE_DISTANCE
        end
        return ORDERED_TEAM_PAGE_SWIPE_DISTANCE
    end
    return SIMULATOR_ORDERED_TEAM_PAGE_SWIPE_DISTANCE
end

local function team_list_reset_swipe_distance(start_y, window_height, scale)
    return math.max(0, window_height - start_y - TEAM_LIST_RESET_BOTTOM_MARGIN * scale)
end

local function team_list_reset_swipe_count(reset_distance, scale)
    local scroll_extent = (
        (ORDERED_TEAM_LAST_PAGE_START - 1) * ORDERED_TEAM_ROW_HEIGHT
        - ORDERED_TEAM_BOTTOM_PAGE_OFFSET
    ) * scale
    return math.ceil(scroll_extent / math.max(reset_distance, 1))
end

local function ordered_team_location(num)
    local page_count = math.floor((num - 1) / ORDERED_TEAM_PAGE_SIZE)
    local logical_page_start = page_count * ORDERED_TEAM_PAGE_SIZE + 1
    local visible_page_start = math.min(logical_page_start, ORDERED_TEAM_LAST_PAGE_START)
    return { page_count, num - visible_page_start }
end

local function ordered_team_click_offset(page_count, team_order)
    local offset = ORDERED_TEAM_ROW_HEIGHT * team_order
    if page_count == ORDERED_TEAM_LAST_PAGE_INDEX then
        offset = offset + ORDERED_TEAM_BOTTOM_PAGE_OFFSET
    end
    return offset
end

local function select_battle_team_impl(num)
    local scale = cfg.set_win_size / 1440
    local my_position = { 0, 150 * scale }
    while Auto.take_screenshot() == nil do end
    if Auto.find_element("home/first_prompt_assets.png", { model = "clam", threshold = 0.9 }) then
        local back_button = Auto.find_element("home/back_assets.png", { model = "normal" })
            or Auto.find_element("home/back2_assets.png", { model = "normal" })
        if back_button then
            Auto.mouse_click({ back_button[1], back_button[2] })
        end
    end
    local identify_position = Auto.find_element("teams/identify_assets.png", { take_screenshot = true })
    if not identify_position then
        return nil
    end

    local position = {
        identify_position[1] - 2150 * scale,
        identify_position[2] + 215 * scale,
    }
    Auto.mouse_click({ 1, 1 })
    my_position[1] = my_position[1] + position[1]
    my_position[2] = my_position[2] + position[2]
    Auto.mouse_click({ my_position[1], my_position[2] })
    Auto.sleep(0.5)
    local reset_distance = team_list_reset_swipe_distance(my_position[2], cfg.set_win_size, scale)
    local reset_swipe_count = team_list_reset_swipe_count(reset_distance, scale)
    for _ = 1, reset_swipe_count do
        Auto.mouse_swipe_for_team_scroll({ my_position[1], my_position[2] }, {
            dy = reset_distance,
            duration = 0.3,
        })
    end
    Auto.sleep(0.75)
    local first_position = { position[1], position[2] + 70 * scale }
    if is_enabled(cfg.select_team_by_order) then
        local location = ordered_team_location(num)
        local team_range, team_order = location[1], location[2]
        for page_index = 1, team_range do
            local page_distance = ordered_team_page_swipe_distance(page_index)
            Auto.mouse_swipe_for_team_scroll({
                first_position[1],
                first_position[2] + 375 * scale,
            }, {
                dy = -page_distance * scale,
                duration = 0.3,
            })
            Auto.sleep(1)
        end
        Auto.mouse_click({
            first_position[1],
            first_position[2] + ordered_team_click_offset(team_range, team_order) * scale,
        })
        log.info("成功找到队伍 # " .. tostring(num))
        Auto.sleep(1)
        return true
    end

    local num_s = tostring(num)
    local team_name_zh = "编队#" .. num_s
    local team_name_en = { "TEAMS #" .. num_s, "TEAMS#" .. num_s, "TFAMS#" .. num_s }
    local position_bbox = { 0, 0, position[1] + 130 * scale, position[2] + 600 * scale }
    for _ = 1, 10 do
        while Auto.take_screenshot() == nil do end
        local team_position = Auto.find_language_text(team_name_zh, team_name_en, position_bbox)
        if team_position then
            Auto.mouse_action_with_pos(team_position, { offset = false })
            log.info("成功找到队伍 # " .. num_s)
            Auto.sleep(1)
            return true
        end
        Auto.mouse_swipe_for_team_scroll({
            first_position[1],
            first_position[2] + 375 * scale,
        }, {
            dy = -NAMED_TEAM_PAGE_SWIPE_DISTANCE * scale,
            duration = 0.3,
        })
        Auto.sleep(1)
        while Auto.take_screenshot() == nil do end
    end
    log.info("找不到队伍 # " .. num_s)
    return false
end

local function parse_int_text(s)
    if type(s) ~= "string" then return nil end
    local ascii = util.to_ascii_digits(s)
    local p = util.skip_unicode_spaces(ascii, 1)
    local q = p
    local sign = 1
    local c = string.sub(ascii, q, q)
    if c == "+" or c == "-" then
        if c == "-" then sign = -1 end
        q = q + 1
    end
    local digits_start = q
    while q <= #ascii do
        local b = string.byte(ascii, q)
        if b == nil or b < 48 or b > 57 then break end
        q = q + 1
    end
    if q == digits_start then return nil end
    if util.skip_unicode_spaces(ascii, q) <= #ascii then return nil end
    local n = tonumber(string.sub(ascii, digits_start, q - 1))
    return n and sign * n or nil
end

local function deal_with_spills()
    local scale = cfg.set_win_size / 1440
    local bbox = Auto.get_bbox("battle/normal_to_battle_assets.png")
    if bbox == nil then return end
    local sinner_nums_bbox = {
        bbox[1],
        bbox[2] - 115 * scale,
        bbox[3],
        bbox[4] - 115 * scale,
    }
    local ok, err = pcall(function()
        local res = Auto.ocr_canvas({ crop = sinner_nums_bbox, threshold = 35, invert = false })
        local ocr_result = table.concat((res and res.txts) or {}, "")
        log.debug("对于配队人数OCR得到：" .. ocr_result)
        if not string.find(ocr_result, "/", 1, true) then return end

        local parts = {}
        for seg in string.gmatch(ocr_result .. "/", "([^/]*)/") do
            parts[#parts + 1] = seg:match("^%s*(.-)%s*$")
        end
        if #parts < 2 then return end

        local now_n = tonumber((string.gsub(util.to_ascii_digits(parts[#parts - 1]), "%D", "")))
        local max_n = tonumber((string.gsub(util.to_ascii_digits(parts[#parts]), "%D", "")))
        if now_n == nil or max_n == nil or now_n <= max_n then return end

        local all_selected = Auto.find_element("teams/selected.png", {
            find_type = "image_with_multiple_targets",
        }) or {}
        for i = 1, #all_selected do
            local selected = all_selected[i]
            local ok2, err2 = pcall(function()
                local order_bbox = {
                    selected[1] - 40 * scale,
                    selected[2] - 120 * scale,
                    selected[1] + 40 * scale,
                    selected[2] - 30 * scale,
                }
                local r2 = Auto.ocr_canvas({ crop = order_bbox })
                local order_text = table.concat((r2 and r2.txts) or {}, "")
                if order_text == "G" then order_text = "6" end
                local order_num = parse_int_text(order_text)
                if order_num == nil then return end
                if order_num == 1 then
                    local r3 = Auto.ocr_canvas({
                        crop = order_bbox,
                        erode_iters = 3,
                        dilate_iters = 2,
                    })
                    order_num = parse_int_text(table.concat((r3 and r3.txts) or {}, ""))
                    if order_num == nil then return end
                end
                if order_num > max_n then
                    Auto.mouse_click({ selected[1], selected[2] })
                end
            end)
            if not ok2 and util.is_cancel(err2) then
                error(err2, 0)
            end
        end
    end)
    if not ok and util.is_cancel(err) then
        error(err, 0)
    end
end

local function check_team_impl()
    -- Fast path: full-team OCR with spaces & denominator up to 12 (mirrors pseudo_solo.lua).
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local crop = {
        math.floor(w * 0.88),
        math.floor(h * 0.65),
        math.min(w, math.floor(w * 0.99)),
        math.min(h, math.floor(h * 0.82)),
    }
    local ok, res = pcall(function()
        return Auto.ocr_canvas({ crop = crop, threshold = 35, invert = false })
    end)
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
    elseif type(res) == "table" then
        local txt = table.concat(res.txts or res, "")
        local a_s, b_s = string.match(txt, "(%d+)%s*/%s*(%d+)")
        local a, b = tonumber(a_s), tonumber(b_s)
        if a and b and a >= 5 and a <= b and b <= 12 then
            return true
        end
    end
    local sinner_nums = {}
    for b = 5, 12 do
        for a = 5, b do
            sinner_nums[#sinner_nums + 1] = string.format("%d/%d", a, b)
        end
    end
    return Auto.find_element(sinner_nums, { find_type = "text" }) ~= nil
end

local function in_team_selection_screen()
    -- Works for both Mirror Dungeon team selection and Luxcavation / general formation screens.
    return Auto.find_element("mirror/road_to_mir/select_team_confirm_assets.png") ~= nil
        or Auto.find_element("teams/team_code_assets.png") ~= nil
        or Auto.find_element("teams/identify_assets.png") ~= nil
end

local function submit_team_code_text(team_code)
    local text = tostring(team_code or "")
    if #text >= 32 and type(Auto.paste_text) == "function" then
        log.info(string.format("编队码长度=%d，尝试 paste_text (Ctrl+V)", #text))
        if Auto.paste_text(text) then
            return true
        end
        log.warning("paste_text 失败，回退逐字 input_text")
    end
    log.info(string.format("编队码长度=%d，使用 input_text", #text))
    Auto.input_text(text)
    return true
end

local function load_team_code_in_game_impl(team_code)
    if not in_team_selection_screen() then
        log.warning("未在队伍选择界面，跳过编队码加载")
        return false
    end

    local max_retries = 3
    for _ = 1, max_retries do
        while Auto.take_screenshot() == nil do end
        Auto.click_element("teams/team_code_assets.png")
        Auto.sleep(1)
        Auto.click_element("teams/load_team_code_button_assets.png", { take_screenshot = true })
        Auto.sleep(1)

        if not Auto.find_element("teams/team_code_cancel_button_assets.png", { take_screenshot = true }) then
            Auto.mouse_click_blank()
            Auto.sleep(1)
        else
            submit_team_code_text(team_code)
            Auto.sleep(0.5)
            for _ = 1, 3 do
                if Auto.click_element("teams/team_code_confirm_button_assets.png", { take_screenshot = true }) then
                    Auto.sleep(1)
                else
                    break
                end
            end
            if Auto.find_element("teams/team_code_assets.png", { take_screenshot = true }) then
                return true
            end
            Auto.click_element("teams/team_code_cancel_button_assets.png")
            Auto.sleep(1)
        end
    end

    Auto.mouse_click({ 100, 100 })
    log.warning("加载编队码失败，已重试" .. tostring(max_retries) .. "次: " .. tostring(team_code))
    return false
end

local team_formation = with_time_log("罪人编队", team_formation_impl)
local select_battle_team = with_time_log("寻找队伍", select_battle_team_impl)
local check_team = with_time_log("检查队伍剩余战斗力", check_team_impl)
local load_team_code_in_game = with_time_log("加载编队码", load_team_code_in_game_impl)

M.WINDOWS_ORDERED_TEAM_PAGE_SWIPE_DISTANCE = WINDOWS_ORDERED_TEAM_PAGE_SWIPE_DISTANCE
M.NAMED_TEAM_PAGE_SWIPE_DISTANCE = NAMED_TEAM_PAGE_SWIPE_DISTANCE
M.TEAM_LIST_RESET_BOTTOM_MARGIN = TEAM_LIST_RESET_BOTTOM_MARGIN
M.ORDERED_TEAM_PAGE_SIZE = ORDERED_TEAM_PAGE_SIZE
M.ORDERED_TEAM_COUNT = ORDERED_TEAM_COUNT
M.ORDERED_TEAM_VISIBLE_ROWS = ORDERED_TEAM_VISIBLE_ROWS
M.ORDERED_TEAM_ROW_HEIGHT = ORDERED_TEAM_ROW_HEIGHT
M.SIMULATOR_ORDERED_TEAM_PAGE_SWIPE_DISTANCE = SIMULATOR_ORDERED_TEAM_PAGE_SWIPE_DISTANCE
M.ORDERED_TEAM_LAST_PAGE_INDEX = ORDERED_TEAM_LAST_PAGE_INDEX
M.ORDERED_TEAM_LAST_PAGE_START = ORDERED_TEAM_LAST_PAGE_START
M.ORDERED_TEAM_BOTTOM_PAGE_OFFSET = ORDERED_TEAM_BOTTOM_PAGE_OFFSET
M.ORDERED_TEAM_PAGE_SWIPE_DISTANCE = ORDERED_TEAM_PAGE_SWIPE_DISTANCE
M.ORDERED_TEAM_LAST_PAGE_SWIPE_DISTANCE = ORDERED_TEAM_LAST_PAGE_SWIPE_DISTANCE
M.clean_team = clean_team
M.team_formation = team_formation
M._ordered_team_page_swipe_distance = ordered_team_page_swipe_distance
M._team_list_reset_swipe_distance = team_list_reset_swipe_distance
M._team_list_reset_swipe_count = team_list_reset_swipe_count
M._ordered_team_location = ordered_team_location
M._ordered_team_click_offset = ordered_team_click_offset
M.select_battle_team = select_battle_team
M.deal_with_spills = deal_with_spills
M.check_team = check_team
M.load_team_code_in_game = load_team_code_in_game

util.register("shared.team.team_formation", M)
return M
