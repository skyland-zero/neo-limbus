return {
    id = "enkephalin_assembly",
    name = "自动体力换饼",
    description = "循环监测脑啡肽并在达到 20 时自动合成模块，避免体力溢出（AALC 工具箱）",
    group = "工具",
    phase = "Limbus",
    options = {
        { key = "kill_game_enabled", label = "等待期间关闭游戏", type = "bool", default = "false" },
    },
}
