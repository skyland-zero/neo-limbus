---
title: 应用内更新
description: Ed25519 签名验证的全量/增量更新机制与更新源配置
---

Neo Limbus 支持在应用内 **设置 → 更新与源配置** 中检查、下载并安装签名更新包：

- **Ed25519 签名清单**：每次发布生成 `latest.json` 与 `latest.json.sig`，客户端验签通过后才允许应用更新。
- **全量与增量包**：支持 `NEO-LIMBUS-Setup-<Ver>.exe` / `pkg-<Ver>-full.nfpkg` 与按历史 tag 生成的 `pkg-<Ver>-delta-<PrevVer>.nfpkg`。
- **更新源切换**：可根据网络环境在设置中调整更新源配置。
- **热更新提示**：当运行期间检测到 Lua 任务包或新版界面就绪时，会在日志与顶部状态栏提示（下次启动任务或点击 Reload 生效，不会粗暴打断正在进行中的镜牢）。
