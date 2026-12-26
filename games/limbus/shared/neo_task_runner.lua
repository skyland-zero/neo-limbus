-- neo_task_runner: adapts blocking AALC Python-style task entry functions to
-- Neo Limbus' cooperative Lua task lifecycle { start(cfg_json), step() }.
--
-- How it stays responsive:
--   * The task entry runs inside a Lua coroutine.
--   * Auto.sleep (and py_runtime.sleep if present) is wrapped so that while a
--     coroutine is running, sleeping is sliced into <=80ms native sleeps and
--     yields back to `step()` once the per-step wall-clock budget (~100ms) is spent.
--   * `step()` also checks cancellation via Auto._rpc and aborts promptly.

local json = require("json")

local M = {}

local function rpc(payload)
    if Auto and Auto._rpc then
        return Auto._rpc(payload)
    end
    return nil
end

local function is_cancelled()
    if not (Auto and Auto._rpc) then return false end
    local ok, rc, s = pcall(Auto._rpc, "cancelled", "{}")
    if ok then
        if type(rc) == "table" then return rc.cancelled == true end
        if type(s) == "string" and s:find('"cancelled":true', 1, true) then return true end
    end
    return false
end

local function now_ms()
    if not (Auto and Auto._rpc) then return 0 end
    local ok, rc, s = pcall(Auto._rpc, "now_ms", "{}")
    if ok then
        if type(rc) == "table" and type(rc.ms) == "number" then return rc.ms end
        if type(s) == "string" and #s > 0 then
            local ok_d, d = pcall(json.decode, s)
            if ok_d and type(d) == "table" and type(d.ms) == "number" then return d.ms end
        end
    end
    return 0
end

local function merge_opts_into_cfg(opts)
    if type(opts) ~= "table" then return end
    -- Ensure `cfg` global exists with AALC-style get_value/set_value.
    if type(cfg) ~= "table" then
        cfg = {}
    end
    if type(cfg.get_value) ~= "function" then
        cfg.get_value = function(k, default)
            local v = rawget(cfg, k)
            if v == nil then return default end
            return v
        end
    end
    if type(cfg.set_value) ~= "function" then
        cfg.set_value = function(k, v)
            rawset(cfg, k, v)
            return true
        end
    end
    if type(cfg.get_value_or_default) ~= "function" then
        cfg.get_value_or_default = cfg.get_value
    end
    for k, v in pairs(opts) do
        if type(k) == "string" and k ~= "_cfg" then
            local existing = rawget(cfg, k)
            local coerced = v
            if type(existing) == "boolean" and type(v) == "string" then
                if v == "true" or v == "True" or v == "1" then
                    coerced = true
                elseif v == "false" or v == "False" or v == "0" then
                    coerced = false
                end
            elseif type(existing) == "number" and type(v) == "string" then
                local nv = tonumber(v)
                if nv ~= nil then coerced = nv end
            end
            pcall(function()
                if type(rawget(cfg, "set_value")) == "function" and rawget(cfg, "_store") ~= nil then
                    cfg:set_value(k, coerced)
                else
                    rawset(cfg, k, coerced)
                end
            end)
            rawset(cfg, k, coerced)
        end
    end
end

local function make_budget_sleep(raw_sleep)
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
            local slice_ms = math.min(rem_ms, 80)
            raw_sleep(slice_ms / 1000)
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

-- resolve_path(mod_tbl, "a.b.c") -> function or nil
local function resolve_one(mod_tbl, path)
    local cur = mod_tbl
    for seg in string.gmatch(path, "[^%.]+") do
        if type(cur) ~= "table" then return nil end
        cur = cur[seg]
    end
    if type(cur) == "function" then return cur end
    return nil
end

-- Supports comma-separated fallback paths, e.g. "foo, tasks.base.foo".
local function resolve_path(mod_tbl, path)
    for cand in string.gmatch(path, "[^,]+") do
        local trimmed = cand:match("^%s*(.-)%s*$")
        local f = resolve_one(mod_tbl, trimmed)
        if f then return f end
    end
    return nil
end

