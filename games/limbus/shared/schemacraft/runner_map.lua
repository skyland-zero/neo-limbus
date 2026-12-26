-- schemacraft/runner_map.lua: map traversal and node entry logic for SchemacraftRunner.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local rpc = require("shared.runtime.limbus_auto.rpc")
local call = rpc.call
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local F = require("shared.schemacraft.frame")
local map_mod = require("shared.schemacraft.schemacraft_map")
local Runner = require("shared.schemacraft.runner_core").Runner

local ROLL_DICE = F.ROLL_DICE
local CLEAR_MAP_HOVER = F.CLEAR_MAP_HOVER
local SCAN_MAP = F.SCAN_MAP
local SCAN_MAP_UP = F.SCAN_MAP_UP
local read_map = map_mod.read_map
local cell_key = map_mod.cell_key

local function monotonic()
    return Auto.now_s()
end

local function has_literal(text, needle)
    return string.find(text, needle, 1, true) ~= nil
end

local function format_point(p)
    if p == nil then return "nil" end
    return "(" .. tostring(p[1]) .. ", " .. tostring(p[2]) .. ")"
end

function Runner:next_map_action(frame)
    local rolled = frame:blue_fraction({ 2434, 1060, 2442, 1110 }) >= 0.5
    if self.route.entered then
        -- 移动过场可能先露出旧地图，等本次投掷的高亮收起再更换地图原点。
        if rolled then
            return nil
        end
        self.route:arrive()
        self.entering_event = false
    end
    local view = read_map(frame, self.route.current)
    local sim_enabled = cfg.simulator ~= nil and cfg.simulator ~= false and cfg.simulator ~= 0 and cfg.simulator ~= ""
    if view == nil and not sim_enabled and not self.map_hover_cleared then
        self.map_hover_cleared = true
        self.map_scan_at = 0
        return { "移开鼠标，重新识别地图", CLEAR_MAP_HOVER }
    end
    if view ~= nil then
        self.map_hover_cleared = false
    end
    if view ~= nil then
        local target = self.route:choose(view)
        if target ~= nil then
            self.route.target = target
            local target_key = cell_key(target)
            local kind = self.route.kinds[target_key]
            self.entering_event = kind == "event_node" or kind == "new"
            local label
            if kind == "boss_node" then
                label = "选择第 1 层首领节点"
            elseif kind == "cleared_node" then
                label = "沿最短路回到已通关节点"
            else
                label = "前往相邻的新节点"
            end
            return { label, view.nodes[target_key].point }
        end
    end

    local any_lit = view ~= nil and view:any_lit()
    if not rolled and not any_lit then
        if frame:blue_fraction({ 2234, 1060, 2330, 1106 }) > 0.45 then
            self.route:clear_rejected()
            self:reset_map_roll()
            return { "投掷骰子", ROLL_DICE }
        end
        return nil
    end

    local now = monotonic()
    if self.map_scan_at == nil or self.map_scan_at == 0 then
        self.map_scan_at = now + 2
    elseif now >= self.map_scan_at then
        if self.map_scans == nil then
            if frame:map_route_above() then
                self.map_scans = { SCAN_MAP_UP, SCAN_MAP }
            else
                self.map_scans = { SCAN_MAP, SCAN_MAP_UP }
            end
        end
        if #self.map_scans > 0 then
            local position = self.map_scans[1]
            local rest = {}
            for i = 2, #self.map_scans do rest[#rest + 1] = self.map_scans[i] end
            self.map_scans = rest
            self.map_scan_at = now + 4
            local reason = view == nil and "未识别到玩家图标" or "未识别到可达路线"
            log.info(string.format("图式构筑：%s，调整地图后重试", reason))
            return { "搜索地图上可达的节点", position }
        end
        local reason = view == nil and "未识别到玩家图标" or "未识别到可达路线"
        self:save_map_failure(frame, reason)
        error("未识别到通往新节点的路线，已保留当前局", 0)
    end
    return nil
end

