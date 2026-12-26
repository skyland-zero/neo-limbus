# Neo Limbus

NSH（0.10）TSX + Rust 原生组件的 Windows 试验项目：**NSH 只做控制台与低频画面预览**，真正的 RDP 子会话画面放在独立的 Zig 构建的 Win32 窗口（`neo-limbus-viewer.exe`）里，子会话桌面固定 **1920×1080**。后续在子会话内跑 Zig 自动化 agent（Steam 版《边狱巴士》）。

旧方案（把 RDP ActiveX 以 owned popup / anchor 方式嵌进 NSH 舞台）已废弃：NSH 0.10 在 Windows 11 上主窗口恒带 `WS_EX_NOREDIRECTIONBITMAP`，普通子 HWND 不合成，overlay 要手工跟随，明显不如 ok-script 的“独立普通窗口 + `AtlAxWin` 真子窗口”。

## 结构

目录布局对齐 `neo-fgo`：根 Zig 工作区 + `games/limbus/` 游戏包 + `ui/` NSH 前端。

```
neo-limbus/
├─ framework/                  通用自动化内核（Engine/LuaJIT/OpenCV shim/OCR/REST/MCP/device_win）
│  └─ platform/                win32 C 源码与 WGC shim（wgc_shim/ 为独立 Rust crate，提供 nlc_wgc.dll）
├─ games/limbus/               Limbus 游戏包（策略配置、模板、Lua 任务）
│  ├─ game.json / root.zig     游戏包清单与模块入口（含 resolveOcrDir）
│  ├─ host/                    agent_main / server_main / mcp_main / automation_host
│  ├─ core/                    AALC 模板/OCR/颜色引擎 + Lua 绑定 + schemacraft/YOLO 原生算子
│  ├─ tasks/                   按任务域分组的 Lua 任务入口
│  │  ├─ routines/             full_script_task / daily_task
│  │  ├─ daily/                claim_rewards / enkephalin / exp_luxcavation / thread_luxcavation
│  │  ├─ mirror/               mirror_dungeon
│  │  ├─ team/                 team_formation
│  │  └─ system/               back_init_menu / restart_game
│  ├─ shared/                  按领域分层的 Lua 公共模块（build_lua 强制单向依赖 DAG）
│  │  ├─ runtime/              基础设施与全局常量（limbus_auto / util / cfg / time / game_const / json）
│  │  ├─ system/               生命周期与恢复（game_lifecycle / retry / back_init_menu）
│  │  ├─ team/                 编队（team_formation）
│  │  ├─ battle/               战斗（battle / battle_parts / event_handling / infinite_battle）
│  │  ├─ daily/                日常资源（get_prize / luxcavation / make_enkephalin_module）
│  │  ├─ mirror/               镜牢（core/run/road/... / in_shop / search_road / reward_card / theme_pack）
│  │  ├─ schemacraft/          图式构筑工具
│  │  ├─ tools/                无头工具（enkephalin_assembly / screenshot_tool）
│  │  └─ flows/                跨领域编排（script_task_scheme）
│  ├─ dist/                    构建产物（gitignored，平铺 <task>.lua|json）
│  ├─ assets/                  audio / images / model / limbus_templates.bin / theme_pack_list.yaml
│  └─ tools/                   build_lua / build_templates / vision_test / lua_smoke
├─ ui/                         NSH 前端（App.tsx、nsh.json）
│  └─ native/neo-limbus-native/  native 组件 neo-limbus.preview（Rust）
├─ tools/                      仓库级独立工具（viewer/、humanizer_viz.zig）
├─ dev/                        部署/离线校验脚本（deploy_public、lua_check、lua/tests）
├─ docs/                       neo-limbus-plan.md
├─ assets/ocr/                 共享 OCR 模型与 onnxruntime.dll（唯一来源）
└─ third_party/                vendored（stb / opencv-shim / websocket）
```

进程分工：

```
NSH（ui/，TSX + neo-limbus-native）
├─ 控制台：打开/隐藏/退出远程窗口、仅观看/手动、注销、凭据
├─ 退出 NSH：提示“保持挂机（最小化）/ 停止并注销 / 取消”
├─ 舞台：neo-limbus.preview（Rust）
│   ├─ 启动/驱动 neo-limbus-viewer.exe（stdin/stdout JSON 行）
│   ├─ 收到 viewer 的 HWND 后用 WGC 抓窗口（约 2s 一帧）
│   └─ Direct2D 画 480 宽 BGRA 预览（16:9 letterbox）
└─ 不承载任何 RDP ActiveX

neo-limbus-viewer.exe（根 zig build → C 源码）
├─ 普通顶窗 WS_OVERLAPPEDWINDOW（无 WS_EX_NOREDIRECTIONBITMAP）
├─ AtlAxWin 真子窗口 + MsRdpClient9NotSafeForScripting
├─ ConnectToChildSession=true，1920×1080，凭据弹窗禁用
├─ 进程只连一次；quit 时 Disconnect 后直接退出（不 DestroyWindow）
├─ 关窗/最小化只“park”：移到 NSH 客户区内、z-order 底部（RDP 保持连接）
└─ stdout: ready / window{hwnd} / view / state / closed

neo-limbus-agent.exe（子会话内，根 zig build）
├─ 内嵌 framework/ 自动化引擎（LuaJIT 任务、AALC 视觉、REST/SSE、MCP）
├─ 内嵌 framework/ 自动化引擎与 Win32 会话设备（WGC/PrintWindow/BitBlt + 可配置 SendInput/PostMessage）
└─ 命名管道 + framering 供 NSH/调试侧读取
```

