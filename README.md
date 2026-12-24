# Neo Limbus

NSH（0.10）TSX + Rust 原生组件的 Windows 试验项目：**NSH 只做控制台与低频画面预览**，真正的 RDP 子会话画面放在独立的 Zig 构建的 Win32 窗口（`neo-limbus-viewer.exe`）里，子会话桌面固定 **1920×1080**。后续在子会话内跑 Zig 自动化 agent（Steam 版《边狱巴士》）。

旧方案（把 RDP ActiveX 以 owned popup / anchor 方式嵌进 NSH 舞台）已废弃：NSH 0.10 在 Windows 11 上主窗口恒带 `WS_EX_NOREDIRECTIONBITMAP`，普通子 HWND 不合成，overlay 要手工跟随，明显不如 ok-script 的“独立普通窗口 + `AtlAxWin` 真子窗口”。

## 结构

```
NSH（App.tsx + ext/neo-limbus-native）
├─ 控制台：打开/关闭远程窗口、仅观看/手动、注销、凭据
├─ 舞台：neo-limbus.preview（Rust）
│   ├─ 启动/驱动 neo-limbus-viewer.exe（stdin/stdout JSON 行）
│   ├─ 收到 viewer 的 HWND 后用 WGC 抓窗口（约 2s 一帧）
│   └─ Direct2D 画 480 宽 BGRA 预览（16:9 letterbox）
└─ 不承载任何 RDP ActiveX

neo-limbus-viewer.exe（Zig build → C 源码）
├─ 普通顶窗 WS_OVERLAPPEDWINDOW（无 WS_EX_NOREDIRECTIONBITMAP）
├─ AtlAxWin 真子窗口 + MsRdpClient9NotSafeForScripting
├─ ConnectToChildSession=true，1920×1080，凭据弹窗禁用
├─ 进程只连一次；quit/关窗时 Disconnect 后直接退出（不 DestroyWindow）
└─ stdout: ready / window{hwnd} / state / closed
```

## 构建与运行

```powershell
# 远程窗口（Zig 0.17.1）；产物 ext/neo-limbus-viewer/zig-out/bin/neo-limbus-viewer.exe
cd ext\neo-limbus-viewer
zig build

# NSH
nsh check
nsh test          # headless（无原生组件）
nsh run           # Windows 开发宿主，弹出 Neo Limbus
```

viewer 路径优先取环境变量 `NEO_LIMBUS_VIEWER`，否则开发路径 `ext/neo-limbus-viewer/zig-out/bin/neo-limbus-viewer.exe`；打包后还会找宿主 exe 同目录的 `neo-limbus-viewer.exe`。

## 协议（NSH ↔ viewer，JSON 行）

stdin（NSH → viewer）：

```json
{"cmd":"connect","user":"MicrosoftAccount\\you@outlook.com","password":"..."}
{"cmd":"connect"}
{"cmd":"viewOnly","on":true}
{"cmd":"focus"} {"cmd":"show"} {"cmd":"hide"}
{"cmd":"preview"}      // 兼容；帧实际由 NSH 的 WGC 抓
{"cmd":"quit"}
```

stdout（viewer → NSH）：

```json
{"event":"ready"}
{"event":"window","hwnd":123456}
{"event":"state","state":"connecting|connected|logging_in|disconnected|error","reason":0,"detail":null,"session":2}
{"event":"closed"}
```

- `connect` 不带凭据时先尝试自动登录；失败由 NSH 打开应用内凭据表单。
- `quit` / 关闭 viewer 窗口 / NSH 退出（stdin EOF）→ `Disconnect()` 并退出进程；每次打开都是新进程、新控件（新控件才能自动解锁已锁定的子会话）。
- 进程内**不** `DestroyWindow` RDP 控件：会触发控件 RPC 线程 `0xc000041d`；交给进程退出回收。

## 为什么预览用 WGC

RDP ActiveX 的画面是 DirectX 渲染：`PrintWindow(..., 3)`、`WM_PRINTCLIENT`、`BitBlt` 都只拿到黑图（实测），而 Windows Graphics Capture 能正常抓到 viewer 窗口（包含被遮挡/在副屏的情况，实测抓到 1920×1080 子会话桌面）。所以 `neo-limbus.preview` 用 `windows-capture` crate 在 Rust 侧抓 viewer 的 HWND，viewer 不再自己做截图。

