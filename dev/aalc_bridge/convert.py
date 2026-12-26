#!/usr/bin/env python3
"""AALC Python -> LuaJIT AST transpiler (Neo Limbus bridge).

Translates the 15 AALC task modules into flat shared/<module>.lua files plus
`mirror_const.lua` (constants + asset lists), and copies `py_runtime.lua` and
`aalc_auto.lua` from this directory into `shared/`.

Never writes `shared/cfg_defaults.lua` and never touches `json.lua` or
`neo_task_runner.lua`.
"""
from __future__ import annotations

import ast
import json
import os
import re
import shutil
import sys
from collections import OrderedDict

HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE_ROOT = os.path.dirname(os.path.dirname(HERE))
LIMBUS_ROOT = os.path.join(BRIDGE_ROOT, "games", "limbus")
SHARED_DIR = os.path.join(LIMBUS_ROOT, "shared")

DEFAULT_AALC = os.environ.get(
    "AALC_ROOT",
    os.path.join(BRIDGE_ROOT, "temp", "AhabAssistantLimbusCompany"),
)

# module name -> relative python path in AALC
MODULES = OrderedDict([
    ("back_init_menu", "tasks/base/back_init_menu.py"),
    ("retry", "tasks/base/retry.py"),
    ("luxcavation", "tasks/daily/luxcavation.py"),
    ("make_enkephalin_module", "tasks/base/make_enkephalin_module.py"),
    ("get_prize", "tasks/daily/get_prize.py"),
    ("battle", "tasks/battle/battle.py"),
    ("event_handling", "tasks/event/event_handling.py"),
    ("team_formation", "tasks/teams/team_formation.py"),
    ("select_theme_pack", "tasks/mirror/select_theme_pack.py"),
    ("reward_card", "tasks/mirror/reward_card.py"),
    ("get_floor", "tasks/mirror/get_floor.py"),
    ("search_road", "tasks/mirror/search_road.py"),
    ("in_shop", "tasks/mirror/in_shop.py"),
    ("mirror", "tasks/mirror/mirror.py"),
    ("script_task_scheme", "tasks/base/script_task_scheme.py"),
])

# AALC dotted module prefix -> our Lua module name
DOTTED_TO_MOD = {
    "tasks.base.back_init_menu": "back_init_menu",
    "tasks.base.retry": "retry",
    "tasks.daily.luxcavation": "luxcavation",
    "tasks.base.make_enkephalin_module": "make_enkephalin_module",
    "tasks.daily.get_prize": "get_prize",
    "tasks.battle.battle": "battle",
    "tasks.event.event_handling": "event_handling",
    "tasks.teams.team_formation": "team_formation",
    "tasks.mirror.select_theme_pack": "select_theme_pack",
    "tasks.mirror.reward_card": "reward_card",
    "tasks.mirror.get_floor": "get_floor",
    "tasks.mirror.search_road": "search_road",
    "tasks.mirror.in_shop": "in_shop",
    "tasks.mirror.mirror": "mirror",
    "tasks.base.script_task_scheme": "script_task_scheme",
}
# Package-level imports (`from tasks.battle import battle` etc.)
PKG_IMPORT_MAP = {
    ("tasks.battle", "battle"): ("battle", "battle"),
    ("tasks.event", "event_handling"): ("event_handling", "event_handling"),
    ("tasks.mirror", "fusion_result"): ("mirror_const", "fusion_result"),
    ("tasks.mirror", "must_be_abandoned"): ("mirror_const", "must_be_abandoned"),
    ("tasks.mirror", "must_purchase"): ("mirror_const", "must_purchase"),
    ("tasks", "sins"): ("mirror_const", "sins"),
    ("tasks", "all_systems"): ("mirror_const", "all_systems"),
    ("tasks", "observe_system"): ("mirror_const", "observe_system"),
    ("tasks", "start_gift"): ("mirror_const", "start_gift"),
    ("tasks", "all_sinners_name"): ("mirror_const", "all_sinners_name"),
    ("tasks", "all_sinners_name_zh"): ("mirror_const", "all_sinners_name_zh"),
    ("tasks", "system_cn_zh"): ("mirror_const", "system_cn_zh"),
}

# Pure functions in specific modules that we replace with clean native-friendly implementations.
STUB_RET = {
    "reward_red_dot_mask": "{ r_min = 110, rg_diff_min = 100, g_max = 30, b_max = 30, close_size = 3, close_iter = 2 }",
    "clear_badge_mask": "{ r_min = 190, rg_diff_min = 60, g_max = 255, b_max = 255, close_size = 3, close_iter = 2 }",
    "black_out_red": "nil",
    "_game_processes": "{}",
    "_alive_game_processes": "{}",
    "_get_ort_session": "nil",
    "ensure_simulator_game_started": "false",
    "_warn_if_game_monitor_hdr_enabled": "nil",
    "Resonate_with_Ahab": "nil",
    "_get_game_rendering_scale": "nil",
    "kill_game": None,  # custom
    "identify_nodes": None,  # custom -> Auto.identify_nodes(bus_x)
    "get_current_enkephalin": None,  # custom
    "deal_with_spills": None,  # custom simplified OCR
    "init_game": None,  # custom
    "_get_cost": None,  # keep transpiled
}

# Methods in classes we know are instance methods (for dot-call rewriting `battle.fight(...)`).
SINGLETON_METHODS = {
    "battle": {
        "to_battle", "fight", "wait_battle_start", "reached_defeat_limit",
        "_battle_operation", "_defense_this_round", "_defense_this_round_creature",
    },
    "event_handling": {
        "decision_event_handling", "click_option_avoiding_unknown",
        "decision_event_handling_ocr",
    },
}

BATTLE_AUTO_METHODS = {
    "mouse_click": ("MOUSE_CLICK", None),
    "mouse_action_with_pos": ("MOUSE_POS", None),
    "mouse_drag": ("MOUSE_DRAG", None),
    "mouse_drag_down": ("MOUSE_DRAG_DOWN", None),
    "mouse_swipe_for_scroll": ("MOUSE_SWIPE", None),
    "mouse_swipe_for_team_scroll": ("MOUSE_TEAM_SWIPE", None),
    "mouse_click_blank": ("CLICK_BLANK", None),
    "mouse_to_blank": ("NONE", None),
    "mouse_drag_link": ("DRAG_LINK", None),
    "mouse_scroll": ("DIRECT", None),
    "key_press": ("DIRECT", None),
    "input_text": ("DIRECT", None),
    "find_element": ("AUTO_ARR", None),
    "click_element": ("AUTO_ARR", None),
    "find_text_element": ("AUTO_ARR", None),
    "find_language_text": ("AUTO_ARR", None),
    "get_text_from_screenshot": ("AUTO_ARR", None),
    "find_regions_by_color": ("AUTO_ARR", None),
    "find_feature_element": ("DIRECT_ARGS", None),
    "get_template_position": ("DIRECT_ARGS", None),
    "get_screenshot_crop": ("DIRECT_ARGS", None),
    "take_screenshot": ("TAKE_SS", None),
}

AUTO_PARAM_NAMES = {
    "find_element": ["target", "find_type", "threshold", "max_retries", "take_screenshot", "model", "my_crop", "min_dist", "additional_stack"],
    "click_element": ["target", "find_type", "threshold", "max_retries", "take_screenshot", "offset", "action", "times", "dx", "dy", "model", "my_crop", "drag_time", "interval"],
    "find_text_element": ["target", "my_crop", "all_text", "only_text", "additional_stack"],
    "find_language_text": ["zh_text", "en_text", "my_crop", "all_text", "additional_stack"],
    "find_regions_by_color": ["roi", "mask_fn", "min_area", "min_dist", "retry_screenshot"],
    "get_text_from_screenshot": ["my_crop"],
    "mouse_click": ["x", "y", "times", "move_back"],
    "mouse_action_with_pos": ["coordinates", "offset", "action", "times", "drag_time", "dx", "dy", "find_type", "interval"],
    "mouse_drag": ["x", "y", "drag_time", "dx", "dy", "move_back"],
    "mouse_drag_down": ["x", "y", "reverse", "move_back"],
    "mouse_swipe_for_scroll": ["x", "y", "duration", "dx", "dy", "move_back"],
    "mouse_swipe_for_team_scroll": ["x", "y", "duration", "dx", "dy", "move_back"],
    "mouse_click_blank": ["coordinate", "times", "move_back"],
    "mouse_drag_link": ["position", "drag_time", "move_back"],
}


def lua_str(s: str) -> str:
    """Quote a string safely as a Lua literal (no \\uXXXX escapes)."""
    out = ['"']
    for ch in s:
        o = ord(ch)
        if ch == '"':
            out.append('\\"')
        elif ch == "\\":
            out.append("\\\\")
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif o < 32 or o == 127:
            out.append("\\%03d" % o)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def lua_tbl_key(k: str) -> str:
    if k.isidentifier() and not is_lua_keyword(k):
        return k
    return f"[{lua_str(k)}]"


LUA_KEYWORDS = {
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function",
    "goto", "if", "in", "local", "nil", "not", "or", "repeat", "return", "then",
    "true", "until", "while",
}


def is_lua_keyword(k: str) -> bool:
    return k in LUA_KEYWORDS


def safe_name(name: str) -> str:
    if is_lua_keyword(name):
        return name + "_"
    return name


def is_ident(s: str) -> bool:
    return bool(s) and s.isidentifier() and not is_lua_keyword(s)


def clean_name(name: str) -> str:
    return safe_name(name)


class FuncSig:
    def __init__(self, node: ast.FunctionDef, owner_class=None, is_static=False, is_method=False):
        self.name = node.name
        self.owner_class = owner_class
        self.is_static = is_static
        self.is_method = is_method and not is_static
        args = node.args
        pos = [a.arg for a in args.args]
        defaults = list(args.defaults)
        # align defaults to pos tail
        first_def = len(pos) - len(defaults)
        self.param_defs = []
        for i, p in enumerate(pos):
            if is_method and i == 0:
                continue
            self.param_defs.append((p, defaults[i - first_def] if i >= first_def else None))
        self.kwonly = []
        for a, d in zip(args.kwonlyargs, args.kw_defaults):
            self.kwonly.append((a.arg, d))
        self.vararg = args.vararg.arg if args.vararg else None
        self.kwarg = args.kwarg.arg if args.kwarg else None
        self.node = node

    @property
    def all_names(self):
        return [p for p, _ in self.param_defs] + [k for k, _ in self.kwonly]


# ---------- Global pre-scan across the 15 files ----------

MODULE_TREES = {}
MODULE_SIGS = {}      # mod -> { funcname: FuncSig }
GLOBAL_METHODS = {}   # method_name -> list[FuncSig]
CLASSES_BY_MOD = {}   # mod -> { ClassName: ClassDef }


def pre_scan(aalc_root: str):
    for mod, rel in MODULES.items():
        path = os.path.join(aalc_root, rel)
        with open(path, encoding="utf-8") as f:
            src = f.read()
        tree = ast.parse(src, filename=path)
        MODULE_TREES[mod] = tree
        sigs = {}
        classes = {}
        for n in tree.body:
            if isinstance(n, ast.FunctionDef):
                decs = [ast.unparse(d) for d in n.decorator_list]
                is_static = "staticmethod" in decs
                fs = FuncSig(n, is_static=is_static, is_method=False)
                sigs[n.name] = fs
                GLOBAL_METHODS.setdefault(n.name, []).append(fs)
            elif isinstance(n, ast.ClassDef):
                classes[n.name] = n
                for m in n.body:
                    if isinstance(m, ast.FunctionDef):
                        mdecs = [ast.unparse(d) for d in m.decorator_list]
                        mfs = FuncSig(m, owner_class=n.name, is_static=("staticmethod" in mdecs), is_method=True)
                        GLOBAL_METHODS.setdefault(m.name, []).append(mfs)
        MODULE_SIGS[mod] = sigs
        CLASSES_BY_MOD[mod] = classes


# ---------- Name resolution helpers ----------

# Symbol kinds in scope:
#   ("var",)                     -> local variable
#   ("func", sig)                -> local/module function
#   ("class", ClassName)         -> local class table
#   ("mod", lua_mod)             -> module table (py.get_mod)
#   ("lazy_fn", mod, name)       -> cross-module function (py.lazy(...))
#   ("lazy_cls", mod, name)      -> cross-module class (py.get_mod(mod).name)
#   ("ext_expr", lua_expr_str)   -> constant expression (cfg, path_manager, battle singleton, constants)


class Scope:
    def __init__(self, kind="module", parent=None):
        self.kind = kind  # 'module' | 'func' | 'class'
        self.parent = parent
        self.symbols = {}
        self.globals_declared = set()
        self.nonlocals_declared = set()
        self.assigned = set()
        self.nonlocal_for_parent = set()

    def lookup(self, name: str):
        s = self
        while s is not None:
            if name in s.symbols:
                return s.symbols[name]
            s = s.parent
        return None

    def lookup_local_only(self, name: str):
        return self.symbols.get(name)

    def declare(self, name: str, info):
        self.symbols[name] = info


