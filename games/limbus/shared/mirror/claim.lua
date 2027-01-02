-- mirror/claim.lua: post-run mirror reward claiming and timing summary.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local core = require("shared.mirror.core")
local retry_mod = require("shared.system.retry")

local M = {}

local function call_retry()
    return retry_mod.retry()
end

local function crop_current_frame(bbox)
    local img = Auto.screen_img()
    local ok, cropped = pcall(function()
        return img:crop(bbox)
    end)
    if ok and type(cropped) == "table" then
        return cropped
    end
    if type(Auto.img_crop) == "function" then
        return Auto.img_crop(img, bbox)
    end
    if type(Auto.crop_screen) == "function" then
        return Auto.crop_screen(bbox)
    end
    error("cannot crop screenshot", 0)
end

-- Upstream-style formatting for the team history debug log.
local function format_value(v)
    if type(v) == "table" then
        local parts = {}
        for i = 1, #v do
            parts[i] = format_value(v[i])
        end
        return "[" .. table.concat(parts, ", ") .. "]"
    end
    if type(v) == "string" then
        return "'" .. v .. "'"
    end
    if type(v) == "boolean" then
        return tostring(v)
    end
    if type(v) == "number" then
        if v == math.floor(v) and math.abs(v) < 1e15 then
            return string.format("%.0f", v)
        end
        return tostring(v)
    end
    if v == nil then
        return "nil"
    end
    return tostring(v)
end

local function format_float(x)
    x = tonumber(x) or 0
    if x == math.floor(x) and math.abs(x) < 1e15 then
        return string.format("%.1f", x)
    end
    return tostring(x)
end

local function format_float_list(list)
    local parts = {}
    for i = 1, #(list or {}) do
        parts[i] = format_float(list[i])
    end
    return "[" .. table.concat(parts, ", ") .. "]"
end

