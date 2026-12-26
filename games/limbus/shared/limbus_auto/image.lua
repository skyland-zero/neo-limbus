-- limbus_auto/image.lua: coordinate/crop conversion and text-result formatting.

local I = {}

local function to_point_array(p)
    if type(p) ~= "table" then return nil end
    if type(p[1]) == "number" and type(p[2]) == "number" then return { p[1], p[2] } end
    local x = p.x or (type(p.p) == "table" and p.p[1])
    local y = p.y or (type(p.p) == "table" and p.p[2])
    if x and y then return { x, y } end
    return nil
end
I.to_point_array = to_point_array

local function to_crop_array(c)
    if type(c) ~= "table" then return nil end
    if type(c[1]) == "number" then return { c[1], c[2], c[3], c[4] } end
    if c.x1 ~= nil then return { c.x1, c.y1, c.x2, c.y2 } end
    return nil
end
I.to_crop_array = to_crop_array

local function is_string_array(t)
    if type(t) ~= "table" or #t == 0 then return false end
    for i = 1, #t do
        if type(t[i]) ~= "string" then return false end
    end
    return true
end
I.is_string_array = is_string_array

-- True for non-empty maps (keys that are not a 1..n sequence of strings or numbers).
local function is_dict_like(t)
    if type(t) ~= "table" or next(t) == nil then return false end
    local n = #t
    if n > 0 then
        local count = 0
        for k in pairs(t) do
            if type(k) ~= "number" or k < 1 or k > n or math.floor(k) ~= k then
                return true
            end
            count = count + 1
        end
        if count == n then return false end
    end
    return true
end
I.is_dict_like = is_dict_like

local function format_text_result(v, target)
    if type(v) ~= "table" then return false end
    if v.only_text then
        local out = {}
        if type(v.items) == "table" then
            for _, s in ipairs(v.items) do out[#out + 1] = tostring(s) end
        end
        return out
    end
    if not v.found then
        if is_dict_like(target) then return nil end
        return false
    end
    if v.text_match or is_dict_like(target) then
        local pos = to_point_array(v.pos or v) or { v.x or 0, v.y or 0 }
        return {
            value = v.weight or 0,
            text = v.key or "",
            position = { pos[1], pos[2] },
            _is_text_match = true,
        }
    end
    if v.all_true then return true end
    local pos = to_point_array(v.pos or v) or { v.x or 0, v.y or 0 }
    return { pos[1], pos[2] }
end
I.format_text_result = format_text_result

return I
