return {
    id = "collection_scan",
    name = "识别已获取",
    description = "扫描罪人「全人格 / 全 E.G.O」列表，识别已拥有的人格与 E.G.O 并保存到本地收藏（供编队页标记与筛选）。",
    group = "工具",
    phase = "Limbus",
    options = {
        {
            key = "scope",
            label = "识别范围",
            type = "select",
            default = "both",
            choices = { "both", "identities", "egos" },
            choice_titles = { "人格 + E.G.O", "仅人格", "仅 E.G.O" },
        },
    },
}
