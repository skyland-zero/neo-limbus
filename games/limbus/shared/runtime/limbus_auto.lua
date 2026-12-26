-- limbus_auto.lua: facade over shared/limbus_auto/{rpc,state,path_manager,image,api}.lua.

local rpc = require("shared.runtime.limbus_auto.rpc")
local image = require("shared.runtime.limbus_auto.image")
local api = require("shared.runtime.limbus_auto.api")

local M = {}

M.Auto = api.Auto
M.auto = api.Auto
M._rpc = rpc._rpc
M.call = rpc.call
M.now_s = rpc.now_s
M.now_ms = rpc.now_ms
M.wall_s = rpc.wall_s
M.sleep = rpc.sleep
M.log = rpc.log
M.log_obj = rpc.log_obj
M.json = rpc.json
M.path_manager = require("shared.runtime.limbus_auto.path_manager")
M.make_img = api.make_img
M.to_crop_array = image.to_crop_array
M.to_point_array = image.to_point_array
M.is_dict_like = image.is_dict_like
M.find_element = api.find_element
M.click_element = api.click_element

for k, v in pairs(api.Auto) do
    if M[k] == nil then
        M[k] = v
    end
end

return M
