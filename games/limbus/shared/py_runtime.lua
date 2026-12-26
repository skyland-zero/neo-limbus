-- py_runtime.lua: pure-Lua Python semantics helpers for AALC transpiled modules.
-- Lua 5.1 / LuaJIT compatible (no goto, no table.unpack, no bit operators).
-- Pure module: requires nothing and depends on no task modules.

local M = {}

-- Sandbox compatibility: flow_lua's sandbox strips `table.unpack` (LuaJIT has global `unpack`),
-- while `neo_task_runner.lua` calls `table.unpack(args)`. Restore alias for the shared `table` table.
if type(table) == "table" and table.unpack == nil and type(unpack) == "function" then
    rawset(table, "unpack", unpack)
end

local g_unpack = unpack
local g_type = type
M.g_type = type
local g_tostring = tostring
local g_tonumber = tonumber
local m_floor = math.floor
local m_huge = math.huge
local s_sub = string.sub
local s_find = string.find
local s_gsub = string.gsub
local s_match = string.match
local s_byte = string.byte
local s_char = string.char
local s_rep = string.rep
local s_format = string.format

local raw_now_s = nil
if _G and _G.Auto and _G.Auto.now_s then
    raw_now_s = _G.Auto.now_s
end

local function now_s()
    if raw_now_s then return raw_now_s() end
    local g = rawget(_G, "Auto")
    if g and g.now_s then return g.now_s() end
    if os and os.clock then return os.clock() end
    return 0
end
M.now = now_s

local function wall_s()
    local g = rawget(_G, "Auto")
    if g and type(g.wall_s) == "function" then
        local ok, v = pcall(g.wall_s)
        if ok and type(v) == "number" and v > 0 then return v end
    end
    if os and os.time then return os.time() end
    return now_s()
end
M.wall = wall_s

local key_of -- forward declared for set_diff

function M.sleep(sec)
    sec = tonumber(sec) or 0
    if sec <= 0 then return end
    local g = _G and rawget(_G, "Auto")
    if g and g.sleep then g.sleep(sec) return end
    local target = now_s() + sec
    while now_s() < target do end
end

-- Module registry (avoids circular static require edges between task modules).
local _mods = {}
M._mods = _mods

function M.register(name, tbl)
    _mods[name] = tbl
    if _G then
        local reg = rawget(_G, "__AALC_MODS")
        if not reg then reg = {}; rawset(_G, "__AALC_MODS", reg) end
        reg[name] = tbl
    end
    return tbl
end

function M.get_mod(name)
    local m = _mods[name]
    if m ~= nil then return m end
    local reg = _G and rawget(_G, "__AALC_MODS")
    if reg and reg[name] ~= nil then
        _mods[name] = reg[name]
        return reg[name]
    end
    local hook = _G and rawget(_G, "__LIMBUS_LOAD_MOD")
    if hook then
        local ok, res = pcall(hook, name)
        if ok and res ~= nil then
            _mods[name] = res
            return res
        end
    end
    -- Optional non-bundled test loader fallback (uses _G.require by value, never literal require(...) scan).
    local rfn = _G and rawget(_G, "require")
    if type(rfn) == "function" then
        local ok, res = pcall(rfn, name)
        if ok and type(res) == "table" then
            _mods[name] = res
            return res
        end
    end
    return nil
end

function M.lazy(mod_name, field)
    return function(...)
        local m = M.get_mod(mod_name)
        if m == nil then
            local rfn = _G and rawget(_G, "require")
            if type(rfn) == "function" then
                local ok, res = pcall(rfn, mod_name)
                if ok and type(res) == "table" then
                    M.register(mod_name, res)
                    m = res
                end
            end
        end
        if m == nil then return nil end
        local fn = m[field]
        if type(fn) ~= "function" and m.__singleton then
            local sf = m.__singleton[field]
            if type(sf) == "function" then return sf(m.__singleton, ...) end
        end
        if type(fn) ~= "function" then return nil end
        return fn(...)
    end
end

function M.lazy_singleton(mod_name, field)
    local proxy = {}
    setmetatable(proxy, {
        __index = function(_, k)
            local m = M.get_mod(mod_name)
            if m == nil then
                local rfn = _G and rawget(_G, "require")
                if type(rfn) == "function" then
                    local ok, res = pcall(rfn, mod_name)
                    if ok and type(res) == "table" then M.register(mod_name, res); m = res end
                end
            end
            local s = (m and (m[field] or m.__singleton)) or m
            if s == nil then return nil end
            local ok, v = pcall(function() return s[k] end)
            if not ok then return nil end
            if type(v) == "function" then
                return function(first, ...)
                    if first == proxy then return v(s, ...) end
                    if first == nil then return v(s, ...) end
                    return v(s, first, ...)
                end
            end
            return v
        end,
        __newindex = function(_, k, val)
            local m = M.get_mod(mod_name)
            local s = (m and m[field]) or m
            if s ~= nil then s[k] = val end
        end,
    })
    return proxy
end

function M.zip(...)
    local nargs = select("#", ...)
    if nargs == 0 then return {} end
    local lists = {}
    local n = m_huge
    for i = 1, nargs do
        local l = M.iter_list(select(i, ...))
        lists[i] = l
        if #l < n then n = #l end
    end
    if n == m_huge then return {} end
    local out = {}
    for i = 1, n do
        local row = {}
        for j = 1, nargs do row[j] = lists[j][i] end
        row.n = nargs
        out[i] = setmetatable(row, M.tuple_mt)
    end
    return out
end

function M.enumerate(v, start)
    local lv = M.iter_list(v)
    local s = start ~= nil and M.int(start) or 0
    local out = {}
    for i = 1, #lv do out[i] = M.tup(s + i - 1, lv[i]) end
    return out
end

function M.dict_from_iter(pairs_list)
    local d = M.dict()
    for _, p in ipairs(M.iter_list(pairs_list)) do
        M.setsub(d, M.sub(p, 0), M.sub(p, 1))
    end
    return d
end

function M.set_diff(a, b)
    local out = M.set()
    for _, v in ipairs(M.iter_list(a)) do
        if not M.in_(v, b) then
            local ek, is_t = key_of(v)
            out[ek] = true
            if is_t then out.__kt = out.__kt or {}; out.__kt[ek] = v end
        end
    end
    return out
end

-- Metatables / type tags.
local dict_mt = { __pytype = "dict" }
local set_mt = { __pytype = "set" }
local tuple_mt = { __pytype = "tuple" }
local pack_mt = { __pytype = "pack" }
local enum_member_mt = { __pytype = "enum" }
local dt_mt = { __pytype = "datetime" }
local re_match_mt = { __pytype = "re_match" }

dt_mt.__lt = function(a, b) return a.ts < b.ts end
dt_mt.__le = function(a, b) return a.ts <= b.ts end

M.dict_mt = dict_mt
M.set_mt = set_mt
M.tuple_mt = tuple_mt
M.re_match_mt = re_match_mt

function M.pack(...)
    local t = { ... }
    t.n = select("#", ...)
    return setmetatable(t, pack_mt)
end

function M.unpack(t, i, j)
    if t == nil then return end
    i = i or 1
    j = j or t.n or #t
    if j < i then return end
    return g_unpack(t, i, j)
end

function M.is_pack(t)
    return getmetatable(t) == pack_mt
end

function M.is_kw(v)
    return g_type(v) == "table" and v.__py_kw == true
end

function M.truthy(v)
    if v == nil or v == false then return false end
    if v == true then return true end
    if g_type(v) == "number" then return v ~= 0 end
    if g_type(v) == "string" then return v ~= "" end
    if g_type(v) == "table" then
        local mt = getmetatable(v)
        if mt == dict_mt or mt == set_mt or mt == tuple_mt or mt == pack_mt or (mt and (mt.__pytype == "tuple" or mt.__pytype == "dict")) then
            if mt == tuple_mt or mt == pack_mt or (mt and mt.__pytype == "tuple") then
                if v.n ~= nil then return v.n > 0 end
                return #v > 0
            end
            for k in pairs(v) do
                if k ~= "__kt" and k ~= "__order" and k ~= "n" then return true end
            end
            return false
        end
        if mt and mt.__cls then return true end
        if mt == enum_member_mt or mt == dt_mt then return true end
        return next(v) ~= nil
    end
    return true
end

function M.and_(a, fb)
    if M.truthy(a) then return fb() end
    return a
end

function M.or_(a, fb)
    if M.truthy(a) then return a end
    return fb()
end

function M.not_(a)
    return not M.truthy(a)
end

function M.ternary(cond, fa, fb)
    if M.truthy(cond) then return fa() end
    return fb()
end

