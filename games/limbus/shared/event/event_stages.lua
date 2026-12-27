-- shared/event/event_stages.lua: reusable BokGak / Intervallo event stage runner.
-- Supports: Drive -> Event home -> Stages -> NORMAL/HARD toggle -> EX red-dot reward claim
-- -> Story stages (with optional skip) & Battle stages (reusing team_formation + Battle:fight)
-- -> Safe guards for server errors, Enkephalin/Lunacy popups, and non-standard mini-games.

local auto_mod = require("shared.runtime.limbus_auto")
local Auto = auto_mod.Auto
local log = auto_mod.log_obj
local util = require("shared.runtime.limbus_util")
local cfg_mod = require("shared.runtime.limbus_cfg")
local cfg = cfg_mod.cfg
local battle_mod = require("shared.battle.battle")
local to_battle_part = require("shared.battle.battle_parts.to_battle")
local team_formation = require("shared.team.team_formation")
local back_init_menu_mod = require("shared.system.back_init_menu")
local lifecycle = require("shared.system.game_lifecycle")
local retry_mod = require("shared.system.retry")

local M = {}

local function timed_out(start_s, limit_s)
    return (Auto.wall_s() - start_s) >= limit_s
end

local is_enabled = util.is_enabled

local function bool_opt(v, default)
    if v == nil then return default end
    return is_enabled(v)
end

local function int_opt(v, default, min_v, max_v)
    local n = tonumber(v)
    if n == nil then n = default end
    n = math.floor(n)
    if min_v ~= nil and n < min_v then n = min_v end
    if max_v ~= nil and n > max_v then n = max_v end
    return n
end

local function frame_size()
    local h = tonumber(cfg.set_win_size)
    if not h or h <= 0 then
        local img = Auto.screen_img()
        h = (img and tonumber(img.height)) or 1080
    end
    local w = nil
    local img = Auto.screen_img()
    if img and tonumber(img.width) and tonumber(img.width) > 0 then
        w = tonumber(img.width)
    else
        w = math.floor(h * 16 / 9)
    end
    return w, h
end

local function ratio_box(w, h, x1, y1, x2, y2)
    return {
        util.to_int(w * x1),
        util.to_int(h * y1),
        util.to_int(w * x2),
        util.to_int(h * y2),
    }
end

local function ratio_pt(w, h, xr, yr)
    return { util.to_int(w * xr), util.to_int(h * yr) }
end