- 抓帧间隔 2s；WGC 是“有变化才出帧”，空闲时预览保持最后一帧。
- 预览缩到 480 宽（保持比例），Direct2D `B8G8R8A8_UNORM` + `ALPHA_MODE_IGNORE` 绘制并 letterbox。
- 子会话显示器休眠时初始画面可能是黑的：在远程窗口里切“手动操作”点一下即可唤醒。

## 账户与凭据

- 默认使用**当前 Windows 用户**（ok-script 思路）：用户名 `MicrosoftAccount\邮箱` 或 `计算机名\用户名`；密码是本机缓存的账户密码（不是 PIN）。
- 密码只存在内存（App 的 signal 与 viewer 的控件属性），不落盘；每次打开 viewer 可复用本次输入的密码。
- 设置 `NEO_LIMBUS_CHILD_USER`（后续可接）可切到专用本地账户，如 `计算机名\aalc`；`aalc` 保留为可选测试账户。
- 本机 `LogonUserW` 预检在 NSH 侧：1326 提示先同步本机密码，1909 提示已锁定；失败不清空、不重试，避免连续错误锁账户。
- 同一用户的两个会话共享 `%APPDATA%`、Steam 配置与启动项；挂机时只在子会话里跑 Steam/游戏，启动项弹窗后续由子会话 agent 清理。

## 已验证（2026-12-24）

- `zig build` 成功；viewer 连接 `DESKTOP-E34833H\aalc` 子会话（1920×1080），`state=connected session=2`。
- `windows-capture` 探针从 viewer HWND 抓到完整子会话桌面（壁纸、任务栏、Tailscale 窗口），说明 WGC 路径可行。
- NSH 端到端：
  - 打开远程窗口 → viewer 进程启动 → `neo-limbus.preview` 收到 HWND 并启动 WGC；
  - 应用内凭据表单提交（`LogonUserW` 预检通过）→ 舞台显示子会话桌面，状态“子会话已连接”，session=2；
  - 远程窗口被 NSH 完全遮挡时，WGC 仍能抓到 RDP 画面（探针实测桌面完整）；
  - 关闭远程窗口（NSH 按钮）→ viewer 退出、预览保留最后一帧、状态“远程窗口已关闭”；
  - 直接关闭 viewer 窗口（WM_CLOSE）→ NSH 感知 `closed` 并停止 WGC；
  - 重新打开 → 新 viewer/新控件自动解锁已锁定的子会话（session=2），WGC 恢复出帧；
  - 子会话显示器休眠时 WGC 抓到黑屏；在 viewer 里点一下（手动模式）唤醒后恢复正常画面；
  - 注销子会话（未提权）→ 返回 Win32 5，界面提示“注销子会话需要管理员权限”，预览继续刷新；
  - 关闭 NSH 主窗口 → `nsh run` 正常退出，viewer 进程不残留。
- 预览帧裁掉 viewer 标题栏（16:9），480×269；Direct2D letterbox 显示。

## 已知限制 / 待办

- WGC 无变化不出帧；子会话显示器休眠时初始预览可能是黑的（在 viewer 手动模式下点一下唤醒）。后续子会话 agent 可提供定时预览源。
- 非提权进程 `WTSLogoffSession` 结束另一用户会话会返回 Win32 5；界面提示“需要管理员”。
- 关闭 viewer 用 `Disconnect` + 进程退出；不要在进程内销毁 RDP 控件窗口。
- 自动化 agent（子会话内 `ScreenDC`/`PrintWindow` + `SendInput`、计划任务启动、IPC）尚未实现。

## 前置条件（与 ok-script 子会话一致）

- Windows 10/11 Pro / Enterprise / Education；已开启子会话（`WTSEnableChildSessions`）；`TermService` 运行中；账户有密码。
- 微软账户需在本机缓存当前密码（先用该账户在本机登录一次同步），否则 `LogonUserW` 1326。
- 同一用户同一时间只有一个子会话；断开后子会话保持运行并锁定，重连会自动解锁。
