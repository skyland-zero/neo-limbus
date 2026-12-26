-- Constants and asset lists for Limbus Company automation.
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
    "Gregor"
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
    "格里"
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
    ["Gregor"] = 13
}
-- 1-based index = opening_items_select + 1.
M.start_gift = {
    { 1, 2, 3 },
    { 1, 3, 2 },
    { 2, 1, 3 },
    { 2, 3, 1 },
    { 3, 1, 2 },
    { 3, 2, 1 },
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
    ["blunt"] = "打击"
}
-- Ordered sin colors: { r, g, b }.
M.sins = {
    { 0, 0, 254 },     -- wrath
    { 239, 197, 26 },  -- gloom
    { 49, 205, 251 },  -- sloth
    { 0, 108, 254 },   -- lust
    { 213, 75, 1 },    -- pride
    { 1, 228, 146 },   -- gluttony
    { 222, 1, 150 },   -- envy
}
M.must_purchase = {"mirror/shop/must_purchase/carmilla.png", "mirror/shop/must_purchase/homeward.png", "mirror/shop/must_purchase/lithograph.png", "mirror/shop/must_purchase/phlebotomy_pack.png", "mirror/shop/must_purchase/piece_of_relationship.png"}
M.must_be_abandoned = {"mirror/shop/must_be_abandoned/leave0_fragment1.png", "mirror/shop/must_be_abandoned/leave0_fragment2.png", "mirror/shop/must_be_abandoned/leave0_fragment3.png", "mirror/shop/must_be_abandoned/leave0_fragment4.png", "mirror/shop/must_be_abandoned/leave0_fragment5.png", "mirror/shop/must_be_abandoned/leave0_fragment6.png", "mirror/shop/must_be_abandoned/leave0_fragment7.png", "mirror/shop/must_be_abandoned/leave1_1.png", "mirror/shop/must_be_abandoned/leave1_grand_welcome.png", "mirror/shop/must_be_abandoned/leave1_vestige3.png", "mirror/shop/must_be_abandoned/leave2_child_within_a_flask.png", "mirror/shop/must_be_abandoned/leave2_coffee_and_cranes.png", "mirror/shop/must_be_abandoned/leave2_gloden_urn.png", "mirror/shop/must_be_abandoned/leave2_oracle.png", "mirror/shop/must_be_abandoned/leave2_vestige2.png", "mirror/shop/must_be_abandoned/leave2_white_gossypium.png", "mirror/shop/must_be_abandoned/leave3_blue_zippo_lighter.png", "mirror/shop/must_be_abandoned/leave3_perversion.png", "mirror/shop/must_be_abandoned/leave3_vestige.png"}
M.fusion_result = {"mirror/shop/fusion_result/bleed_1.png", "mirror/shop/fusion_result/bleed_2.png", "mirror/shop/fusion_result/bleed_3.png", "mirror/shop/fusion_result/bleed_hard_1.png", "mirror/shop/fusion_result/bleed_hard_2.png", "mirror/shop/fusion_result/bleed_hard_3.png", "mirror/shop/fusion_result/burn_1.png", "mirror/shop/fusion_result/burn_2.png", "mirror/shop/fusion_result/burn_hard_1.png", "mirror/shop/fusion_result/burn_hard_2.png", "mirror/shop/fusion_result/charge_1.png", "mirror/shop/fusion_result/charge_2.png", "mirror/shop/fusion_result/charge_hard_1.png", "mirror/shop/fusion_result/poise_1.png", "mirror/shop/fusion_result/poise_2.png", "mirror/shop/fusion_result/poise_3.png", "mirror/shop/fusion_result/poise_4.png", "mirror/shop/fusion_result/poise_hard_1.png", "mirror/shop/fusion_result/rupture_1.png", "mirror/shop/fusion_result/rupture_2.png", "mirror/shop/fusion_result/rupture_hard_1.png", "mirror/shop/fusion_result/rupture_hard_2.png", "mirror/shop/fusion_result/rupture_hard_3.png", "mirror/shop/fusion_result/sinking_1.png", "mirror/shop/fusion_result/sinking_2.png", "mirror/shop/fusion_result/sinking_3.png", "mirror/shop/fusion_result/sinking_hard_1.png", "mirror/shop/fusion_result/tremor_1.png", "mirror/shop/fusion_result/tremor_2.png", "mirror/shop/fusion_result/tremor_3.png", "mirror/shop/fusion_result/tremor_hard_1.png"}

return M
