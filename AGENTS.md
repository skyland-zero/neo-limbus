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
  - `build.zig` 的 `-Ddebug-logs` 选项默认**所有模式（含本地 `ReleaseFast`）均为 `true`**，`dev/package_release.ps1`（GitHub Actions 发布构建）显式传 `-Ddebug-logs=false` 才在编译期裁剪；通过单一 `build_options.createModule()` 共享给 `neo_automation` 和 `neo_limbus_game`。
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

## 4. UI（NSH）组件与原生动画约定

- **能用 NSH 内置组件的全部优先用 NSH 组件**（如 `nsh/base`、`nsh/base/plot`），不要手写同类替代控件。
- **默认开启 NSH 原生动画**，不要自行实现定时器/RAF 缓动或手动位移指示器：
  - Tab 与分段切换统一用 `Tabs` + `Tab` 并配置 `indicatorClass` / `indicatorStyle`（原生弹簧滑动指示器）；禁止在选中态切换字重（统一 `font-medium`）或增删 `border`（常驻 `border border-transparent`），防止文字与边框跳动。
  - 折叠区域：`AccordionPanel` 与 `Collapsible` 默认开启 `reveal`（原生弹簧高度过渡），箭头配合 `transition-transform duration-150 ease-out rotate-90`。
  - 浮层与进度：`Popover` / `Select` 配齐 `popupStartingClass` / `popupEndingClass` + `transition-all`；`Dialog` 使用原生 `animation="fade"` + `backdropClass` 过渡；`Progress` 指示条配 `transition-all duration-300 ease-out`。
  - 图表：`Plot` 默认配置 `appearGeneration` + `motion`（及 `Bar` 的 `stagger`）。
  - 页面/子视图/面板显隐与 `Toast`：统一使用 `createMotion` 内置预设（如 `fadeIn` / `fadeInLeft` / `fadeInRight` / `fadeInUp` / `fadeInDown` / `popIn`）配合 `transition-*` / `active:scale-*`。
  - 例外：`Image.fadeDuration` 保持 `0`，避免本地缓存图片切换时闪烁。
- 弹框（`CenteredDialog` 等）按 `windowSize()` 动态约束宽高与内部滚动区，不得写死大尺寸导致小窗溢出；缩略图与预览按真实素材比例布局（图鉴方图 `1:1`，看板横图 `16:9`）。

## 5. 验证与工作区边界

- 改前端后运行：`cd ui && nsh check && nsh test`。
- 改 Lua 打包/任务后，可用 `zig build build-lua -- all --strip-debug --dist-dir <临时目录>` 验证裁剪结果与 LuaJIT 语法。
- 改 `catalog_pack.zig` 后运行：`zig build test-catalog-pack` 和 `zig build build-catalog-pack -- --check`。
- 改 `build.zig` 或跨模式编译期开关后，使用独立 `--prefix <临时目录>` 分别验证 `ReleaseFast` 与 `Debug`，避免覆盖正在运行的 `zig-out/bin/` 进程文件。
- 不要修改 `temp/` 参考仓库；不要终止用户预先运行的游戏或后台进程（如 `LimbusCompany`、`neo-limbus-agent`、`neo-limbus-viewer`、开发期 `nsh`）。

## 6. 游戏操作方式（默认 MCP / 界面）

- 启动任务、观察游戏状态、截图/OCR/模板匹配、点按或停止任务时，**默认优先使用 Limbus 自动化 MCP**（`limbus-automation-mcp.exe`，工具见 `framework/protocol/mcp.zig`：`start_task` / `run_status` / `events` / `screenshot` / `ocr` / `match` / `tap` / `stop_task` 等）或**界面操作**（OpenCode 界面工具 / `ok-use` / 应用 UI）。
- 不要为了省事直接手写 HTTP API + 临时 PowerShell/Python 脚本拼 payload 来操作游戏；只有 MCP 与界面都不可用时才回退到 agent HTTP API，并在回复中说明原因，且必须核对数组字段（如 `observe_ego_gift_selected`、`discard_systems`）确实序列化为 JSON 数组。
- 游戏任务运行中优先通过 MCP/agent 的日志、状态、截图和统计接口观察，不要抢占输入或干扰用户正在运行的游戏/自动化进程。
