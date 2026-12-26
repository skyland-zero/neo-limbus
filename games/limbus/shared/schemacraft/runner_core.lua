-- schemacraft/runner_core.lua: SchemacraftRunner state, main loop, action dispatch and stop event.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local path_manager = auto_mod.path_manager
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local F = require("shared.schemacraft.frame")
local map_mod = require("shared.schemacraft.schemacraft_map")
local lifecycle = require("shared.system.game_lifecycle")
local retry_mod = require("shared.system.retry")

local M = {}

local Runner = {}
Runner.__index = Runner
M.Runner = Runner

local MAP_SETTINGS = F.MAP_SETTINGS
local REPORT_CONFIRM = F.REPORT_CONFIRM
local RESULT_CONFIRM = F.RESULT_CONFIRM
local PASS_CONFIRM = F.PASS_CONFIRM
local REWARD_CONFIRM = F.REWARD_CONFIRM
local TEAM_LIMIT_CANCEL = F.TEAM_LIMIT_CANCEL
local SCHEMA_CONFIRM = F.SCHEMA_CONFIRM
local START_CRAFT = F.START_CRAFT
local SCAN_MAP = F.SCAN_MAP
local SCAN_MAP_UP = F.SCAN_MAP_UP
local CLEAR_MAP_HOVER = F.CLEAR_MAP_HOVER
local pos_eq = F.pos_eq

local REPEAT_POSITIONS = {
    MAP_SETTINGS,
    REPORT_CONFIRM,
    RESULT_CONFIRM,
    PASS_CONFIRM,
    REWARD_CONFIRM,
    TEAM_LIMIT_CANCEL,
    SCHEMA_CONFIRM,
    START_CRAFT,
}

local REPEAT_LABELS = {
    "进入遭遇节点",
    "进入事件节点",
    "确认事件选项",
    "开始自动战斗，等待报告",
    "关闭 E.G.O. 详情，继续战斗",
    "战斗失利，返回地图结算本局",
    "关闭遭遇面板，准备结算",
    "选择中间奖励包",
    "打开选中的奖励包",
    "选择重抽次数和罪人包",
    "选择第一位罪人的奖励包",
    "关闭图式构筑教程",
    "跳过精英奖励",
    "确认精英奖励",
    "确认放弃精英奖励",
    "切换到碎片奖励",
    "队伍已满，改领人格碎片",
    "保留已有 E.G.O.",
    "改领 E.G.O. 碎片",
    "招募新的人格",
    "选取人格碎片",
    "选取 E.G.O.",
    "选择额外投掷次数",
    "确认休整奖励",
    "确认未领取奖励提示",
    "前往相邻的新节点",
    "沿最短路回到已通关节点",
    "确认移动到已通关节点",
    "关闭节点详情，重新选路",
    "投掷骰子",
}

local function monotonic()
    return Auto.now_s()
end

local function time_ns()
    local us = math.floor(Auto.wall_s() * 1000000)
    return string.format("%.0f", us) .. "000"
end

local function pos_in_list(p, list)
    if p == nil then return false end
    for i = 1, #list do
        if pos_eq(p, list[i]) then return true end
    end
    return false
end

local function str_in_list(s, list)
    for i = 1, #list do
        if s == list[i] then return true end
    end
    return false
end

local function action_eq(a, b)
    if a == nil or b == nil then return a == b end
    if a[1] ~= b[1] then return false end
    return pos_eq(a[2], b[2])
end

local is_enabled = util.is_enabled

local function ends_with(s, suffix)
    return #s >= #suffix and string.sub(s, #s - #suffix + 1) == suffix
end

local function new_event()
    local ev = { _set = false }
    function ev.set() ev._set = true end
    function ev.is_set() return ev._set end
    function ev:wait(timeout)
        if self._set then return true end
        if type(timeout) == "number" and timeout > 0 then
            Auto.sleep(timeout)
        end
        return self._set
    end
    return ev
end
M.new_event = new_event

local function parse_turn(text)
    local digits = util.find_word_space_digits(text or "", "turn")
    if digits == nil then return nil end
    return tonumber(digits)
end

function Runner.new(on_status)
    local self = setmetatable({}, Runner)
    self._on_status = on_status
    self.completed_rounds = 0
    self.stop_requested = new_event()
    self.waiting_for_battle = false
    self.reward_picks = {}
    self.missed_reward_picks = {}
    self.pending_reward = nil
    self.pending_sliver_tab = nil
    self.reward_team_full = false
    self.keep_existing_team = false
    self.team_sliver_tab = nil
    self.keep_existing_ego = false
    self.ego_sliver_tab = nil
    self.respite_picked = false
    self.schema = nil
    self.route = map_mod.FloorMap.new()
    self.regular_wins = 0
    self.reward_counted = false
    self.boss_encounter = false
    self.entering_encounter = false
    self.settle_at_map = false
    self.settlement_confirmed = false
    self.round_exp = nil
    self.empty_runs = 0
    self.weekly_limit_reached = false
    self.checked_lobby_limit = false
    self:reset_map_roll()
    self.entering_event = false
    self.event_confirm = nil
    self.run_id = time_ns()
    self.node_number = 0
    self.node_timing = nil
    self.map_since = nil
    self.inactive_since = nil
    return self
