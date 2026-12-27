-- infinite_battle.lua: headless InfiniteBattleRunner for the auto-battle tool.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local battle_mod = require("shared.battle.battle")
local lifecycle = require("shared.system.game_lifecycle")

local M = {}

local function initialize_paths_preserve_eliminations()
    auto_mod.path_manager.initialize_paths(false)
end

local is_enabled = util.is_enabled

local function bool_opt(v, default)
    if v == nil then return default end
    return is_enabled(v)
end

local InfiniteBattleRunner = {}
InfiniteBattleRunner.__index = InfiniteBattleRunner

function InfiniteBattleRunner.new(opts)
    local req = opts or {}
    local use_damage_p = bool_opt(req.use_damage_p, false)
    local battle = battle_mod.Battle.new(true)
    battle.use_damage_p = use_damage_p
    return setmetatable({
        defense = bool_opt(req.defense, false),
        defense_on_turn1 = bool_opt(req.defense_on_turn1, false),
        choice_event_handling = bool_opt(req.choice_event_handling, true),
        use_damage_p = use_damage_p,
        prioritize_skill_3 = bool_opt(req.prioritize_skill_3, false),
        avoid_skill_3 = bool_opt(req.avoid_skill_3, false),
        initialized = false,
        battle = battle,
        background_click = cfg.background_click,
    }, InfiniteBattleRunner)
end

function InfiniteBattleRunner:stop()
    self.battle.running = false
    if self.background_click == false then
        cfg.set_value("background_click", false)
    end
end

function InfiniteBattleRunner:run(opts)
    local req = opts or {}
    local on_initialized = req.on_initialized
    local on_error = req.on_error

    if not self.initialized then
        local ok, err = pcall(function()
            lifecycle.init_game()
            self:_set_win(on_error)
            initialize_paths_preserve_eliminations()
            Auto.clear_img_cache()
            log.debug("初始化图片路径: " .. table.concat(auto_mod.path_manager.pic_path, ", "))
            self.initialized = true
            if on_initialized ~= nil then
                on_initialized()
            end
        end)
        if not ok then
            if util.is_cancel(err) then error(err, 0) end
            if on_error ~= nil then
                on_error("游戏初始化错误: " .. tostring(err))
            end
            Auto.sleep(2)
            return
        end
    end

    self.battle:fight({
        infinite_battle = true,
        defense_on_turn1 = self.defense_on_turn1,
        defense_all_time = self.defense,
        choice_event_handling = self.choice_event_handling,
        use_damage_p = self.use_damage_p,
        prioritize_skill_3 = self.prioritize_skill_3,
        avoid_skill_3 = self.avoid_skill_3,
    })
end

function InfiniteBattleRunner:_set_win(on_error)
    local ok, err = pcall(function()
        if not self.background_click then
            cfg.set_value("background_click", true)
        end
        Auto.set_win()
    end)
    if not ok then
        if util.is_cancel(err) then error(err, 0) end
        if on_error ~= nil then
            on_error("窗口设置错误: " .. tostring(err))
        end
    end
end

M.InfiniteBattleRunner = InfiniteBattleRunner
M.new = InfiniteBattleRunner.new

util.register("shared.battle.infinite_battle", M)
return M
