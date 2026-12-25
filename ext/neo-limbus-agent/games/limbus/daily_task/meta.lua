return {
    id = "daily_task",
    name = "日常一条龙",
    description = "按 AALC Daily_task_wrapper 执行经验本/纽本与领奖（次数由选项控制）",
    group = "日常",
    phase = "Limbus",
    options = {
        { key = "set_exp_count", label = "经验本次数", type = "number", default = "3" },
        { key = "set_thread_count", label = "纽本次数", type = "number", default = "3" },
    },
}