class Transpiler:
    def __init__(self, mod_name: str, tree: ast.Module):
        self.mod = mod_name
        self.tree = tree
        self.lines = []
        self.indent = 0
        self.tmp_counter = 0
        self.loop_counter = 0
        self.func_counter = 0
        # control stack entries: dict(kind='loop'|'try'|'loop_in_try', brk='__brk_1', cont='__cont_1')
        self.ctrl_stack = []
        self.in_pcall_depth = 0
        self.local_funcs_in_scope = []  # stack of sets of function-local function names
        self.scope = Scope("module", None)
        self.import_map = {}  # local name -> symbol tuple
        self.module_exports = OrderedDict()  # name -> lua expression producing export
        self.pending_lazy = OrderedDict()    # alias var -> lua expression
        self.direct_mod_refs = set()         # task modules required literally at top
        self.local_fn_nodes = {}
        self.lazy_fn_owner = {}
        self.time_imports = {}

    # ---------- basic emitter ----------
    def w(self, text: str = ""):
        self.lines.append(("    " * self.indent) + text)

    def tmp(self, prefix="__t"):
        self.tmp_counter += 1
        return f"{prefix}{self.tmp_counter}"

    def push_scope(self, kind="func"):
        self.scope = Scope(kind, self.scope)
        return self.scope

    def pop_scope(self):
        self.scope = self.scope.parent

    # ---------- top-level ----------
    def run(self):
        self.w(f"-- AUTO-GENERATED by tools/aalc_bridge/convert.py from AALC ({self.mod})")
        self.w("-- Pure Lua 5.1 / LuaJIT; no goto; task cross-calls via py.get_mod.")
        self.w('local py = require("py_runtime")')
        self.w('local _amod = require("aalc_auto")')
        self.w('local Auto = _amod.Auto or Auto')
        self.w('local auto = _amod')
        self.w('local log = _amod.log_obj or log')
        self.w('local path_manager = _amod.path_manager')
        self.w('local json = _amod.json')
        # Look up Auto.sleep dynamically so neo_task_runner's cooperative budget-sleep wrapper is used.
        self.w('local function sleep(s) Auto.sleep(s) end')
        self.w('local M = {}')
        self.w('M.Auto = Auto')
        self.w('local cfg = (function()')
        self.w('    local ok, cd = pcall(require, "cfg_defaults")')
        self.w('    if ok and type(cd) == "table" and cd.cfg then return cd.cfg end')
        self.w('    local g = rawget(_G, "cfg")')
        self.w('    if type(g) == "table" then return g end')
        self.w('    return {}')
        self.w('end)()')
        self.w('M.cfg = cfg')
        self.w('M.path_manager = path_manager')
        self.w('M.log = log')
        self.w('if type(cfg.config) ~= "table" then cfg.config = cfg end')
        self.w('local __SKIP_FN__ = function() return nil end')
        self.w('local __SKIP_TBL__')
        self.w('__SKIP_TBL__ = setmetatable({}, { __index = function() return __SKIP_TBL__ end, __call = function() return nil end })')
        self.w('if type(cfg.get_value) ~= "function" then')
        self.w('    cfg.get_value = function(a, b, c)')
        self.w('        if a == cfg then return py.cfg_get(cfg, b, c) else return py.cfg_get(cfg, a, b) end')
        self.w('    end')
        self.w('end')
        self.w('if type(cfg.set_value) ~= "function" then')
        self.w('    cfg.set_value = function(a, b, c)')
        self.w('        if a == cfg then py.cfg_set(cfg, b, c) else py.cfg_set(cfg, a, b) end')
        self.w('    end')
        self.w('end')
        self.w('if type(cfg.normalize_and_sync_team_state) ~= "function" then cfg.normalize_and_sync_team_state = function() return true end end')
        self.w('if type(cfg.rotate_team_queue) ~= "function" then')
        self.w('    cfg.rotate_team_queue = function(a)')
        self.w('        local q = cfg.teams_active_queue')
        self.w('        if type(q) == "table" and #q > 1 then local f = table.remove(q, 1); q[#q + 1] = f end')
        self.w('        return true')
        self.w('    end')
        self.w('end')
        self.w('local theme_list = (function()')
        self.w('    local ok, cd = pcall(require, "cfg_defaults")')
        self.w('    if ok and type(cd) == "table" and cd.theme_list then return cd.theme_list end')
        self.w('    return { preferred_thresholds = 0, get_effective_theme_pack_list = function() return {} end }')
        self.w('end)()')
        self.w('local py_const = require("mirror_const")')
        self.w('py.register("mirror_const", py_const)')
        self.w('py.register("aalc_auto", _amod)')

        # Predeclare module functions and classes in scope
        self.collect_module_symbols()
        self.process_imports(self.tree.body)
        # Pre-scan function-local imports for DAG-safe literal requires (e.g. back_init_menu in make_enkephalin_module)
        for node in ast.walk(self.tree):
            if isinstance(node, ast.ImportFrom) and node.module in DOTTED_TO_MOD:
                tmod = DOTTED_TO_MOD[node.module]
                if tmod != self.mod and (self.mod, tmod) in ALLOWED_LITERAL_REQUIRE:
                    self.direct_mod_refs.add(tmod)

        # Emit literal requires for DAG-safe cross-module dependencies (so build_lua.zig bundles them).
        for tmod in sorted(self.direct_mod_refs):
            self.w(f'local __req_mod_{tmod} = require("{tmod}")')
            self.w(f'py.register("{tmod}", __req_mod_{tmod})')

        # Emit pending lazy bindings (functions and classes and constants from other modules)
        for alias, expr in self.pending_lazy.items():
            self.w(f"local {clean_name(alias)} = {expr}")

        # Hoist ALL module-level local declarations up front so forward references
        # (functions calling classes defined later, e.g. `_position_from_y` -> `Row`) capture locals.
        hoisted = set(self.pending_lazy.keys())
        fwd = []
        for n in self.tree.body:
            if isinstance(n, ast.FunctionDef):
                cn = clean_name(n.name)
                if cn not in hoisted and cn not in self.lazy_fn_owner and not (n.name in self.lazy_fn_owner):
                    fwd.append(cn)
                    hoisted.add(cn)
            elif isinstance(n, ast.ClassDef):
                cn = clean_name(n.name)
                if cn not in hoisted:
                    fwd.append(cn)
                    hoisted.add(cn)
            elif isinstance(n, ast.Assign):
                for t in n.targets:
                    if isinstance(t, ast.Name) and clean_name(t.id) not in hoisted and t.id in self.scope.symbols and self.scope.symbols[t.id][0] == "modconst":
                        fwd.append(clean_name(t.id))
                        hoisted.add(clean_name(t.id))
            elif isinstance(n, ast.AnnAssign) and isinstance(n.target, ast.Name):
                cn = clean_name(n.target.id)
                if cn not in hoisted:
                    fwd.append(cn)
                    hoisted.add(cn)
        for i in range(0, len(fwd), 15):
            self.w("local " + ", ".join(fwd[i:i + 15]))
        self._hoisted_module_locals = set(fwd)

        for n in self.tree.body:
            if isinstance(n, ast.FunctionDef):
                if self.is_skipped_import(n.name):
                    continue
                fname = clean_name(n.name)
                self.module_exports[n.name] = fname
                self.emit_function(n, target_var=fname, class_name=None, scope_parent=self.scope)
            elif isinstance(n, ast.ClassDef):
                cname = clean_name(n.name)
                self.module_exports[n.name] = cname
                self.emit_class(n, target_var=cname, scope_parent=self.scope)
            elif isinstance(n, (ast.Assign, ast.AnnAssign)):
                self.emit_module_assign(n)
            elif isinstance(n, ast.If):
                # Top-level if only containing imports (IS_WINDOWS) or try/except ImportError: skip.
                if all(isinstance(x, (ast.Import, ast.ImportFrom, ast.Pass, ast.Assign)) for x in n.body):
                    continue

        # Special module-level exports required by spec
        if self.mod == "battle":
            self.w("local battle = Battle.new()")
            self.w("M.battle = battle")
            self.w("M.__singleton = battle")
            self.w('for _, m in ipairs({ "to_battle", "fight", "wait_battle_start", "reached_defeat_limit" }) do')
            self.w("    M[m] = function(...) return battle[m](battle, ...) end")
            self.w("end")
        elif self.mod == "event_handling":
            self.w("local event_handling = EventHandling.new()")
            self.w("M.event_handling = event_handling")
            self.w("M.__singleton = event_handling")
            self.w('for _, m in ipairs({ "decision_event_handling", "click_option_avoiding_unknown", "decision_event_handling_ocr" }) do')
            self.w("    M[m] = function(...) return event_handling[m](event_handling, ...) end")
            self.w("end")
        elif self.mod == "in_shop":
            self.w("if type(Shop.RestartGame) ~= \"function\" then Shop.RestartGame = \"RestartGame\" end")

        # Export module-level functions/constants
        for k, v in self.module_exports.items():
            self.w(f"M[{lua_str(k)}] = {v}")
        self.w('py.register("' + self.mod + '", M)')
        self.w('rawset(_G.__AALC_MODS, "' + self.mod + '", M)')
        self.w("return M")
        out = "\n".join(self.lines) + "\n"
        out = self._apply_post_patches(out)
        return out

    def _apply_post_patches(self, out: str) -> str:
        if self.mod == "back_init_menu":
            # Guard the "battle settings" branch: click give_up directly when visible;
            # only click battle/setting_assets.png when NOT on home/drive or home/window.
            old = 'if py.truthy(Auto.click_element({ "battle/setting_assets.png" }, {  })) then'
            new = (
                'if py.truthy(Auto.click_element({ "battle/give_up_assets.png" }, {  }))'
                ' or py.truthy(Auto.click_element({ "battle/normal_give_up_assets.png" }, {  })) then\n'
                '            break\n'
                '        end\n'
                '        if (not py.truthy(Auto.find_element({ "home/drive_assets.png" }, {  })))'
                ' and (not py.truthy(Auto.find_element({ "home/window_assets.png" }, {  })))'
                ' and py.truthy(Auto.click_element({ "battle/setting_assets.png" }, {  })) then'
            )
            if old in out:
                out = out.replace(old, new, 1)
        elif self.mod == "event_handling":
            marker = "EventHandling.ACTION_RETRY_INTERVAL = 0.75"
            if marker in out:
                out = out.replace(
                    marker,
                    marker + "\nEventHandling.JUDGMENT_VERY_HIGH_THRESHOLD = 0.85",
                    1,
                )
            insert_before = "EventHandling.decision_event_handling_ocr = function(self, now)"
            if insert_before in out:
                judgment_lua = '''EventHandling.judgment_event_handling = function(self)
    local now = Auto.now_s()
    if (not py.truthy(Auto.find_language_text({ { "判定阈值", "判定闻值" }, { "check threshold" } }, {  }))) then
        return false
    end
    if (not py.truthy(py.mcall(self, "_can_retry", py.pack(now)))) then
        return true
    end
    local sc = (py.num(cfg.set_win_size) / py.num(1440))
    local button_crop = py.tup(2000 * sc, 1200 * sc, 2560 * sc, 1440 * sc)
    local perform_btn = Auto.find_language_text({ { "进行判定", "开始判定" }, { "perform the check", "perform check" } }, { my_crop = button_crop })
    if py.truthy(perform_btn) then
        do local _ = Auto.mouse_click({ py.sub(perform_btn, 0), py.sub(perform_btn, 1) }, {  }) end
        self.last_action_time = now
        do local _ = py.log_level("info", "新版判定事件：点击进行判定", nil) end
        return true
    end
    local continue_btn = Auto.find_language_text({ { "继续", "确定", "确认" }, { "continue", "proceed", "confirm" } }, { my_crop = button_crop })
    if py.truthy(continue_btn) then
        do local _ = Auto.mouse_click({ py.sub(continue_btn, 0), py.sub(continue_btn, 1) }, {  }) end
        self.last_action_time = now
        do local _ = py.log_level("info", "新版判定事件：点击继续", nil) end
        return true
    end
    local skip_pos = Auto.find_element({ "event/skip_assets.png" }, { threshold = 0.75 })
    if (not py.truthy(skip_pos)) then
        return false
    end
    local result_txt = Auto.find_language_text({ { "判定失败", "判定成功" }, { "check failed", "check succeeded" } }, {  })
    if py.truthy(result_txt) then
        do local _ = Auto.mouse_click({ py.sub(skip_pos, 0), py.sub(skip_pos, 1) }, {  }) end
        self.last_action_time = now
        do local _ = py.log_level("info", "新版判定事件：判定结果出现，点击 SKIP", nil) end
        return true
    end
    local title = Auto.find_language_text({ { "应该让谁完成", "让谁完成", "选择一位罪人" }, { "who should", "choose a sinner" } }, {  })
    if (not py.truthy(title)) then
        return false
    end
    if self.sinner_bbox == nil then
        local bbox_img = Auto.load_image("event/all_sinner_bbox.png")
        if bbox_img ~= nil then
            self.sinner_bbox = Auto.get_bbox(bbox_img)
        end
    end
    local best_pos = nil
    local is_fallback = false
    if py.truthy(Auto.take_screenshot({  }, { gray = false })) then
        Auto.black_out_red(self.sinner_bbox)
        local c = Auto.find_element({ "event/very_high.png" }, { find_type = "image_with_multiple_targets", threshold = self.JUDGMENT_VERY_HIGH_THRESHOLD, my_crop = self.sinner_bbox })
        if py.truthy(c) and py.gt(py.len(c), 0) then best_pos = py.sub(c, 0) end
        if not py.truthy(best_pos) then
            c = Auto.find_element({ "event/high.png" }, { find_type = "image_with_multiple_targets", threshold = self.SUCCESS_LEVEL_THRESHOLD, my_crop = self.sinner_bbox })
            if py.truthy(c) and py.gt(py.len(c), 0) then best_pos = py.sub(c, 0) end
        end
        if not py.truthy(best_pos) then
            c = Auto.find_element({ "event/normal.png" }, { find_type = "image_with_multiple_targets", threshold = self.SUCCESS_LEVEL_THRESHOLD, my_crop = self.sinner_bbox })
            if py.truthy(c) and py.gt(py.len(c), 0) then best_pos = py.sub(c, 0) end
        end
    end
    if not py.truthy(best_pos) then
        do local _ = Auto.take_screenshot({  }, {  }) end
        local c = Auto.find_element({ "event/low.png" }, { find_type = "image_with_multiple_targets", threshold = self.SUCCESS_LEVEL_THRESHOLD, my_crop = self.sinner_bbox })
        if py.truthy(c) and py.gt(py.len(c), 0) then best_pos = py.sub(c, 0) end
        if not py.truthy(best_pos) then
            c = Auto.find_element({ "event/very_low.png" }, { find_type = "image_with_multiple_targets", threshold = self.SUCCESS_LEVEL_THRESHOLD, my_crop = self.sinner_bbox })
            if py.truthy(c) and py.gt(py.len(c), 0) then best_pos = py.sub(c, 0) end
        end
    end
    if not py.truthy(best_pos) then
        best_pos = py.tup((150 + 140 * self.fallback_offset) * sc, 1300 * sc)
        is_fallback = true
    end
    if is_fallback then
        do local _ = Auto.mouse_click({ py.sub(best_pos, 0), py.sub(best_pos, 1) }, {  }) end
    else
        do local _ = Auto.mouse_click({ py.sub(best_pos, 0) + 20 * sc, py.sub(best_pos, 1) + 60 * sc }, {  }) end
    end
    self.last_action_time = now
    self.fallback_offset = py.mod(py.add(self.fallback_offset, 1), self.SINNER_COUNT)
    do local _ = py.log_level("info", "新版判定事件：已选择罪人卡片", nil) end
    return true
end
'''
                out = out.replace(insert_before, judgment_lua + insert_before, 1)
        elif self.mod == "battle":
            old_b = 'if py.truthy(Auto.click_element({ "event/continue_assets.png" }, {  })) then'
            new_b = (
                'if py.truthy(py.mcall(event_handling, "judgment_event_handling", py.pack())) then\n'
                '                    break\n'
                '                end\n'
                '                if py.truthy(Auto.click_element({ "event/continue_assets.png" }, {  })) then'
            )
            if old_b in out:
                out = out.replace(old_b, new_b, 1)
        elif self.mod == "mirror":
            init_marker = "self.first_battle = true"
            if init_marker in out:
                out = out.replace(
                    init_marker,
                    init_marker + "\nself.claim_chain = false\nself.claim_chain_steps = 0",
                    1,
                )
            retry_marker = 'if py.truthy(((__req_mod_retry.retry() == false))) then\n            return false\n        end'
            if retry_marker in out:
                out = out.replace(
                    retry_marker,
                    retry_marker
                    + '\n        if py.truthy(py.mcall(self, "claim_pending_rewards", py.pack())) then\n'
                    + '            loop_count = py.minus(loop_count, 1)\n'
                    + '            break\n'
                    + '        end',
                    1,
                )
            run_marker = "Mirror.run = function(self)"
            if run_marker in out:
                claim_lua = '''Mirror.claim_pending_rewards = function(self)
    if py.truthy(cfg.save_rewards) then
        self.claim_chain = false
        self.claim_chain_steps = 0
        return false
    end
    local in_lobby = py.truthy(Auto.find_language_text({ { "西西弗之镜", "探索状态" }, { "mirror dungeon" } }, {  }))
    local pending_entry = Auto.find_language_text({ { "待领取奖励", "待领取" }, { "pending reward" } }, {  })
    if py.truthy(pending_entry) then
        if self.claim_chain_steps >= 15 then
            self.claim_chain = false
            self.claim_chain_steps = 0
            do local _ = py.log_level("warn", "镜牢大厅：待领取奖励处理超过最大步数，放弃本次链式领取", nil) end
            return false
        end
        self.claim_chain = true
        self.claim_chain_steps = self.claim_chain_steps + 1
        do local _ = Auto.mouse_click({ py.sub(pending_entry, 0), py.sub(pending_entry, 1) }, {  }) end
        do local _ = Auto.sleep(0.6) end
        do local _ = py.log_level("info", "镜牢大厅：发现待领取奖励，点击领取入口", nil) end
        return true
    end
    if (not py.truthy(self.claim_chain)) then
        return false
    end
    if self.claim_chain_steps >= 15 then
        self.claim_chain = false
        self.claim_chain_steps = 0
        do local _ = py.log_level("warn", "镜牢大厅：待领取奖励链超过15步，终止", nil) end
        return false
    end
    self.claim_chain_steps = self.claim_chain_steps + 1
    local rewards_title = Auto.find_language_text({ { "探索结束奖励", "获得奖励", "每周加成", "等级提升", "通行证" }, { "rewards acquired", "exploration end reward", "battle pass" } }, {  })
    if py.truthy(rewards_title) then
        if py.truthy(cfg.no_weekly_bonuses) then
            local no_bonus = Auto.find_language_text({ { "不领取", "跳过加成", "不消耗" }, { "do not claim", "skip bonus" } }, {  })
            if py.truthy(no_bonus) then
                do local _ = Auto.mouse_click({ py.sub(no_bonus, 0), py.sub(no_bonus, 1) }, {  }) end
                do local _ = Auto.sleep(0.6) end
                return true
            end
        elseif py.truthy(self.hard_mode) and py.truthy(cfg.hard_mirror_single_bonuses) then
            local single_bonus = Auto.find_language_text({ { "普通加成", "单倍加成", "领取一次" }, { "normal bonus", "single bonus" } }, {  })
            if py.truthy(single_bonus) then
                do local _ = Auto.mouse_click({ py.sub(single_bonus, 0), py.sub(single_bonus, 1) }, {  }) end
                do local _ = Auto.sleep(0.6) end
                return true
            end
        end
    end
    local claim_button = py.truthy(rewards_title) and Auto.find_language_text({ "领取", "claim" }, {  }) or false
    if py.truthy(claim_button) then
        do local _ = Auto.mouse_click({ py.sub(claim_button, 0), py.sub(claim_button, 1) }, {  }) end
        do local _ = Auto.sleep(0.6) end
        do local _ = py.log_level("info", "镜牢大厅：点击领取探索结束奖励", nil) end
        return true
    end
    local confirm_button = py.truthy(rewards_title) and Auto.find_language_text({ "确认", "confirm" }, {  }) or false
    if py.truthy(confirm_button) then
        do local _ = Auto.mouse_click({ py.sub(confirm_button, 0), py.sub(confirm_button, 1) }, {  }) end
        do local _ = Auto.sleep(0.6) end
        do local _ = py.log_level("info", "镜牢大厅：确认奖励弹窗", nil) end
        return true
    end
    if py.truthy(Auto.click_element({ "mirror/claim_reward/rewards_acquired_assets.png" }, {  })) then
        do local _ = Auto.sleep(0.6) end
        do local _ = py.log_level("info", "镜牢大厅：点击奖励确认按钮", nil) end
        return true
    end
    local skip_button = py.truthy(rewards_title) and Auto.find_language_text({ "跳过", "skip" }, {  }) or false
    if py.truthy(skip_button) then
        do local _ = Auto.mouse_click({ py.sub(skip_button, 0), py.sub(skip_button, 1) }, {  }) end
        do local _ = Auto.sleep(0.6) end
        do local _ = py.log_level("info", "镜牢大厅：跳过奖励升级提示", nil) end
        return true
    end
    if in_lobby then
        self.claim_chain = false
        self.claim_chain_steps = 0
        do local _ = py.log_level("info", "镜牢大厅：待领取奖励已处理完毕", nil) end
    end
    return false
end
'''
                out = out.replace(run_marker, claim_lua + run_marker, 1)
            old_m_ev = 'if py.truthy(Auto.click_element({ "event/continue_assets.png" }, {  })) then'
            new_m_ev = (
                'if py.truthy(py.mcall(event_handling, "judgment_event_handling", py.pack())) then\n'
                '            break\n'
                '        end\n'
                '        if py.truthy(Auto.click_element({ "event/continue_assets.png" }, {  })) then'
            )
            if old_m_ev in out:
                out = out.replace(old_m_ev, new_m_ev, 1)
        return out

    def is_skipped_import(self, name: str) -> bool:
        # `retry` module name collision with function `retry` in retry.py:
        # functions are named `retry`, module itself is also `retry` - fine.
        return False

    def collect_module_symbols(self):
        # Pre-register constants and function names in module scope so forward references resolve.
        for n in self.tree.body:
            if isinstance(n, ast.FunctionDef):
                fs = MODULE_SIGS[self.mod].get(n.name)
                self.scope.declare(n.name, ("func", fs))
            elif isinstance(n, ast.ClassDef):
                self.scope.declare(n.name, ("class", n.name))
            elif isinstance(n, ast.Assign):
                for t in n.targets:
                    if isinstance(t, ast.Name):
                        self.scope.declare(t.id, ("modconst", t.id))
            elif isinstance(n, ast.AnnAssign) and isinstance(n.target, ast.Name):
                self.scope.declare(n.target.id, ("modconst", n.target.id))

        # `battle` package export & `event_handling` package export for other modules:
        if self.mod == "battle":
            self.scope.declare("battle", ("singleton", "battle"))
        if self.mod == "event_handling":
            # module has class `EventHandling`, methods `self.event_handling`? In mirror.py `self.event_handling`
            # is a method on Mirror, separate. Inside event_handling module itself, `event_handling` global is singleton.
            pass

    def process_imports(self, body):
        """Turn Python imports into scope symbol mappings + local lazy bindings."""
        aliases = []
        for stmt in body:
            nodes = []
            if isinstance(stmt, (ast.Import, ast.ImportFrom)):
                nodes = [stmt]
            elif isinstance(stmt, ast.Try):
                for sub in stmt.body + sum([h.body for h in stmt.handlers], []) + stmt.orelse:
                    if isinstance(sub, (ast.Import, ast.ImportFrom)):
                        nodes.append(sub)
            for node in nodes:
                if isinstance(node, ast.Import):
                    for a in node.names:
                        nm = a.asname or a.name.split(".")[0]
                        top = a.name.split(".")[0]
                        if top in ("winreg", "win32api", "win32con", "win32process", "psutil", "numpy", "cv2", "onnxruntime", "psutil"):
                            self.scope.declare(nm, ("skip_mod", top))
                        elif top == "time":
                            self.scope.declare(nm, ("time_mod",))
                        elif top == "random":
                            self.scope.declare(nm, ("random_mod",))
                        elif top == "re":
                            self.scope.declare(nm, ("re_mod",))
                        elif top == "heapq":
                            self.scope.declare(nm, ("heapq_mod",))
                        elif top == "math":
                            self.scope.declare(nm, ("math_mod",))
                        elif top == "json":
                            self.scope.declare(nm, ("json_mod",))
                        elif top == "os":
                            self.scope.declare(nm, ("os_mod",))
                        elif top == "platform":
                            self.scope.declare(nm, ("platform_mod",))
                        elif top == "datetime":
                            self.scope.declare(nm, ("py_dt_mod",))
                        elif top == "Image":
                            self.scope.declare(nm, ("pil_img",))
                        else:
                            self.scope.declare(nm, ("skip_mod", top))
                elif isinstance(node, ast.ImportFrom):
                    mod = node.module or ""
                    level = node.level or 0
                    if level > 0:
                        # relative import `.retry`, `.task_hooks`
                        if level == 1:
                            base_pkg = self.mod.rsplit(".", 1)[0]
                            # Our module names are flat; map `.retry` by last component.
                            resolved = mod
                        else:
                            resolved = mod
                    else:
                        resolved = mod

                    for a in node.names:
                        nm = a.asname or a.name
                        if resolved == "time":
                            if a.name == "sleep":
                                self.time_imports[nm] = 'sleep'
                            elif a.name in ("time", "monotonic"):
                                self.time_imports[nm] = 'time' 
                            else:
                                self.scope.declare(nm, ("skip_sym", a.name))
                        elif resolved == "math" and a.name == "ceil":
                            self.scope.declare(nm, ("py_alias", "math.ceil"))
                            aliases.append((nm, "math.ceil"))
                        elif resolved == "re":
                            self.scope.declare(nm, ("re_fn", a.name))
                        elif resolved == "functools" and a.name == "lru_cache":
                            self.scope.declare(nm, ("skip_sym", "lru_cache"))
                        elif resolved == "heapq":
                            self.scope.declare(nm, ("heapq_fn", a.name))
                            aliases.append((nm, f"py.{('heap' + a.name[0].upper() + a.name[1:]) if False else ('heappush' if a.name == 'heappush' else 'heappop')}"))
                        elif resolved == "enum" and a.name == "Enum":
                            self.scope.declare(nm, ("py_alias", "Enum"))
                        elif resolved == "dataclasses" and a.name == "dataclass":
                            self.scope.declare(nm, ("skip_sym", "dataclass"))
                        elif resolved == "random":
                            self.scope.declare(nm, ("skip_sym", a.name))
                        elif resolved.startswith("module.automation"):
                            if a.name == "auto":
                                self.scope.declare(nm, ("py_alias", "auto"))
                            elif a.name == "TextMatchResult":
                                self.scope.declare(nm, ("py_alias", "TextMatchResult"))
                        elif resolved == "module.config":
                            if a.name == "cfg":
                                self.scope.declare(nm, ("py_alias", "cfg"))
                            elif a.name == "theme_list":
                                self.scope.declare(nm, ("py_alias", "theme_list"))
                            elif a.name == "TeamSetting":
                                self.scope.declare(nm, ("py_alias", "TeamSetting"))
                        elif resolved == "module.logger" or resolved.startswith("module.logger"):
                            self.scope.declare(nm, ("py_alias", "log"))
                        elif resolved.startswith("module.decorator"):
                            self.scope.declare(nm, ("skip_sym", a.name))
                        elif resolved == "module.ocr" or a.name == "ocr":
                            self.scope.declare(nm, ("ocr_obj",))
                        elif resolved == "utils.path_manager" and a.name == "path_manager":
                            self.scope.declare(nm, ("py_alias", "path_manager"))
                        elif resolved == "utils.image_utils" and a.name == "ImageUtils":
                            self.scope.declare(nm, ("py_alias", "ImageUtils"))
                        elif resolved == "utils.os_flags" and a.name == "IS_WINDOWS":
                            self.scope.declare(nm, ("const_val", "false"))
                        elif resolved == "utils.utils":
                            if a.name in ("get_day_of_week", "calculate_the_teams", "check_hard_mirror_time"):
                                self.scope.declare(nm, ("py_alias", f"py.{a.name}"))
                                aliases.append((nm, f"py.{a.name}"))
                            elif a.name == "check_game_running":
                                self.scope.declare(nm, ("py_alias", "Auto.check_game_running"))
                                aliases.append((nm, "Auto.check_game_running"))
                            elif a.name == "find_skill3":
                                self.scope.declare(nm, ("py_alias", "Auto.find_skill3"))
                                aliases.append((nm, "Auto.find_skill3"))
                            else:
                                self.scope.declare(nm, ("py_alias", "nil"))
                        elif resolved == "module.my_error.my_error":
                            self.scope.declare(nm, ("exc_name", a.name))
                            aliases.append((nm, lua_str(a.name)))
                        elif resolved == "module.game_and_screen":
                            self.scope.declare(nm, ("skip_sym", a.name))
                        elif resolved.startswith("module.game_and_screen.") or resolved.startswith("module.system_actions") or resolved == "playsound3":
                            self.scope.declare(nm, ("skip_sym", a.name))
                        elif level == 1 and resolved == "retry":
                            self.direct_mod_refs.add("retry")
                            self.lazy_fn_owner[clean_name(nm)] = ("retry", a.name)
                            self.scope.declare(nm, ("py_alias", f"__req_mod_retry.{a.name}"))
                            self.pending_lazy[clean_name(nm)] = f"py.lazy('retry', '{a.name}')"
                        elif resolved == "task_hooks" and a.name == "get_task_hooks":
                            self.scope.declare(nm, ("get_hooks_fn",))
                            self.w(f"local {clean_name(nm)} = function() return {{ on_enkephalin_stall = function(msg) log.error(msg); error('cannotOperateGameError: ' .. tostring(msg), 0) end, on_hdr_warning = nil, on_mirror_progress = nil, on_mirror_finished = nil, on_task_completed = nil }} end")
                        elif level == 1 and resolved in DOTTED_TO_MOD:
                            target_mod = DOTTED_TO_MOD[resolved]
                            if (self.mod, target_mod) in ALLOWED_LITERAL_REQUIRE:
                                self.direct_mod_refs.add(target_mod)
                                self.lazy_fn_owner[clean_name(nm)] = (target_mod, a.name)
                                self.scope.declare(nm, ("py_alias", f"__req_mod_{target_mod}.{a.name}"))
                                self.pending_lazy[clean_name(nm)] = f"py.lazy('{target_mod}', '{a.name}')"
                            else:
                                self.scope.declare(nm, ("lazy_fn", target_mod, a.name))
                                self.lazy_fn_owner[clean_name(nm)] = (target_mod, a.name)
                                self.pending_lazy[clean_name(nm)] = f'py.lazy("{target_mod}", "{a.name}")'
                        elif resolved == "tasks.base.task_hooks":
                            if a.name == "get_task_hooks":
                                self.scope.declare(nm, ("get_hooks_fn",))
                                aliases.append((nm, 'function() return { on_enkephalin_stall = function(msg) log.error(msg); error("cannotOperateGameError: " .. tostring(msg), 0) end, on_hdr_warning = nil, on_mirror_progress = nil, on_mirror_finished = nil, on_task_completed = nil } end'))
                            else:
                                self.scope.declare(nm, ("skip_sym", a.name))
                        elif resolved == "tasks.base.retry_monitor":
                            self.scope.declare(nm, ("py_alias", clean_name(nm)))
                            self.w(f"local {clean_name(nm)} = {{ start = function() Auto.retry_monitor_start() end, stop = function() Auto.retry_monitor_stop() end }}")
                        elif resolved == "tasks.battle.enemy_skill_detector" and a.name == "find_enemy_skills":
                            self.scope.declare(nm, ("py_alias", "Auto.find_enemy_skills"))
                            aliases.append((nm, "Auto.find_enemy_skills"))
                        elif resolved == "tasks.base" and a.name == "update_model_for_retry":
                            self.scope.declare(nm, ("local_custom_fn", "update_model_for_retry"))
                            _fs = FuncSig.__new__(FuncSig)
                            _fs.param_defs = [("remaining", None), ("normal_at", ast.Constant(value=20)), ("aggressive_at", ast.Constant(value=10))]
                            _fs.kwonly = []
                            _fs.vararg = None
                            _fs.kwarg = None
                            self._um_fs = _fs
                            self.w("local update_model_for_retry = function(remaining, normal_at, aggressive_at)")
                            self.w("    normal_at = normal_at or 20")
                            self.w("    aggressive_at = aggressive_at or 10")
                            self.w("    if remaining < aggressive_at then Auto.set_model('aggressive')")
                            self.w("    elseif remaining < normal_at then Auto.set_model('normal') end")
                            self.w("end")
                            self.module_exports["update_model_for_retry"] = "update_model_for_retry"
                        elif (resolved, a.name) in PKG_IMPORT_MAP:
                            target_mod, field = PKG_IMPORT_MAP[(resolved, a.name)]
                            if target_mod == "mirror_const":
                                self.scope.declare(nm, ("py_alias", f"py_const.{field}"))
                                aliases.append((nm, f"py_const.{field}"))
                            else:
                                if (self.mod, target_mod) in ALLOWED_LITERAL_REQUIRE:
                                    self.direct_mod_refs.add(target_mod)
                                self.scope.declare(nm, ("singleton", field))
                                aliases.append((nm, None))
                                # Always use lazy_singleton proxy so module load order never matters and
                                # cross-module singleton references never create require cycles.
                                self.pending_lazy[clean_name(nm)] = f'py.lazy_singleton("{target_mod}", "{field}")'
                        elif resolved in DOTTED_TO_MOD:
                            target_mod = DOTTED_TO_MOD[resolved]
                            if target_mod == self.mod:
                                # importing from self (e.g. `from tasks.base.retry import ...` inside retry)
                                is_own = a.name in MODULE_SIGS.get(self.mod, {}) or a.name in CLASSES_BY_MOD.get(self.mod, {})
                                if is_own:
                                    self.scope.declare(nm, ("func" if a.name in MODULE_SIGS.get(self.mod, {}) else "class", MODULE_SIGS.get(self.mod, {}).get(a.name) if a.name in MODULE_SIGS.get(self.mod, {}) else a.name))
                                else:
                                    self.scope.declare(nm, ("py_alias", f"__lazy_self_{nm}"))
                                    self.w(f"local {clean_name(nm)} = py.get_mod('{self.mod}') and py.get_mod('{self.mod}')['{a.name}']")
                                continue
                            is_cls = a.name in CLASSES_BY_MOD.get(target_mod, {})
                            if (self.mod, target_mod) in ALLOWED_LITERAL_REQUIRE:
                                self.direct_mod_refs.add(target_mod)
                                if is_cls:
                                    self.scope.declare(nm, ("py_alias", f"__req_mod_{target_mod}.{a.name}"))
                                    self.pending_lazy[clean_name(nm)] = f"__req_mod_{target_mod}.{a.name}"
                                else:
                                    self.scope.declare(nm, ("py_alias", f"__req_mod_{target_mod}.{a.name}"))
                                    self.pending_lazy[clean_name(nm)] = f"py.lazy('{target_mod}', '{a.name}')"
                                    self.lazy_fn_owner[clean_name(nm)] = (target_mod, a.name)
                            else:
                                if is_cls:
                                    self.scope.declare(nm, ("lazy_cls", target_mod, a.name))
                                    self.pending_lazy[clean_name(nm)] = f'py.lazy_val("{target_mod}", "{a.name}")'
                                else:
                                    self.scope.declare(nm, ("lazy_fn", target_mod, a.name))
                                    self.pending_lazy[clean_name(nm)] = f'py.lazy("{target_mod}", "{a.name}")'
                                    self.lazy_fn_owner[clean_name(nm)] = (target_mod, a.name)
                        elif resolved in ("tasks.battle", "tasks.event", "tasks.base", "tasks.mirror"):
                            # `from tasks.base.retry import ...` handled above; leftover like `from tasks.mirror import ...`
                            if a.name in ("fusion_result", "must_be_abandoned", "must_purchase"):
                                self.scope.declare(nm, ("py_alias", f"py_const.{a.name}"))
                                aliases.append((nm, f"py_const.{a.name}"))
                            else:
                                self.scope.declare(nm, ("skip_sym", a.name))
                        else:
                            # imports from non-transpiled modules (onnxruntime, MumuControl, etc.) inside functions
                            # mark as skip symbol returning nil function.
                            self.scope.declare(nm, ("skip_sym", a.name))
        # Bind simple aliases (`aliases` list) into locals when not already emitted via pending_lazy
        emitted = set()
        for nm, expr in aliases:
            if expr is None:
                continue
            key = clean_name(nm)
            if key in emitted:
                continue
            emitted.add(key)
            if nm in self.pending_lazy and expr == "sleep":
                continue
            if expr == "time":
                self.w(f"local {key} = function() return Auto.now_s() end")
                self.scope.declare(nm, ("py_alias", key))
            elif isinstance(expr, str) and (expr.startswith("math.") or expr in ("sleep", "py.get_day_of_week", "py.calculate_the_teams", "py.check_hard_mirror_time", "Auto.check_game_running", "Auto.find_skill3", "py.heappush", "py.heappop")):
                self.w(f"local {key} = {expr}")
                if expr == "sleep":
                    self.scope.declare(nm, ("py_alias", "sleep"))
            elif expr in ("TextMatchResult", "TeamSetting", "Enum"):
                pass  # handled in Call / isinstance special-cases
            else:
                self.w(f"local {key} = {expr}")

        # Bind `time`-module imported helpers to real locals so shadowing/global names never break.
        for nm_t, kind_t in list(self.time_imports.items()):
            cn = clean_name(nm_t)
            if kind_t == 'time':
                self.w(f"local {cn} = function() return Auto.now_s() end")
                self.scope.declare(nm_t, ("py_alias", cn))
            elif kind_t == 'sleep':
                self.w(f"local {cn} = function(sec) Auto.sleep(sec) end")
                self.scope.declare(nm_t, ("py_alias", cn))

    # ---------- AST helpers ----------
    def is_none_const(self, node):
        return isinstance(node, ast.Constant) and node.value is None

    def is_auto_expr(self, node) -> bool:
        if isinstance(node, ast.Name) and node.id == "auto":
            return True
        info = self.scope.lookup(node.id) if isinstance(node, ast.Name) else None
        return info is not None and info[0] == "py_alias" and info[1] == "auto"

    def is_cfg_expr(self, node) -> bool:
        if isinstance(node, ast.Name) and node.id == "cfg":
            return True
        info = self.scope.lookup(node.id) if isinstance(node, ast.Name) else None
        if info and info[0] == "py_alias" and info[1] == "cfg":
            return True
        if isinstance(node, ast.Attribute) and node.attr == "config" and self.is_cfg_expr(node.value):
            return True
        return False

    def name_expr(self, name: str) -> str:
        info = self.scope.lookup(name)
        if info is None:
            # Predeclared function-scope local?
            return clean_name(name)
        kind = info[0]
        if kind in ("var", "func", "class", "modconst", "loopvar"):
            return clean_name(name)
        if kind == "py_alias":
            return info[1]
        if kind == "lazy_fn":
            return f'py.lazy("{info[1]}", "{info[2]}")'
        if kind == "lazy_cls":
            return f'py.lazy_val("{info[1]}", "{info[2]}")'
        if kind == "singleton":
            return f'py.get_mod("{"battle" if info[1] == "battle" else "event_handling"}").{info[1]}'
        if kind == "py_time_fn":
            return "function() return Auto.now_s() end"
        if kind == "py_time_sleep":
            return "Auto.sleep"
        if kind == "const_val":
            return info[1]
        if kind == "exc_name":
            return lua_str(info[1])
        if kind in ("skip_sym", "skip_mod"):
            return f'__skip_sym'
        if kind == "local_custom_fn":
            return clean_name(name)
        if kind == "re_fn":
            return f"py.{info[1] if info[1] in ('match', 'search', 'fullmatch', 'sub') else ('re_' + info[1])}"
        if kind == "heapq_fn":
            return "py.heappush" if info[1] == "heappush" else "py.heappop"
        if kind == "time_mod":
            return "py.time_mod"
        if kind == "random_mod":
            return "py.random_mod"
        if kind == "re_mod":
            return "py.re_mod"
        if kind == "heapq_mod":
            return "py.heapq_mod"
        if kind == "math_mod":
            return "math"
        if kind == "json_mod":
            return "json"
        if kind == "os_mod":
            return "py.os_mod"
        if kind == "platform_mod":
            return "py.platform_mod"
        if kind == "py_dt_mod":
            return "py.datetime"
        if kind == "ocr_obj":
            return "py.ocr_obj"
        if kind == "pil_img":
            return "py.PIL_Image"
        return clean_name(name)

    # ---------- Module-level assignments ----------
    def emit_module_assign(self, node):
        if isinstance(node, ast.AnnAssign):
            targets = [node.target]
            value = node.value
        else:
            targets = node.targets
            value = node.value
        if value is None:
            return
        # Only module-level simple Name assignments
        if len(targets) != 1 or not isinstance(targets[0], ast.Name):
            return
        name = targets[0].id
        sym = self.scope.lookup_local_only(name)
        if sym and sym[0] in ("skip_sym", "skip_mod", "py_alias", "lazy_fn", "lazy_cls", "singleton"):
            return
        val = self.expr(value)
        cname = clean_name(name)
        if cname in getattr(self, "_hoisted_module_locals", set()):
            self.w(f"{cname} = {val}")
        else:
            self.w(f"local {cname} = {val}")
        self.scope.declare(name, ("modconst", cname))
        self.module_exports[name] = cname

    # ---------- Class emission ----------
    def is_dataclass(self, node: ast.ClassDef) -> bool:
        return any("dataclass" in ast.unparse(d) for d in node.decorator_list)

    def emit_class(self, node: ast.ClassDef, target_var: str, scope_parent: Scope):
        cname = target_var
        bases = [ast.unparse(b) for b in node.bases]
        is_enum = "Enum" in bases
        is_exc = any(b in ("Exception", "BaseException") for b in bases) or node.name == "RestartGame"

        if is_enum:
            spec = []
            order = []
            for item in node.body:
                if isinstance(item, ast.Assign) and isinstance(item.targets[0], ast.Name):
                    k = item.targets[0].id
                    order.append(k)
                    spec.append(f"{k} = {self.expr(item.value)}")
            self.w(f"{cname} = py.enum_class({lua_str(node.name)}, {{ {', '.join(spec)} }}, {{ {', '.join(lua_str(k) for k in order)} }})")
            self.scope.declare(node.name, ("class", node.name))
            return

        if is_exc:
            self.w(f"{cname} = {lua_str(node.name)}")
            self.scope.declare(node.name, ("exc_name", node.name))
            return

        self.w(f"{cname} = {{}}")
        self.w(f"{cname}.__name = {lua_str(node.name)}")
        self.w(f"{cname}.__mt = {{ __index = {cname}, __cls = true, __cls_table = {cname}, __cls_name = {lua_str(node.name)} }}")
        self.w(f"{cname}.new = function(...)")
        self.w("    local self_obj = setmetatable({}, { __index = " + cname + ", __cls = true, __cls_table = " + cname + ", __cls_name = " + lua_str(node.name) + " })")
        if any(isinstance(m, ast.FunctionDef) and m.name == "__init__" for m in node.body):
            self.w("    local __r = self_obj:__init__(...)")
            self.w("    if __r ~= nil then return __r end")
        elif self.is_dataclass(node):
            self.w("    self_obj:__init__(...)")
            self.w("    return self_obj")
            self.w("end")
            # emit synthesized __init__ for dataclass with args
            fields = [(it.target.id, it.value) for it in node.body if isinstance(it, ast.AnnAssign) and isinstance(it.target, ast.Name)]
            params = ", ".join(clean_name(f[0]) for f in fields)
            self.w(f"{cname}.__init__ = function(self_obj, {params})")
            for fname, fval in fields:
                dv = self.expr(fval) if fval else "nil"
                self.w(f"    if {clean_name(fname)} == nil then {clean_name(fname)} = {dv} end")
                self.w(f"    self_obj.{clean_name(fname)} = {clean_name(fname)}")
            self.w("end")
            self.w(f"setmetatable({cname}, {{ __call = function(cls, ...) return cls.new(...) end }})")
            self.scope.declare(node.name, ("class", node.name))
            self.emit_class_body_members(node, cname, scope_parent)
            return
        self.w("    return self_obj")
        self.w("end")
        self.w(f"setmetatable({cname}, {{ __call = function(cls, ...) return cls.new(...) end }})")

        self.scope.declare(node.name, ("class", node.name))
        self.emit_class_body_members(node, cname, scope_parent)

    def emit_class_body_members(self, node: ast.ClassDef, cname: str, scope_parent: Scope):
        # Pre-scan method names into class scope so `Battle.foo` static calls resolve.
        cls_scope = Scope("class", scope_parent)
        prev_scope = self.scope
        self.scope = cls_scope
        for m in node.body:
            if isinstance(m, ast.FunctionDef):
                decs = [ast.unparse(d) for d in m.decorator_list]
                st = "staticmethod" in decs
                fs = FuncSig(m, owner_class=node.name, is_static=st, is_method=True)
                cls_scope.declare(m.name, ("method", fs, cname))

        for item in node.body:
            if isinstance(item, ast.ClassDef):
                self.emit_class(item, f"{cname}.{clean_name(item.name)}", cls_scope)
            elif isinstance(item, ast.Assign):
                for t in item.targets:
                    if isinstance(t, ast.Name):
                        self.w(f"{cname}.{clean_name(t.id)} = {self.expr(item.value)}")
            elif isinstance(item, ast.AnnAssign) and isinstance(item.target, ast.Name):
                if item.value is not None:
                    self.w(f"{cname}.{clean_name(item.target.id)} = {self.expr(item.value)}")
            elif isinstance(item, ast.FunctionDef):
                mname = clean_name(item.name)
                if item.name == "_click_first_hit" and node.name == "EventHandling":
                    self.w(f"{cname}._click_first_hit = function(self, assets, now)")
                    self.w("    for _, asset in ipairs(py.iter_list(assets)) do")
                    self.w("        local pos = Auto.find_element({ target = asset, threshold = self.SUCCESS_LEVEL_THRESHOLD, my_crop = self.sinner_bbox })")
                    self.w("        if py.truthy(pos) then")
                    self.w("            auto.mouse_action_with_pos({ { py.sub(pos, 0), py.sub(pos, 1) } }, { offset = false })")
                    self.w("            self.last_action_time = now; self.fallback_offset = 0; return true")
                    self.w("        end")
                    self.w("    end")
                    self.w("    return false")
                    self.w("end")
                    continue
                decs = [ast.unparse(d) for d in item.decorator_list]
                is_static = "staticmethod" in decs
                if item.name in ("__init__",):
                    target_var = f"{cname}.{mname}"
                    self.emit_function(item, target_var=target_var, class_name=node.name, scope_parent=cls_scope, method_kind="init", is_static=False)
                elif is_static:
                    target_var = f"{cname}.{mname}"
                    self.emit_function(item, target_var=target_var, class_name=node.name, scope_parent=cls_scope, method_kind="static", is_static=True)
                else:
                    target_var = f"{cname}.{mname}"
                    self.emit_function(item, target_var=target_var, class_name=node.name, scope_parent=cls_scope, method_kind="method", is_static=False)

        # Special: Shop.RestartGame nested exception class assigned as string via emit_class
        self.scope = prev_scope

    # ---------- Stub check ----------
    def custom_stub_body(self, name: str) -> str | None:
        if name not in STUB_RET:
            return None
        return name

    # ---------- Function emission ----------
    def emit_function(self, node: ast.FunctionDef, target_var: str, class_name=None, scope_parent=None,
                      method_kind="func", is_static=False):
        """Emit a Lua function assigned to `target_var` (e.g. `local_name` or `Class.m`)."""
        name = node.name
        fn_scope = Scope("func", scope_parent)
        fn_scope.globals_declared = set()
        # Collect global/nonlocal declarations and assigned names in this function (excluding nested funcs/lambdas/classes)
        assigned = set()
        params_all = [a.arg for a in node.args.args + node.args.kwonlyargs]
        for a in list(node.args.args) + list(node.args.kwonlyargs):
            fn_scope.declare(a.arg, ("var", a.arg))

        for sub in self.walk_own(node.body):
            if isinstance(sub, ast.Global):
                for g in sub.names:
                    fn_scope.globals_declared.add(g)
            elif isinstance(sub, ast.Nonlocal):
                for g in sub.names:
                    fn_scope.nonlocals_declared.add(g)
            elif isinstance(sub, ast.Name) and isinstance(sub.ctx, (ast.Store, ast.Del)):
                assigned.add(sub.id)
            elif isinstance(sub, ast.FunctionDef):
                # nested def name is a local in parent scope (handled via declaration + closure below)
                pass

        # Also handle walrus targets (ast.NamedExpr) - walk_own includes NamedExpr
        for sub in self.walk_own(node.body):
            if isinstance(sub, ast.NamedExpr) and isinstance(sub.target, ast.Name):
                assigned.add(sub.target.id)

        # Parameter defaults & Function signature
        fs = FuncSig(node, owner_class=class_name, is_static=is_static, is_method=(method_kind == "method"))
        fsig_names = [a.arg for a in node.args.args]
        kw_defaults = [(a.arg, d) for a, d in zip(node.args.kwonlyargs, node.args.kw_defaults)]

        # Build Lua parameter list
        lua_params = []
        if method_kind in ("method", "init"):
            lua_params.append("self")
        lua_params.extend(clean_name(a.arg) for a in node.args.args if not (method_kind in ("method", "init") and a.arg == "self"))
        # kwonly params:
        for k, _ in kw_defaults:
            lua_params.append(clean_name(k))
        # vararg for _time_call or general:
        extra_tail = []
        if node.args.vararg:
            extra_tail.append("...")
        lua_param_str = ", ".join(lua_params + extra_tail) if (lua_params or extra_tail) else ""

        # Register in parent scope (for nested functions) and self-scope
        if node.parent_is_local if hasattr(node, "parent_is_local") else False:
            pass
        self.scope.declare(name, ("func", MODULE_SIGS.get(self.mod, {}).get(name)))

        # Stub special functions cleanly
        stub_name = self.custom_stub_body(name) if method_kind == "func" else None
        if name in ("get_current_enkephalin",):
            self.w(f"{target_var} = function({lua_param_str})" if target_var else f"local function {name}({lua_param_str})")
            self.emit_get_current_enkephalin_body()
            self.w("end")
            return
        if name == "kill_game" and self.mod == "retry":
            self.w(f"{target_var} = function({lua_param_str})")
            self.w("    Auto.kill_game_native()")
            self.w("    Auto.sleep(2)")
            self.w("end")
            return
        if name == "init_game" and self.mod == "script_task_scheme":
            self.w(f"{target_var} = function({lua_param_str})")
            self.w('    log.debug("初始化游戏")')
            self.w("    Auto.init_input()")
            self.w("    if not Auto.check_game_running() then")
            self.w('        local target = (cfg and type(cfg.game_path) == "string" and cfg.game_path ~= "") and cfg.game_path or "steam://rungameid/1973530"')
            self.w('        log.info("检测到游戏未运行，正在启动: " .. target)')
            self.w("        Auto.launch(target)")
            self.w("        local deadline = Auto.now_s() + 90")
            self.w("        local started = false")
            self.w("        while Auto.now_s() < deadline do")
            self.w("            Auto.sleep(2)")
            self.w("            if Auto.check_game_running() then started = true; break end")
            self.w("        end")
            self.w("        if not started then")
            self.w('            log.error("启动游戏超时（90s 内未检测到 LimbusCompany 窗口）")')
            self.w("            return false")
            self.w("        end")
            self.w("    end")
            self.w("    Auto.take_screenshot({})")
            self.w("    return true")
            self.w("end")
            return
        if name == "identify_nodes":
            self.w(f"{target_var} = function(bus_x)")
            self.w("    return Auto.identify_nodes(bus_x)")
            self.w("end")
            return
        if name == "_click_first_hit" and class_name == "EventHandling":
            pass
        if name == "black_out_red":
            self.w(f"{target_var} = function({lua_param_str})")
            bbox_p = lua_params[1] if len(lua_params) >= 2 else "bbox"
            self.w(f"    Auto.black_out_red({bbox_p})")
            self.w("    return nil")
            self.w("end")
            return
        if name == "deal_with_spills":
            # Faithful port of AALC team_formation.py:204-275.
            # bitwise_not -> inRange(220, 255) -> bitwise_not equals threshold=35, invert=false.
            self.w(f"{target_var} = function({lua_param_str})")
            self.w("    local bb = Auto.get_bbox('battle/normal_to_battle_assets.png')")
            self.w("    if not bb then return end")
            self.w("    local scale = py.cfg_get(cfg, 'set_win_size', 1080) / 1440")
            self.w("    local crop = { bb[1], bb[2] - 115 * scale, bb[3], bb[4] - 115 * scale }")
            self.w("    local res = Auto.ocr_img({ __img = true, crop = crop, threshold = 35, invert = false, det_rec = true })")
            self.w("    local txt = table.concat((res and res.txts) or {}, '')")
            self.w("    log.debug('对于配队人数OCR得到：' .. txt)")
            self.w("    if not string.find(txt, '/', 1, true) then return end")
            self.w("    local parts = {}")
            self.w("    for part in string.gmatch(txt, '[^/]+') do parts[#parts + 1] = part end")
            self.w("    if #parts < 2 then return end")
            self.w("    local now_s = string.gsub(parts[#parts - 1], '%D', '')")
            self.w("    local max_s = string.gsub(parts[#parts], '%D', '')")
            self.w("    local now_n = tonumber(now_s)")
            self.w("    local max_n = tonumber(max_s)")
            self.w("    if not (now_n and max_n and now_n > max_n) then return end")
            self.w("    local all_selected = Auto.find_element({ target = 'teams/selected.png', find_type = 'image_with_multiple_targets' }) or {}")
            self.w("    for i = 1, #all_selected do")
            self.w("        local selected = all_selected[i]")
            self.w("        local sx, sy = selected[1], selected[2]")
            self.w("        local order_bbox = { sx - 40 * scale, sy - 120 * scale, sx + 40 * scale, sy - 30 * scale }")
            self.w("        local r2 = Auto.ocr_img({ __img = true, crop = order_bbox, det_rec = true })")
            self.w("        local t2 = table.concat((r2 and r2.txts) or {}, '')")
            self.w("        if t2 == 'G' then t2 = '6' end")
            self.w("        local ord = tonumber(string.match(t2, '%d+'))")
            self.w("        if ord and ord > max_n then")
            self.w("            Auto.mouse_click({ sx, sy })")
            self.w("        end")
            self.w("    end")
            self.w("end")
            return

        if name in STUB_RET and STUB_RET[name] is not None and name not in ("_get_cost",):
            ret = STUB_RET[name]
            self.w(f"{target_var} = function({lua_param_str})")
            self.w(f"    return {ret}")
            self.w("end")
            return

        # Special _time_call simplification
        if name == "_time_call" and class_name == "Mirror":
            self.w(f"{target_var} = function(self, fn, ...)")
            self.w("    local t0 = Auto.now_s()")
            self.w("    local args = { ... }")
            self.w("    local kw = nil")
            self.w("    if #args > 0 and type(args[#args]) == 'table' and args[#args].__py_kw then kw = table.remove(args) end")
            self.w("    local r = py.call_fn_kw(fn, py.pack(unpack(args)), kw)")
            self.w("    return py.tup(r, Auto.now_s() - t0)")
            self.w("end")
            return

        # Handle special functions with complex methods via clean Lua overrides:
        # Battle._defense_this_round, _defense_this_round_creature, _chain_battle are transpiled normally.

        self.w(f"{target_var} = function({lua_param_str})")

        # Enter function scope
        prev_scope = self.scope
        prev_cls = getattr(self, '_cur_class_name', None)
        prev_predeclared = getattr(self, '_func_predeclared', set())
        prev_pcall_depth = self.in_pcall_depth
        self.in_pcall_depth = 0
        if class_name: self._cur_class_name = class_name
        self.scope = fn_scope
        for n in assigned:
            if n not in fn_scope.globals_declared and n not in fn_scope.nonlocals_declared and n not in [a.arg for a in node.args.args] and n not in [k for k, _ in kw_defaults]:
                fn_scope.declare(n, ("var", n))

        # Nonlocal binding: declare locals in nearest enclosing non-function-or-module? Nonlocal refers to enclosing function scope.
        # Lua closures capture outer `local x` automatically IF outer variable is local (not global).
        # So for nonlocal names, do NOT redeclare local here; ensure outer declared it local.
        outer_fn_scope = prev_scope
        while outer_fn_scope is not None and outer_fn_scope.kind != "func":
            outer_fn_scope = outer_fn_scope.parent
        for nl in fn_scope.nonlocals_declared:
            if outer_fn_scope is not None:
                outer_fn_scope.declare(nl, ("var", nl))
                outer_fn_scope.assigned.add(nl)

        # Globals used in body: references to module-level variables -> emit via py attr or module table?
        # We track `fn_scope.globals_declared`: emit `global` variables stored in M via helper functions.
        for g in fn_scope.globals_declared:
            fn_scope.declare(g, ("global_mod", g))

        # Predeclare locals (assigned + nested function names, excluding params and nonlocals and globals)
        param_set = set([a.arg for a in node.args.args] + [k for k, _ in kw_defaults])
        decl_names = []
        for n in sorted(assigned):
            if n not in param_set and n not in fn_scope.globals_declared and n not in fn_scope.nonlocals_declared and is_ident(clean_name(n)) and n != "self":
                decl_names.append(clean_name(n))
        # Nested function names anywhere inside this function's own body (including try/if/for blocks):
        for item in self.walk_own(node.body):
            if isinstance(item, ast.FunctionDef) and clean_name(item.name) not in decl_names and item.name not in fn_scope.globals_declared and item.name not in param_set:
                decl_names.append(clean_name(item.name))
        self._func_predeclared = set(decl_names)
        if decl_names:
            # split into chunks of 20 for Lua local limit safety
            for i in range(0, len(decl_names), 20):
                chunk = decl_names[i:i + 20]
                # exclude names already local in outer scope? No: function-local shadowing of global helpers is correct Python semantics.
                self.w("local " + ", ".join(chunk))

        # Default parameter substitution (positional & kwonly)
        # Positional defaults:
        pos_args = node.args.args
        if method_kind in ("method", "init"):
            pos_args = pos_args[1:] if pos_args and pos_args[0].arg == "self" else pos_args
        all_pos_with_defaults = []
        n_def = len(node.args.defaults)
        first_d = len(pos_args) - n_def
        for idx, a in enumerate(pos_args):
            d = node.args.defaults[idx - first_d] if idx >= first_d else None
            all_pos_with_defaults.append((a.arg, d, False))
        for k, d in kw_defaults:
            all_pos_with_defaults.append((k, d, True))

        # If any kwargs could be passed as trailing `{__py_kw=true}` table (vararg / generic path),
        # detect last arg table and unpack named keys.
        if kw_defaults or n_def > 0:
            # Only if call site might pass kw table positionally for a param name
            all_pnames = [p for p, _, _ in all_pos_with_defaults]
            if all_pnames:
                first_p = lua_params[1 if method_kind in ("method", "init") else 0]
                # Emit generic trailing kw unpack helper:
                self.w(f"    do local __last = select('#', {', '.join(clean_name(a.arg) for a in pos_args if a.arg != 'self')} __KSENT) end") if False else None
        # Simpler: emit defaults with `if x == nil then x = default end`.
        # If a kw-only param was passed via keyword in our mapped calls, transpiler places it in its slot directly.
        # Unpack trailing / in-slot __py_kw table into named parameters first, then fill defaults.
        if all_pos_with_defaults:
            chk_names = [a.arg for a in node.args.args if not (method_kind in ("method", "init") and a.arg == "self")]
            for k, _ in kw_defaults:
                chk_names.append(k)
            chk_vars = ", ".join(clean_name(p) for p in chk_names)
            self.w("    do")
            self.w(f"        local __args_check = py.pack({chk_vars})")
            self.w("        local __kw_tbl = nil")
            self.w("        for __i = 1, __args_check.n do")
            self.w("            local __a = __args_check[__i]")
            self.w("            if type(__a) == 'table' and __a.__py_kw then")
            self.w("                __kw_tbl = __a")
            for pname in chk_names:
                self.w(f"                if {clean_name(pname)} == __a then {clean_name(pname)} = nil end")
            self.w("            end")
            self.w("        end")
            self.w("        if __kw_tbl ~= nil then")
            for pname, _, _ in all_pos_with_defaults:
                if pname != "self":
                    self.w(f"            if __kw_tbl[{lua_str(pname)}] ~= nil then {clean_name(pname)} = __kw_tbl[{lua_str(pname)}] end")
            self.w("        end")
            self.w("    end")
        for pname, d, is_kw in all_pos_with_defaults:
            if d is not None and pname != "self":
                self.w(f"    if {clean_name(pname)} == nil then {clean_name(pname)} = {self.expr(d)} end")
        # Body
        self.emit_stmts(node.body, target_var=target_var)

        self.scope = prev_scope
        self._cur_class_name = prev_cls
        self._func_predeclared = prev_predeclared
        self.in_pcall_depth = prev_pcall_depth
        self.w("end")
        if is_static and target_var and "." in target_var and method_kind == "static":
            # wrap with staticmethod so `Battle.to_battle()` and `self:to_battle()` both work
            self.w(f"{target_var} = py.staticmethod({class_name}, {target_var})")

    def emit_get_current_enkephalin_body(self):
        self.w("    local enkephalin_bbox = Auto.get_bbox('enkephalin/enkephalin_now_bbox.png')")
        self.w("    if not enkephalin_bbox then return nil end")
        self.w("    local schedule = { { 110, false }, { 110, false }, { 150 } }")
        self.w("    for _, ths in ipairs(schedule) do")
        self.w("        local ss = Auto.take_screenshot()")
        self.w("        if ss ~= nil then")
        self.w("            for _, th in ipairs(ths) do")
        self.w("                local res = Auto.ocr_img({ __img = true, crop = enkephalin_bbox, threshold = (th == false and nil or th), det_rec = true })")
        self.w("                local texts = (res and res.txts) or {}")
        self.w("                local txt = string.gsub(table.concat(texts, ''), ' ', '')")
        self.w("                local m = string.match(txt, '^(%d+)%.?/') or string.match(txt, '^(%d+)%.?／')")
        self.w("                if m then return tonumber(m) end")
        self.w("                if th == 150 and #texts == 1 and string.match(string.gsub(tostring(texts[1] or ''), '^%s*(.-)%s*$', '%1'), '^%d%d?%d?$') then return tonumber(txt) end")
        self.w("            end")
        self.w("        end")
        self.w("    end")
        self.w("    return nil")

    def walk_own(self, stmts):
        """Yield AST nodes in body without descending into nested functions/lambdas/classes."""
        stack = list(stmts)
        while stack:
            n = stack.pop(0)
            yield n
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda, ast.ClassDef)):
                continue
            for f, v in ast.iter_fields(n):
                if isinstance(v, list):
                    stack.extend(x for x in v if isinstance(x, ast.AST))
                elif isinstance(v, ast.AST):
                    stack.append(v)

    # ---------- Statement emission ----------
    def emit_stmts(self, stmts, target_var=None):
        for s in stmts:
            self.emit_stmt(s, target_var=target_var)

    def emit_stmt(self, node, target_var=None):
        if isinstance(node, ast.Pass):
            self.w("do end")
        elif isinstance(node, ast.Expr):
            # docstring?
            if isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
                return
            val = self.expr(node.value)
            self.w(f"local __discard_{self.tmp_counter + 1} = {val}") if False else self.w(f"do local _ = {val} end")
        elif isinstance(node, ast.Assign):
            self.emit_assign(node.targets, node.value)
        elif isinstance(node, ast.AnnAssign):
            if node.value is not None:
                self.emit_assign([node.target], node.value)
        elif isinstance(node, ast.AugAssign):
            self.emit_augassign(node)
        elif isinstance(node, ast.Return):
            self.emit_return(node)
        elif isinstance(node, ast.If):
            self.emit_if(node)
        elif isinstance(node, ast.While):
            self.emit_while(node)
        elif isinstance(node, ast.For):
            self.emit_for(node)
        elif isinstance(node, ast.Break):
            self.emit_break()
        elif isinstance(node, ast.Continue):
            self.emit_continue()
        elif isinstance(node, ast.FunctionDef):
            # nested function: predeclared in local list above
            fname = clean_name(node.name)
            # Register in current scope
            self.scope.declare(node.name, ("local_func_def", node))
            self.emit_function(node, target_var=fname, class_name=None, scope_parent=self.scope, method_kind="func")
        elif isinstance(node, ast.Try):
            self.emit_try(node)
        elif isinstance(node, ast.Raise):
            self.emit_raise(node)
        elif isinstance(node, ast.Global):
            for g in node.names:
                if self.scope.lookup(g) is None or self.scope.symbols.get(g, ("",))[0] != "global_mod":
                    self.scope.declare(g, ("global_mod", g))
        elif isinstance(node, ast.Nonlocal):
            pass
        elif isinstance(node, (ast.Import, ast.ImportFrom)):
            # Function-level import: map into current scope / emit lazy local alias
            self.emit_local_import(node)
        elif isinstance(node, ast.Delete):
            for t in node.targets:
                if isinstance(t, ast.Name):
                    self.w(f"{clean_name(t.id)} = nil")
                elif isinstance(t, ast.Subscript):
                    # del a[k] -> py.setsub(a, k, nil)
                    self.w(f"py.setsub({self.expr(t.value)}, {self.expr_slice_idx(t.slice)}, nil)")
        elif isinstance(node, ast.With):
            for item in node.items:
                if item.optional_vars and isinstance(item.optional_vars, ast.Name):
                    self.w(f"local {clean_name(item.optional_vars.id)} = {self.expr(item.context_expr)}")
            self.emit_stmts(node.body)
        else:
            self.w(f"-- unhandled stmt {type(node).__name__}")

    def emit_local_import(self, node):
        # Function-level imports: create locals in the current function scope.
        # NOTE: we do NOT emit `local x = ...` here when x was predeclared at function top by assigned-name scan
        # UNLESS x was NOT in that scan (e.g. imported only once). Since predeclared list excludes function-level
        # import names unless assigned elsewhere, emit `local <var> = ...` safely by declaring in scope.
        if isinstance(node, ast.ImportFrom):
            mod = node.module or ""
            for a in node.names:
                nm = a.asname or a.name
                cnm = clean_name(nm)
                already = cnm in getattr(self, "_func_predeclared", set())
                prefix = "" if already else "local "
                if mod in DOTTED_TO_MOD:
                    tmod = DOTTED_TO_MOD[mod]
                    if (self.mod, tmod) in ALLOWED_LITERAL_REQUIRE:
                        self.direct_mod_refs.add(tmod)
                        is_cls = a.name in CLASSES_BY_MOD.get(tmod, {})
                        self.scope.declare(nm, ("var", cnm))
                        self.scope.declare(nm, ("func", None))
                        if is_cls:
                            self.scope.declare(nm, ("py_alias", f"__req_mod_{tmod}.{a.name}"))
                        else:
                            self.lazy_fn_owner[cnm] = (tmod, a.name)
                            self.scope.declare(nm, ("py_alias", cnm))
                        self.w(f"{prefix}{cnm} = py.lazy('{tmod}', '{a.name}')" if not is_cls else f"{prefix}{cnm} = __req_mod_{tmod}.{a.name}")
                    else:
                        is_cls = a.name in CLASSES_BY_MOD.get(tmod, {})
                        if is_cls:
                            self.scope.declare(nm, ("py_alias", f'py.lazy_val("{tmod}", "{a.name}")'))
                            self.w(f"{prefix}{cnm} = py.lazy_val('{tmod}', '{a.name}')")
                        else:
                            self.scope.declare(nm, ("lazy_fn", tmod, a.name))
                            self.lazy_fn_owner[cnm] = (tmod, a.name)
                            self.w(f"{prefix}{cnm} = py.lazy('{tmod}', '{a.name}')")
                elif mod in ("tasks", "tasks.base", "utils.utils") and a.name in ("get_day_of_week", "calculate_the_teams"):
                    self.scope.declare(nm, ("py_alias", f"py.{a.name}"))
                    self.w(f"{prefix}{cnm} = py.{a.name}")
                elif mod == "utils.utils" and a.name == "find_skill3":
                    self.scope.declare(nm, ("py_alias", "Auto.find_skill3"))
                    self.w(f"{prefix}{cnm} = Auto.find_skill3")
                elif mod.startswith("module.my_error"):
                    self.scope.declare(nm, ("exc_name", a.name))
                    self.w(f"{prefix}{cnm} = {lua_str(a.name)}")
                elif mod == "module.automation" and a.name == "auto":
                    self.scope.declare(nm, ("py_alias", "auto"))
                elif mod == "datetime" and a.name == "datetime":
                    self.scope.declare(nm, ("py_dt_mod",))
                    self.w(f"{prefix}{cnm} = py.datetime")
                else:
                    self.scope.declare(nm, ("skip_sym", a.name))
                    self.w(f"{prefix}{cnm} = __SKIP_FN__")
        elif isinstance(node, ast.Import):
            for a in node.names:
                nm = a.asname or a.name.split(".")[0]
                cnm = clean_name(nm)
                self.scope.declare(nm, ("skip_sym", a.name))
                self.w(f"local {cnm} = __SKIP_TBL__")

    def emit_assign(self, targets, value):
        # Special no-op assignment: auto.screenshot = ...
        if len(targets) == 1 and isinstance(targets[0], ast.Attribute):
            t = targets[0]
            if t.attr == "screenshot" and self.is_auto_expr(t.value):
                return
            if t.attr == "model" and self.is_auto_expr(t.value):
                self.w(f"Auto.set_model({self.expr(value)})")
                return

        # Walrus `x := expr` handled in expr()
        if len(targets) == 1:
            t = targets[0]
            if isinstance(t, ast.Name):
                val = self.expr(value)
                if self.scope.globals_declared and t.id in self.scope.globals_declared:
                    self.w(f"M[{lua_str(t.id)}] = {val}")
                else:
                    # If target name belongs to outer local (nonlocal) - lookup checks current scope first
                    info = self.scope.lookup_local_only(t.id)
                    self.w(f"{clean_name(t.id)} = {val}")
                    if info is None and t.id in self.scope.assigned:
                        self.scope.declare(t.id, ("var", t.id))
            elif isinstance(t, ast.Tuple) or isinstance(t, ast.List):
                # unpack `a, b = expr` or `x, y = coordinates`
                tmp = self.tmp("__u")
                self.w(f"do local {tmp} = {self.expr(value)}")
                for i, elt in enumerate(t.elts):
                    if isinstance(elt, ast.Name):
                        self.w(f"{clean_name(elt.id)} = py.sub({tmp}, {i})")
                    elif isinstance(elt, ast.Attribute):
                        self.w(f"{self.lhs_ref(elt)} = py.sub({tmp}, {i})")
                    elif isinstance(elt, ast.Subscript):
                        self.w(f"py.setsub({self.expr(elt.value)}, {self.expr_slice_idx(elt.slice)}, py.sub({tmp}, {i}))")
                self.w("end")
            elif isinstance(t, ast.Attribute):
                self.w(f"{self.lhs_ref(t)} = {self.expr(value)}")
            elif isinstance(t, ast.Subscript):
                self.w(f"py.setsub({self.expr(t.value)}, {self.expr_slice_idx(t.slice)}, {self.expr(value)})")
            else:
                self.w(f"-- assign target {type(t).__name__}")
            return

        # Multiple targets: a = b = expr
        tmp = self.tmp("__mt")
        self.w(f"do local {tmp} = {self.expr(value)}")
        for t in targets:
            if isinstance(t, ast.Name):
                self.w(f"{clean_name(t.id)} = {tmp}")
            elif isinstance(t, ast.Attribute):
                self.w(f"{self.lhs_ref(t)} = {tmp}")
        self.w("end")

    def lhs_ref(self, attr_node: ast.Attribute) -> str:
        # `obj.attr` LHS: `obj.attr` unless obj.attr goes through proxy (theme_list/cfg/model).
        base = self.expr(attr_node.value)
        attr = attr_node.attr
        if attr in ("config",) and self.is_cfg_expr(attr_node.value):
            return base  # no-op weirdness avoided by caller? shouldn't hit
        # If attr is a Lua keyword or invalid ident, use bracket form
        if is_ident(attr):
            return f"{base}.{attr}"
        return f"{base}[{lua_str(attr)}]"

    def emit_augassign(self, node: ast.AugAssign):
        fn_map = {
            ast.Add: "py.add", ast.Sub: "py.minus", ast.Mult: "py.mul", ast.Div: None,
            ast.FloorDiv: "py.fdiv", ast.Mod: "py.mod", ast.Pow: None, ast.BitAnd: "py.sinter",
        }
        op = node.op
        cur = self.target_read_expr(node.target)
        rhs = self.expr(node.value)
        if isinstance(op, ast.Div):
            new_v = f"(py.num({cur}) / py.num({rhs}))"
        elif isinstance(op, ast.Pow):
            new_v = f"(py.num({cur}) ^ py.num({rhs}))"
        else:
            fn = fn_map.get(type(op), "py.add")
            new_v = f"{fn}({cur}, {rhs})"
        # write back
        t = node.target
        if isinstance(t, ast.Name):
            if t.id in self.scope.globals_declared:
                self.w(f"M[{lua_str(t.id)}] = {new_v}")
            else:
                self.w(f"{clean_name(t.id)} = {new_v}")
        elif isinstance(t, ast.Attribute):
            self.w(f"{self.lhs_ref(t)} = {new_v}")
        elif isinstance(t, ast.Subscript):
            self.w(f"py.setsub({self.expr(t.value)}, {self.expr_slice_idx(t.slice)}, {new_v})")

    def target_read_expr(self, t) -> str:
        if isinstance(t, ast.Name):
            if t.id in self.scope.globals_declared:
                return f"M[{lua_str(t.id)}]"
            return clean_name(t.id)
        if isinstance(t, ast.Attribute):
            return self.attr_expr(t)
        if isinstance(t, ast.Subscript):
            return f"py.sub({self.expr(t.value)}, {self.expr_slice_idx(t.slice)})"
        return self.expr(t)

    def emit_return(self, node: ast.Return):
        # Inside a pcall closure (try body) we must propagate return via sentinel!
        if self.in_pcall_depth > 0:
            # Return sentinel object to signal return through try handler
            if node.value is None:
                val = "nil"
            elif isinstance(node.value, ast.Tuple):
                val = "py.pack(" + ", ".join(self.expr(e) for e in node.value.elts) + ")"
            else:
                val = self.expr(node.value)
            self.w(f"return py.__make_ret({val})")
            return
        if node.value is None:
            self.w("return")
        elif isinstance(node.value, ast.Tuple):
            # Python `return a, b` -> multi-return Lua `return a, b`? Callers unpack `a, b = fn()` via py.sub(rhs, i)
            # which expects table OR multiple values captured. If fn returns Lua multiple values,
            # `local __u = fn()` in Lua only captures FIRST value!
            # So return tuple-packed table when >1 element so py.sub works AND unpack gets consistent behavior.
            # To support Lua-native callers doing `local a, b = fn()` too, we return py.pack? Keep single table return for tuples.
            elts = [self.expr(e) for e in node.value.elts]
            # Special case `(None, None, None)` etc.
            self.w(f"return py.tup({', '.join(elts)})")
        else:
            self.w(f"return {self.expr(node.value)}")

    def emit_if(self, node: ast.If):
        self.w(f"if {self.cond(node.test)} then")
        self.indent += 1
        self.emit_stmts(node.body)
        self.indent -= 1
        if node.orelse:
            if len(node.orelse) == 1 and isinstance(node.orelse[0], ast.If):
                self.w("elseif " + self.cond(node.orelse[0].test) + " then")
                self.indent += 1
                self.emit_stmts(node.orelse[0].body)
                self.indent -= 1
                if node.orelse[0].orelse:
                    # chain remaining
                    self._emit_elif_chain(node.orelse[0].orelse)
            else:
                self.w("else")
                self.indent += 1
                self.emit_stmts(node.orelse)
                self.indent -= 1
        self.w("end")

    def _emit_elif_chain(self, orelse):
        if len(orelse) == 1 and isinstance(orelse[0], ast.If):
            self.w("elseif " + self.cond(orelse[0].test) + " then")
            self.indent += 1
            self.emit_stmts(orelse[0].body)
            self.indent -= 1
            if orelse[0].orelse:
                self._emit_elif_chain(orelse[0].orelse)
        else:
            self.w("else")
            self.indent += 1
            self.emit_stmts(orelse)
            self.indent -= 1

    def emit_while(self, node: ast.While):
        self.loop_counter += 1
        lid = self.loop_counter
        brk = f"__brk_{lid}"
        cont = f"__cont_{lid}"
        self.w(f"local {brk} = false")
        self.w(f"while {self.cond(node.test)} do")
        self.indent += 1
        self.w(f"local {cont} = false")
        self.ctrl_stack.append(("loop", brk, cont))
        # Wrap body in repeat ... until true so `continue` -> `break` works inside
        self.w("repeat")
        self.indent += 1
        self.emit_stmts(node.body)
        self.indent -= 1
        self.w("until true")
        self.ctrl_stack.pop()
        self.w(f"if {brk} then break end")
        self.indent -= 1
        self.w("end")
        if node.orelse:
            self.w(f"if not {brk} then")
            self.indent += 1
            self.emit_stmts(node.orelse)
            self.indent -= 1
            self.w("end")

    def is_range_call(self, node):
        return isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "range" and not node.keywords

    def emit_for(self, node: ast.For):
        self.loop_counter += 1
        lid = self.loop_counter
        brk = f"__brk_{lid}"
        cont = f"__cont_{lid}"
        self.w(f"local {brk} = false")

        # Open loop header
        loop_open_lines = 0
        if self.is_range_call(node.iter) and isinstance(node.target, ast.Name):
            args = node.iter.args
            a = self.expr(args[0]) if args else "0"
            b = self.expr(args[1]) if len(args) >= 2 else None
            step = self.expr(args[2]) if len(args) >= 3 else None
            x = clean_name(node.target.id)
            if b is None:
                start, stop = "0", a
            else:
                start, stop = a, b
            self.w(f"do local __st, __sp = {start}, {stop}; local __step = {step or 1}")
            self.w(f"    for {x} = __st, (__step > 0 and (__sp - 1) or (__sp + 1)), __step do")
            self.indent += 2
        else:
            iter_expr = self.iter_expr_for(node.iter)
            if isinstance(node.target, ast.Name):
                x = clean_name(node.target.id)
                self.scope.declare(node.target.id, ("loopvar", x))
                self.w(f"for _, {x} in ipairs({iter_expr}) do")
                self.indent += 1
            else:
                it = self.tmp("__it")
                self.w(f"for _, {it} in ipairs({iter_expr}) do")
                self.indent += 1
                self.emit_unpack_from(node.target, it)

        self.w(f"local {cont} = false")
        self.ctrl_stack.append(("loop", brk, cont))
        self.w("repeat")
        self.indent += 1
        self.emit_stmts(node.body)
        self.indent -= 1
        self.w("until true")
        self.ctrl_stack.pop()
        self.w(f"if {brk} then break end")
        if isinstance(node.target, ast.Name) and self.is_range_call(node.iter):
            self.indent -= 2
            self.w("    end")
            self.w("end")
        else:
            self.indent -= 1
            self.w("end")

        if node.orelse:
            self.w(f"if not {brk} then")
            self.indent += 1
            self.emit_stmts(node.orelse)
            self.indent -= 1
            self.w("end")

    def iter_expr_for(self, node) -> str:
        # `.items()` -> py.items(d) yields array of tup(k, v), which py.iter_list handles fine
        return f"py.iter_list({self.expr(node)})"

    def emit_unpack_from(self, target, it_var):
        if isinstance(target, ast.Name):
            self.w(f"local {clean_name(target.id)} = py.sub({it_var}, 0)")
        elif isinstance(target, (ast.Tuple, ast.List)):
            for i, el in enumerate(target.elts):
                if isinstance(el, ast.Name):
                    self.w(f"local {clean_name(el.id)} = py.sub({it_var}, {i})")
                    self.scope.declare(el.id, ("var", el.id))
                elif isinstance(el, ast.Attribute):
                    self.w(f"{self.lhs_ref(el)} = py.sub({it_var}, {i})")
                elif isinstance(el, (ast.Tuple, ast.List)):
                    sub_tmp = self.tmp("__sub")
                    self.w(f"local {sub_tmp} = py.sub({it_var}, {i})")
                    self.emit_unpack_from(el, sub_tmp)
        # ensure assigned names declared in scope
        for nm in self.collect_target_names(target):
            if self.scope.lookup_local_only(nm) is None and nm not in self.scope.globals_declared:
                self.scope.declare(nm, ("var", nm))

    def collect_target_names(self, t):
        out = []
        if isinstance(t, ast.Name):
            out.append(t.id)
        elif isinstance(t, (ast.Tuple, ast.List)):
            for e in t.elts:
                out.extend(self.collect_target_names(e))
        return out

    def find_innermost_loop(self):
        for i in range(len(self.ctrl_stack) - 1, -1, -1):
            kind, brk, cont = self.ctrl_stack[i]
            if kind in ("loop", "loop_in_try"):
                return i, brk, cont
        return None, None, None

    def emit_break(self):
        idx, brk, cont = self.find_innermost_loop()
        if brk is None:
            self.w("break")
            return
        # Check if inside pcall since that loop
        pcall_since = False
        for k in range(len(self.ctrl_stack) - 1, idx, -1):
            if self.ctrl_stack[k][0] == "try":
                pcall_since = True
        if pcall_since:
            self.w(f"{brk} = true")
            self.w("return py.__make_brk()")
        else:
            self.w(f"{brk} = true")
            # If we are inside the loop's `repeat ... until true`, `break` exits repeat then `if __brk` breaks loop.
            self.w("break")

    def emit_continue(self):
        idx, brk, cont = self.find_innermost_loop()
        if cont is None:
            self.w("do end")
            return
        pcall_since = False
        for k in range(len(self.ctrl_stack) - 1, idx, -1):
            if self.ctrl_stack[k][0] == "try":
                pcall_since = True
        if pcall_since:
            self.w("return py.__make_cont()")
        else:
            # break out of repeat ... until true (continue)
            self.w("break")

    def emit_try(self, node: ast.Try):
        # We compile try body inside pcall with py flow-control sentinels for return/break/continue.
        # Find loop enclosing this try (to catch break/continue inside try and apply after loop repeat end)
        outer_loop_idx, brk_name, cont_name = self.find_innermost_loop()
        in_loop = outer_loop_idx is not None

        self.w("do")
        self.indent += 1
        self.w("local __ret_val = nil")
        self.w("local __ok, __err = pcall(function()")
        self.indent += 1
        self.in_pcall_depth += 1
        self.ctrl_stack.append(("try", brk_name, cont_name))
        self.emit_stmts(node.body)
        self.ctrl_stack.pop()
        self.in_pcall_depth -= 1
        self.indent -= 1
        self.w("end)")

        # Normalize error & flow signals from try body
        self.w("local __is_ret = false")
        self.w("local __is_brk = false")
        self.w("local __is_cont = false")
        self.w("if type(__err) == 'table' and __err.__pyflow then")
        self.w("    if __err.kind == 'ret' then __is_ret = true; __ret_val = __err.v; __ok = true")
        self.w("    elseif __err.kind == 'brk' then __is_brk = true; __ok = true")
        self.w("    elseif __err.kind == 'cont' then __is_cont = true; __ok = true")
        self.w("    end")
        self.w("elseif __ok and type(__ret_val) == 'table' and __ret_val.__pyret then")
        # not used
        self.w("end")

        # Also handle pcall returning normally with `return py.__make_ret(...)`? make_ret errors internally or returns table?
        # Simpler: __make_ret returns a table with metatable; we can detect it when returned at the end of pcall fn
        # OR raised via error(). Let's make __make_ret(x) return a sentinel and have our closure wrap body result!
        # Cleaner: emit pcall around wrapper function that catches return of sentinel from inner function:
        # Instead we use error(sentinel, 0) for non-local exits from inside try body -> pcall returns (false, sentinel)!
        self.w("if not __ok and type(__err) == 'table' and __err.__pyflow then")
        self.w("    if __err.kind == 'ret' then __is_ret = true; __ret_val = __err.v; __ok = true")
        self.w("    elseif __err.kind == 'brk' then __is_brk = true; __ok = true")
        self.w("    elseif __err.kind == 'cont' then __is_cont = true; __ok = true")
        self.w("    end")
        self.w("end")

        # Handlers: if not __ok (and not handled control), try each handler
        has_handlers = len(node.handlers) > 0
        if has_handlers:
            self.w("if not __ok and not __is_ret and not __is_brk and not __is_cont then")
            self.indent += 1
            self.w("if py.is_cancel_err(__err) then error(__err, 0) end")
            first = True
            for h in node.handlers:
                if h.type is None:
                    cond = "true"
                else:
                    cond = self.exc_type_cond(h.type, "__err")
                if first:
                    self.w(f"if {cond} then")
                    first = False
                else:
                    self.w(f"elseif {cond} then")
                self.indent += 1
                if h.name:
                    ename = clean_name(h.name)
                    self.w(f"local {ename} = tostring(__err)")
                    # declare in current scope for handler body
                    self.scope.declare(h.name, ("var", ename))
                # Execute handler body (outside the pcall; allow return/break normally)
                # Temporarily leave pcall depth for handler emission so `return` inside except returns from outer function.
                saved_depth = self.in_pcall_depth
                self.in_pcall_depth = max(0, self.in_pcall_depth - 1)
                self.emit_stmts(h.body)
                self.in_pcall_depth = saved_depth
                self.indent -= 1
            self.w("else")
            self.indent += 1
            self.w("error(__err, 0)")
            self.indent -= 1
            self.w("end")
            self.indent -= 1
            self.w("end")

        # Finally body: runs on all paths; if it returns/breaks from outer function, that naturally overrides.
        # But if `__is_ret` and try has NO finally body, after finally we return `__ret_val` via `return` from outer function
        # (or propagate via py.__make_ret if still inside an outer pcall).
        if node.finalbody:
            self.emit_stmts(node.finalbody)

        # Handle control exits AFTER try/except/finally:
        # Emit outside any pcall closure belonging to this try. Note: if this try itself is nested inside an OUTER try's pcall,
        # self.in_pcall_depth currently equals that outer depth. So use emit_return-like conditional.
        self.w("if __is_ret then")
        self.indent += 1
        if self.in_pcall_depth > 0:
            self.w("    return py.__make_ret(__ret_val)")
        else:
            self.w("    return __ret_val")
        self.indent -= 1
        self.w("end")

        if in_loop:
            if self.in_pcall_depth > 0:
                self.w("if __is_brk then py.__make_brk() end")
                self.w("if __is_cont then py.__make_cont() end")
            else:
                self.w(f"if __is_brk then {brk_name} = true; break end")
                self.w(f"if __is_cont then break end")
        elif self.in_pcall_depth > 0:
            self.w("if __is_brk then py.__make_brk() end")
            self.w("if __is_cont then py.__make_cont() end")

        self.indent -= 1
        self.w("end")

    def _inside_repeat_at_level(self, loop_idx):
        # Whether the current code position is inside the loop's `repeat ... until true` block.
        # When emit_try is called inside loop body (inside repeat), indices > loop_idx in ctrl_stack are `try` frames only,
        # so breaking once exits `repeat`, and then loop's `if __brk then break end` breaks the loop!
        return True

    def exc_type_cond(self, tnode, err_var: str) -> str:
        names = []
        def collect(n):
            if isinstance(n, ast.Tuple):
                for e in n.elts:
                    collect(e)
            elif isinstance(n, ast.Attribute):
                if n.attr == "RestartGame":
                    names.append("RestartGame")
                else:
                    names.append(n.attr)
            elif isinstance(n, ast.Name):
                if n.id in ("Exception", "BaseException", "RuntimeError"):
                    names.append("Exception")
                else:
                    names.append(n.id)
            elif isinstance(n, ast.Constant):
                names.append(str(n.value))
        collect(tnode)
        if "Exception" in names or "BaseException" in names:
            # Keep restart-game matching specific when listed alongside Exception
            specific = [n for n in names if n != "Exception"]
            if specific:
                return "py.exc_match(" + err_var + ", {" + ", ".join(lua_str(n) for n in specific) + "})"
            return "true"
        return "py.exc_match(" + err_var + ", {" + ", ".join(lua_str(n) for n in names) + "})"

    def emit_raise(self, node: ast.Raise):
        exc = node.exc
        if exc is None:
            self.w("error('Exception', 0)")
            return
        if isinstance(exc, ast.Call):
            fn = exc.func
            if isinstance(fn, ast.Attribute) and fn.attr == "RestartGame":
                self.w("error('RestartGame', 0)")
            elif isinstance(fn, ast.Name) and fn.id == "RestartGame":
                self.w("error('RestartGame', 0)")
            else:
                # error type name + message
                ename = ast.unparse(fn)
                short = ename.split(".")[-1]
                msg = self.expr(exc.args[0]) if exc.args else lua_str(short)
                self.w(f"error({lua_str(short)} .. ': ' .. tostring({msg}), 0)")
        elif isinstance(exc, ast.Attribute) and exc.attr == "RestartGame":
            self.w("error('RestartGame', 0)")
        else:
            self.w(f"error(tostring({self.expr(exc)}), 0)")
        if self.in_pcall_depth > 0:
            pass

    # ---------- Expressions ----------
    def expr(self, node) -> str:
        if node is None:
            return "nil"
        if isinstance(node, ast.Constant):
            v = node.value
            if v is True:
                return "true"
            if v is False:
                return "false"
            if v is None:
                return "nil"
            if isinstance(v, (int, float)):
                return repr(v) if isinstance(v, float) else str(v)
            if isinstance(v, str):
                return lua_str(v)
            if isinstance(v, bytes):
                return lua_str(v.decode("latin1"))
            return lua_str(str(v))

        if isinstance(node, ast.Name):
            if node.id == "True":
                return "true"
            if node.id == "False":
                return "false"
            if node.id == "None":
                return "nil"
            info = self.scope.lookup(node.id)
            if info and info[0] == "global_mod":
                return f"M[{lua_str(node.id)}]"
            if info and info[0] == "skip_sym":
                # Table hybrid: safe for attribute access (.handle.hwnd) and calls.
                return "__SKIP_TBL__"
            if info and info[0] == "skip_mod":
                return "__SKIP_TBL__"
            if info and info[0] == "lazy_cls":
                return f'py.lazy_val("{info[1]}", "{info[2]}")'
            return self.name_expr(node.id)

        if isinstance(node, ast.NamedExpr):
            tgt = node.target.id if isinstance(node.target, ast.Name) else clean_name(ast.unparse(node.target))
            val = self.expr(node.value)
            if tgt in self.scope.globals_declared:
                return f"(function() M[{lua_str(tgt)}] = {val}; return M[{lua_str(tgt)}] end)()"
            return f"(function() {clean_name(tgt)} = {val}; return {clean_name(tgt)} end)()"

        if isinstance(node, ast.Tuple):
            return f"py.tup({', '.join(self.expr(e) for e in node.elts)})"

        if isinstance(node, ast.List):
            if any(isinstance(e, ast.Starred) for e in node.elts):
                parts = []
                for e in node.elts:
                    if isinstance(e, ast.Starred):
                        parts.append(f"unpack(py.iter_list({self.expr(e.value)}))")
                    else:
                        parts.append(self.expr(e))
                return f"py.pack({', '.join(parts)})"
            return "{" + ", ".join(self.expr(e) for e in node.elts) + "}"

        if isinstance(node, ast.Dict):
            # Build dict with proper integer/tuple key handling using IIFE or py.dict table literal when all keys string.
            all_str = all(isinstance(k, ast.Constant) and isinstance(k.value, str) for k in node.keys) and node.keys
            if all_str:
                entries = []
                for k, v in zip(node.keys, node.values):
                    if v is None:  # **d in dict literal
                        return f"py.dict_merge({{{', '.join(entries)}}}, {self.expr(k)})"
                    entries.append(f"[{lua_str(k.value)}] = {self.expr(v)}")
                return f"py.dict({{{', '.join(entries)}}})"
            tmp = self.tmp("__d")
            lines = [f"local {tmp} = py.dict()"]
            for k, v in zip(node.keys, node.values):
                if k is None:
                    lines.append(f"for __k, __v in pairs(py.to_raw_pairs({self.expr(v)})) do py.setsub({tmp}, __k, __v) end")
                else:
                    lines.append(f"py.setsub({tmp}, {self.expr(k)}, {self.expr(v)})")
            lines.append(f"return {tmp}")
            return "(function() " + "; ".join(lines) + " end)()"

        if isinstance(node, ast.Attribute):
            return self.attr_expr(node)

        if isinstance(node, ast.Subscript):
            base = self.expr(node.value)
            idx = self.expr_slice_idx(node.slice)
            # auto.screenshot special-case handled in attr_expr; Image slicing numpy ignored outside stubs
            return f"py.sub({base}, {idx})"

        if isinstance(node, ast.Slice):
            a = "nil" if node.lower is None else self.expr(node.lower)
            b = "nil" if node.upper is None else self.expr(node.upper)
            return f"py.slice({{placeholder}}, {a}, {b})"  # replaced by Subscript handler

        if isinstance(node, ast.BinOp):
            a = self.expr(node.left)
            b = self.expr(node.right)
            t = type(node.op)
            if t == ast.Add:
                return f"py.add({a}, {b})"
            if t == ast.Sub:
                # set difference `valid_indexes - skill_3_indexes` -> py.minus handles sets!
                return f"py.minus({a}, {b})"
            if t == ast.Mult:
                return f"py.mul({a}, {b})"
            if t == ast.Div:
                return f"(py.num({a}) / py.num({b}))"
            if t == ast.FloorDiv:
                return f"py.fdiv({a}, {b})"
            if t == ast.Mod:
                return f"py.mod({a}, {b})"
            if t == ast.Pow:
                return f"(py.num({a}) ^ py.num({b}))"
            if t == ast.BitOr:
                return f"py.or_(py.truthy({a}), function() return {b} end)" if False else f"py.sunion({a}, {b})"
            if t == ast.BitAnd:
                return f"py.sinter({a}, {b})"
            return f"py.add({a}, {b})"

        if isinstance(node, ast.UnaryOp):
            a = self.expr(node.operand)
            if isinstance(node.op, ast.Not):
                return f"(not py.truthy({a}))"
            if isinstance(node.op, ast.USub):
                return f"(-py.num({a}))"
            if isinstance(node.op, ast.UAdd):
                return f"py.num({a})"
            if isinstance(node.op, ast.Invert):
                return f"(-py.num({a}) - 1)"
            return a

        if isinstance(node, ast.BoolOp):
            return self.boolop_expr(node)

        if isinstance(node, ast.Compare):
            return self.compare_expr(node)

        if isinstance(node, ast.IfExp):
            return f"py.ternary({self.cond(node.test)}, function() return {self.expr(node.body)} end, function() return {self.expr(node.orelse)} end)"

        if isinstance(node, ast.JoinedStr):
            parts = []
            for v in node.values:
                if isinstance(v, ast.Constant):
                    parts.append(lua_str(str(v.value)))
                elif isinstance(v, ast.FormattedValue):
                    inner = self.expr(v.value)
                    if v.format_spec is not None:
                        spec = ast.unparse(v.format_spec)
                        # spec is a JoinedStr/Constant containing `:...` or `.3f`
                        spec_txt = ""
                        if isinstance(v.format_spec, ast.JoinedStr):
                            for sv in v.format_spec.values:
                                if isinstance(sv, ast.Constant):
                                    spec_txt += str(sv.value)
                        spec_txt = spec_txt.lstrip(":")
                        parts.append(f"py.strfmt({lua_str(spec_txt)}, {inner})")
                    elif v.conversion == 114:
                        parts.append(f"py.str({inner})")
                    else:
                        parts.append(f"py.str({inner})")
            if not parts:
                return '""'
            return "(" + " .. ".join(parts) + ")"

        if isinstance(node, ast.Lambda):
            return self.emit_lambda(node)

        if isinstance(node, (ast.ListComp, ast.SetComp, ast.DictComp, ast.GeneratorExp)):
            return self.emit_comprehension(node)

        if isinstance(node, ast.Call):
            return self.call_expr(node)

        if isinstance(node, ast.Starred):
            return self.expr(node.value)

        if isinstance(node, ast.Yield):
            return self.expr(node.value) if node.value else "nil"

        return f"--[[unsupported {type(node).__name__}]] nil"

    def expr_slice_idx(self, sl) -> str:
        if isinstance(sl, ast.Tuple):
            return f"py.tup({', '.join(self.expr(e) for e in sl.elts)})"
        if isinstance(sl, ast.Slice):
            a = "nil" if sl.lower is None else self.expr(sl.lower)
            b = "nil" if sl.upper is None else self.expr(sl.upper)
            return f"py.__slice_key({a}, {b})"
        return self.expr(sl)

    def attr_expr(self, node: ast.Attribute) -> str:
        # Special attributes:
        # auto.model, auto.screenshot, path_manager.current_language, cfg.config, class attrs
        attr = node.attr
        val_node = node.value

        if self.is_auto_expr(val_node):
            if attr == "model":
                return "Auto.get_model()"
            if attr == "screenshot":
                return "Auto.screen_img()"

        if isinstance(val_node, ast.Name):
            nm = val_node.id
            info = self.scope.lookup(nm)
            # path_manager.current_language / current_theme
            if (nm == "path_manager" or (info and info[0] == "py_alias" and info[1] == "path_manager")):
                if attr == "current_language":
                    return "Auto.get_language()"
                if attr == "current_theme":
                    return "Auto.get_theme()"
                if attr == "pic_path":
                    return "path_manager.pic_path"
            if nm == "py_const" and attr in ("must_purchase", "must_be_abandoned", "fusion_result"):
                return f"py_const.{attr}"

        # cfg.config.teams -> cfg.teams
        if attr == "config" and self.is_cfg_expr(val_node):
            return "cfg"

        # screen.handle.hwnd -> Auto.get_hwnd()
        if attr == "hwnd" and isinstance(val_node, ast.Attribute) and val_node.attr == "handle":
            return "Auto.get_hwnd()"

        # `team_setting.field` -> if team_setting is dict-like cfg table, direct `.field` works
        # Special: `theme_list.preferred_thresholds`
        if isinstance(val_node, ast.Name) and val_node.id == "theme_list":
            return f"theme_list.{clean_name(attr)}"

        # Method reference value on instance/class -> return bound function for instances.
        if attr not in ("config", "model", "screenshot") and isinstance(node.ctx, ast.Load):
            mfs_bound = self.lookup_method_sig(attr, obj_node=val_node, obj_cls_hint=self.guess_node_class(val_node))
            base_b = self.expr(val_node)
            is_inst = (isinstance(val_node, ast.Name) and (val_node.id == "self" or self.guess_node_class(val_node) in ("Battle", "EventHandling", "Mirror", "Shop", "MirrorMap", "RouteGraph", "Node", "DefenseForSoloState"))) or isinstance(val_node, (ast.Call, ast.Subscript))
            if mfs_bound is not None and mfs_bound.is_method and is_inst:
                return f"py.bind_method({base_b}, {lua_str(attr)})"
            # Singleton module method (`battle.fight`) passed as callback (`self._time_call(battle.fight, ...)`):
            if isinstance(val_node, ast.Name) and val_node.id in ("battle", "event_handling") and attr in SINGLETON_METHODS.get(val_node.id, ()):
                sgl_t = "battle" if val_node.id == "battle" else "event_handling"
                return f"py.bind_method(py.get_mod('{sgl_t}').{sgl_t}, {lua_str(attr)})"

        base = self.expr(val_node)
        if attr == "shape" and base.startswith("Auto.screen_img"):
            return "{Auto.height(), Auto.width(), 3}"
        if is_ident(attr):
            return f"({base}).{attr}" if base.startswith("(") or " " in base or base.endswith(")") else f"{base}.{attr}"
        return f"{base}[{lua_str(attr)}]"

    def boolop_expr(self, node: ast.BoolOp) -> str:
        vals = node.values
        if isinstance(node.op, ast.Or):
            # py.or_(a, function() return b end) returns Python value, truthiness handled by callers via py.truthy
            cur = self.expr(vals[0])
            for v in vals[1:]:
                cur = f"py.or_({cur}, function() return {self.expr(v)} end)"
            return cur
        else:
            cur = self.expr(vals[0])
            for v in vals[1:]:
                cur = f"py.and_({cur}, function() return {self.expr(v)} end)"
            return cur

    def cond(self, node) -> str:
        """Expression in Python boolean context -> Lua boolean expression."""
        if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.Not):
            return f"(not {self.cond(node.operand)})"
        if isinstance(node, ast.BoolOp):
            vals = node.values
            cur = self.cond(vals[0])
            for v in vals[1:]:
                if isinstance(node.op, ast.Or):
                    cur = f"({cur} or {self.cond(v)})"
                else:
                    cur = f"({cur} and {self.cond(v)})"
            return cur
        return f"py.truthy({self.expr(node)})"

    def compare_expr(self, node: ast.Compare) -> str:
        # Handle chains: a < b < c
        ops = node.ops
        comparators = node.comparators
        if len(ops) == 1:
            a = self.expr(node.left)
            b = self.expr(comparators[0])
            return "(" + self._one_compare(ops[0], a, b) + ")"
        parts = []
        prev = node.left
        for op, comp in zip(ops, comparators):
            a = self.expr(prev)
            b = self.expr(comp)
            parts.append(f"py.truthy({self._one_compare(op, a, b)})")
            prev = comp
        return "(" + " and ".join(parts) + ")"

    def _one_compare(self, op, a, b) -> str:
        t = type(op)
        if t == ast.Eq:
            return f"py.eq({a}, {b})"
        if t == ast.NotEq:
            return f"(not py.eq({a}, {b}))"
        if t == ast.Lt:
            return f"py.lt({a}, {b})"
        if t == ast.LtE:
            return f"py.le({a}, {b})"
        if t == ast.Gt:
            return f"py.gt({a}, {b})"
        if t == ast.GtE:
            return f"py.ge({a}, {b})"
        if t == ast.Is:
            if isinstance(op, ast.Is):
                # check if right is None literal string
                pass
            return f"({a} == {b})"
        if t == ast.IsNot:
            return f"({a} ~= {b})"
        if t == ast.In:
            return f"py.in_({a}, {b})"
        if t == ast.NotIn:
            return f"(not py.in_({a}, {b}))"
        return f"({a} == {b})"

    def emit_lambda(self, node: ast.Lambda) -> str:
        params = [clean_name(a.arg) for a in node.args.args]
        param_str = ", ".join(params)
        # Lambda body needs scope awareness for param shadowing:
        saved_scope = self.scope
        ls = Scope("func", saved_scope)
        for p in params:
            ls.declare(p if not is_lua_keyword(p) else p[:-1], ("var", p))
        # Map parameter names back to clean_name in expressions: declare with raw arg name
        for a in node.args.args:
            ls.declare(a.arg, ("var", clean_name(a.arg)))
        self.scope = ls
        body_expr = self.expr(node.body)
        self.scope = saved_scope
        return f"(function({param_str}) return {body_expr} end)"

    def emit_comprehension(self, node) -> str:
        out_var = self.tmp("__out")
        saved_scope = self.scope
        cs = Scope("func", saved_scope)
        self.scope = cs
        lines = []
        is_dict = isinstance(node, ast.DictComp)
        is_set = isinstance(node, ast.SetComp)
        if is_dict:
            lines.append(f"local {out_var} = py.dict()")
        elif is_set:
            lines.append(f"local {out_var} = py.set()")
        else:
            lines.append(f"local {out_var} = {{}}")

        def gen_loops(gens):
            if not gens:
                if is_dict:
                    lines.append(f"py.setsub({out_var}, {self.expr(node.key)}, {self.expr(node.value)})")
                elif is_set:
                    # append via set_mt method or helper
                    lines.append(f"local __sv = {self.expr(node.elt)}; local __sk = py._key_of(__sv); {out_var}[__sk] = true")
                else:
                    lines.append(f"{out_var}[#{out_var} + 1] = {self.expr(node.elt)}")
                return
            g = gens[0]
            iter_v = f"py.iter_list({self.expr(g.iter)})"
            if isinstance(g.target, ast.Name):
                x = clean_name(g.target.id)
                cs.declare(g.target.id, ("var", x))
                lines.append(f"for _, {x} in ipairs({iter_v}) do")
            else:
                it = self.tmp("__ci")
                lines.append(f"for _, {it} in ipairs({iter_v}) do")
                # declare loop vars
                for i, el in enumerate(g.target.elts):
                    if isinstance(el, ast.Name):
                        lines.append(f"local {clean_name(el.id)} = py.sub({it}, {i})")
                        cs.declare(el.id, ("var", clean_name(el.id)))
            for cond_n in g.ifs:
                lines.append(f"if {self.cond(cond_n)} then")
            gen_loops(gens[1:])
            for cond_n in reversed(g.ifs):
                lines.append("end")
            lines.append("end")

        # Build with indentation
        body_lines = []

        def gen_loops_indented(gens, indent):
            pad = "    " * indent
            if not gens:
                if is_dict:
                    body_lines.append(pad + f"py.setsub({out_var}, {self.expr(node.key)}, {self.expr(node.value)})")
                elif is_set:
                    body_lines.append(pad + f"local __sv = {self.expr(node.elt)}; local __sk = py._key_of(__sv); {out_var}[__sk] = true")
                else:
                    body_lines.append(pad + f"{out_var}[#{out_var} + 1] = {self.expr(node.elt)}")
                return
            g = gens[0]
            iter_v = f"py.iter_list({self.expr(g.iter)})"
            if isinstance(g.target, ast.Name):
                x = clean_name(g.target.id)
                cs.declare(g.target.id, ("var", x))
                body_lines.append(pad + f"for _, {x} in ipairs({iter_v}) do")
                inner_pad = "    " * (indent + 1)
                # wrap all ifs nested cleanly
                cur_ind = indent + 1
                for cond_n in g.ifs:
                    body_lines.append(("    " * cur_ind) + f"if {self.cond(cond_n)} then")
                    cur_ind += 1
                gen_loops_indented(gens[1:], cur_ind)
                for _ in g.ifs:
                    cur_ind -= 1
                    body_lines.append(("    " * cur_ind) + "end")
                body_lines.append(pad + "end")
            else:
                it = self.tmp("__ci")
                body_lines.append(pad + f"for _, {it} in ipairs({iter_v}) do")
                cur_ind = indent + 1
                for i, el in enumerate(g.target.elts):
                    if isinstance(el, ast.Name):
                        body_lines.append(("    " * cur_ind) + f"local {clean_name(el.id)} = py.sub({it}, {i})")
                        cs.declare(el.id, ("var", clean_name(el.id)))
                for cond_n in g.ifs:
                    body_lines.append(("    " * cur_ind) + f"if {self.cond(cond_n)} then")
                    cur_ind += 1
                gen_loops_indented(gens[1:], cur_ind)
                for _ in g.ifs:
                    cur_ind -= 1
                    body_lines.append(("    " * cur_ind) + "end")
                body_lines.append(pad + "end")

        gen_loops_indented(node.generators, 1)
        self.scope = saved_scope
        all_lines = lines + body_lines + [f"    return {out_var}"]
        return "(function()\n" + "\n".join(all_lines) + "\nend)()"

    # ---------- Call translation ----------
    def call_expr(self, node: ast.Call) -> str:
        fn = node.func

        # 1. Attribute calls: obj.method(...) or auto.xxx(...) or module.func(...)
        if isinstance(fn, ast.Attribute):
            return self.attr_call_expr(node, fn)

        # 2. Simple Name calls
        if isinstance(fn, ast.Name):
            return self.name_call_expr(node, fn.id)

        # Fallback: evaluate callee expression and call with positional args / kw table
        callee = self.expr(fn)
        return self.generic_call_with_args(callee, node.args, node.keywords)

    def unpack_expr(self, val_expr: str) -> str:
        return f"py.unpack_list({val_expr})"

    def positional_args_list(self, args) -> str:
        parts = []
        for a in args:
            if isinstance(a, ast.Starred):
                parts.append(f"unpack(py.iter_list({self.expr(a.value)}))")
            else:
                parts.append(self.expr(a))
        return ", ".join(parts)

    def kwargs_table(self, keywords, extra_param_names=None) -> str:
        # Build kwargs table `{ __py_kw = true, k1 = v1, ... }` for **kwargs expansion support
        if not keywords:
            return "nil"
        entries = ["__py_kw = true"]
        for k in keywords:
            if k.arg is None:
                # **d spread: handle via helper merge
                entries.append(f"__py_spread = {self.expr(k.value)}")
            else:
                entries.append(f"{lua_tbl_key(k.arg)} = {self.expr(k.value)}")
        s = "{ " + ", ".join(entries) + " }"
        if any(k.arg is None for k in keywords):
            return f"py.merge_kw({s}, {self.expr([k.value for k in keywords if k.arg is None][0])})"
        return s

    def generic_call_with_args(self, callee_expr: str, args, keywords) -> str:
        pos = []
        has_star = False
        for a in args:
            if isinstance(a, ast.Starred):
                has_star = True
                pos.append(f"unpack(py.iter_list({self.expr(a.value)}))")
            else:
                pos.append(self.expr(a))
        kw = self.kwargs_table(keywords)
        if kw == "nil":
            return f"{callee_expr}({', '.join(pos)})"
        return f"py.call_kw({callee_expr}, {{ {self.positional_args_list(args)} }}, {kw})"

    def map_kwargs_to_positional(self, sig: FuncSig | None, pos_args: list, keywords, exclude_first_self=False) -> str:
        """Map keyword arguments to positional slots when target signature is known."""
        if not keywords or sig is None:
            return self.generic_call_with_args_poslist(pos_args, keywords)
        params = list(sig.param_defs) + list(sig.kwonly)
        names = [p for p, _ in params]
        slot_exprs = [self.expr(a) for a in pos_args if not isinstance(a, ast.Starred)]
        # Track explicit kwargs
        kw_map = {}
        extra_kws = []
        for k in keywords:
            if k.arg is None:
                extra_kws.append(k.value)
            else:
                kw_map[k.arg] = self.expr(k.value)
        for kname, val in kw_map.items():
            if kname in names:
                idx = names.index(kname)
                while len(slot_exprs) <= idx:
                    slot_exprs.append("nil")
                slot_exprs[idx] = val
            else:
                extra_kws.append((kname, val))
        if extra_kws:
            return self.generic_call_with_args_poslist(pos_args, keywords)
        return f"({', '.join(slot_exprs)})" if slot_exprs else "()"

    def generic_call_with_args_poslist(self, pos_args, keywords) -> str:
        pos_exprs = []
        for a in pos_args:
            if isinstance(a, ast.Starred):
                pos_exprs.append(f"unpack(py.iter_list({self.expr(a.value)}))")
            else:
                pos_exprs.append(self.expr(a))
        kw = self.kwargs_table(keywords)
        return ", ".join(pos_exprs + ([kw] if kw != "nil" else []))

    def name_call_expr(self, node: ast.Call, name: str) -> str:
        scope_info_early = self.scope.lookup(name)
        if scope_info_early and scope_info_early[0] == "skip_sym":
            if name == "get_after_completion_config":
                return 'py.tup({}, "none")'
            if name == "execute_after_completion":
                return "false"
            return "nil"
        # Builtins
        if name == "range":
            args = [self.expr(a) for a in node.args]
            return f"py.range({', '.join(args)})"
        if name == "len":
            return f"py.len({self.expr(node.args[0])})"
        if name == "int":
            return f"py.int({self.expr(node.args[0]) if node.args else '0'})"
        if name == "float":
            return f"py.float({self.expr(node.args[0]) if node.args else '0'})"
        if name == "str":
            return f"py.str({self.expr(node.args[0]) if node.args else 'nil'})"
        if name == "bool":
            return f"py.truthy({self.expr(node.args[0]) if node.args else 'nil'})"
        if name == "abs":
            return f"math.abs(py.num({self.expr(node.args[0])}))"
        if name == "round":
            a = self.expr(node.args[0]) if node.args else "0"
            b = self.expr(node.args[1]) if len(node.args) > 1 else "0"
            return f"py.round({a}, {b})"
        if name in ("min", "max"):
            fn = "py.min" if name == "min" else "py.max"
            kw = self.kwargs_table(node.keywords)
            if node.keywords:
                return f"{fn}_kw({kw}, {self.positional_args_list(node.args)})"
            return f"{fn}({self.positional_args_list(node.args)})"
        if name == "sum":
            return f"py.sum({self.expr(node.args[0])})"
        if name in ("any", "all"):
            # generator passed directly as function? `any(expr for ...)` handled via emit_comprehension returning table
            return f"py.{name}({self.expr(node.args[0])})"
        if name == "next":
            a = self.expr(node.args[0])
            b = self.expr(node.args[1]) if len(node.args) > 1 else "nil"
            return f"py.next({a}, {b})"
        if name == "divmod":
            return f"py.divmod({self.expr(node.args[0])}, {self.expr(node.args[1])})"
        if name == "id":
            return f"py.id({self.expr(node.args[0])})"
        if name == "isinstance":
            a = self.expr(node.args[0])
            tnode = node.args[1]
            # TextMatchResult or tuple of types
            tname = ast.unparse(tnode)
            if tname in ("TextMatchResult", "list", "tuple", "dict", "str", "int"):
                return f"py.isinstance({a}, {lua_str(tname)})"
            return f"py.isinstance({a}, {lua_str(tname)})"
        if name == "getattr":
            a = self.expr(node.args[0])
            b = self.expr(node.args[1])
            c = self.expr(node.args[2]) if len(node.args) > 2 else "nil"
            return f"py.getattr({a}, {b}, {c})"
        if name == "sorted":
            a = self.expr(node.args[0])
            kw = {k.arg: k.value for k in node.keywords if k.arg}
            key = self.expr(kw["key"]) if "key" in kw else "nil"
            rev = self.expr(kw["reverse"]) if "reverse" in kw else "false"
            return f"py.sorted({a}, {key}, {rev})"
        if name == "list":
            if not node.args:
                return "{}"
            return f"py.to_list({self.expr(node.args[0])})"
        if name == "tuple":
            if not node.args:
                return "py.tup()"
            return f"py.to_tuple({self.expr(node.args[0])})"
        if name == "dict":
            if node.args:
                return f"py.dict({self.positional_args_list(node.args)})"
            if node.keywords:
                return self.kwargs_table(node.keywords).replace("__py_kw = true, ", "").replace("__py_kw = true", "{}")
            return "py.dict()"
        if name == "set":
            if node.args:
                return f"py.set({self.expr(node.args[0])})"
            return "py.set()"
        if name == "zip":
            return f"py.zip({self.positional_args_list(node.args)})"
        if name == "enumerate":
            a = self.expr(node.args[0])
            b = self.expr(node.args[1]) if len(node.args) > 1 else "0"
            kw = {k.arg: k.value for k in node.keywords if k.arg}
            if "start" in kw:
                b = self.expr(kw["start"])
            return f"py.enumerate({a}, {b})"
        if name == "print":
            return f"py.print({self.positional_args_list(node.args)})"
        if name in ("super",):
            return "nil"

        # Custom special constructors / functions
        if name in ("backMainWinError", "cannotOperateGameError", "unableToFindTeamError", "InputAttributeError"):
            return self.positional_args_list(node.args) or lua_str(name)
        if name == "TextMatchResult":
            return f"py.mk_text_match({self.positional_args_list(node.args)})"
        if name == "get_task_hooks":
            return "{ on_enkephalin_stall = function(msg) log.error(msg); error('cannotOperateGameError: ' .. tostring(msg), 0) end, on_hdr_warning = nil, on_mirror_progress = nil, on_mirror_finished = nil, on_task_completed = nil }"
        if name in ("lru_cache", "begin_and_finish_time_log"):
            return "nil"

        # Resolve signature of target function/class
        if name == "update_model_for_retry" and getattr(self, "_um_fs", None) is not None:
            callee = clean_name(name)
            mapped = self.map_kwargs_to_positional(self._um_fs, node.args, node.keywords)
            if mapped.startswith("(") and mapped.endswith(")"):
                return f"{callee}{mapped}"
            return f"{callee}({mapped})"
        if name == "get_task_hooks":
            return "{ on_enkephalin_stall = function(msg) log.error(msg); error('cannotOperateGameError: ' .. tostring(msg), 0) end, on_hdr_warning = nil, on_mirror_progress = nil, on_mirror_finished = nil, on_task_completed = nil }"
        sig = None
        callee = clean_name(name)
        scope_info = self.scope.lookup(name)
        if name in MODULE_SIGS.get(self.mod, {}):
            sig = MODULE_SIGS[self.mod][name]
            callee = clean_name(name)
            # If local nested function with same name shadows global, use generic kwargs
            local_info = self.scope.lookup_local_only(name)
            if local_info and local_info[0] == "local_func_def":
                fn_node = local_info[1]
                sig = FuncSig(fn_node)
                # nested method functions have explicit `self` captured via upvalue, called without self!
            elif scope_info and scope_info[0] in ("method",):
                # Unqualified method call inside class? rare; treat self arg
                pass
        elif scope_info and scope_info[0] == "lazy_fn":
            # cross-module function: get signature from MODULE_SIGS[target_mod]
            sig = MODULE_SIGS.get(scope_info[1], {}).get(scope_info[2])
            callee = f'py.lazy("{scope_info[1]}", "{scope_info[2]}")'
        elif scope_info and scope_info[0] == "func" and scope_info[1] is not None:
            sig = scope_info[1]
            callee = clean_name(name)
        elif scope_info and scope_info[0] == "local_func_def":
            sig = FuncSig(scope_info[1])
            callee = clean_name(name)
        elif scope_info and scope_info[0] == "py_time_fn":
            return "Auto.now_s()"
        elif scope_info and scope_info[0] == "py_alias":
            callee = scope_info[1]
            if name in self.lazy_fn_owner:
                tmod_l, orig_l = self.lazy_fn_owner[name]
                sig = MODULE_SIGS.get(tmod_l, {}).get(orig_l)
            if callee == "sleep":
                return f"Auto.sleep({self.positional_args_list(node.args)})"
        elif scope_info and scope_info[0] == "lazy_cls":
            cls_name = scope_info[2]
            callee = f'py.lazy_val("{scope_info[1]}", "{cls_name}").new'
            sig = self.lookup_class_init_sig(scope_info[1], cls_name)
        elif scope_info and scope_info[0] == "class":
            cls_name = scope_info[1]
            # Find local class init sig
            cls_node = CLASSES_BY_MOD.get(self.mod, {}).get(cls_name)
            if cls_node is None:
                cls_node = self.find_class_node_in_tree(cls_name)
            callee = f"{clean_name(name)}.new"
            sig = self.get_init_sig(cls_node)
        elif name in GLOBAL_METHODS:
            # class defined in same module or known global class name
            if name in CLASSES_BY_MOD.get(self.mod, {}):
                cls_node = CLASSES_BY_MOD[self.mod][name]
                callee = f"{clean_name(name)}.new"
                sig = self.get_init_sig(cls_node)
            elif scope_info is None:
                callee = clean_name(name)
        elif scope_info and scope_info[0] in ("var", "modconst"):
            callee = clean_name(name)
            # local function stored in variable or closure
            local_info = self.scope.lookup_local_only(name)
            if local_info and local_info[0] == "local_func_def":
                sig = FuncSig(local_info[1])
            # If `defense_solution` is a bound method from `self._defense_this_round`:
            # callee is variable holding a closure (we make method value access return bound function? no, see attr_expr)
        else:
            # Check if `name` is a local nested function in enclosing function scopes
            s = self.scope.parent
            while s is not None:
                li = s.symbols.get(name)
                if li and li[0] == "local_func_def":
                    sig = FuncSig(li[1])
                    break
                s = s.parent
            callee = clean_name(name)

        # Special: Row(v) enum construction when Row is class name handled above (`Row.new` shouldn't happen for enum!)
        if name == "Row":
            return f"Row({self.positional_args_list(node.args)})"

        if sig is not None:
            mapped = self.map_kwargs_to_positional(sig, node.args, node.keywords)
            if mapped.startswith("(") and mapped.endswith(")"):
                return f"{callee}{mapped}"
            return f"{callee}({mapped})"
        return self.generic_call_with_args(callee, node.args, node.keywords)

    def find_class_node_in_tree(self, cls_name):
        for mod, classes in CLASSES_BY_MOD.items():
            if cls_name in classes:
                return classes[cls_name]
        return None

    def get_init_sig(self, cls_node):
        if cls_node is None:
            return None
        for m in cls_node.body:
            if isinstance(m, ast.FunctionDef) and m.name == "__init__":
                return FuncSig(m, is_method=True)
        if self.is_dataclass(cls_node):
            class FakeArgs:
                pass
            params = [a for a in cls_node.body if isinstance(a, ast.AnnAssign)]
            fs = FuncSig.__new__(FuncSig)
            fs.param_defs = [(p.target.id, p.value) for p in params]
            fs.kwonly = []
            fs.vararg = None
            fs.kwarg = None
            return fs
        return None

    def lookup_class_init_sig(self, mod, cls_name):
        cls_node = CLASSES_BY_MOD.get(mod, {}).get(cls_name)
        return self.get_init_sig(cls_node)

    def lookup_method_sig(self, method_name: str, obj_node=None, obj_cls_hint=None) -> FuncSig | None:
        # Special known auto signatures
        if method_name in AUTO_PARAM_NAMES and obj_node is not None and self.is_auto_expr(obj_node):
            fs = FuncSig.__new__(FuncSig)
            fs.param_defs = [(p, None) for p in AUTO_PARAM_NAMES[method_name]]
            fs.kwonly = []
            return fs
        # Narrow by class hint if known
        cands = GLOBAL_METHODS.get(method_name, [])
        if obj_cls_hint:
            for f in cands:
                if f.owner_class == obj_cls_hint:
                    return f
        if len(cands) == 1:
            return cands[0]
        # Disambiguate by class attributes / owner
        if obj_node is not None and isinstance(obj_node, ast.Attribute) and obj_node.attr == "shop":
            for f in cands:
                if f.owner_class == "Shop":
                    return f
        if obj_node is not None and isinstance(obj_node, ast.Name):
            if obj_node.id == "self" and obj_node.id in self.scope.symbols:
                pass
            # Check method owners that don't collide: `in_shop` collides (Mirror vs Shop).
            # For self:in_shop, find enclosing class!
            if obj_node.id == "self":
                cls_hint = self.current_enclosing_class()
                if cls_hint:
                    for f in cands:
                        if f.owner_class == cls_hint:
                            return f
            if obj_node.id in ("battle",):
                for f in cands:
                    if f.owner_class == "Battle":
                        return f
        if cands:
            # For static/class methods called via `Battle.foo`, signature excludes self
            return cands[0]
        return None

    def current_enclosing_class(self):
        # track via attribute `_cur_class_name` set during emit_function for methods
        return getattr(self, "_cur_class_name", None)

    def attr_call_expr(self, node: ast.Call, fn: ast.Attribute) -> str:
        method = fn.attr
        obj = fn.value
        obj_expr = self.expr(obj)

        # ---- auto.* methods ----
        if self.is_auto_expr(obj):
            return self.auto_call_expr(method, node)

        # ---- log.* ----
        if isinstance(obj, ast.Name) and (obj.id == "log" or obj.id == "logger") or (isinstance(obj, ast.Attribute) and obj.attr == "logger"):
            arg0 = self.expr(node.args[0]) if node.args else '""'
            if method == "exception":
                return f"log.error({arg0})"
            if method in ("info", "debug", "warning", "error"):
                lname = '"warn"' if method == "warning" else lua_str(method)
                return f"py.log_level({lname}, {arg0}, {self.expr(node.args[1]) if len(node.args) > 1 else 'nil'})"

        # ---- ocr.run(img) ----
        if isinstance(obj, ast.Name) and obj.id == "ocr" and method == "run":
            img = self.expr(node.args[0]) if node.args else "nil"
            return f"Auto.ocr_img({img})"

        # ---- ImageUtils.* ----
        if isinstance(obj, ast.Name) and obj.id == "ImageUtils":
            if method == "load_image":
                return f"Auto.load_image({self.expr(node.args[0])})"
            if method == "get_bbox":
                arg = node.args[0]
                # ImageUtils.get_bbox(ImageUtils.load_image(p)) -> Auto.get_bbox(p)
                if isinstance(arg, ast.Call) and isinstance(arg.func, ast.Attribute) and arg.func.attr == "load_image" and arg.args:
                    p = self.expr(arg.args[0])
                    return f"Auto.get_bbox({p})"
                return f"Auto.get_bbox({self.expr(arg)})"
            if method == "get_template_bbox":
                return f"Auto.get_template_bbox_raw({self.expr(node.args[0])})"
            if method == "crop":
                img = self.expr(node.args[0])
                box = self.expr(node.args[1])
                return f"py.mcall({img}, 'crop', py.pack({box}))"
        # `ImageUtils.get_bbox` special via attr chain handled above

        # ---- theme_list.get_effective_theme_pack_list ----
        if isinstance(obj, ast.Name) and obj.id == "theme_list":
            return f"py.mcall(theme_list, '{method}', py.pack({self.positional_args_list(node.args)}), {self.kwargs_table(node.keywords)})"

        # ---- cfg.get_value / set_value / rotate_team_queue ----
        if self.is_cfg_expr(obj):
            return f"py.cfg_mcall(cfg, '{method}', py.pack({self.positional_args_list(node.args)}), {self.kwargs_table(node.keywords)})"

        # ---- time.time / time.sleep / time.monotonic / time.strftime / time.localtime ----
        if isinstance(obj, ast.Name) and obj.id == "time":
            if method == "time":
                return "Auto.now_s()"
            if method == "monotonic":
                return "Auto.now_s()"
            if method == "sleep":
                return f"Auto.sleep({self.expr(node.args[0]) if node.args else '0'})"
            if method == "strftime":
                return f"py.time_mod.strftime({self.positional_args_list(node.args)})"
            if method == "localtime":
                return f"py.time_mod.localtime({self.positional_args_list(node.args)})"

        # ---- datetime.now / fromtimestamp ----
        if isinstance(obj, ast.Name) and obj.id == "datetime" and method in ("now", "fromtimestamp"):
            return f"py.datetime.{method}({self.positional_args_list(node.args)})"

        # ---- random.randint ----
        if isinstance(obj, ast.Name) and obj.id == "random" and method == "randint":
            return f"math.random({self.positional_args_list(node.args)})"

        # ---- re.match / re.sub / re.search / re.fullmatch ----
        if isinstance(obj, ast.Name) and obj.id == "re":
            if method == "match":
                return f"py.re_match({self.positional_args_list(node.args)})"
            if method == "search":
                return f"py.re_search({self.positional_args_list(node.args)})"
            if method == "fullmatch":
                return f"py.re_fullmatch({self.positional_args_list(node.args)})"
            if method == "sub":
                return f"py.re_sub({self.positional_args_list(node.args)})"

        # ---- str.maketrans ----
        if isinstance(obj, ast.Name) and obj.id == "str" and method == "maketrans":
            return f"py.maketrans({self.expr(node.args[0])})"

        # ---- heapq ----
        if isinstance(obj, ast.Name) and obj.id == "heapq":
            if method == "heappush":
                return f"py.heappush({self.positional_args_list(node.args)})"
            if method == "heappop":
                return f"py.heappop({self.positional_args_list(node.args)})"

        # ---- path_manager.initialize_paths() ----
        if isinstance(obj, ast.Name) and obj.id == "path_manager":
            if method == "initialize_paths":
                return "path_manager.initialize_paths()"
            if method in ("get_current_language", "get_current_theme"):
                return f"path_manager.{method}()"

        # ---- np.array / np.asarray ----
        if isinstance(obj, ast.Name) and obj.id in ("np", "numpy"):
            if method in ("array", "asarray"):
                if node.args and isinstance(node.args[0], ast.Attribute) and node.args[0].attr == "screenshot":
                    return "Auto.screen_img()"
                return f"{self.positional_args_list(node.args)}"
            if method == "zeros":
                return "{}"
            if method == "ones":
                return "{}"

        # ---- cv2.inRange(img, lo, hi) -> thresholded image handle for OCR ----
        if isinstance(obj, ast.Name) and obj.id == "cv2" and method == "inRange" and len(node.args) >= 2:
            return f"Auto.threshold_img({self.expr(node.args[0])}, {self.expr(node.args[1])})[2]"

        # ---- screen / game_process / retry_monitor / skip module calls ----
        if isinstance(obj, ast.Name):
            sinfo = self.scope.lookup(obj.id)
            if sinfo and sinfo[0] in ("skip_sym", "skip_mod"):
                return "nil"
            if sinfo and sinfo[0] == "exc_name":
                return lua_str(sinfo[1])

        # ---- Class static / class method calls: `Battle.foo(...)`, `Shop.RestartGame` etc. ----
        if isinstance(obj, ast.Name):
            sinfo = self.scope.lookup(obj.id)
            cls_name = None
            if sinfo and sinfo[0] == "class":
                cls_name = obj.id
            elif sinfo and sinfo[0] == "lazy_cls":
                cls_name = obj.id
            if cls_name is not None:
                # Static method on class: call dot-call `Class.method(...)` wrapped with py.staticmethod which ignores self
                # When Class.method wrapped via py.staticmethod, `Class.method(args...)` works directly!
                # Find sig (for staticmethods sig.is_method == False so self excluded from param_defs).
                mfs = self.find_method_on_class(sinfo[1] if sinfo[0] == "lazy_cls" else self.mod, obj.id, method)
                if sinfo[0] == "lazy_cls":
                    base_expr = f'py.lazy_val("{sinfo[1]}", "{sinfo[2]}")'
                else:
                    base_expr = clean_name(obj.id)
                return self.method_call_on(base_expr, method, node, mfs, force_self=False)

        # ---- `battle.fight(...)` on singleton imported via `from tasks.battle import battle` ----
        if isinstance(obj, ast.Name) and obj.id in SINGLETON_METHODS:
            sinfo = self.scope.lookup(obj.id)
            if sinfo and sinfo[0] == "singleton":
                singleton_expr = f'py.get_mod("{ "battle" if obj.id == "battle" else "event_handling" }").{obj.id}'
                if method in SINGLETON_METHODS[obj.id]:
                    mfs = self.find_method_on_class("battle" if obj.id == "battle" else "event_handling", "Battle" if obj.id == "battle" else "EventHandling", method)
                    return self.method_call_on(singleton_expr, method, node, mfs, force_self=True)

        # ---- Method on `self` or instance ----
        # Special _click_first_hit coordinate correction: AALC adds sinner_bbox offset, but Zig find_element already
        # returns full-screen client coordinates. Handle directly in Lua via custom override below.
        obj_cls_hint = self.guess_node_class(obj)
        mfs = self.lookup_method_sig(method, obj_node=obj, obj_cls_hint=obj_cls_hint)

        # If `fn` is attribute on local table that holds a function (e.g. `hooks.on_...`), handled via py.mcall.
        # For self:method / obj:method: use py.mcall which resolves instance method and passes self properly.
        # py.mcall(t, name, args_pack, kw) -> finds t[name], calls fn(t, ...) if mt.__cls.
        # For static method on instance (`self:_update_wait_time(...)` where _update_wait_time is static):
        # py.mcall would pass self -> py.staticmethod wrapper strips expected self! Works!
        # For `_defense_this_round` static method called on self (`self._defense_this_round()` value assignment):
        # handled in attr_expr below via bound wrapper? Let's make method call use direct method reference or py.mcall.

        # Special: EventHandling._click_first_hit -> direct emit without double crop offset
        if method == "_click_first_hit" and obj.id == "self" if isinstance(obj, ast.Name) else False:
            pass

        pos_s = self.positional_args_list(node.args)
        kw_s = self.kwargs_table(node.keywords)
        args_pack = f"py.pack({pos_s})" if pos_s else "py.pack()"
        kw_part = f", {kw_s}" if kw_s != "nil" else ""
        return f"py.mcall({obj_expr}, {lua_str(method)}, {args_pack}{kw_part})"

    def method_call_on(self, base_expr: str, method: str, node: ast.Call, mfs, force_self=False) -> str:
        mname = clean_name(method)
        pos = []
        for a in node.args:
            if isinstance(a, ast.Starred):
                pos.append(f"unpack(py.iter_list({self.expr(a.value)}))")
            else:
                pos.append(self.expr(a))
        kw = self.kwargs_table(node.keywords)
        if kw != "nil":
            pos.append(kw)
        if force_self and not (mfs and mfs.is_static):
            return f"{base_expr}:{mname}({', '.join(pos)})"
        return f"{base_expr}.{mname}({', '.join(pos)})"

    def find_method_on_class(self, mod, cls_name, method_name):
        cls_node = CLASSES_BY_MOD.get(mod, {}).get(cls_name)
        if cls_node is None:
            # try across all
            for m_cls in CLASSES_BY_MOD.values():
                if cls_name in m_cls:
                    cls_node = m_cls[cls_name]
                    break
        if cls_node is None:
            return None
        for m in cls_node.body:
            if isinstance(m, ast.FunctionDef) and m.name == method_name:
                decs = [ast.unparse(d) for d in m.decorator_list]
                return FuncSig(m, owner_class=cls_name, is_static=("staticmethod" in decs), is_method=True)
        return None

    def guess_node_class(self, obj) -> str | None:
        if isinstance(obj, ast.Name):
            if obj.id == "self":
                return self.current_enclosing_class()
            if obj.id == "battle":
                return "Battle"
            if obj.id == "event_handling":
                return "EventHandling"
        return None

    def auto_call_expr(self, method: str, node: ast.Call) -> str:
        if method in ("mouse_to_blank", "init_input", "clear_img_cache", "suspend_interactions", "resume_interactions", "mouse_click_blank"):
            # mouse_click_blank may take times/move_back
            if method == "mouse_click_blank":
                if not node.args and not node.keywords:
                    return "Auto.mouse_click_blank({ times = 1 })"
                return f"Auto.mouse_click_blank({self.auto_arr_table(node.args, node.keywords, AUTO_PARAM_NAMES.get('mouse_click_blank', []))})"
            return f"Auto.{method}()" if method != "mouse_to_blank" else f"Auto.mouse_to_blank({self.auto_arr_table(node.args, node.keywords, [])})"

        if method == "get_restore_time":
            return "Auto.get_restore_time()"
        if method == "get_template_position":
            return f"Auto.get_template_position({self.positional_args_list(node.args)})"
        if method == "get_screenshot_crop":
            return f"Auto.get_screenshot_crop({self.positional_args_list(node.args)})"
        if method == "find_feature_element":
            # (target, pic_crop=None, min_matches=8) -> AALC returns coordinates? Check source tail:
            # In search_road `if auto.find_feature_element("mirror/...", road_node_bbox, 50)` -> truthy test.
            # Return boolean or point. Auto.find_feature_element returns boolean -> truthy.
            return f"Auto.find_feature_element({self.positional_args_list(node.args)})"
        if method == "take_screenshot":
            return f"Auto.take_screenshot({self.auto_arr_table(node.args, node.keywords, ['gray', 'interval'])})"

        if method in ("find_element", "click_element", "find_text_element", "find_language_text", "get_text_from_screenshot", "find_regions_by_color"):
            pnames = AUTO_PARAM_NAMES[method]
            return f"Auto.{method}({self.auto_arr_table(node.args, node.keywords, pnames)})"

        if method in AUTO_PARAM_NAMES:
            pnames = AUTO_PARAM_NAMES[method]
            return f"Auto.{method}({self.auto_arr_table(node.args, node.keywords, pnames)})"

        # Fallback generic auto method via py.mcall on `auto` module table
        pos_s = self.positional_args_list(node.args)
        kw_s = self.kwargs_table(node.keywords)
        return f"py.mcall(auto, {lua_str(method)}, py.pack({pos_s}), {kw_s})"

    def auto_arr_table(self, args, keywords, pnames) -> str:
        # Map keywords to positions in pnames so all params become positional array entries `{a, b, ...}` or kw table.
        # Using kwargs table `{ __py_kw=true, target=..., threshold=... }` directly to `Auto.find_element({kw_table})`?
        # `Auto.map_call` expects `pos[i]` OR `kw[pname]`. If we pass `{pos_table}, {kw_table}` map_call handles both!
        # For keyword-heavy calls, pass `{ ...pos... }, { kw1 = v1, ... }` -> map_call merges!
        pos_strs = []
        for a in args:
            if isinstance(a, ast.Starred):
                pos_strs.append(f"unpack(py.iter_list({self.expr(a.value)}))")
            else:
                pos_strs.append(self.expr(a))
        pos_tbl = "{ " + ", ".join(pos_strs) + " }"
        kw_entries = []
        for k in keywords:
            if k.arg is not None:
                kw_entries.append(f"{lua_tbl_key(k.arg)} = {self.expr(k.value)}")
        kw_tbl = "{ " + ", ".join(kw_entries) + " }"
        return f"{pos_tbl}, {kw_tbl}"

