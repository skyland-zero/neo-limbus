-- mirror/reward.lua: EGO gift acquisition, reward claiming, shop timing and post-run summary.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local K = require("shared.mirror.mirror_const")
local core = require("shared.mirror.core")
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

local function acquire_ego_gift(self, gift_type)
    if gift_type == nil then
        gift_type = 1
    end
    local my_scale = cfg.set_win_size / 1440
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
            return false
        end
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
        local my_list = {}
        if #acquire_card == 2 then
            local gift_candidates = {}
            for _, button in ipairs(acquire_card) do
                local bbox = {
                    button[1] - 50 * my_scale,
                    button[2] - 300 * my_scale,
                    button[1] + 450 * my_scale,
                    button[2] + 350 * my_scale,
                }
                local skip = false
                if not cfg.not_skip_whitegossypium then
                    local ocr_result = Auto.find_language_text("白棉花", { "white", "gossypium" }, bbox)
                    if ocr_result ~= false and ocr_result ~= nil then
                        skip = true
                    end
                end
                if not skip then
                    local owned_res = Auto.find_language_text("已持有", "Owned", bbox)
                    local is_owned = owned_res ~= false and owned_res ~= nil
                    gift_candidates[#gift_candidates + 1] = { is_owned, button }
                end
            end

            if #gift_candidates > 0 then
                gift_candidates = util.sorted(gift_candidates, function(gift)
                    return gift[1] and 1 or 0
                end)
                local button = gift_candidates[1][2]
                Auto.mouse_click({ button[1], button[2] })
                Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
                Auto.sleep(2)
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
                    local ocr_result = Auto.find_language_text("白棉花", { "white", "gossypium" }, bbox)
                    if ocr_result ~= false and ocr_result ~= nil then
                        Auto.sleep(1)
                        Auto.click_element("mirror/road_in_mir/refuse_gift_assets.png", { take_screenshot = true })
                        Auto.sleep(1)
                        Auto.click_element("mirror/road_in_mir/refuse_gift_confirm_assets.png", { take_screenshot = true })
                        Auto.sleep(2)
                        if call_retry() == false then
                            return "false"
                        end
                        return "return"
                    end
                end
                Auto.mouse_click({ button[1], button[2] })
                Auto.sleep(1)
                Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
                Auto.sleep(2)
                if call_retry() == false then
                    return "false"
                end
                return "return"
            end
        else
            local system_nums = 0
            for _, button in ipairs(acquire_card) do
                local bbox = {
                    button[1] - 50 * my_scale,
                    button[2] - 300 * my_scale,
                    button[1] + 450 * my_scale,
                    button[2] + 350 * my_scale,
                }
                local skip = false
                if not cfg.not_skip_whitegossypium then
                    local ocr_result = Auto.find_language_text("白棉花", { "white", "gossypium" }, bbox)
                    if ocr_result ~= false and ocr_result ~= nil then
                        skip = true
                    end
                end
                if not skip then
                    local owned_res = Auto.find_language_text("已持有", "Owned", bbox)
                    local is_owned = owned_res ~= false and owned_res ~= nil
                    local gift_candidate = { is_owned, button }
                    if Auto.find_element("mirror/road_in_mir/acquire_ego_gift/" .. tostring(self.system) .. ".png", {
                        my_crop = bbox,
                        threshold = 0.85,
                    }) then
                        table.insert(my_list, 1, gift_candidate)
                        system_nums = system_nums + 1
                    else
                        local second_match = false
                        if self.second_system
                            and (
                                self.second_system_setting == 0
                                or (self.second_system_setting == 1 and self.shop.fuse_IV)
                            ) then
                            local second_name = K.all_systems[self.second_system_select + 1]
                            if Auto.find_element(
                                "mirror/road_in_mir/acquire_ego_gift/" .. tostring(second_name) .. ".png",
                                { my_crop = bbox, threshold = 0.85 }
                            ) then
                                table.insert(my_list, system_nums + 1, gift_candidate)
                                second_match = true
                            end
                        end
                        if not second_match then
                            my_list[#my_list + 1] = gift_candidate
                        end
                    end
                end
            end
            my_list = util.sorted(my_list, function(gift)
                return gift[1] and 1 or 0
            end)
            local owned_gifts = 0
            for _, gift in ipairs(my_list) do
                if gift[1] then
                    owned_gifts = owned_gifts + 1
                end
            end
            local buttons = {}
            for i = 1, #my_list do
                buttons[i] = my_list[i][2]
            end
            my_list = buttons
            if owned_gifts > 0 then
                log.debug("检测到" .. tostring(owned_gifts) .. "个已持有EGO饰品，已降低选择优先级")
            end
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
            for i = 1, math.min(1, #my_list) do
                local gift = my_list[i]
                Auto.mouse_click({ gift[1], gift[2] })
                Auto.sleep(cfg.mouse_action_interval)
            end
            Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
            Auto.sleep(2)
            if call_retry() == false then
                return "false"
            end
            return "return"
        elseif Auto.find_text_element({ "0/2", "02", "2/2", "22", "/2" }, select_bbox) then
            for i = 1, math.min(2, #my_list) do
                local gift = my_list[i]
                Auto.mouse_click({ gift[1], gift[2] })
                Auto.sleep(cfg.mouse_action_interval)
            end
            Auto.click_element("mirror/road_in_mir/acquire_ego_gift_select_assets.png", { model = "normal" })
            Auto.sleep(2)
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
            Auto.sleep(2)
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
                return false
            elseif res == "return" then
                return
            end
        end
    end
end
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