end

function Runner:reset_map_roll()
    self.map_scan_at = 0
    self.map_scans = nil
    self.map_hover_cleared = false
end

function Runner:stop()
    self.stop_requested.set()
end

function Runner:_emit_status(message)
    if self._on_status ~= nil then
        self._on_status(message)
    end
end

function Runner:run()
    local ok, err = pcall(function() self:_play() end)
    if not ok and util.is_cancel(err) then
        self:log_node(true)
        error(err, 0)
    end
    if not ok then
        local ok_exc, exc_err = pcall(function()
            log.exception("图式构筑运行出错")
            self:_emit_status("图式构筑已停止（" .. tostring(err) .. "）")
        end)
        self:log_node(true)
        if not ok_exc then error(exc_err, 0) end
        return
    end
    self:log_node(true)
end

function Runner:_play()
    local hwnd = nil
    local require_foreground = false
    if is_enabled(cfg.simulator) then
        self:_emit_status("正在连接模拟器")
        lifecycle.init_game()
        require_foreground = false
        log.info("图式构筑：已连接模拟器，使用截图和触控")
    else
        hwnd = Auto.init_handle()
        if not is_enabled(hwnd) then
            error("请先打开 Windows 游戏客户端", 0)
        end
        Auto.init_input()
        require_foreground = (not is_enabled(cfg.background_click)) or cfg.win_input_type == "foreground"
        local ws = Auto.window_state()
        if ws.minimized then
            Auto.window_restore()
        end
        ws = Auto.window_state()
        if require_foreground and not ws.active then
            local ok_fg = Auto.window_set_foreground()
            if not ok_fg then
                self:_emit_status("请将游戏切到前台")
            end
        end
        log.info(string.format(
            "图式构筑：已连接 Windows 客户端，输入=%s，后台截图=%s",
            tostring(cfg.win_input_type or "auto"),
            tostring(is_enabled(cfg.background_click))
        ))
    end
    if Auto.is_suspended() then
        error("请先恢复 neo-limbus 的输入", 0)
    end
    path_manager.initialize_paths(false)
    local templates = {}
    local timeout = retry_mod.get_task_stall_timeout()

    local last_action = nil
    local last_progress = monotonic()
    local last_click = last_progress
    local last_connection_check = last_progress
    local battle_turn = 0
    self:_emit_status("正在识别游戏画面")
    while not self.stop_requested.is_set() do
        local ws = nil
        if hwnd ~= nil then
            ws = Auto.window_state()
            if Auto.get_hwnd() ~= hwnd or ws.valid ~= true then
                error("游戏窗口已关闭", 0)
            end
        end
        local inactive = false
        if require_foreground then
            if ws == nil then ws = Auto.window_state() end
            if not ws.active then inactive = true end
        end
        if inactive then
            if self.inactive_since == nil then
                self.inactive_since = monotonic()
                log.info("图式构筑：等待游戏窗口回到前台")
                self:_emit_status("等待游戏窗口回到前台")
            end
            self.stop_requested:wait(0.75)
        else
            if self.inactive_since ~= nil then
                local foreground_wait = monotonic() - self.inactive_since
                last_progress = last_progress + foreground_wait
                if self.node_timing ~= nil then
                    self.node_timing.foreground_wait = self.node_timing.foreground_wait + foreground_wait
                end
                if self.pending_reward ~= nil then
                    self.pending_reward.deadline = self.pending_reward.deadline + foreground_wait
                end
                self.inactive_since = nil
                self:_emit_status("继续识别游戏画面")
            end
            local frame = nil
            local image = Auto.take_screenshot(false, 0)
            if image ~= nil then
                local size = image.size
                local width, height = size[1], size[2]
                if hwnd ~= nil then
                    local ws2 = Auto.window_state()
                    local cw, chh
                    if ws2.valid then
                        cw, chh = ws2.w, ws2.h
                    else
                        cw, chh = Auto.width(), Auto.height()
                    end
                    if width ~= cw or height ~= chh then
                        error("请让游戏窗口完整显示在同一块屏幕上", 0)
                    end
                end
                if math.abs(width * 9 - height * 16) > 16 then
                    error("请将游戏画面设为 16:9", 0)
                end
                local was_in_battle = self.waiting_for_battle
                frame = F.SchemacraftFrame.new(image, templates)
                local action = self:next_action(frame)
                if was_in_battle and not self.waiting_for_battle then
                    battle_turn = 0
                    last_progress = monotonic()
                end
                -- 战后界面先显示按钮，过场结束后才接收点击。
                local repeat_click = false
                if action ~= nil then
                    local eligible = last_connection_check > last_click
                    if not eligible then eligible = pos_in_list(action[2], REPEAT_POSITIONS) end
                    if not eligible then eligible = str_in_list(action[1], REPEAT_LABELS) end
                    if not eligible then eligible = ends_with(action[1], "层首领节点") end
                    if eligible and monotonic() - last_click > 2 then
                        repeat_click = true
                    end
                end
                if action ~= nil and ((not action_eq(action, last_action)) or repeat_click) then
                    local label = action[1]
                    local position = action[2]
                    if position == nil then
                        log.info("图式构筑：" .. tostring(label))
                        self:_emit_status(label)
                        return
                    end
                    if self.stop_requested.is_set() then
                        break
                    end
                    local can_act = false
                    if hwnd == nil then
                        can_act = true
                    else
                        local ws3 = Auto.window_state()
                        if Auto.get_hwnd() == hwnd and ((not require_foreground) or ws3.active) then
                            can_act = true
                        end
                    end
                    if can_act then
                        self:perform_action(position, width, height, hwnd ~= nil)
                        self:_emit_status(label)
                        log.info("图式构筑：" .. tostring(label))
                        last_click = monotonic()
                        -- 战后弹窗和奖励选项间的往返不代表流程已推进。
                        if (not action_eq(action, last_action))
                            and not (pos_eq(position, REWARD_CONFIRM) or pos_eq(position, TEAM_LIMIT_CANCEL))
                            and label ~= "保留已有 E.G.O." and label ~= "改领 E.G.O. 碎片" then
                            last_progress = last_click
                        end
                        last_action = action
                    end
                end
            end
            local now = monotonic()
            local check_connection = now - math.max(last_progress, last_connection_check) >= 10
            local skip_rest = false
            if (check_connection or now - last_progress > timeout) and self.waiting_for_battle then
                if frame ~= nil and frame:find("battle_pause_assets") ~= nil then
                    local turn = parse_turn(frame:read_text({ 1120, 1015, 1440, 1090 }))
                    if turn ~= nil and turn > battle_turn then
                        battle_turn = turn
                        last_progress = monotonic()
                        skip_rest = true
                    end
                end
            end
            if not skip_rest then
                if check_connection then
                    if self.stop_requested.is_set() then
                        break
                    end
                    now = monotonic()
                    if retry_mod.retry() == false then
                        error("连接超时，游戏已重启。请从主界面继续", 0)
                    end
                    last_connection_check = monotonic()
                    last_progress = last_progress + (last_connection_check - now)
                end
                if monotonic() - last_progress > timeout then
                    error("等待下一步超过 " .. tostring(timeout) .. " 秒。请查看游戏当前画面，再点开始可继续", 0)
                end
                self.stop_requested:wait(0.75)
            end
        end
    end
    self:_emit_status("图式构筑已停止")
