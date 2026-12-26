-- Constants and asset lists for Limbus Company mirror dungeon automation.
-- Shared game-wide constants live in shared/runtime/game_const.lua and are
-- re-exported here for convenience inside the mirror domain.
local game_const = require("shared.runtime.game_const")

local M = {}

M.all_systems = game_const.all_systems
M.observe_system = game_const.observe_system
M.all_systems_index = game_const.all_systems_index
M.observe_system_index = game_const.observe_system_index
M.all_sinners_name = game_const.all_sinners_name
M.all_sinners_name_zh = game_const.all_sinners_name_zh
M.all_sinner = game_const.all_sinner
M.system_cn_zh = game_const.system_cn_zh
M.sins = game_const.sins

-- 1-based index = opening_items_select + 1.
M.start_gift = {
    { 1, 2, 3 },
    { 1, 3, 2 },
    { 2, 1, 3 },
    { 2, 3, 1 },
    { 3, 1, 2 },
    { 3, 2, 1 },
}
M.must_purchase = {"mirror/shop/must_purchase/carmilla.png", "mirror/shop/must_purchase/homeward.png", "mirror/shop/must_purchase/lithograph.png", "mirror/shop/must_purchase/phlebotomy_pack.png", "mirror/shop/must_purchase/piece_of_relationship.png"}
M.must_be_abandoned = {"mirror/shop/must_be_abandoned/leave0_fragment1.png", "mirror/shop/must_be_abandoned/leave0_fragment2.png", "mirror/shop/must_be_abandoned/leave0_fragment3.png", "mirror/shop/must_be_abandoned/leave0_fragment4.png", "mirror/shop/must_be_abandoned/leave0_fragment5.png", "mirror/shop/must_be_abandoned/leave0_fragment6.png", "mirror/shop/must_be_abandoned/leave0_fragment7.png", "mirror/shop/must_be_abandoned/leave1_1.png", "mirror/shop/must_be_abandoned/leave1_grand_welcome.png", "mirror/shop/must_be_abandoned/leave1_vestige3.png", "mirror/shop/must_be_abandoned/leave2_child_within_a_flask.png", "mirror/shop/must_be_abandoned/leave2_coffee_and_cranes.png", "mirror/shop/must_be_abandoned/leave2_gloden_urn.png", "mirror/shop/must_be_abandoned/leave2_oracle.png", "mirror/shop/must_be_abandoned/leave2_vestige2.png", "mirror/shop/must_be_abandoned/leave2_white_gossypium.png", "mirror/shop/must_be_abandoned/leave3_blue_zippo_lighter.png", "mirror/shop/must_be_abandoned/leave3_perversion.png", "mirror/shop/must_be_abandoned/leave3_vestige.png"}
M.fusion_result = {"mirror/shop/fusion_result/bleed_1.png", "mirror/shop/fusion_result/bleed_2.png", "mirror/shop/fusion_result/bleed_3.png", "mirror/shop/fusion_result/bleed_hard_1.png", "mirror/shop/fusion_result/bleed_hard_2.png", "mirror/shop/fusion_result/bleed_hard_3.png", "mirror/shop/fusion_result/burn_1.png", "mirror/shop/fusion_result/burn_2.png", "mirror/shop/fusion_result/burn_hard_1.png", "mirror/shop/fusion_result/burn_hard_2.png", "mirror/shop/fusion_result/charge_1.png", "mirror/shop/fusion_result/charge_2.png", "mirror/shop/fusion_result/charge_hard_1.png", "mirror/shop/fusion_result/poise_1.png", "mirror/shop/fusion_result/poise_2.png", "mirror/shop/fusion_result/poise_3.png", "mirror/shop/fusion_result/poise_4.png", "mirror/shop/fusion_result/poise_hard_1.png", "mirror/shop/fusion_result/rupture_1.png", "mirror/shop/fusion_result/rupture_2.png", "mirror/shop/fusion_result/rupture_hard_1.png", "mirror/shop/fusion_result/rupture_hard_2.png", "mirror/shop/fusion_result/rupture_hard_3.png", "mirror/shop/fusion_result/sinking_1.png", "mirror/shop/fusion_result/sinking_2.png", "mirror/shop/fusion_result/sinking_3.png", "mirror/shop/fusion_result/sinking_hard_1.png", "mirror/shop/fusion_result/tremor_1.png", "mirror/shop/fusion_result/tremor_2.png", "mirror/shop/fusion_result/tremor_3.png", "mirror/shop/fusion_result/tremor_hard_1.png"}

return M
