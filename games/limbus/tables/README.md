# `games/limbus/tables` 目录说明

该目录存放人格、E.G.O 与罪人元数据 TSV 表，用于：
- 前端编队界面按罪人/关键字/罪孽/稀有度直接选择人格与 E.G.O；
- 本地生成与解码游戏内编队分享码（`team_code`）。

采用 TSV 而非大块源码常量的原因与 `neo-fgo` 相同：低频变更、启动解析轻量、便于差分审查。

## 文件清单

| 文件 | 用途 | 列 |
| --- | --- | --- |
| `sinners.tsv` | 12 名罪人基础表 | `id, key, name_zh, name_en, accent_hex` |
| `identities.tsv` | 全部可出战人格 | `id, sinner_id, id_mod, rarity, season, name_zh, title_zh, name_en, affinities, keywords, types, tags, image` |
| `egos.tsv` | 全部 E.G.O | `id, sinner_id, ego_mod, rank, affinity, season, name_zh, name_en, image` |

其中：
- `id_mod` / `ego_mod` 即游戏编队码中对应的 7-bit 索引（`10000 + sinner_id * 100 + id_mod` / `20000 + sinner_id * 100 + ego_mod`）。
- `image` 指向本地缓存目录 `games/limbus/assets/catalog/` 下的 256×256 WebP 头像卡面（该目录已加入 `.gitignore`，不入库）。

## 更新与抓取

```powershell
zig build fetch-catalog
zig build build-catalog-pack
zig build gen-ui-catalog
zig build gen-ui-presets
```

`build-catalog-pack` 会把 `games/limbus/assets/catalog/{sinners,identities,egos,icons}` 下的原始 `.webp`/`.png` 无损打包为单文件索引包 `games/limbus/assets/limbus_catalog.bin`（`NLCAT01`，不重编码、不降分辨率）。

`fetch-catalog` 可选参数（通过 `zig build fetch-catalog -- ...` 传入）：
- `--game-dir <Limbus Company 安装目录>`：显式指定游戏目录以读取 `LLC_zh-CN` 中文本地化名称；未传时自动探测常见 Steam 库路径。
- `--cn-dir <LLC_zh-CN 目录>`：直接指定中文本地化目录。
- `--workers 8`：并发下载线程数。
- `--force`：强制重新下载已缓存的图片。
- `--include-normal`：额外抓取未三破立绘头像 `*_normal_profile.webp`。
- `--tables-only`：仅重新生成 TSV 表，不下载图片。

数据与卡面来源：
- 结构化元数据与 256×256 WebP 头像卡面：`https://limbus-assets.eldritchtools.com`（`eldritchtools/limbus` 开源站点资源）。
- 中文人格/E.G.O 名称：本地游戏安装目录下的 `LLC_zh-CN` 本地化 JSON（缺失项自动回退英文名并记录在 `manifest.json` 的 `cn_fallback_*` 中）。
