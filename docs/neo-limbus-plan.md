# Neo Limbus 实施方案

> 状态：方案定稿，实施中（2026-12-24：Phase 0–3 骨架已落地，见第 12 节）
> 日期：2026-12-24
> 适用仓库：`<workspace>\neo-limbus`（由 `neo-aalc` 改名，Git 历史保留）
> 当前基线：`0af2324 feat: show embedded RDP child session over NSH stage with in-app credentials`（旧的 NSH 内嵌 overlay 方案由本方案替换）

## 1. 目标与范围

**Neo Limbus** 是《边狱巴士》（Limbus Company，Steam PC / Unity）的 Windows 自动化助手：

- **NSH 应用**：只做控制台 + 低频画面预览（默认每 2 秒一帧），负责凭据表单、状态显示、启动/关闭远程窗口、后续任务控制。
- **独立 Zig 远程窗口（viewer）**：普通 Win32 窗口里用 `AtlAxWin` 真子窗口托管 RDP ActiveX（`ConnectToChildSession`），子会话桌面固定 1920×1080，用于手动操作、显示和给子会话保活。
- **子会话内 Zig 自动化 agent（后续阶段）**：在子会话里截图游戏、用 `SendInput` 操作键鼠、通过本地 IPC 接收任务指令，并向 NSH 提供预览帧。
- **NSH 打开/关闭远程窗口**：打开远程窗口即启动 viewer 并连接子会话；关闭即断开并退出 viewer；NSH 自身不再承载 RDP ActiveX。

本方案明确放弃“把 RDP 控件嵌进 NSH 主窗口舞台”的路线（原因见第 2 节），改为照抄 ok-script 的分工：**viewer 给人看和保活，agent 在子会话里自动化**。

## 2. 背景与已确认事实

### 2.1 为什么 NSH 里不能直接嵌 RDP 子窗口

- NSH 0.10 在 Windows 11（build ≥ 22621）上创建主窗口时：
  `composed = options.transparent || held || system_backdrop(Backdrop::Window) != None`
  恒为 true，主窗口强制带 `WS_EX_NOREDIRECTIONBITMAP`。
- 已验证：这种顶层窗口不合成普通子 HWND（最小 Win32 + 绿色 GDI 子窗口探针同样不可见），`AtlAxWin` 被 NSH `SetParent` 成子窗口后完全不显示。
- 该扩展样式创建后无法去掉（`SetWindowLongPtr` 返回 `ERROR_INVALID_PARAMETER`），应用层参数（`transparent={false}`、release bundle）也关不掉。
- 旧方案用“不可见 anchor 子窗口 + NSH 拥有的顶层弹出窗 + subclass 逐帧跟随”绕过，能显示、能操作，但本质是两个顶层窗口：快速拖动可能落后一帧、圆角 region 每次重建、z-order/裁剪靠手工同步，明显不如 ok-script 的真子窗口。

### 2.2 RDP ActiveX 的几个坑（已验证）

- **系统凭据弹窗**会禁用整个宿主窗口：必须设
  `IMsRdpClientNonScriptable3.PromptForCredentials = false`（槽 19）和
  `IMsRdpClientNonScriptable5.AllowPromptingForCredentials = false`（槽 63）。
- **复用控件无法自动解锁**：同一个控件 `Disconnect()` 后再 `Connect()` 会停在锁屏并报“用户名或密码不正确”；**全新控件**连接已锁定子会话时能用给定凭据自动解锁回桌面。因此每次打开 viewer 都是新进程/新控件。
- **销毁控件窗口会崩宿主**：在本进程调用 `DestroyWindow(AtlAxWin)` 会触发宿主 `0xc000041d`（控件 RPC 线程 `RPC_S_CALL_CANCELLED`）。viewer 不要 `DestroyWindow` 控件：`Disconnect` 后直接退出进程，由系统回收。
- **已连接判定**：`WTSQuerySessionInformation` 看不到子会话，用 `WTSGetChildSessionId() != None` 作为子会话存在/已登录信号；`WTSLogoffSession` 结束另一账户会话需要管理员权限（非提权返回 Win32 5）。

### 2.3 账户：照 ok-script / MAA 用同一个 Windows 用户

- ok-script 与 MaaFramework Win32 子会话 Provider 都用**当前登录的同一个 Windows 账户**开子会话，不新建本地账户。
- 同用户的好处：Steam 配置、已登录状态、库路径、游戏目录、存档/设置直接复用，Steam 游戏可直接在子会话里启动。
- 微软账户要求：
  - 用户名 `MicrosoftAccount\<邮箱>`，不能用显示名或 `COMPUTER\user`；
  - 密码是该账户的 Windows/微软密码，不是 Windows Hello PIN；
  - 本机缓存的密码与当前密码不一致时 `LogonUserW` 会报 Win32 1326（先用密码登录一次主会话同步）；
  - 连续输错 10 次会锁定 10 分钟，预检失败不要重试循环。
- 之前为绕过微软密码问题创建的专用本地账户 `aalc` 保留为可选方案（环境变量或配置切换），不再作为默认。
- 注意：同用户两个会话共用 `%APPDATA%`、`%LOCALAPPDATA%`、注册表 HKCU、启动项；挂机时只在子会话跑 Steam/游戏，关掉控制台的 Steam/游戏；启动项弹窗由 agent 在子会话内清理。

