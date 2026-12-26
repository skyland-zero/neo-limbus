# Release 启动性能对比：Neo Limbus vs AALC

> 测试日期：2026-12-26  
> 范围：Release 版本刚启动至待机（前 25 秒，100ms 采样间隔）。**不包含**战斗中/任务态 OCR 推理与持续截图循环。

## 测试环境与版本

| 项目 | 值 |
| --- | --- |
| 操作系统 | Windows 11 (`10.0.26300`) |
| CPU | AMD Ryzen 5 5600（6 核 / 12 线程） |
| 内存 | 31.93 GB RAM |
| Neo Limbus 版本 | commit `8332a1d`（`1.0.0`，`zig 0.17.1` `-Doptimize=ReleaseFast -Dstrip=true` + `nsh 0.10.0` `nightly 2026-12-22` `nsh package --target windows`） |
| AALC 版本 | `temp/AhabAssistantLimbusCompany` commit `30690f09`（`V1.0.9`，`Python 3.13.6` + `uv sync --frozen` + `PyInstaller 6.16.0` 官方 `scripts/build.py`） |

### 测试口径与边界说明
- **内存指标**：
  - `WorkingSetPrivate`（任务管理器“内存”列 / 专用工作集）：通过 `Win32_PerfFormattedData_PerfProc_Process.WorkingSetPrivate` 与 `psutil` `uss` 双重核对（误差 `< 0.1 MB`）。
  - `RSS`：工作集；`Private Commit`：私有提交内存（`memory_full_info().private`）。
- **CPU 指标**：同时记录整机归一化百分比（12 线程总和 = `100%`）与单核百分比（1 核跑满 = `100%`），以及启动阶段累计 CPU 时间（user + system）。
- **AALC 非管理员调整**：原 `main.spec` 为 `uac_admin=True` 且 `main.py` 通过 `pyuac` 自提权。仅在隔离构建副本中改为 `uac_admin=False` 并跳过 `pyuac` 重启分支（与 `main_dev.py` 一致），未改动原仓库；其余依赖、裁剪 DLL 与启动逻辑保持 release 原样。
- **Neo Limbus 端口说明**：测试时 `127.0.0.1:60815` 已被 `C:\Users\Public\NeoLimbus` 的 `neo-limbus-agent` 占用，因此新构建的 `limbus-automation-server.exe` 改起在 `60816` 端口，`Neo Limbus UI.exe` 默认仍指向 `60815`；两者均运行满 25 秒后正常清理。后端统计已包含其自动拉起的 `conhost.exe`。
- **共同前提**：两边刚启动至待机时均**未**执行 OCR 推理。

---

## 一、刚启动至待机总览（Release）

| 指标 | AALC Release (`V1.0.9`) | Neo Limbus Release (`1.0.0`) | 对比 |
| --- | ---: | ---: | --- |
| **专用工作集（`WorkingSetPrivate`）** | `472.57–472.99 MB` | **`27.90–39.69 MB`** | **低 `91.6%–94.1%`（约 `11.9×–16.9×`）** |
| 工作集（`RSS`） | `706.42–708.29 MB` | **`76.57–95.82 MB`** | **低 `86.5%–89.2%`（约 `7.4×–9.2×`）** |
| 私有提交内存（`Private Commit`） | `847.51–848.33 MB` | **`67.54–79.62 MB`** | **低 `90.6%–92.0%`（约 `10.7×–12.5×`）** |
| 启动累计 CPU 时间 | `4.97–5.11 s` | **`0.188–0.234 s`** | **少约 `21×–27×`** |
| 启动峰值 CPU（整机 12T / 单核） | `12.99%–14.31%` (`155.9%–171.8%`) | **`6.50%–7.80%`** (`78.0%–93.6%`) | 约一半 |
| 稳定待机 CPU（`10–25s`） | `0.00%–0.01%` | **`0.00%`**（`0.000 s`） | 持平 |
| 主窗口显示时间 | `5.62–6.63 s`（`1080×778`） | **`0.26–1.22 s`**（`754×623`） | 快约 `4.6×–25.5×`¹ |
| 后端端口就绪时间 | `5.72–6.73 s`（`62333`） | **`0.06–1.12 s`**（`60816`） | 快得多¹ |
| 线程 / 句柄（稳定） | `30` / `1,054` | `29` / `1,322–1,331` | 线程持平，句柄略多（`+268–277`） |
| 进程数 | `1`（`AALC.exe`） | `3`（后端 + `conhost.exe` + UI） | — |
| 解压目录体积 / 文件数 | `340 MiB` / `1,657` 个 | **`95.71 MiB` / `60` 个** | **小 `3.55×`，文件少 `27.6×`** |

¹ Neo Limbus 第 1 轮在 `0.059 s` 端口就绪、`0.259 s` 出窗；第 2 轮首样本出现在 `1.123 s`（出窗 `1.223 s`，累计 CPU 仍仅 `0.188 s`）。

---

## 二、分轮次与分进程明细

### 1. AALC Release（单进程 `AALC.exe`）