local function ocr_crop_lines(crop, threshold)
    local opts = { only_text = true }
    if threshold ~= nil then
        opts.threshold = threshold
        opts.invert = false
    end
    local items = Auto.get_text_from_screenshot(crop, opts)
    if type(items) ~= "table" then return {} end
    local out = {}
    for _, t in ipairs(items) do
        local s = tostring(t or "")
        if s ~= "" then
            out[#out + 1] = s
        end
    end
    return out
end

local function ocr_crop_text(crop, threshold)
    return table.concat(ocr_crop_lines(crop, threshold), " ")
end

-- Pure helpers (unit-tested in dev/lua/tests/run.lua) -------------------------

local function normalize_stage_code(raw_code)
    local maj, min, sub = string.match(tostring(raw_code or ""), "^(%d+)%.(%d+)%-(%d+)$")
    if maj and min and sub then
        local mn = tonumber(maj)
        -- Book/combat icon right beside single-digit event chapters can glue on a digit (e.g. "48.5-1" -> "8.5-1").
        if mn and mn >= 20 and #maj >= 2 then
            maj = string.sub(maj, -1)
        end
        return maj .. "." .. min .. "-" .. sub
    end
    return tostring(raw_code or "")
end

local function parse_stage_code(text)
    local s = tostring(text or "")
    local code = string.match(s, "(%d+%.%d+%-%d+)")
    if code then return normalize_stage_code(code) end
    -- Tolerate common pixel-font OCR confusions (e.g. "8.5-1" -> "B.5-1" / "8.5-I" / "8.5-l", "8,5-5" / "8.5-S")
    -- BEFORE falling back to bare X-Y codes (otherwise "8,5-5" would truncate to "5-5").
    local norm = string.gsub(s, "B([%.,][%d]+%-[%dIlSs]+)", "8%1")
    norm = string.gsub(norm, "(%d+),(%d+%-[%dIlSs]+)", "%1.%2")
    norm = string.gsub(norm, "(%d+%.%d+%-)([%dIlSs]+)", function(prefix, tail)
        tail = string.gsub(tail, "[Il]", "1")
        tail = string.gsub(tail, "[Ss]", "5")
        return prefix .. tail
    end)
    code = string.match(norm, "(%d+%.%d+%-%d+)")
    if code then return normalize_stage_code(code) end
    code = string.match(s, "(%d+%-%d+)")
    if code then return code end
    return string.match(norm, "(%d+%-%d+)")
end
local function parse_stage_order(code)
    local s = tostring(code or "")
    local major, minor, sub = string.match(s, "^(%d+)%.(%d+)%-(%d+)$")
    if major and minor and sub then
        return (tonumber(major) * 1000 + tonumber(minor) * 10) * 1000 + tonumber(sub)
    end
    local m1, m2 = string.match(s, "^(%d+)%-(%d+)$")
    if m1 and m2 then
        return tonumber(m1) * 1000000 + tonumber(m2)
    end
    return -1
end
M.parse_stage_order = parse_stage_order
M.parse_stage_code = parse_stage_code

local function is_stamina_or_lunacy_popup(text)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    if string.find(raw, "服务器", 1, true) or string.find(lower, "server error", 1, true) then
        return false
    end
    local has_currency = string.find(raw, "狂气", 1, true) ~= nil
        or string.find(lower, "lunacy", 1, true) ~= nil
        or string.find(raw, "脑啡肽", 1, true) ~= nil
        or string.find(lower, "enkephalin", 1, true) ~= nil
    local has_shortage = string.find(raw, "不足", 1, true) ~= nil
        or string.find(raw, "购买", 1, true) ~= nil
        or string.find(raw, "补充", 1, true) ~= nil
        or string.find(raw, "消耗", 1, true) ~= nil
        or string.find(lower, "not enough", 1, true) ~= nil
        or string.find(lower, "insufficient", 1, true) ~= nil
        or string.find(lower, "purchase", 1, true) ~= nil
        or string.find(lower, "refill", 1, true) ~= nil
    return has_currency and has_shortage
end
M.is_stamina_or_lunacy_popup = is_stamina_or_lunacy_popup

local function classify_popup(text)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    if string.find(raw, "服务器发生错误", 1, true)
        or string.find(raw, "请稍后再试", 1, true)
        or string.find(lower, "server error", 1, true)
        or string.find(lower, "try again later", 1, true)
    then
        return "server_error"
    end
    if is_stamina_or_lunacy_popup(raw) then
        return "stamina_guard"
    end
    if string.find(raw, "跳过", 1, true) and (
        string.find(raw, "剧情", 1, true)
        or string.find(raw, "确认", 1, true)
        or string.find(raw, "是否", 1, true)
    ) then
        return "skip_confirm"
    end
    if string.find(lower, "skip", 1, true) and (
        string.find(lower, "story", 1, true)
        or string.find(lower, "confirm", 1, true)
        or string.find(lower, "cutscene", 1, true)
    ) then
        return "skip_confirm"
    end
    if string.find(raw, "已领取奖励", 1, true)
        or string.find(raw, "获得奖励", 1, true)
        or string.find(lower, "reward claimed", 1, true)
        or string.find(lower, "rewards obtained", 1, true)
    then
        return "reward_modal"
    end
    if string.find(raw, "所有课程都结束了", 1, true)
        or string.find(raw, "成长记录将被覆盖", 1, true)
        or string.find(raw, "重置课程", 1, true)
    then
        return "minigame_reset_confirm"
    end
    return "none"
end
M.classify_popup = classify_popup

local function pick_difficulty_ratio(difficulty)
    local d = string.lower(tostring(difficulty or "hard"))
    if d == "normal" then
        return 0.064, 0.813
    end
    if d == "hard" then
        return 0.125, 0.813
    end
    return nil, nil
end
M.pick_difficulty_ratio = pick_difficulty_ratio

local function is_drive_screen_text(text)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    return string.find(raw, "镜像迷宫", 1, true) ~= nil
        or string.find(raw, "折射轨道", 1, true) ~= nil
        or string.find(raw, "采光", 1, true) ~= nil
        or string.find(lower, "mirror dungeon", 1, true) ~= nil
        or string.find(lower, "refraction railway", 1, true) ~= nil
        or string.find(lower, "luxcavation", 1, true) ~= nil
end
M.is_drive_screen_text = is_drive_screen_text

local function is_event_home_text(text)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    -- Main lobby / Drive bottom navigation bar contains 放映室, 玻璃窗, 罪人, 提取, 自动贩卖.
    if string.find(raw, "玻璃窗", 1, true)
        or string.find(raw, "自动贩卖", 1, true)
        or string.find(raw, "提取", 1, true)
    then
        return false
    end
    if string.find(raw, "奖励兑换", 1, true)
        or string.find(raw, "活动加成", 1, true)
        or string.find(raw, "跳转至放映室", 1, true)
        or string.find(raw, "关卡", 1, true)
    then
        return true
    end
    if string.find(lower, "reward exchange", 1, true)
        or string.find(lower, "bonus", 1, true)
    then
        return true
    end
    return false
end
M.is_event_home_text = is_event_home_text

local function is_minigame_text(text)
    local raw = tostring(text or "")
    local lower = string.lower(raw)
    return string.find(raw, "三十日课程", 1, true) ~= nil
        or string.find(raw, "课程", 1, true) ~= nil
        or string.find(raw, "授课", 1, true) ~= nil
        or string.find(raw, "确认成长", 1, true) ~= nil
        or string.find(lower, "curriculum", 1, true) ~= nil
        or string.find(lower, "lesson", 1, true) ~= nil
end
M.is_minigame_text = is_minigame_text

local function red_dot_mask()
    return { r_min = 115, rg_diff_min = 80, g_max = 45, b_max = 40, close_size = 3, close_iter = 2 }
end

local function is_team_formation_visible()
    return Auto.find_element("teams/identify_assets.png", { threshold = 0.78 }) ~= nil
        or Auto.find_element("battle/normal_to_battle_assets.png", { threshold = 0.78 }) ~= nil
        or Auto.find_element("battle/chaim_to_battle_assets.png", { threshold = 0.78 }) ~= nil
end

local is_drawer_open
local is_on_stage_map

local function is_in_battle(w, h)
    -- Guard strictly: never trigger battle loop while on the stage map or drawer.
    if w and h and (is_drawer_open(w, h) or is_on_stage_map(w, h)) then
        return false
    end
    if Auto.find_element("battle/win_rate_assets.png", { threshold = 0.85 }) ~= nil then
        return true
    end
    if Auto.find_element("battle/gear_left.png", { threshold = 0.85 }) ~= nil
        and Auto.find_element("battle/gear_right.png", { threshold = 0.85 }) ~= nil
    then
        return true
    end
    return Auto.find_element("battle/pause_assets.png", { threshold = 0.88 }) ~= nil
end

local function is_loading_screen(w, h)
    if Auto.find_element("base/waiting_assets.png", { threshold = 0.88 }) ~= nil
        or Auto.find_element("base/waiting_2_assets.png", { threshold = 0.88 }) ~= nil
    then
        return true
    end
    local tip_txt = ocr_crop_text(ratio_box(w, h, 0.15, 0.45, 0.85, 0.90))
    local lower = string.lower(tip_txt)
    if string.find(lower, "now loading", 1, true)
        or string.find(lower, "loading...", 1, true)
        or string.find(tip_txt, "所有人格都拥有", 1, true)
        or string.find(tip_txt, "战斗被动技能", 1, true)
    then
        return true
    end
    return false
end

is_on_stage_map = function(w, h)
    local bottom_text = ocr_crop_text(ratio_box(w, h, 0.01, 0.77, 0.20, 0.86))
    local upper = string.upper(bottom_text)
    if string.find(upper, "NORMAL", 1, true) or string.find(upper, "HARD", 1, true) then
        return true
    end
    local top_text = ocr_crop_text(ratio_box(w, h, 0.42, 0.02, 0.98, 0.14))
    if string.find(top_text, "EX通关", 1, true) or string.find(top_text, "进度", 1, true) then
        return true
    end
    return false
end

is_drawer_open = function(w, h)
    local btn_text = ocr_crop_text(ratio_box(w, h, 0.76, 0.66, 0.98, 0.86))
    local lower = string.lower(btn_text)
    if string.find(btn_text, "进入", 1, true)
        or string.find(btn_text, "至战斗", 1, true)
        or string.find(btn_text, "开始", 1, true)
        or string.find(lower, "enter", 1, true)
        or string.find(lower, "to battle", 1, true)
    then
        return true
    end
    return false
end

-- EventStageRunner ------------------------------------------------------------

local EventStageRunner = {}
EventStageRunner.__index = EventStageRunner

function EventStageRunner.new(opts)
    local req = opts or {}
    local diff = string.lower(tostring(req.difficulty or "hard"))
    if diff ~= "normal" and diff ~= "hard" and diff ~= "auto" then
        diff = "hard"
    end
    local battle = battle_mod.Battle.new(false)
    battle.use_damage_p = bool_opt(req.use_damage_p, false)
    return setmetatable({
        difficulty = diff,
        team_number = int_opt(req.team_number, 1, 1, 40),
        max_stages = int_opt(req.max_stages, 15, 1, 50),
        skip_story = bool_opt(req.skip_story, true),
        claim_ex_rewards = bool_opt(req.claim_ex_rewards, true),
        use_damage_p = bool_opt(req.use_damage_p, false),
        defense_first_round = bool_opt(req.defense_first_round, false),
        prioritize_skill_3 = bool_opt(req.prioritize_skill_3, false),
        avoid_skill_3 = bool_opt(req.avoid_skill_3, false),
        choice_event_handling = bool_opt(req.choice_event_handling, true),
        max_server_retries = int_opt(req.max_server_retries, 3, 1, 10),
        server_retries = 0,
        stages_done = 0,
        ex_claimed = 0,
        cleared_codes = {},
        cleared_titles = {},
        stopped_reason = nil,
        battle = battle,
    }, EventStageRunner)
end

function EventStageRunner:check_blocking_popup()
    local w, h = frame_size()
    local popup_text = ocr_crop_text(ratio_box(w, h, 0.28, 0.28, 0.72, 0.72))
    local kind = classify_popup(popup_text)
    if kind == "server_error" then
        self.server_retries = self.server_retries + 1
        if self.server_retries > self.max_server_retries then
            log.error("活动任务遇到连续服务器错误，已安全停止")
            local close_pt = Auto.find_language_text("关闭", "close", ratio_box(w, h, 0.30, 0.56, 0.52, 0.74))
            if close_pt then Auto.mouse_click(close_pt) end
            self.stopped_reason = "server_error"
            return "stop"
        end
        log.warning(string.format("检测到服务器错误弹窗，等待后重试 (%d/%d)", self.server_retries, self.max_server_retries))
        Auto.sleep(2.5)
        local retry_pt = Auto.find_language_text("重试", "retry", ratio_box(w, h, 0.48, 0.56, 0.72, 0.74))
        if retry_pt then
            Auto.mouse_click(retry_pt)
        else
            Auto.mouse_click(ratio_pt(w, h, 0.59, 0.64))
        end
        Auto.sleep(2.0)
        return "handled"
    end
    if kind == "stamina_guard" then
        log.warning("检测到体力/狂气消耗或不足弹窗，严禁自动消费狂气，已安全停止")
        local cancel_pt = Auto.find_language_text("取消", "cancel", ratio_box(w, h, 0.25, 0.55, 0.55, 0.78))
            or Auto.find_language_text("关闭", "close", ratio_box(w, h, 0.25, 0.55, 0.55, 0.78))
        if cancel_pt then Auto.mouse_click(cancel_pt) end
        self.stopped_reason = "stamina_guard"
        return "stop"
    end
    if kind == "reward_modal" then
        log.info("检测到奖励领取弹窗，点击确认")
        local confirm_pt = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.36, 0.56, 0.64, 0.78))
        if confirm_pt then
            Auto.mouse_click(confirm_pt)
        else
            Auto.mouse_click(ratio_pt(w, h, 0.50, 0.655))
        end
        Auto.sleep(1.0)
        return "handled"
    end
    if kind == "minigame_reset_confirm" then
        log.warning("检测到重置课程/覆盖成长记录确认框，已自动点击取消以保护存档")
        local cancel_pt = Auto.find_language_text("取消", "cancel", ratio_box(w, h, 0.25, 0.55, 0.55, 0.78))
        Auto.mouse_click(cancel_pt or ratio_pt(w, h, 0.39, 0.68))
        Auto.sleep(0.8)
        -- Tap empty left-side map to dismiss the stage drawer without hitting the map's top-left back arrow.
        Auto.mouse_click(ratio_pt(w, h, 0.22, 0.22))
        Auto.sleep(0.8)
        return "minigame_cleared"
    end
    return "none"
