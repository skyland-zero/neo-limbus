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
    local ok, err = pcall(function()
        local next_node = has_peek and self.mirror_map:peek_next_step() or self.mirror_map:get_next_step()
        if next_node then
            if next_node == true then
                routed = true
                routed_src = "direct"
                return
            end
            local entered, enter_src = self.mirror_map:enter_next_node(next_node)
            if entered then
                routed = true
                routed_dir = next_node
                routed_src = enter_src or "node"
                if has_peek and routed_src ~= "mybus" then
                    self.mirror_map:consume_next_step()
                end
                return
            end
            if not Auto.find_element("mirror/road_in_mir/legend_assets.png", { take_screenshot = true }) then
                log.info("进入下一节点(" .. tostring(next_node) .. ")期间已离开地图，保留队列并跳过回退")
                routed = true
                routed_dir = next_node
                routed_src = "left_map"
                return
            end
            log.info("路线已规划(方向=" .. tostring(next_node) .. ")但进入节点失败，保留队列并回退最近节点法")
            return
        end
        log.info("未能构建路线图，尝试使用最近节点法重新寻路")
    end)
    if not ok then
        if util.is_cancel(err) then
            Auto.mouse_to_blank()
            error(err, 0)
        end
        log.warning("使用onnx模型寻路出错，回退最近节点法:" .. error_text(err))
        Auto.mouse_to_blank()
    elseif routed then
        Auto.mouse_to_blank()
        if routed_src ~= "left_map" then
            local wait_t0 = Auto.wall_s()
            local left_map = false
            for _ = 1, 16 do
                if not Auto.find_element("mirror/road_in_mir/legend_assets.png", { take_screenshot = true }) then
                    left_map = true
                    break
                end
                Auto.sleep(0.25)
            end
            if has_peek and routed_src == "mybus" and left_map then
                self.mirror_map:consume_next_step()
            end
            log.debug(string.format(
                "等待离开路线图结束: dir=%s src=%s waited=%.2fs left_map=%s",
                tostring(routed_dir), tostring(routed_src), Auto.wall_s() - wait_t0, tostring(left_map)
            ))
        end
        return true
    else
        Auto.mouse_to_blank()
    end

    local early = nil
    local ok2, err2 = pcall(function()
        for _ = 1, 3 do
            while Auto.take_screenshot() == nil do end
            if search_road_mod.search_road_default_distance() then
                Auto.sleep(1)
                early = "true"
                return
            end
            if Auto.click_element("mirror/road_in_mir/enter_assets.png") then
                early = "true"
                return
            end
            if call_retry() == false then
                early = "false"
                return
            end
        end
        for _ = 1, 3 do
            if not cfg.background_click then
                while Auto.take_screenshot() == nil do end
                if search_road_mod.search_road_farthest_distance() then
                    Auto.sleep(1)
                    early = "true"
                    return
                end
                if call_retry() == false then
                    early = "false"
                    return
                end
            end
        end
    end)
    if ok2 then
        if early == "true" then
            return true
        end
        if early == "false" then
            return false
        end
    else
        if util.is_cancel(err2) then
            error(err2, 0)
        end
        if is_input_attribute_error(err2) then
            log.error("寻路出错:" .. error_text(err2) .. ", 尝试重进镜牢")
        else
            log.error("寻路出错:" .. error_text(err2))
            return false
        end
    end

    if Auto.click_element("mirror/road_in_mir/enter_assets.png", { take_screenshot = true }) then
        return true
    end
    local start_time = Auto.wall_s()
    log.info("寻路出错, 尝试重进镜牢")
    while true do
        if Auto.take_screenshot() ~= nil then
            local restore_time = Auto.get_restore_time()
            if restore_time ~= nil and restore_time > start_time then
                start_time = restore_time
            end
            if retry_mod.check_times(start_time) then
                call_back_init_menu()
                return false
            end
            Auto.mouse_to_blank()
            if Auto.click_element("mirror/road_in_mir/enter_assets.png") then
                return true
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
                    return false
                end
            end
        end
    end
end

local function search_road(self)
    log.info("开始执行 镜牢寻路")
    local start_time = Auto.wall_s()
    local result = _search_road_impl(self)
    local msg = "结束执行 镜牢寻路"
    log.info(msg)
    log.debug(msg .. " 耗时:" .. util.format_hms(Auto.wall_s() - start_time))
    return result
end
M.search_road = search_road

local function re_start(self)
    while true do
        if Auto.take_screenshot() ~= nil then
            if Auto.click_element("mirror/road_in_mir/towindow&forfeit_confirm_assets.png") then
                break
            end
            if Auto.click_element("mirror/road_in_mir/forfeit_assets.png") then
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

local function event_handling(self)
    log.info("开始执行 镜牢事件")
    -- 遇到有SKIP的情况
    local event_start_time = Auto.wall_s()
    local loop_count = 30
    Auto.set_model("clam")
    local event_chance = 15

    local function step()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        if call_retry() == false then
            return "false"
        end

        -- 如果在战斗中、进入配队界面或回到镜牢路线图中，则跳出循环
        if Auto.find_element("battle/turn_assets.png") then
            return "break"
        end
        if Auto.find_element("teams/identify_assets.png") then
            return "break"
        end
        if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
            return "break"
        end

        if event_chance == 0 then
            local key_word_position = Auto.find_language_text("判定", "check")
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
            if Auto.find_text_element({
                "continue",
                "proceed",
                "commence",
                "choices",
                "confirm",
                "行判",
                "始战",
                "继续",
            }, finishes_bbox) then
                Auto.mouse_click({
                    math.floor((finishes_bbox[1] + finishes_bbox[3]) / 2),
                    math.floor((finishes_bbox[2] + finishes_bbox[4]) / 2),
                })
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

        -- 针对不同事件进行处理，优先选???与直接获取的，再选需要判定的，再选后续事件的，最后第一个事项
        local unknown_pos = Auto.find_element("event/unknown_event.png")
        if unknown_pos then
            if self.defense_for_solo then
                -- 小指良单通模式：不选“？？？”选项，规避诅咒饰品
                get_event_handling():click_option_avoiding_unknown()
            else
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
            Auto.mouse_click({ positions_list[1][1], positions_list[1][2] })
            event_chance = event_chance - 1
            return "continue"
        end
        if Auto.click_element("event/advantage_check.png") then
            event_chance = event_chance - 1
            return "continue"
        end
        if Auto.click_element("event/gain_a_ego_depending_on_result.png") then
            event_chance = event_chance - 1
            return "continue"
        end

        -- 如果需要罪人判定
        if Auto.find_element("event/choices_assets.png")
            and Auto.find_element("event/select_first_option_assets.png") then
            Auto.click_element("event/select_first_option_assets.png")
            event_chance = event_chance - 1
        end
        if Auto.find_element("event/perform_the_check_feature_assets.png", { threshold = 0.75 })
            and (get_event_handling():decision_event_handling()) then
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
    log.info("结束执行 镜牢事件")
    log.debug("结束执行 镜牢事件 耗时:" .. util.format_hms(event_elapsed_time))
    if self._push_live_stat then self:_push_live_stat("event", true) end
end
M.event_handling = event_handling

return M