| 指标 | 第 1 轮（首次启动） | 第 2 轮（二次热启动） |
| --- | ---: | ---: |
| 主窗口显示 / 端口 `62333` 就绪 / 落稳 | `6.63 s` / `6.73 s` / `7.64 s` | `5.62 s` / `5.72 s` / `6.63 s` |
| 启动累计 CPU 时间 | `5.11 s` | `4.97 s` |
| `0–5s` 平均 / 峰值 CPU（12T） | `4.60%` / `9.09%` | `5.75%` / `10.39%` |
| `5–10s` 平均 / 峰值 CPU（12T） | `3.95%` / `12.99%` | `2.52%` / `14.31%` |
| `10–25s` 待机 CPU | `0.00%–0.01%` | `0.00%` |
| `WorkingSetPrivate`（任务管理器“内存”） | `472.99 MB`（`uss` `472.95`，峰 `480.56`） | `472.57 MB`（`uss` `472.53`） |
| `RSS` / `Private Commit` | `708.29 MB` / `848.33 MB` | `706.42 MB` / `847.51 MB` |
| 线程 / 句柄（稳定 / 峰值） | `30` / `32`；`1,054` / `1,062` | `30` / `32`；`1,054` / `1,062` |

- 压缩包 `AALC_V1.0.9.7z` 体积：`151 MiB`。
- 同 `.venv` 分步探针参考：
  - 仅 `import numpy`：`Commit` 从 `9.4 MB → 371.6 MB`（`+362.2 MB`），线程 `4 → 15`，但此时 `RSS 29.0 MB` / `USS 16.3 MB`。
  - 全部模块导入 + `RapidOCR()` 初始化 + `QApplication()` + `LanguageManager`：`RSS 129.0 MB` / `USS 84.8 MB` / `Commit 443.1 MB` / `19 线程` / `449 句柄`（`RapidOCR()` 初始化本身仅增加 `~0.2 MB RSS`）。
  - `MainWindow(sys.argv)` 构造与 `show()`：增加 **`+538.8 MB RSS`、`+357.8 MB USS`、`+372.0 MB Commit`、`+596 句柄`、`+10 线程`**（启动即创建全部页面与控件）。
  - 二次启动在 `t ≈ 2.0–3.0 s` 出现约 `1 s` 的 `0% CPU` 空档，与 `main.py` 中 `send_args_to_existing_instance` 的 `1.0 s` 超时探测吻合。

### 2. Neo Limbus Release（稳定值 `t = 10–25s`）

| 进程 | 第 1 轮 (`PrivWS` / `RSS` / `Commit`) | 第 2 轮 (`PrivWS` / `RSS` / `Commit`) | 线程 / 句柄 |
| --- | ---: | ---: | ---: |
| `limbus-automation-server.exe` | `2.11` / `10.22` / `6.49 MB` | `2.08` / `9.41` / `6.47 MB` | `4` / `113–119` |
| `conhost.exe` | `0.91` / `7.71` / `1.29 MB` | `0.91` / `7.70` / `1.28 MB` | `2` / `100` |
| `Neo Limbus UI.exe` | `36.67` / `77.90` / `71.84 MB` | `24.91` / `59.45` / `59.79 MB` | `23` / `1,109–1,112` |
| **合计** | **`39.69` / `95.82` / `79.62 MB`** | **`27.90` / `76.57` / `67.54 MB`** | **`29` / `1,322–1,331`** |

- 主要产物大小：`Neo Limbus UI.exe` `34.08 MiB`、`limbus-automation-server.exe` `3.24 MiB`、`automation_opencv_shim.dll` `6.50 MiB`、`flow_lua.dll` `0.64 MiB`、`Neo Limbus.exe` `0.57 MiB`。
- 备注：冷启动构建 `nsh package` 的 Windows release runner 耗时 `9m 58s`（仅构建期，不影响用户运行期）。

---

## 三、原始数据与脚本归档

本地已保存到 `logs/benchmarks/2026-12-26-startup/`（`logs/` 默认不入库）：
- `aalc_run1_cold.json` / `aalc_run2_warm.json`
- `neolimbus_run1.json` / `neolimbus_run2.json`
- `measure_aalc.py` / `measure_neolimbus.py` / `probe_breakdown.py`

---

## 四、待补测：战斗中 / 任务态

后续补测建议统一记录以下场景（均使用 release 构建、相同分辨率与战斗设置，持续采样至少 5 分钟以观察稳态与泄漏趋势）：

| 场景 | 指标 | AALC Release | Neo Limbus Release | 备注 |
| --- | --- | ---: | ---: | --- |
| 战斗中稳态（如镜牢 / 日常本） | 平均 / 峰值 CPU（整机 12T） | 待测 | 待测 | 建议分别测主桌面 / 子会话 |
| 战斗中稳态 | `WorkingSetPrivate`（平均 / 峰值） | 待测 | 待测 | 含 ONNX Runtime + PP-OCRv4 加载后 |
| 战斗中稳态 | `RSS` / `Private Commit` | 待测 | 待测 | — |
| 连续运行 30–60 分钟 | 内存漂移（起 → 终） | 待测 | 待测 | 排查缓存/泄漏 |
| 单次 OCR 推理触发 | 峰值 CPU / 内存增量 | 待测 | 待测 | 对比首次懒加载开销 |
