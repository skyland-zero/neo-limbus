<p align="center">
  <img src="ui/assets/app_icon.png" alt="Neo Limbus" width="96" height="96" />
</p>

<h1 align="center">Neo Limbus</h1>

<p align="center">
  基于 Windows 子会话的《边狱巴士》（Limbus Company）PC 端后台自动化工具
</p>

> **上游来源说明**：本项目参考并移植自 [KIYI671/AhabAssistantLimbusCompany](https://github.com/KIYI671/AhabAssistantLimbusCompany)（AALC）。本项目**仅更换了前端界面与后端实现语言，全部自动化模板与任务逻辑均来源于该上游仓库**，模板图片资源来源于 [KIYI671/AALCImageResources](https://github.com/KIYI671/AALCImageResources)。

---

## ⚠️ 免责声明

本软件为外部辅助工具，旨在自动化《边狱巴士》的部分游戏流程。它完全通过模拟常规用户界面操作与游戏交互，遵循相关法律法规。本项目旨在简化用户的重复性操作，不会破坏游戏平衡或提供不公平优势，也绝不会修改任何游戏文件或内存数据。

本软件开源、免费，仅供个人学习与交流使用，请勿用于任何商业用途。

- 使用自动化工具仍可能存在违反游戏服务条款（ToS）的风险，请使用者自行评估并承担相应后果。
- 游戏相关图片、图标与界面素材版权归 **Project Moon / Limbus Company** 权利人所有，本项目与官方无任何关联。

---

## ⚡ 轻量化架构

采用 **Zig 后端 + Lua 任务 + NSH 原生界面**，无需捆绑 Python 运行时；识别模板（`limbus_templates.bin`）与图鉴卡面/图标（`limbus_catalog.bin`）均打成单文件索引包按需读取（仅常驻数十 KB 索引，无大量散文件）。

Release 版启动至待机实测（对比上游 AALC `V1.0.9`，详见 [benchmark-startup-vs-aalc.md](docs/benchmark-startup-vs-aalc.md)）：

- **更省内存**：专用工作集 `27.9–39.7 MB`（AALC `472.6–473.0 MB`，低约 12–17×）；私有提交 `67.5–79.6 MB`（AALC `847.5–848.3 MB`）。
- **启动更快、CPU 更低**：窗口显示 `0.26–1.22 s`（AALC `5.62–6.63 s`）；启动累计 CPU `0.19–0.23 s`（AALC `4.97–5.11 s`）。
- **安装包更小**：含 359 张原分辨率无损卡面/图标的 `Setup.exe` 实测约 **`47.7 MiB`**，解压约 **`102.6 MiB` / `61` 文件**（AALC 为 `151 MiB` 压缩包 / `340 MiB`、`1,657` 文件）。

> 注：以上运行资源数据为启动至待机阶段实测，战斗中 / OCR 运行态待补测。

---

## 📸 界面预览

> 以下截图为 `mock` 演示模式下的实际窗口画面（`680 × 476`），支持「边狱巴士」专属主题与 Fluent 双主题切换。

<p align="center">
  <img src="docs/screenshots/home-collapsed.png" alt="满幅看板首页" width="760" />
</p>

| 执勤抽屉（展开态） | 罪人编队（6×2 工牌排版） |
| --- | --- |
| ![执勤抽屉](docs/screenshots/home-expanded.png) | ![罪人编队](docs/screenshots/teams-grid.png) |

| 任务配置 | 更换首页看板 |
| --- | --- |
| ![任务配置](docs/screenshots/tasks-config.png) | ![更换首页看板](docs/screenshots/showcase-picker.png) |

---

## ✨ 主要功能

- **镜牢（Mirror Dungeon）**
  - 支持普通 / 困难 / 无限镜牢及多轮次数设置
  - 支持编队选择、三层退出、保留结算奖励、困难单倍加成与跳过每周加成
  - 支持主题包优先/跳过策略、白棉絮开关、跳过体力换饼、死战到底
  - 支持三技能优先/避免、首回合守备、单通守备等战斗选项
- **日常资源**
  - **经验本（Luxcavation EXP）**：按指定次数刷取经验本并合成体力
  - **纽本（Luxcavation Thread）**：按指定次数刷取人格丝线本并合成体力
  - **合成体力**：将体力模块或狂气合成为脑啡肽
  - **领取奖励**：自动领取通行证任务、通行证奖励与邮箱奖励
- **一条龙流程**
  - **日常一条龙**：依次执行经验本、纽本与领奖
  - **完整日常流程**：串联体力合成、日常副本、镜牢与领奖
- **编队与基础控制**
  - 编队整理、安全返回主菜单、重启游戏客户端
- **Windows 子会话后台运行**
  - 在独立的 1920×1080 Windows RDP 子会话中运行游戏，不占用主桌面操作
  - 支持隐藏或退出远程窗口后保持游戏在后台继续运行
  - 支持「仅观看 / 手动操作」切换与低频画面预览
  - 支持应用内凭据预检，可选加密保存至 Windows 凭据管理器
- **应用内更新**
  - 在「设置 → 更新与源配置」中检查、下载并安装签名更新包

---

## 📋 环境要求与使用前注意

- **系统**：Windows 10 / 11 专业版、企业版或教育版（需支持并启用 RDP 子会话，`TermService` 服务保持运行）。
- **账户**：使用设有密码的 Windows 账户（微软账户请使用账户密码而非 PIN，且需先在本机登录同步一次缓存密码）。
- **分辨率**：子会话桌面固定为 1920×1080。
- **后台挂机**：
  - 同一用户的两个会话共享 Steam 配置，挂机期间建议仅在子会话运行游戏。
  - 注销子会话需要管理员权限；部分第三方远程控制软件可能会驻留并连接到子会话，挂机时请避免同时操作。
  - 子会话显示器休眠时初始预览可能为黑屏，切到手动操作点击唤醒即可。
- **使用边界**：请仅在个人单账号正常范围内使用，切勿用于批量注册、自动过教程等滥用场景。

---

## 🛠️ 开发构建与运行

需要安装 [Zig 0.17.1](https://ziglang.org/) 与 [NSH 0.12.0](https://nsh.dev/)。

```powershell
# 构建后端与工具
zig build

# 构建 Lua 任务包
zig build build-lua -- all

# 一键启动开发期后端与前端（默认 127.0.0.1:60815）
pwsh -NoProfile -File start.ps1

# 仅前端检查 / 测试 / 运行
cd ui
nsh check
nsh test
nsh run .
```

发布打包可参考 `dev/package_release.ps1` 与 [.github/workflows/release.yml](.github/workflows/release.yml)（本地 `keys/` 与 `release/` 目录默认不入库）。

---

## 🙏 致谢与许可证

- 特别感谢 **[KIYI671/AhabAssistantLimbusCompany](https://github.com/KIYI671/AhabAssistantLimbusCompany)**（AALC）与 **[KIYI671/AALCImageResources](https://github.com/KIYI671/AALCImageResources)**：本项目的全部自动化模板与任务逻辑均来源于该上游项目；如遇任务流程或策略相关问题，请优先参考上游仓库。
- 本项目遵循 **AGPL-3.0** 许可证开源，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