### 2.4 边狱巴士自动化调研（GitHub 项目）

| 项目 | 画面获取 | 输入 | 说明 |
|---|---|---|---|
| AALC（KIYI671/AhabAssistantLimbusCompany） | PC 后台窗口截图（PrintWindow 路线，带重试/超时/复用最近帧）；MuMu 模拟器走 Nemu IPC DLL | 前台 `pyautogui`；后台 `WinAbstractInput`/PostMessage | OpenCV 模板匹配 + OCR；截图默认约 0.85s 间隔，统一缩到 1440 宽 |
| LALC（HSLix/LixAssistantLimbusCompany） | `PrintWindow(hwnd, dc, 3)`（`PW_CLIENTONLY \| PW_RENDERFULLCONTENT`），失败重试；遮挡/后台可用 | 前台 `SetCursorPos` + `mouse_event` + `pynput`；后台 `PostMessage/SendMessage`；操作时 `BlockInput` | OpenCV 模板/特征匹配 + RapidOCR |
| Limbus-Scripts / limbus-company-auto / Charge-Grinder / AutoBus | `mss`/`ImageGrab` 全屏截图裁剪（要求前台，部分要求管理员） | `pyautogui`/`win32api.mouse_event` | 简单脚本路线 |
| MAALimbusCompany | Android 模拟器 + MaaFramework/ADB | ADB 触摸 | 不支持 Steam PC |
| limbus-terminal-stream（Rust） | DXGI Desktop Duplication（遮挡/最小化受限） | SendInput | 终端渲染 |

共同结论：Steam PC 版边狱巴士（Unity）主流做法是 **PrintWindow flag 3 截客户区 + SendInput/PostMessage 键鼠 + 模板匹配（OCR 辅助）**。

### 2.5 ok-script 的分工（本方案蓝本）

- **子会话登录**：先尝试 CredSSP/无密码自动登录；失败才要一次 Windows 账户密码，存 Windows Credential Manager（DPAPI 文件兜底）。
- **启动 agent**：用一次性 SYSTEM 计划任务 + 子会话 linked elevated token 把 agent 拉进子会话（免 UAC、自带提权；早期用 Startup 快捷方式）。子会话登录期间临时禁用 Run 启动项，agent 关闭子会话里的启动弹窗。
- **子会话 agent**：WGC 截游戏窗口 + pynput 输入；host↔agent 走 localhost TCP + 随机 token。
- **Viewer**：Qt 顶层窗口（普通重定向窗口）里 `AtlAxWin` 真子窗口；只用于显示/手动/view-only/保活；最小化或隐藏时子会话和游戏继续跑，WGC 帧率更高。

### 2.6 MaaFramework Win32 子会话（参考）

- `MaaToolkit` 在当前账户下开子会话，UI/Tasker 留在主会话，把 `MaaControllerProvider.exe` 拉进子会话；
- Provider 用 **ScreenDC 截子会话整个桌面** + **Seize 在子会话里发输入**，控制整个子桌面；
- 宿主与 Provider 提权级别必须一致（UIPI）；销毁时只断开保留应用，注销需显式 `WTSLogoffSession`。

### 2.7 边狱巴士对输入/自动化的“检测”

- 公开资料显示 Limbus Company 没有 BattlEye/EAC/Vanguard 等内核反作弊；现有 Limbus 脚本均使用 `SendInput`/`PostMessage`/`pyautogui` 并正常工作。
- Windows 会在低级钩子标记注入事件（`LLMHF_INJECTED`/`LLKHF_INJECTED`），理论上可区分；子会话里 `SendInput` 对游戏而言就是该会话的标准输入，和 RDP 转发输入无本质差别。
- Project Moon 的实际风险在服务端/行为层面：2026-11 公告加强监控“未授权批量注册程序（自动注册、自动过教程、批量 Extraction）”，确认后可能永久限制账号；自动化也可能违反 ToS。
- 约束：单账号正常范围使用；不做批量注册/教程自动化；不改游戏文件、不注入内存；操作加随机间隔与停顿以降低机械特征（不保证免封）。

## 3. 命名规范

统一采用 **Neo Limbus**：

| 项 | 名称 |
|---|---|
| 产品名 / 主窗口标题 | `Neo Limbus` |
| 远程窗口标题 | `Neo Limbus · 子会话` |
| 仓库名 | `neo-limbus`（当前目录 `<workspace>\neo-aalc` 可后期改名，Git 历史保留） |
| `ui/nsh.json` | `name: "neo-limbus"`，`id: "com.example.neolimbus"` |
| Rust crate | `neo-limbus-native` |
| NSH 组件名 | `neo-limbus.preview` |
| Zig viewer | `neo-limbus-viewer.exe` |
| Zig agent | `neo-limbus-agent.exe` |
| 计划任务 / 互斥体 / 管道 | `Neo Limbus Agent`、`Global\Neo.Limbus.*`、`\\.\pipe\neo-limbus-*` |
| 配置/状态目录 | `%LOCALAPPDATA%\NeoLimbus\` |
| 中文副标题 | `Neo Limbus · 边狱巴士小助手` |

代码标识符分别用 `neo_limbus` / `Neo Limbus` / `neo-limbus`。

## 4. 总体架构

```
NSH 应用（TSX + neo-limbus-native Rust 组件 neo-limbus.preview）
├─ 顶部：打开远程窗口 / 关闭远程窗口 / 手动操作 / 注销子会话 / 状态
├─ 舞台：Direct2D 绘制最近一帧预览（默认 2 秒一帧，16:9 居中）
├─ 凭据表单（内存）：自动登录失败时兜底；不落盘
└─ 启动/控制 neo-limbus-viewer.exe（stdin 命令 / stdout 事件+帧）
        │
        ▼
