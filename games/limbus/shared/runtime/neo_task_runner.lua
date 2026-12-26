-- neo_task_runner: adapts blocking task entry functions to Neo Limbus'
-- cooperative Lua task lifecycle { start(cfg_json), step(), stop() }.
--
-- The entry runs inside a Lua coroutine; rpc.set_sleep_handler slices sleeps
-- into <=80ms native sleeps and yields back to step() every ~100ms while
-- checking cancellation through the RPC bridge.

local json = require("shared.runtime.json")
local rpc = require("shared.runtime.limbus_auto.rpc")

local unpack_fn = table.unpack or unpack

local M = {}

local function is_cancelled()
    local ok, v = pcall(rpc.call, "cancelled")
    if not ok then
        return tostring(v):find("__neo_cancelled__", 1, true) ~= nil
    end
    if type(v) == "table" then
        return v.cancelled == true
    end
    return false
end

local function now_ms()
    local ok, v = pcall(rpc.call, "now_ms")
    if ok and type(v) == "table" and type(v.ms) == "number" then
        return v.ms
    end
    return 0
end

local function parse_bool_string(v)
    if v == "true" or v == "True" or v == "1" then return true end
    if v == "false" or v == "False" or v == "0" then return false end
    return v
end

local function merge_opts_into_cfg(opts)
    if type(opts) ~= "table" then return end
    local cfg_tbl = rawget(_G, "cfg")
    if type(cfg_tbl) ~= "table" then
        cfg_tbl = {}
        rawset(_G, "cfg", cfg_tbl)
    end
    if type(cfg_tbl.get_value) ~= "function" then
        cfg_tbl.get_value = function(k, default)
            local v = rawget(cfg_tbl, k)
            if v == nil then return default end
            return v
        end
    end
    if type(cfg_tbl.set_value) ~= "function" then
        cfg_tbl.set_value = function(k, v)
            rawset(cfg_tbl, k, v)
            return true
        end
    end
    if type(cfg_tbl.get_value_or_default) ~= "function" then
        cfg_tbl.get_value_or_default = cfg_tbl.get_value
    end
    for k, v in pairs(opts) do
        if type(k) == "string" and k ~= "_cfg" then
            local existing = rawget(cfg_tbl, k)
            local coerced = v
            if type(existing) == "boolean" and type(v) == "string" then
                coerced = parse_bool_string(v)
            elseif type(existing) == "number" and type(v) == "string" then
                local nv = tonumber(v)
                if nv ~= nil then coerced = nv end
            end
            cfg_tbl.set_value(k, coerced)
            rawset(cfg_tbl, k, coerced)
        end
    end
end

local function make_budget_sleep(base_sleep)
    return function(seconds)
        local s = tonumber(seconds) or 0
        if s <= 0 then
            s = 0.02
        end
        local t0 = now_ms()
        local deadline = t0 + s * 1000
        while true do
            local now = now_ms()
            local rem_ms = deadline - now
            if rem_ms <= 0 then break end
            base_sleep(math.min(rem_ms, 80) / 1000)
            if is_cancelled() then
                error("__neo_cancelled__", 0)
            end
            if now_ms() - t0 >= 100 then
                coroutine.yield("tick")
                t0 = now_ms()
            end
        end
    end
end

local function resolve_one(mod_tbl, path)
    local cur = mod_tbl
    for seg in string.gmatch(path, "[^%.]+") do
        if type(cur) ~= "table" then return nil end
        cur = cur[seg]
    end
    if type(cur) == "function" then return cur end
    return nil
end

-- Supports comma-separated fallback paths, e.g. "foo, script_task_scheme.foo".
local function resolve_path(mod_tbl, path)
    for cand in string.gmatch(path, "[^,]+") do
        local trimmed = cand:match("^%s*(.-)%s*$")
        local f = resolve_one(mod_tbl, trimmed)
        if f then return f end
    end
    return nil
end

