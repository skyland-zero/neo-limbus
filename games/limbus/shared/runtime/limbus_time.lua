-- limbus_time.lua: Seoul (UTC+9) time helpers and monotonic clocks for Limbus tasks.

local auto_mod = require("shared.runtime.limbus_auto")

local T = {}
local SEOUL_OFFSET = 9 * 3600

local function global_auto()
    local g = rawget(_G, "Auto")
    if type(g) == "table" then return g end
    return nil
end

function T.wall_s()
    local g = global_auto()
    if g and type(g.wall_s) == "function" then return g.wall_s() end
    return auto_mod.Auto.wall_s()
end

function T.now_s()
    local g = global_auto()
    if g and type(g.now_s) == "function" then return g.now_s() end
    return auto_mod.Auto.now_s()
end

function T.now_ms()
    local g = global_auto()
    if g and type(g.now_ms) == "function" then return g.now_ms() end
    return auto_mod.Auto.now_ms()
end

function T.sleep(sec)
    auto_mod.sleep(sec)
end

-- epoch seconds -> isoweekday (Mon=1..Sun=7), hour, minute, second, day_sec (Asia/Seoul)
function T.parts(ts)
    local sec = math.floor(ts) + SEOUL_OFFSET
    local day_sec = sec % 86400
    local hour = math.floor(day_sec / 3600)
    local minute = math.floor((day_sec % 3600) / 60)
    local second = day_sec % 60
    local days = math.floor(sec / 86400)
    local isow = ((days + 3) % 7) + 1
    return isow, hour, minute, second, day_sec
end

-- Datetime values are plain epoch seconds (Asia/Seoul rendering helpers below).
function T.now()
    return T.wall_s()
end

function T.from_timestamp(ts)
    return tonumber(ts) or 0
end

-- Replace hour/minute/second within the same Seoul day; returns new epoch seconds.
function T.replace_time(ts, hour, minute, second)
    local _, h, m, s, day_sec = T.parts(ts)
    local nh = hour ~= nil and hour or h
    local nm = minute ~= nil and minute or m
    local ns = second ~= nil and second or s
    return ts - day_sec + nh * 3600 + nm * 60 + ns
end

function T.strftime(fmt, ts)
    local _, h, m, s = T.parts(ts)
    local out = tostring(fmt)
    out = out:gsub("%%H", string.format("%02d", h))
    out = out:gsub("%%M", string.format("%02d", m))
    out = out:gsub("%%S", string.format("%02d", s))
    return out
end

-- AALC day rolls over at 06:00 KST; Monday before 06:00 counts as Sunday (7).
function T.get_day_of_week()
    local isow, hour = T.parts(T.wall_s())
    local day = isow
    if hour < 6 and day == 1 then return 7 end
    if hour < 6 then day = day - 1 end
    return day
end

function T.calculate_the_teams()
    local day = T.get_day_of_week()
    if day == 1 or day == 2 then return "1_2" end
    if day == 3 or day == 4 then return "3_4" end
    if day == 5 or day == 6 then return "5_6" end
    return "7"
end

-- True when `last_change` falls in an earlier weekly reset period
-- (hard mirror resets Thursday 05:00 Asia/Seoul = Wednesday 20:00 UTC).
function T.check_hard_mirror_time(last_change)
    if last_change == nil then
        local c = rawget(_G, "cfg")
        if type(c) == "table" then last_change = c.last_auto_change end
    end
    last_change = tonumber(last_change)
    if not last_change then return false end
    local now = T.wall_s()
    if last_change >= now then return false end
    local week = 7 * 86400
    local period = math.floor((now + 4 * 3600) / week)
    local last_period = math.floor((last_change + 4 * 3600) / week)
    return last_period < period
end

return T
