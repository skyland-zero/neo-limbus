-- schemacraft/runner_states.lua: pass screen, defeat retry, schema tracking and node timing/logging.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local F = require("shared.schemacraft.frame")
local map_mod = require("shared.schemacraft.schemacraft_map")
local Runner = require("shared.schemacraft.runner_core").Runner

local WEEKLY_EXP_CAP = F.WEEKLY_EXP_CAP

local function monotonic()
    return Auto.now_s()
end

local function has_literal(text, needle)
    return string.find(text, needle, 1, true) ~= nil
end

function Runner:find_overlay_tutorial_back(frame)
    local position = frame:find("tutorial_back_overlay_assets", nil, 0.93)
    -- 首页和罪人卡包页的返回箭头与教程页同形，误点会退出图式构筑或退回奖励选择。
    if position ~= nil and (frame:is_lobby() or frame:find("sinner_packs_assets") ~= nil) then
        return nil
    end
    return position
end

function Runner:looks_like_pass_screen(frame)
    local text = frame:read_text({ 1880, 160, 2420, 290 })
    return util.find_phrase_optional_space(text, "经验", "上限")
        or has_literal(text, "每周经验")
        or has_literal(text, "周经验")
        or has_literal(string.lower(text), "weekly")
end

function Runner:handle_pass_screen(frame)
    self.waiting_for_battle = false
    self:log_node(true)
    if not self.checked_lobby_limit then
        local exp = frame:read_lobby_weekly_exp()
        -- 读不出时照常开局，真到上限会由 empty_runs 停下。
        if exp ~= nil and exp >= WEEKLY_EXP_CAP then
            self.weekly_limit_reached = true
        end
        self.checked_lobby_limit = true
    end
    if self.weekly_limit_reached then
        return { "本周图式构筑通行证经验已达上限", nil }
    end
    if self.empty_runs >= 2 then
        return { "连续两局未获得通行证经验，已停止", nil }
    end
    self.schema = nil
    self.route = map_mod.FloorMap.new()
    self.node_number = 0
    self.map_since = nil
    self.regular_wins = 0
    self.reward_counted = false
    self.boss_encounter = false
    self.entering_encounter = false
    self.settle_at_map = false
    self.settlement_confirmed = false
    self.round_exp = nil
    self:reset_map_roll()
    self.entering_event = false
    self.event_confirm = nil
    self:reset_reward_choices()
    return { "进入图式构筑或开始下一局", { 2173, 1216 } }
end

function Runner:is_defeat_retry(frame)
    -- Chinese UI has no localized change_team_and_retry template yet.
    local text = frame:read_text({ 2050, 1200, 2460, 1360 })
    return has_literal(text, "重试") or has_literal(string.lower(text), "retry")
end

function Runner:leave_defeat()
    self:end_node_battle("失败")
    self.waiting_for_battle = false
    self.entering_encounter = false
    self.settle_at_map = true
    -- 点击地图格之间的空白，关闭战败后的遭遇面板。
    return { "战斗失利，返回地图结算本局", { 1115, 556 } }
end

function Runner:update_schema(frame)
    local schema = frame:schema_number()
    if self.schema ~= nil and schema ~= nil and schema < self.schema then
        return
    end
    if schema ~= nil and schema ~= self.schema then
        if self.schema ~= nil then
            self.regular_wins = 0
            self.route = map_mod.FloorMap.new()
            self:reset_map_roll()
        end
        self.schema = schema
        self.node_number = 0
        log.info("图式构筑：进入第 " .. tostring(schema) .. " 层")
    end
end

function Runner:begin_node()
    if self.node_timing == nil and self.schema ~= nil then
        local started_at = monotonic()
        local route_seconds = nil
        if self.map_since ~= nil then
            route_seconds = started_at - self.map_since
        end
        self.node_timing = F.NodeTiming.new(self.schema, started_at, route_seconds)
        self.map_since = nil
    end
end

function Runner:end_node_battle(outcome)
    local node = self.node_timing
    if node ~= nil and node.outcome == nil then
        node.kind = self.boss_encounter and "首领战" or "普通战"
        node.outcome = outcome
        node.battle_ended_at = monotonic()
    elseif node ~= nil and outcome == "失败" then
        -- 失败也会先显示战报，稍后出现重试界面。
        node.outcome = outcome
    end
end

function Runner:log_node(interrupted)
    local node = self.node_timing
    if node == nil then
        return
    end
    self.node_timing = nil
    self.node_number = self.node_number + 1
    local now = monotonic()
    local battle = "-"
    local after_battle = "-"
    if node.battle_ended_at ~= nil then
        after_battle = string.format("%.2f", now - node.battle_ended_at)
        if node.battle_started_at ~= nil then
            battle = string.format("%.2f", node.battle_ended_at - node.battle_started_at)
        end
    end
    local foreground_wait = node.foreground_wait or 0
    if self.inactive_since ~= nil then
        foreground_wait = foreground_wait + (now - self.inactive_since)
    end
    local result_text
    if interrupted then
        result_text = "中断"
    else
        result_text = node.outcome or "中断"
    end
    local route_text = "-"
    if node.route_seconds ~= nil then
        route_text = string.format("%.2f", node.route_seconds)
    end
    log.info(string.format(
        "图式构筑节点 运行=%s 局=%s 层=%s 节点=%s 类型=%s 结果=%s 选路秒=%s 节点秒=%.2f 战斗秒=%s 战后秒=%s 前台等待秒=%.2f",
        tostring(self.run_id),
        tostring(self.completed_rounds + 1),
        tostring(node.floor),
        tostring(self.node_number),
        tostring(node.kind),
        result_text,
        route_text,
        now - node.started_at,
        battle,
        after_battle,
        foreground_wait
    ))
end

function Runner:should_settle()
    if self.settle_at_map then return true end
    return self.schema ~= nil and self.schema >= 2
end

util.register("shared.schemacraft.runner_states", { Runner = Runner })
return { Runner = Runner }
