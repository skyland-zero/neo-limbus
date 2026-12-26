-- script_task_scheme/task.lua: game initialization, HDR warning and full script task.

local common = require("script_task_scheme.common")
local combat = require("script_task_scheme.combat")
local system_actions = require("system_actions")
local Auto = common.Auto
local log = common.log
local util = common.util
local time = common.time
local cfg = common.cfg
local path_manager = common.path_manager
local is_enabled = common.is_enabled

local M = {}

local function init_game()
    log.debug("初始化游戏")
    if is_enabled(cfg.simulator) then
        Auto.init_input()
        Auto.simulator_start_game()
        return
    end
    Auto.init_input()
    common.start_game()
    while true do
        local hwnd = Auto.init_handle()
        if is_enabled(hwnd) then
            break
        end
        Auto.sleep(10)
    end
    if is_enabled(cfg.set_windows) then
        Auto.set_win()
    end
end

local function warn_if_game_monitor_hdr_enabled(hooks)
    if is_enabled(cfg.simulator) or not is_enabled(cfg.get_value("experimental_hdr_warning", true)) then
        return
    end

    local hwnd = Auto.get_hwnd()
    if not is_enabled(hwnd) then
        log.warning("游戏窗口句柄无效，跳过 HDR 检测")
        return
    end

    local ok, hdr = pcall(Auto.hdr_enabled)
    if not ok then
        if util.is_cancel(hdr) then
            error(hdr, 0)
        end
        log.warning("检测游戏显示器 HDR 状态失败: " .. tostring(hdr))
        return
    end
    if hdr ~= true then
        return
    end

    log.warning("检测到游戏所在显示器已开启 HDR，可能导致图像识别问题")
    local active_hooks = common.resolve_hooks(hooks)
    if type(active_hooks) == "table" and active_hooks.on_hdr_warning ~= nil then
        local acknowledged = { _set = false }
        function acknowledged.set()
            acknowledged._set = true
        end
        function acknowledged.is_set()
            return acknowledged._set
        end
        function acknowledged.wait()
            while not acknowledged._set do
                Auto.sleep(0.05)
            end
            return true
        end
        active_hooks.on_hdr_warning(acknowledged)
        -- Matches upstream AALC wait; yields cooperatively via Auto.sleep so cancel still fires.
        acknowledged.wait()
    end
end

local function Resonate_with_Ahab()
    local random_number = math.random(1, 4)
    Auto.play_sound("assets/audio/This_is_all_your_fault_" .. tostring(random_number) .. ".mp3")
end

local function script_task(hooks)
    local active_hooks = common.resolve_hooks(hooks)
    local start_time = time.wall_s()
    init_game()
    warn_if_game_monitor_hdr_enabled(active_hooks)

    if is_enabled(cfg.skip_enkephalin) then
        log.info("设置了跳过合成脑啡肽，将不会自动合成\nSet to skip make enkephalin, it will not to do")
    end
    if not is_enabled(cfg.simulator) then
        if Auto.get_rendering_scale() == 2 then
            log.warning("当前游戏渲染比例为低, 可能会导致识别错误, 建议设置为中或更高")
        end
        if cfg.set_win_size == 720 then
            log.warning("当前游戏分辨率为1280*720, 可能会导致识别错误或卡死, 建议设置为更高分辨率")
        end
    end

    path_manager.initialize_paths()
    Auto.clear_img_cache()
    log.debug("初始化图片路径: " .. table.concat(path_manager.pic_path, ", "))
    Auto.retry_monitor_start()

    if is_enabled(cfg.resonate_with_Ahab) then
        Resonate_with_Ahab()
    end

    local get_reward = nil
    if Auto.click_element("battle/turn_assets.png", { take_screenshot = true }) then
        get_reward = common.battle_fight()
    end

    local task_list = {}
    if is_enabled(cfg.daily_task) then
        task_list[#task_list + 1] = combat.Daily_task_wrapper(get_reward)
    end
    if is_enabled(cfg.get_reward) then
        task_list[#task_list + 1] = combat.to_get_reward
    end
    if is_enabled(cfg.buy_enkephalin) then
        task_list[#task_list + 1] = combat.Buy_enkephalin
    end
    if is_enabled(cfg.mirror) then
        task_list[#task_list + 1] = function()
            combat.Mirror_task(active_hooks)
        end
    end

    for i = 1, #task_list do
        task_list[i]()
    end

    if is_enabled(cfg.set_reduce_miscontact) and not is_enabled(cfg.simulator) then
        Auto.reset_win({ activate = false })
    end

    log.info("脚本任务已经完成")
    local run_time = util.format_hms(time.wall_s() - start_time)
    if active_hooks and active_hooks.on_task_completed ~= nil then
        active_hooks.on_task_completed(run_time)
    end
    if is_enabled(cfg.resonate_with_Ahab) then
        Resonate_with_Ahab()
    end

    local should_exit = false
    Auto.retry_monitor_stop()
    local actions, power_action = system_actions.get_after_completion_config()
    local ok, result = pcall(system_actions.execute_after_completion, actions, power_action)
    if ok then
        should_exit = result
    else
        if util.is_cancel(result) then
            error(result, 0)
        end
        log.exception("脚本结束后的操作失败")
    end

    if is_enabled(cfg.simulator) and cfg.simulator_type == 0 then
        log.debug("清理 MuMu 模拟器连接")
        Auto.simulator_cleanup()
    end

    if is_enabled(should_exit) then
        return 0
    end
    return nil
end

M.init_game = init_game
M._warn_if_game_monitor_hdr_enabled = warn_if_game_monitor_hdr_enabled
M.Resonate_with_Ahab = Resonate_with_Ahab
M.script_task = script_task

util.register("script_task_scheme.task", M)
return M