function M.eq(a, b)
    if a == b then return true end
    local ta, tb = g_type(a), g_type(b)
    if (ta == "boolean" and tb == "number") then return (a and 1 or 0) == b end
    if (ta == "number" and tb == "boolean") then return a == (b and 1 or 0) end
    if ta ~= "table" or tb ~= "table" then return false end
    local ma, mb = getmetatable(a), getmetatable(b)
    -- Class instances and special objects compare by identity (like Python default).
    if (ma and (ma.__cls or ma == dt_mt or ma == re_match_mt)) or
       (mb and (mb.__cls or mb == dt_mt or mb == re_match_mt)) then
        return false
    end
    if ma == enum_member_mt or mb == enum_member_mt then return a == b end
    local function is_meta_key(k) return k == "__kt" or k == "__order" or k == "n" end
    local function deq(x, y)
        if x == y then return true end
        local tx, ty = g_type(x), g_type(y)
        if (tx == "boolean" and ty == "number") then return (x and 1 or 0) == y end
        if (tx == "number" and ty == "boolean") then return x == (y and 1 or 0) end
        if tx ~= "table" or ty ~= "table" then return false end
        local mx, my = getmetatable(x), getmetatable(y)
        if (mx and (mx.__cls or mx == dt_mt)) or (my and (my.__cls or my == dt_mt)) then return false end
        if mx == enum_member_mt or my == enum_member_mt then return false end
        local is_x_tup = (mx == tuple_mt or (mx and mx.__pytype == "tuple"))
        local is_y_tup = (my == tuple_mt or (my and my.__pytype == "tuple"))
        if is_x_tup ~= is_y_tup then return false end
        if is_x_tup then
            local nx, ny = x.n or #x, y.n or #y
            if nx ~= ny then return false end
            for i = 1, nx do
                if not deq(x[i], y[i]) then return false end
            end
            return true
        end
        local kx, ky = 0, 0
        for k, v in pairs(x) do
            if not is_meta_key(k) then
                kx = kx + 1
                if y[k] == nil then return false end
                if not deq(v, y[k]) then return false end
            end
        end
        for k in pairs(y) do
            if not is_meta_key(k) then ky = ky + 1 end
        end
        return kx == ky
    end
    return deq(a, b)
end

function M.is_(a, b)
    return a == b
end

function M.num(v)
    if g_type(v) == "number" then return v end
    if v == true then return 1 end
    if v == false or v == nil then return 0 end
    if g_type(v) == "string" then
        local n = g_tonumber(v)
        if n then return n end
        local s = s_match(v, "^%-?%d+%.?%d*") or s_match(v, "%-?%d+")
        if s then return g_tonumber(s) or 0 end
    end
    return 0
end

function M.int(v)
    if g_type(v) == "string" then
        local s = v:gsub("^%s+", ""):gsub("%s+$", "")
        local n = s_match(s, "^([%+%-]?%d+)$")
        if not n then
            error("ValueError: invalid literal for int() with base 10: '" .. v .. "'", 0)
        end
        return g_tonumber(n)
    end
    if v == nil then
        error("TypeError: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'", 0)
    end
    local n = M.num(v)
    if n ~= n then return 0 end
    if n >= 0 then return m_floor(n) end
    return math.ceil(n)
end

function M.float(v)
    if v == "inf" or v == "+inf" or v == "Infinity" then return m_huge end
    if v == "-inf" or v == "-Infinity" then return -m_huge end
    return M.num(v)
end

