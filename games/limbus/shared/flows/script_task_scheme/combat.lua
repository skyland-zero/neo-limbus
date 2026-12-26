-- script_task_scheme/combat.lua: daily combat, rewards and mirror task orchestration.

local common = require("shared.flows.script_task_scheme.common")
local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local luxcavation_mod = require("shared.daily.luxcavation")
local team_formation_mod = require("shared.team.team_formation")
local back_init_menu_mod = require("shared.system.back_init_menu")
local make_enkephalin_mod = require("shared.daily.make_enkephalin_module")
local get_prize_mod = require("shared.daily.get_prize")
local mirror_mod = require("shared.mirror.mirror")
local log = common.log
local util = common.util
local time = common.time
local cfg = common.cfg
local is_enabled = common.is_enabled

local M = {}

local function _onetime_EXP_process(combat_count)
    if combat_count == nil then
        combat_count = 1
    end
    local team = is_enabled(cfg.targeted_teaming_EXP)
        and cfg.get_value("EXP_day_" .. time.calculate_the_teams())
        or cfg.daily_teams
    local start_s = Auto.wall_s()
    luxcavation_mod.EXP_luxcavation(combat_count)
    team_formation_mod.select_battle_team(team)
    if common.battle_to_battle() == false then
        return false
    end
    common.battle_fight(combat_count)
    if type(Auto.record_stat) == "function" then
        Auto.record_stat({
            kind = "daily",
            daily_type = "exp",
            count = combat_count,
            duration_s = math.max(0, Auto.wall_s() - start_s),
        })
    end
    back_init_menu_mod.back_init_menu()
    make_enkephalin_mod.make_enkephalin_module()
end

local function _onetime_thread_process(combat_count)
    if combat_count == nil then
        combat_count = 1
    end
    local team = is_enabled(cfg.targeted_teaming_thread)
        and cfg.get_value("thread_day_" .. tostring(time.get_day_of_week()))
        or cfg.daily_teams
    local start_s = Auto.wall_s()
    luxcavation_mod.thread_luxcavation(combat_count)
    team_formation_mod.select_battle_team(team)
    if common.battle_to_battle() == false then
        return false
    end
    common.battle_fight(combat_count)
    if type(Auto.record_stat) == "function" then
        Auto.record_stat({
            kind = "daily",
            daily_type = "thread",
            count = combat_count,
            duration_s = math.max(0, Auto.wall_s() - start_s),
        })
    end
    back_init_menu_mod.back_init_menu()
    make_enkephalin_mod.make_enkephalin_module()
end

local function _onetime_mir_process(team_setting, team_num)
    if is_enabled(cfg.auto_hard_mirror) and time.check_hard_mirror_time() then
        log.info("检测到新的困牢周期，实时切换困难镜牢，设置困牢次数为3")
        cfg.set_value("last_auto_change", time.now())
        cfg.set_value("hard_mirror", true)
        cfg.set_value("hard_mirror_chance", 3)
    end

    local ok, result = pcall(function()
        local Mirror = mirror_mod.Mirror
        local mirror_adventure = Mirror.new(team_setting, team_num)
        if mirror_adventure:run() then
            mirror_adventure = nil
            back_init_menu_mod.back_init_menu()
            make_enkephalin_mod.make_enkephalin_module()
            return true
        end
        return false
    end)
    if not ok then
        if util.is_cancel(result) then
            error(result, 0)
        end
        if type(result) == "table" and result.kind == "cannot_operate_game" then
            log.error("镜牢致命中止(不重试): " .. tostring(result))
            error(result, 0)
        end
        log.exception("镜牢行动出错: " .. tostring(result))
        return false
    end
    return result
end

local onetime_EXP_process = common.with_time_log("一次经验本", _onetime_EXP_process)
local onetime_thread_process = common.with_time_log("一次纽本", _onetime_thread_process)
local onetime_mir_process = common.with_time_log("一次镜牢", _onetime_mir_process)

local function to_get_reward()
    local claim_missions = is_enabled(cfg.claim_mission_rewards)
    local claim_rewards = is_enabled(cfg.claim_battle_pass_rewards)
    local claim_mail = is_enabled(cfg.claim_mail_rewards)
    if not (claim_missions or claim_rewards or claim_mail) then
        return
    end
    local back_init_menu = back_init_menu_mod.back_init_menu
    local get_prize = get_prize_mod
    back_init_menu()
    if claim_missions or claim_rewards then
        local ok = get_prize.get_pass_prize({
            claim_missions = cfg.claim_mission_rewards,
            claim_rewards = cfg.claim_battle_pass_rewards,
        })
        if not ok then
            return
        end
        back_init_menu()
    end
    if claim_mail then
        get_prize.get_mail_prize()
        back_init_menu()
    end
end

local function batch_combat(process_fn, times, max_times)
    if times <= 0 then
        return
    end
    local once, total, last
    if times > max_times then
        if max_times <= 0 then
            error("max_times must be positive", 0)
        end
        once = max_times
        total = math.floor(times / max_times)
        last = times % max_times
    else
        once = times
        total = 0
        last = times
    end
    for _ = 1, total do
        process_fn(once)
    end
    if last > 0 then
        process_fn(last)
    end
