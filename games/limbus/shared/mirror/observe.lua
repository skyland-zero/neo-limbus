-- mirror/observe.lua: observe EGO gift selection flow.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local K = require("shared.mirror.mirror_const")
local core = require("shared.mirror.core")

local M = {}

-- Semantic alias -> "<system>_<level>_<row>_<col>" coordinate matching
-- games/limbus/tables/observe_gifts.json. Empty string means pending in-game check.
local OBSERVE_GIFT_ALIASES = {
    spiderweb_entangled_in_red = "general_3_4_8",
    ["赤红纠缠的蜘蛛巢"] = "general_3_4_8",
    ["赤紅糾纏的蜘蛛巢"] = "general_3_4_8",
    ["红线团"] = "general_3_4_8",
    ["蜘蛛丝"] = "general_3_4_8",
    stone_tomb = "",
    ["石冢"] = "",
    ebony_brooch = "",
    ["黑檀胸针"] = "",
    grey_constellation = "",
    ["灰色星座的加护"] = "",
    manor_music_box = "",
    ["宅邸模型八音盒"] = "",
    dust_to_dust = "",
    ["尘归尘"] = "",
    ashes_to_ashes = "",
    ["土归土"] = "",
    smokes_and_wires = "",
    ["烟霾与铁丝网"] = "",
    thunderbranch = "",
    ["雷击木"] = "",
    clear_mirror_calm_water = "",
    ["明镜止水"] = "",
    bloody_mist = "",
    ["血雾"] = "",
    glimpse_of_flames = "",
    ["炎鳞"] = "",
}

local function resolve_observe_gift_coord(raw_id)
    local key = tostring(raw_id or "")
    local mapped = OBSERVE_GIFT_ALIASES[key]
    if mapped ~= nil then
        if mapped == "" then
            return nil, "pending_calibration"
        end
        return mapped, nil
    end
    if string.match(key, "^[a-z]+_%d+_%d+_%d+$") then
        return key, nil
    end
    return nil, "unknown_alias"
end

M.OBSERVE_GIFT_ALIASES = OBSERVE_GIFT_ALIASES
M.resolve_observe_gift_coord = resolve_observe_gift_coord


local function save_full_debug(tag)
    if type(Auto.save_debug_crop) ~= "function" then return end
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local ok, path = pcall(Auto.save_debug_crop, tag, { 0, 0, w, h })
    if not ok then
        if util.is_cancel(path) then error(path, 0) end
        return
    end
    if path then
        log.info("已保存观测诊断截图: " .. tostring(path))
    end
end

local function abort_missing_spiderweb(tag, msg)
    save_full_debug(tag)
    log.error(msg)
    error(core.cannotOperateGameError(msg), 0)
end

local function read_select_counter(bbox)
    if type(bbox) ~= "table" or #bbox < 4 then return nil, nil, "" end
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local pad_x = math.floor(40 * h / 1080)
    local pad_y = math.floor(20 * h / 1080)
    local crop = {
        math.max(0, math.floor(bbox[1]) - pad_x),
        math.max(0, math.floor(bbox[2]) - pad_y),
        math.min(w, math.floor(bbox[3]) + pad_x),
        math.min(h, math.floor(bbox[4]) + pad_y),
    }
    local ok, res = pcall(function()
        return Auto.ocr_canvas({ crop = crop, invert = false })
    end)
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
        return nil, nil, ""
    end
    local raw = ""
    if type(res) == "table" then
        raw = table.concat(res.txts or res, " ")
    end
    local norm = util.to_ascii_digits(raw)
    local p, cap = string.match(norm, "(%d+)%s*/%s*(%d+)")
    if p and cap then
        return tonumber(p), tonumber(cap), raw
    end
    return nil, nil, raw
end

