# Limbus Lua 任务模块约定

运行时：Lua 5.1 / LuaJIT 沙箱（无 `os`/`io`/`ffi`/`goto`/`bit`，**禁止修改全局标准库**如 `table.unpack`）。
**唯一行为基准：`temp/AhabAssistantLimbusCompany/tasks/` 上游原项目代码（UTF-8）。**
全部任务逻辑以原生、符合 Lua 最佳实践的写法实现；不要引入 Python 语义模拟层或转译残留。

## 核心规范

1. **模块结构与领域分层**：顶层静态 `local x = require("shared.<domain>.<mod>")`，模块表 `local M = {} ... return M`。领域依赖为严格单向 DAG（由 `build_lua.zig` 在构建期强校验）：
   - `runtime` → 无内部依赖
   - `system` → `runtime`
   - `team` / `daily` / `schemacraft` → `runtime`、`system`
   - `battle` → `runtime`、`system`、`team`
   - `tools` → `runtime`、`system`、`daily`
   - `mirror` → `runtime`、`system`、`team`、`battle`、`daily`
   - `flows` → 任意领域
   跨层反向协作（如 `retry.restart_game -> back_init_menu`、`back_init_menu -> reward_card`）通过回调注册注入，禁止 `util.mod` 逆向查表。仅在同域测试覆盖门面（`shared.mirror.search_road`）保留 `util.register` / `util.mod`。
2. **标准类模板**：
   ```lua
   local Foo = {}
   Foo.__index = Foo
   function Foo.new(a, b)
       return setmetatable({ a = a, b = b }, Foo)
   end
   function Foo:method() ... end
   ```
   不使用 `__init__`、`__repr__`、`__cls`、`__cls_table`、`__cls_name`；打印需求实现 `__tostring`。
3. **函数签名与调用**：
   - ≤3 个顺序参数使用普通位置参数；可选/多选项使用单个可选 `opts` 表（`opts = opts or {}`）。
   - 不写 `arg1..arg9` 或多位置 `type(x) == "table"` 参数嗅探。
   - 调用方省略空表：`Auto.take_screenshot()`、`Auto.mouse_to_blank()`、`Auto.find_element("a.png")`。
   - 点/冒号严格一致：带 `self` 用 `:`，无 `self` 用 `.`。
4. **控制流（Lua 5.1 无 `continue`）**：
   - 单层跳过用 `repeat ... break ... until true` 或抽 `step()` 子函数返回 `nil` / 哨兵表。
   - 不使用 `should_continue`、`_brk`、`-- continue`、`-- pass` 占位空分支。
5. **条件与索引**：
   - 显式布尔直接 `if flag then`；来自配置/JSON 的开关统一使用 `util.is_enabled(v)`（`v ~= nil and v ~= false and v ~= 0 and v ~= ""`），不使用全局 `util.truthy` 或重复定义局部 `is_enabled`。
   - 数组与循环统一 **1-based**（`for i = 1, n do`）；仅在像素偏移/取模/外部 0-based 配置 ID 处局部 `- 1`。
   - 有序映射使用 `{ weights = map, entries = { { k, v }, ... } }`，不使用 `__order` / `__kt` 魔法键。
6. **错误与取消**：
   - 不抛 Python 异常名字符串（`TypeError`/`KeyError`/`IndexError`/`ValueError`/`FileNotFoundError`）；使用清晰 Lua 消息或带 `kind` 字段的结构化错误表。
   - 所有 `pcall` 必须透传取消错误：`if util.is_cancel(err) then error(err, 0) end`。
7. **协作式 Sleep 钩子**：`neo_task_runner` 通过 `rpc.set_sleep_handler(fn)` 注入切片休眠，不双表 patch `Auto.sleep`。

## 公共模块

- `shared/runtime/game_const`：跨战斗/镜牢共用的游戏静态数据（罪孽颜色、体系、罪人映射）；`shared/mirror/mirror_const` 仅保留镜牢专属常量并重导出通用字段。
- `shared/system/game_lifecycle`：`start_game`、`init_game`、`ensure_simulator_game_started`、`_game_processes`、`kill_game`（供 `retry`、工具、编排复用，不再上依赖 `script_task_scheme`）。
- `shared/runtime/limbus_util`：`deep_eq`、`copy`、`deep_copy`、`sorted`、`sort_inplace`、`min_list`、`max_list`、`round`（银行家舍入）、`to_int`、`num`、`split`、`strip`、`format_hms`、`is_cancel`、`register`/`mod`，以及 UTF-8 词边界/数字归一化匹配辅助函数。
- `limbus_time`：`wall_s`、`now_s`、`now_ms`、`sleep`、`parts`、`now`、`from_timestamp`、`replace_time`、`strftime`、`get_day_of_week`、`calculate_the_teams`、`check_hard_mirror_time`。
- `limbus_cfg`：`cfg`、`get`/`set`、`get_value`/`set_value`（点调用）、`theme_list`（返回 `{ weights, entries }`）、`normalize_and_sync_team_state`、`rotate_team_queue`。
- `mirror_const`：1-based 常量数组与资产路径表。
- `limbus_auto`（门面：`Auto`、`auto`、`path_manager`、`json`、`rpc`）：
  - `Auto.take_screenshot(gray, interval)`（`gray` 默认 `true`）
  - `Auto.find_element(target, opts)` / `Auto.click_element(target, opts)`
  - `Auto.find_text_element(target, my_crop, opts)` / `Auto.find_language_text(zh, en, my_crop, opts)`
  - `Auto.get_text_from_screenshot(crop, opts)` / `Auto.find_regions_by_color(roi, opts)`
  - `Auto.mouse_click(pos, opts)` / `Auto.mouse_action_with_pos(coords, opts)` / `Auto.mouse_drag(pos, opts)` / `Auto.mouse_drag_down(pos, opts)` / `Auto.mouse_swipe_for_scroll(pos, opts)` / `Auto.mouse_swipe_for_team_scroll(pos, opts)` / `Auto.mouse_drag_link(points, opts)`
  - `Auto.mouse_click_blank(opts)` / `Auto.mouse_to_blank(opts)` / `Auto.mouse_move(pos_or_x, y)`

## 校验命令

```powershell
zig build lua-check -- --entry dev/lua/tests/run.lua   # 含静态风格门禁 + 离线测试
zig build build-lua -- --check
zig build build-lua -- all
```
