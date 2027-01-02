-- mirror/road.lua: in-mirror pathfinding, restart and event handling.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local core = require("shared.mirror.core")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local event_handling_mod = require("shared.battle.event_handling")
local search_road_mod = require("shared.mirror.search_road")
local battle_mod = require("shared.battle.battle")
local battle_common = require("shared.battle.battle_parts.common")

local M = {}

local function call_retry()
    return retry_mod.retry()
end

local function call_back_init_menu()
    return back_init_menu_mod.back_init_menu()
end

local function get_event_handling()
    return event_handling_mod.event_handling
end

local function error_text(err)
    local s = tostring(err)
    local stripped = string.match(s, "^[A-Za-z_][A-Za-z0-9_]*Error: (.*)$")
    if stripped ~= nil then
        return stripped
    end
    return s
end

local function is_input_attribute_error(err)
    return type(err) == "table" and err.kind == "input_attribute"
end

local function _search_road_impl(self)
    if cfg.mirror_keyboard_simple_pathfinding then
        if search_road_mod.search_road_simple_keyboard() then
            return true
        end
        log.debug("简单键盘寻路失败，回退到常规寻路")
    end

    local has_peek = type(self.mirror_map.peek_next_step) == "function"
        and type(self.mirror_map.consume_next_step) == "function"
    local routed = false
    local routed_dir = nil
    local routed_src = nil
    local routed_reclicks = 0
    local road_info = {
        res = "miss",
        src = "none",
        dir = "-",
        wait_s = 0,
        left_map = false,
        reclicks = 0,
        bus_miss = false,
        fallback = false,
        q_left = nil,
    }
    local function finish_road_info(ok_val)
        if type(self.mirror_map) == "table" and type(self.mirror_map.floor_map) == "table" then
            road_info.q_left = #self.mirror_map.floor_map
        end
        self._last_road_stat = road_info
        local rs = self._road_stats
        if type(rs) ~= "table" then
            rs = { calls = 0, planned = 0, fallback = 0, bus_miss = 0, left_timeout = 0, reclicks = 0, wait_s = 0 }
            self._road_stats = rs
        end
        rs.calls = (tonumber(rs.calls) or 0) + 1
        if road_info.fallback then
            rs.fallback = (tonumber(rs.fallback) or 0) + 1
        elseif ok_val then
            rs.planned = (tonumber(rs.planned) or 0) + 1
        end
        if road_info.bus_miss then rs.bus_miss = (tonumber(rs.bus_miss) or 0) + 1 end
        if road_info.res == "wait_timeout" then rs.left_timeout = (tonumber(rs.left_timeout) or 0) + 1 end
        rs.reclicks = (tonumber(rs.reclicks) or 0) + (tonumber(road_info.reclicks) or 0)
        rs.wait_s = (tonumber(rs.wait_s) or 0) + (tonumber(road_info.wait_s) or 0)
        return ok_val
    end
    local ok, err = pcall(function()
        local function fetch_next_step()
            -- Avoid Lua `a and b or c` trap: peek_next_step() returning false would invoke get_next_step() and double-pop!
            if has_peek then
                return self.mirror_map:peek_next_step()
            end
            return self.mirror_map:get_next_step()
        end

        local function try_enter_step(step_node, src_suffix)
            if step_node == true then
                routed = true
                routed_src = "direct"
                return true
            end
            local entered, enter_src, enter_reclicks = self.mirror_map:enter_next_node(step_node)
            local internal_rc = tonumber(enter_reclicks) or 0
            if entered then
                routed = true
                routed_dir = step_node
                routed_src = (enter_src or "node") .. (src_suffix or "")
                routed_reclicks = internal_rc
                return true
            end
            if not Auto.find_element("mirror/road_in_mir/legend_assets.png", { take_screenshot = true }) then
                log.info("进入下一节点(" .. tostring(step_node) .. ")期间已离开地图，保留队列并跳过回退")
                routed = true
                routed_dir = step_node
                routed_src = "left_map"
                routed_reclicks = internal_rc
                return true
            end
            local fail_reason = tostring(enter_src or "miss")
            road_info.src = "enter_fail:" .. fail_reason
            road_info.dir = tostring(step_node)
            road_info.reclicks = internal_rc
            -- @debug-begin
            if type(Auto.debug_capture) == "function" then
                Auto.debug_capture("misc", "road_enter_fail_f" .. tostring(self.floor), nil, {
                    dir = tostring(step_node),
                    reason = fail_reason,
                    reclick = internal_rc,
                }, self.floor)
            end
            -- @debug-end
            log.info(string.format(
                "路线%s(方向=%s reason=%s reclick=%d)但进入节点失败，保留队列并回退最近节点法",
                src_suffix == "_retry" and "重规划成功" or "已规划",
                tostring(step_node), fail_reason, internal_rc
            ))
            return true
        end

        local next_node = fetch_next_step()
        if next_node then
            return try_enter_step(next_node, "")
        end
        if not Auto.find_element("mirror/road_in_mir/legend_assets.png", { take_screenshot = true }) then
            local map_ready = false
            for _ = 1, 2 do
                Auto.sleep(0.3)
                if Auto.take_screenshot() ~= nil
                    and Auto.find_element("mirror/road_in_mir/legend_assets.png")
                then
                    map_ready = true
                    break
                end
            end
            if not map_ready then
                road_info.src = "not_on_map"
                road_info.res = "skip"
                log.info("等待后仍不在路线图界面，跳过本轮回退寻路")
                routed = false
                routed_src = "not_on_map"
                return
            end
            next_node = fetch_next_step()
            if next_node then
                return try_enter_step(next_node, "_retry")
            end
        end
        -- Floor-entry fade-in (black overlay + revive banner) can match legend_assets faintly before nodes render.
        -- Wait briefly and retry planning before emitting plan_empty / falling back to fb_default.
        for retry_idx, wait_s in ipairs({ 0.3, 0.5 }) do
            Auto.sleep(wait_s)
            if Auto.take_screenshot() ~= nil
                and Auto.find_element("mirror/road_in_mir/legend_assets.png")
            then
                next_node = fetch_next_step()
                if next_node then
                    log.info(string.format("地图淡入后第%d次重规划成功", retry_idx))
                    return try_enter_step(next_node, "_retry")
                end
            end
        end
        road_info.src = "plan_empty"
        log.info("未能构建路线图，尝试使用最近节点法重新寻路")
        -- @debug-begin
        if type(Auto.debug_capture) == "function" then
            Auto.debug_capture("misc", "road_plan_empty_f" .. tostring(self.floor), nil, { floor = self.floor }, self.floor)
        end
        -- @debug-end
    end)
    if ok and not routed and routed_src == "not_on_map" then
        Auto.mouse_to_blank()
        return finish_road_info(false)
    end
    if not ok then
        if util.is_cancel(err) then
            Auto.mouse_to_blank()
            error(err, 0)
        end
        local err_msg = error_text(err)
        road_info.src = "onnx_err"
        if string.find(err_msg, "bus position not found", 1, true) then
            road_info.bus_miss = true
        end
        log.warning("使用onnx模型寻路出错，回退最近节点法:" .. err_msg)
        Auto.mouse_to_blank()
    elseif routed then
        Auto.mouse_to_blank()
        road_info.src = tostring(routed_src or "node")
        road_info.dir = tostring(routed_dir or "-")
        road_info.res = "ok"
        if routed_src ~= "left_map" then
            local wait_t0 = Auto.wall_s()
            local left_map = false
            local reclick_count = 0
            -- CONNECTING/加载期间地图仍可见，等待上限放宽到约 10s，并在等待期内补检「进入」按钮防止空等。
            for i = 1, 30 do
                if not Auto.find_element("mirror/road_in_mir/legend_assets.png", { take_screenshot = true }) then
                    left_map = true
                    break
                end
                if i % 4 == 0 then
                    if Auto.find_element("base/retry_countdown.png")
                        or Auto.find_element("base/retry.png", { threshold = 0.85 })
                    then
                        log.info(string.format("等待离开路线图期间检测到网络重试弹窗，执行 retry (dir=%s)", tostring(routed_dir)))
                        call_retry()
                    elseif reclick_count < 2
                        and Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true })
                    then
                        reclick_count = reclick_count + 1
                        log.debug(string.format(
                            "等待离开路线图期间补点进入按钮 (%d/2): dir=%s src=%s",
                            reclick_count, tostring(routed_dir), tostring(routed_src)
                        ))
                    end
                end
                Auto.sleep(0.25)
            end
            road_info.wait_s = Auto.wall_s() - wait_t0
            road_info.left_map = left_map
            road_info.reclicks = reclick_count + (routed_reclicks or 0)
            -- 统一等确认离开路线图后再出队（覆盖 node / panel / mybus），避免未生效或超时时丢步导致下一秒方向错位。
            if has_peek and left_map then
                self._road_wait_timeout_streak = 0
                self.mirror_map:consume_next_step()
            elseif has_peek and not left_map then
                road_info.res = "wait_timeout"
                -- @debug-begin
                if type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("misc", "road_wait_timeout_f" .. tostring(self.floor), nil, { dir = tostring(routed_dir), src = tostring(routed_src), waited = road_info.wait_s }, self.floor)
                end
                -- @debug-end
                self._road_wait_timeout_streak = (tonumber(self._road_wait_timeout_streak) or 0) + 1
                if self._road_wait_timeout_streak >= 2 then
                    log.warning(string.format(
                        "连续%d次等待离开路线图超时，清空队列重新规划: dir=%s src=%s waited=%.2fs",
                        self._road_wait_timeout_streak, tostring(routed_dir), tostring(routed_src), road_info.wait_s
                    ))
                    self.mirror_map.floor_map = {}
                    self._road_wait_timeout_streak = 0
                else
                    log.warning(string.format(
                        "等待离开路线图超时，保留当前队列步骤: dir=%s src=%s waited=%.2fs",
                        tostring(routed_dir), tostring(routed_src), road_info.wait_s
                    ))
                end
            end
            log.debug(string.format(
                "等待离开路线图结束: dir=%s src=%s waited=%.2fs left_map=%s",
                tostring(routed_dir), tostring(routed_src), road_info.wait_s, tostring(left_map)
            ))
        else
            road_info.left_map = true
        end
        return finish_road_info(true)
    else
        Auto.mouse_to_blank()
    end

    road_info.fallback = true
    local early = nil
    local fallback_src = "fallback"
    local ok2, err2 = pcall(function()
        for _ = 1, 3 do
            while Auto.take_screenshot() == nil do end
            if search_road_mod.search_road_default_distance() then
                Auto.sleep(1)
                fallback_src = "fb_default"
                early = "true"
                return
            end
            if Auto.click_element("mirror/road_in_mir/enter_assets.png") then
                fallback_src = "fb_enter"
                early = "true"
                return
            end
            if call_retry() == false then
                fallback_src = "fb_retry_fail"
                early = "false"
                return
            end
        end
        for _ = 1, 3 do
            if not cfg.background_click then
                while Auto.take_screenshot() == nil do end
                if search_road_mod.search_road_farthest_distance() then
                    Auto.sleep(1)
                    fallback_src = "fb_farthest"
                    early = "true"
                    return
                end
                if call_retry() == false then
                    fallback_src = "fb_retry_fail"
                    early = "false"
                    return
                end
            end
        end
    end)
    if ok2 then
        if early == "true" then
            road_info.res = "fb_ok"
            road_info.src = road_info.src .. "->" .. fallback_src
            return finish_road_info(true)
        end
        if early == "false" then
            road_info.res = "fb_fail"
            road_info.src = road_info.src .. "->" .. fallback_src
            return finish_road_info(false)
        end
    else
        if util.is_cancel(err2) then
            error(err2, 0)
        end
        if is_input_attribute_error(err2) then
            log.error("寻路出错:" .. error_text(err2) .. ", 尝试重进镜牢")
        else
            log.error("寻路出错:" .. error_text(err2))
            road_info.res = "error"
            return finish_road_info(false)
        end
    end

    if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
        road_info.res = "fb_ok"
        road_info.src = road_info.src .. "->fb_enter2"
        return finish_road_info(true)
    end
    local start_time = Auto.wall_s()
    road_info.res = "reenter"
    log.info("寻路出错, 尝试重进镜牢")
    while true do
        if Auto.take_screenshot() ~= nil then
            local restore_time = Auto.get_restore_time()
            if restore_time ~= nil and restore_time > start_time then
                start_time = restore_time
            end
            if retry_mod.check_times(start_time) then
                call_back_init_menu()
                return finish_road_info(false)
            end
            Auto.mouse_to_blank()
            if Auto.click_element("mirror/road_in_mir/enter_assets.png") then
                road_info.res = "reenter_ok"
                return finish_road_info(true)
            end
            if Auto.click_element("home/drive_assets.png")
                or Auto.find_element("home/window_assets.png")
            then
                Auto.sleep(0.5)
                break
            end
            if Auto.click_element("mirror/road_in_mir/towindow&forfeit_confirm_assets.png") then
                break
            end
            if not Auto.click_element("mirror/road_in_mir/to_window_assets.png", { threshold = 0.75 }) then
                if Auto.click_element("mirror/road_in_mir/setting_assets.png") then
                    Auto.sleep(1)
                elseif call_retry() == false then
                    return finish_road_info(false)
                end
            end
        end
    end
    return finish_road_info(nil)