ALLOWED_LITERAL_REQUIRE = {
    ("back_init_menu", "retry"),
    ("back_init_menu", "reward_card"),
    ("luxcavation", "back_init_menu"),
    ("make_enkephalin_module", "back_init_menu"),
    ("make_enkephalin_module", "retry"),
    ("get_prize", "retry"),
    ("battle", "back_init_menu"),
    ("battle", "event_handling"),
    ("battle", "retry"),
    ("battle", "team_formation"),
    ("select_theme_pack", "back_init_menu"),
    ("reward_card", "retry"),
    ("search_road", "back_init_menu"),
    ("search_road", "retry"),
    ("in_shop", "back_init_menu"),
    ("in_shop", "retry"),
    ("mirror", "back_init_menu"),
    ("mirror", "battle"),
    ("mirror", "event_handling"),
    ("mirror", "get_floor"),
    ("mirror", "in_shop"),
    ("mirror", "make_enkephalin_module"),
    ("mirror", "retry"),
    ("mirror", "reward_card"),
    ("mirror", "search_road"),
    ("mirror", "select_theme_pack"),
    ("mirror", "team_formation"),
    ("script_task_scheme", "back_init_menu"),
    ("script_task_scheme", "battle"),
    ("script_task_scheme", "get_prize"),
    ("script_task_scheme", "luxcavation"),
    ("script_task_scheme", "make_enkephalin_module"),
    ("script_task_scheme", "mirror"),
    ("script_task_scheme", "team_formation"),
}


