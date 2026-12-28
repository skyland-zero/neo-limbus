export type NavPage =
  | "home"
  | "task"
  | "teams"
  | "theme-packs"
  | "stats"
  | "settings";

export type CompactTaskTab = "config" | "monitor";
export type ColorSchemePref = "light" | "dark" | "system";
export type DataMode = "mock" | "real";
export type LanguagePref = "zhCn" | "enUs";
export type HumanInputPreset = "fast" | "balanced" | "relaxed";

export interface HumanPersonaSummary {
  id: string;
  speedFactor: number;
  arcBias: number;
  arcAmp: number;
  overshootRate: number;
  clickHoldMeanMs: number;
  tremorFreqHz: number;
  sampleHz: number;
}

export type TaskGroup = "战斗" | "日常" | "工具";

export type OptionKind = "select" | "switch" | "number" | "text";

export interface OptionChoice {
  value: string;
  label: string;
}

export interface OptionDef {
  key: string;
  label: string;
  kind: OptionKind;
  defaultValue: string;
  section?: string;
  advanced?: boolean;
  summary?: boolean;
  help?: string;
  min?: number;
  max?: number;
  step?: number;
  choices?: OptionChoice[] | (() => OptionChoice[]);
}

export interface TaskMeta {
  id: string;
  name: string;
  description: string;
  group: TaskGroup;
  pinned?: boolean;
  queueable?: boolean;
  defaultEnabled?: boolean;
  isPreviewTask?: boolean;
  options: OptionDef[];
}

export interface LogEntry {
  id: number;
  time: string;
  level: "info" | "warn" | "error";
  message: string;
}

export type ChildStage =
  | "idle"
  | "starting"
  | "connecting"
  | "logging_in"
  | "connected"
  | "disconnected"
  | "closed"
  | "logged_off"
  | "logoff_failed"
  | "error";

export type ViewMode = "none" | "shown" | "parked";

export interface AfterCompletionConfig {
  actions: string[];
  power: string;
  keep: boolean;
}

export interface RunMetrics {
  currentRun: number;
  targetRuns: number;
  floor: number;
  maxFloor: number;
  turn: number;
  elapsedSec: number;
  startedAtMs: number | null;
}

export type TaskRunSource = "queue" | "single";

export interface TaskStatus {
  running: boolean;
  taskId: string;
  taskName: string;
  stage: string;
  progress: number | null;
  source?: TaskRunSource;
  queueIndex?: number;
  queueTotal?: number;
}

export type TeamPurpose = "mirror" | "luxcavation" | "general";
export type TeamSource = "code" | "manual";
export type TeamsSubView = "roster" | "rotation" | "daily";
export type TeamEditorTab = "basic" | "combat" | "route" | "opening";

export interface RotationOverlap {
  teamAId: string;
  teamBId: string;
  isWrap: boolean;
  identityIds: string[];
}

export type StrategyId =
  | "standard_winrate"
  | "fast_damage_p"
  | "prioritize_s3"
  | "avoid_s3"
  | "first_turn_defense"
  | "opening_defense_split"
  | "all_defense"
  | "ryoshu_pseudo_solo";

export type AutoPMode = "winrate" | "damage";
export type SkillBias = "auto" | "prioritize_s3" | "avoid_s3";

export interface TeamStrategyConfig {
  strategyId: StrategyId;
  autoPMode: AutoPMode;
  skillBias: SkillBias;
  normalDefenseTurns: number;
  focusedDefenseTurns: number;
  soloFallbackTurns: number;
  avoidUnknownEvents: boolean;
  defeatLimit: 1 | 5;
}

export interface SinnerLoadout {
  sinnerId: number; // 1..12
  identityId: string; // e.g. "10415"
  order: number; // 0 = bench/unused, 1..12 = deployment order
  egos: [string, string, string, string, string]; // ZAYIN, TETH, HE, WAW, ALEPH
}