function Runner:save_map_failure(frame, reason)
    local rel = "cache/schemacraft/" .. tostring(self.run_id) .. "-map-failure.png"
    local res = call("sc_save_frame", { path = rel, frame_id = frame.frame_id })
    if res ~= nil and res.saved == true then
        local cur = format_point(self.route.current)
        local tgt = self.route.target ~= nil and format_point(self.route.target) or "nil"
        log.warning(string.format(
            "图式构筑：%s，当前位置=%s，目标=%s，彩色截图=%s",
            tostring(reason), cur, tgt, rel
        ))
    else
        log.exception("图式构筑：保存地图故障截图失败")
    end
end

function Runner:enter_node(frame, position)
    self:update_schema(frame)
    if self:should_settle() then
        self.entering_encounter = false
        return { "关闭遭遇面板，准备结算", { 720, 430 } }
    end
    if self.schema == nil then
        return nil
    end
    local target = self.route.target
    local kind = nil
    if target ~= nil then
        kind = self.route.kinds[cell_key(target)]
    end
    local visited = kind == "cleared_node" or frame:find("already_visited_assets", nil, 0.90) ~= nil
    local title = ""
    if (not visited) and ((not self.entering_encounter) or kind == "boss_node" or target == nil) then
        title = frame:read_text({ 1770, 38, 2520, 176 })
        local lt = string.lower(title)
        visited = util.find_word_ws_word_ci(lt, "already", "visited", 0)
            or has_literal(title, "已访问") or has_literal(title, "已探索") or has_literal(title, "已通过")
    end
    local lower_title = string.lower(title)
    local boss = frame:find("boss_encounter_assets", nil, 0.9) ~= nil
    boss = boss or util.find_word_ws_word_ci(lower_title, "boss", "encounter", 1) or has_literal(title, "头目遭遇")
    -- 进入时的 CONNECTING 提示可能遮住标题，保留此节点已经核实的首领身份。
    boss = boss or (self.entering_encounter and self.route.entered and self.boss_encounter and kind == "boss_node")
    -- 接手续局或跨多格点首领时，先从详情核实目标。
    if target == nil and not boss then
        return { "关闭节点详情，重新选路", { 720, 430 } }
    end
    if target ~= nil then
        local cx, cy = self.route.current[1], self.route.current[2]
        if math.abs(target[1] - cx) + math.abs(target[2] - cy) > 1 and not boss then
            self.route:reject_target()
            self.entering_event = false
            return { "关闭节点详情，重新选路", { 720, 430 } }
        end
    end
    self.route.entered = target ~= nil
    self:reset_map_roll()
    if target ~= nil and visited then
        self.route.kinds[cell_key(target)] = "cleared_node"
        self.entering_encounter = false
        self.entering_event = false
        return { "确认移动到已通关节点", position }
    end
    if target ~= nil and (util.find_word_ws_word_ci(lower_title, "regular", "encounter", 1) or has_literal(title, "普通遭遇")) then
        self.route.kinds[cell_key(target)] = "regular_encounter_node"
        self.entering_event = false
    elseif target ~= nil and (util.has_word_ci(lower_title, "event") or has_literal(title, "事件")) then
        self.route.kinds[cell_key(target)] = "event_node"
        self.entering_event = true
    end
    self:begin_node()
    self.boss_encounter = boss
    self.entering_encounter = true
    self.reward_counted = false
    local final_kind = nil
    if target ~= nil then
        final_kind = self.route.kinds[cell_key(target)]
    end
    local label = final_kind == "event_node" and "进入事件节点" or "进入遭遇节点"
    return { label, position }
end

function Runner:record_regular_win()
    if not self.boss_encounter and not self.reward_counted then
        self.regular_wins = self.regular_wins + 1
        self.reward_counted = true
        local schema_text = "?"
        if self.schema ~= nil then schema_text = tostring(self.schema) end
        log.info("图式构筑：第 " .. schema_text .. " 层已赢 " .. tostring(self.regular_wins) .. " 场普通战")
    end
end


util.register("shared.schemacraft.runner_map", { Runner = Runner })
return { Runner = Runner }