end

function EventStageRunner:navigate_to_stage_map()
    local start_time = Auto.wall_s()
    local last_diag_s = -10
    while true do
        if timed_out(start_time, 90) then
            log.error("进入活动关卡地图超时")
            self.stopped_reason = "enter_timeout"
            return false
        end
        if Auto.take_screenshot() ~= nil then
            local popup = self:check_blocking_popup()
            if popup == "stop" then return false end
            if popup == "handled" then
                -- keep looping
            else
                local w, h = frame_size()
                local pop_mid = ocr_crop_text(ratio_box(w, h, 0.28, 0.28, 0.72, 0.60))
                if to_battle_part.is_underleveled_battle_popup(pop_mid)
                    or is_team_formation_visible()
                    or is_in_battle(w, h)
                then
                    log.info("[ev] 检测到已在编队/低等级确认框/战斗界面，直接衔接战斗")
                    return "combat"
                end
                local stage_map_ok = is_on_stage_map(w, h)
                if stage_map_ok then
                    log.info("已进入活动关卡地图")
                    return true
                end
                local drawer_ok = is_drawer_open(w, h)
                if drawer_ok then
                    log.info("[ev] 关闭关卡抽屉返回地图")
                    Auto.mouse_click(ratio_pt(w, h, 0.073, 0.058))
                    Auto.sleep(1.0)
                else
                    local home_txt = ocr_crop_text(ratio_box(w, h, 0.03, 0.84, 0.96, 0.98))
                    local now_s = Auto.wall_s()
                    if now_s - last_diag_s >= 3.0 then
                        last_diag_s = now_s
                        log.info(string.format("[ev] nav %dx%d home='%s'", w, h, home_txt))
                    end
                    if is_event_home_text(home_txt) then
                        local st_btn = Auto.find_language_text("关卡", "stage", ratio_box(w, h, 0.28, 0.84, 0.45, 0.95))
                        if st_btn then
                            log.info(string.format("[ev] 点击活动关卡按钮(OCR): %d,%d", util.to_int(st_btn[1]), util.to_int(st_btn[2])))
                            Auto.mouse_click(st_btn)
                        else
                            local pt = ratio_pt(w, h, 0.359, 0.885)
                            log.info(string.format("[ev] 点击活动关卡按钮(兜底): %d,%d", pt[1], pt[2]))
                            Auto.mouse_click(pt)
                        end
                        Auto.sleep(1.8)
                    else
                        -- Guard strictly: only treat screen as Drive when Drive menu labels
                        -- (采光 / 镜像迷宫 / 折射轨道) are present; otherwise lobby art triggers dashboard picker!
                        local drive_col_txt = ocr_crop_text(ratio_box(w, h, 0.25, 0.08, 0.45, 0.75))
                        if is_drive_screen_text(drive_col_txt) then
                            local ev_banner = Auto.find_language_text("活动开启", "event", ratio_box(w, h, 0.01, 0.38, 0.26, 0.56))
                            if ev_banner then
                                log.info("[ev] 驾驶席点击活动入口(OCR)")
                                Auto.mouse_click(ev_banner)
                            else
                                log.info("[ev] 驾驶席点击活动入口(兜底)")
                                Auto.mouse_click(ratio_pt(w, h, 0.145, 0.35))
                            end
                            Auto.sleep(1.8)
                        else
                            -- Dismiss accidental lobby dashboard character selector if visible.
                            local picker_txt = ocr_crop_text(ratio_box(w, h, 0.36, 0.12, 0.64, 0.24))
                            if string.find(picker_txt, "人格", 1, true) and string.find(picker_txt, "E.G.O", 1, true) then
                                local cancel_pt = Auto.find_language_text("取消", "cancel", ratio_box(w, h, 0.18, 0.70, 0.50, 0.86))
                                log.info("[ev] 关闭主界面看板角色选择弹窗")
                                Auto.mouse_click(cancel_pt or ratio_pt(w, h, 0.33, 0.785))
                                Auto.sleep(1.0)
                            else
                                local drive_btn = Auto.find_element("home/drive_assets.png", { threshold = 0.78 })
                                if drive_btn then
                                    log.info("[ev] 主界面点击驾驶席")
                                    Auto.mouse_click(drive_btn)
                                    Auto.sleep(1.5)
                                else
                                    Auto.sleep(0.6)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

