-- shared/battle/pseudo_solo.lua
-- Dynamic survivor counting and defense-turn budgeting for pseudo-solo (e.g. Spider Nest Ryoshu).
-- Ports both detection strategies from upstream AALC `core/pseudo_solo.py`:
--   1. Formation-page authoritative counter (`teams/10..12_sinner_live_assets.png` + strict `X / Y` OCR)
--      backed by monotonic `SurvivorLedger` when `spiderweb_entangled_in_red` prevents revival.
--   2. In-battle bottom portrait circular badge counting (`Auto.count_battle_live_portraits`)
--      with 2-sample center stability for non-permanent-death runs or mid-run resumes.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg

local M = {}

local TEAM_PAGE_LIVE_COUNT_THRESHOLD = 0.80
local TEAM_PAGE_COUNT_CROP_RATIO = { 0.90, 0.67, 0.97, 0.79 }
local TEAM_PAGE_COUNT_CROP_MARGIN = { 90, 40 }
local BATTLE_ROSTER_MAX_SAMPLES = 8
local BATTLE_ROSTER_RETRY_MAX_SAMPLES = 4
local BATTLE_ROSTER_MAX_ATTEMPTS = 5
local BATTLE_ROSTER_REQUIRED_STABLE_SAMPLES = 2
local BATTLE_ROSTER_SAMPLE_INTERVAL = 0.15
local BATTLE_ROSTER_CENTER_TOLERANCE_RATIO = 0.01
local BATTLE_OBSERVATION_RETRY_SECONDS = 2.5
local BATTLE_OBSERVATION_MAX_ATTEMPTS = 5
local SLOT_CLASSIFY_MAX_SAMPLES = 4
local SLOT_CLASSIFY_INTERVAL = 0.16
local MAX_DEBUG_CROPS_PER_RUN = 20

local OBS_UNKNOWN = "unknown"
local OBS_MULTIPLE = "multiple_survivors"
local OBS_SINGLE = "single_survivor"

M.OBS_UNKNOWN = OBS_UNKNOWN
M.OBS_MULTIPLE = OBS_MULTIPLE
M.OBS_SINGLE = OBS_SINGLE

local function defense_turns_for_live_count(live_count)
    local n = math.floor(tonumber(live_count) or 0)
    return math.max(n - 1, 0)
end
M.defense_turns_for_live_count = defense_turns_for_live_count

local function parse_team_page_text(text, max_count)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    if string.find(lower, "backup", 1, true) or string.find(lower, "deployed", 1, true) then
        return nil, "deployment_hint"
    end
    local max_n = math.max(1, math.min(12, math.floor(tonumber(max_count) or 12)))
    local x_str, y_str = string.match(raw, "(%d+)%s*/%s*(%d+)")
    if x_str and y_str then
        -- Reject digits glued onto another word like "123/4" (more than 2 digits).
        if #x_str <= 2 and #y_str <= 2 then
            local live = tonumber(x_str)
            local cap = tonumber(y_str)
            if live and cap and live >= 1 and live <= cap and cap <= 12 then
                if live > max_n then
                    return nil, "exceeds_selected"
                end
                return live, "slash"
            end
        end
        return nil, "invalid_fraction"
    end
    local bare = string.match(raw, "^%s*(%d+)%s*$")
    if bare and #bare <= 2 then
        local v = tonumber(bare)
        if v and v >= 1 and v <= max_n then
            return v, "bare"
        end
    end
    return nil, "no_match"
end
M.parse_team_page_text = parse_team_page_text

local function count_selected_sinners(sinner_order)
    if type(sinner_order) ~= "table" then return 0 end
    local count = 0
    for i = 1, 12 do
        local v = tonumber(sinner_order[i])
        if v and v > 0 then count = count + 1 end
    end
    return count
end
M.count_selected_sinners = count_selected_sinners

local function is_spiderweb_gift_key(raw)
    local s = tostring(raw or "")
    return s == "spiderweb_entangled_in_red"
        or s == "general_3_4_8"
        or s == "赤红纠缠的蜘蛛巢"
        or s == "赤紅糾纏的蜘蛛巢"
        or s == "红线团"
        or s == "蜘蛛丝"
end

function M.has_spiderweb_observe_gift(observe_enabled, selected_list)
    if not util.is_enabled(observe_enabled) or type(selected_list) ~= "table" then
        return false
    end
    for _, item in ipairs(selected_list) do
        if is_spiderweb_gift_key(item) then
            return true
        end
    end
    return false
end

-- SurvivorLedger --------------------------------------------------------------

local SurvivorLedger = {}
SurvivorLedger.__index = SurvivorLedger

