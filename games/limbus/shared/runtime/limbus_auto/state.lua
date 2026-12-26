-- limbus_auto/state.lua: mutable runtime state shared by limbus_auto submodules.

return {
    model = "clam",
    model_synced = false,
    w = 0,
    h = 0,
    bbox_cache = {},
    last_shot_s = 0,
    has_screenshot = false,
}
