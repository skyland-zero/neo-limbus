return {
    id = "claim_rewards",
    name = "领取奖励",
    description = "领取通行证任务、通行证奖励与邮箱奖励（AALC to_get_reward）",
    group = "日常",
    phase = "Limbus",
    options = {
        { key = "claim_missions", label = "领取任务奖励", type = "bool", default = "true" },
        { key = "claim_rewards", label = "领取奖励", type = "bool", default = "true" },
        { key = "claim_mail", label = "领取邮件奖励", type = "bool", default = "true" },
    },
}
