return {
    id = "mirror_dungeon",
    name = "镜牢 (Mirror Dungeon)",
    description = "自动镜牢（次数/困难模式/存档奖励遵循 AALC 配置）",
    group = "镜牢",
    phase = "Limbus",
    options = {
        { key = "set_mirror_count", label = "镜牢次数", type = "number", default = "1" },
        { key = "hard_mirror", label = "困难镜牢", type = "bool", default = "false" },
        { key = "infinite_dungeons", label = "无限镜牢", type = "bool", default = "false" },
    },
}