## 构建与运行

```powershell
# 根工作区（Zig 0.17.1）：agent/server/mcp/viewer + stb/flow_lua/opencv shim DLL
# 产物统一在 zig-out\bin
zig build

# 只重建远程窗口
zig build viewer

# Limbus Lua 任务（games/limbus/dist/<task>.lua|json）
zig build build-lua -- all

# NSH
cd ui
nsh check
nsh test          # headless（无原生组件）
nsh run .         # Windows 开发宿主，弹出 Neo Limbus
```

viewer 路径优先取环境变量 `NEO_LIMBUS_VIEWER`，否则按开发布局找 `<repo>/zig-out/bin/neo-limbus-viewer.exe`；打包后还会找宿主 exe 同目录的 `neo-limbus-viewer.exe`。

## 协议（NSH ↔ viewer，JSON 行）

stdin（NSH → viewer）：

```json
{"cmd":"connect","user":"MicrosoftAccount\\you@outlook.com","password":"..."}
{"cmd":"connect"}
{"cmd":"viewOnly","on":true}
{"cmd":"focus"} {"cmd":"show"|"restore"} {"cmd":"park"}
{"cmd":"park","offscreen":true}
{"cmd":"preview"}      // 兼容；帧实际由 NSH 的 WGC 抓
{"cmd":"quit"}
```

stdout（viewer → NSH）：

```json
{"event":"ready"}
{"event":"window","hwnd":123456}
{"event":"view","view":"shown|parked|offscreen"}
{"event":"state","state":"connecting|connected|logging_in|disconnected|error","reason":0,"detail":null,"session":3}
{"event":"closed"}
```

- `connect` 不带凭据时先尝试自动登录；失败由 NSH 打开应用内凭据表单。
- `park`：把 viewer 移到 NSH 客户区内、置底，window 仍可见/合成，WGC 继续出帧；NSH 最小化时 viewer 自动移到屏外（`offscreen`），RDP 连接和游戏进程保持。关窗/X/最小化按钮都走 park，不会退出进程。
- `quit`：只由 NSH 的“退出远程窗口”发送；`Disconnect()` 后进程退出，子会话和游戏继续（预览暂停）。重新打开会新起 process/控件并连回同一子会话。
- `show` / `restore`：把 viewer 恢复到 park 前保存的位置并前台；如果 NSH 已最小化，viewer 会由 park 跟随逻辑在恢复后重新停回 NSH 后面。
- 进程内**不** `DestroyWindow` RDP 控件：会触发控件 RPC 线程 `0xc000041d`；交给进程退出回收。
- `neo-limbus.preview` 额外把 `sync` 时仍存在的子会话报告为 `closed` + `session`，重开 NSH 也能显示“游戏继续”。

## 为什么预览用 WGC

RDP ActiveX 的画面是 DirectX 渲染：`PrintWindow(..., 3)`、`WM_PRINTCLIENT`、`BitBlt` 都只拿到黑图（实测），而 Windows Graphics Capture 能正常抓到 viewer 窗口（包含被遮挡/在副屏的情况，实测抓到 1920×1080 子会话桌面）。所以 `neo-limbus.preview` 用 `windows-capture` crate 在 Rust 侧抓 viewer 的 HWND，viewer 不再自己做截图。

- 抓帧间隔 2s；WGC 是“有变化才出帧”，空闲时预览保持最后一帧。
- 预览缩到 480 宽（保持比例），Direct2D `B8G8R8A8_UNORM` + `ALPHA_MODE_IGNORE` 绘制并 letterbox。
- **隐藏远程窗口时 viewer 不是 SW_HIDE，而是移到 NSH 客户区内、置底**：窗口仍可见/合成，WGC 能抓到被完全遮挡的 RDP 画面（实测在隐藏状态下，子会话里打开记事本，预览帧继续增加）。
- NSH 最小化时 viewer 自动移到虚拟屏幕外；此时 RDP 表面不更新（预览会黑/停留），但 NSH 不可见；恢复 NSH 后 viewer 会自动移回 NSH 后面，预览恢复（实测）。
- 子会话显示器休眠时初始画面可能是黑的：在远程窗口里切“手动操作”点一下即可唤醒。

