-- limbus_auto/rpc.lua: JSON/RPC transport, clocks, logging and cfg access for the Auto bridge.
-- Depends only on json (bundled/provided in shared) and Zig RPC ops (lua_bindings.zig).

local json = (function()
    local j = rawget(_G, "__JSON_LIB")
    if type(j) == "table" and j.encode and j.decode then return j end
    if type(require) == "function" then
        local ok, m = pcall(function() return require("shared.runtime.json") end)
        if ok and type(m) == "table" then return m end
    end
    if type(j) == "table" then return j end
    error("limbus_auto: json module unavailable", 0)
end)()

local raw_global_auto = rawget(_G, "Auto")
local raw_rpc = raw_global_auto and raw_global_auto._rpc
local sleep_handler = nil

local M = {}
M.json = json
M.raw_global_auto = raw_global_auto
M.raw_rpc = raw_rpc

local function encode_safe(tbl)
    -- Strip function values so JSON encoding never fails on callbacks.
    local function clean(v)
        local tv = type(v)
        if tv == "function" then return nil end
        if tv ~= "table" then
            if json.is_null and json.is_null(v) then return json.null end
            return v
        end
        local out = {}
        local is_arr = true
        local n = 0
        for k, val in pairs(v) do
            if type(k) ~= "number" then is_arr = false end
            local cv = clean(val)
            if cv ~= nil then
                out[k] = cv
                if type(k) == "number" and k > n and math.floor(k) == k then n = k end
            end
        end
        if is_arr then
            local arr = {}
            for i = 1, n do arr[i] = out[i] end
            return arr
        end
        return out
    end
    local ok, s = pcall(json.encode, clean(tbl or {}))
    if ok then return s end
    return "{}"
end
M.encode_safe = encode_safe

local function current_rpc()
    if type(raw_rpc) == "function" then return raw_rpc end
    local g = rawget(_G, "Auto")
    if type(g) == "table" and type(g._rpc) == "function" then return g._rpc end
    return nil
end

local function call(op, tbl)
    local rpc_fn = current_rpc()
    if type(rpc_fn) ~= "function" then
        return nil, "no_rpc"
    end
    local payload = encode_safe(tbl or {})
    local is_cancel_probe = (op == "cancelled" or op == "cancelled_check")
    local ok_c, rc, s = pcall(rpc_fn, op, payload)
    if not ok_c then
        if tostring(rc):find("__neo_cancelled__", 1, true) or tostring(s):find("__neo_cancelled__", 1, true) then
            if is_cancel_probe then return { cancelled = true } end
            error("__neo_cancelled__", 0)
        end
        return nil, "rpc_exception"
    end
    if rc == -9 or s == '{"cancelled":true}' then
        if is_cancel_probe then return { cancelled = true } end
        error("__neo_cancelled__", 0)
    end
    if rc ~= 0 then
        return nil, "cancelled_or_err:" .. tostring(rc)
    end
    if type(s) ~= "string" or s == "" then
        return {}
    end
    local v = s
    if type(s) ~= "table" then
        local ok_d, dv = pcall(json.decode, s)
        if not ok_d or type(dv) ~= "table" then
            return nil, "decode_err"
        end
        v = dv
    end
    if not is_cancel_probe and v.cancelled == true then
        error("__neo_cancelled__", 0)
    end
    return v
end
M.call = call

M._rpc = function(op, tbl) return call(op, tbl) end

-- Configuration defaults (populated from cfg_defaults when available).
local cfg_defaults = nil
local cfg_obj = nil
do
    local ok, cd = pcall(function() return require("shared.runtime.cfg_defaults") end)
    if ok and type(cd) == "table" then
        cfg_defaults = cd
        cfg_obj = cd.cfg
    end
end
M.cfg_defaults = cfg_defaults
M.cfg_obj = cfg_obj

local function cfg_get(key, def)
    if cfg_obj then
        if type(cfg_obj.get_value) == "function" then
            local ok, v = pcall(cfg_obj.get_value, key, def)
            if ok and v ~= nil then return v end
        end
        local v = cfg_obj[key]
        if v ~= nil then return v end
    end
    return def
end
M.cfg_get = cfg_get

local function now_s()
    if raw_global_auto and type(raw_global_auto.now_s) == "function" then
        return raw_global_auto.now_s()
    end
    local g = rawget(_G, "Auto")
    if type(g) == "table" and type(g.now_s) == "function" then
        return g.now_s()
    end
    local v = call("now_ms")
    if v and v.ms then return v.ms / 1000.0 end
    return 0
end

local function now_ms()
    if raw_global_auto and type(raw_global_auto.now_ms) == "function" then
        return raw_global_auto.now_ms()
    end
    local g = rawget(_G, "Auto")
    if type(g) == "table" and type(g.now_ms) == "function" then
        return g.now_ms()
    end
    return now_s() * 1000
end

local function wall_s()
    if raw_global_auto and type(raw_global_auto.wall_s) == "function" then
        return raw_global_auto.wall_s()
    end
    local g = rawget(_G, "Auto")
    if type(g) == "table" and type(g.wall_s) == "function" then
        return g.wall_s()
    end
    local v = call("wall_ms")
    if v and v.ms then return v.ms / 1000.0 end
    return now_s()
end

M.now_s = now_s
M.now_ms = now_ms
M.wall_s = wall_s

function M.set_sleep_handler(fn)
    local prev = sleep_handler
    sleep_handler = fn
    return prev
end

function M.base_sleep(sec)
    if sec == nil then return end
    sec = tonumber(sec) or 0
    if sec <= 0 then return end
    local g = rawget(_G, "Auto")
    if g and type(g.sleep) == "function" and g.sleep ~= M.sleep and g.sleep ~= M.base_sleep then
        g.sleep(sec)
        return
    end
    if raw_global_auto and type(raw_global_auto.sleep) == "function" and raw_global_auto.sleep ~= M.sleep and raw_global_auto.sleep ~= M.base_sleep then
        raw_global_auto.sleep(sec)
        return
    end
    call("sleep_ms", { ms = math.floor(sec * 1000) })
end

function M.sleep(sec)
    if sec == nil then return end
    sec = tonumber(sec) or 0
    if sec <= 0 then return end
    if sleep_handler ~= nil then
        sleep_handler(sec)
        return
    end
    M.base_sleep(sec)
end

function M.log(level, msg, extra)
    if msg == nil then msg, level = level, "info" end
    if level == "warning" then level = "warn" end
    local s = type(msg) == "string" and msg or tostring(msg)
    if extra ~= nil then s = s .. " " .. tostring(extra) end
    if s == "" then return end
    call("log", { msg = s, level = level or "info" })
end

local function noop() end
local log_debug_enabled = rawget(_G, "__LIMBUS_DEBUG_LOGS") ~= false

local log_obj = {
    info = function(msg, ...) M.log("info", msg, ...) end,
    debug = log_debug_enabled and function(msg, ...) M.log("debug", msg, ...) end or noop,
    warning = function(msg, ...) M.log("warn", msg, ...) end,
    warn = function(msg, ...) M.log("warn", msg, ...) end,
    error = function(msg, ...) M.log("error", msg, ...) end,
    exception = function(msg, ...) M.log("error", msg, ...) end,
}
M.log_obj = log_obj

return M