neo-limbus-viewer.exe（Zig 0.17.1，独立进程，普通 Win32 窗口）
├─ WS_OVERLAPPEDWINDOW（无 WS_EX_NOREDIRECTIONBITMAP）+ AtlAxWin 真子窗口
├─ RDP ActiveX：1920×1080、ConnectToChildSession=true、禁用凭据弹窗
├─ 手动键鼠 / view-only / 原生拖动缩放最小化
├─ 每 2 秒 PrintWindow 抓自身画面 → 480×270 BGRA → base64 → stdout
└─ 退出即进程结束（Disconnect 后不 DestroyWindow 控件；不崩宿主）

（后续阶段）
neo-limbus-agent.exe（Zig，运行在子会话 1920×1080 内）
├─ 截图：PrintWindow(游戏窗口, 3) / ScreenDC 子桌面 / WGC 备选
├─ 输入：SendInput 绝对坐标 + 键鼠；窗口前台；同级提权
├─ 启动游戏：steam://rungameid/1973530 或 exe
└─ localhost IPC + token；向 NSH 提供预览帧
```

## 5. 组件设计

### 5.1 Zig viewer（`tools/viewer/`）

**窗口与控件**

- 普通顶层窗口 `WS_OVERLAPPEDWINDOW`（可加 `WS_CLIPCHILDREN`），无 `WS_EX_NOREDIRECTIONBITMAP`；默认约 1280×720，可拖动/缩放/最大化，初始居中或按系统默认。
- `AtlAxWin` 子窗口：`WS_CHILD | WS_CLIPCHILDREN`，父窗口 = viewer 顶层窗口，随 `WM_SIZE` 填满 client；CLSID 先试 `{8B918B82-7985-4C24-89DF-C33AD2BBFBCD}`（MsRdpClient9NotSafeForScripting），失败回退 `{A0C63C30-F08D-4AB4-907C-34905D770C7D}`。
- `LoadLibraryW("atl.dll")` → `AtlAxWinInit` → `CreateWindowExW` → `AtlAxGetControl`。

**COM（C shim，`src/rdp_shim.c/h`，`zig build` 内置 clang 编译）**

- 属性：`Server=localhost`、`DesktopWidth=1920`、`DesktopHeight=1080`、`ColorDepth=32`；
  `AdvancedSettings9`：`EnableCredSspSupport=true`、`AuthenticationLevel=0`、`SmartSizing=true`、`RedirectDrives/Printers/Clipboard=false`、`EnableAutoReconnect=false`、`MaxReconnectAttempts=0`；
  `SecuredSettings3.KeyboardHookMode=1`（失败回退 SecuredSettings2）。
- `IMsRdpExtendedSettings`：`ConnectToChildSession=true`（回读校验）、`IgnoreServerGeneratedMouseMoves=true`。
- 禁用弹窗：`IMsRdpClientNonScriptable3.PromptForCredentials=false`、`IMsRdpClientNonScriptable5.AllowPromptingForCredentials=false`。
- localhost 证书信任（CertHash，逻辑从现有 `win.rs` 平移）。
- 接口：创建/设置/连接（`Domain`、`UserName`、`AdvancedSettings9.ClearTextPassword`、`Connect()`）、`Disconnect()`、`Connected`、`ExtendedDisconnectReason`。

**状态与命令**

- 定时器（约 250ms）轮询 `Connected` 与 `ExtendedDisconnectReason`；状态变化时在 stdout 输出 `state` 事件。
- stdin 命令：`connect`（user/password）、`viewOnly`、`focus`、`preview`（intervalMs/width/height）、`show`/`hide`、`quit`。
- `viewOnly`：`EnableWindow(ax, on ? TRUE : FALSE)`；默认 view-only 开。
- `focus`/`show`：`ShowWindow` + `SetForegroundWindow(viewer_hwnd)`，手动模式下把焦点给 `ax`。
- 用户点窗口 X：`Disconnect()` 后退出进程；读完 stdin EOF（NSH 退出/崩溃）：同样 `Disconnect()` 退出。
- **不调用 `DestroyWindow(ax)`**，避免 `0xc000041d`。

**预览抓帧**

- 默认每 2000ms 抓一次（可由 `preview` 命令调整）：
  - `PrintWindow(viewer_hwnd, mem_dc, PW_CLIENTONLY | PW_RENDERFULLCONTENT = 3)` 到 top-down 32bpp DIB；
  - 缩到 480×270（保持比例，必要时黑边/填充）；
  - base64 后发 stdout `frame` 事件。
- 窗口最小化时跳过抓帧（保留 NSH 最后一帧）；窗口被遮挡时依赖 PrintWindow 的 DWM 重定向抓取。
- **风险与兜底**：若 PrintWindow 抓到黑图（RDP DX 子窗口不写入重定向表面），切 WGC（C++/Rust 小 shim 抓 viewer 窗口）或改用子会话 agent 的 ScreenDC/游戏抓帧作为预览源。

### 5.2 协议（NSH ↔ viewer，JSON 行）

stdout 只走事件；日志走 stderr（同时写 `%TEMP%\neo-limbus-viewer.log`）。

NSH → viewer（stdin）：
```json
{"cmd":"connect","user":"MicrosoftAccount\\you@outlook.com","password":"..."}
{"cmd":"viewOnly","on":true}
{"cmd":"focus"}
{"cmd":"show"}
{"cmd":"hide"}
{"cmd":"preview","intervalMs":2000,"width":480,"height":270}
{"cmd":"quit"}
```

viewer → NSH（stdout）：
```json
{"event":"ready"}
{"event":"state","state":"connecting|connected|disconnected|error","reason":0,"detail":null}
{"event":"frame","seq":12,"w":480,"h":270,"ts":1760000000,"data":"<base64 BGRA>"}
{"event":"closed"}
```

规则：

- `connect` 不带凭据时 viewer 尝试自动/无密码登录；若返回错误，NSH 弹出凭据表单（微软账户名格式提示）。
- `quit`：NSH 先发 `quit`，等待退出（如 1–2 秒），超时 `TerminateProcess`。
- viewer 退出后 NSH 将状态置为“远程窗口已关闭”，预览保留最后一帧（或按 UI 选择清空）。

### 5.3 NSH 原生组件 `neo-limbus.preview`（Rust）

删除 NSH 进程里全部 RDP ActiveX 代码（旧 `SessionView`/anchor/overlay/subclass/Control）。

- **进程管理**：`connect` 命令启动 viewer 子进程（`stdin/stdout` 管道），保留 `Child` 句柄与写端；Drop/关闭 NSH 时发 `quit`，超时 kill。
  viewer 路径：环境变量 `NEO_LIMBUS_VIEWER` 优先；否则 `env!("CARGO_MANIFEST_DIR")/../../neo-limbus-viewer/zig-out/bin/neo-limbus-viewer.exe`（开发）；打包后放宿主 exe 同目录/资源目录。
- **读线程**：后台线程用 `BufReader::read_line` 持续读 stdout，解析 JSON：
  - `frame`：base64 解码到 `Vec<u8>`（480×270 BGRA），更新共享帧槽（`Arc<Mutex<FrameSlot>>`，记录 seq/ts/generation）；
  - `state`/`ready`/`closed`：入 `mpsc` 队列。
- **UI 线程**：复用隐藏 `Neo LimbusPump` 窗口 250ms 定时器（或等价机制）：
  - 消费 mpsc：更新状态、`ctx.emit("state", ...)`；
  - 发现新帧 generation：`ctx.redraw()`；
  - 检查子进程退出/EOF，更新状态。
- **绘制**（`NativeComponent::draw`，Direct2D）：
  - 取最新 BGRA 帧，按 16:9 等比居中画到组件 bounds 内（letterbox），裁剪到 bounds；
  - `dc.CreateBitmap` 用 `DXGI_FORMAT_B8G8R8A8_UNORM` + `D2D1_ALPHA_MODE_IGNORE`（GDI DIB alpha 为 0，不可用预乘 alpha）；
  - 无帧时画深色底（`#020617`），由 TSX 叠提示文字。