## 账户与凭据

- 默认使用**当前 Windows 用户**（ok-script 思路）：用户名 `MicrosoftAccount\邮箱` 或 `计算机名\用户名`；密码是本机缓存的账户密码（不是 PIN）。
- 密码只存在内存（App 的 signal 与 viewer 的控件属性），不落盘；每次打开 viewer 可复用本次输入的密码。
- 设置 `NEO_LIMBUS_CHILD_USER`（后续可接）可切到专用本地账户，如 `计算机名\aalc`；`aalc` 保留为可选测试账户。
- 本机 `LogonUserW` 预检在 NSH 侧：1326 提示先同步本机密码，1909 提示已锁定；失败不清空、不重试，避免连续错误锁账户。
- 同一用户的两个会话共享 `%APPDATA%`、Steam 配置与启动项；挂机时只在子会话里跑 Steam/游戏，启动项弹窗后续由子会话 agent 清理。

## 已验证（2026-12-24）

- `zig build` 成功；viewer 连接 `DESKTOP-E34833H\aalc` 子会话（1920×1080），`state=connected session=2/3`。
- `windows-capture` 探针从 viewer HWND 抓到完整子会话桌面（壁纸、任务栏、Tailscale/Notepad），说明 WGC 路径可行。
- NSH 端到端：
  - 打开远程窗口 → viewer 进程启动 → `neo-limbus.preview` 收到 HWND 并启动 WGC；
  - 应用内凭据表单提交（`LogonUserW` 预检通过）→ 舞台显示子会话桌面，状态“子会话已连接”；
  - **隐藏远程窗口** → viewer 移到 NSH 客户区内、置底；舞台预览继续刷新；用计划任务在 session 3 打开记事本，预览帧 `seq` 继续增加；
  - **打开远程窗口** → viewer 恢复到保存的位置（1268,646,2572,1430）并前台；
  - **退出远程窗口** → viewer 进程退出，session 3 的 explorer/dwm/Notepad 仍在；NSH 显示“远程窗口已退出（游戏继续）”，session=3，预览暂停；
  - 重开 NSH/重连 viewer → `sync` 能报告仍在运行的 session 3；新 viewer 连回同一子会话；
  - 关闭 NSH 主窗口 → 退出提示（保持挂机/停止并注销/取消）；选“保持挂机”后 NSH 最小化、viewer 移到屏外、游戏继续；恢复 NSH 后 viewer 自动回到 NSH 后面，预览恢复；
  - “停止并注销”在 NSH 未提权时按预期显示“需要管理员权限”，应用不退出；
  - 管理员辅助脚本执行 `logoff 3`：65 个进程清零、会话消失；UU远程/向日葵的子会话实例随之退出；
  - 关闭 viewer/NSH 后无残留进程。
- 预览缩到 480×269；Direct2D letterbox 显示；`position: absolute` 填满舞台，窗口较矮时按高度 letterbox。
- 退出提示在窄窗口下使用 `maxWidth: 92%` 和按钮换行，未再被裁切。

## 已知限制 / 待办

- WGC 无变化不出帧；子会话显示器休眠时初始预览可能是黑的（在 viewer 手动模式下点一下唤醒）。后续子会话 agent 可提供定时预览源。
- NSH 最小化时 viewer 在屏外，WGC 会停止/黑帧；恢复 NSH 后自动回位并恢复，但恢复瞬间可能短暂黑一下。
- 非提权进程 `WTSLogoffSession` 结束另一用户会话会返回 Win32 5；界面提示“需要管理员”。成功注销路径需要 NSH 以管理员运行（或等子会话 agent 从内部注销）。
- **只要子会话保持登录，网易 UU远程（`GameViewerServer.exe`）和向日葵（`AweSun.exe`）可能自动驻留/被客户端连到该子会话**。如果 UU远程 也用于主桌面，不要为此停用 `GameViewerService`；显式注销子会话即可清除。挂机时避免 UU远程同时操作子会话。
- 退出 NSH 选“保持挂机”目前只是最小化 NSH（viewer 屏外）；真正退出 NSH 且游戏继续需要 Phase 5 agent 接管预览/唤醒。
- 自动化 agent（`neo-limbus-agent.exe`）已内嵌 neo-fgo 移植的 framework 与 Limbus 游戏包，但 NSH 侧接管预览/唤醒的 IPC 尚未接线。

## 前置条件（与 ok-script 子会话一致）

- Windows 10/11 Pro / Enterprise / Education；已开启子会话（`WTSEnableChildSessions`）；`TermService` 运行中；账户有密码。
- 微软账户需在本机缓存当前密码（先用该账户在本机登录一次同步），否则 `LogonUserW` 1326。
- 同一用户同一时间只有一个子会话；断开后子会话保持运行并锁定，重连会自动解锁。
