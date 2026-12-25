#!/usr/bin/env python3
"""Syntax + sandboxed runtime tests for the transpiled AALC Lua modules.

Uses `flow_lua.dll` (LuaJIT 2.1, pre-sandbox bootstrap -> sandboxed chunks with no
os/io/package/ffi/loadstring) to validate every emitted `.lua` file and execute
runtime unit tests and mocked-RPC task smoke tests.
"""
from __future__ import annotations

import ctypes
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE_ROOT = os.path.dirname(os.path.dirname(HERE))
SD = os.path.join(BRIDGE_ROOT, "games", "limbus", "shared")
DLL_PATH = os.environ.get("FLOW_LUA_DLL", r"<workspace>\neo-fgo\zig-out\bin\flow_lua.dll")

dll = ctypes.CDLL(DLL_PATH)


class Host(ctypes.Structure):
    _fields_ = [("opaque", ctypes.c_void_p)] + [(f"f{i}", ctypes.c_void_p) for i in range(8)]


dll.flow_lua_validate.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t]
dll.flow_lua_validate.restype = ctypes.c_int
dll.flow_lua_vm_new.argtypes = [ctypes.POINTER(Host), ctypes.c_uint64, ctypes.c_uint64, ctypes.c_char_p, ctypes.c_size_t]
dll.flow_lua_vm_new.restype = ctypes.c_void_p
dll.flow_lua_vm_eval.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p]
dll.flow_lua_vm_eval.restype = ctypes.c_int
dll.flow_lua_vm_last_error.argtypes = [ctypes.c_void_p]
dll.flow_lua_vm_last_error.restype = ctypes.c_char_p
dll.flow_lua_vm_call_str.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t]
dll.flow_lua_vm_call_str.restype = ctypes.c_int
dll.flow_lua_vm_call.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t]
dll.flow_lua_vm_call.restype = ctypes.c_int
dll.flow_lua_vm_free.argtypes = [ctypes.c_void_p]


def validate_lua(src: str, name: str):
    b = src.encode("utf-8")
    err = ctypes.create_string_buffer(4096)
    rc = dll.flow_lua_validate(b, len(b), name.encode("utf-8"), err, 4096)
    return rc == 0, err.value.decode("utf-8", errors="replace")


class FlowVM:
    def __init__(self, bootstrap: str, timeout_ms: int = 10000):
        self.host = Host()
        ob = bootstrap.encode("utf-8")
        self.vm = dll.flow_lua_vm_new(ctypes.byref(self.host), 0, timeout_ms, ob, len(ob))
        if not self.vm:
            raise RuntimeError("flow_lua_vm_new returned NULL (bootstrap failed)")

    def eval(self, code: str):
        b = code.encode("utf-8")
        rc = dll.flow_lua_vm_eval(self.vm, b, len(b), b"aalc_test")
        if rc != 0:
            return False, (dll.flow_lua_vm_last_error(self.vm) or b"").decode("utf-8", errors="replace")
        return True, ""

    def call(self, name: str, arg=None):
        nb = name.encode("utf-8")
        if arg is None:
            rc = dll.flow_lua_vm_call(self.vm, nb, len(nb))
        else:
            ab = arg.encode("utf-8") if isinstance(arg, str) else arg
            rc = dll.flow_lua_vm_call_str(self.vm, nb, len(nb), ab, len(ab))
        if rc != 0:
            return False, (dll.flow_lua_vm_last_error(self.vm) or b"").decode("utf-8", errors="replace")
        return True, ""

    def close(self):
        if self.vm:
            dll.flow_lua_vm_free(self.vm)
            self.vm = None


LOAD_ORDER = [
    "py_runtime", "aalc_auto", "mirror_const", "event_handling", "get_floor",
    "reward_card", "team_formation", "retry", "back_init_menu", "luxcavation",
    "make_enkephalin_module", "get_prize", "search_road", "select_theme_pack",
    "in_shop", "battle", "mirror", "script_task_scheme",
]


