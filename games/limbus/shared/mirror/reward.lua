-- mirror/reward.lua: EGO gift acquisition, reward claiming, shop timing and post-run summary.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local K = require("shared.mirror.mirror_const")
local core = require("shared.mirror.core")
local is_enabled = core.is_enabled
local trials = require("shared.mirror.trials")
local routes_data = require("shared.mirror.routes_data")
local retry_mod = require("shared.system.retry")

local M = {}

local function call_retry()
    return retry_mod.retry()
end

local function error_text(err)
    local s = tostring(err)
    local stripped = string.match(s, "^[A-Za-z_][A-Za-z0-9_]*Error: (.*)$")
    if stripped ~= nil then
        return stripped
    end
    return s
end

local function read_card_trial_text(bbox)
    if type(bbox) ~= "table" or #bbox < 4 then return "" end
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local crop = {
        math.max(0, math.floor(bbox[1])),
        math.max(0, math.floor(bbox[2])),
        math.min(w, math.ceil(bbox[3])),
        math.min(h, math.ceil(bbox[4])),
    }
    -- 优先使用不裁切 300x300 的 get_text_from_screenshot（trial_bbox 约 520x500），避免苦难词条被中心裁丢。
    -- @debug-begin
    local _dbg_t0 = Auto.wall_s()
    -- @debug-end
    if type(Auto.get_text_from_screenshot) == "function" then
        local ok, res = pcall(Auto.get_text_from_screenshot, crop, { only_text = true })
        if not ok then
            if util.is_cancel(res) then error(res, 0) end
        elseif type(res) == "table" then
            local joined = table.concat(res.txts or res, " ")
            if joined ~= "" then
                -- @debug-begin
                log.debug(string.format("[trial:dbg] ocr=screenshot crop=[%d,%d,%d,%d] dt=%.2fs raw='%s'", crop[1], crop[2], crop[3], crop[4], Auto.wall_s() - _dbg_t0, string.sub(joined, 1, 100)))
                -- @debug-end
                return joined
            end
        elseif type(res) == "string" and res ~= "" then
            -- @debug-begin
            log.debug(string.format("[trial:dbg] ocr=screenshot crop=[%d,%d,%d,%d] dt=%.2fs raw='%s'", crop[1], crop[2], crop[3], crop[4], Auto.wall_s() - _dbg_t0, string.sub(res, 1, 100)))
            -- @debug-end
            return res
        end
    end
    if type(Auto.ocr_canvas) == "function" then
        local ok, res = pcall(Auto.ocr_canvas, { crop = crop, invert = false })
        if not ok then
            if util.is_cancel(res) then error(res, 0) end
        elseif type(res) == "table" then
            local joined = table.concat(res.txts or res, " ")
            -- @debug-begin
            log.debug(string.format("[trial:dbg] ocr=canvas crop=[%d,%d,%d,%d] dt=%.2fs raw='%s'", crop[1], crop[2], crop[3], crop[4], Auto.wall_s() - _dbg_t0, string.sub(joined, 1, 100)))
            -- @debug-end
            return joined
        elseif type(res) == "string" then
            -- @debug-begin
            log.debug(string.format("[trial:dbg] ocr=canvas crop=[%d,%d,%d,%d] dt=%.2fs raw='%s'", crop[1], crop[2], crop[3], crop[4], Auto.wall_s() - _dbg_t0, string.sub(res, 1, 100)))
            -- @debug-end
            return res
        end
    end
    log.debug(string.format("[trial:dbg] ocr=empty crop=[%d,%d,%d,%d]", crop[1], crop[2], crop[3], crop[4]))
    return ""
end

