# neo-aalc

NSH（nsh 0.10）TSX + Rust 原生组件试验项目：验证 **在 NSH 主窗口里内嵌 Windows 子会话 RDP 画面（RDP ActiveX，`ConnectToChildSession`）并能直接操作**，子会话桌面固定 **1920×1080**。

## 结构

- `App.tsx`：界面。顶部状态/按钮（连接、凭据连接、断开、注销子会话、手动操作开关）+ 中间 16:9 舞台里的 `<SessionView>`（`nativeComponent("neo-aalc.session", ...)`）+ 底部状态行。
- `ext/neo-aalc-native/`：Rust crate。
  - `src/rdp.rs`：`SessionView` 原生组件。创建 `AtlAxWin` 子窗口并返回 `NativeComponent::window()`（NSH 负责把它嵌进主窗口、随布局移动/裁剪/隐藏）；用 `IDispatch` 设置 RDP 控件属性，用 `IMsRdpExtendedSettings` 打开 `ConnectToChildSession`。
  - `src/win.rs`：裸 COM（`IDispatch` / `IMsRdpExtendedSettings`）、`VARIANT`、WTS 子会话 API 的最小 FFI 封装。
- `nsh.json`：`"dependencies": { "neo-aalc-native": { "path": "ext/neo-aalc-native" } }`。

## 运行

```powershell
nsh check
nsh test          # headless（无原生组件）
nsh run           # Windows 开发宿主，弹出 neo-aalc 窗口
```

## RDP 组件要点（`src/rdp.rs`）

- 控件：`atl.dll` 的 `AtlAxWinInit` / `AtlAxGetControl` 动态加载；窗口类 `AtlAxWin`，窗口名是 CLSID：先 `{8B918B82-7985-4C24-89DF-C33AD2BBFBCD}`（MsRdpClient9NotSafeForScripting），失败回退 `{A0C63C30-F08D-4AB4-907C-34905D770C7D}`。
- 属性（`IDispatch` 按名）：`Server=localhost`、`DesktopWidth=1920`、`DesktopHeight=1080`、`ColorDepth=32`、`AdvancedSettings9.EnableCredSspSupport=true`、`AuthenticationLevel=0`、`SmartSizing=true`、重定向全关、`SecuredSettings3.KeyboardHookMode=1`。
- 扩展属性（`IMsRdpExtendedSettings`，IID `302D8188-0052-4807-806A-362B628F9AC5`，槽 3 `put_Property`）：
  - `ConnectToChildSession = true`（创建/连接本机子会话，设完回读校验）
  - `IgnoreServerGeneratedMouseMoves = true`（子会话光标移动不映回宿主鼠标）
  - `EnableHardwareMode`、`EnableFrameBufferRedirection`、`DesktopScaleFactor/DeviceScaleFactor = 100`
- 状态轮询：隐藏的 `NeoAalcSessionPump` 窗口 `WM_TIMER`（250ms，在 NSH UI 线程/STA 上）读 `Connected` 与 `WTSGetChildSessionId`/`WTSQuerySessionInformation(WTSConnectState)`，通过 `ctx.emit("state", ...)` 推给 TSX。
- 交互：
  - `viewOnly=true`（默认）→ `EnableWindow(ax, false)`，宿主鼠标键盘进不了子会话，画面继续刷新。
  - `viewOnly=false`（界面切到「手动操作: 开」）→ 点击画面后鼠标/键盘直接进子会话（`KeyboardHookMode=1`）。
  - `suspended=true` → `ShowWindow(ax, SW_HIDE)`（NSH 弹层会被子窗口盖住，弹凭据框时先隐藏 RDP 视图）。
  - `command`: `connect`（可带 `{user, password}`）、`disconnect`、`logoff`（`WTSLogoffSession`）、`focus`。
- 凭据：默认先试无密码 CredSSP；失败时用界面「凭据连接…」输入用户名/密码（`MicrosoftAccount\邮箱` 或 `本机\用户`，密码不是 PIN），仅本次有效（不落盘）。

## 前置条件（与 ok-script 子会话一致）

- Windows 10/11 Pro / Enterprise / Education；子会话已开启（`WTSEnableChildSessions`，本机已开启）；`TermService` 运行中；账户有密码。
- 同一用户同一时间只有一个子会话；退出前可点「注销子会话」。
