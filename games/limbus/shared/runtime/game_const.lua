-- game_const.lua: game-wide static data shared across battle, mirror and other domains.
-- Pure data module (native Lua tables; no runtime dependencies).

local M = {}

-- 1-based index = system index + 1.
M.all_systems = {
    "burn", "bleed", "tremor", "rupture", "poise",
    "sinking", "charge", "slash", "pierce", "blunt",
}
M.observe_system = {
    "burn", "bleed", "tremor", "rupture", "sinking",
    "poise", "charge", "slash", "pierce", "blunt",
}

-- name -> 1-based index
M.all_systems_index = {}
for i, name in ipairs(M.all_systems) do M.all_systems_index[name] = i end
M.observe_system_index = {}
for i, name in ipairs(M.observe_system) do M.observe_system_index[name] = i end

M.all_sinners_name = {
    "YiSang",
    "Faust",
    "DonQuixote",
    "Ryoshu",
    "Meursault",
    "HongLu",
    "Heathcliff",
    "Ishmael",
    "Rodion",
    "Sinclair",
    "Outis",
    "Gregor",
}
M.all_sinners_name_zh = {
    "李箱",
    "浮士",
    "堂吉",
    "良秀",
    "默尔",
    "鸿璐",
    "希斯",
    "以实",
    "罗佳",
    "辛克",
    "提斯",
    "格里",
}
M.all_sinner = {
    ["YiSang"] = 1,
    ["Faust"] = 2,
    ["DonQuixote"] = 3,
    ["Ryoshu"] = 4,
    ["Meursault"] = 5,
    ["HongLu"] = 6,
    ["Heathcliff"] = 7,
    ["Ishmael"] = 8,
    ["Rodion"] = 9,
    ["Dante"] = 10,
    ["Sinclair"] = 11,
    ["Outis"] = 12,
    ["Gregor"] = 13,
}
M.system_cn_zh = {
    ["burn"] = "烧伤",
    ["bleed"] = "流血",
    ["tremor"] = "震颤",
    ["rupture"] = "破裂",
    ["poise"] = "呼吸",
    ["sinking"] = "沉沦",
    ["charge"] = "充能",
    ["slash"] = "斩击",
    ["pierce"] = "突刺",
    ["blunt"] = "打击",
}
-- Ordered sin colors: { b, g, r } matching engine BGRA layout.
M.sins = {
    { 0, 0, 254 },     -- wrath
    { 239, 197, 26 },  -- gloom
    { 49, 205, 251 },  -- sloth
    { 0, 108, 254 },   -- lust
    { 213, 75, 1 },    -- pride
    { 1, 228, 146 },   -- gluttony
    { 222, 1, 150 },   -- envy
}

return M