local function rank_gift_candidates(self, acquire_card, my_scale)
    local strategy = trials.resolve_strategy(self.trial_strategy, {
        hard_mode = self.hard_mode,
        floor = self.floor,
        defense_for_solo = self.defense_for_solo,
        strategy_id = self.strategy_id,
        route_id = self.route_id,
        achievement_mode = self.achievement_mode,
    })
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local sc1080 = h / 1080
    local reward_sizes = {
        math.max(16, math.floor(80 * sc1080 + 0.5)),
        math.max(16, math.floor(84 * sc1080 + 0.5)),
    }
    local priority_ids = routes_data.get_priority_gift_ids(self.route_id, self.floor)
    local can_match_gift = type(Auto.match_gift) == "function"
    local candidates = {}
    local any_trials = false
    local owned_gifts = 0

    for idx, button in ipairs(acquire_card) do
        local bbox = {
            math.max(0, button[1] - 50 * my_scale),
            math.max(0, button[2] - 300 * my_scale),
            math.min(w, button[1] + 450 * my_scale),
            math.min(h, button[2] + 350 * my_scale),
        }
        -- Tight 150x150 crop around the card icon (+150, -85 relative to button anchor at 1080p)
        -- so dark header/frame borders never trigger 9031 false positives.
        local icon_crop = {
            math.max(0, math.floor(button[1] + 75 * sc1080)),
            math.max(0, math.floor(button[2] - 160 * sc1080)),
            math.min(w, math.ceil(button[1] + 225 * sc1080)),
            math.min(h, math.ceil(button[2] - 10 * sc1080)),
        }
        local skip = false
        if not cfg.not_skip_whitegossypium then
            local is_wg = false
            if can_match_gift then
                local wg_hits = Auto.match_gift({
                    crop = icon_crop,
                    sizes = reward_sizes,
                    candidate_ids = { "9020" },
                    min_score = 0.78,
                    top_k = 1,
                })
                if type(wg_hits) == "table" and wg_hits[1] ~= nil then
                    is_wg = true
                    skip = true
                    log.info(string.format("[gift_match] slot=reward_white_gossypium id=9020 score=%.3f idx=%d", tonumber(wg_hits[1].score) or 0, idx))
                end
            end
            if not is_wg then
                local ocr_result = Auto.find_language_text("白棉花", { "white", "gossypium" }, bbox)
                if ocr_result ~= false and ocr_result ~= nil then
                    skip = true
                    log.info("[ocr_need] slot=reward_white_gossypium hit=true")
                    -- @debug-begin
                    if type(Auto.debug_capture) == "function" then
                        Auto.debug_capture("ocr", "ocr_need_white_gossypium", bbox, { slot = "reward_white_gossypium" }, self.floor)
                    end
                    -- @debug-end
                end
            end
        end
        if not skip then
            local owned_res = Auto.find_language_text("已持有", "Owned", bbox)
            local is_owned = owned_res ~= false and owned_res ~= nil
            if is_owned then
                owned_gifts = owned_gifts + 1
                -- @debug-begin
                if not self._dbg_owned_cap and type(Auto.debug_capture) == "function" then
                    self._dbg_owned_cap = true
                    Auto.debug_capture("ocr", "ocr_need_owned", bbox, { slot = "reward_owned" }, self.floor)
                end
                -- @debug-end
            end
            local sys_match = Auto.find_element(
                "mirror/road_in_mir/acquire_ego_gift/" .. tostring(self.system) .. ".png",
                { my_crop = bbox, threshold = 0.85 }
            ) ~= nil
            local sec_match = false
            local sec_action = type(self.second_system_action) == "table" and self.second_system_action or {}
            local sec_reward_enabled = is_enabled(sec_action[3])
            local sec_floor_ok = (tonumber(self.floor) or 1) >= (tonumber(self.second_system_start_floor) or 0)
            if (not sys_match) and self.second_system and sec_reward_enabled and sec_floor_ok
                and (
                    self.second_system_setting == 1
                    or (self.second_system_setting == 0 and self.shop and self.shop.fuse_IV)
                )
            then
                local second_name = K.all_systems[self.second_system_select + 1]
                sec_match = Auto.find_element(
                    "mirror/road_in_mir/acquire_ego_gift/" .. tostring(second_name) .. ".png",
                    { my_crop = bbox, threshold = 0.85 }
                ) ~= nil
            end
            -- Read expanded lower band for Mounting Trial / Adversity text.
            local trial_bbox = {
                math.max(0, button[1] - 60 * my_scale),
                math.max(0, button[2] + 40 * my_scale),
                math.min(w, button[1] + 460 * my_scale),
                math.min(h, button[2] + 540 * my_scale),
            }
            local trial_text = read_card_trial_text(trial_bbox)
            local parsed = trials.parse_trials(trial_text)
            if #parsed > 0 then any_trials = true end
            -- @debug-begin
            if #parsed == 0 and type(Auto.debug_capture) == "function" then
                local tr_meta = { card_idx = idx, raw = util.utf8_trunc(trial_text, 120), strategy = tostring(strategy) }
                Auto.debug_capture("ocr", "trial_empty_crop", trial_bbox, tr_meta, self.floor)
                Auto.debug_capture("ocr", "trial_empty_full", nil, tr_meta, self.floor)
            end
            -- @debug-end
            local route_gift_id = nil
            local route_gift_score = 0
            if can_match_gift and #priority_ids > 0 then
                local g_hits = Auto.match_gift({
                    crop = icon_crop,
                    sizes = reward_sizes,
                    candidate_ids = priority_ids,
                    min_score = 0.80,
                    top_k = 1,
                })
                if type(g_hits) == "table" and g_hits[1] ~= nil then
                    route_gift_id = g_hits[1].id
                    route_gift_score = tonumber(g_hits[1].score) or 0
                    log.info(string.format("[gift_match] slot=reward_card idx=%d id=%s score=%.3f", idx, tostring(route_gift_id), route_gift_score))
                end
            end
            local tier_tie = (route_gift_id ~= nil and 3 or (sys_match and 2 or (sec_match and 1 or 0)))
            candidates[#candidates + 1] = {
                idx = idx,
                button = button,
                is_owned = is_owned,
                sys_match = sys_match,
                sec_match = sec_match,
                route_gift_id = route_gift_id,
                route_gift_score = route_gift_score,
                parsed = parsed,
                raw_trial_text = trial_text,
                score = 0,
                tier_tie = tier_tie,
            }
        end
    end

    -- 至少一张卡读到词条时，对词条为空的卡施加轻度惩罚，避免 OCR 漏读凭未持有加分盲选。
    local unknown_pen = (any_trials and strategy ~= "achievement_collect") and 12.0 or 0
    for i = 1, #candidates do
        local c = candidates[i]
        c.score = trials.score_card({
            parsed = c.parsed,
            is_owned = c.is_owned,
            system_match = c.sys_match,
            secondary_match = c.sec_match,
        }, strategy, {
            allow_coin_power = self.allow_coin_power_trial,
            unknown_trial_penalty = unknown_pen,
        })
        if c.route_gift_id ~= nil then
            c.score = c.score + 18.0
        end
    end

    if any_trials then
        table.sort(candidates, function(a, b)
            if a.score ~= b.score then return a.score > b.score end
            if a.tier_tie ~= b.tier_tie then return a.tier_tie > b.tier_tie end
            if a.is_owned ~= b.is_owned then return not a.is_owned end
            return a.idx < b.idx
        end)
        local parts = {}
        for i = 1, #candidates do
            local c = candidates[i]
            local raw_note = ""
            if #c.parsed == 0 then
                raw_note = " raw='" .. util.utf8_trunc(tostring(c.raw_trial_text or ""), 120) .. "'"
            end
            parts[i] = string.format(
                "#%d[sys=%s owned=%s score=%.1f trials='%s'%s]",
                c.idx, tostring(c.sys_match), tostring(c.is_owned), c.score, trials.format_summary(c.parsed), raw_note
            )
        end
        log.info(string.format(
            "[trial] 苦难选卡(strategy=%s): %s -> 选 #%d",
            tostring(strategy), table.concat(parts, " "), candidates[1] and candidates[1].idx or 0
        ))
    else
        table.sort(candidates, function(a, b)
            if a.is_owned ~= b.is_owned then return not a.is_owned end
            if a.tier_tie ~= b.tier_tie then return a.tier_tie > b.tier_tie end
            return a.idx < b.idx
        end)
    end

    if owned_gifts > 0 then
        log.debug("检测到" .. tostring(owned_gifts) .. "个已持有EGO饰品，已降低选择优先级")
    end
    local buttons = {}
    for i = 1, #candidates do buttons[i] = candidates[i].button end
    return buttons, candidates
