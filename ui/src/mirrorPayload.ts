import type { SystemName, TeamRecord } from "./types";

/** 0-based index matching games/limbus/shared/runtime/game_const.lua `all_systems`. */
export const MIRROR_SYSTEM_INDEX: Record<SystemName, number> = {
  burn: 0,
  bleed: 1,
  tremor: 2,
  rupture: 3,
  poise: 4,
  sinking: 5,
  charge: 6,
  slash: 7,
  pierce: 8,
  blunt: 9,
};

export const MIRROR_SHOP_STRATEGY_INDEX: Record<string, number> = {
  skip_shop: 0,
  balanced: 1,
  save_cost: 1,
  aggressive_fuse: 2,
};

export const MIRROR_REWARD_CARD_INDEX: Record<string, number> = {
  system_first: 3,
  cost_first: 2,
  tier_first: 1,
};

export interface MirrorTeamStartPayload {
  queue_slot?: number;
  team_number: number;
  team_system: number;
  difficulty_limit: "all" | "normal" | "hard";
  strategy_id: string;
  route_id: string;
  floor_count?: number;
  defense_for_solo: boolean;
  defense_for_solo_turns: number;
  normal_defense_turns: number;
  focused_defense_turns: number;
  defeat_limit: number;
  use_damage_p: boolean;
  avoid_skill_3: boolean;
  prioritize_skill_3: boolean;
  re_formation_each_floor: boolean;
  use_team_code: boolean;
  team_code: string;
  sinner_order: number[];
  opening_items: boolean;
  opening_items_system: number;
  opening_items_select: number;
  use_starlight: boolean;
  starlight_auto_tier: boolean;
  opening_bonus: number[];
  observe_ego_gift: boolean;
  observe_ego_gift_selected: string[];
  shop_strategy: number;
  shop_allow_starlight_fuse: boolean;
  ignore_shop: number[];
  do_not_buy: boolean;
  do_not_fuse: boolean;
  do_not_enhance: boolean;
  do_not_sell: boolean;
  do_not_heal: boolean;
  only_system_fuse: boolean;
  max_keyword_refresh: number;
  max_normal_refresh: number;
  discard_systems: string[];
  second_system: boolean;
  second_system_select: number;
  second_system_setting: number;
  second_system_start_floor: number;
  second_system_action: number[];
  reward_cards: boolean;
  reward_cards_select: number;
  skill_replacement: boolean;
  skill_replacement_select: number;
  skill_replacement_mode: number;
}

export interface MirrorStartPayload extends Partial<MirrorTeamStartPayload> {
  task_id: "mirror_dungeon";
  set_mirror_count: number;
  hard_mirror: boolean;
  infinite_dungeons?: boolean;
  no_weekly_bonuses?: boolean;
  floor_3_exit?: boolean;
  save_rewards?: boolean;
  hard_mirror_single_bonuses?: boolean;
  select_event_pack?: boolean;
  skip_event_pack?: boolean;
  re_claim_rewards?: boolean;
  not_skip_whitegossypium?: boolean;
  fight_to_last_man?: boolean;
  trial_strategy?: string;
  achievement_mode?: string;
  allow_coin_power_trial?: boolean;
  screenshot_interval_ms: number;
  mouse_action_interval_ms: number;
  rotation_teams?: MirrorTeamStartPayload[];
}

function buildSinnerOrder(team: TeamRecord): number[] {
  const order = new Array<number>(12).fill(0);
  for (const s of team.loadouts) {
    if (s.sinnerId >= 1 && s.sinnerId <= 12) {
      order[s.sinnerId - 1] = s.order > 0 ? Math.floor(s.order) : 0;
    }
  }
  return order;
}

function normalizeList(raw: readonly number[], len: number, maxVal: number): number[] {
  const out = new Array<number>(len).fill(0);
  for (let i = 0; i < Math.min(len, raw.length); i++) {
    const n = Math.floor(Number(raw[i]) || 0);
    out[i] = Math.max(0, Math.min(maxVal, n));
  }
  return out;
}

