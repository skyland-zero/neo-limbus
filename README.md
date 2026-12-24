# neo-aalc

NSH（nsh 0.10）TSX + Rust 原生组件试验项目：在 NSH 主窗口的舞台区域里**内嵌 Windows 子会话 RDP 画面**（RDP ActiveX，`ConnectToChildSession`），支持仅观看与直接键鼠操作，子会话桌面固定 **1920×1080**。

## 结构

- `App.tsx`：界面。
  - 顶部：状态、`手动操作` 开关、`连接`、`凭据连接…`、`断开`、`注销子会话`。
  - 中间舞台：`<SessionView>`（`nativeComponent("neo-aalc.session", ...)`），props `viewOnly` / `suspended`，事件 `state`。
  - 底部：状态行、子会话 id、`detail`、`notes`。
  - 应用内凭据表单（只用于本次连接，不落盘）；默认用户名为 `计算机名\aalc`。
- `ext/neo-aalc-native/`：Rust crate。
  - `src/rdp.rs`：`SessionView` 原生组件。创建/托管 `AtlAxWin` 里的 RDP ActiveX 控件，负责连接、查看/手动、断开、注销、状态轮询，以及舞台定位。
  - `src/win.rs`：裸 COM（`IDispatch` / `IMsRdpExtendedSettings`）、`VARIANT`、`LogonUserW` 预检、`WTS*`、localhost 证书信任的最小 FFI 封装。
- `nsh.json`：`"dependencies": { "neo-aalc-native": { "path": "ext/neo-aalc-native" } }`。

## 运行

```powershell
nsh check
nsh test          # headless（无原生组件）
nsh run           # Windows 开发宿主，弹出 neo-aalc 窗口
```

## 实现要点（`src/rdp.rs`）

### RDP ActiveX 控件

- 控件：`atl.dll` 的 `AtlAxWinInit` / `AtlAxGetControl` 动态加载；`AtlAxWin` 窗口名是 CLSID，先试 `{8B918B82-7985-4C24-89DF-C33AD2BBFBCD}`（MsRdpClient9NotSafeForScripting），失败回退 `{A0C63C30-F08D-4AB4-907C-34905D770C7D}`。
- 属性（`IDispatch` 按名）：`Server=localhost`、`DesktopWidth=1920`、`DesktopHeight=1080`、`ColorDepth=32`、`AdvancedSettings9.EnableCredSspSupport=true`、`AuthenticationLevel=0`、`SmartSizing=true`、驱动/打印机/剪贴板重定向全关、`EnableAutoReconnect=false`、`SecuredSettings3.KeyboardHookMode=1`。
- 扩展属性（`IMsRdpExtendedSettings`，IID `302D8188-0052-4807-806A-362B628F9AC5`，槽 3 `put_Property`）：
  - `ConnectToChildSession = true`（创建/连接本机子会话，设完回读校验）
  - `IgnoreServerGeneratedMouseMoves = true`（子会话光标移动不映回宿主鼠标）
- 禁用系统凭据弹窗（否则系统弹窗会禁用整个 NSH 窗口）：
  - `IMsRdpClientNonScriptable3.PromptForCredentials = false`（槽 19）
  - `IMsRdpClientNonScriptable5.AllowPromptingForCredentials = false`（槽 63）
- 状态轮询：隐藏的 `NeoAalcSessionPump` 顶层窗口 `WM_TIMER`（250ms，在 NSH UI 线程 / STA 上）读取 `Connected` 与 `ExtendedDisconnectReason`；`WTSQuerySessionInformation` 看不到子会话，改用 `WTSGetChildSessionId() != None` 作为子会话已创建/已登录的信号，通过 `ctx.emit("state", ...)` 推给 TSX。

### 画面嵌入：Windows 11 上的关键绕行

- NSH 0.10 在 Windows 11（build ≥ 22621）上，**主窗口总是带 `WS_EX_NOREDIRECTIONBITMAP`**（`nsh-platform-windows/src/app.rs`：`composed = options.transparent || held || system_backdrop(Window) != None`）。这种窗口不会合成普通子 HWND：把 `AtlAxWin` 直接交给 `NativeComponent::window()` 让 NSH `SetParent` 成子窗口后，画面完全不可见（纯 GDI 子窗口也一样）。
- 现在的做法：
  - `window()` 返回一个**不可见、鼠标穿透的 anchor 子窗口**（`NeoAalcStageAnchor`，`WS_EX_LAYERED` alpha=0 + `WS_EX_TRANSPARENT`）。NSH 照常布局/裁剪它，并通过 `window_placed(WindowPlacement { visible, radius, .. })` 报告舞台在宿主客户区中的物理像素矩形与圆角半径。
  - RDP 的 `AtlAxWin` 则是 **NSH 主窗口拥有的顶层弹出窗**（`WS_EX_TOOLWINDOW`，`GWLP_HWNDPARENT = NSH 窗口`），按 anchor 的屏幕矩形定位并用 `SetWindowRgn` 做圆角裁剪。
  - 通过 `SetWindowSubclass` 监听 NSH 窗口的 `WM_WINDOWPOSCHANGED / WM_SIZE / WM_SHOWWINDOW`，让弹出窗跟随 NSH 移动、缩放、最小化/还原。
  - `suspended` 在凭据表单打开、未连接、已断开、出错时隐藏弹出窗（`ShowWindow(SW_HIDE)`），此时露出 NSH 自己的深色舞台；NSH 弹层直接盖在舞台上也不会被 RDP 弹出窗挡住。