function M.str(v)
    if v == nil then return "None" end
    if v == true then return "True" end
    if v == false then return "False" end
    if g_type(v) == "number" then
        if v == m_huge then return "inf" end
        if v == -m_huge then return "-inf" end
        if m_floor(v) == v and math.abs(v) < 1e15 then return s_format("%.0f", v) end
        return g_tostring(v)
    end
    if g_type(v) == "table" then
        local mt = getmetatable(v)
        if mt == enum_member_mt and v.__cls_name then
            return v.__cls_name .. "." .. tostring(v.__name)
        end
        if v.__cls_name then return "<" .. v.__cls_name .. ">" end
        local ok, parts = pcall(function()
            local p = {}
            local n = #v
            if n > 0 then
                for i = 1, math.min(n, 20) do p[#p + 1] = M.str(v[i]) end
                return "[" .. table.concat(p, ", ") .. "]"
            end
            return nil
        end)
        if ok and parts then return parts end
        return g_tostring(v)
    end
    return g_tostring(v)
end

function M.add(a, b)
    local ta, tb = g_type(a), g_type(b)
    if ta == "string" or tb == "string" then
        return M.str(a) .. M.str(b)
    end
    if ta == "table" and tb == "table" then
        local ma, mb = getmetatable(a), getmetatable(b)
        if ma == set_mt and mb == set_mt then return M.sunion(a, b) end
        -- List / tuple concatenation (only for array-like tables, not class instances).
        if not (ma and ma.__cls) and not (mb and mb.__cls) and ma ~= dt_mt then
            local out = {}
            local i = 1
            for j = 1, #a do out[i] = a[j]; i = i + 1 end
            for j = 1, #b do out[i] = b[j]; i = i + 1 end
            return out
        end
    end
    if a == nil or b == nil then
        if a == nil and b == nil then return 0 end
        return M.num(a or b)
    end
    return M.num(a) + M.num(b)
end

function M.minus(a, b)
    if g_type(a) == "table" and getmetatable(a) == dt_mt then
        local bs = (g_type(b) == "table" and (b.ts or b.secs)) or M.num(b)
        local diff = a.ts - bs
        return setmetatable({ ts = diff, secs = diff }, dt_mt)
    end
    if getmetatable(a) == set_mt and getmetatable(b) == set_mt then
        local out = M.set()
        for k in pairs(a) do
            if k ~= "__kt" and b[k] == nil then
                out[k] = true
                if a.__kt and a.__kt[k] ~= nil then out.__kt = out.__kt or {}; out.__kt[k] = a.__kt[k] end
            end
        end
        return out
    end
    return M.num(a) - M.num(b)
end

function M.mul(a, b)
    if g_type(a) == "string" and g_type(b) == "number" then
        return s_rep(a, math.max(0, m_floor(b)))
    end
    if g_type(b) == "string" and g_type(a) == "number" then
        return s_rep(b, math.max(0, m_floor(a)))
    end
    if g_type(a) == "table" and g_type(b) == "number" and not (getmetatable(a) and getmetatable(a).__cls) then
        local out = {}
        local n = math.max(0, m_floor(b))
        for _ = 1, n do
            for j = 1, #a do out[#out + 1] = a[j] end
        end
        return out
    end
    return M.num(a) * M.num(b)
end

function M.mod(a, b)
    local x, y = M.num(a), M.num(b)
    if y == 0 then return 0 end
    return x - m_floor(x / y) * y
end

function M.fdiv(a, b)
    local y = M.num(b)
    if y == 0 then return 0 end
    return m_floor(M.num(a) / y)
end

local function cmp_vals(a, b)
    if g_type(a) == "table" then a = a.value or a.ts or a.weight or 0 end
    if g_type(b) == "table" then b = b.value or b.ts or b.weight or 0 end
    return a, b
end
function M.lt(a, b)
    a, b = cmp_vals(a, b)
    if a == nil or b == nil then return false end
    return a < b
end
function M.le(a, b)
    a, b = cmp_vals(a, b)
    if a == nil or b == nil then return false end
    return a <= b
end
function M.gt(a, b)
    a, b = cmp_vals(a, b)
    if a == nil or b == nil then return false end
    return a > b
end
function M.ge(a, b)
    a, b = cmp_vals(a, b)
    if a == nil or b == nil then return false end
    return a >= b
end

-- Tuple key support for dict keys like (node_x, node_y).
function M.tup(...)
    local t = { ... }
    t.n = select("#", ...)
    return setmetatable(t, tuple_mt)
end

local function is_tuple_tbl(k)
    local mt = g_type(k) == "table" and getmetatable(k) or nil
    return mt == tuple_mt or (mt and mt.__pytype == "tuple")
end

local function tkey(k)
    local t = g_type(k)
    if t == "number" or t == "string" then return "k:" .. g_tostring(k) end
    if t == "boolean" then return k and "k:true" or "k:false" end
    if t == "table" then
        if is_tuple_tbl(k) then
            local parts = {}
            local n = k.n or #k
            for i = 1, n do parts[i] = tkey(k[i]) end
            return "T(" .. table.concat(parts, ",") .. ")"
        end
        return "O:" .. g_tostring(k)
    end
    return "X:" .. g_tostring(k)
end

key_of = function(k)
    if is_tuple_tbl(k) then
        return tkey(k), true
    end
    return k, false
end
M._key_of = key_of

local function is_plain_array(t)
    local mt = getmetatable(t)
    if mt == dict_mt or mt == set_mt then return false end
    if mt and mt.__cls then return false end
    if mt == dt_mt or mt == re_match_mt or mt == enum_member_mt then return false end
    return true
end
M.is_plain_array = is_plain_array

dict_mt.__index = function(self, k)
    if k == "get" then
        return function(key, default)
            local v = M.sub(self, key)
            if v == nil then return default end
            return v
        end
    elseif k == "keys" then
        return function() return M.keys(self) end
    elseif k == "values" then
        return function() return M.values(self) end
    elseif k == "items" then
        return function() return M.items(self) end
    elseif k == "copy" then
        return function() return M.copy(self) end
    elseif k == "pop" then
        return function(key, default) return M.mcall(self, "pop", M.pack(key, default)) end
    end
    return nil
end

function M.dict(init_tbl)
    local t = setmetatable({ __order = {} }, dict_mt)
    if init_tbl then
        if getmetatable(init_tbl) == dict_mt then
            for _, ek in ipairs(init_tbl.__order or {}) do
                local orig = (init_tbl.__kt and init_tbl.__kt[ek] ~= nil) and init_tbl.__kt[ek] or ek
                M.setsub(t, orig, init_tbl[ek])
            end
            return t
        end
        if #init_tbl > 0 and g_type(init_tbl[1]) == "table" then
            for _, p in ipairs(init_tbl) do
                M.setsub(t, M.sub(p, 0), M.sub(p, 1))
            end
            return t
        end
        for k, v in pairs(init_tbl) do
            if k ~= "__kt" and k ~= "__order" then M.setsub(t, k, v) end
        end
    end
    return t
end
M.dict_mt_ctor = M.dict

function M.sub(t, k)
    if t == nil then
        error("TypeError: 'NoneType' object is not subscriptable", 0)
    end
    local tt = g_type(t)
    if tt == "string" then
        if g_type(k) ~= "number" then
            error("TypeError: string indices must be integers", 0)
        end
        local idx = k >= 0 and (k + 1) or (#t + k + 1)
        if idx < 1 or idx > #t then
            error("IndexError: string index out of range", 0)
        end
        return s_sub(t, idx, idx)
    end
    if tt ~= "table" then
        error("TypeError: object is not subscriptable", 0)
    end
    local mt = getmetatable(t)
    if mt == dict_mt then
        local ek = key_of(k)
        return t[ek]
    end
    if mt == set_mt then
        return t[key_of(k)] and true or nil
    end
    if mt == tuple_mt or (mt and mt.__pytype == "tuple") then
        if g_type(k) ~= "number" then return t[k] end
        local n = t.n or #t
        local idx = k >= 0 and (k + 1) or (n + k + 1)
        if idx < 1 or idx > n then
            error("IndexError: tuple index out of range", 0)
        end
        return t[idx]
    end
    if g_type(k) == "number" then
        if mt == nil and (t.__order == nil) then
            local n = #t
            local idx = k >= 0 and (k + 1) or (n + k + 1)
            if idx < 1 or idx > n then
                error("IndexError: list index out of range", 0)
            end
            return t[idx]
        end
        local idx = k >= 0 and (k + 1) or (#t + k + 1)
        return t[idx]
    end
    return t[k]
end

function M.setsub(t, k, v)
    if t == nil or g_type(t) ~= "table" then return end
    local mt = getmetatable(t)
    if mt == dict_mt then
        local ek, is_s = key_of(k)
        local ord = rawget(t, "__order")
        if not ord then ord = {}; rawset(t, "__order", ord) end
        if v == nil then
            if rawget(t, ek) ~= nil then
                for i = 1, #ord do
                    if ord[i] == ek then table.remove(ord, i); break end
                end
            end
            rawset(t, ek, nil)
            if rawget(t, "__kt") then rawget(t, "__kt")[ek] = nil end
        else
            if rawget(t, ek) == nil then
                ord[#ord + 1] = ek
            end
            rawset(t, ek, v)
            if is_s then
                local kt = rawget(t, "__kt")
                if not kt then kt = {}; rawset(t, "__kt", kt) end
                kt[ek] = k
            end
        end
        return
    end
    if mt == set_mt then
        local ek, is_s = key_of(k)
        rawset(t, ek, v)
        if is_s then
            local kt = rawget(t, "__kt")
            if not kt then kt = {}; rawset(t, "__kt", kt) end
            kt[ek] = k
        end
        return
    end
    if g_type(k) == "number" then
        local idx = k >= 0 and (k + 1) or (#t + k + 1)
        t[idx] = v
    else
        t[k] = v
    end
end

function M.slice(t, a, b)
    if t == nil then return nil end
    local n = g_type(t) == "string" and #t or #t
    local function norm(x, default)
        if x == nil then return default end
        x = M.int(x)
        if x < 0 then x = n + x end
        if x < 0 then x = 0 end
        if x > n then x = n end
        return x
    end
    local i = norm(a, 0)
    local j = norm(b, n)
    if j < i then j = i end
    if g_type(t) == "string" then
        if j == i then return "" end
        return s_sub(t, i + 1, j)
    end
    local out = {}
    for k = i + 1, j do out[#out + 1] = t[k] end
    return out
end

local function deep_eq_list_item(a, b)
    return M.eq(a, b)
end

function M.in_(item, container)
    if container == nil then return false end
    if g_type(container) == "string" then
        if g_type(item) ~= "string" or item == "" then return item == "" end
        return s_find(container, item, 1, true) ~= nil
    end
    if g_type(container) ~= "table" then return false end
    local mt = getmetatable(container)
    if mt == dict_mt or mt == set_mt then
        local ek = key_of(item)
        return container[ek] ~= nil
    end
    if container.__re_match or mt == re_match_mt then return false end
    if #container > 0 or next(container) == nil then
        for i = 1, #container do
            if deep_eq_list_item(container[i], item) then return true end
        end
        return false
    end
    -- Plain map table
    local ek = key_of(item)
    return container[ek] ~= nil
end

function M.len(v)
    if v == nil then return 0 end
    local tv = g_type(v)
    if tv == "string" then return #v end
    if tv ~= "table" then return 0 end
    local mt = getmetatable(v)
    if mt == dict_mt then
        local ord = rawget(v, "__order")
        if ord then return #ord end
        local n = 0
        for k in pairs(v) do
            if k ~= "__kt" and k ~= "__order" then n = n + 1 end
        end
        return n
    end
    if mt == set_mt then
        local n = 0
        for k in pairs(v) do
            if k ~= "__kt" and k ~= "__order" then n = n + 1 end
        end
        return n
    end
    if mt == tuple_mt or (mt and mt.__pytype == "tuple") then
        if v.n ~= nil then return v.n end
        return #v
    end
    if mt == pack_mt then return v.n or #v end
    if #v > 0 then return #v end
    local n = 0
    for k in pairs(v) do
        if k ~= "__kt" and k ~= "__order" and not (g_type(k) == "string" and s_sub(k, 1, 2) == "__") then n = n + 1 end
    end
    return n
end

function M.arr(v)
    if g_type(v) == "table" then return v end
    return {}
end

local function collect_keys(d)
    local out = {}
    local mt = getmetatable(d)
    local kt = rawget(d, "__kt")
    if mt == dict_mt and rawget(d, "__order") then
        for _, ek in ipairs(rawget(d, "__order")) do
            if rawget(d, ek) ~= nil then
                out[#out + 1] = (kt and kt[ek] ~= nil) and kt[ek] or ek
            end
        end
        return out
    end
    for k in pairs(d) do
        if k ~= "__kt" and k ~= "__order" then
            if kt and kt[k] ~= nil then
                out[#out + 1] = kt[k]
            else
                out[#out + 1] = k
            end
        end
    end
    return out
end

local function is_map_like(t)
    if g_type(t) ~= "table" then return false end
    local mt = getmetatable(t)
    if mt == dict_mt then return true end
    if mt == set_mt then return false end
    if mt and mt.__cls then return false end
    if #t > 0 then return false end
    for k in pairs(t) do
        if k ~= "__kt" and k ~= "__order" and not (g_type(k) == "string" and s_sub(k, 1, 2) == "__") then
            return true
        end
    end
    return false
end
M.is_map_like = is_map_like

function M.keys(d)
    if g_type(d) ~= "table" then return {} end
    return collect_keys(d)
end

function M.values(d)
    if g_type(d) ~= "table" then return {} end
    local mt = getmetatable(d)
    if mt == set_mt then return collect_keys(d) end
    local out = {}
    if mt == dict_mt and rawget(d, "__order") then
        for _, ek in ipairs(rawget(d, "__order")) do
            local val = rawget(d, ek)
            if val ~= nil then out[#out + 1] = val end
        end
        return out
    end
    for k in pairs(d) do
        if k ~= "__kt" and k ~= "__order" then
            out[#out + 1] = d[k]
        end
    end
    return out
end

function M.items(d)
    if g_type(d) ~= "table" then return {} end
    local out = {}
    local mt = getmetatable(d)
    local kt = rawget(d, "__kt")
    if mt == dict_mt and rawget(d, "__order") then
        for _, ek in ipairs(rawget(d, "__order")) do
            local val = rawget(d, ek)
            if val ~= nil then
                local orig = (kt and kt[ek] ~= nil) and kt[ek] or ek
                out[#out + 1] = M.tup(orig, val)
            end
        end
        return out
    end
    for k in pairs(d) do
        if k ~= "__kt" and k ~= "__order" then
            local orig = (kt and kt[k] ~= nil) and kt[k] or k
            out[#out + 1] = M.tup(orig, d[k])
        end
    end
    return out
end

function M.iter_list(v)
    if v == nil then return {} end
    local tv = g_type(v)
    if tv == "string" then
        local out = {}
        for i = 1, #v do out[i] = s_sub(v, i, i) end
        return out
    end
    if tv ~= "table" then return {} end
    if is_map_like(v) or getmetatable(v) == set_mt then
        return collect_keys(v)
    end
    if #v > 0 then
        local out = {}
        for i = 1, #v do out[i] = v[i] end
        return out
    end
    -- Empty plain array (or map without __kt handled above).
    local mt = getmetatable(v)
    if mt == dict_mt then return collect_keys(v) end
    return {}
end

function M.is_list(v)
    if g_type(v) ~= "table" or not is_plain_array(v) then return false end
    local mt = getmetatable(v)
    if mt == tuple_mt or mt == pack_mt then return false end
    if mt and mt.__pytype == "tuple" then return false end
    return true
end

function M.is_tuple(v)
    if g_type(v) ~= "table" then return false end
    local mt = getmetatable(v)
    return mt == tuple_mt or (mt and mt.__pytype == "tuple") or is_plain_array(v)
end

function M.dict_items_iter(d)
    return M.items(d)
end

-- Shallow copy matching Python list.copy() / dict.copy() / set.copy().
function M.copy(t)
    if g_type(t) ~= "table" then return t end
    local mt = getmetatable(t)
    if mt == dict_mt then
        local out = M.dict()
        local kt = rawget(t, "__kt")
        local ord = rawget(t, "__order")
        if ord then
            for _, ek in ipairs(ord) do
                local val = rawget(t, ek)
                if val ~= nil then
                    local orig = (kt and kt[ek] ~= nil) and kt[ek] or ek
                    M.setsub(out, orig, val)
                end
            end
        else
            for k, v in pairs(t) do
                if k ~= "__kt" and k ~= "__order" then
                    local orig = (kt and kt[k] ~= nil) and kt[k] or k
                    M.setsub(out, orig, v)
                end
            end
        end
        return out
    end
    if mt == set_mt then
        return M.set(collect_keys(t))
    end
    local out = {}
    for k, v in pairs(t) do
        out[k] = v
    end
    if mt then setmetatable(out, mt) end
    return out
end

local function deep_copy(t, seen)
    if g_type(t) ~= "table" then return t end
    local mt = getmetatable(t)
    if mt and mt.__cls then
        -- Keep model config objects plain-copied if needed.
    end
    seen = seen or {}
    if seen[t] then return seen[t] end
    local out = {}
    seen[t] = out
    for k, v in pairs(t) do
        if k ~= "__kt" or true then out[deep_copy(k, seen)] = deep_copy(v, seen) end
    end
    if mt == dict_mt then setmetatable(out, dict_mt)
    elseif mt == tuple_mt then setmetatable(out, tuple_mt)
    elseif mt then setmetatable(out, mt) end
    return out
end
M.deepcopy = deep_copy

-- Sets -----------------------------------------------------------------------

function M.set(init)
    local s = setmetatable({}, set_mt)
    if init ~= nil then
        for _, v in ipairs(M.iter_list(init)) do
            local ek, is_t = key_of(v)
            s[ek] = true
            if is_t then s.__kt = s.__kt or {}; s.__kt[ek] = v end
        end
    end
    return s
end

function M.sunion(a, b)
    return M._sunion(a, b)
end

function M._sunion(a, b)
    local s = M.set(a)
    for _, v in ipairs(M.iter_list(b)) do
        local ek, is_t = key_of(v)
        s[ek] = true
        if is_t then s.__kt = s.__kt or {}; s.__kt[ek] = v end
    end
    return s
end

function M.sinter(a, b)
    local s = M.set()
    for k in pairs(a or {}) do
        if k ~= "__kt" and b and b[k] then
            s[k] = true
            if a.__kt and a.__kt[k] ~= nil then s.__kt = s.__kt or {}; s.__kt[k] = a.__kt[k] end
        end
    end
    return s
end

-- Sorting --------------------------------------------------------------------

local function key_lt(a, b)
    local ta, tb = g_type(a), g_type(b)
    if ta == "table" and tb == "table" then
        local na = a.n or #a
        local nb = b.n or #b
        local n = math.max(na, nb)
        for i = 1, n do
            local x, y = a[i], b[i]
            if i > na and i > nb then return false end
            if i > na then return true end
            if i > nb then return false end
            if x == nil and y == nil then
            elseif x == nil then return true
            elseif y == nil then return false
            elseif not M.eq(x, y) then return key_lt(x, y) end
        end
        return false
    end
    if ta == "boolean" then a = a and 1 or 0; ta = "number" end
    if tb == "boolean" then b = b and 1 or 0; tb = "number" end
    if ta ~= tb then
        if ta == "number" and tb == "string" then return tostring(a) < b end
        if ta == "string" and tb == "number" then return a < tostring(b) end
    end
    if a == nil then return true end
    if b == nil then return false end
    return a < b
end

-- Stable sort matching Python Timsort guarantees.
local function sort_impl(t, key_fn, reverse)
    local n = #t
    local items = {}
    for i = 1, n do items[i] = { v = t[i], k = key_fn and key_fn(t[i]) or t[i], idx = i } end
    table.sort(items, function(a, b)
        if reverse then
            if key_lt(b.k, a.k) then return true end
            if key_lt(a.k, b.k) then return false end
            return a.idx < b.idx
        end
        if key_lt(a.k, b.k) then return true end
        if key_lt(b.k, a.k) then return false end
        return a.idx < b.idx
    end)
    for i = 1, #items do t[i] = items[i].v end
    for i = #items + 1, n do t[i] = nil end
    return t
end

function M.sorted(lst, key_fn, reverse, kw)
    if M.is_kw(key_fn) then kw = key_fn; key_fn = nil end
    if kw then
        if key_fn == nil then key_fn = kw.key end
        if reverse == nil then reverse = kw.reverse end
    end
    local src = lst
    if g_type(src) == "table" and (is_map_like(src) or getmetatable(src) == set_mt) then
        src = M.keys(src)
    end
    local out = {}
    for _, v in ipairs(M.iter_list(src)) do out[#out + 1] = v end
    return sort_impl(out, key_fn, M.truthy(reverse))
end

function M.sort_inplace(lst, key_fn, reverse, kw)
    if M.is_kw(key_fn) then kw = key_fn; key_fn = nil end
    if kw then
        if key_fn == nil then key_fn = kw.key end
        if reverse == nil then reverse = kw.reverse end
    end
    if g_type(lst) == "table" then
        sort_impl(lst, key_fn, M.truthy(reverse))
    end
    return nil
end

-- Heapq ----------------------------------------------------------------------

local function heap_lt(a, b)
    return key_lt(a, b)
end

function M.heappush(heap, item)
    heap[#heap + 1] = item
    local i = #heap
    while i > 1 do
        local p = m_floor(i / 2)
        if heap_lt(heap[i], heap[p]) then
            heap[i], heap[p] = heap[p], heap[i]
            i = p
        else
            break
        end
    end
    return nil
end

function M.heappop(heap)
    local n = #heap
    if n == 0 then return nil end
    local top = heap[1]
    heap[1] = heap[n]
    heap[n] = nil
    n = n - 1
    local i = 1
    while true do
        local l, r = 2 * i, 2 * i + 1
        local smallest = i
        if l <= n and heap_lt(heap[l], heap[smallest]) then smallest = l end
        if r <= n and heap_lt(heap[r], heap[smallest]) then smallest = r end
        if smallest == i then break end
        heap[i], heap[smallest] = heap[smallest], heap[i]
        i = smallest
    end
    return top
end

-- min / max / sum / any / all ------------------------------------------------

local function minmax(is_max, args, kw)
    if args.n == 1 and M.is_kw(args[1]) then kw = args[1]; args.n = 0 end
    local seq, key_fn, default
    if args.n == 1 and g_type(args[1]) == "table" then
        seq = M.iter_list(args[1])
    elseif args.n == 1 and args[1] ~= nil and g_type(args[1]) ~= "number" and g_type(args[1]) ~= "string" then
        seq = M.iter_list(args[1])
    else
        seq = {}
        for i = 1, args.n do seq[i] = args[i] end
    end
    if kw then key_fn = kw.key end
    local default_given = kw ~= nil and kw.default ~= nil
    if #seq == 0 then
        if default_given then return kw.default end
        return nil
    end
    local best = seq[1]
    local best_k = key_fn and key_fn(best) or best
    for i = 2, #seq do
        local k = key_fn and key_fn(seq[i]) or seq[i]
        local better = false
        if is_max then better = key_lt(best_k, k) else better = key_lt(k, best_k) end
        if better then best, best_k = seq[i], k end
    end
    return best
end

function M.min(...) return minmax(false, M.pack(...), nil) end
function M.max(...) return minmax(true, M.pack(...), nil) end
function M.min_kw(kw, ...) return minmax(false, M.pack(...), kw) end
function M.max_kw(kw, ...) return minmax(true, M.pack(...), kw) end

function M.sum(lst)
    local s = 0
    for _, v in ipairs(M.iter_list(lst)) do
        if v == true then s = s + 1 elseif v ~= false and v ~= nil then s = s + M.num(v) end
    end
    return s
end

function M.any(lst)
    if g_type(lst) == "function" then
        while true do
            local ok, v = pcall(lst)
            if not ok or v == nil then return false end
            if M.truthy(v) then return true end
        end
    end
    for _, v in ipairs(M.iter_list(lst)) do
        if M.truthy(v) then return true end
    end
    return false
end

function M.all(lst)
    if g_type(lst) == "function" then
        while true do
            local ok, v = pcall(lst)
            if not ok or v == nil then return true end
            if not M.truthy(v) then return false end
        end
    end
    for _, v in ipairs(M.iter_list(lst)) do
        if not M.truthy(v) then return false end
    end
    return true
end

function M.next(it, default)
    if g_type(it) == "function" then
        local ok, v = pcall(it)
        if ok and v ~= nil then return v end
        return default
    end
    if g_type(it) == "table" then
        local l = M.iter_list(it)
        if #l > 0 then return l[1] end
    end
    return default
end

function M.round(x, n)
    x = M.num(x)
    local f = 10 ^ (n or 0)
    local scaled = x * f
    local fl = m_floor(scaled)
    local frac = scaled - fl
    local r
    if frac < 0.5 then
        r = fl
    elseif frac > 0.5 then
        r = fl + 1
    else
        -- Bankers rounding (round half to even), matching Python 3 round().
        r = (fl % 2 == 0) and fl or (fl + 1)
    end
    return r / f
end

function M.divmod(a, b)
    a, b = M.num(a), M.num(b)
    if b == 0 then return { 0, 0 } end
    local q = m_floor(a / b)
    return { q, a - q * b }
end

function M.abs(x) return math.abs(M.num(x)) end

local _id_map = setmetatable({}, { __mode = "k" })
local _id_counter = 0
function M.id(obj)
    if g_type(obj) ~= "table" then return obj end
    local v = _id_map[obj]
    if not v then
        _id_counter = _id_counter + 1
        v = _id_counter
        _id_map[obj] = v
    end
    return v
end

function M.getattr(obj, name, default)
    if g_type(obj) == "table" then
        local ok, v = pcall(function() return obj[name] end)
        if ok and v ~= nil then return v end
    end
    if default ~= nil then return default end
    return nil
end

function M.isinstance(obj, tname)
    if tname == "TextMatchResult" or tname == "text_match" then
        return g_type(obj) == "table" and obj._is_text_match == true
    end
    if tname == "list" then return M.is_list(obj) end
    if tname == "tuple" then return M.is_tuple(obj) end
    if tname == "str" then return g_type(obj) == "string" end
    if tname == "int" then return g_type(obj) == "number" end
    if tname == "dict" then return g_type(obj) == "table" and getmetatable(obj) == dict_mt end
    return false
end

function M.is_text_match(v)
    return g_type(v) == "table" and v._is_text_match == true
end

-- Function binding / timed call ----------------------------------------------

function M.bind(obj, fn)
    return function(...) return fn(obj, ...) end
end

function M.bind_method(obj, name)
    return function(...)
        local args = M.pack(...)
        local kw = nil
        if args.n > 0 and M.is_kw(args[args.n]) then kw = args[args.n]; args[args.n] = nil; args.n = args.n - 1 end
        local ok_idx, fn = pcall(function() return obj[name] end)
        if ok_idx and type(fn) == "function" then
            local has_kw = false
            if kw ~= nil then
                for k in pairs(kw) do if k ~= "__py_kw" then has_kw = true; break end end
            end
            if has_kw then args[args.n + 1] = kw; args.n = args.n + 1 end
            return fn(obj, M.unpack(args, 1, args.n))
        end
        return M.mcall(obj, name, args, kw)
    end
end

function M.time_call(f, pos, kw)
    local t0 = now_s()
    local r
    if pos ~= nil then
        r = M.call_fn_kw(f, pos, kw)
    else
        r = f()
    end
    return { r, now_s() - t0 }
end

function M.call_fn_kw(fn, pos_pack, kw)
    local args = {}
    local n = pos_pack and (pos_pack.n or #pos_pack) or 0
    for i = 1, n do args[i] = pos_pack[i] end
    if kw ~= nil and next(kw) ~= nil then
        args[n + 1] = kw
        args.__py_kw = true
        local t = setmetatable({}, nil)
        t.__py_kw = true
        for k, v in pairs(kw) do t[k] = v end
        args[n + 1] = t
        return fn(M.unpack(args, 1, n + 1))
    end
    return fn(M.unpack(args, 1, n))
end

function M.staticmethod(cls_tbl, fn)
    local expected_self = function(v)
        if v == cls_tbl then return true end
        local mt = g_type(v) == "table" and getmetatable(v) or nil
        return g_type(mt) == "table" and mt.__cls_table == cls_tbl
    end
    return function(...)
        local a = M.pack(...)
        if a.n > 0 and expected_self(a[1]) then
            return fn(M.unpack(a, 2, a.n))
        end
        return fn(M.unpack(a, 1, a.n))
    end
end

-- Enum -----------------------------------------------------------------------

function M.enum_class(name, spec, order)
    local Row = {}
    local members = {}
    local mt = { __cls = true, __class_name = name, __index = Row }
    for _, k in ipairs(order) do
        local m = setmetatable({ value = spec[k], __name = k, __cls_name = name }, enum_member_mt)
        Row[k] = m
        members[#members + 1] = m
    end
    return setmetatable(Row, {
        __call = function(_, val)
            for _, m in ipairs(members) do
                if m.value == val then return m end
            end
            error("ValueError: invalid " .. name .. " value", 0)
        end,
    })
end

-- Regex helpers (pragmatic Python -> Lua pattern translation) ----------------

local function lua_pat(pat)
    -- Handle specific patterns used by AALC directly via Lua patterns.
    local s = pat
    s = s_gsub(s, "\\D", "%%D")
    s = s_gsub(s, "\\d", "%%d")
    s = s_gsub(s, "\\.", "%%.")
    s = s_gsub(s, "%[%/%/]", "/") -- placeholder safety (rare)
    s = s_gsub(s, "%[/[^%]]*%]", "/") -- any [/...] slash class -> '/'
    s = s_gsub(s, "%$", "$")
    return s
end

local function make_match_obj(full, caps)
    local t = { full }
    for i = 1, #caps do t[#t + 1] = caps[i] end
    return setmetatable(t, re_match_mt)
end

function M.re_match(pat, s)
    if s == nil then return nil end
    s = M.str(s)
    if pat == "\\d+" then
        local m = s_match(s, "^(%d+)")
        if m then return make_match_obj(m, {}) end
        return nil
    end
    if pat == "^(\\d+)%.?[/／]" or pat == "(\\d+)%.?[/／]" then
        local m = s_match(s, "^(%d+)%.?/") or s_match(s, "^(%d+)%.?／")
        if not m then m = s_match(s, "^(%d+)%s*%.?%s*/") or s_match(s, "^(%d+)%s*%.?%s*／") end
        if m then return make_match_obj(m, { m }) end
        return nil
    end
    local lp = lua_pat(pat)
    if s_sub(lp, 1, 1) ~= "^" then lp = "^" .. lp end
    local st, en = s_find(s, lp, 1)
    if not st then return nil end
    local caps = {}
    if pat:find("%(") ~= nil then
        caps = { s_match(s, lp, 1) }
    end
    return make_match_obj(s_sub(s, st, en), caps)
end

function M.re_search(pat, s)
    if s == nil then return nil end
    s = M.str(s)
    if pat == "\\d+" then
        local m = s_match(s, "(%d+)")
        if m then return make_match_obj(m, {}) end
        return nil
    end
    local lp = lua_pat(pat)
    local st, en = s_find(s, lp, 1)
    if not st then return nil end
    local caps = { s_match(s, lp, 1) }
    local has_group = pat:find("%(") ~= nil
    if not has_group then caps = {} end
    return make_match_obj(s_sub(s, st, en), caps)
end

function M.re_fullmatch(pat, s)
    if s == nil then return nil end
    s = M.str(s)
    if pat == "\\d{1,3}" then
        if s_match(s, "^%d+$") and #s >= 1 and #s <= 3 then return make_match_obj(s, {}) end
        return nil
    end
    local inner = lua_pat(pat)
    if s_match(s, "^" .. inner .. "$") == s or s_match(s, "^(" .. inner .. ")$") ~= nil then
        return make_match_obj(s, {})
    end
    return nil
end

function M.re_sub(pat, repl, s)
    s = M.str(s)
    if pat == "\\D" then return (s_gsub(s, "%D", repl)) end
    return (s_gsub(s, lua_pat(pat), repl))
end

-- String helpers -------------------------------------------------------------

local function esc_lua(s)
    return (s_gsub(s, "(%W)", "%%%1"))
end

function M.maketrans(d)
    local out = {}
    for k, v in pairs(d or {}) do
        local b = g_type(k) == "number" and k or s_byte(M.str(k), 1)
        out[b] = v
    end
    return out
end

local str_methods = {}

function str_methods.upper(s) return s:upper() end
function str_methods.lower(s) return s:lower() end
function str_methods.strip(s, chars)
    if chars == nil then return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
    local pat = "[" .. esc_lua(M.str(chars)) .. "]"
    return (s:gsub("^" .. pat .. "+", ""):gsub(pat .. "+$", ""))
end
function str_methods.lstrip(s, chars)
    if chars == nil then return (s:gsub("^%s+", "")) end
    local pat = "[" .. esc_lua(M.str(chars)) .. "]"
    return (s:gsub("^" .. pat .. "+", ""))
end
function str_methods.rstrip(s, chars)
    if chars == nil then return (s:gsub("%s+$", "")) end
    local pat = "[" .. esc_lua(M.str(chars)) .. "]"
    return (s:gsub(pat .. "+$", ""))
end
function str_methods.replace(s, old, new, count)
    if old == nil or old == "" then return s end
    return (s_gsub(s, esc_lua(M.str(old)), function() return new end, count))
end
function str_methods.split(s, sep, maxsplit)
    local out = {}
    if sep == nil then
        for word in s:gmatch("%S+") do out[#out + 1] = word end
        return out
    end
    sep = M.str(sep)
    if sep == "" then
        for i = 1, #s do out[i] = s_sub(s, i, i) end
        return out
    end
    local pos = 1
    local count = 0
    while true do
        local st, en = s_find(s, sep, pos, true)
        if not st or (maxsplit ~= nil and count >= maxsplit) then break end
        out[#out + 1] = s_sub(s, pos, st - 1)
        pos = en + 1
        count = count + 1
    end
    out[#out + 1] = s_sub(s, pos)
    return out
end
function str_methods.startswith(s, prefix, start)
    if prefix == nil then return false end
    local idx = start and (M.int(start) + 1) or 1
    return s_sub(s, idx, idx + #prefix - 1) == prefix
end
function str_methods.endswith(s, suffix, start, endpos)
    if suffix == nil then return false end
    local st = start and (M.int(start) + 1) or 1
    local en = endpos and M.int(endpos) or #s
    if st < 1 then st = 1 end
    if en > #s then en = #s end
    if en - st + 1 < #suffix then return false end
    return s_sub(s, en - #suffix + 1, en) == suffix
end
function str_methods.isdigit(s)
    return #s > 0 and s_match(s, "^%d+$") ~= nil
end
function str_methods.join(s, list)
    local parts = {}
    for _, v in ipairs(M.iter_list(list)) do parts[#parts + 1] = M.str(v) end
    return table.concat(parts, s)
end
function str_methods.count(s, sub)
    if sub == nil or sub == "" then return #s + 1 end
    local n, pos = 0, 1
    while true do
        local st, en = s_find(s, sub, pos, true)
        if not st then break end
        n = n + 1
        pos = en + 1
    end
    return n
end
function str_methods.translate(s, table_map)
    if not table_map then return s end
    local out = {}
    for i = 1, #s do
        local b = s_byte(s, i)
        local rep = table_map[b]
        if rep == nil then out[#out + 1] = s_sub(s, i, i) else out[#out + 1] = rep end
    end
    return table.concat(out)
end

function M.strfmt(spec, v)
    -- Python format spec like :02, :.3f, :.0f
    if spec == nil or spec == "" then return M.str(v) end
    local kind, prec = s_match(spec, "^%%?%.(%d+)f$")
    if prec then return s_format("%." .. prec .. "f", M.num(v)) end
    if s_match(spec, "f$") then
        prec = s_match(spec, "%.(%d+)") or "6"
        return s_format("%." .. prec .. "f", M.num(v))
    end
    local width = s_match(spec, "^0?(%d+)$")
    if width then return s_format("%0" .. width .. "d", M.int(v)) end
    return M.str(v)
end

-- Datetime / time helpers (Asia/Seoul UTC+9, matching AALC utils/utils.py) --

local function epoch_parts(ts)
    local sec = m_floor(ts) + 9 * 3600
    local day_sec = sec % 86400
    local hour = m_floor(day_sec / 3600)
    local minute = m_floor((day_sec % 3600) / 60)
    local second = day_sec % 60
    -- Days since 1970-01-01 (Thursday). Python isoweekday: Mon=1..Sun=7.
    local days = m_floor(sec / 86400)
    local isow = ((days + 3) % 7) + 1
    return isow, hour, minute, second, day_sec
end

local function make_dt(ts)
    local isow, hour, minute, second = epoch_parts(ts)
    local self = { __dt = true, ts = ts, hour = hour, minute = minute, second = second, isow = isow }
    return setmetatable(self, dt_mt)
end

M.datetime = {
    now = function(tz) return make_dt(wall_s()) end,
    fromtimestamp = function(ts, tz) return make_dt(M.num(ts)) end,
}

M.time_mod = {
    time = function() return wall_s() end,
    monotonic = function() return now_s() end,
    sleep = function(s) M.sleep(s) end,
    localtime = function(t) return t or wall_s() end,
    strftime = function(fmt, t)
        local _, h, m, s = epoch_parts(M.num(t))
        local out = M.str(fmt)
        out = out:gsub("%%H", s_format("%02d", h)):gsub("%%M", s_format("%02d", m)):gsub("%%S", s_format("%02d", s))
        return out
    end,
}

M.platform_mod = { system = function() return "Windows" end }
M.os_mod = { system = function(...) return 0 end, path = { join = function(...) return table.concat({ ... }, "/") end, exists = function() return false end } }

function M.get_day_of_week()
    local isow, hour = epoch_parts(wall_s())
    local day = isow
    if hour < 6 and day == 1 then return 7 end
    if hour < 6 then day = day - 1 end
    return day
end

function M.calculate_the_teams()
    local day = M.get_day_of_week()
    if day == 1 or day == 2 then return "1_2" end
    if day == 3 or day == 4 then return "3_4" end
    if day == 5 or day == 6 then return "5_6" end
    return "7"
end

function M.check_hard_mirror_time(last_change)
    if last_change == nil then
        local c = rawget(_G, "cfg")
        last_change = c and c.last_auto_change
    end
    last_change = tonumber(last_change)
    if not last_change or last_change <= 0 then return false end
    local now = wall_s()
    if last_change >= now then return false end
    -- Hard mirror resets Thursdays 05:00 Asia/Seoul (Wednesday 20:00 UTC).
    -- Since Unix epoch 0 is Thursday 00:00 UTC, adding +4h aligns boundaries to Wed 20:00 UTC.
    local week = 7 * 86400
    local period = m_floor((now + 4 * 3600) / week)
    local last_period = m_floor((last_change + 4 * 3600) / week)
    return last_period < period
end

-- Exceptions -----------------------------------------------------------------

function M.is_cancel_err(err)
    if err == nil then return false end
    if g_type(err) == "table" and err.__pyflow then return false end
    local es = g_type(err) == "string" and err or (err.message or g_tostring(err))
    return s_find(es, "__neo_cancelled__", 1, true) ~= nil or s_find(es, "flow lua: cancelled", 1, true) ~= nil
end

function M.exc_match(err, names)
    if err == nil then return false end
    if g_type(err) == "table" and err.__pyflow then return false end
    if M.is_cancel_err(err) then return false end
    local es = g_type(err) == "string" and err or (err.message or g_tostring(err))
    if names == nil or #names == 0 then return true end
    for _, n in ipairs(names) do
        if n == "Exception" or n == "BaseException" or n == "TypeError" or n == "ValueError" or n == "IndexError" or n == "OverflowError" then
            return true
        end
        if s_sub(es, 1, #n) == n or s_find(es, n, 1, true) ~= nil then return true end
    end
    return false
end

-- List / dict / generic method dispatch --------------------------------------

local function call_pack(fn, self_or_nil, args, kw)
    -- args is a pack table
    local n = args.n or #args
    local total = self_or_nil ~= nil and (n + 1) or n
    if kw ~= nil then total = total + 1 end
    local arr = {}
    local idx = 1
    if self_or_nil ~= nil then arr[idx] = self_or_nil; idx = idx + 1 end
    for i = 1, n do arr[idx] = args[i]; idx = idx + 1 end
    if kw ~= nil then arr[idx] = kw end
    return fn(M.unpack(arr, 1, math.max(total, idx)))
end

local img_methods = {}

function img_methods.crop(img, box)
    local x1 = M.num(py_sub_safe(box, 0))
    local y1 = M.num(py_sub_safe(box, 1))
    local x2 = M.num(py_sub_safe(box, 2))
    local y2 = M.num(py_sub_safe(box, 3))
    return { __img = true, crop = { x1, y1, x2, y2 } }
end

-- forward declared helper for box coords (0-based Python indexing)
function py_sub_safe(t, i)
    if g_type(t) ~= "table" then return 0 end
    return t[i + 1] or 0
end

function img_methods.resize(img, size, ...)
    local sc = img.scale or 1.0
    local cur_w = 0
    if img.crop then
        cur_w = M.num(img.crop[3]) - M.num(img.crop[1])
    end
    if g_type(size) == "table" and cur_w > 0 then
        local nw = M.num(size[1] or 0)
        if nw > 0 then sc = nw / cur_w end
    elseif g_type(size) == "table" then
        sc = 2.0
    end
    return { __img = true, crop = img.crop, threshold = img.threshold, invert = img.invert, scale = sc, det_rec = true }
end

function img_methods.convert(img, mode)
    return { __img = true, crop = img.crop, threshold = img.threshold, invert = img.invert }
end

function img_methods.copy(img)
    return { __img = true, crop = img.crop, threshold = img.threshold, invert = img.invert }
end

function M.mcall(t, name, args, kw)
    if args == nil then args = M.pack() elseif getmetatable(args) ~= pack_mt then args = M.pack(M.unpack(args)) end
    if kw == nil and args.n > 0 and M.is_kw(args[args.n]) then
        kw = args[args.n]
        args[args.n] = nil
        args.n = args.n - 1
    end
    local a1 = args[1]
    local a2 = args[2]
    local a3 = args[3]

    if t == nil then return nil end

    if g_type(t) == "string" then
        local f = str_methods[name]
        if f then return f(t, a1, a2, a3) end
        return nil
    end

    if g_type(t) ~= "table" then return nil end

    local mt = getmetatable(t)

    if t.__img then
        if name == "crop" then
            local bx1, by1, bx2, by2 = M.num(M.sub(a1, 0)), M.num(M.sub(a1, 1)), M.num(M.sub(a1, 2)), M.num(M.sub(a1, 3))
            local base = t.crop
            if base then
                bx1, by1, bx2, by2 = base[1] + bx1, base[2] + by1, base[1] + bx2, base[2] + by2
            end
            return setmetatable({ __img = true, crop = { bx1, by1, bx2, by2 }, gray = t.gray }, getmetatable(t))
        end
        local f = img_methods[name]
        if f then return f(t, a1, a2, a3) end
        if name == "size" then
            local c = t.crop
            if c then return { c[3] - c[1], c[4] - c[2] } end
            local mt_self = getmetatable(t)
            if mt_self and mt_self.__index and type(mt_self.__index) == "table" and mt_self.__index.size then
                return mt_self.__index.size
            end
            return { 2560, 1440 }
        end
        return nil
    end

    if mt == dt_mt then
        if name == "timestamp" then return t.ts end
        if name == "total_seconds" then return t.secs end
        if name == "replace" then
            local ts = t.ts
            local _, h, m, s, day_sec = epoch_parts(ts)
            local new_h = kw and kw.hour or a1 or h
            local new_m = kw and kw.minute or (a1 ~= nil and a2 or m)
            local new_s = kw and kw.second or (a1 ~= nil and a3 or s)
            local base = ts - day_sec + new_h * 3600 + new_m * 60 + new_s
            return make_dt(base)
        end
        return nil
    end

    if mt and (mt.__cls or mt.__cls_table) then
        local ok_i, fn = pcall(function() return t[name] end)
        if not ok_i then return nil end
        if g_type(fn) == "function" then
            local has_kw = false
            if kw ~= nil then
                for k, _ in pairs(kw) do if k ~= "__py_kw" then has_kw = true; break end end
            end
            if has_kw then
                args[args.n + 1] = kw
                args.n = args.n + 1
            end
            return fn(t, M.unpack(args, 1, args.n))
        end
        return nil
    end

    -- re match object
    if mt == re_match_mt then
        if name == "group" then
            local idx = (a1 == nil or a1 == 0) and 1 or (M.int(a1) + 1)
            return t[idx]
        end
        if name == "keys" or name == "values" or name == "items" then
            return M[name](t)
        end
        return nil
    end

    -- Sets
    if mt == set_mt then
        if name == "add" then
            local ek, is_t = key_of(a1)
            t[ek] = true
            if is_t then t.__kt = t.__kt or {}; t.__kt[ek] = a1 end
            return nil
        elseif name == "discard" or name == "remove" then
            t[key_of(a1)] = nil
            if t.__kt then t.__kt[key_of(a1)] = nil end
            return nil
        elseif name == "pop" then
            local k = nil
            for cand in pairs(t) do
                if cand ~= "__kt" and cand ~= "__order" then k = cand; break end
            end
            if k == nil then return nil end
            local kt = rawget(t, "__kt")
            local v = (kt and kt[k] ~= nil) and kt[k] or k
            rawset(t, k, nil)
            if kt then kt[k] = nil end
            return v
        elseif name == "copy" then
            return M.set(M.iter_list(t))
        end
        return nil
    end

    -- Image crop sub-table helper for .size on __img handled above.

    -- Plain table (list or dict)
    if name == "append" then
        t[#t + 1] = a1
        return nil
    elseif name == "extend" then
        for _, v in ipairs(M.iter_list(a1)) do t[#t + 1] = v end
        return nil
    elseif name == "insert" then
        local pos = a1
        if pos == nil then pos = #t end
        pos = M.int(pos) + 1
        if pos < 1 then pos = 1 end
        if pos > #t + 1 then pos = #t + 1 end
        table.insert(t, pos, a2)
        return nil
    elseif name == "pop" then
        local mt_d = getmetatable(t)
        if mt_d == dict_mt then
            local ek = key_of(a1)
            local v = t[ek]
            if v == nil then v = a2 end
            t[ek] = nil
            if t.__kt then t.__kt[ek] = nil end
            return v
        end
        local n = #t
        local idx = (a1 == nil) and n or (M.int(a1) >= 0 and (M.int(a1) + 1) or (n + M.int(a1) + 1))
        if idx < 1 or idx > n then return nil end
        return table.remove(t, idx)
    elseif name == "remove" then
        for i = 1, #t do
            if M.eq(t[i], a1) then table.remove(t, i); break end
        end
        return nil
    elseif name == "index" then
        for i = 1, #t do
            if M.eq(t[i], a1) then return i - 1 end
        end
        error("ValueError: list.index(x): x not in list", 0)
    elseif name == "count" then
        local c = 0
        for i = 1, #t do if M.eq(t[i], a1) then c = c + 1 end end
        return c
    elseif name == "sort" then
        return M.sort_inplace(t, kw and kw.key, kw and kw.reverse, nil)
    elseif name == "reverse" then
        local n = #t
        for i = 1, m_floor(n / 2) do t[i], t[n - i + 1] = t[n - i + 1], t[i] end
        return nil
    elseif name == "copy" then
        return M.copy(t)
    elseif name == "clear" then
        for k in pairs(t) do t[k] = nil end
        return nil
    elseif name == "get" then
        local v = M.sub(t, a1)
        if v == nil then return a2 end
        return v
    elseif name == "keys" then
        return M.keys(t)
    elseif name == "values" then
        return M.values(t)
    elseif name == "items" then
        return M.items(t)
    elseif name == "update" then
        if g_type(a1) == "table" then
            if getmetatable(a1) == dict_mt and rawget(a1, "__order") then
                local kt = rawget(a1, "__kt")
                for _, ek in ipairs(rawget(a1, "__order")) do
                    local val = rawget(a1, ek)
                    if val ~= nil then
                        local orig = (kt and kt[ek] ~= nil) and kt[ek] or ek
                        M.setsub(t, orig, val)
                    end
                end
            else
                local kt = rawget(a1, "__kt")
                for k, v in pairs(a1) do
                    if k ~= "__kt" and k ~= "__order" then
                        local orig = (kt and kt[k] ~= nil) and kt[k] or k
                        M.setsub(t, orig, v)
                    end
                end
            end
        end
        return nil
    elseif name == "model_copy" then
        return deep_copy(t)
    elseif name == "add" then
        t[a1] = true
        return nil
    end

    -- Function field on plain table (cfg / module / theme_list helpers).
    if name == "get_value" or name == "set_value" or name == "rotate_team_queue" or name == "normalize_and_sync_team_state" then
        return M.cfg_mcall(t, name, args, kw)
    end
    local fn = t[name]
    if g_type(fn) == "function" then
        return call_pack(fn, nil, args, kw)
    end
    return nil
end

-- Additional helpers used by transpiled code -------------------------------

local slice_key_mt = { __pytype = "slice_key" }

function M.__slice_key(a, b)
    return setmetatable({ a = a, b = b }, slice_key_mt)
end

local _orig_sub = M.sub
function M.sub(t, k)
    if g_type(k) == "table" and getmetatable(k) == slice_key_mt then
        return M.slice(t, k.a, k.b)
    end
    return _orig_sub(t, k)
end

function M.lazy_val(mod_name, field)
    local proxy = {}
    local mt = {
        __index = function(_, k)
            local m = M.get_mod(mod_name)
            if not m then
                local rfn = _G and rawget(_G, "require")
                if type(rfn) == "function" then
                    local ok, res = pcall(rfn, mod_name)
                    if ok and type(res) == "table" then M.register(mod_name, res); m = res end
                end
            end
            if not m then return nil end
            local v = m[field]
            if v == nil then return nil end
            return v[k]
        end,
        __call = function(_, ...)
            local m = M.get_mod(mod_name)
            local cls = m and m[field]
            if cls and cls.new then return cls.new(...) end
            error("cannot construct " .. tostring(mod_name) .. "." .. tostring(field), 0)
        end,
    }
    return setmetatable(proxy, mt)
end

function M.unpack_list(t)
    local l = M.iter_list(t)
    return M.unpack(l, 1, #l)
end

function M.__make_ret(v)
    error({ __pyflow = true, kind = "ret", v = v }, 0)
end

function M.__make_brk()
    error({ __pyflow = true, kind = "brk" }, 0)
end

function M.__make_cont()
    error({ __pyflow = true, kind = "cont" }, 0)
end

function M.dict_merge(base, extra)
    local d = M.dict()
    if g_type(base) == "table" then
        local kt = rawget(base, "__kt")
        local ord = rawget(base, "__order")
        if ord then
            for _, ek in ipairs(ord) do
                local v = rawget(base, ek)
                if v ~= nil then M.setsub(d, (kt and kt[ek] ~= nil) and kt[ek] or ek, v) end
            end
        else
            for k, v in pairs(base) do
                if k ~= "__kt" and k ~= "__order" and k ~= "__py_kw" then M.setsub(d, (kt and kt[k] ~= nil) and kt[k] or k, v) end
            end
        end
    end
    if g_type(extra) == "table" then
        local kt = rawget(extra, "__kt")
        local ord = rawget(extra, "__order")
        if ord then
            for _, ek in ipairs(ord) do
                local v = rawget(extra, ek)
                if v ~= nil then M.setsub(d, (kt and kt[ek] ~= nil) and kt[ek] or ek, v) end
            end
        else
            for k, v in pairs(extra) do
                if k ~= "__kt" and k ~= "__order" and k ~= "__py_kw" and k ~= "__py_spread" then M.setsub(d, (kt and kt[k] ~= nil) and kt[k] or k, v) end
            end
        end
    end
    return d
end

function M.merge_kw(base, extra)
    local t = { __py_kw = true }
    for k, v in pairs(base or {}) do
        if k ~= "__py_spread" then t[k] = v end
    end
    if g_type(extra) == "table" then
        for k, v in pairs(extra) do
            if k ~= "__kt" and k ~= "__py_kw" then t[k] = v end
        end
    end
    return t
end

function M.call_kw(fn, pos_tbl, kw)
    local pos = M.pack()
    pos.n = #pos_tbl
    for i = 1, #pos_tbl do pos[i] = pos_tbl[i] end
    return M.call_fn_kw(fn, pos, kw)
end

function M.to_list(v)
    local out = {}
    for _, x in ipairs(M.iter_list(v)) do out[#out + 1] = x end
    return out
end

function M.to_tuple(v)
    local out = M.tup()
    for _, x in ipairs(M.iter_list(v)) do out[#out + 1] = x end
    return out
end

function M.to_raw_pairs(d)
    return M.items(d)
end

M.key_of = key_of

function M.range(a, b, step)
    local start, stop, st
    if b == nil then
        start, stop = 0, M.int(a)
    else
        start, stop = M.int(a), M.int(b)
    end
    st = step ~= nil and M.int(step) or 1
    local out = {}
    if st == 0 then return out end
    if st > 0 then
        for i = start, stop - 1, st do out[#out + 1] = i end
    else
        for i = start, stop + 1, st do out[#out + 1] = i end
    end
    return out
end

function M.print(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = M.str(select(i, ...)) end
    local s = table.concat(parts, " ")
    local g = rawget(_G, "Auto")
    if g and type(g._rpc) == "function" then
        local ok, enc = pcall(function()
            local j = rawget(_G, "__JSON_LIB")
            return j and j.encode({ msg = s, level = "info" }) or nil
        end)
        if ok and enc then pcall(g._rpc, "log", enc) end
    end
end

function M.mk_text_match(value, text, pos)
    local p = pos
    if g_type(p) == "table" and type(p[1]) ~= "number" and p.position then p = p.position end
    return { value = value, text = text, position = p, _is_text_match = true }
end

function M.log_level(level, msg, extra)
    local m = M.get_mod("aalc_auto")
    if m and type(m.log) == "function" then
        m.log(level, msg, extra)
        return
    end
    local s = M.str(msg) .. (extra ~= nil and (" " .. M.str(extra)) or "")
    local g = rawget(_G, "Auto")
    if g and type(g._rpc) == "function" then
        local j = rawget(_G, "__JSON_LIB")
        if j then pcall(g._rpc, "log", j.encode({ msg = s, level = level == "warning" and "warn" or level })) end
    end
end

M.random_mod = {
    randint = function(a, b) return math.random(M.int(a), M.int(b)) end,
    random = function() return math.random() end,
}
M.re_mod = {
    match = M.re_match, search = M.re_search, fullmatch = M.re_fullmatch, sub = M.re_sub,
}
M.heapq_mod = {
    heappush = M.heappush, heappop = M.heappop,
}
M.ocr_obj = {
    run = function(img)
        local m = M.get_mod("aalc_auto")
        if m and m.Auto then return m.Auto.ocr_img(img) end
        return { txts = {} }
    end,
}
M.PIL_Image = {
    fromarray = function(f) return f end,
    Resampling = { BICUBIC = 3 },
    BICUBIC = 3,
}

function M.bound_method(obj, name)
    return M.bind_method(obj, name)
end

function M.attr_get(obj, name)
    if g_type(obj) == "table" then return obj[name] end
    return nil
end

function M.attr_set(obj, name, v)
    if g_type(obj) == "table" then obj[name] = v end
end

function M.cfg_get(cfg, key, default)
    if cfg == nil then return default end
    local fn = cfg.get_value
    if type(fn) == "function" then
        local ok, v = pcall(fn, key, default)
        if ok and v ~= nil then return v end
    end
    local v = cfg[key]
    if v == nil then return default end
    return v
end

function M.cfg_set(cfg, key, val)
    if cfg == nil then return end
    cfg[key] = val
end

function M.call_unpack(fn, list)
    local l = M.iter_list(list)
    return fn(M.unpack(l, 1, #l))
end

function M.cfg_mcall(cfg, name, args, kw)
    if name == "get_value" then return M.cfg_get(cfg, args[1], args[2]) end
    if name == "set_value" then return M.cfg_set(cfg, args[1], args[2]) end
    if name == "rotate_team_queue" then
        local q = cfg.teams_active_queue
        if type(q) == "table" and #q > 1 then
            local first = table.remove(q, 1)
            q[#q + 1] = first
            if type(cfg.teams_order) == "table" then
                local ord = {}
                for i = 1, #q do ord[i] = q[i] end
                cfg.teams_order = ord
            end
        end
        return true
    end
    if name == "normalize_and_sync_team_state" then
        local teams = cfg.teams
        if type(teams) ~= "table" then teams = {}; cfg.teams = teams end
        local cd = M.get_mod("cfg_defaults")
        local q = cfg.teams_active_queue
        if type(q) == "table" and #q > 0 then
            local sel = {}
            local ord = {}
            local valid_q = {}
            for _, tid in ipairs(q) do
                local id = M.int(tid)
                if id >= 1 then
                    local k = tostring(id)
                    if teams[k] == nil and cd and type(cd.make_team_setting) == "function" then
                        teams[k] = cd.make_team_setting({ team_number = id })
                    end
                    if teams[k] ~= nil then
                        valid_q[#valid_q + 1] = id
                        sel[id] = true
                        ord[#ord + 1] = id
                    end
                end
            end
            for i = 1, #valid_q do
                if sel[i] == nil then sel[i] = false end
            end
            cfg.teams_active_queue = valid_q
            cfg.teams_be_select = sel
            cfg.teams_order = ord
            cfg.teams_be_select_num = #valid_q
        elseif type(cfg.teams_be_select) == "table" then
            local valid_q = {}
            local ord = {}
            for i = 1, #cfg.teams_be_select do
                if M.truthy(cfg.teams_be_select[i]) then
                    local k = tostring(i)
                    if teams[k] == nil and cd and type(cd.make_team_setting) == "function" then
                        teams[k] = cd.make_team_setting({ team_number = i })
                    end
                    if teams[k] ~= nil then
                        valid_q[#valid_q + 1] = i
                        ord[#ord + 1] = i
                    end
                end
            end
            cfg.teams_active_queue = valid_q
            cfg.teams_order = ord
            cfg.teams_be_select_num = #valid_q
        end
        return true
    end
    return M.mcall(cfg, name, args, kw)
end

return M