end

local function wait_after_gift_select()
    -- 点击选卡确认后短轮询等待确认弹窗或离页，避免固定 sleep(2) 后残影仍在导致主循环二次误入 gift_pick(cards=0)。
    Auto.sleep(0.2)
    local deadline = Auto.now_s() + 2.5
    while Auto.now_s() < deadline do
        if Auto.take_screenshot() ~= nil then
            if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
                Auto.sleep(0.25)
            elseif Auto.find_element("mirror/road_in_mir/legend_assets.png")
                or Auto.find_element("mirror/road_in_mir/select_encounter_reward_card_assets.png")
                or Auto.find_element("mirror/theme_pack/theme_pack_features.png")
            then
                return true
            elseif not Auto.find_element("mirror/road_in_mir/acquire_ego_gift_card.png")
                and not Auto.find_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png")
            then
                return true
            else
                Auto.sleep(0.25)
            end
        else
            Auto.sleep(0.15)
        end
    end
    return false
end

local function acquire_ego_gift(self, gift_type)
    if gift_type == nil then
        gift_type = 1
    end
    local my_scale = cfg.set_win_size / 1440
    local gift_t0 = Auto.wall_s()
    local gift_action = "confirm_exit"
    local gift_cards = 0
    -- @debug-begin
    self._dbg_gift_cap_flag = false
    -- @debug-end
    Auto.set_model("clam")
    Auto.mouse_to_blank()
    if gift_type == 2 then
        local pos = Auto.find_element("mirror/road_in_mir/acquire_ego_gift_refuse_assets.png")
        Auto.mouse_click({ pos[1] - 500 * my_scale, pos[2] - 500 * my_scale })
        Auto.sleep(cfg.mouse_action_interval)
        Auto.mouse_click({ pos[1], pos[2] - 500 * my_scale })
        Auto.sleep(cfg.mouse_action_interval)
        Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
        Auto.sleep(2)
        if call_retry() == false then
            log.info(string.format("[gift_pick] type=2 cards=0 action=retry_fail dt=%.2fs", Auto.wall_s() - gift_t0))
            return false
        end
        log.info(string.format("[gift_pick] type=2 cards=0 action=box_pick dt=%.2fs", Auto.wall_s() - gift_t0))
        return
    end

    local function try_body()
        if Auto.find_element("mirror/road_in_mir/refuse_gift_confirm_assets.png") then
            Auto.mouse_click_blank()
            Auto.sleep(1)
            return "continue"
        end
        local acquire_card = Auto.find_element("mirror/road_in_mir/acquire_ego_gift_card.png", {
            find_type = "image_with_multiple_targets",
        }) or {}
        gift_cards = #acquire_card
        -- @debug-begin
        if #acquire_card > 0 and not self._dbg_gift_cap_flag and type(Auto.debug_capture) == "function" then
            self._dbg_gift_cap_flag = true
            Auto.debug_capture("gift", "acquire_gift_enter_f" .. tostring(self.floor), nil, { cards = #acquire_card, sys = tostring(self.system) }, self.floor)
        end
        -- @debug-end
        local my_list = {}
        if #acquire_card == 2 then
            my_list = rank_gift_candidates(self, acquire_card, my_scale)
            if #my_list > 0 then
                local button = my_list[1]
                Auto.mouse_click({ button[1], button[2] })
                Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
                wait_after_gift_select()
                gift_action = "pick_2"
                if call_retry() == false then
                    return "false"
                end
                return "return"
            end
        elseif #acquire_card == 1 then
            for _, button in ipairs(acquire_card) do
                local bbox = {
                    button[1] - 50 * my_scale,
                    button[2] - 300 * my_scale,
                    button[1] + 450 * my_scale,
                    button[2] + 350 * my_scale,
                }
                if not cfg.not_skip_whitegossypium then
                    local sc1080 = (tonumber(cfg.set_win_size) or 1080) / 1080
                    local is_wg = false
                    if type(Auto.match_gift) == "function" then
                        local h1 = tonumber(cfg.set_win_size) or 1080
                        local w1 = math.floor(h1 * 16 / 9)
                        local icon_crop1 = {
                            math.max(0, math.floor(button[1] + 75 * sc1080)),
                            math.max(0, math.floor(button[2] - 160 * sc1080)),
                            math.min(w1, math.ceil(button[1] + 225 * sc1080)),
                            math.min(h1, math.ceil(button[2] - 10 * sc1080)),
                        }
                        local wg_hits = Auto.match_gift({
                            crop = icon_crop1,
                            sizes = {
                                math.max(16, math.floor(80 * sc1080 + 0.5)),
                                math.max(16, math.floor(84 * sc1080 + 0.5)),
                            },
                            candidate_ids = { "9020" },
                            min_score = 0.78,
                            top_k = 1,
                        })
                        if type(wg_hits) == "table" and wg_hits[1] ~= nil then
                            is_wg = true
                            log.info(string.format("[gift_match] slot=reward1_white_gossypium id=9020 score=%.3f", tonumber(wg_hits[1].score) or 0))
                        end
                    end
                    if not is_wg then
                        local ocr_result = Auto.find_language_text("白棉花", { "white", "gossypium" }, bbox)
                        if ocr_result ~= false and ocr_result ~= nil then
                            is_wg = true
                            log.info("[ocr_need] slot=reward1_white_gossypium hit=true")
                            -- @debug-begin
                            if type(Auto.debug_capture) == "function" then
                                Auto.debug_capture("ocr", "ocr_need_white_gossypium", bbox, { slot = "reward1_white_gossypium" }, self.floor)
                            end
                            -- @debug-end
                        end
                    end
                    if is_wg then
                        Auto.sleep(1)
                        Auto.click_element("mirror/road_in_mir/refuse_gift_assets.png", { take_screenshot = true })
                        Auto.sleep(1)
                        Auto.click_element("mirror/road_in_mir/refuse_gift_confirm_assets.png", { take_screenshot = true })
                        Auto.sleep(2)
                        gift_action = "refuse_whitegossypium"
                        if call_retry() == false then
                            return "false"
                        end
                        return "return"
                    end
                end
                Auto.mouse_click({ button[1], button[2] })
                Auto.sleep(1)
                Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
                wait_after_gift_select()
                gift_action = "pick_1"
                if call_retry() == false then
                    return "false"
                end
                return "return"
            end
        else
            my_list = rank_gift_candidates(self, acquire_card, my_scale)
        end

        local select_bbox = Auto.get_bbox("mirror/road_in_mir/ego_gift_get_bbox.png")
        if select_bbox then
            select_bbox = {
                math.max(select_bbox[1] - 100, 0), -- 确保左上角 x 坐标不小于 0
                math.max(select_bbox[2] - 100, 0), -- 确保左上角 y 坐标不小于 0
                math.min(select_bbox[3] + 100, cfg.set_win_size * 16 / 9), -- 确保右下角 x 坐标不大于 图片宽
                math.min(select_bbox[4] + 100, cfg.set_win_size), -- 确保右下角 y 坐标不大于 图片高
            }
        end
        if Auto.find_text_element({
            "0/1",
            "01",
            "1/1",
            "11",
            "1/2",
            "12",
            "/1",
        }, select_bbox) then
            -- @debug-begin
            if not self._dbg_gcnt1_cap and type(Auto.debug_capture) == "function" then
                self._dbg_gcnt1_cap = true
                Auto.debug_capture("ocr", "ocr_need_gift_cnt1", select_bbox, { slot = "reward_cnt1" }, self.floor)
            end
            -- @debug-end
            for i = 1, math.min(1, #my_list) do
                local gift = my_list[i]
                Auto.mouse_click({ gift[1], gift[2] })
                Auto.sleep(cfg.mouse_action_interval)
            end
            Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
            wait_after_gift_select()
            gift_action = "multi_1"
            if call_retry() == false then
                return "false"
            end
            return "return"
        elseif Auto.find_text_element({ "0/2", "02", "2/2", "22", "/2" }, select_bbox) then
            -- @debug-begin
            if not self._dbg_gcnt2_cap and type(Auto.debug_capture) == "function" then
                self._dbg_gcnt2_cap = true
                Auto.debug_capture("ocr", "ocr_need_gift_cnt2", select_bbox, { slot = "reward_cnt2" }, self.floor)
            end
            -- @debug-end
            for i = 1, math.min(2, #my_list) do
                local gift = my_list[i]
                Auto.mouse_click({ gift[1], gift[2] })
                Auto.sleep(cfg.mouse_action_interval)
            end
            Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
            wait_after_gift_select()
            gift_action = "multi_2"
            if call_retry() == false then
                return "false"
            end
            return "return"
        else
            for _, gift in ipairs(my_list) do
                Auto.mouse_click({ gift[1], gift[2] })
                Auto.sleep(cfg.mouse_action_interval)
            end
            Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
            wait_after_gift_select()
            gift_action = "multi_all"
            if call_retry() == false then
                return "false"
            end
            return "return"
        end
    end

    while true do
        if Auto.take_screenshot() ~= nil then
            if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
                break
            end
            local ok, res = pcall(try_body)
            if not ok then
                if util.is_cancel(res) then error(res, 0) end
                log.error(error_text(res))
            elseif res == "false" then
                log.info(string.format(
                    "[gift_pick] type=%s cards=%d action=%s->retry_fail dt=%.2fs",
                    tostring(gift_type), gift_cards, gift_action, Auto.wall_s() - gift_t0
                ))
                return false
            elseif res == "return" then
                break
            end
        end
    end
    log.info(string.format(
        "[gift_pick] type=%s cards=%d action=%s dt=%.2fs",
        tostring(gift_type), gift_cards, gift_action, Auto.wall_s() - gift_t0
    ))
end
M._wait_after_gift_select = wait_after_gift_select
M.acquire_ego_gift = acquire_ego_gift

local function get_reward_in_road(self)
    local main_loop_count = 20
    Auto.set_model("clam")

    local function step()
        if Auto.take_screenshot() == nil then
            Auto.mouse_to_blank()
            return "continue"
        end
        -- 如果回到主界面，退出循环
        if Auto.click_element("mirror/claim_reward/rewards_acquired_assets.png") then
            return "true"
        end
        if Auto.click_element("mirror/claim_reward/claim_rewards_confirm_assets.png", {
            threshold = 0.75,
            model = "clam",
        }) then
            return "continue"
        end
        if self.hard_reward_eligible and cfg.save_rewards then
            Auto.click_element("mirror/claim_reward/claim_rewards_assets.png")
            Auto.sleep(1)
            local pos = Auto.find_element("mirror/claim_reward/use_enkephalin_assets.png", {
                take_screenshot = true,
            })
            if pos then
                Auto.mouse_click({ pos[1] - 300 * (cfg.set_win_size / 1440), pos[2] })
                Auto.sleep(1)
            end
            return "continue"
        elseif Auto.click_element("mirror/claim_reward/claim_rewards_assets.png") then
            Auto.sleep(1)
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
                        Auto.sleep(cfg.mouse_action_interval)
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
            if Auto.click_element("mirror/claim_reward/use_enkephalin_assets.png", {
                take_screenshot = true,
            }) then
                Auto.sleep(1)
            end
            -- TODO: 统计获取的coins
            return "continue"
        end
        if Auto.click_element("mirror/claim_reward/use_enkephalin_assets.png", { threshold = 0.75 }) then -- 降低识别阈值
            Auto.sleep(1)
            return "continue"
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

    while true do
        local action = step()
        if action == "true" then
            return true
        end
    end
end
M.get_reward_in_road = get_reward_in_road

local function in_shop(self)
    log.info("开始执行 镜牢商店")
    local start_time = Auto.wall_s()
    self.shop:in_shop(self.floor)
    local msg = "结束执行 镜牢商店"
    log.info(msg)
    log.debug(msg .. " 耗时:" .. util.format_hms(Auto.wall_s() - start_time))
end
M.in_shop = in_shop

return M
