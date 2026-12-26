return {
    id = "enkephalin",
    name = "合成体力",
    description = "自动将体力模块/狂气合成为脑啡肽（次数由 set_lunacy_to_enkephalin 控制）",
    group = "日常",
    phase = "Limbus",
    options = {
        { key = "set_lunacy_to_enkephalin", label = "狂气兑换次数", type = "number", default = "0" },
    },
}
