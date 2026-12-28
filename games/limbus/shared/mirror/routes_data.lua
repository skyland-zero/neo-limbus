-- shared/mirror/routes_data.lua
-- AUTO-GENERATED from games/limbus/tables/mirror_routes.json by tools/gen_routes_lua.zig.
-- Flat read-only route definitions so all 14 mirror routes work inside bundled Lua tasks.

local util = require("shared.runtime.limbus_util")

local M = {}

local ROUTES = {
    default = {
        routeId = "default",
        floorCounts = { 5, 15 },
        floorThemePacks = {},
        targetGifts = {},
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "balanced",
            ignoreShop = { 0, 0, 0, 0, 0 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = false,
            doNotHeal = false,
            onlySystemFuse = false,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 1,
        },
    },
    haute_couture_charge_tremor_route = {
        routeId = "haute_couture_charge_tremor_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "automated", "自动", "unloving", "无慈悲" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 3,
                packs = { "bullet", "句点", "certain", "某个世界" },
            },
            {
                startFloor = 4,
                endFloor = 4,
                packs = { "Hatred", "憎恶与绝望", "bullet", "句点" },
            },
            {
                startFloor = 5,
                endFloor = 5,
                packs = { "line2", "2号线", "miracle", "第20区的奇迹" },
            },
            {
                startFloor = 6,
                endFloor = 10,
                packs = { "time", "时间杀人", "体检", "line2", "2号线", "miracle", "第20区的奇迹", "Text", "教材" },
            },
            {
                startFloor = 11,
                endFloor = 15,
                packs = {
                    "WARP",
                    "warp",
                    "快车",
                    "mowe",
                    "time",
                    "时间杀人",
                    "line3",
                    "3号线",
                    "line1",
                    "1号线",
                    "Text",
                    "教材",
                },
            },
        },
        targetGifts = {
            {
                id = "downpour",
                nameZh = "暴雨",
                nameEn = "Downpour",
                startFloor = 1,
                endFloor = 15,
                priority = 1,
                protected = true,
                required = false,
            },
            {
                id = "thrill",
                nameZh = "快感",
                nameEn = "Thrill",
                startFloor = 1,
                endFloor = 15,
                priority = 5,
                protected = true,
                required = false,
            },
            {
                id = "coupled_oscillation",
                nameZh = "震颤耦合",
                nameEn = "Coupled Oscillation",
                startFloor = 1,
                endFloor = 15,
                priority = 10,
                protected = true,
                required = false,
            },
            {
                id = "perpetual_motion_i",
                nameZh = "第一类永动机",
                nameEn = "Perpetual Motion Machine I",
                startFloor = 1,
                endFloor = 15,
                priority = 15,
                protected = true,
                required = false,
            },
            {
                id = "perpetual_motion_v",
                nameZh = "第五类永动机",
                nameEn = "Perpetual Motion Machine V",
                startFloor = 1,
                endFloor = 15,
                priority = 20,
                protected = true,
                required = false,
            },
            {
                id = "charge_type_gloves",
                nameZh = "充能用手套",
                nameEn = "Charge-type Gloves",
                startFloor = 1,
                endFloor = 15,
                priority = 25,
                protected = true,
                required = false,
            },
            {
                id = "darkflame_smoking_pipe",
                nameZh = "暗焰烟斗",
                nameEn = "Darkflame Smoking Pipe",
                startFloor = 3,
                endFloor = 15,
                priority = 30,
                protected = true,
                required = false,
            },
            {
                id = "gear_shrapnel",
                nameZh = "齿轮碎片",
                nameEn = "Gear Shrapnel",
                startFloor = 3,
                endFloor = 15,
                priority = 35,
                protected = true,
                required = false,
            },
            {
                id = "chicken_sauce",
                nameZh = "鸡酱",
                nameEn = "Chicken Sauce",
                startFloor = 2,
                endFloor = 15,
                priority = 40,
                protected = true,
                required = false,
            },
            {
                id = "camellia_branch",
                nameZh = "山茶花枝",
                nameEn = "Camellia Branch",
                startFloor = 1,
                endFloor = 15,
                priority = 45,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = true,
            targetOrder = 2,
            mode = 3,
        },
        shopDefaults = {
            shopStrategy = "balanced",
            ignoreShop = { 0, 0, 0, 0, 0 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = false,
            onlySystemFuse = true,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 2,
        },
    },
    hos_ryoshu_solo_normal_route = {
        routeId = "hos_ryoshu_solo_normal_route",
        floorCounts = { 5 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 5,
                packs = {
                    "chick",
                    "地狱鸡",
                    "certain",
                    "某个世界",
                    "automated",
                    "自动",
                    "gambl",
                    "赌徒",
                    "forgot",
                    "遗忘",
                    "bullet",
                    "句点",
                    "miracle",
                    "区的奇",
                },
            },
        },
        targetGifts = {
            {
                id = "stone_tomb",
                nameZh = "石冢",
                nameEn = "Stone Tomb",
                startFloor = 1,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "skip_shop",
            ignoreShop = { 1, 1, 1, 1, 1 },
            doNotBuy = true,
            doNotFuse = true,
            doNotEnhance = true,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = false,
            maxKeywordRefresh = 0,
            maxNormalRefresh = 0,
        },
    },
    spiderweb_family_normal_farm_route = {
        routeId = "spiderweb_family_normal_farm_route",
        floorCounts = { 5 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "unloving", "无慈悲", "无法去爱", "automated", "自动", "dregs", "宅邸" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "chick", "地狱鸡", "Hell's Chicken" },
            },
            {
                startFloor = 3,
                endFloor = 3,
                packs = { "certain", "某个世界", "bones", "骨断", "肉斩骨断", "degraded", "堕落的忧郁", "addict", "沉迷的色欲" },
            },
            {
                startFloor = 4,
                endFloor = 4,
                packs = { "Hatred", "绝望", "憎恶与绝望", "certain", "某个世界", "bones", "骨断", "degraded", "addict" },
            },
            {
                startFloor = 5,
                endFloor = 5,
                packs = { "line", "号线", "2号线", "Line 2", "4号线", "Line 4" },
            },
        },
        targetGifts = {
            {
                id = "clear_mirror_calm_water",
                nameZh = "明镜止水",
                nameEn = "Clear Mirror, Calm Water",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "broken_greatsword",
                nameZh = "破碎的巨剑",
                nameEn = "Broken Greatsword",
                startFloor = 3,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = false,
            },
            {
                id = "sundered_memory",
                nameZh = "切开的记忆",
                nameEn = "Sundered Memory",
                startFloor = 3,
                endFloor = 5,
                priority = 20,
                protected = true,
                required = false,
            },
            {
                id = "artistic_sense",
                nameZh = "美感",
                nameEn = "Artistic Sense",
                startFloor = 3,
                endFloor = 5,
                priority = 30,
                protected = true,
                required = false,
            },
            {
                id = "nebulizer",
                nameZh = "雾化吸入器",
                nameEn = "Nebulizer",
                startFloor = 1,
                endFloor = 5,
                priority = 40,
                protected = false,
                required = false,
            },
            {
                id = "four_leaf_clover",
                nameZh = "四叶草",
                nameEn = "Four-leaf Clover",
                startFloor = 1,
                endFloor = 5,
                priority = 50,
                protected = false,
                required = false,
            },
            {
                id = "endorphin_kit",
                nameZh = "泄露的脑啡肽",
                nameEn = "Endorphin Kit",
                startFloor = 1,
                endFloor = 5,
                priority = 60,
                protected = false,
                required = false,
            },
            {
                id = "darkflame_smoking_pipe",
                nameZh = "暗焰烟斗",
                nameEn = "Darkflame Smoking Pipe",
                startFloor = 1,
                endFloor = 5,
                priority = 70,
                protected = true,
                required = false,
            },
            {
                id = "bloody_gadget",
                nameZh = "鲜血装饰",
                nameEn = "Bloody Gadget",
                startFloor = 1,
                endFloor = 5,
                priority = 80,
                protected = true,
                required = false,
            },
            {
                id = "rusty_commemorative_coin",
                nameZh = "锈蚀的纪念币",
                nameEn = "Rusty Commemorative Coin",
                startFloor = 1,
                endFloor = 5,
                priority = 90,
                protected = true,
                required = false,
            },
            {
                id = "stone_tomb",
                nameZh = "石冢",
                nameEn = "Stone Tomb",
                startFloor = 1,
                endFloor = 2,
                priority = 100,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = true,
            targetOrder = 0,
            mode = 3,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 1, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 0,
            maxNormalRefresh = 1,
        },
    },
    hos_ryoshu_solo_route = {
        routeId = "hos_ryoshu_solo_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "The Unloving", "无法去爱", "无慈悲", "unloving" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "Hell's Chicken", "地狱鸡", "chick" },
            },
            {
                startFloor = 3,
                endFloor = 3,
                packs = { "Falling Flowers", "落花", "flowers", "A Certain World", "某个世界", "certain" },
            },
            {
                startFloor = 4,
                endFloor = 4,
                packs = { "Full-Stopped by a Bullet", "由子弹画下的句点", "句点", "bullet" },
            },
            {
                startFloor = 5,
                endFloor = 5,
                packs = { "The Unchanging", "无改变", "unchanging" },
            },
            {
                startFloor = 6,
                endFloor = 10,
                packs = { "Line 2", "2号线", "Line 1", "1号线", "miracle", "第20区的奇迹", "time", "时间杀人", "Text", "教材" },
            },
            {
                startFloor = 11,
                endFloor = 15,
                packs = { "codepurple", "紫色编码", "Line 3", "3号线", "Line 5", "5号线", "仲春之夜", "Text", "教材" },
            },
        },
        targetGifts = {
            {
                id = "sharp_needle_and_thread",
                nameZh = "锐利的针与线",
                nameEn = "Sharp Needle & Thread",
                startFloor = 1,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = true,
            },
            {
                id = "hoarfrost_footprint",
                nameZh = "霜冻足迹",
                nameEn = "Hoarfrost Footprint",
                startFloor = 1,
                endFloor = 5,
                priority = 20,
                protected = true,
                required = false,
            },
            {
                id = "gear_shrapnel",
                nameZh = "齿轮碎片",
                nameEn = "Gear Shrapnel",
                startFloor = 4,
                endFloor = 5,
                priority = 30,
                protected = true,
                required = false,
            },
            {
                id = "darkflame_smoking_pipe",
                nameZh = "暗焰烟斗",
                nameEn = "Darkflame Smoking Pipe",
                startFloor = 4,
                endFloor = 5,
                priority = 35,
                protected = true,
                required = false,
            },
            {
                id = "bridle",
                nameZh = "马勒",
                nameEn = "Bridle",
                startFloor = 6,
                endFloor = 10,
                priority = 40,
                protected = true,
                required = true,
            },
            {
                id = "piece_of_relationship",
                nameZh = "关系的一部分",
                nameEn = "Piece of Relationship",
                startFloor = 6,
                endFloor = 10,
                priority = 50,
                protected = true,
                required = false,
            },
            {
                id = "lunar_memory",
                nameZh = "月之记忆",
                nameEn = "Lunar Memory",
                startFloor = 6,
                endFloor = 10,
                priority = 60,
                protected = true,
                required = false,
            },
            {
                id = "mid_range_k_corp_ampule",
                nameZh = "中程 K 公司安瓿",
                nameEn = "Mid-range K Corp. Ampule",
                startFloor = 11,
                endFloor = 15,
                priority = 70,
                protected = true,
                required = true,
            },
        },
        fusionRecipes = {
            {
                resultId = "hoarfrost_footprint",
                resultNameZh = "霜冻足迹",
                materials = { "闹鬼的鞋", "冰封的哀嚎" },
                startFloor = 1,
                endFloor = 5,
                keyword = "sinking",
                skipIfPseudoSolo = false,
            },
            {
                resultId = "unmailed_letter",
                resultNameZh = "未寄出的信",
                materials = { "破旧的雨伞", "破碎的眼镜" },
                startFloor = 5,
                endFloor = 15,
                keyword = "rupture",
                skipIfPseudoSolo = false,
            },
            {
                resultId = "spicebush_glasses_mailed_letter",
                resultNameZh = "香料灌木、眼镜与寄出的信",
                materials = { "香料灌木枝", "破碎的眼镜", "未寄出的信" },
                startFloor = 5,
                endFloor = 15,
                keyword = "rupture",
                skipIfPseudoSolo = true,
            },
        },
        skillReplacement = {
            enabled = true,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 0, 0 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = false,
            maxKeywordRefresh = 2,
            maxNormalRefresh = 3,
        },
    },
    fullstop_pierce_route = {
        routeId = "fullstop_pierce_route",
        floorCounts = { 5 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "unloving", "无慈悲", "无法去爱" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 4,
                packs = { "bullet", "句点", "由子弹画下的句点", "certain", "某个世界" },
            },
            {
                startFloor = 5,
                endFloor = 5,
                packs = { "line2", "2号线", "unchanging", "无改变" },
            },
        },
        targetGifts = {
            {
                id = "gear_shrapnel",
                nameZh = "齿轮碎片",
                nameEn = "Gear Shrapnel",
                startFloor = 3,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = false,
            },
            {
                id = "close_combat_textbook",
                nameZh = "近身格斗术教材",
                nameEn = "Close Combat Textbook",
                startFloor = 3,
                endFloor = 5,
                priority = 15,
                protected = true,
                required = false,
            },
            {
                id = "darkflame_smoking_pipe",
                nameZh = "暗焰烟斗",
                nameEn = "Darkflame Smoking Pipe",
                startFloor = 3,
                endFloor = 5,
                priority = 20,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "balanced",
            ignoreShop = { 0, 0, 0, 1, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 1,
        },
    },
    burn_glimpse_route = {
        routeId = "burn_glimpse_route",
        floorCounts = { 5 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "unloving", "无慈悲", "无归属者" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "chick", "地狱鸡", "Hell's Chicken" },
            },
            {
                startFloor = 3,
                endFloor = 4,
                packs = { "certain", "某个世界", "addict", "沉迷的色欲", "Hatred", "憎恶与绝望" },
            },
            {
                startFloor = 5,
                endFloor = 5,
                packs = { "line2", "2号线", "line4", "4号线" },
            },
        },
        targetGifts = {
            {
                id = "glimpse_of_flames",
                nameZh = "炎鳞",
                nameEn = "Glimpse of Flames",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "requiem_burn",
                nameZh = "镇魂",
                nameEn = "Soothe the Dead",
                startFloor = 1,
                endFloor = 5,
                priority = 5,
                protected = true,
                required = false,
            },
            {
                id = "dust_to_dust",
                nameZh = "尘归尘",
                nameEn = "Dust to Dust",
                startFloor = 1,
                endFloor = 5,
                priority = 15,
                protected = true,
                required = false,
            },
            {
                id = "ashes_to_ashes",
                nameZh = "土归土",
                nameEn = "Ashes to Ashes",
                startFloor = 1,
                endFloor = 5,
                priority = 20,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {
            {
                resultId = "soothe_the_dead",
                resultNameZh = "镇魂",
                materials = { "尘归尘", "土归土" },
                startFloor = 2,
                endFloor = 5,
                keyword = "burn",
                skipIfPseudoSolo = false,
            },
        },
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 1, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 2,
            maxNormalRefresh = 2,
        },
    },
    bloodfiend_bleed_route = {
        routeId = "bloodfiend_bleed_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 2,
                packs = { "unloving", "无慈悲", "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 5,
                packs = { "曼却领", "游行", "梦之终焉", "快车", "WARP", "mowe" },
            },
        },
        targetGifts = {
            {
                id = "bloody_mist",
                nameZh = "血雾",
                nameEn = "Bloody Mist",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "smokes_and_wires",
                nameZh = "烟霾与铁丝网",
                nameEn = "Smokes and Wires",
                startFloor = 1,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = false,
            },
            {
                id = "white_gossypium",
                nameZh = "白棉花",
                nameEn = "White Gossypium",
                startFloor = 1,
                endFloor = 5,
                priority = 40,
                protected = false,
                required = false,
            },
        },
        fusionRecipes = {
            {
                resultId = "bloody_mist",
                resultNameZh = "血雾",
                materials = { "烟霾与铁丝网", "生锈的嘴套" },
                startFloor = 1,
                endFloor = 5,
                keyword = "bleed",
                skipIfPseudoSolo = false,
            },
        },
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 0, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 2,
            maxNormalRefresh = 2,
        },
    },
    heishou_poise_rupture_route = {
        routeId = "heishou_poise_rupture_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "unloving", "无慈悲", "无法去爱" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 3,
                packs = { "bullet", "句点", "由子弹画下的句点" },
            },
            {
                startFloor = 4,
                endFloor = 5,
                packs = { "miracle", "第20区的奇迹", "sweep", "深夜清扫", "defined", "定义为恶" },
            },
        },
        targetGifts = {
            {
                id = "chicken_breast",
                nameZh = "干巴柴涩鸡胸肉",
                nameEn = "Dry-to-the-Bone Breast",
                startFloor = 2,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "clear_mirror_calm_water",
                nameZh = "明镜止水",
                nameEn = "Clear Mirror, Calm Water",
                startFloor = 1,
                endFloor = 5,
                priority = 5,
                protected = true,
                required = false,
            },
            {
                id = "thunderbranch",
                nameZh = "雷击木",
                nameEn = "Thunderbranch",
                startFloor = 1,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = false,
            },
            {
                id = "thrill",
                nameZh = "快感",
                nameEn = "Thrill",
                startFloor = 1,
                endFloor = 5,
                priority = 12,
                protected = true,
                required = false,
            },
            {
                id = "gear_shrapnel",
                nameZh = "齿轮碎片",
                nameEn = "Gear Shrapnel",
                startFloor = 3,
                endFloor = 5,
                priority = 20,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 0, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 2,
        },
    },
    rupture_thrill_route = {
        routeId = "rupture_thrill_route",
        floorCounts = { 5 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "unloving", "无慈悲", "无归属者" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 3,
                packs = { "Hatred", "憎恶与绝望" },
            },
            {
                startFloor = 4,
                endFloor = 5,
                packs = { "line2", "2号线", "line", "号线" },
            },
        },
        targetGifts = {
            {
                id = "thrill",
                nameZh = "快感",
                nameEn = "Thrill",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "ebony_brooch",
                nameZh = "黑檀胸针",
                nameEn = "Ebony Brooch",
                startFloor = 1,
                endFloor = 5,
                priority = 5,
                protected = true,
                required = true,
            },
            {
                id = "chicken_breast",
                nameZh = "干巴柴涩鸡胸肉",
                nameEn = "Dry-to-the-Bone Breast",
                startFloor = 2,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = false,
            },
            {
                id = "thunderbranch",
                nameZh = "雷击木",
                nameEn = "Thunderbranch",
                startFloor = 1,
                endFloor = 5,
                priority = 15,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 1, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 2,
            maxNormalRefresh = 2,
        },
    },
    blade_lineage_poise_route = {
        routeId = "blade_lineage_poise_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 2,
                packs = { "unloving", "无慈悲", "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 5,
                packs = { "bones", "肉斩骨断", "mnestic", "经验记忆", "sweep", "深夜清扫", "bullet", "句点" },
            },
        },
        targetGifts = {
            {
                id = "lucky_pouch",
                nameZh = "福袋",
                nameEn = "Lucky Pouch",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "clear_mirror_calm_water",
                nameZh = "明镜止水",
                nameEn = "Clear Mirror, Calm Water",
                startFloor = 1,
                endFloor = 5,
                priority = 5,
                protected = true,
                required = false,
            },
            {
                id = "native_sword_manual",
                nameZh = "本国剑谱",
                nameEn = "Cultivation / Sword Manual",
                startFloor = 3,
                endFloor = 5,
                priority = 10,
                protected = true,
                required = false,
            },
            {
                id = "broken_greatsword",
                nameZh = "破碎的巨剑",
                nameEn = "Broken Greatsword",
                startFloor = 3,
                endFloor = 5,
                priority = 15,
                protected = true,
                required = false,
            },
            {
                id = "sundered_memory",
                nameZh = "切开的记忆",
                nameEn = "Sundered Memory",
                startFloor = 3,
                endFloor = 5,
                priority = 20,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = true,
            targetOrder = 0,
            mode = 3,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 0, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 2,
        },
    },
    charge_warp_route = {
        routeId = "charge_warp_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 2,
                packs = { "unloving", "无慈悲", "automated", "自动", "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 5,
                packs = { "WARP", "快车", "mowe", "Hatred", "憎恶与绝望" },
            },
        },
        targetGifts = {
            {
                id = "perpetual_motion_v",
                nameZh = "第五类永动机",
                nameEn = "Perpetual Motion Machine",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "balanced",
            ignoreShop = { 0, 0, 0, 0, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = false,
            onlySystemFuse = true,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 1,
        },
    },
    tremor_downpour_route = {
        routeId = "tremor_downpour_route",
        floorCounts = { 5 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 2,
                packs = { "unloving", "无慈悲", "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 5,
                packs = { "time", "时间杀人", "certain", "某个世界", "line2", "2号线" },
            },
        },
        targetGifts = {
            {
                id = "downpour",
                nameZh = "暴雨",
                nameEn = "Downpour",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "thrill",
                nameZh = "快感",
                nameEn = "Thrill",
                startFloor = 1,
                endFloor = 5,
                priority = 5,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 1, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = true,
            onlySystemFuse = true,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 2,
        },
    },
    sinking_frost_route = {
        routeId = "sinking_frost_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 2,
                packs = { "unloving", "无慈悲", "automated", "自动", "dregs", "宅邸" },
            },
            {
                startFloor = 3,
                endFloor = 5,
                packs = { "Hatred", "憎恶与绝望", "宅邸", "dregs" },
            },
        },
        targetGifts = {
            {
                id = "hoarfrost_footprint",
                nameZh = "霜冻足迹",
                nameEn = "Hoarfrost Footprint",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = true,
            },
            {
                id = "artistic_sense",
                nameZh = "美感",
                nameEn = "Artistic Sense",
                startFloor = 2,
                endFloor = 5,
                priority = 15,
                protected = true,
                required = false,
            },
            {
                id = "manor_music_box",
                nameZh = "宅邸模型八音盒",
                nameEn = "Music Box",
                startFloor = 1,
                endFloor = 5,
                priority = 20,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {
            {
                resultId = "hoarfrost_footprint",
                resultNameZh = "霜冻足迹",
                materials = { "闹鬼的鞋", "冰封的哀嚎" },
                startFloor = 1,
                endFloor = 5,
                keyword = "sinking",
                skipIfPseudoSolo = false,
            },
        },
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "aggressive_fuse",
            ignoreShop = { 0, 0, 0, 0, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = false,
            onlySystemFuse = true,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 1,
        },
    },
    despair_solo_route = {
        routeId = "despair_solo_route",
        floorCounts = { 5, 15 },
        floorThemePacks = {
            {
                startFloor = 1,
                endFloor = 1,
                packs = { "unloving", "无慈悲" },
            },
            {
                startFloor = 2,
                endFloor = 2,
                packs = { "chick", "地狱鸡" },
            },
            {
                startFloor = 3,
                endFloor = 5,
                packs = { "Hatred", "憎恶与绝望", "dregs", "宅邸" },
            },
        },
        targetGifts = {
            {
                id = "grey_constellation",
                nameZh = "灰色星座的加护",
                nameEn = "Blessing of Grey Constellation",
                startFloor = 1,
                endFloor = 5,
                priority = 1,
                protected = true,
                required = false,
            },
            {
                id = "manor_music_box",
                nameZh = "宅邸模型八音盒",
                nameEn = "Music Box",
                startFloor = 1,
                endFloor = 5,
                priority = 5,
                protected = true,
                required = false,
            },
        },
        fusionRecipes = {},
        skillReplacement = {
            enabled = false,
            targetOrder = 0,
            mode = 0,
        },
        shopDefaults = {
            shopStrategy = "balanced",
            ignoreShop = { 0, 0, 0, 0, 1 },
            doNotBuy = false,
            doNotFuse = false,
            doNotEnhance = false,
            doNotSell = true,
            doNotHeal = false,
            onlySystemFuse = false,
            maxKeywordRefresh = 1,
            maxNormalRefresh = 1,
        },
    },
}
M.ROUTES = ROUTES

function M.get_route(route_id)
    if type(route_id) ~= "string" or route_id == "" then return nil end
    return ROUTES[route_id]
end

function M.get_floor_packs(route_id, floor)
    local r = M.get_route(route_id)
    if not r or type(r.floorThemePacks) ~= "table" then return {} end
    local fl = tonumber(floor) or 1
    if fl < 1 then fl = 1 end
    local out = {}
    local seen = {}
    for _, seg in ipairs(r.floorThemePacks) do
        local s = tonumber(seg.startFloor) or 1
        local e = tonumber(seg.endFloor) or 99
        if fl >= s and fl <= e and type(seg.packs) == "table" then
            for _, p in ipairs(seg.packs) do
                if type(p) == "string" and p ~= "" and not seen[p] then
                    seen[p] = true
                    out[#out + 1] = p
                end
            end
        end
    end
    return out
end

function M.get_protected_gifts(route_id, floor)
    local r = M.get_route(route_id)
    if not r or type(r.targetGifts) ~= "table" then return {} end
    local fl = tonumber(floor) or 1
    if fl < 1 then fl = 1 end
    local out = {}
    for _, g in ipairs(r.targetGifts) do
        local s = tonumber(g.startFloor) or 1
        local e = tonumber(g.endFloor) or 99
        if g.protected == true and fl >= s and fl <= e then
            out[#out + 1] = g
        end
    end
    return out
end

function M.get_target_gifts(route_id, floor)
    local r = M.get_route(route_id)
    if not r or type(r.targetGifts) ~= "table" then return {} end
    local fl = tonumber(floor) or 1
    if fl < 1 then fl = 1 end
    local out = {}
    for _, g in ipairs(r.targetGifts) do
        local s = tonumber(g.startFloor) or 1
        local e = tonumber(g.endFloor) or 99
        if fl >= s and fl <= e then
            out[#out + 1] = g
        end
    end
    table.sort(out, function(a, b)
        return (tonumber(a.priority) or 999) < (tonumber(b.priority) or 999)
    end)
    return out
end

function M.get_active_fusion_recipes(route_id, floor)
    local r = M.get_route(route_id)
    if not r or type(r.fusionRecipes) ~= "table" then return {} end
    local fl = tonumber(floor) or 1
    if fl < 1 then fl = 1 end
    local out = {}
    for _, rec in ipairs(r.fusionRecipes) do
        local s = tonumber(rec.startFloor) or 1
        local e = tonumber(rec.endFloor) or 99
        if fl >= s and fl <= e then
            out[#out + 1] = rec
        end
    end
    return out
end

util.register("shared.mirror.routes_data", M)
return M
