-- mirror/prepare.lua: mirror entry preparation (starlight, initial/observe EGO gifts, team selection).

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local K = require("shared.mirror.mirror_const")
local core = require("shared.mirror.core")
local retry_mod = require("shared.system.retry")
local back_init_menu_mod = require("shared.system.back_init_menu")
local team_formation_mod = require("shared.team.team_formation")

local M = {}

local function call_retry()
    return retry_mod.retry()
end

local function call_back_init_menu()
    return back_init_menu_mod.back_init_menu()
end

local function enter_mir_with_star(self)
    local coins = Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png", { model = "normal" })
    local scale = cfg.set_win_size / 1440
    local first_starlight = { coins[1] - 1800 * scale, coins[2] + 300 * scale }
    local starlights_X = {}
    local starlights_Y = {}
    for i = 1, 10 do
        local idx0 = i - 1
        starlights_X[i] = first_starlight[1] + (idx0 % 5) * 400 * scale
        starlights_Y[i] = first_starlight[2] + math.floor(idx0 / 5) * 480 * scale
    end

    local loop_count = 30
    Auto.set_model("clam")

    local function step()
        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end
        if Auto.find_element("mirror/road_to_mir/bleed_gift_assets.png") then
            return "break"
        end
        if self.use_starlight
            and Auto.click_element("mirror/road_to_mir/dreaming_star/no_convert_star_to_cost_assets.png") then
            return "continue"
        end
        if not self.use_starlight
            and Auto.click_element("mirror/road_to_mir/dreaming_star/convert_star_to_cost_assets.png") then
            return "continue"
        end
        if Auto.click_element("mirror/road_to_mir/dreaming_star/select_star_confirm_assets.png", { model = "normal" }) then
            return "break"
        end

        local opening_bonus = self.opening_bonus or {}
        local bonus_num = #opening_bonus
        local level_count = 0
        local level_plus_count = 0
        local level_plusplus_count = 0
        for i = 1, bonus_num do
            local v = opening_bonus[i]
            if v == 1 then
                level_count = level_count + 1
            elseif v == 2 then
                level_plus_count = level_plus_count + 1
            elseif v == 3 then
                level_plusplus_count = level_plusplus_count + 1
            end
        end
        if level_count == bonus_num then
            Auto.click_element("mirror/road_to_mir/select_all_stars_assets.png")
        elseif level_plus_count == bonus_num then
            Auto.click_element("mirror/road_to_mir/select_all_stars_assets.png")
            Auto.click_element("mirror/road_to_mir/dreaming_star/level_one_bonus_assets.png")
        elseif level_plusplus_count == bonus_num then
            Auto.click_element("mirror/road_to_mir/select_all_stars_assets.png")
            Auto.click_element("mirror/road_to_mir/dreaming_star/level_two_bonus_assets.png")
        else
            for i = 1, bonus_num do
                local v = opening_bonus[i]
                if v >= 1 then
                    Auto.mouse_action_with_pos({ starlights_X[i], starlights_Y[i] })
                end
                if v == 2 then
                    Auto.mouse_action_with_pos({ starlights_X[i] - 80 * scale, starlights_Y[i] + 320 * scale })
                elseif v == 3 then
                    Auto.mouse_action_with_pos({ starlights_X[i] + 80 * scale, starlights_Y[i] + 320 * scale })
                end
            end
        end

        if Auto.click_element("mirror/road_to_mir/dreaming_star/dreaming_star_enter_assets.png") then
            Auto.sleep(0.5)
            return "continue"
        end

        if call_retry() == false then
            return "false"
        end
        loop_count = loop_count - 1
        if loop_count % 5 == 0 then
            log.debug("进入镜牢识别次数剩余" .. tostring(loop_count) .. "次")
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
            error(core.cannotOperateGameError("无法进入镜牢，不能进行下一步,请手动操作重试"), 0)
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
end
M.enter_mir_with_star = enter_mir_with_star

local function _click_init_gift_row(self, gift_id)
    -- 锚点兜底：以确认按钮为锚点，按实测偏移点选饰品行（随分辨率缩放）
    local confirm_pos = Auto.find_element("mirror/road_to_mir/select_init_ego_gifts_confirm_assets.png")
    if not confirm_pos then
        return false
    end
    local row_dy = { [1] = -490, [2] = -330, [3] = -170 }
    local dy = row_dy[gift_id]
    if dy == nil then
        return false
    end
    local s = cfg.set_win_size / 1080
    Auto.mouse_click({ confirm_pos[1] - 340 * s, confirm_pos[2] + dy * s })
    Auto.sleep(cfg.mouse_action_interval)
    return true
end
M._click_init_gift_row = _click_init_gift_row