export function teamRecordToMirrorPayload(
  team: TeamRecord,
  options?: { queueSlot?: number; shareGameSlotForTeamCode?: boolean },
): MirrorTeamStartPayload {
  const m = team.mirror;
  const st = team.strategy;
  const hasCode = Boolean(team.code && team.code.trim().length > 0);
  const useTeamCode = hasCode;
  const shareSlot = Boolean(options?.shareGameSlotForTeamCode) && useTeamCode;
  const discardSystems = (Object.entries(m.discardSystems) as [SystemName, boolean][])
    .filter(([, enabled]) => Boolean(enabled))
    .map(([sys]) => sys);

  const strategyId = st.strategyId || "standard_winrate";
  const defenseForSolo =
    strategyId === "ryoshu_pseudo_solo" || m.defenseStrategy === "ryoshuSolo";
  const observeGifts = m.observeGifts.filter((g) => g.trim().length > 0);
  const useStarlight = Boolean(m.useStarlight);
  const shopStrategy = MIRROR_SHOP_STRATEGY_INDEX[m.shopStrategy] ?? 1;
  const rewardCardSelect = MIRROR_REWARD_CARD_INDEX[m.rewardCardPriority] ?? 3;
  const secondSystemAction = [
    m.secondSystemFuseIV ? 1 : 0,
    m.secondSystemBuy ? 1 : 0,
    m.secondSystemReward ? 1 : 0,
    m.secondSystemUpgrade ? 1 : 0,
  ];

  return {
    ...(options?.queueSlot !== undefined ? { queue_slot: Math.max(1, Math.floor(options.queueSlot)) } : {}),
    team_number: shareSlot ? 1 : Math.max(1, Math.floor(team.number || 1)),
    team_system: MIRROR_SYSTEM_INDEX[team.system] ?? 4,
    difficulty_limit: team.difficultyLimit === "normal" || team.difficultyLimit === "hard" ? team.difficultyLimit : "all",
    strategy_id: strategyId,
    route_id: m.routeId || "",
    floor_count: m.floorCount === 15 ? 15 : 5,
    defense_for_solo: defenseForSolo,
    defense_for_solo_turns: Math.max(0, Math.floor(st.soloFallbackTurns ?? 5)),
    normal_defense_turns: Math.max(0, Math.floor(st.normalDefenseTurns ?? 0)),
    focused_defense_turns: Math.max(0, Math.floor(st.focusedDefenseTurns ?? 0)),
    defeat_limit: Math.max(1, Math.floor(st.defeatLimit ?? (defenseForSolo ? 1 : 5))),
    use_damage_p: st.autoPMode === "damage" || Boolean(m.useDamageP),
    avoid_skill_3: st.skillBias === "avoid_s3" || Boolean(m.avoidSkill3),
    prioritize_skill_3: st.skillBias === "prioritize_s3" || Boolean(m.prioritizeSkill3),
    re_formation_each_floor: Boolean(m.reFormationEachFloor),
    use_team_code: useTeamCode,
    team_code: hasCode ? team.code.trim() : "",
    sinner_order: buildSinnerOrder(team),
    opening_items: Boolean(m.openingItems),
    opening_items_system: MIRROR_SYSTEM_INDEX[m.openingItemsSystem] ?? (MIRROR_SYSTEM_INDEX[team.system] ?? 4),
    opening_items_select: Math.max(0, Math.floor(m.openingItemsSelect ?? 0)),
    use_starlight: useStarlight,
    starlight_auto_tier: useStarlight,
    opening_bonus: useStarlight ? normalizeList(m.starlightLevels, 10, 3) : new Array<number>(10).fill(0),
    observe_ego_gift: useStarlight && observeGifts.length > 0,
    observe_ego_gift_selected: useStarlight ? observeGifts : [],
    shop_strategy: shopStrategy,
    shop_allow_starlight_fuse: false,
    ignore_shop: normalizeList(m.ignoreShop, 5, 1),
    do_not_buy: Boolean(m.doNotBuy),
    do_not_fuse: Boolean(m.doNotFuse),
    do_not_enhance: Boolean(m.doNotEnhance),
    do_not_sell: Boolean(m.doNotSell),
    do_not_heal: Boolean(m.doNotHeal),
    only_system_fuse: Boolean(m.onlySystemFuse),
    max_keyword_refresh: Math.max(0, Math.floor(m.maxKeywordRefresh ?? 0)),
    max_normal_refresh: Math.max(0, Math.floor(m.maxNormalRefresh ?? 0)),
    discard_systems: discardSystems,
    second_system: Boolean(m.secondSystemEnabled),
    second_system_select: MIRROR_SYSTEM_INDEX[m.secondSystem] ?? 0,
    second_system_setting: 1,
    second_system_start_floor: Math.max(1, Math.min(15, Math.floor(m.secondSystemStartFloor ?? 2))),
    second_system_action: secondSystemAction,
    reward_cards: true,
    reward_cards_select: rewardCardSelect,
    skill_replacement: Boolean(m.skillReplacement),
    skill_replacement_select: Math.max(0, Math.floor(m.skillReplacementSelect ?? 0)),
    skill_replacement_mode: Math.max(0, Math.min(4, Math.floor(m.skillReplacementMode ?? 0))),
  };
}