def make_bootstrap() -> str:
    json_src = open(os.path.join(SD, "json.lua"), encoding="utf-8").read()
    cfg_src = open(os.path.join(SD, "cfg_defaults.lua"), encoding="utf-8").read()
    opts = []
    opts.append(f"__JSON_LIB = loadstring([==[{json_src}]==])()\n")
    opts.append("package.preload['json'] = function() return __JSON_LIB end\n")
    opts.append(f"__CFG_MOD = loadstring([==[{cfg_src}]==])()\n")
    opts.append("package.preload['cfg_defaults'] = function() return __CFG_MOD end\n")
    opts.append("""
local j = __JSON_LIB
__NOW = 1000.0
__RPC_CALLS = {}
__RPC_RESP = function(op, a) return { ok = true } end
Auto = {
  _rpc = function(op, args)
    local a = type(args) == 'string' and (args ~= '' and j.decode(args) or {}) or args
    table.insert(__RPC_CALLS, { op = op, args = a })
    local r = __RPC_RESP(op, a)
    if type(r) == 'string' then return 0, r end
    return 0, j.encode(r)
  end,
  now_ms = function() return __NOW * 1000 end,
  now_s = function() return __NOW end,
  sleep = function(s) __NOW = __NOW + (tonumber(s) or 0) end,
  cancelled = function() return false end,
}
cfg = __CFG_MOD.cfg
cfg.get_value = function(a, b, c)
    local k, d = a, b
    if type(a) == 'table' then k, d = b, c end
    local v = rawget(cfg, k)
    if v == nil then return d end
    return v
end
cfg.set_value = function(a, b, c)
    if a == cfg then rawset(cfg, b, c) else rawset(cfg, a, b) end
    return true
end
cfg.rotate_team_queue = function()
    local q = cfg.teams_active_queue
    if type(q) == 'table' and #q > 1 then local f = table.remove(q, 1); q[#q + 1] = f end
    return true
end
cfg.normalize_and_sync_team_state = function() return true end
""")
    opts.append("__CHUNKS = {}\n")
    for m in LOAD_ORDER + ["json", "cfg_defaults", "neo_task_runner"]:
        src = open(os.path.join(SD, m + ".lua"), encoding="utf-8").read()
        if "]==]" in src:
            raise RuntimeError("long bracket collision in " + m)
        opts.append(f"__CHUNKS['{m}'] = loadstring([==[{src}]==])\n")

    opts.append("""
local __loaded = {}
function __AALC_REQUIRE(spec)
    if __loaded[spec] ~= nil then return __loaded[spec] end
    local loader = __CHUNKS[spec]
    if not loader then error('module not found: ' .. tostring(spec), 2) end
    local prev_req = _G.require
    _G.require = __AALC_REQUIRE
    local ok, res = pcall(loader)
    _G.require = prev_req
    if not ok then error(res, 0) end
    if res == nil then res = true end
    __loaded[spec] = res
    return res
end
_G.require = __AALC_REQUIRE
local py = __AALC_REQUIRE('py_runtime')
_G.py = py
_G.__CFG_MOD_REF = __CFG_MOD
py.register('py_runtime', py)
py.register('aalc_auto', __AALC_REQUIRE('aalc_auto'))
py.register('cfg_defaults', __CFG_MOD)
""")
    # Load modules in topological DAG order; skip non-DAG lazy back edges (all use py.get_mod / py.lazy).
    for m in LOAD_ORDER[1:]:
        opts.append(f"py.register({json.dumps(m)}, __AALC_REQUIRE({json.dumps(m)}))\n")
    opts.append("""
package = nil; os = nil; io = nil; ffi = nil; loadstring = nil; dofile = nil; debug = nil
""")
    return "".join(opts)


