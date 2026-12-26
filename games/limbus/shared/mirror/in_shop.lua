-- in_shop.lua: shop automation task (native rewrite of tasks/mirror/in_shop).
-- Facade: assembles Shop methods from shared/in_shop/* parts and re-exports helpers.
local util = require("shared.runtime.limbus_util")
local core = require("shared.mirror.in_shop.core")
local cost = require("shared.mirror.in_shop.cost")
require("shared.mirror.in_shop.buy")
require("shared.mirror.in_shop.fuse_aggressive")
require("shared.mirror.in_shop.fuse_normal")
require("shared.mirror.in_shop.fuse_system")
require("shared.mirror.in_shop.fuse_common")
local heal_enhance = require("shared.mirror.in_shop.heal_enhance")
require("shared.mirror.in_shop.sell")
require("shared.mirror.in_shop.skill")
require("shared.mirror.in_shop.shop")

local M = {}

M.Shop = core.Shop
M.RestartGame = core.RestartGame

M._MONEY_OCR_TRANSLATION = cost._MONEY_OCR_TRANSLATION
M._extract_money_from_ocr_texts = cost._extract_money_from_ocr_texts
M._retry_money_ocr_with_scaled_crop = cost._retry_money_ocr_with_scaled_crop
M._ENHANCE_SCAN_REGION_REL = heal_enhance._ENHANCE_SCAN_REGION_REL
M._filter_enhance_gift_scan_points = heal_enhance._filter_enhance_gift_scan_points

util.register("shared.mirror.in_shop", M)
return M