function SurvivorLedger.new(required_confirmations, authoritative_sources)
    local auth_map = {}
    local list = authoritative_sources or { "team_page_asset", "team_page_ocr" }
    for _, src in ipairs(list) do auth_map[src] = true end
    return setmetatable({
        required_confirmations = math.max(1, math.floor(tonumber(required_confirmations) or 1)),
        authoritative = auth_map,
        confirmed = nil,
        pending = nil,
        streak = 0,
        auth_streak = 0,
        source = "",
    }, SurvivorLedger)
end

function SurvivorLedger:record(count, source)
    local v = tonumber(count)
    if v == nil or v < 0 or type(count) == "boolean" then
        return { accepted = false, reason = "unreadable", confirmed = self.confirmed, changed = false }
    end
    v = math.floor(v)
    local src = tostring(source or "")

    if self.confirmed ~= nil then
        if v == self.confirmed then
            self.pending = nil
            self.streak = 0
            self.auth_streak = 0
            return { accepted = true, reason = "match", confirmed = self.confirmed, changed = false }
        end
        if v > self.confirmed then
            self.pending = nil
            self.streak = 0
            self.auth_streak = 0
            return { accepted = false, reason = "impossible_increase", confirmed = self.confirmed, changed = false }
        end
    end

    if self.pending == v then
        self.streak = self.streak + 1
    else
        self.pending = v
        self.streak = 1
        self.auth_streak = 0
    end
    if self.authoritative[src] then
        self.auth_streak = self.auth_streak + 1
    end

    if self.streak < self.required_confirmations then
        local reason = self.confirmed ~= nil and "decrease_pending" or "pending_confirmation"
        return { accepted = true, reason = reason, confirmed = self.confirmed, changed = false }
    end
    if self.auth_streak < self.required_confirmations then
        local reason = self.confirmed ~= nil and "decrease_needs_authoritative_source" or "pending_confirmation"
        return { accepted = true, reason = reason, confirmed = self.confirmed, changed = false }
    end

    local prev = self.confirmed
    self.confirmed = v
    self.pending = nil
    self.streak = 0
    self.auth_streak = 0
    self.source = src
    return {
        accepted = true,
        reason = prev ~= nil and "decrease_confirmed" or "confirmed",
        confirmed = self.confirmed,
        changed = true,
    }
end

function SurvivorLedger:reset()
    self.confirmed = nil
    self.pending = nil
    self.streak = 0
    self.auth_streak = 0
    self.source = ""
end

M.SurvivorLedger = SurvivorLedger

-- BattleRosterObserver --------------------------------------------------------

local BattleRosterObserver = {}
BattleRosterObserver.__index = BattleRosterObserver

