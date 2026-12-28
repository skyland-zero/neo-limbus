-- mirror/run.lua: main mirror dungeon loop.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local get_floor_mod = require("shared.mirror.get_floor")
local reward_card_mod = require("shared.mirror.reward_card")
local core = require("shared.mirror.core")
local reward_part = require("shared.mirror.claim")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local battle_mod = require("shared.battle.battle")
local make_enkephalin_mod = require("shared.daily.make_enkephalin_module")
local select_theme_pack_mod = require("shared.mirror.select_theme_pack")
local team_formation_mod = require("shared.team.team_formation")

local M = {}

local function call_retry()
    return retry_mod.retry()
end

local function call_back_init_menu()
    return back_init_menu_mod.back_init_menu()
end

local function get_battle()
    return battle_mod.battle
end

local function run(self)
    -- 本次运行的开始时间
    local run_start_time = Auto.wall_s()

    local function add_phase(key, dt, inc)
        if type(self._add_phase_time) == "function" then
            self:_add_phase_time(key, dt, inc)
        end
    end

    if Auto.find_element("home/drive_assets.png")
        or Auto.find_element("home/window_assets.png") then
        back_init_menu_mod.dismiss_event_popup()
        Auto.click_element("home/drive_assets.png")
        Auto.sleep(0.5)
        local mk_t0 = Auto.wall_s()
        make_enkephalin_mod.make_enkephalin_module()
        local req_mod = make_enkephalin_mod.required_mirror_modules(
            self.hard_mode,
            cfg.no_weekly_bonuses,
            cfg.hard_mirror_single_bonuses,
            cfg.save_rewards
        )
        if req_mod > 0 and type(make_enkephalin_mod.get_current_modules) == "function" then
            local m1 = make_enkephalin_mod.get_current_modules()
            if m1 ~= nil then
                log.info(string.format("[enkephalin] 当前脑啡肽模块(饼)=%d 需要>=%d", m1, req_mod))
                if m1 < req_mod then
                    Auto.sleep(0.3)
                    local m2 = make_enkephalin_mod.get_current_modules()
                    local stamina = make_enkephalin_mod.get_current_enkephalin()
                    if m2 ~= nil and m2 < req_mod and (stamina == nil or stamina < 20) then
                        local msg = string.format(
                            "脑啡肽模块(饼)不足：当前=%d 需要>=%d（体力=%s），已停止刷镜牢",
                            m2, req_mod, tostring(stamina)
                        )
                        log.error("[enkephalin] " .. msg)
                        error(core.cannotOperateGameError(msg), 0)
                    end
                end
            end
        end
        add_phase("prep", Auto.wall_s() - mk_t0, 0)
    end

    local battle = get_battle()
    local main_loop_count = self.LOOP_COUNT
    local back_menu_count = 0
    local theme_pack_active = false -- 同一卡包页选包重试时，不重复识别和重新计时。
    local preparing = false -- 新镜牢的准备过程不计入某一层的耗时。

    self.observe_bbox = Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/observe_bbox.png")

    local function step()
        if main_loop_count >= 50 then
            Auto.set_model("clam") -- 防止函数内修改后未还原
        end
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        call_retry()

        if cfg.floor_3_exit and self.floor >= 4 then
            if Auto.click_element("mirror/road_in_mir/towindow&forfeit_confirm_assets.png") then
                return "break"
            end
            if Auto.click_element("mirror/road_in_mir/forfeit_assets.png") then
                return "continue"
            end
            if Auto.click_element("mirror/road_in_mir/setting_assets.png") then
                return "continue"
            end
        end

        -- 镜牢结束领取奖励
        if Auto.find_element("mirror/claim_reward/battle_statistics_assets.png") then
            if Auto.click_element("mirror/claim_reward/claim_rewards_assets.png") == false then
                local claim_rewards_bbox = Auto.get_bbox("mirror/claim_reward/claim_rewards_assets.png")
                Auto.mouse_click({
                    (claim_rewards_bbox[1] + claim_rewards_bbox[3]) / 2,
                    (claim_rewards_bbox[2] + claim_rewards_bbox[4]) / 2,
                })
            end
            return "break"
        end
        if Auto.find_element("mirror/claim_reward/claim_rewards_assets.png")
            and Auto.find_element("mirror/claim_reward/complete_mirror_100%_assets.png") then
            return "break"
        end
        if Auto.find_element("mirror/claim_reward/use_enkephalin_assets.png", {
            threshold = 0.9,
            model = "clam",
        }) then
            return "break"
        end

        -- 重开的奖励领取处理
        if preparing then
            if Auto.find_element("mirror/claim_reward/clear_assets.png") then
                return "break"
            end
            if Auto.click_element("mirror/road_in_mir/mirror_failed_confirm_assets.png") then
                return "continue"
            end
            if Auto.click_element("mirror/claim_reward/claim_rewards_assets.png") then
                Auto.sleep(1)
                return "continue"
            end
        end

        -- 离开镜牢的设置页面
        local to_window_position = Auto.find_element("mirror/road_in_mir/to_window_assets.png", { threshold = 0.75 })
        if to_window_position then
            Auto.mouse_click({
                to_window_position[1] - 200 * cfg.set_win_size / 1440,
                to_window_position[2],
            })
            return "continue"
        end

        -- 选择楼层主题包的情况
        if Auto.find_element("mirror/theme_pack/feature_theme_pack_assets.png") then
            local pack_t0 = Auto.wall_s()
            self:ensure_spiderweb_confirmed("theme_pack")
            local new_floor = (not theme_pack_active) or preparing
            local previous_floor = nil
            if new_floor then
                Auto.sleep(1.0) -- 等待主题包页面加载完成再做标题OCR（未命中时 get_floor 会重试一次）
                previous_floor = self.floor
                -- @debug-begin
                local _dbg_gf_t0 = Auto.wall_s()
                -- @debug-end
                self.floor = get_floor_mod.get_floor(self.floor, "mirror/theme_pack/theme_pack_setting_assets.png")
                -- @debug-begin
                log.debug(string.format("[run:dbg] get_floor prev=%s cur=%s dt=%.2fs", tostring(previous_floor), tostring(self.floor), Auto.wall_s() - _dbg_gf_t0))
                -- @debug-end
                self.floor_detect_failed = (self.floor == 0)
                self.mirror_map:refresh_floor(self.floor, true)
                if self.floor > 0 then
                    self:_enter_hard_mode_if_needed()
                    select_theme_pack_mod.switch_theme_pack_difficulty(self.hard_mode)
                end
            end
            local chosen_pack = select_theme_pack_mod.select_theme_pack(
                self.hard_mode,
                self.floor,
                self.team_order,
                self.use_custom_theme_pack_weight,
                self.route_id
            )
            if self.re_formation_each_floor then
                self.first_battle = true
            end
            if new_floor then
                -- 先输出刚结束的一层耗时，再开始新一层计时。
                self.defeat_stat_recorded = false
                local now = Auto.wall_s()
                self:_log_floor_time(now, previous_floor)
                self.current_floor_start_time = now
                self.current_floor_time_complete = true
                self.current_floor_pack = chosen_pack or ""
                self.current_floor_shop_s = 0
                self._floor_phase_s = {}
                self._floor_phase_n = {}
                self.theme_pack_timing_start_count = self.theme_pack_timing_start_count + 1
                theme_pack_active = true
                preparing = false
                main_loop_count = main_loop_count + 50
                if self._push_live_stat then self:_push_live_stat("road", true) end
            elseif chosen_pack and chosen_pack ~= "" then
                self.current_floor_pack = chosen_pack
            end
            add_phase("pack", Auto.wall_s() - pack_t0, 1)
            return "continue"
        end

        -- 中途启动时从脚本启动时刻计时；准备页面会清除此记录，等卡包页开始完整计时。
        if self.current_floor_start_time == nil and not preparing then
            self.current_floor_start_time = run_start_time
        end

        -- 遇到选择增益事件（少见）
        if Auto.click_element("mirror/road_in_mir/event_effect_button.png", { threshold = 0.75 }) then
            Auto.click_element("mirror/road_in_mir/select_event_effect_confirm.png")
            return "continue"
        end

        -- 在镜牢中寻路
        if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
            theme_pack_active = false
            Auto.mouse_to_blank()
            while Auto.take_screenshot() == nil do end
            if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
                return "continue"
            end
            if Auto.find_element("teams/identify_assets.png") then
                return "continue"
            end
            if Auto.find_element("mirror/shop/shop_coins_assets.png", { model = "normal" }) then
                return "continue"
            end
            if Auto.find_element("mirror/claim_reward/claim_rewards_assets.png")
                and Auto.find_element("mirror/claim_reward/complete_mirror_100%_assets.png") then
                return "break"
            end
            call_retry()
            -- 楼层未知且本层尚未识别失败才尝试；失败后不再重试，等进入新的层（卡包页）再识别。
            if self.floor == 0 and not self.floor_detect_failed then
                self.floor = get_floor_mod.get_floor(self.floor)
                self.floor_detect_failed = (self.floor == 0)
                self.mirror_map:refresh_floor(self.floor, false)
            end

            if cfg.floor_3_exit and self.floor >= 4 then
                return "continue"
            end

            while Auto.take_screenshot() == nil do end
            if Auto.find_element("mirror/road_in_mir/legend_assets.png") then
                local _, elapsed = self:_time_call(function()
                    return self:search_road()
                end)
                self.find_road_total_time = self.find_road_total_time + elapsed
                if type(self.floor) == "number" and self.floor >= 1 and self.floor <= 5 then
                    if type(self._floor_phase_s) ~= "table" then self._floor_phase_s = {} end
                    self._floor_phase_s.road = (tonumber(self._floor_phase_s.road) or 0) + elapsed
                end
                if self._push_live_stat then self:_push_live_stat("road", false) end
            end
            return "continue"
        end

        -- 进入节点
        if Auto.click_element("mirror/road_in_mir/enter_assets.png") then
            return "continue"
        end

        -- 选择镜牢队伍
        if Auto.find_element("mirror/road_to_mir/select_team_stars_assets.png") then
            preparing = true
            self.entered_prepare = true
            self.current_floor_start_time = nil
            local p_t0 = Auto.wall_s()
            self:select_mirror_team()
            add_phase("prep", Auto.wall_s() - p_t0, 0)
            return "continue"
        end

        if battle:reached_defeat_limit(self.defense_for_solo_state, self.defeat_limit) then
            battle.fail_times = 0
            self:re_start()
            preparing = true
            return "continue"
        end

        -- 战斗配队的情况
        if Auto.find_element("teams/identify_assets.png") then
            -- 如果第一次启动脚本，还没进行编队，就先编队
            if self.first_battle then
                if self.defense_for_solo then
                    -- 中途接续可能错过战败弹窗。若原出战成员均已阵亡，反复编队
                    -- 会被下面的 continue 绕过通用防卡死计数，因此单独限制重试。
                    if self.solo_formation_attempts >= 3 then
                        log.warning("小指良单通连续编队失败，放弃本次镜牢并重开")
                        self:re_start()
                        preparing = true
                        return "continue"
                    end
                    self.solo_formation_attempts = self.solo_formation_attempts + 1
                end
                local f_t0 = Auto.wall_s()
                team_formation_mod.team_formation(self.sinner_team)
                add_phase("form", Auto.wall_s() - f_t0, 1)
                self.first_battle = false
                return "continue"
            end
            -- 战斗配队失败的情况
            if Auto.click_element("teams/none_sinner_assets.png", { model = "clam" }) then
                self.first_battle = true
                return "continue"
            end
            -- 如果未开启战斗直至全灭，则检测罪人幸存人数是否少于10人
            if (not cfg.fight_to_last_man)
                and (not self.defense_for_solo)
                and not (
                    Auto.find_element("teams/12_sinner_live_assets.png", { threshold = 0.75 })
                    or Auto.find_element("teams/11_sinner_live_assets.png")
                    or Auto.find_element("teams/10_sinner_live_assets.png")
                ) then
                local continue_mirror = team_formation_mod.check_team()
                -- 如果还有至少5人能战斗就继续，不然就退出重开
                if continue_mirror == false and self.first_battle == false then
                    self:re_start()
                    preparing = true
                end
            end
            if self.defense_for_solo_state and type(self.defense_for_solo_state.observe_team_page) == "function" then
                self.defense_for_solo_state:observe_team_page(self.floor)
            end
            self:ensure_spiderweb_confirmed("team_page")
            if Auto.click_element("battle/chaim_to_battle_assets.png")
                or Auto.click_element("battle/normal_to_battle_assets.png") then
                local w_t0 = Auto.wall_s()
                local b_t0 = tonumber(self.battle_total_time) or 0
                battle:wait_battle_start(function()
                    self:_fight()
                end)
                local fight_dt = (tonumber(self.battle_total_time) or 0) - b_t0
                add_phase("load", math.max(0, (Auto.wall_s() - w_t0) - fight_dt), 1)
                call_retry()
                return "continue"
            end
        end

        -- 没有配队的情况
        if Auto.find_element("battle/select_none_assets.png") then
            Auto.mouse_click_blank()
            self.first_battle = true
            return "continue"
        end

        -- 在战斗中
        if Auto.find_element("battle/more_information_assets.png")
            or Auto.find_element("battle/in_mirror_assets.png") then
            self:_fight()
            return "continue"
        elseif battle.identify_keyword_turn and (self.LOOP_COUNT - main_loop_count < 5) then
            if Auto.find_element("battle/turn_assets.png")
                or Auto.find_element("battle/in_mirror_assets.png") then
                self:_fight()
                return "continue"
            end
        else
            local turn_bbox = Auto.get_bbox("battle/turn_assets.png")
            local turn_ocr_result = Auto.find_text_element("turn", turn_bbox)
            if turn_ocr_result ~= false and turn_ocr_result ~= nil then
                self:_fight()
                return "continue"
            end
        end
        if Auto.find_element("battle/win_rate_card.png")
            and Auto.find_element("battle/gear_right.png") then
            self:_fight()
            return "continue"
        end

        -- 镜牢星光
        if Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png", { model = "normal" }) then
            preparing = true
            self.entered_prepare = true
            self.current_floor_start_time = nil
            local p_t0 = Auto.wall_s()
            self:enter_mir_with_star()
            add_phase("prep", Auto.wall_s() - p_t0, 0)
            return "continue"
        end

        -- 如果遇到选择ego饰品的情况
        if Auto.find_element("mirror/road_in_mir/acquire_ego_gift_card.png") then
            local g_t0 = Auto.wall_s()
            self:acquire_ego_gift()
            add_phase("gift", Auto.wall_s() - g_t0, 1)
            return "continue"
        end
        if main_loop_count < 50
            and Auto.find_element("mirror/road_in_mir/acquire_ego_gift_box_assets.png", { model = "clam" })
            and Auto.find_element("mirror/road_in_mir/acquire_ego_gift_refuse_assets.png", { model = "clam" }) then
            local g_t0 = Auto.wall_s()
            self:acquire_ego_gift(2)
            add_phase("gift", Auto.wall_s() - g_t0, 1)
            return "continue"
        end
        if main_loop_count < 30 then
            local refuse_res = Auto.find_language_text("拒绝饰品", "refuse")
            if refuse_res ~= false and refuse_res ~= nil then
                local g_t0 = Auto.wall_s()
                self:acquire_ego_gift(2)
                add_phase("gift", Auto.wall_s() - g_t0, 1)
                return "continue"
            end
        end

        -- 如果遇到获取ego饰品的情况
        if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
            return "continue"
        end

        -- 遇到事件
        if Auto.click_element("event/skip_assets.png", { times = 6 }) then
            self:event_handling()
            return "continue"
        end

        -- 商店事件
        if Auto.find_element("mirror/shop/shop_coins_assets.png") then
            local _, elapsed = self:_time_call(function()
                return self:in_shop()
            end)
            self.shop_total_time = self.shop_total_time + elapsed
            self.shop_count = (tonumber(self.shop_count) or 0) + 1
            self.current_floor_shop_s = (tonumber(self.current_floor_shop_s) or 0) + elapsed
            if self._push_live_stat then self:_push_live_stat("shop", true) end
            return "continue"
        end

        -- 选择奖励卡
        if Auto.find_element("mirror/road_in_mir/select_encounter_reward_card_assets.png") then
            local c_t0 = Auto.wall_s()
            if self.reward_cards then
                reward_card_mod.get_reward_card(self.reward_cards_select)
            else
                reward_card_mod.get_reward_card()
            end
            add_phase("card", Auto.wall_s() - c_t0, 1)
            return "continue"
        end

        -- 在主界面或弹窗前，若“补充脑啡肽”弹窗挡住了按钮则先取消
        if Auto.click_element("enkephalin/enkephalin_cancel_assets.png") then
            log.info("检测到补充脑啡肽弹窗，已点击取消")
            Auto.sleep(0.4)
            return "continue"
        end

        -- 在主界面时，开始进入镜牢（先拦截半透明活动签到弹窗，避免透视命中 Drive/Window）
        if Auto.find_element("home/drive_assets.png")
            or Auto.find_element("home/window_assets.png") then
            if back_init_menu_mod.dismiss_event_popup() then
                return "continue"
            end
            Auto.click_element("home/drive_assets.png")
            log.info("主界面命中 Drive/Window，开始 road_to_mir")
            Auto.sleep(0.5)
            local r_t0 = Auto.wall_s()
            local r_ok = self:road_to_mir()
            add_phase("r2m", Auto.wall_s() - r_t0, 1)
            if r_ok and self.bequest_from_the_previous_game then
                return "break"
            end
            return "continue"
        end
        -- 在镜牢界面，进入镜牢
        if Auto.click_element("mirror/road_to_mir/enter_assets.png") then
            local r_t0 = Auto.wall_s()
            local r_ok = self:road_to_mir()
            add_phase("r2m", Auto.wall_s() - r_t0, 1)
            if r_ok and self.bequest_from_the_previous_game then
                return "break"
            end
            return "continue"
        end

        -- 初始饰品选择
        if Auto.find_element("mirror/road_to_mir/activate_gift_search_on_assets.png")
            or Auto.find_element("mirror/road_to_mir/activate_gift_search_off_assets.png") then
            preparing = true
            self.entered_prepare = true
            self.current_floor_start_time = nil
            local p_t0 = Auto.wall_s()
            self:select_init_ego_gift()
            add_phase("prep", Auto.wall_s() - p_t0, 0)
            return "continue"
        end

        if self.observe_ego_gift and (not self.observe_done) and (not self.spiderweb_confirmed)
            and (Auto.find_element("mirror/road_to_mir/observe_ego_gift/bleed.png", { my_crop = self.observe_bbox })
            or Auto.find_element("mirror/road_to_mir/observe_ego_gift/burn.png", { my_crop = self.observe_bbox })) then
            preparing = true
            self.entered_prepare = true
            self.current_floor_start_time = nil
            local p_t0 = Auto.wall_s()
            self:select_observe_ego_gift()
            add_phase("prep", Auto.wall_s() - p_t0, 0)
            return "continue"
        end

        -- 取消十层
        if Auto.find_element("mirror/infinity_mirror_assets.png") then
            Auto.click_element("mirror/infinity_mirror_close_assets.png")
            return "continue"
        end

        if Auto.find_element("home/first_prompt_assets.png", { model = "clam", threshold = 0.9 }) then
            local back_button = Auto.find_element("home/back_assets.png", { model = "normal" })
            if back_button then
                Auto.mouse_click({ back_button[1], back_button[2] })
            else
                back_button = Auto.find_element("home/back2_assets.png", { model = "normal" })
                if back_button then
                    Auto.mouse_click({ back_button[1], back_button[2] })
                end
            end
            return "continue"
        end

        -- 防卡死
        if main_loop_count % 10 == 0 and back_init_menu_mod.dismiss_event_popup() then
            return "continue"
        end
        Auto.mouse_click_blank()
        call_retry()
        main_loop_count = main_loop_count - 1
        self.main_loop_miss_count = (tonumber(self.main_loop_miss_count) or 0) + 1
        -- @debug-begin
        if self.main_loop_miss_count % 5 == 0 then
            log.debug(string.format(
                "[run:dbg] main_loop_miss total=%d remain=%d floor=%s model=%s",
                self.main_loop_miss_count, main_loop_count, tostring(self.floor), tostring(Auto.get_model())
            ))
        end
        -- @debug-end
        if main_loop_count % 10 == 0 then
            log.info("镜牢道中识别次数剩余" .. tostring(main_loop_count) .. "次")
        end
        if main_loop_count < 75 then
            Auto.set_model("normal")
            Auto.mouse_to_blank({ move_back = false })
            log.debug("识别模式切换到正常模式")
        end
        if main_loop_count < 15 then
            Auto.set_model("aggressive")
            log.debug("识别模式切换到激进模式，警告，道中识别可能会出错")
        end
        if main_loop_count < 0 then
            if back_menu_count > 5 then
                error(core.backMainWinError("镜牢道中出错,请手动操作重试"), 0)
            end
            log.error("镜牢道中识别失败次数达到最大值,正在返回主界面")
            call_back_init_menu()
            back_menu_count = back_menu_count + 1
            main_loop_count = 250
        end
        return nil
    end

    while true do
        local action = step()
        if action == "break" then
            break
        end
    end

    return reward_part._run_reward_phase(self, run_start_time)
end
M.run = run

return M
