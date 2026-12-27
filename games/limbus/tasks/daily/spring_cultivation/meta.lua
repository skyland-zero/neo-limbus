return {
    id = "spring_cultivation",
    name = "切磋琢春养成 (8.5-4)",
    description = "内置 19 组罪人课程连携攻略与状态休息阈值，自动推进 30 日养成并处理剧情跳过与考核战斗",
    group = "日常",
    phase = "Limbus",
    options = {
        {
            key = "strategy_mode",
            label = "养成策略",
            type = "select",
            default = "balanced_900",
            choices = { "balanced_900", "combo_collect", "fast_clear" },
        },
        { key = "team_number", label = "考核出战编队", type = "number", default = "1" },
        { key = "skip_story", label = "自动跳过剧情", type = "bool", default = "true" },
        { key = "use_damage_p", label = "使用伤害P（默认胜率P）", type = "bool", default = "false", advanced = true },
        { key = "max_minutes", label = "最长运行时长（分钟）", type = "number", default = "20", advanced = true },
    },
}
