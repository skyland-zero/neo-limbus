return {
    id = "infinite_battle",
    name = "自动战斗",
    description = "循环执行当前界面战斗，直至手动停止（AALC 工具箱无限战斗）",
    group = "工具",
    phase = "Limbus",
    options = {
        { key = "use_damage_p", label = "启用伤害 P", type = "bool", default = "false" },
        { key = "prioritize_skill_3", label = "优先三技能", type = "bool", default = "false" },
        { key = "avoid_skill_3", label = "避免三技能", type = "bool", default = "false" },
        { key = "defense", label = "全程守备", type = "bool", default = "false" },
        { key = "defense_on_turn1", label = "首回合守备", type = "bool", default = "false" },
        { key = "choice_event_handling", label = "自动处理事件选项", type = "bool", default = "true" },
    },
}