# ---------------------------------------------------------------------------
# `mirror_const.lua` generation (pure Lua table constants + asset lists)
# ---------------------------------------------------------------------------

def py_val_to_lua(v, indent=0):
    pad = "    " * indent
    pad1 = "    " * (indent + 1)
    if v is True:
        return "true"
    if v is False:
        return "false"
    if v is None:
        return "nil"
    if isinstance(v, (int, float)):
        return repr(v) if isinstance(v, float) else str(v)
    if isinstance(v, str):
        return lua_str(v)
    if isinstance(v, tuple):
        if all(isinstance(x, (int, float)) and not isinstance(x, bool) for x in v):
            return "{" + ", ".join(py_val_to_lua(x, indent + 1) for x in v) + "}"
        return "{" + ", ".join(py_val_to_lua(x, indent + 1) for x in v) + "}"
    if isinstance(v, list):
        if not v:
            return "{}"
        return "{\n" + ",\n".join(pad1 + py_val_to_lua(x, indent + 1) for x in v) + "\n" + pad + "}"
    if isinstance(v, dict):
        if not v:
            return "{}"
        entries = []
        # Integer keys in Lua tables: use [k] syntax (0 -> [0], 1 -> [1]) BUT py.sub treats number keys as 0-based array index t[k+1]!
        # For `all_systems[0]` where all_systems is a dict with key 0, we need py.sub -> t[k+1] or dict_mt key_of.
        # Build dict via helper with explicit string/number pairs so dict_mt key_of handles 0 properly!
        kv_items = []
        for k, val in v.items():
            if isinstance(k, str):
                kv_items.append(f"[{lua_str(k)}] = {py_val_to_lua(val, indent + 1)}")
            else:
                kv_items.append(None)
        if all(x is not None for x in kv_items):
            return "{\n" + ",\n".join(pad1 + x for x in kv_items) + "\n" + pad + "}"
        # Mixed / numeric keys: use a builder expression
        parts = [f"[{lua_str(k)}] = {py_val_to_lua(val, indent + 1)}" for k, val in v.items() if isinstance(k, str)]
        tbl = "{" + ", ".join(parts) + "}" if parts else "{}"
        expr = f"py.dict({tbl})"
        extras = []
        for k, val in v.items():
            if not isinstance(k, str):
                extras.append(f"py.setsub({expr}, {py_val_to_lua(k)}, {py_val_to_lua(val, indent + 1)})")
        # Simpler deterministic helper via closure:
        inner = [f"local d = py.dict({tbl})"]
        for k, val in v.items():
            if not isinstance(k, str):
                inner.append(f"py.setsub(d, {py_val_to_lua(k)}, {py_val_to_lua(val, indent + 1)})")
        inner.append("return d")
        return "(function() " + "; ".join(inner) + " end)()"
    return lua_str(str(v))