function EventStageRunner:select_difficulty(diff)
    local target = diff or self.difficulty
    if target == "auto" then return true end
    local xr, yr = pick_difficulty_ratio(target)
    if xr == nil then return true end
    local w, h = frame_size()
    local label_zh = target == "normal" and "NORMAL" or "HARD"
    local hit = Auto.find_text_element(label_zh, ratio_box(w, h, 0.01, 0.77, 0.20, 0.86))
    local pt
    local src
    if hit and type(hit) == "table" and hit[1] and hit[2] then
        pt = { util.to_int(hit[1]), util.to_int(hit[2]) }
        src = "ocr"
    else
        pt = ratio_pt(w, h, xr, yr)
        src = "fallback"
    end
    Auto.mouse_click(pt)
    Auto.sleep(1.5)
    log.info(string.format("活动难度已切换为: %s (%s %d,%d)", string.upper(target), src, pt[1], pt[2]))
    return true
end

function EventStageRunner:claim_ex_progress_rewards()
    if not self.claim_ex_rewards then return 0 end
    local w, h = frame_size()
    local scale = h / 1080.0
    -- Auto.find_regions_by_color expects 2560x1440 ROI/min_area/min_dist coordinates,
    -- and returns centroids in current frame (w x h) pixels.
    -- Keep y2 at 0.100 and x2 at 0.80 so only top-right EX exclamation badges match
    -- (excluding CLEAR stamps/roses below and the red-haired 确认成长 icon at x~0.87).
    local roi1440 = ratio_box(2560, 1440, 0.48, 0.064, 0.80, 0.100)
    local claimed_here = 0
    local tried_x = {}
    for _ = 1, 6 do
        if Auto.take_screenshot() == nil then break end
        -- Guard against false red-dot matches if called while still in combat or loading.
        if is_loading_screen(w, h) or not is_on_stage_map(w, h) then
            break
        end
        local dots = Auto.find_regions_by_color(roi1440, {
            min_area = 25,
            min_dist = 80,
            mask_fn = red_dot_mask,
        })
        local picked = nil
        if type(dots) == "table" then
            for _, cand in ipairs(dots) do
                local seen = false
                for _, tx in ipairs(tried_x) do
                    if math.abs(cand[1] - tx) <= 45 * scale then
                        seen = true
                        break
                    end
                end
                if not seen then
                    picked = cand
                    break
                end
            end
        end
        if picked == nil then
            log.info(string.format("[ev] EX 奖励红点扫描: 未发现未尝试红点 (本次已领=%d)", claimed_here))
            break
        end
        tried_x[#tried_x + 1] = picked[1]
        log.info(string.format("[ev] 发现 EX 奖励红点: %d,%d (候选%d个)", util.to_int(picked[1]), util.to_int(picked[2]), #dots))
        -- Tap slightly left-down of the top-right exclamation dot onto the reward icon.
        Auto.mouse_click({
            util.to_int(picked[1] - 28 * scale),
            util.to_int(picked[2] + 34 * scale),
        })
        Auto.sleep(1.2)
        -- Dismiss reward modal reliably (OCR confirm button first, then safe modal button pos).
        local confirm_btn = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.35, 0.55, 0.65, 0.88))
            or Auto.find_language_text("领取", "claim", ratio_box(w, h, 0.35, 0.55, 0.65, 0.88))
        if confirm_btn then
            Auto.mouse_click(confirm_btn)
        else
            Auto.mouse_click(ratio_pt(w, h, 0.50, 0.655))
        end
        Auto.sleep(1.0)
        Auto.mouse_click(ratio_pt(w, h, 0.50, 0.86))
        Auto.sleep(0.8)
        claimed_here = claimed_here + 1
        self.ex_claimed = self.ex_claimed + 1
        log.info(string.format("已领取活动 EX 进度奖励 (%d)", self.ex_claimed))
    end
    return claimed_here
end

local function is_stage_title_candidate(txt)
    local s = tostring(txt or "")
    if s == "" or #s < 3 then return false end
    local upper = string.upper(s)
    if string.find(upper, "WARN", 1, true)
        or string.find(upper, "HARN", 1, true)
        or string.find(upper, "YARN", 1, true)
        or string.find(upper, "HARH", 1, true)
    then
        return false
    end
    return parse_stage_code(s) == nil
end

local function find_point_by_code_or_title(crop, best_line, best_code, best_title, raw_items)
    local pt = Auto.find_text_element(best_line, crop)
    if (type(pt) ~= "table" or not pt[1]) and best_code then
        pt = Auto.find_text_element(best_code, crop)
    end
    if (type(pt) ~= "table" or not pt[1]) and best_title and best_title ~= "" then
        pt = Auto.find_text_element(best_title, crop)
        if (type(pt) ~= "table" or not pt[1]) and type(raw_items) == "table" then
            for _, rit in ipairs(raw_items) do
                if #rit >= 3 and string.find(best_title, rit, 1, true) then
                    local rpt = Auto.find_text_element(rit, crop)
                    if type(rpt) == "table" and rpt[1] and rpt[2] then
                        pt = rpt
                        break
                    end
                end
            end
        end
    end
    if type(pt) == "table" and pt[1] and pt[2] then
        return { pt[1], pt[2] }
    end
    return nil
end

local function scan_stage_node_full(crop, threshold, cleared_codes, cleared_titles, raw_items)
    local items = ocr_crop_lines(crop, threshold)
    local sample_txts = {}
    local best_line = nil
    local best_code = nil
    local best_title = nil
    local best_order = -1
    for idx, txt in ipairs(items) do
        if #sample_txts < 12 then
            sample_txts[#sample_txts + 1] = txt
        end
        local code = parse_stage_code(txt)
        if code then
            local next_it = items[idx + 1]
            local title = is_stage_title_candidate(next_it) and next_it or nil
            local skip_code = type(cleared_codes) == "table" and cleared_codes[code] == true
            local skip_title = title ~= nil and type(cleared_titles) == "table" and cleared_titles[title] == true
            if not skip_code and not skip_title then
                local ord = parse_stage_order(code)
                if ord >= best_order then
                    best_order = ord
                    best_line = txt
                    best_code = code
                    best_title = title
                end
            end
        end
    end
    if best_line then
        local pt = find_point_by_code_or_title(crop, best_line, best_code, best_title, raw_items or items)
        if pt then
            return pt, best_code, sample_txts, best_title
        end
    end
    return nil, best_code, sample_txts, best_title
end

function EventStageRunner:find_current_stage_node()
    local w, h = frame_size()
    -- Cover nearly full map (below top EX bar, above bottom nav bar) so edge nodes like 8.5-4/8.5-5 are caught.
    local crop = ratio_box(w, h, 0.03, 0.12, 0.96, 0.86)
    local raw_items = ocr_crop_lines(crop, nil)
    local pt1, code1, txts1, title1 = scan_stage_node_full(crop, nil, self.cleared_codes, self.cleared_titles, raw_items)
    local pt2, code2, txts2, title2 = scan_stage_node_full(crop, 125, self.cleared_codes, self.cleared_titles, raw_items)
    local pt3, code3, txts3, title3 = scan_stage_node_full(crop, 175, self.cleared_codes, self.cleared_titles, raw_items)

    -- Pick whichever pass sees the highest stage number (avoids clicking an older stage
    -- when the newest stage label is only legible under binarization).
    local best_pt, best_code, best_title, best_ord = nil, nil, nil, -1
    local passes = {
        { pt1, code1, title1 },
        { pt2, code2, title2 },
        { pt3, code3, title3 },
    }
    for _, p in ipairs(passes) do
        local c_pt, c_code, c_title = p[1], p[2], p[3]
        local ord = c_code and parse_stage_order(c_code) or -1
        if c_pt ~= nil and ord > best_ord then
            best_pt, best_code, best_title, best_ord = c_pt, c_code, c_title, ord
        end
    end
    local pt, code, title = best_pt, best_code, best_title
    if code == nil then
        for _, p in ipairs(passes) do
            if p[2] ~= nil then
                code, title = p[2], p[3]
                break
            end
        end
    end

    if pt then
        local scale = h / 1080.0
        if pt[2] > h * 0.78 then
            pt = { pt[1], math.max(util.to_int(h * 0.25), util.to_int(pt[2] - 58 * scale)) }
        end
        log.info(string.format("[ev] 地图节点候选: raw=%s t125=%s t175=%s -> pick=%s", tostring(code1 or "nil"), tostring(code2 or "nil"), tostring(code3 or "nil"), tostring(code or "nil")))
        return pt, code, title
    end
    if code1 == nil and code2 == nil and code3 == nil then
        log.info(string.format("[ev] 地图节点 OCR 未命中, raw=[%s] t125=[%s] t175=[%s]", table.concat(txts1, " | "), table.concat(txts2, " | "), table.concat(txts3, " | ")))
    else
        log.info(string.format("[ev] 地图节点已识别但无法定位点击: code=%s title=%s raw=[%s] t125=[%s] t175=[%s]", tostring(code or "nil"), tostring(title or "nil"), table.concat(txts1, " | "), table.concat(txts2, " | "), table.concat(txts3, " | ")))
    end
    return nil, code, title
end

function EventStageRunner:skip_story_until_exit(timeout_s)
    local start_time = Auto.wall_s()
    local limit = timeout_s or 90
    local last_diag_s = -10
    while true do
        if timed_out(start_time, limit) then
            log.warning("等待活动剧情/结算结束超时")
            return false
        end
        if Auto.take_screenshot() == nil then
            Auto.sleep(0.4)
        else
            local popup = self:check_blocking_popup()
            if popup == "stop" then return false end
            if popup == "handled" or popup == "minigame_cleared" then
                Auto.sleep(0.5)
            else
                local w, h = frame_size()
                if not is_loading_screen(w, h) and (is_on_stage_map(w, h) or is_team_formation_visible() or is_in_battle(w, h)) then
                    return true
                end
                if Auto.click_element("battle/battle_finish_confirm_assets.png", { threshold = 0.75 }) then
                    Auto.sleep(1.0)
                elseif self.skip_story then
                    if Auto.click_element("scenes/story_skip_confirm_assets.png", { threshold = 0.72 }) then
                        Auto.sleep(1.0)
                    elseif Auto.click_element("scenes/story_skip_assets.png", { threshold = 0.72 })
                        or Auto.click_element("event/skip_assets.png", { threshold = 0.72 })
                    then
                        Auto.sleep(0.7)
                    else
                        local pop_txt = ocr_crop_text(ratio_box(w, h, 0.25, 0.26, 0.75, 0.74))
                        if string.find(pop_txt, "跳过", 1, true) or string.find(string.lower(pop_txt), "skip", 1, true) then
                            local confirm_pt = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.48, 0.60, 0.72, 0.76))
                            Auto.mouse_click(confirm_pt or ratio_pt(w, h, 0.594, 0.671))
                            Auto.sleep(1.0)
                        else
                            local top_bar = string.upper(ocr_crop_text(ratio_box(w, h, 0.66, 0.02, 0.90, 0.12)))
                            if string.find(top_bar, "AUTO", 1, true) then
                                Auto.mouse_click(ratio_pt(w, h, 0.690, 0.063))
                                Auto.sleep(0.7)
                            elseif Auto.click_element("scenes/story_meun_assets.png", { threshold = 0.68 }) then
                                Auto.sleep(0.6)
                            else
                                local has_dialogue = ocr_crop_text(ratio_box(w, h, 0.20, 0.80, 0.80, 0.96)) ~= ""
                                local has_loc = ocr_crop_text(ratio_box(w, h, 0.01, 0.02, 0.20, 0.12)) ~= ""
                                if has_dialogue and has_loc then
                                    Auto.mouse_click(ratio_pt(w, h, 0.932, 0.063))
                                    Auto.sleep(0.6)
                                    Auto.mouse_click(ratio_pt(w, h, 0.690, 0.063))
                                    Auto.sleep(0.6)
                                else
                                    local btn = Auto.find_language_text("确认", "confirm", ratio_box(w, h, 0.30, 0.55, 0.96, 0.96))
                                        or Auto.find_language_text("继续", "continue", ratio_box(w, h, 0.30, 0.55, 0.96, 0.96))
                                    if btn then
                                        Auto.mouse_click(btn)
                                        Auto.sleep(0.8)
                                    else
                                        local elapsed = Auto.wall_s() - start_time
                                        if elapsed - last_diag_s >= 10 then
                                            last_diag_s = elapsed
                                            log.info(string.format("[ev] wait_exit(%.0fs): mid='%s'", elapsed, string.sub(pop_txt, 1, 80)))
                                        end
                                        Auto.mouse_click(ratio_pt(w, h, 0.50, 0.60))
                                        Auto.sleep(0.6)
                                    end
                                end
                            end
                        end
                    end
                else
                    Auto.sleep(0.8)
                end
            end
        end
    end
