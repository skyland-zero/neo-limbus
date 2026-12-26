-- schemacraft/runner_actions.lua: SchemacraftRunner next_action state machine.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local util = require("shared.runtime.limbus_util")
local F = require("shared.schemacraft.frame")
local Runner = require("shared.schemacraft.runner_core").Runner

local MAP_SETTINGS = F.MAP_SETTINGS
local REPORT_CONFIRM = F.REPORT_CONFIRM
local RESULT_CONFIRM = F.RESULT_CONFIRM
local PASS_CONFIRM = F.PASS_CONFIRM
local REWARD_CONFIRM = F.REWARD_CONFIRM
local TEAM_LIMIT_CANCEL = F.TEAM_LIMIT_CANCEL
local SCHEMA_CONFIRM = F.SCHEMA_CONFIRM
local START_CRAFT = F.START_CRAFT
local RESULT_LIMIT_BOXES = F.RESULT_LIMIT_BOXES

local function monotonic()
    return Auto.now_s()
end

local function has_literal(text, needle)
    return string.find(text, needle, 1, true) ~= nil
end


function Runner:next_action(frame)
    if self.respite_picked and not frame:find("respite_title_assets") then
        self.respite_picked = false
    end
    local position = frame:find("tutorial_back_assets", nil, 0.93)
    if position == nil then position = frame:find("tutorial_back_mobile_assets", nil, 0.93) end
    if position == nil then position = self:find_overlay_tutorial_back(frame) end
    if position ~= nil then
        return { "关闭图式构筑教程", position }
    end
    if frame:find("choose_elite_reward_assets", nil, 0.91) ~= nil then
        if self.node_timing ~= nil then
            self.node_timing.kind = "精英战"
        end
        if frame:find("unclaimed_elite_rewards_assets", nil, 0.92) ~= nil then
            return { "确认放弃精英奖励", { 1480, 916 } }
        end
        local confirm_pos = frame:find("confirm_elite_reward_assets", nil, 0.85)
        if confirm_pos ~= nil then
            if frame:bright_fraction("confirm_elite_reward_assets") > 0.16 then
                return { "确认精英奖励", confirm_pos }
            end
        end
        local decline_pos = frame:find("decline_elite_reward_assets", nil, 0.88)
        if decline_pos ~= nil then
            return { "跳过精英奖励", decline_pos }
        end
        return nil
    end
    if frame:find("pass_level_up_assets") ~= nil then
        return { "确认通行证经验", PASS_CONFIRM }
    end
    if frame:find("final_battle_results_assets") ~= nil or self:has_wrapped_results(frame) then
        self:log_node()
        self.waiting_for_battle = false
        self.checked_lobby_limit = false
        if self.round_exp == nil then
            local exp_text = frame:read_text({ 442, 82, 880, 122 })
            local exp_digits = util.find_plus_digits(exp_text)
            if exp_digits == nil then
                return nil
            end
            self.round_exp = tonumber(exp_digits)
            self.completed_rounds = self.completed_rounds + 1
            if self.round_exp ~= 0 then
                self.empty_runs = 0
            else
                self.empty_runs = self.empty_runs + 1
            end
            local status = self:weekly_limit_status(frame, RESULT_LIMIT_BOXES)
            if status ~= nil then
                self.weekly_limit_reached = status == "reached"
            end
        end
        return { "本局获得 " .. string.format("%d", self.round_exp) .. " 点通行证经验", RESULT_CONFIRM }
    end
    if frame:find("forfeit_schemacraft_dialog_assets") ~= nil then
        self.settlement_confirmed = true
        return { "确认按当前进度结算", { 1480, 916 } }
    end
    if frame:find("schemacraft_pass_assets") ~= nil then
        return self:handle_pass_screen(frame)
    end
    if self.settlement_confirmed then
        return nil
    end
    if frame:find("forfeit_schemacraft_assets") ~= nil then
        return { "结束本局并结算经验", { 1280, 780 } }
    end
    if frame:find("change_team_and_retry_assets") ~= nil then
        return self:leave_defeat()
    end
    if frame:find("replace_ego_assets") ~= nil then
        -- 不同版本的取消按钮高度不同，只识别弹窗左侧的按钮。
        local positions = frame:text_positions({ 960, 1000, 1210, 1140 })
        for i = 1, #positions do
            local text, pos = positions[i][1], positions[i][2]
            if util.has_word_ci(string.lower(text), "cancel") or util.find_phrase_optional_space(text, "取", "消") then
                self.keep_existing_ego = true
                return { "保留已有 E.G.O.", pos }
            end
        end
        return nil
    end
    if frame:find("team_limit_exceeded_assets") ~= nil then
        self.reward_team_full = true
        self.keep_existing_team = true
        self.team_sliver_tab = nil
        self:skip_pending_reward()
        return { "保留现有队伍", TEAM_LIMIT_CANCEL }
    end
    if frame:find("battle_report_assets") ~= nil then
        self:end_node_battle("胜利")
        self.waiting_for_battle = false
        self.entering_encounter = false
        return { "确认战斗报告", REPORT_CONFIRM }
    end
    local schema_clear = frame:find("schema_clear_rewards_assets") ~= nil
    if schema_clear or frame:find("sinner_packs_assets") ~= nil then
        if schema_clear then self.settle_at_map = true end
        self:reset_reward_choices()
        if frame:bottom_right_button_ready() then
            if schema_clear then
                return { "确认本层通关奖励", SCHEMA_CONFIRM }
            end
            return { "确认罪人奖励包", SCHEMA_CONFIRM }
        end
        if schema_clear then
            return { "选择重抽次数和罪人包", { 358, 536 } }
        end
        return { "选择第一位罪人的奖励包", { 370, 360 } }
    end
    if frame:find("battle_reward_pack_choice_assets") ~= nil then
        self:reset_reward_choices()
        self:record_regular_win()
        if frame:bottom_right_button_ready() then
            return { "打开选中的奖励包", { 2330, 1319 } }
        end
        return { "选择中间奖励包", { 1268, 550 } }
    end
    local boss_reward = frame:find("boss_clear_reward_assets")
    local clear_matches = frame:find("clear_reward", { 240, 27, 840, 89 }, 0.88)
    if boss_reward ~= nil or #clear_matches > 0 then
        if boss_reward == nil then
            self:record_regular_win()
        end
        local full = frame:find("team_full", { 300, 520, 2110, 720 }, 0.77)
        if #full > 0 then
            self.reward_team_full = true
            self.keep_existing_team = false
            self.team_sliver_tab = nil
            self:skip_pending_reward()
            local x = full[1][1]
            self.pending_sliver_tab = { x + 82, 384 }
            return { "队伍已满，改领人格碎片", self.pending_sliver_tab }
        end
        if self.keep_existing_team then
            -- 取消超员弹窗后满员人格仍处于选中态，将同一张卡改为碎片后再确认。
            if self.team_sliver_tab == nil then
                local id_area = self:_id_tab_area(frame)
                local tabs = self:_id_sliver_tabs(frame, id_area)
                for i = 1, #tabs do
                    local x, y = tabs[i][1], tabs[i][2]
                    if frame:blue_fraction({ x - 145, 405, x + 45, 427 }) > 0.15
                        and frame:card_tab_selected({ x - 144, y }, { x, y }) then
                        self.team_sliver_tab = { x, y }
                        break
                    end
                end
            end
            if self.team_sliver_tab == nil then
                return nil
            end
            local x, y = self.team_sliver_tab[1], self.team_sliver_tab[2]
            if not frame:card_tab_selected({ x, y }, { x - 144, y }) then
                return { "队伍已满，改领人格碎片", self.team_sliver_tab }
            end
            self.keep_existing_team = false
            self.team_sliver_tab = nil
        end
        if self.keep_existing_ego then
            -- 取消弹窗后替换选项仍然选中，将同一张卡改为碎片后再确认。
            if self.ego_sliver_tab == nil then
                local positions = frame:text_positions({ 1470, 340, 2350, 413 })
                for i = 1, #positions do
                    local text, pos = positions[i][1], positions[i][2]
                    local x, y = pos[1], pos[2]
                    local lower = string.lower(text)
                    if (has_literal(lower, "sliver") or has_literal(text, "残片"))
                        and frame:blue_fraction({ x - 145, 405, x + 45, 427 }) > 0.15
                        and frame:card_tab_selected({ x - 144, y }, { x, y }) then
                        self.ego_sliver_tab = { x, y }
                        break
                    end
                end
            end
            if self.ego_sliver_tab == nil then
                return nil
            end
            local x, y = self.ego_sliver_tab[1], self.ego_sliver_tab[2]
            if not frame:card_tab_selected({ x, y }, { x - 144, y }) then
                return { "改领 E.G.O. 碎片", self.ego_sliver_tab }
            end
            self.keep_existing_ego = false
            self.ego_sliver_tab = nil
        end
        -- 战后奖励按钮右侧显示选取计数，只检测左侧确认区域的蓝底。
        if frame:bottom_right_button_ready({ 2165, 1250, 2338, 1374 }) then
            return { "领取战后奖励", REWARD_CONFIRM }
        end
        return self:choose_reward(frame)
    end
    if frame:find("ego_passives_assets", nil, 0.91) ~= nil then
        -- 移动端可能打开技能详情并暂停战斗，关闭后让当前战斗继续。
        self.waiting_for_battle = true
        return { "关闭 E.G.O. 详情，继续战斗", { 690, 280 } }
    end
    if frame:find("battle_pause_assets") ~= nil then
        self.waiting_for_battle = true
        if self.node_timing ~= nil and self.node_timing.battle_started_at == nil then
            self.node_timing.kind = self.boss_encounter and "首领战" or "普通战"
            self.node_timing.battle_started_at = monotonic()
        end
        return nil
    end
    if frame:find("respite_title_assets") ~= nil then
        self.entering_encounter = false
        self:reset_map_roll()
        if self.node_timing ~= nil then
            self.node_timing.kind = "休整"
        end
        local text = frame:read_text({ 900, 450, 1750, 580 })
        if has_literal(text, "未领取") or has_literal(string.lower(text), "unclaimed") then
            if self.node_timing ~= nil then
                self.node_timing.outcome = "完成"
            end
            return { "确认未领取奖励提示", { 1480, 916 } }
        end
        if not self.respite_picked then
            self.respite_picked = true
            return { "选择额外投掷次数", { 2134, 538 } }
        end
        local blue_pos = frame:blue_button_center()
        if blue_pos ~= nil then
            if self.node_timing ~= nil then
                self.node_timing.outcome = "完成"
            end
            return { "确认休整奖励", blue_pos }
        end
        return { "选择额外投掷次数", { 2134, 538 } }
    end
    local to_battle = frame:find("to_battle_assets", nil, 0.78)
    if to_battle ~= nil then
        if frame:blue_fraction(frame:box("to_battle_assets")) > 0.15 then
            self.waiting_for_battle = true
            return { "开始自动战斗，等待报告", to_battle }
        end
    end
    local enter_repr = frame:find("enter_representation_assets")
    if enter_repr ~= nil then
        return self:enter_node(frame, enter_repr)
    end
    if frame:find("map_info_assets", nil, 0.92) ~= nil then
        if self.entering_encounter then
            return nil
        end
        self:log_node()
        if self.map_since == nil then
            self.map_since = monotonic()
        end
        self.event_confirm = nil
        self:update_schema(frame)
        if self:should_settle() then
            self.settle_at_map = true
            return { "打开地图设置，准备结算", MAP_SETTINGS }
        end
        if self.schema == nil then
            return nil
        end
        return self:next_map_action(frame)
    end
    if self.entering_event and self.route.entered then
        if self.event_confirm then
            local positions = frame:text_positions({ 2080, 720, 2470, 950 })
            for i = 1, #positions do
                local text, pos = positions[i][1], positions[i][2]
                local compact = string.lower((string.gsub(text, " ", "")))
                if compact == "confirm" or compact == "确认" or compact == "确定" then
                    if self.node_timing ~= nil then
                        self.node_timing.kind = "事件"
                        self.node_timing.outcome = "跳过"
                    end
                    return { "确认事件选项", pos }
                end
            end
        else
            local positions = frame:text_positions({ 1570, 395, 2460, 790 })
            for i = 1, #positions do
                local text, pos = positions[i][1], positions[i][2]
                local lower = string.lower(text)
                if util.has_word_ci(lower, "decline") or util.has_word_ci(lower, "leave")
                    or util.find_word_ci(lower, "walk away", 1) ~= nil
                    or util.find_word_ci(lower, "do nothing", 1) ~= nil
                    or has_literal(text, "拒绝") or has_literal(text, "离开") or has_literal(text, "什么也不做") then
                    self.event_confirm = true
                    self.entering_encounter = false
                    return { "选择离开事件", pos }
                end
            end
        end
    end
    if frame:find("starting_team_assets") ~= nil then
        if not frame:selected_tab({ 880, 94, 1080, 110 }) then
            return { "切换到随机队伍", { 975, 84 } }
        end
        if frame:bottom_right_button_ready() then
            self.schema = 1
            return { "使用随机队伍开局", START_CRAFT }
        end
    end
    local entry_pos = frame:find("schemacraft_entry_assets")
    if entry_pos ~= nil then
        return { "打开图式构筑", entry_pos }
    end
    local drive_pos = frame:find("home/drive_assets")
    if drive_pos == nil then drive_pos = frame:find("drive_assets") end
    if drive_pos ~= nil then
        return { "打开 Drive", drive_pos }
    end
    if frame:is_lobby() or self:looks_like_pass_screen(frame) then
        return self:handle_pass_screen(frame)
    end
    if self:is_defeat_retry(frame) then
        return self:leave_defeat()
    end
    if not self.waiting_for_battle and (self.route.target ~= nil or frame:schema_number() ~= nil) then
        local button = frame:text_positions({ 2070, 1200, 2450, 1350 })
        local parts = {}
        for i = 1, #button do parts[#parts + 1] = button[i][1] end
        local label = table.concat(parts, " ")
        local lower_label = string.lower(label)
        if util.has_word_ci(lower_label, "unreachable")
            or has_literal(label, "无法到达") or has_literal(label, "不可到达") then
            self.route:reject_target()
            self.entering_event = false
            return { "关闭节点详情，重新选路", { 720, 430 } }
        end
        if util.find_word_ci(lower_label, "enter representation", 1) ~= nil
            or util.find_word_ci(lower_label, "enter event", 1) ~= nil
            or util.find_phrase_optional_space(label, "进入", "表象")
            or util.find_phrase_optional_space(label, "进入", "事件") then
            if #button > 0 then
                return self:enter_node(frame, button[1][2])
            end
        end
    end
    return nil
end


util.register("shared.schemacraft.runner_actions", { Runner = Runner })
return { Runner = Runner }
