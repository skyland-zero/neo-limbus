-- in_shop/skill.lua: skill replacement flows (_replace_selected_skill, id/selected replacement, replacement_skill).
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg = require("shared.runtime.limbus_cfg").cfg
local K = require("shared.mirror.mirror_const")
local retry_mod = require("shared.system.retry")
local core = require("shared.mirror.in_shop.core")
local Shop = core.Shop
local RestartGame = core.RestartGame

local function sinner_nums_for(select)
    if select == 0 then
        return 1
    elseif select == 1 then
        return 3
    elseif select == 2 then
        return 7
    end
    return 12
end

function Shop:_replace_selected_skill()
    -- 按配置顺序尝试技能替换；每次重新识别，避免购买后点击旧坐标。
    local modes
    if self.skill_replacement_mode == 3 then
        modes = { 1, 0 }
    elseif self.skill_replacement_mode == 4 then
        modes = { 0, 1 }
    else
        modes = { self.skill_replacement_mode }
    end
    for _, mode in ipairs(modes) do
        if mode ~= 0 and mode ~= 1 and mode ~= 2 then
            return
        end
        local coins = Auto.find_element(
            "mirror/shop/skill_replacement_coins.png",
            { find_type = "image_with_multiple_targets", take_screenshot = true }
        )
        -- 购买成功关闭界面或识别不完整时停止，不猜测选项位置。
        if not coins or #coins ~= 3 then
            return
        end
        coins = util.sorted(coins, function(x) return x[1] end)
        local select_mode = 2 - mode
        local coin = coins[select_mode + 1]
        Auto.mouse_click({ coin[1], coin[2] })
        Auto.sleep(0.5)
        Auto.click_element("mirror/shop/skill_replacement_confirm_assets.png")
        Auto.click_element("mirror/shop/skill_replacement_confirm_assets.png")
        if retry_mod.retry() == false then
            error(RestartGame, 0)
        end
        Auto.sleep(0.5)
    end
end

function Shop:id_skill_replacement(image_path)
    -- 处理普通技能替换选项。
    local module_position = Auto.find_element(image_path)
    if module_position then
        local my_scale = cfg.set_win_size / 1440
        local bbox = {
            module_position[1] - 150 * my_scale,
            module_position[2] + 20 * my_scale,
            module_position[1] + 150 * my_scale,
            module_position[2] + 100 * my_scale,
        }
        local sinner_nums = sinner_nums_for(self.skill_replacement_select)
        local sinner_en = {}
        local sinner_zh = {}
        for sinner_id = 1, sinner_nums do
            if core.in_list(self.sinner_team, sinner_id) then
                local idx = core.list_index_of(self.sinner_team, sinner_id)
                sinner_en[#sinner_en + 1] = K.all_sinners_name[idx]
                sinner_zh[#sinner_zh + 1] = K.all_sinners_name_zh[idx]
            end
        end
        if Auto.find_language_text(sinner_zh, sinner_en, bbox) then
            Auto.mouse_click({ module_position[1], module_position[2] - 100 * my_scale })
            Auto.sleep(0.5)
            self:_replace_selected_skill()
        end
    end
end

function Shop:selected_id_skill_replacement(image_path)
    -- 处理超级商店中的 "ID 技能替换" 功能。
    local my_scale = cfg.set_win_size / 1440
    local base_x = { 198, 353, 510, 663, 818, 968, 1121, 1277, 1428, 1581, 1737, 1889 }
    local sinner_x = {}
    for i = 1, #base_x do
        sinner_x[i] = base_x[i] * my_scale
    end  -- 人格图像位置硬编码
    local sinner_y = 1299 * my_scale
    local sinner_nums = sinner_nums_for(self.skill_replacement_select)
    local sinner_indices = {}
    for sinner_id = 1, sinner_nums do
        if core.in_list(self.sinner_team, sinner_id) then
            sinner_indices[#sinner_indices + 1] = sinner_id
        end
    end
    for _, sinner_id in ipairs(sinner_indices) do
        if Auto.find_element("mirror/shop/ID_skill_replace_0_purchased_assets.png") then
            return
        end
        Auto.click_element(image_path)
        Auto.sleep(0.5)
        Auto.mouse_click({ sinner_x[sinner_id], sinner_y })
        Auto.sleep(0.5)
        self:_replace_selected_skill()
    end
    -- 如果所有优先罪人都没有技能可替换，则点击返回按钮退出该界面
    Auto.click_element("mirror/shop/ID_skill_replace_search_return_assets.png")
end

function Shop:replacement_skill()
    local msg = "执行商店技能替换任务"
    log.debug(msg)
    self.replacement = 0
    -- 检查是否在超级商店
    local is_super_shop = Auto.find_element("mirror/shop/super_shop_assets.png")
    if is_super_shop then
        log.debug("超级商店")

        -- 1. 超级商店存在两个普通技能替换
        if not Auto.find_element("mirror/shop/ID_skill_replace_1_purchased_assets.png") then
            self:id_skill_replacement("mirror/shop/super_shop_skill_replacement_1_assets.png")
        else
            self.replacement = self.replacement + 1
        end
        if not Auto.find_element("mirror/shop/ID_skill_replace_2_purchased_assets.png") then
            self:id_skill_replacement("mirror/shop/super_shop_skill_replacement_2_assets.png")
        else
            self.replacement = self.replacement + 1
        end

        if not Auto.find_element("mirror/shop/ID_skill_replace_0_purchased_assets.png") then
            self:selected_id_skill_replacement("mirror/shop/ID_skill_search_assets.png")
        else
            self.replacement = self.replacement + 1
        end
    -- 普通商店流程
    else
        log.debug("普通商店")
        if not Auto.find_element("mirror/shop/ID_skill_replace_0_purchased_assets.png") then
            self:id_skill_replacement("mirror/shop/skill_replacement_assets.png")
        else
            self.replacement = 3
        end
    end
end