end

local function single_combat_run(exp_times, thread_times)
    for _ = 1, exp_times do
        onetime_EXP_process()
    end
    for _ = 1, thread_times do
        onetime_thread_process()
    end
end

local function Daily_task_wrapper(get_reward)
    return function()
        back_init_menu_mod.back_init_menu()
        make_enkephalin_mod.make_enkephalin_module()
        local exp_times = cfg.set_EXP_count
        if get_reward == "EXP" then
            exp_times = exp_times - 1
        end
        local thread_times = cfg.set_thread_count
        if get_reward == "thread" then
            thread_times = thread_times - 1
        end
        local config = common.config_table()
        if is_enabled(config.use_continuous_combat) and cfg.use_continuous_combat_select > 0 then
            local max_times = cfg.use_continuous_combat_select
            batch_combat(onetime_EXP_process, exp_times, max_times)
            batch_combat(onetime_thread_process, thread_times, max_times)
        else
            single_combat_run(exp_times, thread_times)
        end
    end
end

local function Buy_enkephalin()
    local times = cfg.set_lunacy_to_enkephalin
    back_init_menu_mod.back_init_menu()
    make_enkephalin_mod.lunacy_to_enkephalin(times)
end

local function collect_selected_team_numbers(teams_be_select)
    local nums = {}
    if type(teams_be_select) ~= "table" then
        return nums
    end
    for k, v in pairs(teams_be_select) do
        local nk = type(k) == "number" and k or (type(k) == "string" and tonumber(k) or nil)
        if nk ~= nil and v == true then
            nums[#nums + 1] = nk
        end
    end
    table.sort(nums)
    return nums
end

local function has_usable_team(teams, teams_be_select, hard)
    local selected = collect_selected_team_numbers(teams_be_select)
    for i = 1, #selected do
        local team_setting = teams[tostring(selected[i])]
        if team_setting ~= nil then
            if team_setting.fixed_team_use == false then
                return true
            end
            if team_setting.fixed_team_use_select == 1 and not hard then
                return true
            end
            if team_setting.fixed_team_use_select == 0 and hard then
                return true
            end
        end
    end
    return false
end

local function Mirror_task(hooks)
    local active_hooks = common.resolve_hooks(hooks)
    local mir_times = cfg.set_mirror_count
    if is_enabled(cfg.infinite_dungeons) then
        mir_times = 9999
    end
    if is_enabled(cfg.save_rewards) and is_enabled(cfg.hard_mirror) then
        mir_times = 1
        log.info("启用了保存困牢奖励，将只执行一次困牢，并且不结算")
    end
    local finish_times = 0
    if active_hooks and active_hooks.on_mirror_progress ~= nil then
        active_hooks.on_mirror_progress(0, mir_times)
    end
    cfg.normalize_and_sync_team_state(false)

    while mir_times > 0 do
        local hard = is_enabled(cfg.hard_mirror)
        local teams = common.teams_config()
        if not has_usable_team(teams, cfg.get_value("teams_be_select"), hard) then
            break
        end
        if type(cfg.teams_active_queue) ~= "table" or #cfg.teams_active_queue == 0 then
            break
        end

        local team_num = cfg.teams_active_queue[1]
        local team_setting = teams[tostring(team_num)]
        if team_setting == nil then
            error("未找到队伍配置: " .. tostring(team_num), 0)
        end

        local rotated = false
        if is_enabled(team_setting.fixed_team_use) then
            if (team_setting.fixed_team_use_select == 0 and not hard)
                or (team_setting.fixed_team_use_select == 1 and hard)
            then
                cfg.rotate_team_queue()
                rotated = true
            end
        end

        if not rotated and onetime_mir_process(team_setting, team_num) then
            cfg.rotate_team_queue()
            mir_times = mir_times - 1
            if is_enabled(cfg.hard_mirror) and is_enabled(cfg.auto_hard_mirror) then
                local chance = cfg.hard_mirror_chance - 1
                cfg.set_value("hard_mirror_chance", chance)
                if chance == 0 then
                    cfg.set_value("hard_mirror", false)
                end
            end
            finish_times = finish_times + 1
            if active_hooks and active_hooks.on_mirror_progress ~= nil then
                active_hooks.on_mirror_progress(finish_times, mir_times)
            end
            log.info("已完成 " .. tostring(finish_times) .. " 次镜牢")
            if finish_times == 1 and is_enabled(cfg.re_claim_rewards) then
                to_get_reward()
            end
        end
    end

    if active_hooks and active_hooks.on_mirror_finished ~= nil then
        active_hooks.on_mirror_finished()
    end
    if is_enabled(cfg.re_claim_rewards) and finish_times > 1 then
        to_get_reward()
    end
end

M.onetime_EXP_process = onetime_EXP_process
M.onetime_thread_process = onetime_thread_process
M.onetime_mir_process = onetime_mir_process
M.to_get_reward = to_get_reward
M._batch_combat = batch_combat
M._single_combat_run = single_combat_run
M.Daily_task_wrapper = Daily_task_wrapper
M.Buy_enkephalin = Buy_enkephalin
M.Mirror_task = Mirror_task

util.register("shared.flows.script_task_scheme.combat", M)
return M
