# Neo Automation ADB helper (NEOA)

设备端 Kotlin `app_process` helper：统一负责 ADB 设备的截图、触控与游戏启停。
`mumu:<index>` 的 Nemu 通道保持不变；所有用户选择的 ADB 条目（真机、MuMu ADB、
雷电、BlueStacks 等）都走本 helper。`mumu:` 的伴生 ADB 仅用于 shell 启停/前台查询，
不启动 helper。

## 两种模式

| 模式 | 适用设备 | 行为 |
|---|---|---|
| `foreground` | 模拟器（`ro.kernel.qemu`/`ro.boot.qemu`、`ro.hardware=ranchu/goldfish` 或模拟器 serial） | 只镜像当前主屏 display 0 供采集；不创建承载游戏的虚拟屏、不改分辨率、不搬游戏；输入目标 display 0。 |
| `offscreen` | 真机 USB serial | 创建 1920×1080 16:9 虚拟屏；游戏通过 `am start --display <id>` 启动到该屏；输入目标该虚拟屏。 |

模式由 host 通过 `getprop` 设备画像判断；`AUTOMATION_ADB_HELPER_MODE=foreground|offscreen`
可临时覆盖，便于调试。`AUTOMATION_ADB_MODE=legacy` 才显式回到旧的
`screencap | gzip` + `input` 路径；helper 失败不会自动回退。

## 通讯

- 设备端 `LocalServerSocket("neo_automation_adb_helper")`。
- host `adb forward tcp:0 localabstract:neo_automation_adb_helper`，使用 adb
  返回的随机本地端口连接。
- 二进制协议见 `framework/device/adb_helper_protocol.zig`（NEOA v3）：
  - 握手：`NEOA` + 版本 u16 + 模式 u8 + 保留 u8 + displayId i32 + width u32 + height u32 + dex SHA-256（32 字节，共 52 字节）
  - 命令：opcode u8 + 负载（触摸坐标 IEEE-754 f32，全部小端）
  - 响应：status u8 + opcode u8 + 保留 u16 + 负载
  - 交互：`WAKE`（KEYCODE_WAKEUP + dismiss-keyguard）、`KEEP_AWAKE`（临时设置 `stay_on_while_plugged_in`，关闭时恢复原值）
- host 会比较握手里的 dex SHA-256；若旧 `app_process` 仍在跑且 dex 不一致，会先杀掉/重启，避免复用旧协议。
- helper 返回 `STATUS_ERROR`（业务失败）时连接保持；只有读写超时、opcode/帧元数据异常才断开重连。
- 截图返回 JPEG（R8 构建的 dex 内使用 `Bitmap` 编码）；host 用 `automation_stb.dll` 解码回 RGBA。
- 所有命令在 helper 内部串行执行；触摸的 `end_hold` / `start_hold` 也在设备端本地等待，主机不在抬手后额外 sleep。

## 构建 dex

```powershell
pwsh -NoProfile -File dev/build_neo_automation_adb_helper.ps1
```

脚本使用 Android Studio 自带的 `kotlinc`、JBR、`r8.jar`；`android.jar` 优先从
Android SDK `platforms/*/android.jar` 读取，否则首次下载 API 28 stub 到
`%LOCALAPPDATA%\neo-limbus-build`。产物：
`framework/device/android_helper/prebuilt/neo_automation_adb_helper.dex`（随
`framework/device/adb_helper.zig` 的 `@embedFile` 嵌入 agent，发布包无需额外文件）。

## 验证

```powershell
zig build test-adb-helper
# 有设备时（会真的点一次屏幕；AUTOMATION_ADB_TEST_PKG 可选，用于启停/前台包测试）：
$env:AUTOMATION_ADB_TEST = "127.0.0.1:16384"
zig build test-adb-helper
```

三星/部分真机若关闭了「USB 调试（安全设置）」，`injectInputEvent` 会被
`INJECT_EVENTS` 权限拒绝；helper 会返回明确错误，不会静默降级。

## 许可

app_process/隐藏 API 的初始化思路参考 scrcpy（Apache-2.0），但本目录是独立
Kotlin 实现，不打包 scrcpy server。dex 内含 R8 裁剪后的 Kotlin stdlib。
详见仓库 `THIRD_PARTY_NOTICES.md`。