- **命令**（来自 TSX `command()`）：
  - `connect { user?, password? }`：如果 viewer 未运行则先 spawn；发送 `preview` 参数与 `connect`；失败/无凭据时返回 error 事件让 TSX 弹表单；
  - `close`：`quit` viewer；
  - `viewOnly { on }`：切换后记忆，并在 viewer 启动/重连时下发当前值；
  - `focus`/`show`、`logoff`、`sync`。
  - `logoff`：保留 `WTSLogoffSession`（需提权；失败提示；成功则 `quit` viewer）。
- **凭据预检（可选但保留）**：`LogonUserW(LOGON32_LOGON_INTERACTIVE)` 检查本地缓存；1326 提示先同步本机密码（仅对微软账户路径）。不记录密码，不落盘（若以后做“记住密码”，按 ok-script 存 Credential Manager/DPAPI，可另议）。
- `win.rs` 保留 `LogonUserW`、`WTS*`、`child_session_id`；RDP COM 部分迁到 viewer 的 C shim 后可删除或保留备用。

### 5.4 TSX 界面（`ui/App.tsx`）

- 顶部栏：标题 `Neo Limbus`、状态、按钮：
  - `打开远程窗口`：若内存里已有密码可直接发 `connect`；否则打开凭据表单（用户名默认取 `win::sign_in_name()`，即 `MicrosoftAccount\邮箱`），提交后 `connect`；失败保持表单打开并清空密码。
  - `关闭远程窗口`：发 `close`。
  - `手动操作: 开/关（仅观看）`：切换 `viewOnly` 给 viewer。
  - `注销子会话`：发 `logoff`（非提权提示需要管理员）。
- 舞台：`<PreviewView>` 全尺寸绘制预览；无帧或 viewer 关闭时显示提示文字（“打开远程窗口后每 2 秒刷新预览”）。
- 底部状态：viewer 状态、子会话 id、预览帧序号/时间、detail/notes。

