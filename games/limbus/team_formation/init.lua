local mod = require("team_formation")
local runner = require("neo_task_runner")
local amod = require("aalc_auto")
local Auto = amod.Auto
local log = amod.log_obj

local function sleep(s)
    Auto.sleep(s)
end

local function has(target, threshold)
    return Auto.find_element({ target = target, find_type = "image", threshold = threshold or 0.8 }) ~= nil
end

-- AALC `clean_team` only works on the battle team-select screen (it locates the
-- team-identify icon and clicks 600*scale below to open "clear selection").
-- This task can be started from any screen, so navigate there first:
-- home -> Drive -> Luxcavation EXP stage -> team select.
local function ensure_team_select()
    local loop_count = 30
    Auto.set_model("clam")
    local start = Auto.now_s()
    while Auto.now_s() - start < 90 do
        if Auto.take_screenshot() == nil then
            sleep(0.2)
        else
            -- Team-select screen: both the identity icon and the start-battle
            -- button are present. The button is dimmed when the team is empty
            -- (score ~0.51), so use a lower threshold for it; the Sinners page
            -- also matches the identity icon but has no start-battle button.
            if has("teams/identify_assets.png") and has("battle/normal_to_battle_assets.png", 0.5) then
                return true
            end
            if Auto.click_element({ target = "luxcavation/exp_enter.png", threshold = 0.85 }) then
                sleep(1)
                Auto.mouse_to_blank()
                if has("battle/normal_to_battle_assets.png", 0.5) then return true end
                -- If the click landed on a stage row that did not open, try the
                -- first "enter" hit found by the single-target search again.
                local p = Auto.find_element({ target = "luxcavation/exp_enter.png", threshold = 0.85 })
                if p then
                    Auto.mouse_click({ p[1], p[2] })
                    sleep(1)
                end
            end
            if Auto.find_element({ target = "home/first_prompt_assets.png", model = "clam" }) then
                if Auto.find_element({ target = "home/back_assets.png", model = "normal" })
                    or Auto.find_element({ target = "home/back2_assets.png", model = "normal" })
                then
                    Auto.key_press("esc")
                end
            end
            if Auto.click_element({ target = "home/luxcavation_assets.png" }) then
                loop_count = 30
                Auto.sleep(0.5)
            elseif Auto.find_element({ target = "home/inferno_bus_assets.png" })
                and not Auto.find_element({ target = "home/luxcavation_assets.png" })
            then
                sleep(1)
                Auto.click_element({ target = "home/window_assets.png" })
            elseif Auto.click_element({ target = "home/drive_assets.png" }) then
                sleep(0.5)
            else
                Auto.mouse_to_blank()
                loop_count = loop_count - 1
                if loop_count < 20 then Auto.set_model("normal") end
                if loop_count < 10 then Auto.set_model("aggressive") end
                if loop_count < 0 then break end
            end
        end
        sleep(0.5)
    end
    return false
end

local function back_to_home()
    -- Reuse the AALC recovery loop; it knows how to click out of the
    -- Luxcavation / Drive screens. Never restart the game from this task.
    local bim = require("back_init_menu")
    return bim.back_init_menu(false)
end

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {}
end

return runner.make({
    module = mod,
    entry = function()
        if not ensure_team_select() then
            log.error("编队整理：无法进入战斗编队界面")
            return false
        end
        mod.clean_team()
        if back_to_home() == false then
            log.warning("编队整理：清理完成，但未能返回主界面")
            return false
        end
        return true
    end,
    build_args = build_args,
})