end

local function pan_map_for_next_stage(w, h, step)
    -- Moderate drags (~28-36% viewport) keep adjacent nodes overlapping so OCR never skips past them,
    -- followed by pull-down / pull-left recovery sweeps in case the camera reaches a map edge.
    local plans = {
        { 0.72, 0.36, -0.30,  0.16 }, -- step 1: slight up-right
        { 0.72, 0.50, -0.32,  0.00 }, -- step 2: right
        { 0.72, 0.62, -0.30, -0.18 }, -- step 3: slight down-right
        { 0.50, 0.32,  0.00,  0.34 }, -- step 4: pull map down (reveal top-edge nodes)
        { 0.50, 0.68,  0.00, -0.40 }, -- step 5: pull map up (reveal bottom-edge nodes)
        { 0.30, 0.50,  0.42,  0.00 }, -- step 6: pull map right (back from right edge)
        { 0.30, 0.42,  0.42,  0.22 }, -- step 7: pull down-right (back to center-left)
        { 0.72, 0.48, -0.34,  0.12 }, -- step 8: sweep up-right again
    }
    local p = plans[((step - 1) % #plans) + 1]
    local sx, sy = util.to_int(w * p[1]), util.to_int(h * p[2])
    local dx, dy = util.to_int(w * p[3]), util.to_int(h * p[4])
    log.info(string.format("[ev] 平移活动地图寻找后续关卡 (step=%d drag %d,%d d=%d,%d)", step, sx, sy, dx, dy))
    Auto.mouse_drag({ sx, sy }, { dx = dx, dy = dy, drag_time = 0.30 })
    Auto.sleep(0.8)
end

function EventStageRunner:fight_until_exit()
    for attempt = 1, 3 do
        local battle_ok = self.battle:fight({
            use_damage_p = self.use_damage_p,
            defense_first_round = self.defense_first_round,
            prioritize_skill_3 = self.prioritize_skill_3,
            avoid_skill_3 = self.avoid_skill_3,
            choice_event_handling = self.choice_event_handling,
        })
        if battle_ok == false then
            return false
        end
        self:skip_story_until_exit(60)
        if Auto.take_screenshot() == nil then
            return true
        end
        local w, h = frame_size()
        if not is_in_battle(w, h) and not is_loading_screen(w, h) then
            return true
        end
        log.info(string.format("[ev] 战斗尚未完全退出，继续接管战斗 (%d/3)", attempt))
    end
    return true
end

function EventStageRunner:run_single_stage()
    local w, h = frame_size()
    -- Settle after story/battle transition: wait through loading screens and reward modals.
    local settle_start = Auto.wall_s()
    local settle_deadline = settle_start + 18
    local logged_settle = false
    while Auto.wall_s() < settle_deadline do
        if Auto.take_screenshot() == nil then
            Auto.sleep(0.4)
        else
            local popup = self:check_blocking_popup()
            if popup == "stop" then return "stop" end
            if popup == "handled" then
                Auto.sleep(0.6)
            elseif is_loading_screen(w, h) then
                if not logged_settle and Auto.wall_s() - settle_start >= 4 then
                    logged_settle = true
                    log.info("[ev] settle: 等待加载界面结束")
                end
                Auto.sleep(0.8)
            elseif is_team_formation_visible() or is_in_battle(w, h) then
                break
            elseif is_on_stage_map(w, h) or is_drawer_open(w, h) then
                break
            else
                if not logged_settle and Auto.wall_s() - settle_start >= 4 then
                    logged_settle = true
                    log.info("[ev] settle: 等待地图/抽屉/战斗界面")
                end
                Auto.sleep(0.6)
            end
        end
    end

    if Auto.take_screenshot() == nil then return "retry" end
    local popup = self:check_blocking_popup()
    if popup == "stop" then return "stop" end
    if popup == "handled" then return "retry" end
    if is_loading_screen(w, h) then return "retry" end

    if to_battle_part.confirm_underleveled_battle_popup() then
        if self:fight_until_exit() == false then
            self.stopped_reason = "battle_failed"
            return "stop"
        end
        return "cleared"
    end
    if is_team_formation_visible() then
        log.info(string.format("检测到已在编队页，选择编队 #%d", self.team_number))
        team_formation.select_battle_team(self.team_number)
        Auto.sleep(0.8)
        if self.battle:to_battle() == false then
            log.error("活动关卡未能进入战斗")
            self.stopped_reason = "to_battle_failed"
            return "stop"
        end
        if self:fight_until_exit() == false then
            self.stopped_reason = "battle_failed"
            return "stop"
        end
        return "cleared"
    end
    if is_in_battle(w, h) then
        if self:fight_until_exit() == false then
            self.stopped_reason = "battle_failed"
            return "stop"
        end
        return "cleared"
    end

    local active_code = nil
    local active_title = nil
    if not is_drawer_open(w, h) then
        if not is_on_stage_map(w, h) then
            return "retry"
        end
        local pt, code, title = self:find_current_stage_node()
        if not pt then
            -- Confirm once after a short settle to avoid false completion during animations.
            Auto.sleep(1.2)
            if Auto.take_screenshot() ~= nil then
                local p2 = self:check_blocking_popup()
                if p2 == "stop" then return "stop" end
                if p2 == "handled" or p2 == "minigame_cleared" or is_loading_screen(w, h) then return "retry" end
                pt, code, title = self:find_current_stage_node()
            end
        end
        if not pt or (title and is_minigame_text(title)) then
            -- Pan across the map with overlapping steps and edge-recovery sweeps.
            for pan_step = 1, 8 do
                pan_map_for_next_stage(w, h, pan_step)
                if Auto.take_screenshot() == nil then break end
                local px, pc, ptitle = self:find_current_stage_node()
                if px and not (ptitle and is_minigame_text(ptitle)) then
                    pt, code, title = px, pc, ptitle
                    break
                end
            end
        end
        if not pt and title and is_minigame_text(title) then
            log.warning(string.format("检测到养成/课程小游戏关卡 %s %s，已安全暂停供手动处理", tostring(code or "?"), title))
            self.stopped_reason = "minigame_pause"
            return "stop"
        end
        if not pt then
            log.info("活动地图上未检测到可进入关卡节点，当前难度可能已全部通关")
            return "done"
        end
        if title and is_minigame_text(title) then
            log.warning(string.format("检测到养成/课程小游戏关卡 %s %s，已安全暂停供手动处理", tostring(code or "?"), title))
            self.stopped_reason = "minigame_pause"
            return "stop"
        end
        active_code = code
        active_title = title
        log.info(string.format("点击活动关卡节点: %s (%d, %d)", tostring(code or "?"), util.to_int(pt[1]), util.to_int(pt[2])))
        Auto.mouse_click({ pt[1], pt[2] })
        Auto.sleep(1.4)
        if Auto.take_screenshot() == nil then return "retry" end
        local full_txt = ocr_crop_text(ratio_box(w, h, 0.25, 0.15, 0.98, 0.85))
        if is_minigame_text(full_txt) and not is_drawer_open(w, h) then
            log.warning("检测到养成/课程类非标准小游戏关卡，已安全暂停供手动处理")
            self.stopped_reason = "minigame_pause"
            return "stop"
        end
    else
        local drawer_title = ocr_crop_text(ratio_box(w, h, 0.50, 0.34, 0.90, 0.48))
        active_code = parse_stage_code(drawer_title)
        if active_code and self.cleared_codes[active_code] == true then
            log.info(string.format("[ev] 抽屉显示已通关关卡 %s，关闭并向右平移寻找下一关", active_code))
            Auto.mouse_click(ratio_pt(w, h, 0.22, 0.22))
            Auto.sleep(0.8)
            pan_map_for_next_stage(w, h, 1)
            return "skip_cleared"
        end
    end

    -- Wait briefly and click right-side 进入 / 至战斗 button inside stage drawer.
    local enter_btn = Auto.find_language_text("进入", "enter", ratio_box(w, h, 0.76, 0.66, 0.98, 0.86))
        or Auto.find_language_text("至战斗", "to battle", ratio_box(w, h, 0.76, 0.66, 0.98, 0.86))
    if enter_btn then
        Auto.mouse_click(enter_btn)
    elseif is_drawer_open(w, h) then
        Auto.mouse_click(ratio_pt(w, h, 0.885, 0.755))
    else
        return "retry"
    end
    Auto.sleep(2.0)

    -- Classify outcome: stamina popup, story cutscene, team formation, battle, or mini-game.
    local wait_start = Auto.wall_s()
    while true do
        if timed_out(wait_start, 40) then
            log.warning("点击进入关卡后等待界面切换超时")
            self.stopped_reason = "stage_enter_timeout"
            return "stop"
        end
        if Auto.take_screenshot() ~= nil then
            local p = self:check_blocking_popup()
            if p == "stop" then return "stop" end
            if p == "minigame_cleared" then
                if active_code then self.cleared_codes[active_code] = true end
                if active_title then self.cleared_titles[active_title] = true end
                log.info(string.format("[ev] 已跳过已通关养成关卡 %s，向右平移寻找后续关卡", tostring(active_code or "?")))
                pan_map_for_next_stage(w, h, 1)
                return "skip_cleared"
            elseif p == "handled" then
                Auto.sleep(0.5)
            elseif is_team_formation_visible() then
                log.info(string.format("活动关卡进入编队页，选择编队 #%d", self.team_number))
                team_formation.select_battle_team(self.team_number)
                Auto.sleep(0.8)
                if self.battle:to_battle() == false then
                    log.error("活动关卡未能进入战斗")
                    self.stopped_reason = "to_battle_failed"
                    return "stop"
                end
                if self:fight_until_exit() == false then
                    log.warning("活动战斗未能正常获胜或超时")
                    self.stopped_reason = "battle_failed"
                    return "stop"
                end
                if active_code then self.cleared_codes[active_code] = true end
                if active_title then self.cleared_titles[active_title] = true end
                return "cleared"
            elseif is_in_battle(w, h) then
                if self:fight_until_exit() == false then
                    self.stopped_reason = "battle_failed"
                    return "stop"
                end
                if active_code then self.cleared_codes[active_code] = true end
                if active_title then self.cleared_titles[active_title] = true end
                return "cleared"
            elseif not is_loading_screen(w, h) and is_on_stage_map(w, h) then
                -- Stage completed or returned directly.
                if active_code then self.cleared_codes[active_code] = true end
                if active_title then self.cleared_titles[active_title] = true end
                return "cleared"
            else
                local txt = ocr_crop_text(ratio_box(w, h, 0.05, 0.05, 0.96, 0.90))
                if is_minigame_text(txt) then
                    log.warning("已进入活动养成小游戏界面，暂不自动乱点，已安全暂停")
                    self.stopped_reason = "minigame_pause"
                    return "stop"
                end
                -- Assume story cutscene if skip/menu controls are present or dialogue+location plaque shows.
                local top_bar = string.upper(ocr_crop_text(ratio_box(w, h, 0.66, 0.02, 0.90, 0.12)))
                local has_story_ui = Auto.find_element("scenes/story_skip_assets.png", { threshold = 0.72 })
                    or Auto.find_element("scenes/story_meun_assets.png", { threshold = 0.68 })
                    or Auto.find_element("event/skip_assets.png", { threshold = 0.72 })
                    or Auto.find_language_text("跳过", "skip", ratio_box(w, h, 0.76, 0.02, 0.98, 0.14))
                    or string.find(top_bar, "AUTO", 1, true) ~= nil
                if not has_story_ui then
                    local has_dialogue = ocr_crop_text(ratio_box(w, h, 0.20, 0.80, 0.80, 0.96)) ~= ""
                    local has_loc = ocr_crop_text(ratio_box(w, h, 0.01, 0.02, 0.20, 0.12)) ~= ""
                    has_story_ui = has_dialogue and has_loc
                end
                if has_story_ui then
                    log.info("活动关卡为剧情节点，执行跳过/等待剧情")
                    if self:skip_story_until_exit(90) then
                        if active_code then self.cleared_codes[active_code] = true end
                        if active_title then self.cleared_titles[active_title] = true end
                        return "cleared"
                    end
                    self.stopped_reason = "story_timeout"
                    return "stop"
                end
                Auto.sleep(0.7)
            end
        end
    end
end

function EventStageRunner:run()
    lifecycle.init_game()
    Auto.set_win()
    auto_mod.path_manager.initialize_paths(false)
    Auto.clear_img_cache()
    self.server_retries = 0
    self.stages_done = 0
    self.ex_claimed = 0
    self.stopped_reason = nil

    log.info(string.format(
        "开始执行活动推图: difficulty=%s team=%d max_stages=%d skip_story=%s claim_ex=%s",
        self.difficulty,
        self.team_number,
        self.max_stages,
        tostring(self.skip_story),
        tostring(self.claim_ex_rewards)
    ))

    local nav_state = self:navigate_to_stage_map()
    if not nav_state then
        return false
    end

    if nav_state ~= "combat" then
        -- Dismiss any lingering reward modal before switching tabs / reading EX badges.
        local function wait_clear_overlays()
            for _ = 1, 4 do
                if Auto.take_screenshot() == nil then break end
                local p = self:check_blocking_popup()
                if p == "stop" then return false end
                if p == "none" then break end
            end
            return true
        end
        if not wait_clear_overlays() then
            return false
        end

        self:select_difficulty(self.difficulty)
        if self.claim_ex_rewards then
            self:claim_ex_progress_rewards()
        end
    end

    local idle_retries = 0
    while self.stages_done < self.max_stages do
        local st = self:run_single_stage()
        if st == "cleared" then
            self.stages_done = self.stages_done + 1
            idle_retries = 0
            log.info(string.format("活动关卡完成进度: %d/%d", self.stages_done, self.max_stages))
            if self.claim_ex_rewards then
                self:claim_ex_progress_rewards()
            end
        elseif st == "skip_cleared" then
            idle_retries = 0
            Auto.sleep(0.5)
        elseif st == "done" then
            break
        elseif st == "stop" then
            break
        else
            idle_retries = idle_retries + 1
            if idle_retries >= 3 then
                log.warning("活动关卡连续重试未推进，已安全停止")
                self.stopped_reason = "stalled"
                break
            end
            Auto.sleep(1.0)
        end
    end

    -- Check NORMAL EX rewards only after finishing HARD so switching tabs never resets HARD camera up front.
    if self.stopped_reason == nil and self.claim_ex_rewards and self.difficulty == "hard" then
        self:select_difficulty("normal")
        self:claim_ex_progress_rewards()
    end

    if self.stopped_reason == nil and self.stages_done == 0 then
        log.info("活动推图结束（未发现可推进关卡）")
    else
        log.info(string.format(
            "活动推图结束: cleared=%d ex_claimed=%d stop=%s",
            self.stages_done,
            self.ex_claimed,
            tostring(self.stopped_reason or "completed")
        ))
    end
    return self.stopped_reason == nil
end

M.EventStageRunner = EventStageRunner
M.new = EventStageRunner.new
M.is_in_battle = is_in_battle
M.back_init_menu = back_init_menu_mod.back_init_menu

util.register("shared.event.event_stages", M)
return M