### 5.5 Zig 自动化 agent（后续阶段，先写进设计）

**运行位置与启动**

- agent 在子会话内运行（当前用户 `aalc` 或同用户 `skyland`，由子会话登录用户决定），检查自己在子会话（非控制台会话、`WTSIsRemoteSession` 等）。
- 启动方式照 ok-script：宿主用一次性 SYSTEM 计划任务 + 子会话 linked elevated token 启动 `neo-limbus-agent.exe`（与游戏/宿主提权级别一致；避免 UIPI）；兜底：用户 Startup 文件夹快捷方式。
- 子会话登录期间临时禁用当前用户/机器 Run 启动项（Windows 子会话中 Run 条目会被跳过/延迟，Startup 快捷方式更可靠）；agent 只关闭子会话里的启动弹窗（QQ/OneDrive/系统 App 错误框等）。

**游戏窗口与画面**

- 找窗口：`EnumWindows` 按进程 `LimbusCompany.exe` / 类 `UnityWndClass` / 标题匹配，或由配置指定。
- 截图方案（按实测选择）：
  - **方案 A（ok-script/LALC 路线）**：`PrintWindow(game_hwnd, dc, 3)` 到 32bpp DIB，可后台/被遮挡；采频率 1–5 fps，按任务需要；
  - **方案 B（MaaFramework 子会话 Provider 路线）**：`ScreenDC` 截子会话 1920×1080 整个桌面（GetDC(NULL)/BitBlt 或 CreateDIBSection），子会话隔离、无遮挡、最快最简单，但要求游戏可见（不最小化）且 RDP 保持连接；
  - **备选**：WGC（Windows.Graphics.Capture）抓游戏窗口，作为 PrintWindow 失败时兜底。
- 画面处理：统一坐标（1920×1080 或缩放到 1280×720/1440 宽做模板）；ROI 模板匹配（NCC/SQDIFF）为主，OCR 用 Windows.Media.Ocr 或 RapidOCR 侧车。

**输入**

- 首选 `SendInput`（子会话内前台）：
  - 鼠标：`MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK`（映射到子会话 1920×1080），左键 down/up，滚轮；
  - 点击：移动到目标 → 等 50–100ms → down → 等 30–80ms → up；
  - 滑动/拖拽：down → 分步绝对移动（每步 10–20ms）→ up；
  - 键盘：`SendInput` 虚拟键/扫描码（非 Unicode 文本场景）。
- 保证游戏窗口在子会话里的前台状态（`ShowWindow(SW_RESTORE)`、`SetForegroundWindow`，必要时 `AttachThreadInput`）；agent 与游戏同/更高完整性。
- 备选：`PostMessage/SendMessage` 后台点击（`WM_LBUTTONDOWN/UP`、`WM_MOUSEMOVE`、`WM_KEYDOWN/UP`），适合不影响前台的简单 UI 点击；Unity 拖拽优先 SendInput。
- 游戏启动：agent 在子会话执行 `steam://rungameid/1973530` 或配置的 exe 路径/参数（同用户共享 Steam 库）。

**IPC 与 NSH 预览**

- 子会话与主会话共享 localhost：agent 监听 `127.0.0.1:<port>`，随机 token 写 `%LOCALAPPDATA%\NeoLimbus\agent.json`（仅当前用户可读）；JSON 命令 + 二进制帧（长度前缀 + 元数据 + BGRA）。
- 命令：`hello`、`find_window`、`capture`、`click`、`move`、`mouse_down/up`、`swipe`、`wheel`、`key`、`key_down/up`、`launch_game`、`shutdown` 等（后续按任务细化）。
- 预览：agent 每 2 秒（或按请求）把抓到的游戏/子桌面画面缩到 480×270 发给 NSH；NSH 预览组件后续可切换帧源为 agent（viewer 最小化/被挡住时仍能刷新）。
- 自动化运行时 viewer 保持连接（可最小化或被遮挡）以维持子会话不锁屏；viewer 切 view-only 防止用户点击干扰。

## 6. 账户与凭据流程

- 默认使用**当前 Windows 用户**（`win::sign_in_name()`，微软账户为 `MicrosoftAccount\邮箱`）。
- 打开远程窗口时：
  1. 若内存/配置没有密码，先尝试不带凭据的自动登录（viewer 输出 error 则弹表单）；
  2. 表单提交后 `LogonUserW` 本地预检：通过才启动/发送 `connect`；1326 显示同步提示；失败清空密码、保持表单打开，不循环重试；
  3. 可选：`NEO_LIMBUS_CHILD_USER` 环境变量切换为 `计算机名\aalc` 等专用本地账户（保留 aalc 兼容）。
- 不写入磁盘（方案默认）；如以后需要“记住密码”，按 ok-script 用 Windows Credential Manager（`Neo Limbus/child-session/localhost`）+ DPAPI 文件兜底。
- 首次使用建议：主会话用账户密码登录一次同步缓存；子会话里完成一次 Steam 登录/游戏启动/分辨率设置（同用户共享 Steam 配置）。

## 7. 生命周期与边界情况

