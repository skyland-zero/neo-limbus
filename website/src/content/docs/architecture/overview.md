---
title: 三层架构与资源包
description: Zig 宿主、LuaJIT 任务脚本与 NSH 原生界面，以及单文件索引资源包设计
---

Neo Limbus 采用 **Zig 后端 + Lua 任务 + NSH 原生界面** 三层解耦架构，无需捆绑 Python 运行时：

```text
NSH 原生界面 (TypeScript / Rust)
      │  HTTP / SSE / WebSocket (127.0.0.1:60815)
      ▼
Zig 原生宿主 (neo-limbus-agent.exe / limbus-automation-server.exe)
  ├── 视觉识别引擎 (OpenCV shim + PP-OCRv4 + YOLO)
  ├── 拟人化输入规划器 (humanizer.zig)
  ├── 统计 / 更新 / 通知 / MCP 调试服务
  └── LuaJIT 任务虚拟机 (flow_lua.dll)
        └── 打包任务脚本 (games/limbus/dist/*.lua)
```

## 单文件索引资源包

为避免大量散文件拖慢解压与启动，两类图片资源分别打包：

| 资源包 | 内容 | 读取方式 |
| --- | --- | --- |
| `limbus_templates.bin`（`NLTMPL02`） | 视觉识别模板（裁剪后 1 通道 `GRAY8` + 1/4 金字塔 + bbox-only） | 启动加载紧凑索引按需匹配 |
| `limbus_catalog.bin`（`NLCAT01`） | 359 张 UI 图鉴卡面与图标（原分辨率、原字节未重编码） | 后端 `/api/catalog/image` 按需 `readPositionalAll` 读取并带 `ETag`/`immutable` 缓存 |

## 发布期零损耗裁剪

- **Zig 层**：高频调试与耗时统计通过 `-Ddebug-logs=false` 在发布构建编译期裁剪。
- **Lua 层**：发布构建自动加 `--strip-debug` 剥离独立 `log.debug(...)` 与 `-- @debug-begin / -- @debug-end` 代码块，同时保留关键启动状态与告警。