export const SYSTEM_NAMES = [
  "burn",
  "bleed",
  "tremor",
  "rupture",
  "sinking",
  "poise",
  "charge",
  "slash",
  "pierce",
  "blunt",
] as const;

export type SystemName = (typeof SYSTEM_NAMES)[number];

export interface TeamMirrorConfig {
  routeId: string;
  floorCount: 5 | 15;
  shopStrategy: string;
  rewardCardPriority: string;
  customShopping: boolean;
  openingItems: boolean;
  openingItemsSystem: SystemName;
  openingItemsSelect: number;
  discardSystems: Record<SystemName, boolean>;
  secondSystemEnabled: boolean;
  secondSystem: SystemName;
  secondSystemStartFloor: number;
  secondSystemFuseIV: boolean;
  secondSystemBuy: boolean;
  secondSystemReward: boolean;
  secondSystemUpgrade: boolean;
  avoidSkill3: boolean;
  prioritizeSkill3: boolean;
  useDamageP: boolean;
  reFormationEachFloor: boolean;
  defenseStrategy: "none" | "firstTurn" | "ryoshuSolo";
  useStarlight: boolean;
  starlightLevels: number[];
  ignoreShop: number[];
  doNotBuy: boolean;
  doNotFuse: boolean;
  doNotEnhance: boolean;
  doNotSell: boolean;
  doNotHeal: boolean;
  onlySystemFuse: boolean;
  maxKeywordRefresh: number;
  maxNormalRefresh: number;
  skillReplacement: boolean;
  skillReplacementSelect: number;
  skillReplacementMode: 0 | 1 | 2 | 3 | 4;
  observeGifts: string[];
  openingGiftQuery: string;
  restartRuleHint: string;
}

export interface DailyTeamMapping {
  expByType: { slash: number; pierce: number; blunt: number; all: number };
  threadByDay: [number, number, number, number, number, number, number];
}

export interface PresetMirrorSpec {
  shopStrategy: string;
  rewardCardPriority: string;
  customShopping: boolean;
  openingItems: boolean;
  openingItemsSystem: SystemName;
  openingItemsSelect: number;
  discardSystems: SystemName[];
  secondSystemEnabled: boolean;
  secondSystem: SystemName;
  secondSystemStartFloor: number;
  secondSystemFuseIV: boolean;
  secondSystemBuy: boolean;
  secondSystemReward: boolean;
  secondSystemUpgrade: boolean;
  useStarlight: boolean;
  starlightLevels: number[];
  ignoreShop: number[];
  doNotBuy: boolean;
  doNotFuse: boolean;
  doNotEnhance: boolean;
  doNotSell: boolean;
  doNotHeal: boolean;
  onlySystemFuse: boolean;
  maxKeywordRefresh: number;
  maxNormalRefresh: number;
  skillReplacement: boolean;
  skillReplacementSelect: number;
  skillReplacementMode: number;
  observeGifts: string[];
  openingGiftQuery: string;
  restartRuleHint: string;
}

export interface TeamRecord {
  id: string;
  number: number;
  name: string;
  purpose: TeamPurpose;
  system: SystemName;
  source: TeamSource;
  code: string;
  loadouts: SinnerLoadout[];
  frontSinners: string[];
  backSinners: string[];
  difficultyLimit: "all" | "normal" | "hard";
  enabledInRotation: boolean;
  queuePosition: number;
  strategy: TeamStrategyConfig;
  mirror: TeamMirrorConfig;
  presetId?: string;
  statsRuns: number;
  statsAvgSec: number;
}

export interface TeamPreset {
  id: string;
  tier?: "S" | "A" | "B" | "DAILY";
  name: string;
  description: string;
  requirements?: string;
  timeHint?: string;
  purpose: TeamPurpose;
  system: SystemName;
  difficultyLimit: "all" | "normal" | "hard";
  floorCount?: number;
  routeId?: string;
  code: string;
  strategyId: StrategyId;
  frontSinners: string[];
  backSinners: string[];
  loadouts?: SinnerLoadout[];
  mirror?: PresetMirrorSpec;
}