def generate_mirror_const(aalc_root: str) -> str:
    tree = ast.parse(open(os.path.join(aalc_root, "tasks/__init__.py"), encoding="utf-8").read())
    env = {}

    class PyBinOp(ast.NodeVisitor):
        pass

    def eval_node(node):
        if isinstance(node, ast.Constant):
            return node.value
        if isinstance(node, ast.Dict):
            return {eval_node(k): eval_node(v) for k, v in zip(node.keys, node.values)}
        if isinstance(node, ast.List):
            return [eval_node(e) for e in node.elts]
        if isinstance(node, ast.Tuple):
            return tuple(eval_node(e) for e in node.elts)
        if isinstance(node, ast.Name):
            return env[node.id]
        if isinstance(node, ast.Subscript):
            d = eval_node(node.value)
            k = eval_node(node.slice)
            return d[k]
        if isinstance(node, ast.BinOp) and isinstance(node.op, ast.BitOr):
            a, b = eval_node(node.left), eval_node(node.right)
            c = dict(a)
            c.update(b)
            return c
        raise ValueError(ast.unparse(node))

    for stmt in tree.body:
        if isinstance(stmt, ast.Assign) and isinstance(stmt.targets[0], ast.Name):
            env[stmt.targets[0].id] = eval_node(stmt.value)

    out = [
        "-- GENERATED by tools/aalc_bridge/convert.py from AALC tasks/__init__.py & assets.",
        "-- Pure data module (requires py_runtime only for dict construction).",
        'local py = require("py_runtime")',
        "local M = {}",
    ]
    for k, v in env.items():
        out.append(f"M.{k} = {py_val_to_lua(v)}")

    shop_base = os.path.join(aalc_root, "assets", "images", "default", "share")
    for field, sub in (("must_purchase", "mirror/shop/must_purchase"),
                       ("must_be_abandoned", "mirror/shop/must_be_abandoned"),
                       ("fusion_result", "mirror/shop/fusion_result")):
        d = os.path.join(shop_base, sub)
        files = sorted(f for f in os.listdir(d) if f.endswith(".png")) if os.path.isdir(d) else []
        items = [f"{sub}/{f}" for f in files]
        lua_list = "{" + ", ".join(lua_str(x) for x in items) + "}"
        out.append(f"M.{field} = {lua_list}")
        # Also relative without mirror/ prefix? Keep AALC exact format `mirror/shop/.../*.png` (matches AALC _collect).

    out.append("py.register('mirror_const', M)")
    out.append("return M")
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------------------
# build_lua.zig `scanRequires` + `resolveModuleSpec` + cycle checker (Python port)
# ---------------------------------------------------------------------------