- **打开远程窗口**：spawn viewer → 窗口出现并获得前台 → 发送 `preview`、`viewOnly`、`connect`；NSH 预览开始 2 秒刷新。
- **关闭远程窗口（NSH 按钮）**：发 `quit` → viewer `Disconnect` 并退出 → NSH 状态“已关闭”，保留最后一帧或清空。
- **用户点 viewer X**：同 `quit`；stdout EOF 让 NSH 感知。
- **NSH 关闭/崩溃**：viewer 读到 stdin EOF → `Disconnect` 退出；NSH Drop 也发 `quit` 并兜底 kill，不留孤儿窗口/进程。
- **重开**：新进程/新控件自动解锁已锁定的子会话（已验证）。
- **viewer 最小化/被遮挡**：RDP 保持连接；最小化时暂停发帧，NSH 显示最后一帧；后续由 agent 供帧。
- **预览抓帧失败**：PrintWindow 黑图 → 切 WGC 或等 agent 预览源；UI 显示“预览暂不可用”。
- **注销子会话**：`WTSLogoffSession` 需要管理员令牌；非提权返回 Win32 5，保留连接并提示；提权成功则断开 viewer/子会话。
- **Steam/游戏**：同用户共享配置；挂机时关掉控制台 Steam/游戏；子会话启动时清理启动弹窗；游戏保持可见（不最小化）。

## 8. 文件与重命名计划

新增/修改：

- `ui/nsh.json`：`name`、`id` 改为 `neo-limbus` / `com.example.neolimbus`；依赖路径 `native/neo-limbus-native`。
- `ui/native/neo-limbus-native/`（由 `ext/neo-aalc-native/` 改名）：
  - `src/preview.rs`：新的 `neo-limbus.preview` 组件（替换旧 `rdp.rs`）；
  - `src/win.rs`：保留 `LogonUserW` 预检、`WTS*`、`child_session_id`、证书信任函数（若 viewer C shim 重复实现可精简）；
  - `src/lib.rs`：注册 `neo-limbus.preview`；
  - `Cargo.toml`：crate 名 `neo-limbus-native`。
- `tools/viewer/`（根 `build.zig` 编译的 C 项目，产物 `zig-out/bin/neo-limbus-viewer.exe`）：
  - `src/viewer.c`（Win32 窗口/消息循环、stdin/stdout JSON 协议、park/show）
  - `src/rdp_shim.c`、`src/rdp_shim.h`（ATL/COM、属性、Connect/Disconnect、状态、证书信任）
- `ui/App.tsx`：`neo-limbus.preview` 界面（打开/关闭远程窗口、预览舞台、凭据表单）。
- `ui/App.test.tsx`、`README.md`、`docs/neo-limbus-plan.md`。
- 后续阶段：仓库根 `framework/` + `games/limbus/`（agent 入口 `games/limbus/host/agent_main.zig` + 计划任务注册逻辑）。

重命名注意：

- 目录 `<workspace>\neo-aalc` → `<workspace>\neo-limbus`（可选，Git 历史保留）。
- `.nsh/` 生成目录由 `nsh` 管理；改名后跑 `nsh check`/`nsh test` 验证。
- 组件名、窗口标题、计划任务/互斥体/管道/配置目录统一按第 3 节。

## 9. 实施阶段

### Phase 0：改名与骨架
- `ui/nsh.json`、crate/组件名、目录改名（如决定）；`nsh check`/`nsh test` 通过。
- 删除旧 NSH 内嵌 RDP 代码前先保留在 git 历史（基线 `0af2324`）。

### Phase 1：Zig viewer 显示与输入（spike）
- `tools/viewer/` 由根 `zig build` 的 viewer 目标编译（Zig 0.17.1）。
- 普通窗口 + `AtlAxWin` 真子窗口 + C shim（属性/ConnectToChildSession/凭据/状态）。
- 连接同用户子会话（必要时先用 `aalc` 验证），确认：
  - 1920×1080 画面显示、拖动/缩放顺滑（原生）；
  - 手动键鼠点击、拖拽、键盘生效；view-only 拦截；
  - 关闭退出不崩溃（不 `DestroyWindow`）。

### Phase 2：预览抓帧 spike + 协议
- 验证 `PrintWindow(viewer_hwnd, ..., 3)` 能否在 viewer 被 NSH 遮挡时抓到 RDP 画面并缩到 480×270；
- 失败则立刻切 WGC 方案（评估 Windows SDK/C++ shim 或 Rust helper）或改用 agent 预览源；
- 固化 stdin/stdout JSON 协议、状态轮询、退出/EOF 处理。

### Phase 3：NSH `neo-limbus.preview` + TSX
- Rust 组件：spawn viewer、读线程、帧槽、Direct2D 绘制、命令/事件、凭据预检、自动/手工凭据流程、关闭清理；
- TSX：打开/关闭远程窗口、2 秒预览、手动开关、注销、状态栏；
- 删除旧 overlay 代码与无用函数。

### Phase 4：端到端验证
- 打开远程窗口 → viewer 出现；NSH 2 秒内出首帧并持续刷新；
- viewer 被 NSH 遮挡时预览继续刷新；最小化时显示最后一帧；
- 手动操作鼠标/键盘进子会话；view-only 拦截；
- 关闭远程窗口（按钮与 X）；NSH 关闭时 viewer 退出、无残留进程；
- 再打开自动解锁回桌面；
- 凭据错误（预检 1326）：表单保持打开、密码清空、不重复请求；
- 同用户下 Steam/Limbus 可直接启动（首次 Steam 登录/库权限按需配置）；
- `nsh check`、`nsh test`、`zig build` 通过；`git` 提交。