export interface ThemePack {
  id: string;
  name: string;
  tier: "T1" | "T2" | "T3" | "T4";
  enabled: boolean;
  weight: number;
}

export interface StatFloorRecord {
  floor: number;
  pack: string;
  total_s: number;
  shop_s: number;
  complete: boolean;
}

export interface StatRunRecord {
  id: number;
  kind: "mirror" | "daily";
  ts_ms: number;
  game_day: string;
  mode: "normal" | "hard";
  status: "cleared" | "defeated" | "aborted";
  complete: boolean;
  team: string;
  team_number: number;
  duration_s: number;
  battle_s: number;
  event_s: number;
  shop_s: number;
  road_s: number;
  other_s: number;
  battle_count: number;
  event_count: number;
  shop_count: number;
  pass_coins: number;
  floors_cleared: number;
  fail_floor: number;
  floors: StatFloorRecord[];
  screenshot_interval_ms: number;
  mouse_action_interval_ms: number;
  daily_type: string;
  count: number;
}

export interface StatPeriodSummary {
  game_day?: string;
  start_day?: string;
  mirror_total: number;
  mirror_normal: number;
  mirror_hard: number;
  mirror_cleared: number;
  mirror_defeated: number;
  pass_coins: number;
  mirror_duration_s: number;
  exp_count: number;
  thread_count: number;
  enkephalin_count: number;
}

export interface StatPhaseTotals {
  battle_s: number;
  event_s: number;
  shop_s: number;
  road_s: number;
  other_s: number;
  battle_count: number;
  event_count: number;
  shop_count: number;
}

export interface StatFloorAvg {
  floor: number;
  samples: number;
  avg_s: number;
  avg_shop_s: number;
}

export interface StatTeamSummary {
  key: string;
  team: string;
  team_number: number;
  total_runs: number;
  cleared_runs: number;
  defeated_runs: number;
  complete_runs: number;
  pass_rate: number;
  avg_s: number;
  best_s: number;
  pass_coins_total: number;
  shop_avg_s: number;
  battle_avg_s: number;
}

export interface StatLiveProgress {
  phase?: string;
  mode?: string;
  team?: string;
  team_number?: number;
  floor?: number;
  elapsed_s?: number;
  battle_s?: number;
  event_s?: number;
  shop_s?: number;
  road_s?: number;
  battle_count?: number;
  event_count?: number;
  shop_count?: number;
}

export interface StatsSummary {
  reset_note: string;
  current_game_day: string;
  today: StatPeriodSummary;
  week: StatPeriodSummary;
  mirror: {
    total_runs: number;
    normal_runs: number;
    hard_runs: number;
    cleared_runs: number;
    defeated_runs: number;
    aborted_runs: number;
    complete_runs: number;
    pass_rate: number;
    avg_s: number;
    median_s: number;
    last5_avg_s: number;
    last10_avg_s: number;
    best_s: number;
    worst_s: number;
    pass_coins_total: number;
    pass_coins_per_hour: number;
    runs_per_hour: number;
    shop_avg_s: number;
    battle_avg_s: number;
    total_duration_s: number;
    phases: StatPhaseTotals;
    floors: StatFloorAvg[];
    teams: StatTeamSummary[];
  };
  daily: {
    game_day: string;
    mirror_total: number;
    mirror_cleared: number;
    mirror_defeated: number;
    pass_coins: number;
    duration_s: number;
    exp_count: number;
    thread_count: number;
    enkephalin_count: number;
  }[];
  recent: StatRunRecord[];
  live: StatLiveProgress | null;
  live_updated_ms: number;
}

