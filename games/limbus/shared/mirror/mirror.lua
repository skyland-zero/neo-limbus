-- mirror.lua: mirror dungeon task (native Lua rewrite of tasks/mirror/mirror).
-- Facade over shared/mirror/{core,prepare,observe,run,road,reward,claim}.lua.

local util = require("shared.runtime.limbus_util")
local core = require("shared.mirror.core")
local prepare = require("shared.mirror.prepare")
local observe = require("shared.mirror.observe")
local run_part = require("shared.mirror.run")
local road = require("shared.mirror.road")
local reward = require("shared.mirror.reward")

local M = {}
local Mirror = core.Mirror

local function merge(src, names)
    for _, name in ipairs(names) do
        Mirror[name] = src[name]
    end
end

merge(prepare, {
    "enter_mir_with_star",
    "_click_init_gift_row",
    "select_init_ego_gift",
    "select_mirror_team",
})
merge(observe, { "select_observe_ego_gift" })
merge(run_part, { "run" })
merge(road, { "search_road", "re_start", "event_handling" })
merge(reward, { "acquire_ego_gift", "get_reward_in_road", "in_shop" })

M.to_log_with_time = core.to_log_with_time
M.Mirror = Mirror
M.InputAttributeError = core.InputAttributeError
M.backMainWinError = core.backMainWinError
M.cannotOperateGameError = core.cannotOperateGameError
M.unableToFindTeamError = core.unableToFindTeamError

util.register("shared.mirror.mirror", M)
return M