RUNTIME_TESTS = r"""
local py = _G.py
local function eq(a, b, msg)
    if not py.eq(a, b) then error((msg or 'eq failed') .. ' got=' .. py.str(a) .. ' want=' .. py.str(b), 0) end
end
local function truthy(x, msg)
    if not py.truthy(x) then error(msg or 'expected truthy', 0) end
end
local function falsy(x, msg)
    if py.truthy(x) then error(msg or ('expected falsy got ' .. py.str(x)), 0) end
end
local function near(a, b, eps, msg)
    if math.abs(a - b) > (eps or 1e-6) then error(msg or ('near failed ' .. a .. ' vs ' .. b), 0) end
end

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name, fn } end

test('py.sub / slice / negative index', function()
    local t = {10, 20, 30}
    assert(py.sub(t, 0) == 10 and py.sub(t, -1) == 30)
    eq(py.slice(t, 0, 2), {10, 20})
    eq(py.slice(t, -2, nil), {20, 30})
    assert(py.slice('abcdef', 1, -1) == 'bcde')
end)

test('tuple keys in dict & set', function()
    local d = py.dict()
    py.setsub(d, py.tup(10, 20), 'v1')
    py.setsub(d, py.tup(30, 40), 'v2')
    assert(py.sub(d, py.tup(10, 20)) == 'v1' and py.len(d) == 2)
    assert(py.in_(py.tup(30, 40), d) and not py.in_(py.tup(99, 1), d))
    local ks = py.keys(d)
    assert(#ks == 2)
end)

test('string methods chain', function()
    local s = py.mcall('  White Gossypium  ', 'strip', py.pack())
    s = py.mcall(s, 'lower', py.pack())
    assert(s == 'white gossypium')
    local parts = py.mcall('a,b,c', 'split', py.pack(','))
    eq(parts, {'a', 'b', 'c'})
    local joined = py.mcall('-', 'join', py.pack({'x', 'y', 'z'}))
    assert(joined == 'x-y-z')
    local tr = py.maketrans({ O = '0', I = '1', l = '1' })
    local res = py.mcall('lO0I', 'translate', py.pack(tr))
    assert(res == '1001', 'translate got ' .. tostring(res))
end)

test('sorted with key and tuple key, min/max with key', function()
    local pts = { {30, 2}, {10, 5}, {20, 1} }
    local s = py.sorted(pts, function(p) return py.tup(py.sub(p, 0), py.sub(p, 1)) end, false)
    assert(py.sub(py.sub(s, 0), 0) == 10)
    local mx = py.max_kw({ key = function(p) return p[2] end }, pts)
    assert(mx[1] == 10)
end)

test('regex groups and patterns', function()
    local m = py.re_match('(\\d+)%.?[/／]', '12/24')
    assert(py.mcall(m, 'group', py.pack(1)) == '12')
    local m2 = py.re_match('^([a-z]+)_', 'bleed_3_2_1')
    assert(py.mcall(m2, 'group', py.pack(1)) == 'bleed')
    local m3 = py.re_search('\\d+', 'turn 7')
    assert(py.mcall(m3, 'group', py.pack()) == '7')
    assert(py.re_fullmatch('\\d{1,3}', '99') ~= nil)
    assert(py.re_sub('\\D', '', '1a2b3') == '123')
end)

test('is_edit_distance_one', function()
    local f = py.get_mod('event_handling').is_edit_distance_one
    assert(f('high', 'hogh') == true)
    assert(f('high', 'high') == false)
    assert(f('low', 'high') == false)
end)

test('extract_levels', function()
    local lv = py.get_mod('event_handling').extract_levels({'Very High', 'low', 'very low'})
    assert(py.len(lv) >= 1)
end)

test('team_formation ordered helpers', function()
    local tf = py.get_mod('team_formation')
    local r = tf._ordered_team_location(7)
    assert(py.sub(r, 0) == 1 and py.sub(r, 1) == 1)
    assert(tf._ordered_team_page_swipe_distance(nil) == 400)
    assert(tf._ordered_team_click_offset(0, 2) == 145)
end)

test('Battle class, dataclass, static methods, sets', function()
    local bt = py.get_mod('battle')
    local st = bt.DefenseForSoloState.new(2)
    st:consume_turn()
    assert(st.remaining_turns == 1)
    st:consume_turn(); st:consume_turn()
    assert(st.remaining_turns == 0)
    assert(bt.DefenseForSoloState.new().remaining_turns == 5)

    local b = bt.Battle.new()
    assert(b:reached_defeat_limit(nil) == false)
    b.fail_times = 5
    assert(b:reached_defeat_limit(nil) == true)
    assert(b:reached_defeat_limit(bt.DefenseForSoloState.new()) == true)

    local slots = {}
    bt.Battle._calculate_skills_position(slots, {100, 200}, 3)
    assert(#slots == 3)
    local s1 = bt.Battle._get_lower_row_skill_indexes(py.set({1, 2, 3, 9}), 5, false)
    assert(py.len(s1) == 3, 'expected 3 got ' .. py.len(s1))
    local s2 = bt.Battle._get_lower_row_skill_indexes(py.set({1, 2, 3}), 3, true)
    assert(py.len(s2) == 0)
    near(bt.Battle._update_wait_time(), 1.5)
    near(b:_update_wait_time(2.0, true, 1), 2.5)
end)

test('Row enum & _position_from_y', function()
    local sr = py.get_mod('search_road')
    assert(sr.Row.TOP.value == 1 and sr.Row.MID.value == 0 and sr.Row.BOTTOM.value == -1)
    assert(sr.Row(1) == sr.Row.TOP)
    local ok = pcall(function() sr.Row(99) end)
    assert(not ok)
    py.cfg_set(cfg, 'set_win_size', 1440)
    assert(sr._position_from_y(680, {380, 680}, sr.Row.MID) == sr.Row.MID)
    assert(sr._position_from_y(680 - 437, {380, 680}, sr.Row.MID) == sr.Row.TOP)
end)

test('RouteGraph Dijkstra + get_node_column_info + directions', function()
    local sr = py.get_mod('search_road')
    py.cfg_set(cfg, 'set_win_size', 1440)
    local nodes_flat = {
        {'battle', {900, 690}}, {'shop', {900, 1100}},
        {'boss_battle', {1420, 690}},
    }
    local cols = sr.divide_the_area_by_x(nodes_flat)
    assert(#cols == 2)
    local rg = sr.RouteGraph.new(cols, sr.Row.MID, {380, 690}, false)
    local conn = {
        py.tup(1, sr.Row.MID, sr.Row.MID),
        py.tup(2, sr.Row.MID, sr.Row.MID),
        py.tup(2, sr.Row.MID, sr.Row.TOP),
        py.tup(2, sr.Row.MID, sr.Row.BOTTOM),
    }
    rg:init_road(conn)
    local res = rg:find_min_weight_route()
    local min_w, path = py.sub(res, 0), py.sub(res, 1)
    assert(min_w < math.huge and #path >= 3)
    local pd = rg:get_path_directions(path)
    assert(#py.sub(pd, 0) == #path - 1)
    assert(#py.sub(pd, 1) == #path)
    local cinfo = rg:get_node_column_info(py.sub(path, 1))
    local ck, cn, cp = py.sub(cinfo, 0), py.sub(cinfo, 1), py.sub(cinfo, 2)
    assert(type(ck) == 'string' and type(cn) == 'number' and cp ~= nil)
end)

test('Shop construction from cfg_defaults team_setting', function()
    local cdef = py.get_mod('cfg_defaults') or _G.__CFG_MOD_REF
    local ts = cdef.make_team_setting({ team_system = 1, do_not_heal = true })
    local sh = py.get_mod('in_shop').Shop.new(ts)
    assert(sh.system == 'bleed' and sh.do_not_heal == true)
    assert(sh.RestartGame == 'RestartGame')
    assert(sh.shop_sell_list ~= nil and py.len(sh.shop_sell_list) == 0)
    local ts2 = cdef.make_team_setting({ team_system = 1, system_slash = true, system_burn = true })
    local sh2 = py.get_mod('in_shop').Shop.new(ts2)
    assert(py.len(sh2.shop_sell_list) == 2, 'expected 2 sell systems got ' .. py.len(sh2.shop_sell_list))
end)

test('Shop:in_shop ignore_shop exits immediately', function()
    local cdef = _G.__CFG_MOD_REF
    local ts = cdef.make_team_setting({ ignore_shop = { true, false, false, false, false } })
    local sh = py.get_mod('in_shop').Shop.new(ts)
    -- monkeypatch mouse_click_blank / click_element via Auto._rpc mock (returns clicked=false)
    sh:in_shop(1)
end)

test('try/except self.RestartGame & error control flow', function()
    local py_local = py
    local caught = false
    local ok, err = pcall(function()
        error('RestartGame', 0)
    end)
    if not ok and py_local.exc_match(err, {'RestartGame'}) then caught = true end
    assert(caught)
end)

test('retry stall timeout and check_times', function()
    local rt = py.get_mod('retry')
    local t = rt.get_task_stall_timeout()
    assert(type(t) == 'number' and t >= 30)
    assert(rt.check_times(999) == false)
end)

test('Mirror init, _time_call, _enter_hard_mode_if_needed', function()
    local mm = py.get_mod('mirror')
    local ts = _G.__CFG_MOD_REF.make_team_setting({ normal_to_hard_floor = 3 })
    local m = mm.Mirror.new(ts, 2)
    local r, dt = m:_time_call(function(a) return a end, 42)
    assert(r == 42 and type(dt) == 'number')
    m.floor = 4
    m:_enter_hard_mode_if_needed()
    assert(m.hard_mode == true)
    m:_log_floor_time(m.start_time + 60, 4)
end)

test('get_current_enkephalin via ocr_rec_text mock', function()
    _G.__RPC_RESP = function(op, a)
        if op == 'get_bbox' then return { found = true, bbox = {10, 20, 110, 60} } end
        if op == 'ocr_rec_text' then return { text = '37/135' } end
        if op == 'screenshot' or op == 'width' then return { ok = true, w = 2560, h = 1440 } end
        return { ok = true }
    end
    local v = py.get_mod('make_enkephalin_module').get_current_enkephalin()
    assert(v == 37, 'expected 37 got ' .. tostring(v))
    _G.__RPC_RESP = function(op, a) return { ok = true } end
end)

test('EventHandling decision_event_handling with OCR fallback', function()
    local eh_mod = py.get_mod('event_handling')
    local e = eh_mod.EventHandling.new()
    local clicked = 0
    _G.__RPC_RESP = function(op, a)
        if op == 'get_bbox' then return { found = true, bbox = {10, 20, 1000, 1200} } end
        if op == 'screenshot' or op == 'width' then return { ok = true, w = 2560, h = 1440 } end
        if op == 'find_element' then return { found = false } end
        if op == 'find_text' then
            -- only_text query (no target or empty target with only_text flag)
            if a.target == '' or a.target == nil then return { only_text = true, items = {'high', 'low'} } end
            return { found = false }
        end
        if op == 'mouse_click' or op == 'mouse_action_with_pos' then clicked = clicked + 1; return { ok = true, clicked = true } end
        return { ok = true }
    end
    local res = e:decision_event_handling()
    assert(res == true and clicked >= 1, 'expected event handled, res=' .. tostring(res) .. ' clicked=' .. clicked)
    _G.__RPC_RESP = function(op, a) return { ok = true } end
end)

test('identify_nodes from Zig {cls,x,y} objects', function()
    _G.__RPC_RESP = function(op, a)
        if op == 'identify_nodes' then
            return { ok = true, nodes = { { cls = 'battle', x = 900, y = 690, score = 0.9 }, { cls = 'shop', x = 1400, y = 300, score = 0.8 } } }
        end
        return { ok = true }
    end
    local nodes = py.get_mod('search_road').identify_nodes(100)
    assert(nodes ~= nil and #nodes == 2)
    assert(nodes[1][1] == 'battle' and nodes[1][2][1] == 900)
    _G.__RPC_RESP = function(op, a) return { ok = true } end
end)

local function run_all()
    local passed, failed = 0, 0
    local errs = {}
    for _, pair in ipairs(tests) do
        local ok, err = pcall(pair[2])
        if ok then
            passed = passed + 1
        else
            failed = failed + 1
            errs[#errs + 1] = 'FAIL ' .. pair[1] .. ': ' .. tostring(err)
        end
    end
    local out = string.format('PASSED=%d FAILED=%d\n%s', passed, failed, table.concat(errs, '\n'))
    if failed > 0 then error(out, 0) end
    return out
end

function __report_result()
    local ok, msg = pcall(run_all)
    _G.__TEST_RESULT = (ok and 'OK\n' or 'ERR\n') .. tostring(msg)
    error(_G.__TEST_RESULT, 0)
end

__report_result()
"""


