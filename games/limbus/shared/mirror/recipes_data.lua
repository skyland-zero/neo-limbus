-- shared/mirror/recipes_data.lua
-- AUTO-GENERATED from games/limbus/tables/ego_gift_recipes.tsv by tools/gen_recipes_lua.zig.
-- Canonical Mirror Dungeon E.G.O Gift fusion recipes (including multi-variant recipes).

local util = require("shared.runtime.limbus_util")

local M = {}

local RECIPES = {
    { resultId = "9083", keyword = "keywordless", tier = 5, nameZh = "月之记忆", recipes = { { "9142", "9147", "9152" } } },
    { resultId = "9088", keyword = "burn", tier = 4, nameZh = "镇魂", recipes = { { "9003", "9053", "9157" }, { "9003", "9053", "9101", "9155" } } },
    { resultId = "9090", keyword = "bleed", tier = 4, nameZh = "血雾", recipes = { { "9042", "9089", "9161" }, { "9042", "9089", "9106", "9159" } } },
    { resultId = "9092", keyword = "tremor", tier = 4, nameZh = "震颤耦合", recipes = { { "9031", "9091", "9165" } } },
    { resultId = "9094", keyword = "rupture", tier = 4, nameZh = "恍惚镜", recipes = { { "9013", "9033", "9169" } } },
    { resultId = "9096", keyword = "sinking", tier = 4, nameZh = "黑色乐谱", recipes = { { "9059", "9074", "9174" } } },
    { resultId = "9098", keyword = "poise", tier = 4, nameZh = "福袋", recipes = { { "9056", "9097", "9179" }, { "9056", "9063", "9097", "9177" } } },
    { resultId = "9100", keyword = "charge", tier = 4, nameZh = "第一类永动机", recipes = { { "9069", "9099", "9182" } } },
    { resultId = "9157", keyword = "burn", tier = 3, nameZh = "烹饪秘诀书", recipes = { { "9101", "9155" } } },
    { resultId = "9158", keyword = "burn", tier = 4, nameZh = "盗来的火焰", recipes = { { "9071", "9087", "9156" } } },
    { resultId = "9161", keyword = "bleed", tier = 3, nameZh = "虔诚", recipes = { { "9106", "9159" } } },
    { resultId = "9162", keyword = "bleed", tier = 4, nameZh = "失血性休克", recipes = { { "9008", "9048", "9160" } } },
    { resultId = "9166", keyword = "tremor", tier = 3, nameZh = "震源", recipes = { { "9163", "9164" } } },
    { resultId = "9167", keyword = "tremor", tier = 4, nameZh = "无振八方钟", recipes = { { "9112", "9115", "9166" }, { "9112", "9115", "9163", "9164" } } },
    { resultId = "9170", keyword = "rupture", tier = 3, nameZh = "奇怪的石像", recipes = { { "9118", "9168" } } },
    { resultId = "9171", keyword = "rupture", tier = 4, nameZh = "破灭", recipes = { { "9023", "9064", "9170" }, { "9023", "9064", "9118", "9168" } } },
    { resultId = "9175", keyword = "sinking", tier = 3, nameZh = "浪景球", recipes = { { "9172", "9173" } } },
    { resultId = "9176", keyword = "sinking", tier = 4, nameZh = "袭来的浪潮", recipes = { { "9049", "9125", "9175" }, { "9049", "9125", "9172", "9173" } } },
    { resultId = "9179", keyword = "poise", tier = 3, nameZh = "追忆", recipes = { { "9063", "9177" } } },
    { resultId = "9180", keyword = "poise", tier = 4, nameZh = "桶装烈酒", recipes = { { "9073", "9127", "9178" } } },
    { resultId = "9183", keyword = "charge", tier = 3, nameZh = "绝缘子", recipes = { { "9132", "9181" } } },
    { resultId = "9184", keyword = "charge", tier = 4, nameZh = "第五类永动机", recipes = { { "9062", "9072", "9183" }, { "9062", "9072", "9132", "9181" } } },
    { resultId = "9212", keyword = "poise", tier = 4, nameZh = "万恶之终结", recipes = { { "9427", "9428" } } },
    { resultId = "9213", keyword = "bleed", tier = 4, nameZh = "微型摩天轮", recipes = { { "9192", "9205", "9440" } } },
    { resultId = "9216", keyword = "burn", tier = 4, nameZh = "制式服装-六协会", recipes = { { "9027", "9102", "9215" } } },
    { resultId = "9224", keyword = "bleed", tier = 4, nameZh = "杰作", recipes = { { "9039", "9222", "9223" } } },
    { resultId = "9235", keyword = "pierce", tier = 4, nameZh = "亡命之徒", recipes = { { "9233", "9234", "9145" } } },
    { resultId = "9239", keyword = "sinking", tier = 4, nameZh = "粉红花束", recipes = { { "9144", "9086", "9238" } } },
    { resultId = "9248", keyword = "rupture", tier = 4, nameZh = "山茶花、眼镜和送达的信", recipes = { { "9419", "9424" }, { "9419", "9119", "9423" } } },
    { resultId = "9249", keyword = "keywordless", tier = 4, nameZh = "小巧而精致的小提琴", recipes = { { "9706", "9707", "9431" } } },
    { resultId = "9263", keyword = "bleed", tier = 4, nameZh = "杰作：正在进化的跃动", recipes = { { "9260", "9262" } } },
    { resultId = "9264", keyword = "bleed", tier = 4, nameZh = "杰作：制成标本的野性", recipes = { { "9261", "9268" } } },
    { resultId = "9270", keyword = "blunt", tier = 4, nameZh = "幼·兄登场", recipes = { { "9109", "9206", "9269" } } },
    { resultId = "9272", keyword = "rupture", tier = 4, nameZh = "暗中行动", recipes = { { "9271", "9788", "9791" } } },
    { resultId = "9280", keyword = "slash", tier = 4, nameZh = "本国剑谱", recipes = { { "9193", "9716", "9279" } } },
    { resultId = "9301", keyword = "sinking", tier = 4, nameZh = "狂风呼啸的山丘", recipes = { { "9432", "9436" } } },
    { resultId = "9410", keyword = "sinking", tier = 4, nameZh = "霜冻足迹", recipes = { { "9408", "9409" } } },
    { resultId = "9416", keyword = "bleed", tier = 4, nameZh = "完全性", recipes = { { "9413", "9415" } } },
    { resultId = "9424", keyword = "rupture", tier = 4, nameZh = "未寄出的信", recipes = { { "9119", "9423" } } },
    { resultId = "9430", keyword = "poise", tier = 4, nameZh = "照亮前方的汽灯", recipes = { { "9066", "9429" } } },
    { resultId = "9434", keyword = "tremor", tier = 3, nameZh = "手镜", recipes = { { "9114", "9433" } } },
    { resultId = "9717", keyword = "slash", tier = 4, nameZh = "壮观", recipes = { { "9713", "9714" } } },
    { resultId = "9718", keyword = "slash", tier = 4, nameZh = "不动", recipes = { { "9713", "9715" } } },
    { resultId = "9728", keyword = "tremor", tier = 4, nameZh = "怀表：Type L", recipes = { { "9721", "9724" } } },
    { resultId = "9729", keyword = "tremor", tier = 4, nameZh = "怀表：Type E", recipes = { { "9721", "9725" } } },
    { resultId = "9730", keyword = "tremor", tier = 4, nameZh = "怀表：Type Y", recipes = { { "9722", "9724" } } },
    { resultId = "9731", keyword = "tremor", tier = 4, nameZh = "怀表：Type P", recipes = { { "9722", "9725" } } },
    { resultId = "9740", keyword = "charge", tier = 4, nameZh = "自动式关节", recipes = { { "9736", "9738" } } },
    { resultId = "9741", keyword = "charge", tier = 4, nameZh = "过度充能电池", recipes = { { "9736", "9739" } } },
    { resultId = "9742", keyword = "charge", tier = 4, nameZh = "永动伺服电机", recipes = { { "9737", "9738" } } },
    { resultId = "9743", keyword = "charge", tier = 4, nameZh = "心动力宝石", recipes = { { "9737", "9739" } } },
    { resultId = "9761", keyword = "tremor", tier = 3, nameZh = "影子怪物", recipes = { { "9759", "9760" } } },
    { resultId = "9764", keyword = "keywordless", tier = 4, nameZh = "礼物", recipes = { { "9762", "9763" } } },
    { resultId = "9765", keyword = "poise", tier = 4, nameZh = "快乐的毛绒玩偶", recipes = { { "9709", "9710", "9711" } } },
    { resultId = "9780", keyword = "keywordless", tier = 4, nameZh = "高危作战用装备", recipes = { { "9778", "9779" } } },
    { resultId = "9783", keyword = "bleed", tier = 4, nameZh = "绝景", recipes = { { "9714", "9782" } } },
    { resultId = "9784", keyword = "slash", tier = 4, nameZh = "琢磨", recipes = { { "9715", "9782" } } },
    { resultId = "9792", keyword = "blunt", tier = 4, nameZh = "永恒的缘分锁链", recipes = { { "9786", "9789" } } },
    { resultId = "9793", keyword = "rupture", tier = 4, nameZh = "漆字琉璃钿", recipes = { { "9787", "9790" } } },
    { resultId = "9825", keyword = "rupture", tier = 4, nameZh = "切磋琢磨", recipes = { { "9822", "9823", "9824" } } },
    { resultId = "9841", keyword = "charge", tier = 4, nameZh = "C型清扫人员装备套组", recipes = { { "9734", "9735", "9840" } } },
}
M.RECIPES = RECIPES

local BY_RESULT = {}
local BY_KEYWORD = {}
for _, rec in ipairs(RECIPES) do
    BY_RESULT[rec.resultId] = rec
    local list = BY_KEYWORD[rec.keyword]
    if list == nil then
        list = {}
        BY_KEYWORD[rec.keyword] = list
    end
    list[#list + 1] = rec
end
for _, list in pairs(BY_KEYWORD) do
    table.sort(list, function(a, b)
        if a.tier ~= b.tier then return a.tier > b.tier end
        return a.resultId < b.resultId
    end)
end

function M.get_recipe(result_id)
    if type(result_id) ~= "string" then return nil end
    return BY_RESULT[result_id]
end

function M.get_recipes_for_keyword(keyword)
    if type(keyword) ~= "string" then return {} end
    return BY_KEYWORD[string.lower(keyword)] or {}
end

util.register("shared.mirror.recipes_data", M)
return M