end

local function search_road(self)
    log.info("开始执行 镜牢寻路")
    local start_time = Auto.wall_s()
    local result = _search_road_impl(self)
    local dt = Auto.wall_s() - start_time
    local ri = self._last_road_stat
    if type(ri) == "table" then
        log.info(string.format(
            "[road F%s] res=%s src=%s dir=%s dt=%.2fs wait=%.2fs left_map=%s reclick=%d q_left=%s",
            tostring(self.floor or 0),
            tostring(ri.res),
            tostring(ri.src),
            tostring(ri.dir),
            dt,
            tonumber(ri.wait_s) or 0,
            tostring(ri.left_map == true),
            tonumber(ri.reclicks) or 0,
            tostring(ri.q_left)
        ))
    end
    local msg = "结束执行 镜牢寻路"
    log.info(msg)
    log.debug(msg .. " 耗时:" .. util.format_hms(dt))
    return result
end
M.search_road = search_road

local function re_start(self)
    local start_t = Auto.wall_s()
    local max_wait_s = retry_mod.DEFAULT_TASK_STALL_TIMEOUT or 90
    if type(retry_mod.get_task_stall_timeout) == "function" then
        local configured = tonumber(retry_mod.get_task_stall_timeout())
        if configured ~= nil and configured >= 30 then
            max_wait_s = configured
        end
    end
    local attempts = 0
    local dead_all_fails = 0
    log.info("[re_start] 开始放弃重开")
    while true do
        attempts = attempts + 1
        local restore_time = type(Auto.get_restore_time) == "function" and Auto.get_restore_time() or nil
        if restore_time ~= nil and restore_time > start_t then
            start_t = restore_time
        end
        local elapsed = math.max(0, Auto.wall_s() - start_t)
        if elapsed >= max_wait_s then
            log.warning(string.format(
                "[re_start] 放弃重开超时(%.1fs, attempts=%d)，尝试返回主界面兜底",
                elapsed, attempts
            ))
            call_back_init_menu()
            return false
        end
        if attempts % 10 == 0 then
            log.info(string.format(
                "[re_start] 等待退出镜牢界面 attempts=%d elapsed=%.1fs",
                attempts, elapsed
            ))
        end

        if Auto.take_screenshot() ~= nil then
            if Auto.click_element("mirror/road_in_mir/towindow&forfeit_confirm_assets.png") then
                break
            end
            if Auto.find_element("battle/dead_all.png") then
                local opt_idx = (dead_all_fails % 2 == 1) and 3 or 1
                log.warning(string.format(
                    "[re_start] 检测到残留全灭弹窗(dead_all)，尝试选择选项 #%d 退出战斗",
                    opt_idx
                ))
                local res = battle_common.dismiss_dead_all({
                    option_index = opt_idx,
                    max_attempts = 2,
                    settle_s = 0.5,
                    after_option_s = 0.3,
                    after_confirm_s = 0.8,
                    log_prefix = "[re_start]",
                })
                if res.closed then
                    dead_all_fails = 0
                else
                    dead_all_fails = dead_all_fails + 1
                    Auto.sleep(0.5)
                end
            elseif Auto.click_element("mirror/road_in_mir/forfeit_assets.png") then
                Auto.sleep(1)
            elseif not Auto.click_element("battle/give_up_assets.png")
                and not Auto.click_element("mirror/road_in_mir/setting_assets.png")
            then
                Auto.key_press("esc")
                Auto.sleep(1)
                if call_retry() == false then
                    return false
                end
            end
        else
            Auto.sleep(0.5)
        end
    end
    -- TODO耗时
    local defeat_elapsed = math.max(0, Auto.wall_s() - (tonumber(self.start_time) or Auto.wall_s()))
    local msg = "满 身 疮 痍 ！ 重 开 ！此次战败耗时" .. tostring(defeat_elapsed)
    log.info(msg)
    if type(self._build_stat_payload) == "function" and type(Auto.record_stat) == "function" then
        if self.current_floor_start_time ~= nil and self.floor and self.floor > 0 then
            self.current_floor_time_complete = false
            self:_log_floor_time(Auto.wall_s(), self.floor)
        end
        Auto.record_stat(self:_build_stat_payload("defeated", false, defeat_elapsed, self.floor))
        if type(self._log_run_summary) == "function" then
            self:_log_run_summary("defeated", defeat_elapsed, self.floor)
        end
        -- 标记本次战败已落库，防止随后领取战败通行证经验时 claim.lua 再写一条空 cleared 记录。
        self.defeat_stat_recorded = true
    end
    if type(self._reset_telemetry) == "function" then
        self:_reset_telemetry()
    end
    self.first_battle = true
    self.starlight_configured = false
    self.observe_done = false
    self.spiderweb_confirmed = false
    self.start_time = Auto.wall_s()
    self.solo_formation_attempts = 0
    if self.defense_for_solo then
        -- re_start 会复用当前 Mirror，新的镜牢需要重新献祭，不能沿用已耗尽的回合数。
        if self.defense_for_solo_state and type(self.defense_for_solo_state.reset_for_run) == "function" then
            self.defense_for_solo_state:reset_for_run()
        else
            self.defense_for_solo_state = battle_mod.DefenseForSoloState.new(self.defense_for_solo_turns)
        end
    end
    self.floor = 0
    self.floors_cleared = 0
    self.floor_records = {}
    self.current_floor_pack = ""
    self.current_floor_shop_s = 0
    self.find_road_total_time = 0
    self.battle_total_time = 0
    self.shop_total_time = 0
    self.event_total_time = 0
    self.event_times = 0
    self.battle_count = 0
    self.shop_count = 0
    self.pass_coins = nil
    self.theme_pack_timing_start_count = 0
    self.current_floor_start_time = nil
    self.current_floor_time_complete = false
    self.floor_detect_failed = false