def main() -> int:
    # 1. Syntax validation of all files in shared/ (excluding untouched main-agent files except checking them too)
    shared_files = sorted(f for f in os.listdir(SD) if f.endswith(".lua"))
    ok_syn = 0
    syn_fail = []
    for f in shared_files:
        src = open(os.path.join(SD, f), encoding="utf-8").read()
        ok, err = validate_lua(src, f)
        if ok:
            ok_syn += 1
        else:
            syn_fail.append(f"{f}: {err}")
    print(f"[syntax] {ok_syn}/{len(shared_files)} files valid via flow_lua_validate")
    for s in syn_fail:
        print("  SYNTAX FAIL:", s)

    # 2. Check require graph acyclicity and literal resolution among our modules
    sys.path.insert(0, HERE)
    import convert  # noqa: E402
    # Use our scanner to verify all literal requires resolve and have no cycles.
    our_keys = {"shared." + f[:-4] for f in shared_files}
    adj = {}
    for f in shared_files:
        if f in ("json.lua", "cfg_defaults.lua", "neo_task_runner.lua"):
            continue
        src = open(os.path.join(SD, f), encoding="utf-8").read()
        specs = convert.scan_requires(src)
        deps = []
        for sp in specs:
            if sp.startswith("shared."):
                target = "shared." + sp[len("shared."):]
            else:
                target = "shared." + sp
            if target not in our_keys:
                syn_fail.append(f"{f}: require('{sp}') target not in shared/")
            deps.append(target)
        adj["shared." + f[:-4]] = deps
    visited = {}

    def dfs(k, stack):
        if visited.get(k) == 2:
            return
        if visited.get(k) == 1:
            raise RuntimeError("require cycle: " + " -> ".join(stack + [k]))
        visited[k] = 1
        for d in adj.get(k, []):
            dfs(d, stack + [k])
        visited[k] = 2

    try:
        for k in list(adj.keys()):
            dfs(k, [])
        print(f"[require graph] acyclic across {len(adj)} shared modules; all literal requires resolve")
    except Exception as e:
        print("[require graph] FAILED:", e)
        syn_fail.append(str(e))

    # 3. Runtime tests inside sandboxed flow_lua VM
    vm = FlowVM(make_bootstrap())
    vm.eval(RUNTIME_TESTS)
    msg = (dll.flow_lua_vm_last_error(vm.vm) or b"").decode("utf-8", errors="replace")
    ok_rt = msg.startswith("OK\n")
    print("[runtime tests]")
    print(msg if msg else err)
    vm.close()

    passed = ok_syn == len(shared_files) and not syn_fail and ok_rt
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