end

function Runner:perform_action(position, width, height, steam)
    local x = util.to_int(util.round(position[1] * width / 2560))
    local y = util.to_int(util.round(position[2] * height / 1440))
    if pos_eq(position, SCAN_MAP) or pos_eq(position, SCAN_MAP_UP) then
        local remaining_scans = self.map_scans ~= nil and #self.map_scans > 0
        local divisor = remaining_scans and 3 or 2
        local distance = math.floor(height / divisor)
        local dy = pos_eq(position, SCAN_MAP_UP) and distance or -distance
        Auto.mouse_drag({ x, y }, { drag_time = 0.3, dx = 0, dy = dy })
    elseif not pos_eq(position, CLEAR_MAP_HOVER) then
        Auto.mouse_click({ x, y })
    end
    local ws = Auto.window_state()
    local active = ws.valid == true and ws.active == true
    if steam and ((not is_enabled(cfg.background_click)) or cfg.win_input_type == "foreground" or active) then
        -- 点击会还原鼠标，拖动也可能让图标移到鼠标下；悬停高亮会破坏下一帧的模板匹配。
        local px = util.to_int(util.round(CLEAR_MAP_HOVER[1] * width / 2560))
        local pyc = util.to_int(util.round(CLEAR_MAP_HOVER[2] * height / 1440))
        Auto.mouse_to_blank({ coordinate = { px, pyc } })
    end
end

function Runner:has_wrapped_results(frame)
    -- 新版英文结算标题分为两行。先检查标题、经验和确认按钮的蓝色区域，避免每帧调用 OCR。
    local title_box = { 40, 32, 310, 155 }
    if frame:blue_fraction(title_box) < 0.07
        or frame:blue_fraction({ 306, 82, 670, 122 }) < 0.10
        or not frame:bottom_right_button_ready({ 2110, 1240, 2450, 1360 }) then
        return false
    end
    local text = string.lower(frame:read_text(title_box))
    local compact = util.remove_unicode_spaces(text)
    return compact == "finalbattleresults"
end

util.register("shared.schemacraft.runner_core", M)
return M