end
M.re_start = re_start

local RISKY_EVENT_KEYWORDS = {
    "卡米拉", "圣诞", "聖誕", "小金", "玫瑰", "愤怒玫瑰", "憤怒玫瑰",
    "camilla", "santa", "crown of roses", "rose", "white gossypium", "白棉花",
}

local SAFE_EVENT_EXIT_TERMS = {
    "拒绝", "拒絕", "离开", "離開", "放弃", "放棄", "忽略", "跳过", "跳過", "无视", "無視", "转身", "轉身",
    "refuse", "leave", "ignore", "pass", "walk away", "decline", "skip",
}

local function detect_risky_event_keyword(text)
    local low = string.lower(tostring(text or ""))
    if low == "" then return nil end
    for _, kw in ipairs(RISKY_EVENT_KEYWORDS) do
        if string.find(low, string.lower(kw), 1, true) then
            return kw
        end
    end
    return nil
end
M._detect_risky_event_keyword = detect_risky_event_keyword

local function event_handling(self)
    log.info("开始执行 镜牢事件")
    -- 遇到有SKIP的情况
    local event_start_time = Auto.wall_s()
    local loop_count = 30
    Auto.set_model("clam")
    local event_chance = 15
    local exit_reason = "unknown"
    local picked_branch = "none"
    local check_count = 0
    local risky_checked = false
    local solo_15f_guard = util.is_enabled(self.defense_for_solo)
        and (util.is_enabled(self.parallel_mode) or self.route_id == "hos_ryoshu_solo_15f_low_starlight_route")

    local function step()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        if call_retry() == false then
            exit_reason = "retry_fail"
            return "false"
        end

        -- 如果在战斗中、进入配队界面或回到镜牢路线图中，则跳出循环
        if Auto.find_element("battle/turn_assets.png") then
            exit_reason = "battle"
            return "break"
        end
        if Auto.find_element("teams/identify_assets.png") then
            exit_reason = "team"
            return "break"
        end
        if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
            exit_reason = "map"
            return "break"
        end

        if event_chance == 0 then
            local key_word_position = Auto.find_element("event/advantage_check.png", { threshold = 0.78 })
            if key_word_position ~= nil then
                log.info("[ocr_tpl] hit=event/advantage_check.png slot=road_check")
            else
                key_word_position = Auto.find_language_text("判定", "check")
                local chk_hit = key_word_position ~= false and key_word_position ~= nil
                log.info("[ocr_tpl] fallback=road_check hit=" .. tostring(chk_hit))
                -- @debug-begin
                if chk_hit and type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("ocr", "ocr_fb_road_check", nil, { slot = "road_check", ocr_hit = chk_hit }, self.floor)
                end
                -- @debug-end
            end
            if key_word_position ~= false and key_word_position ~= nil then
                Auto.mouse_action_with_pos(key_word_position, { offset = false })
                event_chance = event_chance + 5
            end
        end
        if event_chance >= 5 and event_chance < 10 then
            Auto.click_element("event/select_first_option_assets.png")
            event_chance = event_chance - 1
        elseif event_chance < 5 and event_chance > 0 then
            local coordinates = Auto.find_element("event/select_first_option_assets.png", {
                find_type = "image_with_multiple_targets",
                threshold = 0.75,
            })
            if coordinates and #coordinates > 0 then
                for _, coordinate in ipairs(coordinates) do
                    Auto.mouse_click({ coordinate[1], coordinate[2] })
                end
                call_retry()
            end
            event_chance = event_chance - 1
        end
        if event_chance < 0 then
            local finishes_bbox = Auto.get_bbox("event/continue_assets.png")
            local ev_fin_tpl = nil
            for _, tpl in ipairs({
                "event/continue_assets.png",
                "event/proceed_assets.png",
                "event/commence_assets.png",
                "event/commence_battle_assets.png",
            }) do
                if Auto.find_element(tpl, { my_crop = finishes_bbox, threshold = 0.78 }) then
                    ev_fin_tpl = tpl
                    break
                end
            end
            local ev_fin_hit = ev_fin_tpl ~= nil
            if ev_fin_hit then
                log.info("[ocr_tpl] hit=" .. tostring(ev_fin_tpl) .. " slot=road_event_finish")
            else
                ev_fin_hit = Auto.find_text_element({
                    "continue",
                    "proceed",
                    "commence",
                    "choices",
                    "confirm",
                    "行判",
                    "始战",
                    "继续",
                }, finishes_bbox) and true or false
                log.info("[ocr_tpl] fallback=road_event_finish hit=" .. tostring(ev_fin_hit))
                -- @debug-begin
                if ev_fin_hit and type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("ocr", "ocr_fb_road_ev_fin", finishes_bbox, { slot = "road_event_finish", ocr_hit = ev_fin_hit }, self.floor)
                end
                -- @debug-end
            end
            if ev_fin_hit then
                Auto.mouse_click({
                    math.floor((finishes_bbox[1] + finishes_bbox[3]) / 2),
                    math.floor((finishes_bbox[2] + finishes_bbox[4]) / 2),
                })
                exit_reason = "continue_fallback"
                return "break"
            else
                local coordinates = Auto.find_element("event/select_first_option_assets.png", {
                    find_type = "image_with_multiple_targets",
                    threshold = 0.75,
                })
                if coordinates and #coordinates > 0 then
                    for _, coordinate in ipairs(coordinates) do
                        Auto.mouse_click({ coordinate[1], coordinate[2] })
                    end
                    call_retry()
                end
            end
        end

        -- 15F 省星光伪单通高危事件保护：命中卡米拉/圣诞/玫瑰/白棉花时优先安全退出选项。
        if solo_15f_guard and not risky_checked and Auto.find_element("event/choices_assets.png") then
            risky_checked = true
            local h = tonumber(cfg.set_win_size) or 1080
            local w = math.floor(h * 16 / 9)
            local ev_crop = { math.floor(w * 0.06), math.floor(h * 0.14), math.ceil(w * 0.56), math.ceil(h * 0.85) }
            local ok_ev, ev_res = pcall(Auto.get_text_from_screenshot, ev_crop, { only_text = true })
            local ev_text = ""
            if ok_ev then
                if type(ev_res) == "table" then
                    ev_text = table.concat(ev_res.txts or ev_res, " ")
                elseif type(ev_res) == "string" then
                    ev_text = ev_res
                end
            elseif util.is_cancel(ev_res) then
                error(ev_res, 0)
            end
            local risky_kw = detect_risky_event_keyword(ev_text)
            if risky_kw then
                log.warning(string.format("[event:guard] F%s 命中高危事件关键词='%s'，尝试选择安全退出选项", tostring(self.floor or 0), risky_kw))
                local opt_crop = { math.floor(w * 0.45), math.floor(h * 0.18), math.ceil(w * 0.96), math.ceil(h * 0.88) }
                local ok_s, safe_pos = pcall(Auto.find_text_element, SAFE_EVENT_EXIT_TERMS, opt_crop)
                if not ok_s then
                    if util.is_cancel(safe_pos) then error(safe_pos, 0) end
                    safe_pos = nil
                end
                if safe_pos and type(safe_pos) == "table" and safe_pos[1] and safe_pos[2] then
                    picked_branch = "risky_safe_exit"
                    Auto.mouse_click({ safe_pos[1], safe_pos[2] })
                    event_chance = event_chance - 1
                    return "continue"
                end
                local opts = Auto.find_element("event/select_first_option_assets.png", {
                    find_type = "image_with_multiple_targets",
                    threshold = 0.75,
                })
                if opts and #opts >= 2 then
                    util.sort_inplace(opts, function(c) return c[2] end)
                    picked_branch = "risky_last_opt"
                    Auto.mouse_click({ opts[#opts][1], opts[#opts][2] })
                    event_chance = event_chance - 1
                    return "continue"
                end
            end
        end

        -- 针对不同事件进行处理，优先选???与直接获取的，再选需要判定的，再选后续事件的，最后第一个事项
        local unknown_pos = Auto.find_element("event/unknown_event.png")
        if unknown_pos then
            if self.defense_for_solo then
                -- 小指良单通模式：不选“？？？”选项，规避诅咒饰品
                picked_branch = "avoid_unknown"
                get_event_handling():click_option_avoiding_unknown()
            else
                picked_branch = "unknown"
                Auto.mouse_click({ unknown_pos[1], unknown_pos[2] })
            end
            event_chance = event_chance - 1
            return "continue"
        end
        local positions_list = Auto.find_element("event/select_to_gain_ego.png", {
            find_type = "image_with_multiple_targets",
            threshold = 0.75,
        })
        if positions_list and #positions_list > 0 then
            positions_list = util.sorted(positions_list, function(x)
                return { x[2], x[1] }
            end)
            picked_branch = "gain_ego"
            Auto.mouse_click({ positions_list[1][1], positions_list[1][2] })
            event_chance = event_chance - 1
            return "continue"
        end
        if Auto.click_element("event/advantage_check.png") then
            picked_branch = "advantage"
            event_chance = event_chance - 1
            return "continue"
        end
        if Auto.click_element("event/gain_a_ego_depending_on_result.png") then
            picked_branch = "gain_by_result"
            event_chance = event_chance - 1
            return "continue"
        end

        -- 如果需要罪人判定
        if Auto.find_element("event/choices_assets.png")
            and Auto.find_element("event/select_first_option_assets.png") then
            if picked_branch == "none" then picked_branch = "first_opt" end
            Auto.click_element("event/select_first_option_assets.png")
            event_chance = event_chance - 1
        end
        if Auto.find_element("event/perform_the_check_feature_assets.png", { threshold = 0.75 })
            and (get_event_handling():decision_event_handling()) then
            check_count = check_count + 1
            -- 输入后立即刷新画面，避免继续在已失效的判定帧上匹配其它按钮。
            return "continue"
        end
        if Auto.click_element("event/continue_assets.png") then
            return "continue"
        end
        if Auto.click_element("event/proceed_assets.png") then
            return "continue"
        end
        if Auto.click_element("event/commence_assets.png") then
            return "continue"
        end
        if Auto.click_element("event/commence_battle_assets.png") then
            return "continue"
        end

        if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
            return "continue"
        end

        if Auto.click_element("event/skip_assets.png", { times = 6 }) then
            return "continue"
        end

        loop_count = loop_count - 1
        if loop_count % 3 == 0 then
            log.debug("事件处理识别次数剩余" .. tostring(loop_count) .. "次")
        end
        if loop_count < 20 then
            Auto.set_model("normal")
            Auto.mouse_to_blank({ move_back = false })
            log.debug("识别模式切换到正常模式")
        end
        if loop_count < 10 then
            Auto.set_model("aggressive")
            log.debug("识别模式切换到激进模式")
        end
        if loop_count < 0 then
            exit_reason = "timeout"
            log.error("无法解决事件,尝试回到初始界面")
            call_back_init_menu()
            return "break"
        end
        return nil
    end

    while true do
        local action = step()
        if action == "false" then
            return false
        end
        if action == "break" then
            break
        end
    end

    -- 统计事件处理时间
    local event_end_time = Auto.wall_s()
    local event_elapsed_time = event_end_time - event_start_time
    self.event_total_time = self.event_total_time + event_elapsed_time
    self.event_times = self.event_times + 1
    if type(self.floor) == "number" and self.floor >= 1 and self.floor <= 15 then
        if type(self._floor_phase_s) ~= "table" then self._floor_phase_s = {} end
        if type(self._floor_phase_n) ~= "table" then self._floor_phase_n = {} end
        self._floor_phase_s.event = (tonumber(self._floor_phase_s.event) or 0) + event_elapsed_time
        self._floor_phase_n.event = (tonumber(self._floor_phase_n.event) or 0) + 1
    end
    log.info(string.format(
        "[event F%s] exit=%s branch=%s checks=%d dt=%.2fs",
        tostring(self.floor or 0), exit_reason, picked_branch, check_count, event_elapsed_time
    ))
    log.info("结束执行 镜牢事件")
    log.debug("结束执行 镜牢事件 耗时:" .. util.format_hms(event_elapsed_time))
    if self._push_live_stat then self:_push_live_stat("event", true) end
end
M.event_handling = event_handling

return M