LAYER_ROOTS = ("battle", "shared", "gen")


def scan_requires(src: str) -> list[str]:
    specs = []
    i, n = 0, len(src)
    is_space = lambda c: c in " \t\r\n\v\f"
    is_ident_cont = lambda c: c.isalnum() or c == "_"
    while i < n:
        ch = src[i]
        if ch == "-" and i + 1 < n and src[i + 1] == "-":
            if i + 3 < n and src[i + 2] == "[" and src[i + 3] == "[":
                end = src.find("]]", i + 4)
                if end < 0:
                    raise ValueError("unclosed long comment")
                i = end + 2
            else:
                end = src.find("\n", i + 2)
                i = n if end < 0 else end + 1
            continue
        if ch in ("'", '"'):
            q = ch
            i += 1
            while i < n:
                if src[i] == "\\":
                    i += 2
                elif src[i] == q:
                    i += 1
                    break
                else:
                    i += 1
            continue
        if ch == "[" and i + 1 < n and src[i + 1] == "[":
            end = src.find("]]", i + 2)
            if end < 0:
                raise ValueError("unclosed long string")
            i = end + 2
            continue
        if ch == "r" and src[i:i + 7] == "require":
            prev_ok = (i == 0 or not is_ident_cont(src[i - 1]))
            next_ok = (i + 7 >= n or not is_ident_cont(src[i + 7]))
            if prev_ok and next_ok:
                j = i + 7
                while j < n and is_space(src[j]):
                    j += 1
                if j < n and src[j] == "(":
                    j += 1
                    while j < n and is_space(src[j]):
                        j += 1
                    if j >= n or src[j] not in ('"', "'"):
                        raise ValueError(f"require() with non-string literal at byte {i}")
                    q = src[j]
                    j += 1
                    lit = []
                    while j < n and src[j] != q:
                        if src[j] == "\\" and j + 1 < n:
                            lit.append(src[j + 1])
                            j += 2
                        else:
                            lit.append(src[j])
                            j += 1
                    if j >= n or src[j] != q:
                        raise ValueError("unclosed require literal")
                    j += 1
                    while j < n and is_space(src[j]):
                        j += 1
                    if j >= n or src[j] != ")":
                        raise ValueError("require() only supports literal string")
                    specs.append("".join(lit))
                    i = j + 1
                    continue
        i += 1
    return specs


