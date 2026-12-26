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

export type TaskGroup = "镜牢与战斗" | "日常与资源" | "工具与控制";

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

export interface TaskStatus {
  running: boolean;
  taskId: string;
  taskName: string;
  stage: string;
  progress: number | null;
}

export type TeamPurpose = "mirror" | "luxcavation" | "general";
export type TeamSource = "code" | "manual";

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
  shopStrategy: string;
  rewardCardPriority: string;
  customShopping: boolean;
  openingItems: boolean;
  openingItemsSystem: SystemName;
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
  openingGiftQuery: string;
}

export interface TeamRecord {
  id: string;
  number: number;
  name: string;
  purpose: TeamPurpose;
  system: SystemName;
  source: TeamSource;
  code: string;
  frontSinners: string[];
  backSinners: string[];
  difficultyLimit: "all" | "normal" | "hard";
  enabledInRotation: boolean;
  queuePosition: number;
  mirror: TeamMirrorConfig;
  statsRuns: number;
  statsAvgSec: number;
}

export interface TeamPreset {
  id: string;
  name: string;
  description: string;
  purpose: TeamPurpose;
  system: SystemName;
  difficultyLimit: "all" | "normal" | "hard";
  code: string;
  frontSinners: string[];
  backSinners: string[];
}

export interface ThemePack {
  id: string;
  name: string;
  tier: "T1" | "T2" | "T3" | "T4";
  enabled: boolean;
  weight: number;
}

export interface MirrorHistoryEntry {
  id: string;
  completedAt: string;
  hardMode: boolean;
  failed: boolean;
  totalSeconds: number;
  battleSeconds: number;
  eventSeconds: number;
  shopSeconds: number;
  findRoadSeconds: number;
  otherSeconds: number;
  floorCount: number;
  teamId: string;
  teamName: string;
  teamNumber: number;
}

export interface DailyStatEntry {
  date: string;
  exp: number;
  thread: number;
  mirror: number;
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