### 输入

- `viewOnly=true`（默认）→ `EnableWindow(ax, false)`：宿主点击/键盘不会进入子会话，画面仍刷新。
- 手动模式（`viewOnly=false`）→ `EnableWindow(ax, true)`：点击画面后 RDP 弹出窗成为前台窗口，鼠标/键盘直接进子会话（`KeyboardHookMode=1`）。
- 凭据表单等 NSH 弹层打开时 `suspended=true`，RDP 弹出窗隐藏。

### 连接 / 断开 / 重连

- **每次 `connect` 都使用全新的 RDP ActiveX 控件**（`create_control`）。已验证：全新控件连接已锁定的子会话时，会用给定凭据自动解锁直接回到桌面；复用同一个控件 `Disconnect()` 后再 `Connect()` 会停在锁屏并报“用户名或密码不正确”。
- **不调用 `DestroyWindow` 销毁 RDP ActiveX 窗口**：在本进程销毁该窗口会触发宿主 `0xc000041d`（控件 RPC 线程 `RPC_S_CALL_CANCELLED`）。旧控件在 `Control::drop` 里 `Disconnect` 后释放接口、解除 owner 并隐藏，窗口留给进程退出回收。
- 关闭 NSH 窗口时，NSH 主窗口的 subclass 在 `WM_CLOSE` / `WM_DESTROY` 先解除 RDP 弹出窗的 owner 并隐藏，避免系统随宿主销毁控件窗口而崩溃；关闭窗口现在可以正常退出。
- 本地密码预检：`begin_connect` 先 `LogonUserW(LOGON32_LOGON_INTERACTIVE)`；失败（如 1326）就不发 RDP 请求，凭据表单保持打开并清空密码。
- 凭据只存在内存和控件属性中，不写入磁盘。

### 账户

- 推荐使用专用本地账户（本机为 `aalc`，已加入 `Remote Desktop Users`），在应用内填 `计算机名\aalc` + 密码即可；`connect` 会把 `DOMAIN\user` 拆成 `Domain` / `UserName` 并设置 `AdvancedSettings9.ClearTextPassword`。
- 微软账户路径：用户名为 `MicrosoftAccount\邮箱`，密码必须是本机已缓存的账户密码（本机缓存与当前密码不一致时会先被本机 `LogonUserW` 拒绝，Win32 1326；可先用该账户在本机登录一次同步）。

### 注销子会话

- `WTSLogoffSession` 结束另一账户的会话需要管理员令牌；非提权运行返回 Win32 5（拒绝访问）。此时保留连接，并在界面 `detail` 提示：以管理员身份运行本应用，或在子会话内注销。

## 已验证（Windows 11 Pro for Workstations build 26300）

- 本地账户 `aalc` 连接子会话 2（1920×1080）：首次登录隐私页 → 桌面正常显示在 NSH 舞台内（16:9 + 圆角裁剪）。
- 手动模式：鼠标点击（隐私页「下一步」、锁屏眼形按钮等）、拖拽窗口、键盘输入（锁屏密码、回车、字母数字符号）均进入子会话。
- 仅观看模式：点击/键盘被拦在宿主，子会话画面不变。
- 断开 → 舞台回到 NSH 深色空态；再连接 → 新控件自动解锁并回到桌面，进程不崩溃。
- 移动 NSH 窗口、最小化/还原：RDP 弹出窗跟随对齐。
- 关闭 NSH 窗口：正常退出（不再 `0xc000041d`）。
- 凭据错误（本机预检失败）：表单保持打开、密码清空、状态栏显示原因。

## 已知限制

- 「注销子会话」在非提权进程下会被拒绝（只提示、不退出当前连接）；需要以管理员身份运行或在子会话内注销。
- 每次断开/重连会在进程内留下一个已隐藏的旧 RDP 控件窗口直到进程退出（为避免 `DestroyWindow` 崩溃而有意不销毁）。
- 子会话的 Windows 中文输入法在锁屏界面会接管键盘输入：手动输入正常；自动化注入扫描码时需先把远端输入法切到英文（Shift）再输入符号/大写。
- 自动化后端（ok-script 的 60717 端口、WGC/SendInput 等）不在本里程碑范围内。

## 前置条件（与 ok-script 子会话一致）

- Windows 10/11 Pro / Enterprise / Education；已开启子会话（`WTSEnableChildSessions`）；`TermService` 运行中；账户有密码。
- 使用独立本地账户时加入 `Remote Desktop Users`：`Add-LocalGroupMember -SID S-1-5-32-555 -Member aalc`（管理员 PowerShell）。
- 同一用户同一时间只有一个子会话；断开后子会话保持运行并锁定，重连会自动解锁。