local function format_slot_summary(res)
    if type(res) ~= "table" then return "slots=[]" end
    local parts = {}
    local slots = res.slots
    if type(slots) == "table" then
        for i = 1, #slots do
            local sl = slots[i]
            local tag = "U"
            if sl.kind == "alive" then tag = "A"
            elseif sl.kind == "empty_extra" then tag = "E" end
            parts[#parts + 1] = string.format("%s:%d/%d", tag, tonumber(sl.hp_org) or 0, tonumber(sl.sp_wh) or 0)
        end
    end
    return string.format(
        "slots=[%s] live=%s uniq=%s/%s extra=%s unk=%s reason=%s",
        table.concat(parts, " "),
        tostring(res.live_count),
        tostring(res.unique_alive or res.live_count),
        tostring(res.slot_count or #parts),
        tostring(res.extra_count or 0),
        tostring(res.unknown_count or 0),
        tostring(res.reason or "unknown")
    )
end
M.format_slot_summary = format_slot_summary

local function ocr_parts_to_text(ocr_res)
    if type(ocr_res) == "table" then
        local parts = ocr_res.txts or ocr_res
        if type(parts) == "table" then
            local buf = {}
            for i = 1, #parts do buf[i] = tostring(parts[i]) end
            return table.concat(buf, "")
        end
    elseif type(ocr_res) == "string" then
        return ocr_res
    end
    return ""
end

local function BattleRosterObserver_new(selected_count, no_revive)
    local sc = math.max(0, math.min(12, math.floor(tonumber(selected_count) or 0)))
    local nr = no_revive == true
    local ledger = nil
    if nr then
        ledger = SurvivorLedger.new(1, { "team_page_asset", "team_page_ocr", "battle_slots_solo" })
    end
    return setmetatable({
        selected_count = sc,
        no_revive = nr,
        ledger = ledger,
        last_observation = OBS_UNKNOWN,
        last_battle_live_count = nil,
        battle_detection_attempted = false,
        battle_detection_attempts = 0,
        last_team_page_live_count = nil,
        last_slot_summary = "",
        debug_crops_saved = 0,
    }, BattleRosterObserver)
end
BattleRosterObserver.new = BattleRosterObserver_new

function BattleRosterObserver:run_live_count()
    return self.ledger and self.ledger.confirmed or nil
end

function BattleRosterObserver:enable_run_cache()
    if self.ledger ~= nil then
        self.no_revive = true
        return
    end
    self.no_revive = true
    self.ledger = SurvivorLedger.new(1, { "team_page_asset", "team_page_ocr", "battle_slots_solo" })
    log.info("伪单通已启用整局存活人数缓存（赤红纠缠的蜘蛛巢：阵亡不复活）")
end

function BattleRosterObserver:_record_run_count(count, source)
    if self.ledger == nil then return end
    local upd = self.ledger:record(count, source)
    if upd.changed then
        log.info(string.format(
            "伪单通整局人数缓存确认: live_count=%s source=%s reason=%s",
            tostring(upd.confirmed), tostring(source), tostring(upd.reason)
        ))
    elseif upd.reason == "impossible_increase" then
        log.warn(string.format(
            "伪单通整局人数缓存拒绝上升读数（阵亡不复活）: reading=%s cached=%s source=%s",
            tostring(count), tostring(upd.confirmed), tostring(source)
        ))
    end
end

function BattleRosterObserver:begin_battle()
    self.last_observation = OBS_UNKNOWN
    self.last_battle_live_count = nil
    self.battle_detection_attempted = false
    self.battle_detection_attempts = 0
end

function BattleRosterObserver:reset()
    self:begin_battle()
    self.last_team_page_live_count = nil
end

function BattleRosterObserver:reset_run()
    self:reset()
    if self.ledger ~= nil then
        self.ledger:reset()
    end
end

local function team_page_count_crop()
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local ratio = {
        math.max(0, math.floor(w * TEAM_PAGE_COUNT_CROP_RATIO[1])),
        math.max(0, math.floor(h * TEAM_PAGE_COUNT_CROP_RATIO[2])),
        math.min(w, math.floor(w * TEAM_PAGE_COUNT_CROP_RATIO[3])),
        math.min(h, math.floor(h * TEAM_PAGE_COUNT_CROP_RATIO[4])),
    }
    local ok, bbox = pcall(Auto.get_bbox, "teams/10_sinner_live_assets.png")
    if not ok then
        if util.is_cancel(bbox) then error(bbox, 0) end
        return ratio
    end
    if type(bbox) ~= "table" or #bbox < 4 then
        return ratio
    end
    local mx = math.max(12, math.floor(TEAM_PAGE_COUNT_CROP_MARGIN[1] * h / 1440 + 0.5))
    local my = math.max(8, math.floor(TEAM_PAGE_COUNT_CROP_MARGIN[2] * h / 1440 + 0.5))
    return {
        math.max(0, math.floor(bbox[1]) - mx),
        math.max(0, math.floor(bbox[2]) - my),
        math.min(w, math.floor(bbox[3]) + mx),
        math.min(h, math.floor(bbox[4]) + my),
    }
end

function BattleRosterObserver:save_debug_crop(tag, crop)
    if (tonumber(self.debug_crops_saved) or 0) >= MAX_DEBUG_CROPS_PER_RUN then return nil end
    if type(Auto.save_debug_crop) ~= "function" then return nil end
    local ok, path = pcall(Auto.save_debug_crop, tag, crop)
    if not ok then
        if util.is_cancel(path) then error(path, 0) end
        return nil
    end
    if path then
        self.debug_crops_saved = (tonumber(self.debug_crops_saved) or 0) + 1
        log.info(string.format("伪单通已保存诊断裁图: %s", tostring(path)))
    end
    return path
end

function BattleRosterObserver:read_team_page_live_count()
    local max_count = math.min(math.max(self.selected_count, 0), 12)
    if max_count < 1 then return nil end

    for live_count = max_count, 10, -1 do
        local hit = Auto.find_element(
            "teams/" .. tostring(live_count) .. "_sinner_live_assets.png",
            { threshold = TEAM_PAGE_LIVE_COUNT_THRESHOLD }
        )
        if hit then
            self.last_team_page_live_count = live_count
            self:_record_run_count(live_count, "team_page_asset")
            log.info(string.format("伪单通编队页人数识别(模板): live_count=%d/%d", live_count, max_count))
            return live_count
        end
    end

    local crop = team_page_count_crop()
    local attempts = {
        { name = "ocr_canvas_t35", fn = function() return Auto.ocr_canvas({ crop = crop, threshold = 35, invert = false }) end },
        { name = "ocr_canvas_raw", fn = function() return Auto.ocr_canvas({ crop = crop, invert = false }) end },
        { name = "ocr_plain", fn = function() return Auto.get_text_from_screenshot(crop, { only_text = true }) end },
    }
    local last_text, last_reason = "", "no_match"
    for pass = 1, 2 do
        if pass == 2 then
            Auto.sleep(0.25)
            if type(Auto.take_screenshot) == "function" then
                pcall(Auto.take_screenshot)
            end
        end
        for _, att in ipairs(attempts) do
            local ok, ocr_res = pcall(att.fn)
            if not ok then
                if util.is_cancel(ocr_res) then error(ocr_res, 0) end
            else
                local text = ocr_parts_to_text(ocr_res)
                local live_count, kind = parse_team_page_text(text, max_count)
                last_text, last_reason = text, tostring(kind)
                if live_count ~= nil then
                    self.last_team_page_live_count = live_count
                    self:_record_run_count(live_count, "team_page_ocr")
                    log.info(string.format(
                        "伪单通编队页人数识别(%s/%s): live_count=%d text='%s'",
                        att.name, tostring(kind), live_count, text
                    ))
                    return live_count
                end
            end
        end
    end

    log.info(string.format("伪单通编队页人数OCR未命中: last_text='%s' reason=%s", last_text, last_reason))
    self:save_debug_crop("team_page_unknown", crop)
    return nil
end

local function count_near(a, b)
    local x, y = tonumber(a) or 0, tonumber(b) or 0
    local tol = math.max(24, math.max(x, y) / 8)
    return math.abs(x - y) <= tol
end

local function unique_alive_from_slots(res)
    if type(res) ~= "table" or type(res.slots) ~= "table" then return nil end
    local reps = {}
    for _, sl in ipairs(res.slots) do
        if sl.kind == "alive" then
            local dup = false
            for _, rep in ipairs(reps) do
                local sat_a, sat_b = tonumber(rep.mean_sat) or 0, tonumber(sl.mean_sat) or 0
                local lum_a, lum_b = tonumber(rep.luma_std) or 0, tonumber(sl.luma_std) or 0
                if count_near(rep.hp_org, sl.hp_org)
                    and count_near(rep.hp_hi, sl.hp_hi)
                    and count_near(rep.sp_wh, sl.sp_wh)
                    and math.abs(sat_a - sat_b) <= 0.08
                    and math.abs(lum_a - lum_b) <= 12
                then
                    dup = true
                    break
                end
            end
            if not dup then reps[#reps + 1] = sl end
        end
    end
    return #reps > 0 and #reps or nil
end

function BattleRosterObserver:read_battle_slots(slot_geo, refresh_geo)
    if type(slot_geo) ~= "table" or type(slot_geo.centers) ~= "table" or #slot_geo.centers == 0 then
        return nil, nil
    end
    local cur_geo = slot_geo
    local max_count = math.min(math.max(self.selected_count, 1), 12)
    local h = tonumber(cfg.set_win_size) or 1080
    local w = math.floor(h * 16 / 9)
    local bottom_crop = { 0, math.floor(h * 0.80), w, h }

    local prev_count = nil
    local stable = 0
    local last_res = nil
    local locked_res = nil
    local geo_refreshes = 0

    for s = 1, SLOT_CLASSIFY_MAX_SAMPLES do
        if s > 1 then Auto.sleep(SLOT_CLASSIFY_INTERVAL) end
        local res = Auto.classify_battle_slots(cur_geo.centers, cur_geo.center_y or 0, {
            max_count = max_count,
            take_screenshot = (s > 1),
        })
        last_res = res
        if type(res) == "table" and res.reason == "no_alive_slot"
            and type(refresh_geo) == "function" and geo_refreshes < 2 and s < SLOT_CLASSIFY_MAX_SAMPLES
        then
            -- Command bar may still be sliding into place; re-measure anchor geometry on the fresh frame.
            local next_geo = refresh_geo()
            if type(next_geo) == "table" and type(next_geo.centers) == "table" and #next_geo.centers > 0 then
                cur_geo = next_geo
                geo_refreshes = geo_refreshes + 1
            end
        end
        local cnt = type(res) == "table" and tonumber(res.live_count) or nil
        if cnt ~= nil then
            cnt = math.floor(cnt)
            if prev_count == cnt then
                stable = stable + 1
            else
                prev_count = cnt
                stable = 1
            end
            if stable >= 2 then
                locked_res = res
                break
            end
        else
            prev_count = nil
            stable = 0
        end
    end

    local summary = format_slot_summary(locked_res or last_res)
    self.last_slot_summary = summary
    if locked_res == nil then
        log.info(string.format("伪单通槽位识别UNKNOWN(%s): %s", tostring(cur_geo.source or "?"), summary))
        self:save_debug_crop("battle_slots_unknown", bottom_crop)
        return nil, last_res
    end

    local live_count = math.floor(tonumber(locked_res.live_count) or 0)
    if type(locked_res.unique_alive) ~= "number" then
        locked_res.unique_alive = unique_alive_from_slots(locked_res) or live_count
    end
    local unique_live = math.floor(tonumber(locked_res.unique_alive) or live_count)
    local extra_count = math.floor(tonumber(locked_res.extra_count) or 0)
    local slot_count = math.floor(tonumber(locked_res.slot_count) or 0)
    log.info(string.format(
        "伪单通槽位识别锁定(%s): %s",
        tostring(cur_geo.source or "?"), summary
    ))

    -- Monotonic lock once solo is definitively confirmed (at least one dark empty extra slot).
    if self.no_revive and unique_live == 1 and slot_count >= 2 and extra_count >= 1 then
        self:_record_run_count(1, "battle_slots_solo")
    end
    return live_count, locked_res
end

local function same_sample(prev_count, prev_centers, cur_count, cur_centers, width)
    if prev_count == nil or prev_count ~= cur_count then return false end
    if type(prev_centers) ~= "table" or type(cur_centers) ~= "table" then return false end
    if #prev_centers ~= cur_count or #cur_centers ~= cur_count then return false end
    local tol = math.max(8.0, (tonumber(width) or 1920) * BATTLE_ROSTER_CENTER_TOLERANCE_RATIO)
    for i = 1, cur_count do
        if math.abs((tonumber(prev_centers[i]) or 0) - (tonumber(cur_centers[i]) or 0)) > tol then
            return false
        end
    end
    return true
end

function BattleRosterObserver:read_battle_live_count()
    local max_count = math.min(math.max(self.selected_count, 1), 12)
    if self.no_revive then
        local cached = self:run_live_count()
        self.last_battle_live_count = cached
        return cached
    end
    if self.battle_detection_attempted then
        if self.last_battle_live_count ~= nil then
            return self.last_battle_live_count
        end
        if self.battle_detection_attempts >= BATTLE_ROSTER_MAX_ATTEMPTS then
            return nil
        end
    end

    self.battle_detection_attempted = true
    self.battle_detection_attempts = self.battle_detection_attempts + 1
    local sample_limit = self.battle_detection_attempts == 1
        and BATTLE_ROSTER_MAX_SAMPLES
        or BATTLE_ROSTER_RETRY_MAX_SAMPLES

    local prev_count, prev_centers = nil, nil
    local stable = 0
    local locked_count = nil
    local last_reason = "unknown"

    for s = 1, sample_limit do
        if s > 1 then Auto.sleep(BATTLE_ROSTER_SAMPLE_INTERVAL) end
        local res = Auto.count_battle_live_portraits(max_count, { take_screenshot = (s > 1) })
        local cnt = type(res) == "table" and tonumber(res.live_count) or nil
        last_reason = (type(res) == "table" and res.reason) or "unknown"
        local centers = (type(res) == "table" and res.centers) or {}
        local w = (type(res) == "table" and res.width) or 1920

        if cnt ~= nil then
            cnt = math.floor(cnt)
            if same_sample(prev_count, prev_centers, cnt, centers, w) then
                stable = stable + 1
            else
                stable = 1
            end
            prev_count = cnt
            prev_centers = centers
            if stable >= BATTLE_ROSTER_REQUIRED_STABLE_SAMPLES then
                locked_count = cnt
                break
            end
        else
            stable = 0
            prev_count = nil
            prev_centers = nil
        end
    end

    if locked_count == nil then
        log.info(string.format(
            "伪单通战斗内人数识别UNKNOWN (attempt=%d reason=%s)，暂按普通P处理",
            self.battle_detection_attempts, tostring(last_reason)
        ))
        return nil
    end
    self.last_battle_live_count = locked_count
    log.info(string.format(
        "伪单通战斗内人数识别锁定: live_count=%d/%d (attempt=%d)",
        locked_count, max_count, self.battle_detection_attempts
    ))
    return locked_count
end

function BattleRosterObserver:observe()
    if self.selected_count < 2 then
        self.last_observation = OBS_UNKNOWN
        return OBS_UNKNOWN
    end
    local cnt = self:read_battle_live_count()
    if cnt == nil then
        self.last_observation = OBS_UNKNOWN
        return OBS_UNKNOWN
    end
    self.last_observation = (cnt == 1) and OBS_SINGLE or OBS_MULTIPLE
    return self.last_observation
end

M.BattleRosterObserver = BattleRosterObserver

-- PseudoSoloDefenseState ------------------------------------------------------

local PseudoSoloDefenseState = {}
PseudoSoloDefenseState.__index = PseudoSoloDefenseState

function PseudoSoloDefenseState.new(base_state, observer)
    local fallback = math.max(0, math.floor(tonumber(base_state.remaining_turns) or 0))
    local selected = observer and tonumber(observer.selected_count) or 0
    local max_defense_turns = math.max(fallback, math.max(1, selected))
    return setmetatable({
        base_state = base_state,
        remaining_turns = fallback,
        observer = observer,
        fallback_turn_limit = fallback,
        max_defense_turns = max_defense_turns,
        defense_turns_used = 0,
        stop_confirmed = false,
        battle_observed = false,
        battle_observation = OBS_UNKNOWN,
        battle_live_count = nil,
        observation_attempts = 0,
        last_observation_at = 0,
        last_team_page_floor = nil,
        last_team_page_count = nil,
        last_live_count = nil,
        team_page_cache_skip_logged = false,
        is_dynamic = true,
    }, PseudoSoloDefenseState)
end

function PseudoSoloDefenseState:get_remaining_turns()
    return math.max(0, tonumber(self.base_state.remaining_turns) or 0)
end

function PseudoSoloDefenseState:team_page_authoritative()
    return self.observer ~= nil and self.observer.no_revive == true
end

function PseudoSoloDefenseState:enable_run_cache()
    if self.observer then
        self.observer:enable_run_cache()
    end
end

function PseudoSoloDefenseState:consume_turn()
    if self:get_remaining_turns() > 0 then
        self.base_state:consume_turn()
    end
    self.defense_turns_used = (tonumber(self.defense_turns_used) or 0) + 1
    self.remaining_turns = self.base_state.remaining_turns
end

function PseudoSoloDefenseState:_apply_run_live_count(live_count)
    local count = math.max(0, math.floor(tonumber(live_count) or 0))
    local multiple = count > 1
    self.battle_observed = true
    self.battle_observation = multiple and OBS_MULTIPLE or OBS_SINGLE
    self.battle_live_count = count
    if multiple then
        self.base_state.remaining_turns = defense_turns_for_live_count(count)
        self.stop_confirmed = false
    else
        self.base_state.remaining_turns = 0
        self.stop_confirmed = true
    end
    self.remaining_turns = self.base_state.remaining_turns
end

function PseudoSoloDefenseState:_apply_static_fallback()
    local turns = self.fallback_turn_limit
    self.battle_observed = true
    self.battle_live_count = nil
    self.base_state.remaining_turns = turns
    self.remaining_turns = turns
    if turns > 0 then
        self.battle_observation = OBS_MULTIPLE
        self.stop_confirmed = false
        log.info(string.format("伪单通编队页人数尚未确认，按配置回退守备 %d 回合", turns))
    else
        self.battle_observation = OBS_SINGLE
        self.stop_confirmed = true
        log.info("伪单通编队页人数尚未确认且回退回合为0，本场不守备")
    end
end

function PseudoSoloDefenseState:begin_battle()
    self.battle_observed = false
    self.battle_observation = OBS_UNKNOWN
    self.battle_live_count = nil
    self.observation_attempts = 0
    self.last_observation_at = 0
    self.defense_turns_used = 0
    self.stop_confirmed = false
    self.base_state.remaining_turns = 0
    self.remaining_turns = 0
    if self.observer then
        self.observer:begin_battle()
    end

    local cached = self.observer and self.observer:run_live_count() or nil
    if cached ~= nil then
        self:_apply_run_live_count(cached)
        self.battle_observed = false
        log.info(string.format(
            "伪单通本场使用整局人数缓存：存活%d，守备预算%d回合",
            cached, self:get_remaining_turns()
        ))
        return
    end
    if self:team_page_authoritative() then
        self:_apply_static_fallback()
        self.battle_observed = false
    end
end

function PseudoSoloDefenseState:should_defend(slot_geo, refresh_geo)
    local now = Auto.now_s()
    local authoritative = self:team_page_authoritative()
    local cached = self.observer and self.observer:run_live_count() or nil

    -- 1. If permanent-death run cache already locked 1 survivor, stop defending immediately.
    if cached ~= nil and cached <= 1 then
        self:_apply_run_live_count(cached)
        self.last_decision_source = "run_cache_solo"
        return false
    end

    -- 2. Primary per-turn anchor-relative slot classification (P0 + P1).
    if slot_geo ~= nil and self.observer ~= nil and type(self.observer.read_battle_slots) == "function" then
        local slot_live, slot_res = self.observer:read_battle_slots(slot_geo, refresh_geo)
        if slot_live ~= nil then
            local slot_unique = math.floor(tonumber(slot_res and slot_res.unique_alive) or slot_live)
            if slot_unique <= 1 then
                local slot_cnt = type(slot_res) == "table" and (tonumber(slot_res.slot_count) or 0) or 0
                local extra_cnt = type(slot_res) == "table" and (tonumber(slot_res.extra_count) or 0) or 0
                if self.observer.selected_count <= 1 or (slot_cnt >= 2 and extra_cnt >= 1) then
                    self.battle_observed = true
                    self.battle_observation = OBS_SINGLE
                    self.battle_live_count = 1
                    self.last_live_count = 1
                    self.base_state.remaining_turns = 0
                    self.remaining_turns = 0
                    self.stop_confirmed = true
                    self.last_decision_source = "battle_slots(" .. tostring(slot_geo.source or "?") .. ")"
                    log.info(string.format(
                        "伪单通槽位确认仅剩1名存活人格(slots=%d uniq=%d extra=%d)，本回合立即停守备改P+Enter",
                        slot_live, slot_unique, extra_cnt
                    ))
                    return false
                end
            else
                if authoritative and cached ~= nil and slot_unique > cached then
                    log.warn(string.format(
                        "伪单通槽位人数大于整局不复活缓存，忽略异常读数: slot_unique=%d slots=%d cached=%d",
                        slot_unique, slot_live, cached
                    ))
                    local h = tonumber(cfg.set_win_size) or 1080
                    self.observer:save_debug_crop("battle_slots_jump", { 0, math.floor(h * 0.80), math.floor(h * 16 / 9), h })
                    self:_apply_run_live_count(cached)
                    self.last_decision_source = "run_cache_guard"
                    if (tonumber(self.defense_turns_used) or 0) >= (tonumber(self.max_defense_turns) or 0) then
                        return false
                    end
                    return self.battle_observation == OBS_MULTIPLE and self:get_remaining_turns() > 0
                end
                self.battle_observed = true
                self.battle_observation = OBS_MULTIPLE
                self.battle_live_count = slot_unique
                self.last_live_count = slot_unique
                self.base_state.remaining_turns = defense_turns_for_live_count(slot_unique)
                self.remaining_turns = self.base_state.remaining_turns
                self.stop_confirmed = false
                self.last_decision_source = "battle_slots(" .. tostring(slot_geo.source or "?") .. ")"
                return true
            end
        end
    end

    -- 3. Fallback: cached team-page count / static countdown / legacy HSV badge observer.
    local used = tonumber(self.defense_turns_used) or 0
    local cap = tonumber(self.max_defense_turns) or 0
    local function cap_reached()
        if cap > 0 and used >= cap then
            log.warn(string.format(
                "伪单通槽位识别连续不可用，累计守备已达上限 %d 回合，改为P+Enter推进",
                cap
            ))
            self.stop_confirmed = true
            self.battle_live_count = nil
            self.last_decision_source = "fallback_cap"
            return true
        end
        return false
    end
    if cached ~= nil then
        if not self.battle_observed or self.battle_live_count ~= cached then
            self:_apply_run_live_count(cached)
        end
        self.last_decision_source = "run_cache"
        if self.battle_observation == OBS_MULTIPLE and self:get_remaining_turns() > 0 and cap_reached() then
            return false
        end
    elseif authoritative then
        if not self.battle_observed then
            if self.battle_observation == OBS_UNKNOWN then
                self:_apply_static_fallback()
            else
                self.battle_observed = true
            end
        end
        self.last_decision_source = "fallback_budget"
        if self.battle_observation == OBS_MULTIPLE and self:get_remaining_turns() > 0 and cap_reached() then
            return false
        end
    else
        local first_attempt = not self.battle_observed
        local retry_due = self.battle_observed
            and self.battle_observation == OBS_UNKNOWN
            and self.observation_attempts < BATTLE_OBSERVATION_MAX_ATTEMPTS
            and (now - self.last_observation_at) >= BATTLE_OBSERVATION_RETRY_SECONDS
        if first_attempt or retry_due then
            local obs = self.observer:observe()
            local cnt = self.observer.last_battle_live_count
            self.observation_attempts = self.observation_attempts + 1
            self.last_observation_at = now
            self.battle_observed = true
            self.battle_observation = obs
            self.battle_live_count = cnt

            if obs == OBS_MULTIPLE then
                local turns = cnt ~= nil and defense_turns_for_live_count(cnt) or self.fallback_turn_limit
                self.base_state.remaining_turns = math.max(0, turns)
                self.stop_confirmed = false
                log.info(string.format(
                    "伪单通战斗内识别完成(兜底HSV)：存活%s人，计算守备 %d 回合",
                    tostring(cnt or "多人"), self.base_state.remaining_turns
                ))
            elseif obs == OBS_SINGLE then
                self.base_state.remaining_turns = 0
                self.stop_confirmed = true
                log.info("伪单通战斗内识别到仅剩1人(兜底HSV)，停止守备改普通P")
            else
                self.base_state.remaining_turns = 0
            end
            self.remaining_turns = self.base_state.remaining_turns
        end
        self.last_decision_source = "legacy_hsv"
        if self.battle_observation == OBS_MULTIPLE and self:get_remaining_turns() > 0 and cap_reached() then
            return false
        end
    end

    return self.battle_observation == OBS_MULTIPLE and self:get_remaining_turns() > 0
end

function PseudoSoloDefenseState:observe_team_page(floor)
    if not self.observer then return false end
    local cached = self.observer:run_live_count()
    if cached ~= nil and cached <= 1 then
        -- 蜘蛛巢整局不复活：一旦确认仅剩1人，编队页人数不可能再变化，
        -- 跳过每场战斗前的编队页模板/OCR识别直到新一局。
        local changed = (self:get_remaining_turns() ~= 0) or self.stop_confirmed or not self.battle_observed
        self.last_team_page_floor = floor
        self.last_team_page_count = cached
        self.last_live_count = cached
        self:_apply_run_live_count(cached)
        if not self.team_page_cache_skip_logged then
            self.team_page_cache_skip_logged = true
            log.info("伪单通整局人数缓存已锁定仅剩1人，跳过编队页人数OCR直到新一局")
        end
        return changed
    end
    local live_count = self.observer:read_team_page_live_count()
    if live_count == nil then return false end
    live_count = math.max(0, math.floor(live_count))
    local repeated = (self.last_team_page_floor == floor and self.last_team_page_count == live_count)
    local floor_changed = (self.last_team_page_floor ~= nil and self.last_team_page_floor ~= floor)
    self.last_team_page_floor = floor
    self.last_team_page_count = live_count
    self.last_live_count = live_count

    cached = self.observer:run_live_count()
    if cached ~= nil then
        if live_count ~= cached then
            return false
        end
        local req_turns = defense_turns_for_live_count(cached)
        local changed = (self:get_remaining_turns() ~= req_turns) or self.stop_confirmed or not self.battle_observed
        self:_apply_run_live_count(cached)
        return changed
    end
    if repeated then return false end

    if live_count <= 1 then
        local changed = floor_changed or self:get_remaining_turns() > 0 or not self.stop_confirmed
        self.base_state.remaining_turns = 0
        self.remaining_turns = 0
        self.stop_confirmed = true
        self.battle_observed = false
        self.battle_observation = OBS_UNKNOWN
        self.battle_live_count = nil
        if changed then
            self.observer:reset()
            log.info(string.format("第%s层队伍页确认仅剩%d名己方人格，停止连续防御", tostring(floor), live_count))
        end
        return changed
    end

    local req_turns = defense_turns_for_live_count(live_count)
    local changed = floor_changed or self:get_remaining_turns() ~= req_turns or self.stop_confirmed
    self.base_state.remaining_turns = req_turns
    self.remaining_turns = req_turns
    self.stop_confirmed = false
    self.battle_observed = false
    self.battle_observation = OBS_UNKNOWN
    self.battle_live_count = nil
    self.observer:reset()
    if changed then
        log.info(string.format(
            "第%s层队伍页检测到%d名存活己方人格，伪单通守备调整为%d回合",
            tostring(floor), live_count, req_turns
        ))
    end
    return changed
end

function PseudoSoloDefenseState:live_count()
    local cached = self.observer and self.observer:run_live_count() or nil
    if cached ~= nil then return cached end
    return self.last_live_count
end

function PseudoSoloDefenseState:reset_for_run()
    self.base_state.remaining_turns = self.fallback_turn_limit
    self.remaining_turns = self.fallback_turn_limit
    self.stop_confirmed = false
    self.battle_observed = false
    self.battle_observation = OBS_UNKNOWN
    self.battle_live_count = nil
    self.observation_attempts = 0
    self.last_observation_at = 0
    self.defense_turns_used = 0
    self.last_team_page_floor = nil
    self.last_team_page_count = nil
    self.last_live_count = nil
    self.team_page_cache_skip_logged = false
    if self.observer then
        self.observer:reset_run()
    end
end

M.PseudoSoloDefenseState = PseudoSoloDefenseState

util.register("shared.battle.pseudo_solo", M)
return M
