# AGENTS.md — Neo Limbus 开发约定

## 1. 语言与工具链（禁止 `.py` 入库）

- **仓库内不得放置或提交 Python（`.py`）代码**。
- 构建、代码生成、资源抓取与校验工具统一用纯 **Zig**（`games/limbus/tools/*.zig`，通过 `build.zig` 暴露步骤），前端用 **TypeScript / NSH**，打包发布脚本用 **PowerShell**（`dev/*.ps1`）。
- 常用工具命令：
  - `zig build fetch-catalog`：更新元数据 TSV 与 WebP 图鉴缓存（调用 `curl.exe`）
  - `zig build build-catalog-pack` / `zig build test-catalog-pack`：打包/测试 `limbus_catalog.bin`
  - `zig build gen-ui-catalog` / `zig build gen-ui-presets`：生成 `ui/src/*.generated.ts`
  - `zig build build-lua -- all`：构建开发期 Lua 任务包（`games/limbus/dist/`）
  - `zig build build-templates`：打包 OpenCV 灰阶识别模板 `limbus_templates.bin`

## 2. Debug / 性能日志约定（Release 零损耗裁剪）

开发期可放心保留或新增调试/耗时日志，**不要打包前手工删除**；发布构建会自动剔除：

- **Zig 层**：
  - 高频调试日志、时间戳采集（如 `[ocrtime]` / `[ocrbox]`）统一包在 `if (comptime build_options.debug_logs) { ... }` 中。
  - `build.zig` 的 `-Ddebug-logs` 选项默认 `Debug` 为 `true`、`Release*` 为 `false`，通过单一 `build_options.createModule()` 共享给 `neo_automation` 和 `neo_limbus_game`。
  - 关键启动状态、`[warn]` 与 `[error]` 告警保留，便于排查用户反馈。
- **Lua 层**：
  - 调试日志统一写成独立语句 `log.debug(...)` / `log_obj.debug(...)`（避免放进赋值、`return` 或带副作用的表达式里）。
  - 大段仅用于本地优化/统计的代码用 `-- @debug-begin` 与 `-- @debug-end` 标记包裹。
  - `dev/package_release.ps1` 会调用 `automation-build-lua --game-root ... --dist-dir ... all --strip-debug` 将裁剪产物直接写入发布暂存目录，**不覆盖本地开发用的 `games/limbus/dist/`**；同时 `build_lua.zig` 会注入 `_G.__LIMBUS_DEBUG_LOGS = false`，配合 `rpc.lua` 的 `noop` 与 `lua_bindings.zig` 的编译期短路做双保险。
- **UI（NSH）层**：
  - 不要留存高频 `console.log`；运行时状态日志统一走 `appendLog()`（受 `logEnabled()` 开关控制）。

## 3. 图片与资源打包约定

- **视觉识别模板**：`games/limbus/assets/images/` → `limbus_templates.bin`（`NLTMPL02`，裁剪后 1 通道 `GRAY8` + 1/4 金字塔 + bbox-only）。
- **UI 图鉴卡面与图标**：`games/limbus/assets/catalog/{sinners,identities,egos,icons}` → `limbus_catalog.bin`（`NLCAT01`，**原分辨率、原字节未重编码、不降分辨率**，4 字节对齐拼接 + 排序索引，常驻内存仅约 11 KB；不要混进 `limbus_templates.bin`，也不要在 `.bin` 内再套 gzip/xz）。
- 后端 `GET /api/catalog/image?path=...` 优先从 `limbus_catalog.bin` 按需 `readPositionalAll` 读取（不长持文件句柄，支持热替换重载），并返回 `Cache-Control: public, max-age=31536000, immutable` 与 `ETag`（支持 `304`）；缺失时才回退散文件。
- 前端 `mock` 模式走 `asset:/catalog/...`，切到 `real` 模式时自动调用 `setCatalogHttpBase` 走后端 `/api/catalog/image`。
- `dev/package_release.ps1` 优先只打包 `limbus_catalog.bin`（替代 359 个散 `.webp`）。

## 4. 验证与工作区边界

- 改前端后运行：`cd ui && nsh check && nsh test`。
- 改 Lua 打包/任务后，可用 `zig build build-lua -- all --strip-debug --dist-dir <临时目录>` 验证裁剪结果与 LuaJIT 语法。
- 改 `catalog_pack.zig` 后运行：`zig build test-catalog-pack` 和 `zig build build-catalog-pack -- --check`。
- 改 `build.zig` 或跨模式编译期开关后，使用独立 `--prefix <临时目录>` 分别验证 `ReleaseFast` 与 `Debug`，避免覆盖正在运行的 `zig-out/bin/` 进程文件。
- 不要修改 `temp/` 参考仓库；不要终止用户预先运行的游戏或后台进程（如 `LimbusCompany`、`neo-limbus-agent`、`neo-limbus-viewer`、开发期 `nsh`）。