### Phase 5（后续）：Zig 自动化 agent
- 子会话内 agent + 一次性计划任务启动 + localhost IPC/token；
- ScreenDC/PrintWindow/WGC 抓帧、模板匹配/OCR、SendInput 点击/拖拽/滑动/键盘；
- 游戏启动 `steam://rungameid/1973530`、启动项清理、预览帧供 NSH；
- 镜牢/日常任务状态机按后续需求拆分。

## 10. 验证清单（实现完成后逐项打勾）

- [ ] `nsh check` 无错误/警告；`nsh test` 通过。
- [ ] `zig build` 生成 `neo-limbus-viewer.exe`（以及后续 agent）。
- [ ] 普通窗口内 RDP 画面显示正常，拖动/缩放/最大化/最小化无错位、无卡顿。
- [ ] 手动键鼠点击/拖拽/滑动/键盘进入子会话；view-only 完全拦截宿主输入。
- [ ] NSH 预览约每 2 秒刷新一帧；16:9 居中；viewer 被遮挡仍刷新；最小化显示最后一帧。
- [ ] NSH 打开/关闭 viewer；viewer X 关闭；NSH 关闭/崩溃时 viewer 自动退出；无残留进程/窗口。
- [ ] 打开（新控件）自动解锁已锁定子会话；凭据错误不重试、不锁账号。
- [ ] 注销子会话非提权提示、提权可注销（可选验证）。
- [ ] 同用户 Steam/Limbus 启动路径验证（Steam 已登录、库可读、窗口 1920×1080）。
- [ ] 关闭窗口无 `0xc000041d`；viewer 进程退出干脆。
- [ ] README 更新（架构、构建、账户/凭据、已知限制）。

## 11. 风险、决策与待确认事项

**已定决策**

- 不补丁 NSH、不嵌 RDP 到 NSH；NSH 只做控制台 + 2 秒预览。
- viewer 用 Zig + C shim，普通窗口 + 真子窗口，独立进程。
- 账户默认同用户；`aalc` 作为可选项保留。
- 每次打开 viewer 新进程/新控件；不 `DestroyWindow` RDP 控件。
- 凭据默认不落盘；自动登录失败才问密码。

**风险 / 待验证**

1. `PrintWindow(viewer_hwnd, 3)` 抓 RDP 控件内容可能为黑图 → Phase 2 先验证，失败切 WGC 或 agent 帧源。
2. 同用户微软账户自动登录依赖本机缓存密码与 Hello/PIN 状态；1326 时需提示同步，避免连续错误触发锁定。
3. Steam/游戏双会话共享配置与单实例限制 → 挂机时仅子会话运行 Steam/游戏。
4. 计划任务启动 agent 的提权级别需与宿主/游戏一致（UIPI）；首次启用子会话可能 UAC/凭据提示。
5. 边狱巴士服务端行为监控与 ToS 风险：不做批量注册/教程自动化/注入；操作随机化；风险告知用户。
6. 重命名影响 `.nsh` 生成物与 `nsh.lock`，改后需重新 `nsh check`/`nsh test`。
7. 仓库目录改名/远程 URL 由用户确认后再做。

## 12. 实施记录（2026-12-24）

Phase 0–3 的骨架已落地，和本方案原始设计的差异：

### 12.1 Zig 0.17 不再支持 `@cImport`

Zig 0.17.1 删除了 `@cImport`，`std` 的 I/O API 也仍在变动。viewer 因此改为**由 Zig 的构建系统编译 C 源码**（`zig build` + `tools/viewer/src/viewer.c` + `tools/viewer/src/rdp_shim.c`，Zig 自带 clang + mingw 头），产物仍是 Zig 项目 `tools/viewer/`。构建脚本见 `build.zig`：`b.createModule` + `addCSourceFile` + `linkSystemLibrary(user32, gdi32, ole32, oleaut32, advapi32, crypt32, bcrypt, wtsapi32)`，subsystem 设为 windows（无控制台）。

### 12.2 预览帧改为 NSH 侧 WGC

实测 `PrintWindow(..., 3)`、`WM_PRINTCLIENT`、`BitBlt` 对 RDP ActiveX 的 DirectX 表面都只返回黑图；Windows Graphics Capture 能抓到 viewer 窗口（包括被遮挡/副屏），并且能抓到 RDP 的 1920×1080 子会话桌面。因此：

- viewer 不再自己截图，也不再发 `frame` 事件；新增 `{"event":"window","hwnd":N}`，在 `ready` 后立即发出。
- `neo-limbus.preview` 用 Rust crate `windows-capture = "2.0.1"`（同样基于 `windows` 0.62）在 NSH 侧按 2 秒节流抓 viewer 的 HWND，缩到 480 宽 BGRA，Direct2D 绘制。
- 除 `window` 事件外，协议与第 5.2 节一致；`preview` 命令保留为兼容/空操作。
- WGC 是“内容变化才出帧”，空闲时 NSH 保留最后一帧；子会话显示器休眠时初始可能是黑屏，在 viewer 里点击唤醒即可。

### 12.3 已落地的文件