local function format_history(history, order)
    local parts = {}
    for _, k in ipairs(order) do
        local v = history[k]
        if v ~= nil then
            local vs
            if k == "total_mirror_time_hard" or k == "total_mirror_time_normal" then
                vs = format_float_list(v)
            else
                vs = format_value(v)
            end
            parts[#parts + 1] = "'" .. k .. "': " .. vs
        end
    end
    return "{" .. table.concat(parts, ", ") .. "}"
end

local function is_insufficient_module_text(text)
    if type(text) ~= "string" or text == "" then return false end
    local lower = string.lower(text)
    if string.find(text, "模块不足", 1, true)
        or string.find(text, "模組不足", 1, true)
        or string.find(text, "脑啡肽不足", 1, true)
        or string.find(text, "腦啡肽不足", 1, true)
        or string.find(text, "脑啡肽模块不足", 1, true)
        or string.find(text, "不足以领取", 1, true)
        or string.find(text, "无法领取", 1, true)
        or string.find(text, "数量不足", 1, true)
    then
        return true
    end
    if string.find(lower, "not enough enkephalin", 1, true)
        or string.find(lower, "insufficient enkephalin", 1, true)
        or string.find(lower, "not enough module", 1, true)
        or string.find(lower, "insufficient module", 1, true)
    then
        return true
    end
    return false
end

local function check_insufficient_modules_popup()
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local crop = {
        math.floor(w * 0.25),
        math.floor(h * 0.25),
        math.floor(w * 0.75),
        math.floor(h * 0.75),
    }
    local ok, res = pcall(function()
        return Auto.get_text_from_screenshot(crop, { only_text = true })
    end)
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
        return false
    end
    local raw = ""
    if type(res) == "table" then
        raw = table.concat(res.txts or res, " ")
    elseif type(res) == "string" then
        raw = res
    end
    if is_insufficient_module_text(raw) then
        local msg = "脑啡肽模块(饼)不足，无法领取镜牢奖励；已保留当前进度并停止刷镜牢（不放弃领奖）"
        log.error("[claim] " .. msg .. " raw='" .. string.sub(raw, 1, 80) .. "'")
        error(core.cannotOperateGameError(msg), 0)
    end
    return false
end

local function click_explore_end_reward_popup()
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local title = Auto.find_text_element({
        "探索结束奖励", "探索結束獎勵", "exploration end reward",
    }, {
        math.floor(w * 0.30),
        math.floor(h * 0.10),
        math.floor(w * 0.70),
        math.floor(h * 0.25),
    })
    if not title or title == false or type(title) ~= "table" then
        return false
    end
    local btn = Auto.find_text_element({
        "领取", "領取", "claim",
    }, {
        math.floor(w * 0.60),
        math.floor(h * 0.70),
        math.floor(w * 0.80),
        math.floor(h * 0.82),
    })
    local bx, by
    if btn and btn ~= false and type(btn) == "table" and btn[1] and btn[2] then
        bx, by = btn[1], btn[2]
    else
        bx = math.floor(w * 0.672)
        by = math.floor(h * 0.757)
        log.warning(string.format(
            "[claim] 探索结束奖励弹窗未识别到领取按钮，坐标兜底点击 (%d,%d)", bx, by
        ))
    end
    log.info(string.format("[claim] 检测到探索结束奖励弹窗，点击领取 (%d,%d)", bx, by))
    Auto.mouse_click({ bx, by })
    util.poll_until(Auto, function()
        return Auto.find_element("mirror/claim_reward/claim_rewards_assets.png")
            or Auto.find_element("mirror/claim_reward/rewards_acquired_assets.png")
            or Auto.find_element("home/drive_assets.png")
    end, 0.8, 0.15)
    return true
end
M._click_explore_end_reward_popup = click_explore_end_reward_popup

local function _run_reward_phase(self, run_start_time)
    log.info("开始进行镜牢奖励领取")
    local claim_t0 = Auto.wall_s()

    if self.bequest_from_the_previous_game then
        self:get_reward_in_road()
    end

    local main_loop_count = 20
    Auto.set_model("clam")
    local failed = nil

    local function reward_step()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            Auto.mouse_to_blank()
            return "continue"
        end
        if Auto.find_element("base/waiting_assets.png")
            or Auto.find_element("base/waiting_2_assets.png") then
            return "continue"
        end
        if (not Auto.find_element("mirror/claim_reward/complete_mirror_100%_assets.png"))
            and failed == nil
            and cfg.floor_3_exit == false then
            failed = true
        end
        if Auto.find_element("mirror/claim_reward/complete_mirror_100%_assets.png")
            or Auto.find_element("mirror/claim_reward/clear_assets.png") then
            failed = false
            log.debug("镜牢完成度100%，能够正常领取奖励")
        end
        -- 如果回到主界面，退出循环
        if Auto.find_element("home/drive_assets.png") then
            return "break"
        end
        if Auto.click_element("battle/battle_finish_confirm_assets.png") then
            return "continue"
        end
        if Auto.click_element("mirror/claim_reward/rewards_acquired_assets.png") then
            return "continue"
        end
        if Auto.click_element("mirror/claim_reward/claim_rewards_confirm_assets.png", {
            threshold = 0.75,
            model = "clam",
            take_screenshot = true,
        }) then
            return "continue"
        end
        if click_explore_end_reward_popup() then
            return "continue"
        end
        if failed then
            Auto.mouse_click_blank()
            Auto.sleep(0.25)
            local complete_mirror_bbox = Auto.get_bbox("mirror/claim_reward/complete_mirror_100%_assets.png")
            local c100_hit = Auto.find_element("mirror/claim_reward/complete_mirror_100%_assets.png", { my_crop = complete_mirror_bbox, threshold = 0.85 }) ~= nil
            if c100_hit then
                log.info("[ocr_tpl] hit=complete_mirror_100 slot=claim_100")
            else
                c100_hit = Auto.find_text_element("100", complete_mirror_bbox) and true or false
                log.info("[ocr_tpl] fallback=claim_100 hit=" .. tostring(c100_hit))
                -- @debug-begin
                if c100_hit and type(Auto.debug_capture) == "function" then
                    Auto.debug_capture("ocr", "ocr_fb_claim_100", complete_mirror_bbox, { slot = "claim_100", ocr_hit = c100_hit }, nil)
                end
                -- @debug-end
            end
            if c100_hit then
                failed = false
                return "continue"
            end
            -- 即使未满100%（如途中战败）也尝试领取阶段性通行证经验与星光，绝不点击「放弃领取奖励」。
            if Auto.click_element("mirror/claim_reward/claim_rewards_assets.png") then
                log.info("未满100%结算，尝试领取阶段性奖励（不放弃）")
                util.poll_until(Auto, function()
                    return Auto.find_element("mirror/claim_reward/use_enkephalin_assets.png")
                        or Auto.find_element("mirror/claim_reward/rewards_acquired_assets.png")
                        or Auto.find_element("home/drive_assets.png")
                end, 1.0, 0.15)
                return "continue"
            end
        else
            if self.hard_reward_eligible and cfg.save_rewards then
                Auto.click_element("mirror/claim_reward/claim_rewards_assets.png")
                util.poll_until(Auto, function()
                    return Auto.find_element("mirror/claim_reward/use_enkephalin_assets.png")
                end, 1.0, 0.15)
                local pos = Auto.find_element("mirror/claim_reward/use_enkephalin_assets.png", {
                    take_screenshot = true,
                })
                if pos then
                    Auto.mouse_click({ pos[1] - 300 * (cfg.set_win_size / 1440), pos[2] })
                    util.poll_until(Auto, function()
                        return not Auto.find_element("mirror/claim_reward/use_enkephalin_assets.png")
                            or Auto.find_element("home/drive_assets.png")
                    end, 1.0, 0.15)
                end
                return "continue"
            elseif Auto.click_element("mirror/claim_reward/claim_rewards_assets.png") then
                util.poll_until(Auto, function()
                    return Auto.find_element("mirror/claim_reward/use_enkephalin_assets.png")
                        or Auto.find_element("mirror/claim_reward/weekly_bonuses.png")
                end, 1.0, 0.15)
                if cfg.no_weekly_bonuses then
                    local bonuses = Auto.find_element("mirror/claim_reward/weekly_bonuses.png", {
                        find_type = "image_with_multiple_targets",
                        take_screenshot = true,
                    }) or {}
                    if #bonuses >= 1 then
                        local n = #bonuses
                        for _ = 1, n do
                            local position = table.remove(bonuses)
                            Auto.mouse_click({ position[1], position[2] })
                        end
                    end
                end
                if cfg.hard_mirror_single_bonuses then
                    log.debug("开启了困牢单次领取奖励，如果存在多次奖励，则将单次领取")
                    util.poll_until(Auto, function()
                        return Auto.find_element("mirror/claim_reward/weekly_bonuses.png")
                    end, 1.0, 0.15)
                    local bonuses = Auto.find_element("mirror/claim_reward/weekly_bonuses.png", {
                        find_type = "image_with_multiple_targets",
                        take_screenshot = true,
                    }) or {}
                    bonuses = util.sorted(bonuses, function(x)
                        return x[1]
                    end)
                    if #bonuses > 1 then
                        local n = #bonuses - 1
                        for _ = 1, n do
                            if #bonuses <= 1 then
                                break
                            end
                            local position = bonuses[#bonuses]
                            Auto.mouse_click({ position[1], position[2] })
                            Auto.sleep(0.22)
                            bonuses = Auto.find_element("mirror/claim_reward/weekly_bonuses.png", {
                                find_type = "image_with_multiple_targets",
                                take_screenshot = true,
                            }) or {}
                            bonuses = util.sorted(bonuses, function(x)
                                return x[1]
                            end)
                        end
                    end
                end

                Auto.take_screenshot()
                local coins_bbox = Auto.get_bbox("mirror/claim_reward/coins_bbox.png")
                for _ = 1, 5 do
                    local ok, res = pcall(function()
                        if coins_bbox == nil then
                            error("coins_bbox is nil", 0)
                        end
                        local sc = crop_current_frame(coins_bbox)
                        local result = Auto.ocr_img(sc)
                        local txts = (result and result.txts) or {}
                        local joined = {}
                        for i = 1, #txts do
                            joined[i] = tostring(txts[i])
                        end
                        local ocr_result = string.lower(table.concat(joined))
                        if string.find(ocr_result, "x", 1, true) then
                            local parts = util.split(ocr_result, "x")
                            self.pass_coins = util.to_int(parts[#parts])
                            return true
                        end
                        return false
                    end)
                    if not ok then
                        if util.is_cancel(res) then
                            error(res, 0)
                        end
                    elseif res == true then
                        break
                    end
                end
                if self.pass_coins == nil then
                    for _ = 1, 5 do
                        local ok, res = pcall(function()
                            local scale = cfg.set_win_size / 1440
                            local coins_pos = Auto.find_element("mirror/claim_reward/coins.png")
                            if coins_pos then
                                local cbbox = {
                                    coins_pos[1],
                                    coins_pos[2] - 40 * scale,
                                    coins_pos[1] + 100 * scale,
                                    coins_pos[2] + 40 * scale,
                                }
                                local sc = crop_current_frame(cbbox)
                                local result = Auto.ocr_img(sc)
                                local txts = (result and result.txts) or {}
                                local joined = {}
                                for i = 1, #txts do
                                    joined[i] = tostring(txts[i])
                                end
                                local ocr_result = string.lower(table.concat(joined))
                                if string.find(ocr_result, "x", 1, true) then
                                    local parts = util.split(ocr_result, "x")
                                    self.pass_coins = util.to_int(parts[#parts])
                                    return true
                                end
                            end
                            return false
                        end)
                        if not ok then
                            if util.is_cancel(res) then
                                error(res, 0)
                            end
                        elseif res == true then
                            break
                        end
                    end
                end
                if self.pass_coins ~= nil and self.pass_coins ~= 0 then
                    if not self._pass_coins_logged then
                        self._pass_coins_logged = true
                        log.info("本次镜牢领取" .. tostring(self.pass_coins) .. "个通行证经验")
                    end
                else
                    log.warning("无法识别通行证经验数量，可能是UI发生变化")
                end
                if Auto.click_element("mirror/claim_reward/use_enkephalin_assets.png", {
                    take_screenshot = true,
                }) then
                    util.poll_until(Auto, function()
                        return Auto.find_element("mirror/claim_reward/rewards_acquired_assets.png")
                            or Auto.find_element("mirror/claim_reward/claim_rewards_confirm_assets.png")
                            or Auto.find_element("home/drive_assets.png")
                    end, 1.0, 0.15)
                    check_insufficient_modules_popup()
                end
                call_retry()
                return "continue"
            end
        end
        if Auto.click_element("mirror/claim_reward/use_enkephalin_assets.png", { threshold = 0.75 }) then -- 降低识别阈值
            util.poll_until(Auto, function()
                return Auto.find_element("mirror/claim_reward/rewards_acquired_assets.png")
                    or Auto.find_element("mirror/claim_reward/claim_rewards_confirm_assets.png")
                    or Auto.find_element("home/drive_assets.png")
            end, 1.0, 0.15)
            check_insufficient_modules_popup()
            return "continue"
        end
        if main_loop_count % 3 == 0 then
            check_insufficient_modules_popup()
        end
        -- 处理周年活动与每日签到弹窗
        if Auto.click_element("home/close_anniversary_event_assets.png")
            or (main_loop_count % 5 == 0 and require("shared.system.back_init_menu").dismiss_event_popup()) then
            return "continue"
        end
        call_retry()
        main_loop_count = main_loop_count - 1
        if main_loop_count % 3 == 0 then
            log.debug("镜牢奖励识别次数剩余" .. tostring(main_loop_count) .. "次")
        end
        if main_loop_count < 10 then
            Auto.set_model("normal")
            Auto.mouse_to_blank({ move_back = false })
            log.debug("识别模式切换到正常模式")
        end
        if main_loop_count < 5 then
            Auto.set_model("aggressive")
            log.debug("识别模式切换到激进模式")
        end
        if main_loop_count < 0 then
            error(core.cannotOperateGameError("镜牢奖励领取出错,请手动操作重试"), 0)
        end
        return nil
    end

    while not self.bequest_from_the_previous_game do
        local action = reward_step()
        if action == "break" then
            break
        end
    end

    if failed then
        return false
    end
    -- 计时结束
    local end_time = Auto.wall_s()
    local elapsed_time = end_time - run_start_time
    if type(self._add_phase_time) == "function" then
        self:_add_phase_time("claim", end_time - claim_t0, 1)
    end

    if self.theme_pack_timing_start_count == 5 then -- 五层都从卡包页开始计时，才更新完整一轮的耗时历史。
        local cfg_config = cfg.config or cfg
        local teams = cfg_config.teams
        local team = teams and teams[tostring(self.team_order)]
        local team_history = {}
        local history_order = {}
        local history_seen = {}
        local function set_history(key, value)
            if not history_seen[key] then
                history_seen[key] = true
                history_order[#history_order + 1] = key
            end
            team_history[key] = value
        end
        local team_present = type(team) == "table" and next(team) ~= nil
        if team_present then
            set_history("total_mirror_time_hard", team.total_mirror_time_hard)
            set_history("mirror_hard_count", team.mirror_hard_count)
            set_history("total_mirror_time_normal", team.total_mirror_time_normal)
            set_history("mirror_normal_count", team.mirror_normal_count)
        end

        local function calculate_time(time_list, elapsed, count)
            -- 计算新的平均时间
            local total_avr = 0
            if time_list and #time_list > 0 then
                total_avr = time_list[1]
            end
            local last_five = 0
            if time_list and #time_list > 1 then
                last_five = time_list[2]
            end
            local last_ten = 0
            if time_list and #time_list > 2 then
                last_ten = time_list[3]
            end

            local total_time = total_avr * count + elapsed
            local total_five = last_five * math.min(count, 4) + elapsed
            local total_ten = last_ten * math.min(count, 9) + elapsed

            total_avr = total_time / (count + 1)
            last_five = total_five / math.min(count + 1, 5)
            last_ten = total_ten / math.min(count + 1, 10)
            return { total_avr, last_five, last_ten }
        end

        if self.hard_reward_eligible then
            local team_total_battle_time_hard = team_history.total_mirror_time_hard
            if team_total_battle_time_hard == nil then
                team_total_battle_time_hard = { 0.0, 0.0, 0.0 }
            end
            local team_total_battle_count = team_history.mirror_hard_count
            if team_total_battle_count == nil then
                team_total_battle_count = 0
            end
            set_history(
                "total_mirror_time_hard",
                calculate_time(team_total_battle_time_hard, elapsed_time, team_total_battle_count)
            )
            team_total_battle_count = team_total_battle_count + 1
            set_history("mirror_hard_count", team_total_battle_count)
        else
            local team_total_battle_time_normal = team_history.total_mirror_time_normal
            if team_total_battle_time_normal == nil then
                team_total_battle_time_normal = { 0.0, 0.0, 0.0 }
            end
            local team_total_battle_count = team_history.mirror_normal_count
            if team_total_battle_count == nil then
                team_total_battle_count = 0
            end
            set_history(
                "total_mirror_time_normal",
                calculate_time(team_total_battle_time_normal, elapsed_time, team_total_battle_count)
            )
            team_total_battle_count = team_total_battle_count + 1
            set_history("mirror_normal_count", team_total_battle_count)
        end
        if team_present then
            local v = team_history.total_mirror_time_hard
            if v == nil then
                v = { 0.0, 0.0, 0.0 }
            end
            team.total_mirror_time_hard = v
            local c = team_history.mirror_hard_count
            if c == nil then
                c = 0
            end
            team.mirror_hard_count = c
            v = team_history.total_mirror_time_normal
            if v == nil then
                v = { 0.0, 0.0, 0.0 }
            end
            team.total_mirror_time_normal = v
            c = team_history.mirror_normal_count
            if c == nil then
                c = 0
            end
            team.mirror_normal_count = c
        else
            log.warning("无法找到编队" .. tostring(self.team_number) .. "的历史记录，无法更新数据")
        end
        log.debug(format_history(team_history, history_order))
    end

    -- 从领奖页中途启动时，同样输出启动后这一段不完整的耗时。
    if self.current_floor_start_time == nil then
        self.current_floor_start_time = run_start_time
        self.current_floor_time_complete = false
    end
    self:_log_floor_time(end_time, self.floor)

    if type(self._build_stat_payload) == "function" and type(Auto.record_stat) == "function" then
        if self.defeat_stat_recorded then
            self.defeat_stat_recorded = false
            log.info("跳过重复结算统计（本局战败已记录）")
        else
            Auto.record_stat(self:_build_stat_payload("cleared", self.theme_pack_timing_start_count == 5, elapsed_time, 0))
            if type(self._log_run_summary) == "function" then
                self:_log_run_summary("cleared", elapsed_time, 0)
            end
        end
    end

    -- 输出战斗总时间
    core.to_log_with_time("此次镜牢在战斗", self.battle_total_time)

    -- 输出事件总时间
    log.info("此次镜牢走的事件次数" .. tostring(self.event_times))
    -- 输出事件总时间
    core.to_log_with_time("此次镜牢在事件", self.event_total_time)

    -- 输出商店总时间
    core.to_log_with_time("此次镜牢中在商店", self.shop_total_time)

    -- 输出寻路总时间
    core.to_log_with_time("此次镜牢中在寻路", self.find_road_total_time)

    -- debug输出时间
    log.debug(
        "战斗时间:" .. tostring(self.battle_total_time)
        .. " 事件时间:" .. tostring(self.event_total_time)
        .. " 商店时间:" .. tostring(self.shop_total_time)
        .. " 寻路时间:" .. tostring(self.find_road_total_time)
        .. " 总时间:" .. tostring(elapsed_time)
    )

    -- 输出镜牢总时间
    core.to_log_with_time("此次镜牢使用" .. tostring(self.system) .. "体系队伍", elapsed_time)

    return true
end
M._is_insufficient_module_text = is_insufficient_module_text
M._run_reward_phase = _run_reward_phase

return M
