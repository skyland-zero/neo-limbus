-- limbus_auto/path_manager.lua: template theme/language path priority state.
-- current_theme/current_language stay unknown (nil) until a template match identifies
-- them; DEFAULT_ACTIVE_PATHS is the fixed priority order
-- [dark/zh_cn, dark/en, dark/share, default/zh_cn, default/en, default/share]
-- with runtime dark/zh_cn elimination.

local rpc = require("shared.runtime.limbus_auto.rpc")
local state = require("shared.runtime.limbus_auto.state")
local call = rpc.call

local path_manager = {
    current_theme = nil,
    current_language = nil,
    is_dark_eliminated = false,
    is_zh_cn_eliminated = false,
    pic_path = {},
}

local DEFAULT_ACTIVE_PATHS = {
    "dark/zh_cn", "dark/en", "dark/share",
    "default/zh_cn", "default/en", "default/share",
}

local function recompute_pic_paths()
    local list = {}
    for _, p in ipairs(DEFAULT_ACTIVE_PATHS) do
        local dark = p:sub(1, 5) == "dark/"
        local zh = p:sub(-5) == "zh_cn"
        if not (dark and path_manager.is_dark_eliminated) and not (zh and path_manager.is_zh_cn_eliminated) then
            list[#list + 1] = p
        end
    end
    path_manager.pic_path = list
end

function path_manager.get_current_language()
    local v = call("get_language")
    if v and v.lang and v.lang ~= "" then path_manager.current_language = v.lang end
    return path_manager.current_language
end

function path_manager.get_current_theme()
    local v = call("get_theme")
    if v and v.theme and v.theme ~= "" then path_manager.current_theme = v.theme end
    return path_manager.current_theme
end

-- Pull engine-side path state (detected by template matches / find_language_text)
-- back into the Lua PathManager mirror.
function path_manager.sync_from_engine()
    local v = call("get_path_state")
    if type(v) ~= "table" or v.ok ~= true then return false end
    local changed = false
    if type(v.theme) == "string" and v.theme ~= "" and path_manager.current_theme ~= v.theme then
        path_manager.current_theme = v.theme
        changed = true
    end
    if type(v.lang) == "string" and v.lang ~= "" and path_manager.current_language ~= v.lang then
        path_manager.current_language = v.lang
        changed = true
    end
    if v.is_dark_elim == true and not path_manager.is_dark_eliminated then
        path_manager.is_dark_eliminated = true
        changed = true
    end
    if v.is_zh_cn_elim == true and not path_manager.is_zh_cn_eliminated then
        path_manager.is_zh_cn_eliminated = true
        changed = true
    end
    if changed then
        recompute_pic_paths()
        state.bbox_cache = {}
    end
    return changed
end

function path_manager.eliminate_dark_paths()
    if path_manager.is_dark_eliminated then return false end
    path_manager.is_dark_eliminated = true
    recompute_pic_paths()
    state.bbox_cache = {}
    call("eliminate_dark_paths")
    return true
end

function path_manager.eliminate_zh_cn_paths()
    if path_manager.is_zh_cn_eliminated then return false end
    path_manager.is_zh_cn_eliminated = true
    path_manager.current_language = "en"
    recompute_pic_paths()
    state.bbox_cache = {}
    call("eliminate_zh_cn_paths")
    return true
end

function path_manager.set_language(lang)
    if lang ~= "zh_cn" and lang ~= "en" then return false end
    local changed = path_manager.current_language ~= lang
    call("set_language", { lang = lang })
    path_manager.current_language = lang
    return changed
end

function path_manager.initialize_paths(reset_eliminations)
    if reset_eliminations == nil then reset_eliminations = true end
    if reset_eliminations then
        path_manager.is_dark_eliminated = false
        path_manager.is_zh_cn_eliminated = false
        path_manager.current_theme = nil
        path_manager.current_language = nil
        state.bbox_cache = {}
        call("reset_paths")
    else
        -- Preserve engine-side state too: push the Lua mirror's theme/language/
        -- eliminations so a fresh engine or changed mirror stays consistent.
        if path_manager.current_theme ~= nil then
            call("set_theme", { theme = path_manager.current_theme })
        end
        if path_manager.current_language ~= nil then
            call("set_language", { lang = path_manager.current_language })
        end
        if path_manager.is_dark_eliminated then
            call("eliminate_dark_paths")
        end
        if path_manager.is_zh_cn_eliminated then
            call("eliminate_zh_cn_paths")
        end
        state.bbox_cache = {}
    end
    path_manager.get_current_theme()
    local langv = call("get_language")
    if langv and langv.lang and langv.lang ~= "" then
        path_manager.current_language = langv.lang
    end
    recompute_pic_paths()
end

function path_manager.set_theme(theme)
    if theme ~= "dark" and theme ~= "default" then return false end
    if path_manager.current_theme == theme then return false end
    path_manager.current_theme = theme
    call("set_theme", { theme = theme })
    return true
end

path_manager.initialize_paths()
recompute_pic_paths()

return path_manager
