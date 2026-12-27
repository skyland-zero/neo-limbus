return {
    id = "event_exchange",
    name = "活动奖励兑换",
    description = "扫描当前活动奖励兑换商店，按优先级自动兑换（默认保留代币优先攒福利人格，可设 dry_run 仅预览计划）",
    group = "日常",
    phase = "Limbus",
    options = {
        {
            key = "priority_mode",
            label = "兑换优先级",
            type = "select",
            default = "practical",
            choices = { "practical", "cosmetics_first", "resources_only", "all_max" },
        },
        { key = "reserve_for_welfare", label = "攒币优先换福利人格/E.G.O", type = "bool", default = "true" },
        { key = "skip_cosmetics", label = "跳过名片/横幅/装饰", type = "bool", default = "true" },
        { key = "reserve_currency", label = "保底预留代币", type = "number", default = "0" },
        { key = "max_scroll_pages", label = "最大翻页扫描数", type = "number", default = "3", advanced = true },
        { key = "dry_run", label = "仅预览计划不兑换", type = "bool", default = "false", advanced = true },
    },
}