-- spec: { module, entry (fn or path), build_args, pre, post, timeout_sec }
function M.make(spec)
    local co = nil
    local finished = false
    local state = 0 -- 0 running, 1 done, 2 failed, 3 cancelled
    local started_ms = 0
    local timeout_sec = tonumber(spec.timeout_sec) or 0
    local restore_sleep = nil

    local function log_msg(level, msg)
        pcall(rpc.log, level, msg)
    end

    local function runner(opts)
        merge_opts_into_cfg(opts)
        local g_auto = rawget(_G, "Auto")
        if type(g_auto) == "table" and type(g_auto.sync_settings) == "function" then
            pcall(g_auto.sync_settings)
        end
        local entry = spec.entry
        if type(entry) == "string" then
            entry = resolve_path(spec.module, entry) or resolve_path(_G, entry)
        end
        if type(entry) ~= "function" then
            error("task entry function not found: " .. tostring(spec.entry), 0)
        end

        local prev_handler = rpc.set_sleep_handler(make_budget_sleep(rpc.base_sleep))
        M._active_sleep = true
        local restore = function()
            rpc.set_sleep_handler(prev_handler)
            M._active_sleep = nil
            restore_sleep = nil
        end
        restore_sleep = restore

        if type(spec.pre) == "function" then
            local pok, perr = pcall(spec.pre, opts)
            if not pok then
                restore()
                error(perr, 0)
            end
        end

        local ok, err
        if type(spec.build_args) == "function" then
            local args = { pcall(spec.build_args, opts) }
            local aok = table.remove(args, 1)
            if not aok then
                restore()
                error(args[1], 0)
            end
            local call_args = args
            if #args == 1 and type(args[1]) == "table" then
                call_args = args[1]
            end
            ok, err = pcall(function()
                return entry(unpack_fn(call_args, 1, call_args.n or #call_args))
            end)
        else
            ok, err = pcall(entry)
        end
        restore()
        if not ok then
            log_msg("error", "entry threw: " .. tostring(err))
            error(err, 0)
        end
        log_msg("debug", "entry returned: " .. tostring(err))

        if type(spec.post) == "function" then
            spec.post(opts)
        end
    end

    local function finish_on_error(err, label)
        local msg = tostring(err)
        if msg:find("__neo_cancelled__", 1, true) or is_cancelled() then
            state = 3
        else
            log_msg("error", label .. ": " .. msg)
            state = 2
        end
        finished = true
    end

    local function start(cfg_json)
        local opts = {}
        if type(cfg_json) == "string" and #cfg_json > 0 then
            local ok, decoded = pcall(json.decode, cfg_json)
            if ok and type(decoded) == "table" then opts = decoded end
        elseif type(cfg_json) == "table" then
            opts = cfg_json
        end
        state = 0
        finished = false
        started_ms = now_ms()
        timeout_sec = tonumber(opts.timeout_sec) or timeout_sec
        co = coroutine.create(function() runner(opts) end)
        local ok, err = coroutine.resume(co)
        if not ok then
            finish_on_error(err, "task start error")
        elseif coroutine.status(co) == "dead" then
            state = is_cancelled() and 3 or 1
            finished = true
        end
        return 0
    end

    local function step()
        if finished or not co then return state end
        if is_cancelled() then
            if restore_sleep then restore_sleep() end
            state = 3
            finished = true
            return state
        end
        if timeout_sec > 0 and (now_ms() - started_ms) > timeout_sec * 1000 then
            if restore_sleep then restore_sleep() end
            log_msg("error", "task timeout")
            state = 2
            finished = true
            return state
        end
        local ok, err = coroutine.resume(co)
        if not ok then
            if restore_sleep then restore_sleep() end
            finish_on_error(err, "task step error")
        elseif coroutine.status(co) == "dead" then
            if restore_sleep then restore_sleep() end
            state = is_cancelled() and 3 or 1
            finished = true
        end
        return state
    end

    local function stop()
        if restore_sleep then restore_sleep() end
        finished = true
        state = 3
        co = nil
        return 0
    end

    return { start = start, step = step, stop = stop }
end

return M