export interface MirrorHistoryEntry {
  id: string;
  completedAt: string;
  hardMode: boolean;
  failed: boolean;
  status?: "cleared" | "defeated" | "aborted";
  complete?: boolean;
  totalSeconds: number;
  battleSeconds: number;
  eventSeconds: number;
  shopSeconds: number;
  findRoadSeconds: number;
  otherSeconds: number;
  battleCount?: number;
  eventCount?: number;
  shopCount?: number;
  passCoins?: number;
  floorCount: number;
  failFloor?: number;
  floors?: StatFloorRecord[];
  screenshotIntervalMs?: number;
  mouseActionIntervalMs?: number;
  system?: string;
  teamId: string;
  teamName: string;
  teamNumber: number;
}

export interface DailyStatEntry {
  date: string;
  exp: number;
  thread: number;
  enkephalin?: number;
  mirror: number;
  mirrorCleared?: number;
  mirrorDefeated?: number;
  passCoins?: number;
  durationSec?: number;
}

export interface AppSettings {
  language: LanguagePref;
  autoConnectChild: boolean;
  hotkeysEnabled: boolean;
  hotkeyToggle: string;
  hotkeyPause: string;
  memoryProtection: boolean;
  minimizeToTray: boolean;
  autostart: boolean;
  humanInputEnabled: boolean;
  humanInputPreset: HumanInputPreset;
  screenshotIntervalMs: number;
  mouseActionIntervalMs: number;
  mouseDownDurationMs: number | null;
  keepScreenAwake: boolean;
  hdrWarning: boolean;
  templateBlur: boolean;
  previewChannel: boolean;
  updateSource: "github" | "mirrorc";
  mirrorCdk: string;
  feishuEnabled: boolean;
  feishuWebhook: string;
  wxpusherSpt: string;
}

export interface PreviewStatePayload {
  state: string;
  detail?: string | null;
  reason?: number | null;
  session?: number | null;
  notes?: string;
  width?: number;
  height?: number;
  signInName?: string;
  hasSavedCred?: boolean;
  savedUser?: string | null;
}

export interface PreviewViewPayload {
  view: "shown" | "parked" | "offscreen";
}

export interface CredStatePayload {
  hasSavedCred?: boolean;
  savedUser?: string | null;
}

export interface AgentLogItem {
  id?: number;
  time?: string;
  level?: string;
  message?: string;
}

export interface AgentLogPayload extends AgentLogItem {
  items?: AgentLogItem[];
}

export interface AgentStatusPayload {
  connected?: boolean;
  device?: string;
  task_id?: string;
  task_name?: string;
  stage?: string;
  turn?: number;
  progress?: string;
  updated_at?: string;
  /** 后端 Engine 实例 id：变化表示后端/agent 重启，事件 id 与日志去重游标需重置。 */
  instance_id?: number;
  /** 状态版本号：每次生成 status 递增；用于丢弃补发/乱序的旧状态。 */
  status_rev?: number;
}

export type DeviceTargetMode = "pc" | "mumu" | "adb";

export interface DeviceInfo {
  serial: string;
  name?: string;
  state?: string;
  kind: string;
  is_emulator: boolean;
  current: boolean;
}

export interface VersionInfo {
  impl: string;
  protocol: number;
  version: string;
  build: number;
}

export interface UpdateProgress {
  received: number;
  total: number;
}

export interface UpdateStatus {
  installed: boolean;
  can_update: boolean;
  current_version: string;
  current_build: number;
  /** idle | checking | up_to_date | available | downloading | ready | applying | error */
  state: string;
  version: string;
  notes: string;
  is_delta: boolean;
  update_kind?: "full" | "delta" | "patch";
  download_size?: number;
  full_size?: number;
  progress: UpdateProgress;
  error: string;
  last_update_ok: boolean;
  last_update_version: string;
  last_update_error: string;
  mirror_mode?: "auto" | "custom" | "direct";
  mirror_prefix?: string;
  active_mirror?: string;
}

