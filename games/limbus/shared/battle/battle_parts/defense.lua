-- battle_parts/defense.lua: skill position math, chain battle and defense-round operations.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local constants = require("shared.runtime.game_const")
local common = require("shared.battle.battle_parts.common")

local sins = constants.sins

local M = {}

local is_enabled = util.is_enabled

local function calculate_skills_position(skill_positions, gear_left, skill_nums, custom_tune, x_offset_base, y_offset_base)
    if x_offset_base == nil then x_offset_base = 220 end
    if y_offset_base == nil then y_offset_base = 250 end

    local scale = common.scale()
    local skill_size = 161 * scale
    local x_offset = x_offset_base - 4.5 * skill_nums
    local y_offset = y_offset_base

    for i = 1, skill_nums do
        local index0 = i - 1
        local pos = {
            gear_left[1] + x_offset * scale + skill_size * index0,
            gear_left[2] + y_offset * scale,
        }
        if custom_tune ~= nil then
            pos = custom_tune(pos, index0, skill_nums, scale)
        end
        skill_positions[#skill_positions + 1] = pos
    end
end

local function get_lower_row_skill_indexes(skill_3_indexes, skill_nums, prioritize_skill_3)
    local intersection = {}
    if type(skill_3_indexes) == "table" then
        for k, v in pairs(skill_3_indexes) do
            if v == true and type(k) == "number" and k >= 1 and k <= skill_nums then
                intersection[k] = true
            elseif type(v) == "number" and type(k) == "number" and v >= 1 and v <= skill_nums then
                intersection[v] = true
            end
        end
    end
    if not prioritize_skill_3 then
        return intersection
    end
    local out = {}
    for i = 1, skill_nums do
        if not intersection[i] then out[i] = true end
    end
    return out
end

local function chain_battle(prioritize_skill_3)
    prioritize_skill_3 = prioritize_skill_3 == true
    local ok, res = pcall(function()
        local scale = common.scale()
        local gear_left = Auto.find_element("battle/gear_left.png")
        local gear_right = Auto.find_element("battle/gear_right.png")
        if gear_left == nil or gear_right == nil then
            return false
        end

        local gear_1 = { gear_left[1] + 94 * scale, gear_left[2] - 37 * scale }
        local gear_2 = { gear_right[1] - 100 * scale, gear_right[2] }
        local bbox = { gear_1[1], gear_1[2] - 15 * scale, gear_2[1], gear_1[2] }

        local skill_nums = util.to_int((bbox[3] - bbox[1]) / (145 * scale))
        if skill_nums <= 0 then
            return false
        end
        if skill_nums >= 10 then
            bbox = { bbox[1] + 50 * scale, bbox[2], bbox[3], bbox[4] }
        end

        local sc = Auto.get_screenshot_crop(bbox)
        local skill_3_indexes = {}
        for _, sin_color in ipairs(sins) do
            local matches = Auto.find_skill3(sc, sin_color)
            for _, match in ipairs(matches) do
                local index = util.round(match[1] / (145 * scale), 0)
                skill_3_indexes[index] = true
            end
        end
        local lower_row_indexes = get_lower_row_skill_indexes(skill_3_indexes, skill_nums, prioritize_skill_3)

        local skill_list = { gear_left }
        local function custom_tune(pos, index, total, s, reverse)
            if reverse == nil then reverse = 1 end
            local center = math.floor(total / 2)
            if index <= center then
                pos[1] = pos[1] + (center - index) * 8 * s * reverse
            else
                pos[1] = pos[1] - (index - center) * 8 * s * reverse
            end
            return pos
        end

        calculate_skills_position(
            skill_list,
            { gear_left[1], gear_left[2] - 125 * scale },
            skill_nums,
            custom_tune
        )
        local sorted_indexes = {}
        for index in pairs(lower_row_indexes) do
            sorted_indexes[#sorted_indexes + 1] = index
        end
        table.sort(sorted_indexes)
        for _, index in ipairs(sorted_indexes) do
            local slot = skill_list[index + 1]
            slot[2] = slot[2] + 125 * scale
            skill_list[index + 1] = custom_tune(slot, index, skill_nums, scale, -1)
        end

        skill_list[#skill_list + 1] = { gear_right[1] + 5 * skill_nums * scale, gear_right[2] + 150 * scale }

        Auto.mouse_drag_link(skill_list)
        Auto.mouse_to_blank()
        Auto.sleep(0.5)
        Auto.key_press("enter")
        Auto.sleep(1)
        return true
    end)
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
        return false
    end
    return res
end

local function defense_this_round(move_back)
    move_back = move_back == true
    local ok, res = pcall(function()
        local scale = common.scale()
        local gear_left = Auto.find_element("battle/gear_left.png")
        local gear_1 = { gear_left[1] + 100 * scale, gear_left[2] - 35 * scale }
        local gear_right = Auto.find_element("battle/gear_right.png")
        local gear_2 = { gear_right[1] - 100 * scale, gear_right[2] }
        local bbox = { gear_1[1], gear_1[2] - 15 * scale, gear_2[1], gear_1[2] }

        local skill_nums = util.to_int((bbox[3] - bbox[1]) / (145 * scale))
        local skill_list = {}
        calculate_skills_position(skill_list, gear_left, skill_nums)

        for _, skill in ipairs(skill_list) do
            Auto.mouse_click({ skill[1], skill[2] })
            if is_enabled(cfg.simulator) then
                Auto.sleep(cfg.mouse_action_interval)
            else
                Auto.sleep(math.floor(cfg.mouse_action_interval / 1.5))
            end
        end

        table.insert(skill_list, 1, gear_left)
        skill_list[#skill_list + 1] = { gear_right[1] + 5 * skill_nums * scale, gear_right[2] + 150 * scale }

        Auto.mouse_drag_link(skill_list)
        Auto.mouse_to_blank({ move_back = move_back })
        Auto.sleep(1)
        return true
    end)
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
        return false
    end
    return res
end

local function defense_this_round_creature(retry_times)
    if retry_times == nil then retry_times = 3 end
    local ok, res = pcall(function()
        local scale = common.scale()
        local left = Auto.find_element("battle/skill_table_left.png")
        local right = Auto.find_element("battle/skill_table_right.png")
        if left == nil or right == nil then
            Auto.mouse_click_blank()
            Auto.sleep(0.5)
            left = Auto.find_element("battle/skill_table_left.png", { take_screenshot = true })
            right = Auto.find_element("battle/skill_table_right.png")
        end
        if left == nil or right == nil then
            log.warning("未找到集中遭遇战技能栏")
            return false
        end
        local span = right[1] - left[1] - 200 * scale
        if span < 0 then
            return false
        end
        local slots = {}
        calculate_skills_position(slots, left, util.to_int(span / (145 * scale)) + 1, nil, 120, 0)
        for _, slot in ipairs(slots) do
            Auto.mouse_click({ slot[1], slot[2] })
            if is_enabled(cfg.simulator) then
                Auto.sleep(cfg.mouse_action_interval)
            else
                Auto.sleep(cfg.mouse_action_interval / 1.5)
            end
        end
        local skills = {}
        for _, slot in ipairs(slots) do
            skills[#skills + 1] = { slot[1], slot[2] - 150 * scale }
        end
        for attempt = 1, retry_times do
            local targets = {}
            Auto.mouse_click_blank()
            local camera = Auto.find_element("battle/schadenfreude_left.png", { take_screenshot = true })
                or Auto.find_element("battle/schadenfreude_right.png")
            if camera then
                Auto.mouse_click({ camera[1], camera[2] })
                Auto.sleep(0.5)
            end
            local broke = false
            for index, skill in ipairs(skills) do
                Auto.mouse_click({ skill[1], skill[2] })
                Auto.sleep(index == 1 and 1.0 or 0.2)
                if index == 1 or attempt > 1 then
                    if Auto.take_screenshot() == nil then
                        log.debug(string.format("集中遭遇战守备第%d轮技能%d/%d：截图失败", attempt, index, #skills))
                        broke = true
                        break
                    end
                    targets = Auto.find_enemy_skills()
                    log.debug(string.format("集中遭遇战守备第%d轮技能%d/%d：识别到目标%d个", attempt, index, #skills, #targets))
                    if #targets == 0 then
                        log.debug("未找到可守备的敌方技能框，重新定位")
                        broke = true
                        break
                    end
                else
                    log.debug(string.format("集中遭遇战守备第1轮技能%d/%d：复用本轮%d个目标", index, #skills, #targets))
                end
                local target = targets[((index - 1) % #targets) + 1]
                local center = target.center
                Auto.mouse_click({ util.round(center[1], 0), util.round(center[2], 0) })
                Auto.sleep(0.3)
            end
            if not broke then
                Auto.key_press("enter")
                Auto.sleep(1)
                if Auto.find_element("battle/pause_assets.png", { take_screenshot = true }) then
                    log.debug(string.format("集中遭遇战守备第%d轮开战成功", attempt))
                    return true
                end
                log.debug("守备分配后未开战，重新定位并分配")
            end
            Auto.key_press("p")
        end
        return false
    end)
    if not ok then
        if util.is_cancel(res) then error(res, 0) end
        log.exception("集中遭遇战守备失败")
        return false
    end
    return res
end

local function get_battle_slot_geometry(is_creature_battle)
    local scale = common.scale()
    if is_creature_battle then
        local left = Auto.find_element("battle/skill_table_left.png", { threshold = 0.75 })
        local right = Auto.find_element("battle/skill_table_right.png", { threshold = 0.75 })
        if left == nil or right == nil then return nil end
        local span = right[1] - left[1] - 200 * scale
        if span < 0 then return nil end
        local count = util.to_int(span / (145 * scale)) + 1
        if count < 1 or count > 12 then return nil end
        local slots = {}
        calculate_skills_position(slots, left, count, nil, 120, 0)
        local centers = {}
        for i = 1, #slots do centers[i] = slots[i][1] end
        return { centers = centers, center_y = left[2], source = "skill_table" }
    end
    local gear_left = Auto.find_element("battle/gear_left.png", { threshold = 0.75 })
    local gear_right = Auto.find_element("battle/gear_right.png", { threshold = 0.75 })
    if gear_left == nil or gear_right == nil then return nil end
    local gear_1 = { gear_left[1] + 100 * scale, gear_left[2] - 35 * scale }
    local gear_2 = { gear_right[1] - 100 * scale, gear_right[2] }
    local skill_nums = util.to_int((gear_2[1] - gear_1[1]) / (145 * scale))
    if skill_nums < 1 or skill_nums > 12 then return nil end
    local slots = {}
    calculate_skills_position(slots, gear_left, skill_nums)
    local centers = {}
    for i = 1, #slots do centers[i] = slots[i][1] end
    return { centers = centers, center_y = gear_left[2] + 250 * scale, source = "gear" }
end

M.calculate_skills_position = calculate_skills_position
M.get_lower_row_skill_indexes = get_lower_row_skill_indexes
M.get_battle_slot_geometry = get_battle_slot_geometry
M.chain_battle = chain_battle
M.defense_this_round = defense_this_round
M.defense_this_round_creature = defense_this_round_creature

util.register("shared.battle.battle_parts.defense", M)
return M