- `ui/nsh.json`：`name: "neo-limbus"`、`id: "com.example.neolimbus"`、依赖 `native/neo-limbus-native`。
- `ui/native/neo-limbus-native/`：crate 改名；`src/preview.rs` 新增 `neo-limbus.preview`（进程管理、stdin/stdout 协议、WGC 抓帧、Direct2D 预览、凭据预检、注销）；`src/win.rs` 保留 `LogonUserW`/WTS/`sign_in_name`；旧 `rdp.rs` 删除（Git 历史保留）。
- `tools/viewer/`：根 `build.zig` 的 viewer 目标；`src/viewer.c`、`src/rdp_shim.c/h`。
- `ui/App.tsx`：Neo Limbus 控制台（打开/隐藏/退出远程窗口、仅观看/手动、注销、应用内凭据表单、2 秒 WGC 预览说明、退出 NSH 三选一提示）。
- `ui/App.test.tsx`：headless 标题测试；`nsh check`、`nsh test`（1 passed）通过。
- 验证：viewer 连接 `DESKTOP-E34833H\aalc` 子会话，`state=connected session=2/3`；`windows-capture` 探针成功抓到子会话桌面。

### 12.4 端到端验证结果

- NSH 打开远程窗口、应用内凭据（`DESKTOP-E34833H\aalc`）、舞台预览：通过。
- WGC 抓取到的预览缩到 480x269，Direct2D letterbox 显示；`position: absolute` 填满舞台。
- 隐藏远程窗口：viewer 移到 NSH 客户区内、置底；RDP 保持连接；WGC 仍被抓取，子会话里打开记事本后预览帧继续增加。
- 打开远程窗口：viewer 恢复到保存位置（1268,646,2572,1430）并前台。
- 退出远程窗口：viewer 退出；session 3 的 explorer/dwm/Notepad 仍在；NSH 显示“远程窗口已退出（游戏继续）”，预览暂停。
- 重开/`sync`：仍在运行的 session 3 被报告，新 viewer 能连回同一子会话。
- 关闭 NSH 主窗口：三选一提示；保持挂机 → NSH 最小化、viewer 移到屏外、游戏继续；恢复 NSH 后 viewer 自动回到 NSH 后面，预览恢复。
- 停止并注销（NSH 未提权）：按预期显示“需要管理员权限”，应用保留。
- 管理员辅助脚本 `logoff 3`：65 个进程清零，UU远程/向日葵的子会话实例随之退出。
- 关闭 viewer/NSH 后无残留进程。

### 12.5 M1 生命周期结论与待办

- 关闭 viewer ≠ 注销：子会话、游戏和后续 agent 继续；只有显式“注销子会话”才结束。
- viewer 的 X/最小化按钮都 park，不退出；只有 NSH 的 `quit` 真正结束 viewer。
- NSH 退出提示：保持挂机（最小化）/ 停止并注销 / 取消；窄窗口下提示框 `maxWidth: 92%`，按钮换行。
- 未直接跑通：NSH 以管理员运行时“停止并注销”成功退出的完整 UI 路径；当前已验证未提权报错路径，以及外部管理员 `logoff` 成功。Phase 5 agent 从子会话内注销后再补。
- 只要子会话保持登录，UU远程/向日葵可能驻留并连接到它；不为此停用 `GameViewerService`（主桌面的 UU远程仍需要），显式注销即可。
- 待办：子会话显示器休眠时预览初始为黑（agent 后续可提供不受影响的预览源）；agent 启动/IPC/截图/输入尚未实现。

### 12.6 目录结构调整（2026-12-25）

按 `neo-fgo` 的布局把仓库改为“根 Zig 工作区 + 游戏包 + NSH 前端”：

- NSH 前端从仓库根搬到 `ui/`；Rust 组件在 `ui/native/neo-limbus-native/`，`nsh.json` 依赖路径改为 `native/neo-limbus-native`。
- 内嵌的 neo-fgo 工作区从 `ext/neo-limbus-agent/` 提升到根：`framework/`、`games/limbus/`、`assets/`、`third_party/`、`build.zig`。
- agent 入口与 host：`games/limbus/host/{agent_main,automation_host,backend,server_main,mcp_main}.zig`；通用 Win32 会话设备（`device_win.zig`）、C 源码（`framework/platform/win32/`）与 WGC shim（`framework/platform/wgc_shim/`）已下沉到 `framework/`，Limbus 侧保留进程名、窗口提示与 `SendInput` 鼠标 + `PostMessage` 按键策略。
- viewer 从 `ext/neo-limbus-viewer/` 搬到 `tools/viewer/`，由根 `build.zig` 的 `viewer` 目标编译到 `zig-out/bin/neo-limbus-viewer.exe`；`preview.rs` 的路径解析同步更新。
- 工具拆分：`build_lua/vision_test/lua_smoke` → `games/limbus/tools/`；`deploy_public.ps1`、`aalc_bridge/`、`lua_check.zig` → `dev/`；删除未接入构建的 `lua_task_smoke.zig`、`sync_ui_tasks.zig` 与旧 `probe.c`。
- 清理 FGO 残留：`framework/host.zig`、`framework/engine/engine.zig` 默认游戏目录改 `games/limbus`；updater 默认地址/重启名改 neo-limbus。
- 未变：`games/limbus/*/dist/` 仍入库；`assets/ocr` 与 `games/limbus/assets/ocr` 两份暂时保留。