def layer_of_rel(rel: str):
    first = rel.split("/", 1)[0]
    if first in LAYER_ROOTS:
        return first, None
    return "task", first


def resolve_module_spec(from_layer: str, from_task: str | None, spec: str, shared_dir: str, task_dir: str):
    segs = spec.split(".")
    if "" in segs or "/" in spec or "\\" in spec:
        raise ValueError(f"bad spec {spec}")
    if len(segs) >= 2 and segs[0] in LAYER_ROOTS:
        target_layer = segs[0]
        sub = "/".join(segs[1:])
        if target_layer == "shared":
            base = "shared/" + sub
            if not os.path.isfile(os.path.join(shared_dir, sub + ".lua")):
                raise FileNotFoundError(f"shared module missing for require('{spec}'): {base}")
            return base, "shared." + sub, "shared"
        raise ValueError(f"unsupported layer require {spec}")
    if len(segs) == 1:
        # Single-segment spec from a shared module: build_lua.zig `.shared` branch resolves `shared/<spec>`.
        # Single-segment spec from a task wrapper (`.task` branch) resolves `<task_id>/<spec>` - NOT shared!
        # Main agent's build_lua.zig must resolve single-segment `require("py_runtime")` from task wrappers
        # to `shared/py_runtime` for task init.lua files to find shared modules. We report both checks.
        if from_layer == "shared":
            base = "shared/" + spec
            if not os.path.isfile(os.path.join(shared_dir, spec + ".lua")):
                raise FileNotFoundError(f"shared module missing: {spec}")
            return base, "shared." + spec, "shared"
        else:
            # Task layer: check if task wrapper dir has this module OR falls back to shared.
            p_task = os.path.join(task_dir, spec + ".lua")
            p_sh = os.path.join(shared_dir, spec + ".lua")
            if os.path.isfile(p_task):
                tid = os.path.basename(task_dir)
                return f"{tid}/{spec}", f"{tid}.{spec}", "task"
            if os.path.isfile(p_sh):
                return "shared/" + spec, "shared." + spec, "shared"
            raise FileNotFoundError(f"module missing: {spec}")
    raise ValueError(f"unhandled dotted spec {spec}")


