-- limbus_cfg.lua: shared cfg accessors and team/theme helpers.

local defaults = require("shared.runtime.cfg_defaults")
local time = require("shared.runtime.limbus_time")
local util = require("shared.runtime.limbus_util")

local C = {}

local cfg = rawget(_G, "cfg")
if type(cfg) ~= "table" then
    cfg = defaults.cfg or {}
    rawset(_G, "cfg", cfg)
end
if type(cfg.config) ~= "table" then cfg.config = cfg end

local function raw_cfg_get(k, d)
    local v = rawget(cfg, k)
    if v == nil then return d end
    return v
end

local function raw_cfg_set(k, v)
    rawset(cfg, k, v)
    return true
end

if type(cfg.get_value) ~= "function" then cfg.get_value = raw_cfg_get end
if type(cfg.set_value) ~= "function" then cfg.set_value = raw_cfg_set end
if type(cfg.get_value_or_default) ~= "function" then cfg.get_value_or_default = raw_cfg_get end

local function is_strict_int(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge and v == math.floor(v)
end

local function get_team_numbers()
    local teams = cfg.teams
    if type(teams) ~= "table" then return {} end
    local nums = {}
    for k in pairs(teams) do
        local n = nil
        if type(k) == "number" then
            n = k
        elseif type(k) == "string" then
            n = tonumber(k)
        end
        if n ~= nil and is_strict_int(n) and n > 0 then
            nums[#nums + 1] = n
        end
    end
    table.sort(nums)
    return nums
end

local function normalize_team_queue(queue)
    local valid = {}
    for _, n in ipairs(get_team_numbers()) do valid[n] = true end
    local out, seen = {}, {}
    if type(queue) == "table" then
        for _, team_num in ipairs(queue) do
            if is_strict_int(team_num) and valid[team_num] and not seen[team_num] then
                out[#out + 1] = team_num
                seen[team_num] = true
            end
        end
    end
    return out
end

local function migrate_legacy_team_queue()
    local team_numbers = get_team_numbers()
    if #team_numbers == 0 then return {} end
    local teams_order = cfg.teams_order
    if type(teams_order) ~= "table" then teams_order = {} end
    local order_pairs = {}
    local used_orders = {}
    for _, team_num in ipairs(team_numbers) do
        local idx = team_num - 1
        if idx < #teams_order then
            local order = teams_order[idx + 1]
            if is_strict_int(order) and order > 0 and not used_orders[order] then
                order_pairs[#order_pairs + 1] = { order, team_num }
                used_orders[order] = true
            end
        end
    end
    table.sort(order_pairs, function(a, b) return a[1] < b[1] end)
    local out = {}
    local queued = {}
    for _, pair in ipairs(order_pairs) do
        out[#out + 1] = pair[2]
        queued[pair[2]] = true
    end
    local teams_be_select = cfg.teams_be_select
    if type(teams_be_select) ~= "table" then teams_be_select = {} end
    for _, team_num in ipairs(team_numbers) do
        local idx = team_num - 1
        if idx < #teams_be_select and teams_be_select[idx + 1] == true and not queued[team_num] then
            out[#out + 1] = team_num
            queued[team_num] = true
        end
    end
    return out
end

local function sync_legacy_team_state(queue)
    local team_numbers = get_team_numbers()
    local max_team_num = 0
    for _, n in ipairs(team_numbers) do
        if n > max_team_num then max_team_num = n end
    end
    local sel, ord = {}, {}
    for i = 1, max_team_num do
        sel[i] = false
        ord[i] = 0
    end
    for order, team_num in ipairs(queue) do
        if team_num > 0 and team_num <= max_team_num then
            sel[team_num] = true
            ord[team_num] = order
        end
    end
    cfg.teams_active_queue = queue
    cfg.teams_be_select = sel
    cfg.teams_order = ord
    cfg.teams_be_select_num = #queue
end

local function normalize_and_sync_team_state()
    local q = cfg.teams_active_queue
    local queue
    if q == nil then
        queue = normalize_team_queue(migrate_legacy_team_queue())
    else
        queue = normalize_team_queue(q)
    end
    sync_legacy_team_state(queue)
    return true
end

local function rotate_team_queue()
    local queue = normalize_team_queue(cfg.teams_active_queue)
    if #queue > 1 then
        local first = table.remove(queue, 1)
        queue[#queue + 1] = first
    end
    sync_legacy_team_state(queue)
    return true
end

if type(cfg.normalize_and_sync_team_state) ~= "function" then cfg.normalize_and_sync_team_state = normalize_and_sync_team_state end
if type(cfg.rotate_team_queue) ~= "function" then cfg.rotate_team_queue = rotate_team_queue end

C.cfg = cfg

function C.get(key, default)
    local v = rawget(cfg, key)
    if v == nil then return default end
    return v
end

function C.set(key, val)
    rawset(cfg, key, val)
    return true
end

C.get_value = C.get
C.set_value = C.set

function C.normalize_and_sync_team_state()
    return cfg.normalize_and_sync_team_state()
end

function C.rotate_team_queue()
    return cfg.rotate_team_queue()
end

function C.get_day_of_week()
    return time.get_day_of_week()
end

function C.calculate_the_teams()
    return time.calculate_the_teams()
end

function C.check_hard_mirror_time(last_change)
    if last_change == nil then last_change = cfg.last_auto_change end
    return time.check_hard_mirror_time(last_change)
end

C.theme_list = defaults.theme_list or {
    preferred_thresholds = 0,
    get_effective_theme_pack_list = function()
        return { weights = {}, entries = {} }
    end,
}

return C