export interface BuildMirrorStartOptions {
  rotationTeams: readonly TeamRecord[];
  fallbackTeam?: TeamRecord | null;
  mirrorCount: number;
  hardMirror: boolean;
  infiniteDungeons?: boolean;
  noWeeklyBonuses?: boolean;
  floor3Exit?: boolean;
  saveRewards?: boolean;
  hardMirrorSingleBonuses?: boolean;
  selectEventPack?: boolean;
  skipEventPack?: boolean;
  reClaimRewards?: boolean;
  notSkipWhitegossypium?: boolean;
  fightToLastMan?: boolean;
  trialStrategy?: string;
  achievementMode?: string;
  allowCoinPowerTrial?: boolean;
  screenshotIntervalMs: number;
  mouseActionIntervalMs: number;
}

export function buildMirrorStartPayload(opts: BuildMirrorStartOptions): MirrorStartPayload {
  const base: MirrorStartPayload = {
    task_id: "mirror_dungeon",
    set_mirror_count: Math.max(1, Math.floor(opts.mirrorCount || 1)),
    hard_mirror: Boolean(opts.hardMirror),
    ...(opts.infiniteDungeons ? { infinite_dungeons: true } : {}),
    ...(opts.noWeeklyBonuses ? { no_weekly_bonuses: true } : {}),
    ...(opts.floor3Exit ? { floor_3_exit: true } : {}),
    ...(opts.saveRewards ? { save_rewards: true } : {}),
    ...(opts.hardMirrorSingleBonuses ? { hard_mirror_single_bonuses: true } : {}),
    ...(opts.selectEventPack ? { select_event_pack: true } : {}),
    ...(opts.skipEventPack ? { skip_event_pack: true } : {}),
    ...(opts.reClaimRewards ? { re_claim_rewards: true } : {}),
    ...(opts.notSkipWhitegossypium ? { not_skip_whitegossypium: true } : {}),
    ...(opts.fightToLastMan ? { fight_to_last_man: true } : {}),
    ...(opts.trialStrategy && opts.trialStrategy !== "auto" ? { trial_strategy: opts.trialStrategy } : {}),
    ...(opts.achievementMode && opts.achievementMode !== "none" ? { achievement_mode: opts.achievementMode } : {}),
    ...(opts.allowCoinPowerTrial ? { allow_coin_power_trial: true } : {}),
    screenshot_interval_ms: Math.max(50, Math.floor(opts.screenshotIntervalMs || 200)),
    mouse_action_interval_ms: Math.max(0, Math.floor(opts.mouseActionIntervalMs || 90)),
  };

  if (opts.rotationTeams.length >= 2) {
    return {
      ...base,
      rotation_teams: opts.rotationTeams.map((team, idx) =>
        teamRecordToMirrorPayload(team, {
          queueSlot: team.number > 0 ? team.number : idx + 1,
          shareGameSlotForTeamCode: true,
        }),
      ),
    };
  }

  const single = opts.rotationTeams[0] ?? opts.fallbackTeam ?? null;
  if (!single) return base;
  return {
    ...base,
    ...teamRecordToMirrorPayload(single),
  };
}
