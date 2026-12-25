return {
    id = "claim_rewards",
    name = "领取奖励",
    description = "领取通行证任务奖励（mail 奖励可使用 AALC get_mail_prize 扩展）",
    group = "日常",
    phase = "Limbus",
    options = {
        { key = "claim_missions", label = "领取任务奖励", type = "bool", default = "true" },
        { key = "claim_rewards", label = "领取奖励", type = "bool", default = "true" },
    },
}
