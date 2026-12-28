# 第三方组件与素材声明 / Third-Party Notices

本仓库公开分发时请一并保留本文件与仓库历史。本仓库以 **AGPL-3.0** 提供（见 `LICENSE`）。

## 为什么是 AGPL-3.0

- `framework/` 与 `games/limbus/` 的自动化引擎、LuaJIT 任务运行时、OpenCV/OCR 绑定等，
  基于 [skyland-zero/neo-fgo](https://github.com/skyland-zero/neo-fgo)（AGPL-3.0）移植与裁剪。
- `games/limbus/assets/images/`、`games/limbus/*/` 任务与 `shared/` 编排模块，
  参考/移植自
  [KIYI671/AhabAssistantLimbusCompany](https://github.com/KIYI671/AhabAssistantLimbusCompany)（AALC，AGPL-3.0）；
  图片素材来自作者维护的 [AALCImageResources](https://github.com/KIYI671/AALCImageResources) 与游戏截图。
- 因上述 AGPL 代码与素材，本仓库整体按 AGPL-3.0 发布，并公开本仓库源码。

上游只读参考克隆不随本仓库分发。

## Limbus Company 游戏素材

- `games/limbus/assets/images/`、`games/limbus/assets/model/` 中的游戏 UI/图标/角色相关图片，
  版权归 **Project Moon / Limbus Company** 权利人所有；仅用于非官方的个人自动化研究，
  与权利人无关。若权利人要求，请删除相关素材。
- `assets/ocr/` 内的 OCR 模型来自 PaddleOCR（Apache-2.0），
  `onnxruntime.dll` 来自 ONNX Runtime（MIT）。
- AALC 的素材声明：软件图标、部分图像/音频来自边狱巴士中文 WIKI 与月海伦娜，
  按其声明使用；详见 AALC 仓库 README。

## Vendored 第三方库

| 组件 | 许可证 | 位置 / 说明 |
|---|---|---|
| stb_image / stb_image_write | Public Domain / MIT（Sean Barrett） | `third_party/stb_*.h` |
| ONNX Runtime C API | MIT（Microsoft） | `third_party/onnxruntime_c_api.h`（运行时 DLL 从发布包提供） |
| OpenCV 裁剪 shim DLL | Apache-2.0 | `third_party/opencv-shim/prebuilt/`（附 `LICENSE-OpenCV.txt`） |
| websocket.zig | MIT（Karl Seguin） | `third_party/websocket/` |
| LuaJIT 2.1 / ziglua 0.1.0 | MIT（Mike Pall / LuaJIT；ziglua © Nathan Craddock） | `build.zig.zon` 的 `zlua` 固定 commit `89b445c`，运行时编译为 `flow_lua.dll` |
| PaddleOCR PP-OCRv4 模型 | Apache-2.0 | `assets/ocr/` |
| Kotlin standard library（R8 裁剪后嵌入 helper dex） | Apache-2.0（JetBrains） | `framework/device/android_helper/prebuilt/neo_automation_adb_helper.dex` |
| scrcpy 的 app_process / 隐藏 API 处理思路 | Apache-2.0（Genymobile） | `framework/device/android_helper/src/main/kotlin/.../third/`（独立 Kotlin 实现，未打包 scrcpy server） |
