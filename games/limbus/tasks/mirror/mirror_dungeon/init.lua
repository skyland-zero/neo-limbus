local mod = require("shared.flows.script_task_scheme")
local runner = require("shared.runtime.neo_task_runner")

local function to_bool(v)
    return v == true or v == "true" or v == "True" or v == "1" or v == 1
end

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    if opts.set_mirror_count ~= nil then
        rawset(cfg, "set_mirror_count", math.max(1, math.floor(tonumber(opts.set_mirror_count) or 1)))
    end
    for _, bk in ipairs({
        "hard_mirror", "infinite_dungeons", "no_weekly_bonuses", "floor_3_exit",
        "save_rewards", "hard_mirror_single_bonuses", "select_event_pack",
        "skip_event_pack", "re_claim_rewards", "not_skip_whitegossypium",
        "fight_to_last_man", "skip_enkephalin", "auto_hard_mirror",
    }) do
        if opts[bk] ~= nil then
            rawset(cfg, bk, to_bool(opts[bk]))
        end
    end
    -- Mirror_task only runs when teams_be_select has an enabled entry and
    -- teams_active_queue is non-empty. Neo Limbus has no team-queue editor,
    -- so default to the cleaned team #1 instead of silently doing nothing.
    if type(cfg.teams_active_queue) ~= "table" or #cfg.teams_active_queue == 0 then
        rawset(cfg, "teams_active_queue", { 1 })
        rawset(cfg, "teams_be_select", { true })
        rawset(cfg, "teams_order", { 1 })
        rawset(cfg, "teams_be_select_num", 1)
    end
    local t1 = type(cfg.teams) == "table" and cfg.teams["1"] or nil
    if type(t1) == "table" then
        if opts.team_number ~= nil then
            local tn = tonumber(opts.team_number)
            if tn and tn >= 1 then t1.team_number = math.floor(tn) end
        end
        if opts.team_system ~= nil then
            local ts = tonumber(opts.team_system)
            if ts and ts >= 0 then t1.team_system = math.floor(ts) end
        end
        for _, tbk in ipairs({
            "avoid_skill_3", "prioritize_skill_3", "defense_first_round",
            "defense_for_solo", "use_custom_theme_pack_weight",
            "do_not_buy", "do_not_fuse", "do_not_sell", "do_not_enhance", "do_not_heal",
        }) do
            if opts[tbk] ~= nil then
                t1[tbk] = to_bool(opts[tbk])
            end
        end
        if opts.defense_for_solo_turns ~= nil then
            local turns = tonumber(opts.defense_for_solo_turns)
            if turns and turns >= 1 then t1.defense_for_solo_turns = math.floor(turns) end
        end
        if type(opts.sinner_order) == "table" and #opts.sinner_order > 0 then
            local parsed = {}
            for _, v in ipairs(opts.sinner_order) do
                parsed[#parsed + 1] = math.floor(tonumber(v) or 0)
            end
            while #parsed < 12 do parsed[#parsed + 1] = 0 end
            t1.sinner_order = parsed
        elseif type(opts.sinner_order) == "string" and opts.sinner_order ~= "" then
            local parsed = {}
            for num in string.gmatch(opts.sinner_order, "%d+") do
                parsed[#parsed + 1] = math.floor(tonumber(num) or 0)
            end
            if #parsed > 0 then
                while #parsed < 12 do parsed[#parsed + 1] = 0 end
                t1.sinner_order = parsed
            end
        elseif type(t1.sinner_order) == "table" then
            local has_any = false
            for _, v in ipairs(t1.sinner_order) do
                if tonumber(v) and tonumber(v) > 0 then has_any = true; break end
            end
            if not has_any then
                -- Default to the first 6 deployed sinners so team_formation never leaves 0/12.
                t1.sinner_order = { 1, 2, 3, 4, 5, 6, 0, 0, 0, 0, 0, 0 }
            end
        end
    end
    if type(cfg.normalize_and_sync_team_state) == "function" then
        cfg.normalize_and_sync_team_state()
    end
    return {}
end

return runner.make({
    module = mod,
    entry = "Mirror_task, script_task_scheme.Mirror_task",
    pre = function()
        if type(mod.init_game) == "function" then
            return mod.init_game()
        end
    end,
    build_args = build_args,
})