-- make(spec) -> task table { start = fn, step = fn, stop = fn }
-- spec:
--   module: required Lua module table (already require()d by task init.lua)
--   entry: string path inside module (e.g. "script_task_scheme.script_task") OR function
--   extra_modules: optional array of module tables also exposed to entry env (unused by default)
--   build_args: optional function(opts) -> ... positional args for entry
--   pre: optional function(opts) run before entry (e.g. init_game / back_init_menu)
--   post: optional function(opts) run after entry
--   timeout_sec: optional max wall time (default 0 = unlimited)
function M.make(spec)
    local co = nil
    local finished = false
    local state = 0 -- 0 running, 1 done, 2 failed, 3 cancelled
    local started_ms = 0
    local timeout_sec = tonumber(spec.timeout_sec) or 0
    local restore_sleep = nil

    local function runner(opts)
        merge_opts_into_cfg(opts)
        local entry = spec.entry
        if type(entry) == "string" then
            entry = resolve_path(spec.module, entry) or resolve_path(_G, entry)
        end
        if type(entry) ~= "function" then
            error("task entry function not found: " .. tostring(spec.entry), 0)
        end

        -- Install cooperative sleep wrappers for the duration of this run.
        -- (Sleep functions may be called via Auto.sleep or via a helper table.)
        local saved_auto_sleep = Auto and Auto.sleep or nil
        local wrapped = make_budget_sleep(saved_auto_sleep or function(sec)
            rpc({ op = "sleep_ms", ms = math.floor((tonumber(sec) or 0) * 1000) })
        end)
        if Auto then Auto.sleep = wrapped end
        M._active_sleep = wrapped

        local restore = function()
            if Auto and saved_auto_sleep then Auto.sleep = saved_auto_sleep end
            M._active_sleep = nil
            restore_sleep = nil
        end
        restore_sleep = restore

        local ok, err
        if type(spec.pre) == "function" then
            local pok, perr = pcall(spec.pre, opts)
            if not pok then
                restore()
                error(perr, 0)
            end
        end

        if type(spec.build_args) == "function" then
            local args = { pcall(spec.build_args, opts) }
            local aok = table.remove(args, 1)
            if not aok then
                restore()
                error(args[1], 0)
            end
            local call_args = args
            if #args == 1 and type(args[1]) == "table" and args[1].__py_kw == nil then
                call_args = args[1]
            end
            local unpack_fn = (type(table) == "table" and table.unpack) or unpack
            ok, err = pcall(function()
                return entry(unpack_fn(call_args, 1, call_args.n or #call_args))
            end)
        else
            ok, err = pcall(entry)
        end
        restore()
        if not ok then
            if Auto and Auto.log then pcall(Auto.log, "error", "entry threw: " .. tostring(err)) end
            error(err, 0)
        end
        if Auto and Auto.log then pcall(Auto.log, "debug", "entry returned: " .. tostring(err)) end

        if type(spec.post) == "function" then
            spec.post(opts)
        end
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
            local msg = tostring(err)
            if msg:find("__neo_cancelled__", 1, true) or is_cancelled() then
                state = 3
            else
                if Auto and Auto.log then pcall(Auto.log, "error", "task start error: " .. msg) end
                state = 2
            end
            finished = true
        elseif coroutine.status(co) == "dead" then
            if is_cancelled() then state = 3 else state = 1 end
            finished = true
        end
        -- start() contract: 0 = launched; step() reports done/failed/cancelled.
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
            if Auto and Auto.log then pcall(Auto.log, "error", "task timeout") end
            state = 2
            finished = true
            return state
        end
        local ok, err = coroutine.resume(co)
        if not ok then
            if restore_sleep then restore_sleep() end
            local msg = tostring(err)
            if msg:find("__neo_cancelled__", 1, true) or is_cancelled() then
                state = 3
            else
                if Auto and Auto.log then pcall(Auto.log, "error", "task step error: " .. msg) end
                state = 2
            end
            finished = true
        elseif coroutine.status(co) == "dead" then
            if restore_sleep then restore_sleep() end
            if is_cancelled() then state = 3 else state = 1 end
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