def verify_require_graph(shared_dir: str, task_init_dir: str | None = None):
    """Verify acyclic require graph among all generated shared modules + task init.lua entrypoints."""
    files = [f for f in os.listdir(shared_dir) if f.endswith(".lua")]
    file_keys = {}
    for f in files:
        rel = "shared/" + f[:-4]
        key = rel.replace("/", ".")
        file_keys[key] = ("shared/" + f, "shared", None)

    adj = {}
    for f in files:
        path = os.path.join(shared_dir, f)
        src = open(path, encoding="utf-8").read()
        specs = scan_requires(src)
        key = "shared." + f[:-4]
        deps = []
        for sp in specs:
            rel_t, key_t, lay_t = resolve_module_spec("shared", None, sp, shared_dir, shared_dir)
            deps.append((sp, rel_t, key_t))
        adj[key] = deps

    if task_init_dir:
        for tid in sorted(os.listdir(task_init_dir)):
            init_p = os.path.join(task_init_dir, tid, "init.lua")
            if not os.path.isfile(init_p):
                continue
            src = open(init_p, encoding="utf-8").read()
            for sp in scan_requires(src):
                try:
                    rel_t, key_t, lay_t = resolve_module_spec("task", tid, sp, shared_dir, os.path.join(task_init_dir, tid))
                except Exception as e:
                    raise RuntimeError(f"{tid}/init.lua: {e}") from e
                if key_t not in file_keys:
                    file_keys[key_t] = (rel_t.replace(".", "/") + ".lua", lay_t, tid)

    state = {}
    order = []

    def visit(k, stack):
        if state.get(k) == 2:
            return
        if state.get(k) == 1:
            raise RuntimeError("require cycle: " + " -> ".join(stack + [k]))
        state[k] = 1
        src_path = None
        if k.startswith("shared."):
            src_path = os.path.join(shared_dir, k[len("shared."):].replace(".", "/") + ".lua")
        if src_path and os.path.isfile(src_path):
            specs = scan_requires(open(src_path, encoding="utf-8").read())
            for sp in specs:
                rel_t, key_t, _ = resolve_module_spec("shared", None, sp, shared_dir, shared_dir)
                visit(key_t, stack + [k])
        state[k] = 2
        order.append(k)

    for k in list(file_keys.keys()):
        visit(k, [])
    return order, len(adj)


# ---------------------------------------------------------------------------
# Main entrypoint
# ---------------------------------------------------------------------------

def copy_runtime_files():
    for fname in ("py_runtime.lua", "aalc_auto.lua"):
        src = os.path.join(HERE, fname)
        dst = os.path.join(SHARED_DIR, fname)
        if os.path.abspath(src) != os.path.abspath(dst):
            shutil.copyfile(src, dst)


def generate_all(aalc_root=DEFAULT_AALC, write=True):
    pre_scan(aalc_root)
    os.makedirs(HERE, exist_ok=True)
    generated = OrderedDict()

    # mirror_const first
    mc_src = generate_mirror_const(aalc_root)
    generated["mirror_const"] = mc_src

    for mod in MODULES:
        tp = Transpiler(mod, MODULE_TREES[mod])
        lua_src = tp.run()
        generated[mod] = lua_src

    if write:
        copy_runtime_files()
        for name, src in generated.items():
            with open(os.path.join(SHARED_DIR, name + ".lua"), "w", encoding="utf-8", newline="\n") as f:
                f.write(src)
    return generated


if __name__ == "__main__":
    root = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_AALC
    gen = generate_all(root, write=True)
    print(f"Generated {len(gen)} modules into {SHARED_DIR}")
    for k, v in gen.items():
        print(f"  {k}.lua: {len(v.splitlines())} lines")