local function select_observe_ego_gift(self)
    if self.observe_done or (self.require_spiderweb and self.spiderweb_confirmed) then
        log.debug("观测饰品已完成，跳过重复进入")
        return true
    end
    -- 观测EGO饰品选择
    local targets = self.observe_ego_gift_selected or {}
    log.info(string.format(
        "开始选择观测EGO饰品: require_spiderweb=%s targets=[%s]",
        tostring(self.require_spiderweb),
        table.concat(targets, ",")
    ))
    Auto.set_model("clam")

    local my_scale = cfg.set_win_size / 1440
    local gift_box
    local gift_level, gift_row, gift_col

    local function _select_gift(level_p)
        local first_gift = { level_p[1], level_p[2] + 80 * my_scale }
        local select_gift_point = {
            first_gift[1] + (gift_col - 1) * 165 * my_scale,
            first_gift[2] + (gift_row - 1) * 160 * my_scale,
        }
        if select_gift_point[2] < gift_box[4] then
            Auto.mouse_click({ select_gift_point[1], select_gift_point[2] })
        else
            local step_size = 300 * my_scale
            local height = step_size
            local result
            if select_gift_point[2] - gift_box[4] > step_size then
                height = select_gift_point[2] - gift_box[4]
                result = {}
                local whole = math.floor(height / step_size)
                for _ = 1, whole do
                    result[#result + 1] = step_size
                end
                local rem = math.floor(height % step_size)
                if rem > 0 then
                    result[#result + 1] = rem
                end
            else
                result = { step_size }
            end
            for _, s in ipairs(result) do
                Auto.mouse_drag({
                    gift_box[3] - 100 * my_scale,
                    gift_box[4] - 100 * my_scale,
                }, {
                    dy = -s,
                    drag_time = 1.5,
                })
                Auto.sleep(0.55)
            end
            Auto.mouse_click({ select_gift_point[1], select_gift_point[2] - height })
        end
    end

    local first_point = nil
    local second_point = nil
    for attempt = 1, 6 do
        if first_point and second_point then
            break
        end
        if not second_point then
            local point = Auto.find_element("mirror/road_to_mir/observe_ego_gift/bleed.png", {
                my_crop = self.observe_bbox,
                take_screenshot = true,
            })
            if point then
                second_point = point
                Auto.mouse_click({ point[1], point[2] })
                Auto.sleep(0.22)
            end
        end
        if not first_point then
            local point = Auto.find_element("mirror/road_to_mir/observe_ego_gift/burn.png", {
                my_crop = self.observe_bbox,
                take_screenshot = true,
            })
            if point then
                first_point = point
                Auto.mouse_click({ point[1], point[2] })
                Auto.sleep(0.22)
            end
        end
        if (not first_point or not second_point) and attempt < 6 then
            Auto.sleep(0.18)
        end
    end

    if not first_point or not second_point then
        local on_other_page = Auto.find_element("mirror/shop/shop_coins_assets.png") ~= nil
            or Auto.find_element("mirror/shop/leave_assets.png") ~= nil
            or Auto.find_element("mirror/road_in_mir/legend_assets.png") ~= nil
            or Auto.find_element("home/drive_assets.png") ~= nil
            or Auto.find_element("home/window_assets.png") ~= nil
        if on_other_page then
            log.warning("[observe] 未找到双锚点且当前位于非观测页面（如商店/地图/主界面），退回主循环重新识别")
            return false
        end
        if self.require_spiderweb then
            abort_missing_spiderweb(
                "observe_anchors_missing",
                "观测饰品页未找到烧伤/流血锚点，无法获取必需饰品「赤红纠缠的蜘蛛巢」，已中止任务"
            )
        end
        log.warning("观测饰品页未找到烧伤/流血锚点，跳过观测")
        return false
    end

    -- 体系之间的间距
    local system_distance = second_point[1] - first_point[1]
    -- @debug-begin
    if type(Auto.debug_capture) == "function" then
        Auto.debug_capture("gift", "observe_enter", nil, { targets = targets }, nil)
    end
    -- @debug-end

    gift_box = Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/gift_box_bbox.png")
    if type(gift_box) ~= "table" or #gift_box < 4 then
        local h = tonumber(cfg.set_win_size) or 1080
        local w = math.floor(h * 16 / 9)
        gift_box = { math.floor(w * 0.08), math.floor(h * 0.25), math.floor(w * 0.95), math.floor(h * 0.85) }
    end

    local select_gift_bbox = Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/select_gift_bbox.png")

    local function select_one_gift(raw_gift_id)
        local gift_id, resolve_err = resolve_observe_gift_coord(raw_gift_id)
        if not gift_id then
            if resolve_err == "pending_calibration" then
                log.warning("观测饰品坐标待实机校准，已跳过：" .. tostring(raw_gift_id))
            else
                log.warning("无法解析观测饰品别名或坐标，已跳过：" .. tostring(raw_gift_id))
            end
            return false, nil, resolve_err
        end
        -- 从文件名推断体系，如 "bleed_3_3_7" -> "bleed"
        local file_system = string.match(tostring(gift_id), "^([a-z]+)_")
        if not file_system then
            log.warning("无法解析饰品体系：" .. tostring(gift_id) .. "，跳过")
            return false, gift_id, "invalid_system"
        end
        local parts = util.split(tostring(gift_id), "_")
        local gift_information = {}
        for i = 2, #parts do
            gift_information[#gift_information + 1] = parts[i]
        end
        gift_level = util.to_int(gift_information[1])
        gift_row = util.to_int(gift_information[2]) -- 所在行
        gift_col = util.to_int(gift_information[3]) -- 所在列
        log.info(string.format(
            "观测饰品解析：%s -> %s (sys=%s lv=%d row=%d col=%d)",
            tostring(raw_gift_id), tostring(gift_id), tostring(file_system),
            gift_level or -1, gift_row or -1, gift_col or -1
        ))

        -- 选择体系
        local system_index
        if file_system == "general" then
            system_index = 10
        else
            for k = 1, #K.observe_system do
                if K.observe_system[k] == file_system then
                    system_index = k - 1
                    break
                end
            end
            if system_index == nil then
                error("unknown observe system: " .. tostring(file_system), 0)
            end
        end

        -- 选择体系，先点一下其他体系，再点回来，重置页面
        Auto.mouse_click({ first_point[1], first_point[2] })
        Auto.sleep(0.22)
        Auto.mouse_click({ second_point[1], second_point[2] })
        Auto.sleep(0.22)
        Auto.mouse_click({ first_point[1] + system_distance * system_index, first_point[2] })
        Auto.sleep(0.22)

        local level_asset = "mirror/road_to_mir/observe_ego_gift/Level_"
            .. string.rep("I", math.max(0, gift_level))
            .. ".png"
        local level_point = Auto.find_element(level_asset, { threshold = 0.85, take_screenshot = true })
        if not level_point then
            for _ = 1, 5 do
                Auto.mouse_drag({
                    gift_box[3] - 100 * my_scale,
                    gift_box[4] - 100 * my_scale,
                }, {
                    dy = -((gift_box[4] - gift_box[2]) / 2),
                    drag_time = 1.5,
                })
                local p = Auto.find_element(level_asset, { threshold = 0.85, take_screenshot = true })
                if p then
                    level_point = p
                    break
                end
            end
        end
        if level_point == nil then
            log.warning("观测饰品页未找到等级锚点：" .. tostring(level_asset))
            return false, gift_id, "level_not_found"
        end

        _select_gift(level_point)
        Auto.sleep(0.28)
        Auto.take_screenshot()
        local picked, cap, raw_cnt = read_select_counter(select_gift_bbox)
        log.info(string.format(
            "观测饰品点击后计数检查: gift=%s picked=%s cap=%s raw='%s'",
            tostring(gift_id), tostring(picked), tostring(cap), tostring(raw_cnt)
        ))
        -- @debug-begin
        if type(Auto.debug_capture) == "function" then
            Auto.debug_capture("gift", "observe_picked", nil, { gift = tostring(gift_id), picked = picked, cap = cap, raw = tostring(raw_cnt) }, nil)
        end
        -- @debug-end
        if picked ~= nil and picked == 0 then
            -- Retry clicking once in case scroll/animation absorbed the first click.
            Auto.sleep(0.18)
            _select_gift(level_point)
            Auto.sleep(0.28)
            Auto.take_screenshot()
            picked, cap, raw_cnt = read_select_counter(select_gift_bbox)
            log.info(string.format(
                "观测饰品重试点击后计数检查: gift=%s picked=%s cap=%s raw='%s'",
                tostring(gift_id), tostring(picked), tostring(cap), tostring(raw_cnt)
            ))
            if picked ~= nil and picked == 0 then
                return false, gift_id, "counter_still_zero"
            end
        end
        return true, gift_id, nil
    end

    -- 选择观测饰品
    local selected_spiderweb = false
    for _, gift_id in ipairs(targets) do
        local ok_sel, resolved_id, sel_err = select_one_gift(gift_id)
        if ok_sel and resolved_id == "general_3_4_8" then
            selected_spiderweb = true
        elseif not ok_sel and resolved_id == "general_3_4_8" then
            log.warning("赤红纠缠的蜘蛛巢选择失败: " .. tostring(sel_err))
        end
    end

    if self.require_spiderweb and not selected_spiderweb then
        abort_missing_spiderweb(
            "observe_spiderweb_select_failed",
            "未能选中必需观测饰品「赤红纠缠的蜘蛛巢」(general_3_4_8)，已中止任务，禁止继续战斗"
        )
    end

    -- 观测饰品选择完毕
    local confirmed = false
    for attempt = 1, 5 do
        local bbox = select_gift_bbox or Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/select_gift_bbox.png")
        local ocr_result = Auto.find_language_text("选择", "select", bbox)
        if ocr_result ~= false and ocr_result ~= nil then
            -- @debug-begin
            if attempt == 1 and type(Auto.debug_capture) == "function" then
                Auto.debug_capture("ocr", "ocr_need_obs_select", bbox, { slot = "observe_select" }, nil)
            end
            -- @debug-end
            Auto.mouse_click({ (bbox[1] + bbox[3]) / 2, (bbox[2] + bbox[4]) / 2 })
            Auto.sleep(1)
            local clicked_confirm = Auto.click_element("mirror/shop/leave_shop_confirm_assets.png", { take_screenshot = true })
            log.info(string.format(
                "观测饰品确认尝试 #%d: ocr_select=true clicked_confirm=%s",
                attempt, tostring(clicked_confirm)
            ))
            if clicked_confirm then
                -- Poll up to ~8s for fade-out / NOW LOADING transition before retrying confirm.
                for _ = 1, 16 do
                    Auto.sleep(0.5)
                    Auto.take_screenshot()
                    local still_in_observe = Auto.find_element("mirror/road_to_mir/observe_ego_gift/bleed.png", { my_crop = self.observe_bbox })
                        or Auto.find_element("mirror/road_to_mir/observe_ego_gift/burn.png", { my_crop = self.observe_bbox })
                    if not still_in_observe
                        or Auto.find_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png")
                        or Auto.find_element("mirror/theme_pack/feature_theme_pack_assets.png")
                    then
                        confirmed = true
                        break
                    end
                end
                if confirmed then
                    break
                end
            end
        else
            log.info(string.format("观测饰品确认尝试 #%d: 未识别到「选择」按钮", attempt))
            Auto.sleep(0.4)
            Auto.take_screenshot()
        end
    end

    if confirmed and selected_spiderweb then
        self.spiderweb_confirmed = true
        self.observe_done = true
        if self.defense_for_solo_state and type(self.defense_for_solo_state.enable_run_cache) == "function" then
            self.defense_for_solo_state:enable_run_cache()
        end
        log.info("已确认获取必需观测饰品「赤红纠缠的蜘蛛巢」，启用整局不复活缓存")
    elseif self.require_spiderweb then
        abort_missing_spiderweb(
            "observe_spiderweb_confirm_failed",
            "未能确认获取必需观测饰品「赤红纠缠的蜘蛛巢」，已中止任务，禁止继续战斗"
        )
    else
        self.observe_done = true
    end

    for _ = 1, 5 do
        Auto.click_element("mirror/road_in_mir/ego_gift_get_confirm_assets.png", { take_screenshot = true })
    end

    if self.require_spiderweb then
        return confirmed and selected_spiderweb
    end

    for _ = 1, 3 do
        local bbox = Auto.get_bbox("mirror/road_to_mir/observe_ego_gift/reject_gift_bbox.png")
        local ocr_result = Auto.find_language_text("拒绝", "reject", bbox)
        if ocr_result ~= false and ocr_result ~= nil then
            -- @debug-begin
            if type(Auto.debug_capture) == "function" then
                Auto.debug_capture("ocr", "ocr_need_obs_reject", bbox, { slot = "observe_reject" }, nil)
            end
            -- @debug-end
            Auto.mouse_click({ (bbox[1] + bbox[3]) / 2, (bbox[2] + bbox[4]) / 2 })
            Auto.sleep(1)
            if Auto.click_element("mirror/shop/leave_shop_confirm_assets.png", { take_screenshot = true }) then
                return false
            end
        end
    end
    return confirmed
end
M.select_observe_ego_gift = select_observe_ego_gift

return M