local function select_init_ego_gift(self)
    local scroll = false
    local select_system = false
    local loop_count = 30
    Auto.set_model("clam")

    local team_system = self.system
    if self.opening_items then
        team_system = K.all_systems[self.opening_items_system + 1]
    end
    local start_gift_order = { 1, 2, 3 }
    if self.opening_items then
        start_gift_order = K.start_gift[self.opening_items_select + 1] or { 1, 2, 3 }
    end
    log.debug("开始选择初始EGO")

    local function step()
        -- 安全计数放在循环顶部，任何 continue 都跳不过它，保证有限轮内出结果
        loop_count = loop_count - 1
        if loop_count < 10 and Auto.get_model() ~= "aggressive" then
            Auto.set_model("aggressive")
            log.debug("识别模式切换到激进模式")
        elseif loop_count < 20 and Auto.get_model() == "clam" then
            Auto.set_model("normal")
            Auto.mouse_to_blank({ move_back = false })
            log.debug("识别模式切换到正常模式")
        end
        if loop_count % 5 == 0 then
            log.debug("选择藏品识别次数剩余" .. tostring(loop_count) .. "次")
        end

        -- 自动截图
        if Auto.take_screenshot() == nil then
            return "continue"
        end

        if Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png") then
            Auto.mouse_to_blank()
            return "continue"
        end

        -- 如果未启用观测或启用了但未选择饰品，关闭观测饰品按钮
        if not self.observe_ego_gift or type(self.observe_ego_gift_selected) ~= "table" or #self.observe_ego_gift_selected == 0 then
            Auto.click_element("mirror/road_to_mir/activate_gift_search_on_assets.png")
        end
        -- 如果已经进入观测饰品页面,则跳过初始EGO选择
        if Auto.find_element("mirror/theme_pack/feature_theme_pack_assets.png")
            or Auto.find_element("mirror/road_to_mir/observe_ego_gift/bleed.png", { my_crop = self.observe_bbox })
            or Auto.find_element("mirror/road_to_mir/observe_ego_gift/burn.png", { my_crop = self.observe_bbox }) then
            return "break"
        end

        if (team_system == "slash" or team_system == "pierce" or team_system == "blunt") and not scroll then
            while true do
                local slash_button = Auto.find_element("mirror/road_to_mir/slash_gift_1.png")
                if not slash_button then
                    break
                end
                Auto.mouse_drag({ slash_button[1], slash_button[2] }, { drag_time = 0.2, dx = 0, dy = -400 })
                Auto.sleep(0.5)
                if Auto.find_element("mirror/road_to_mir/blunt_gift_1_assets.png", { take_screenshot = true }) then
                    scroll = true
                    break
                end
            end
        end

        if Auto.click_element("mirror/road_to_mir/" .. tostring(team_system) .. "_gift_assets.png")
            and not select_system then
            select_system = true
            return "continue"
        end

        -- 按优先级逐个尝试点饰品，识别降级：阈值 0.8→0.7→锚点坐标
        for _, gift_id in ipairs(start_gift_order) do
            local target = "mirror/road_to_mir/select_init_gift/"
                .. tostring(team_system)
                .. "_ego_gift_"
                .. tostring(gift_id)
                .. ".png"
            local clicked = Auto.click_element(target)
            if not clicked then
                clicked = Auto.click_element(target, { threshold = 0.7 })
                if not clicked then
                    self:_click_init_gift_row(gift_id)
                end
            end
        end

        -- 如果选择观测饰品且选择了饰品，则开启观测饰品按钮
        if self.observe_ego_gift and type(self.observe_ego_gift_selected) == "table" and #self.observe_ego_gift_selected > 0 then
            Auto.click_element("mirror/road_to_mir/activate_gift_search_off_assets.png")
        end

        if Auto.click_element("mirror/road_to_mir/select_init_ego_gifts_confirm_assets.png") then
            Auto.sleep(1)
            return "continue"
        end

        if call_retry() == false then
            return "false"
        end
        if loop_count < 0 then
            log.error("无法进入镜牢,尝试回到初始界面")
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
end
M.select_init_ego_gift = select_init_ego_gift

local function select_mirror_team(self)
    local chance_to_select_team = 5
    while not team_formation_mod.select_battle_team(self.team_number) do
        chance_to_select_team = chance_to_select_team - 1
        if chance_to_select_team < 0 then
            log.error("无法寻得队伍")
            error(core.unableToFindTeamError("无法寻得队伍，请检查队伍名称是否为默认名称"), 0)
        end
    end
    -- 加载编队码（如果启用）
    local cfg_config = cfg.config or cfg
    local teams = cfg_config.teams
    local team_setting = teams and teams[tostring(self.team_order)]
    if team_setting and team_setting.use_team_code and team_setting.team_code
        and team_setting.team_code ~= "" then
        if not team_formation_mod.load_team_code_in_game(team_setting.team_code) then
            log.warning("编队码加载失败，继续使用当前队伍配置")
        end
    end
    local loop_count = 30
    Auto.set_model("clam")
    while Auto.find_element("mirror/road_to_mir/dreaming_star/coins_assets.png") == nil do
        if Auto.take_screenshot() ~= nil then
            loop_count = loop_count - 1
            if loop_count % 5 == 0 then
                log.debug("选择队伍识别次数剩余" .. tostring(loop_count) .. "次")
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
            if loop_count < 5 then
                local cur_res = Auto.find_language_text("平均", "current")
                if cur_res ~= false and cur_res ~= nil then
                    Auto.click_element("mirror/road_to_mir/enter_mirror_confirm.png")
                end
            end
            if loop_count < 0 then
                log.error("无法进入镜牢,尝试回到初始界面")
                call_back_init_menu()
                break
            end
            if call_retry() == false then
                return false
            end
            if not Auto.click_element("mirror/road_to_mir/level_confirm_assets.png")
                and Auto.click_element("mirror/road_to_mir/select_team_confirm_assets.png")
            then
                Auto.sleep(0.5)
                loop_count = loop_count - 1
            end
        end
    end

    Auto.sleep(3)
end
M.select_mirror_team = select_mirror_team

return M
