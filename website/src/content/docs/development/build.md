---
title: 从源码构建
description: 使用 Zig 0.17.1 与 NSH 0.12.0 本地构建、校验与开发运行
---

## 环境依赖

- [Zig 0.17.1](https://ziglang.org/)
- [NSH 0.12.0](https://nsh.dev/)
- 仓库内构建、生成与校验工具统一使用纯 **Zig** 与 **PowerShell**（不引入 `.py` 工具脚本）。

## 常用命令

```powershell
# 构建后端与工具
zig build

# 构建 Lua 任务包（games/limbus/dist/）
zig build build-lua -- all

# 离线检查 Lua 规范与单元测试
zig build lua-check -- --entry dev/lua/tests/run.lua

# 生成路线 Lua 与前端预设 TS
zig build gen-routes-lua
zig build gen-ui-presets

# 一键启动开发期后端与前端（默认 127.0.0.1:60815）
pwsh -NoProfile -File start.ps1

# 仅前端检查 / 测试 / 运行
cd ui
nsh check
nsh test
nsh run .
```

发布打包请参考仓库内 `dev/package_release.ps1` 与 [`.github/workflows/release.yml`](https://github.com/skyland-zero/neo-limbus/blob/main/.github/workflows/release.yml)（本地 `keys/` 与 `release/` 目录默认不入库）。

## 站点本地预览

文档站代码位于独立目录 `website/`：

```powershell
cd website
npm install
npm run dev      # 本地预览
npm run build    # 生成静态站点到 website/dist/
```
