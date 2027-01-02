import { setColorScheme, setTheme, signal, Storage, type ImageAsset, type NativeComponentRef } from "nsh";
import { Application, isAvailable as desktopAvailable, Window } from "nsh/desktop";
import {
  LIMBUS_ASSETS,
  LIMBUS_DEFAULT_IDENTITY_ID,
  LIMBUS_THEME,
  type AmbientMotionLevel,
  type LimbusBackdropId,
  type ShowcaseDim,
  type ShowcaseFavorite,
  type ShowcaseFocus,
  LIMBUS_FOCUS_POSITION,
  type ShowcaseKind,
  type ShowcaseMode,
  type ShowcaseRotateOrder,
  type ShowcaseVariant,
  type UiThemeId,
} from "./themes/limbus";
import {
  AFTER_EXIT_ACTIONS,
  AFTER_POWER_ACTIONS,
  buildMirrorConfigFromPreset,
  createBlankTeam,
  createTasks,
  defaultDiscardSystems,
  defaultMirrorConfig,
  INITIAL_DAILY_STATS,
  INITIAL_MIRROR_HISTORY,
  INITIAL_TEAMS,
  INITIAL_THEME_PACKS,
} from "./mockData";
import { buildMirrorStartPayload } from "./mirrorPayload";
import {
  clearShowcaseCache,
  connectDevice,
  DEFAULT_BASE_URL,
  fetchCollection,
  fetchDevices,
  fetchShowcaseStats,
  fetchTeams,
  fetchUiPrefs,
  importCustomShowcasePath,
  saveTeams,
  saveUiPrefs,
  showcaseImageUrl,
  type ShowcaseCacheStats,
} from "./api";
import {
  formatEgoName,
  formatIdentityTitle,
  getCatalogHttpBase,
  getEgo,
  getIdentity,
  identityImageUrl,
  setCatalogHttpBase,
} from "./catalog";
import { defaultStrategyConfig, STRATEGY_BY_ID, validateTeamForStrategy } from "./strategies";
import { cloneLoadouts, createDefaultLoadouts, orderedSinnerKeys, tryDecodeTeamCode } from "./teamCode";
import {
  SYSTEM_NAMES,
  type AfterCompletionConfig,
  type AppSettings,
  type ChildStage,
  type ColorSchemePref,
  type CompactTaskTab,
  type CredStatePayload,
  type DailyStatEntry,
  type DailyTeamMapping,
  type DataMode,
  type DeviceInfo,
  type DeviceTargetMode,
  type HumanInputPreset,
  type HumanPersonaSummary,
  type LogEntry,
  type MirrorHistoryEntry,
  type NavPage,
  type OptionChoice,
  type AgentLogItem,
  type AgentLogPayload,
  type AgentStatusPayload,
  type PreviewStatePayload,
  type PreviewViewPayload,
  type RotationOverlap,
  type RunMetrics,
  type SinnerLoadout,
  type StatRunRecord,
  type StatsSummary,
  type StrategyId,
  type SystemName,
  type TaskMeta,
  type TaskStatus,
  type TeamEditorTab,
  type TeamMirrorConfig,
  type TeamPreset,
  type TeamPurpose,
  type TeamRecord,
  type TeamsSubView,
  type ThemePack,
  type ViewMode,
} from "./types";

// ---------------------------------------------------------------- Navigation & Shell

export const activePage = signal<NavPage>("home");
export const selectedTaskId = signal<string>("preview");
export const compactTab = signal<CompactTaskTab>("config");
export const searchQuery = signal("");
export const sidebarCollapsed = signal(false);
export const sidebarWidth = signal(168);
export const monitorWidth = signal(310);
export const collapsedGroups = signal<Record<string, boolean>>({});
export const colorSchemePref = signal<ColorSchemePref>("light");
export const uiTheme = signal<UiThemeId>("limbus");
export const limbusBackdrop = signal<LimbusBackdropId>("mephi");
export const limbusHomePanelCollapsed = signal<boolean>(false);
export const showcaseMode = signal<ShowcaseMode>("leader");
export const showcaseKind = signal<ShowcaseKind>("identity");
export const showcaseId = signal<string>(LIMBUS_DEFAULT_IDENTITY_ID);
export const showcaseVariant = signal<ShowcaseVariant>("gacksung");
export const showcaseCustomName = signal<string>("");
export const showcaseCustomLocalUrl = signal<string>("");
export const showcaseFocus = signal<ShowcaseFocus>("center");
export const showcaseDim = signal<ShowcaseDim>("medium");
export const ambientMotionLevel = signal<AmbientMotionLevel>("standard");
export const showcaseFavorites = signal<ShowcaseFavorite[]>([
  { kind: "identity", id: LIMBUS_DEFAULT_IDENTITY_ID, variant: "gacksung" },
]);
export const showcaseFavoriteIdx = signal<number>(0);
export const showcaseRotateIntervalSec = signal<number>(60);
export const showcaseRotateOrder = signal<ShowcaseRotateOrder>("sequential");
export const showcasePickerOpen = signal<boolean>(false);
export const showcaseCacheStats = signal<ShowcaseCacheStats>({ files: 0, bytes: 0, customName: "" });
export const showcaseBrokenKeys = signal<Record<string, boolean>>({});
export const dataMode = signal<DataMode>("mock");
export const devicePopoverOpen = signal(false);
export const afterCompletionOpen = signal(false);
export const logDetailsOpen = signal(false);
export const exitRequested = signal(false);
export const pendingQuit = signal(false);
export const exitError = signal("");

const UI_PREFS_STORAGE_KEY = "neo_limbus_ui_prefs_v1";

function serializeUiPrefs(): Record<string, unknown> {
  return {
    uiTheme: uiTheme(),
    colorSchemePref: colorSchemePref(),
    limbusBackdrop: limbusBackdrop(),
    limbusHomePanelCollapsed: limbusHomePanelCollapsed(),
    showcaseMode: showcaseMode(),
    showcaseKind: showcaseKind(),
    showcaseId: showcaseId(),
    showcaseVariant: showcaseVariant(),
    showcaseCustomName: showcaseCustomName(),
    showcaseFocus: showcaseFocus(),
    showcaseDim: showcaseDim(),
    ambientMotionLevel: ambientMotionLevel(),
    showcaseFavorites: showcaseFavorites(),
    showcaseRotateIntervalSec: showcaseRotateIntervalSec(),
    showcaseRotateOrder: showcaseRotateOrder(),
  };
}

let uiPrefsLoaded = false;

export function persistUiPrefs(): void {
  const payload = serializeUiPrefs();
  try {
    void Storage.setItem(UI_PREFS_STORAGE_KEY, JSON.stringify(payload)).catch(() => {});
  } catch {
    // Headless test host
  }
  if (dataMode() === "real" && typeof globalThis.fetch === "function") {
    void saveUiPrefs(payload).catch(() => {});
  }
}

function hydrateUiPrefsObject(raw: Record<string, unknown>): void {
  if (raw.limbusBackdrop === "mephi" || raw.limbusBackdrop === "backdoor" || raw.limbusBackdrop === "dark") {
    limbusBackdrop.set(raw.limbusBackdrop);
  }
  if (typeof raw.limbusHomePanelCollapsed === "boolean") {
    limbusHomePanelCollapsed.set(raw.limbusHomePanelCollapsed);
  }
  if (raw.showcaseMode === "leader" || raw.showcaseMode === "fixed" || raw.showcaseMode === "favorites") {
    showcaseMode.set(raw.showcaseMode);
  }
  if (raw.showcaseKind === "identity" || raw.showcaseKind === "ego" || raw.showcaseKind === "custom") {
    showcaseKind.set(raw.showcaseKind);
  }
  if (typeof raw.showcaseId === "string" && raw.showcaseId.trim()) {
    showcaseId.set(raw.showcaseId.trim());
  }
  if (raw.showcaseVariant === "normal" || raw.showcaseVariant === "gacksung" || raw.showcaseVariant === "cg") {
    showcaseVariant.set(raw.showcaseVariant);
  }
  if (typeof raw.showcaseCustomName === "string") {
    showcaseCustomName.set(raw.showcaseCustomName);
  }
  if (raw.showcaseFocus === "left" || raw.showcaseFocus === "center" || raw.showcaseFocus === "right") {
    showcaseFocus.set(raw.showcaseFocus);
  }
  if (raw.showcaseDim === "light" || raw.showcaseDim === "medium" || raw.showcaseDim === "heavy") {
    showcaseDim.set(raw.showcaseDim);
  }
  if (raw.ambientMotionLevel === "off" || raw.ambientMotionLevel === "standard" || raw.ambientMotionLevel === "rich") {
    ambientMotionLevel.set(raw.ambientMotionLevel);
  }
  if (Array.isArray(raw.showcaseFavorites)) {
    const valid: ShowcaseFavorite[] = [];
    for (const item of raw.showcaseFavorites) {
      if (!item || typeof item !== "object") continue;
      const o = item as Record<string, unknown>;
      if ((o.kind === "identity" || o.kind === "ego") && typeof o.id === "string" && o.id) {
        const v: ShowcaseVariant =
          o.variant === "normal" || o.variant === "gacksung" || o.variant === "cg" ? o.variant : o.kind === "ego" ? "cg" : "gacksung";
        valid.push({ kind: o.kind, id: o.id, variant: v });
      }
    }
    if (valid.length > 0) {
      showcaseFavorites.set(valid);
      showcaseFavoriteIdx.set(
        showcaseRotateOrder() === "random" ? Math.floor(Math.random() * valid.length) : 0,
      );
    }
  }
  if (typeof raw.showcaseRotateIntervalSec === "number" && Number.isFinite(raw.showcaseRotateIntervalSec)) {
    const sec = Math.max(0, Math.min(86400, Math.round(raw.showcaseRotateIntervalSec)));
    showcaseRotateIntervalSec.set(sec);
  }
  if (raw.showcaseRotateOrder === "sequential" || raw.showcaseRotateOrder === "random") {
    showcaseRotateOrder.set(raw.showcaseRotateOrder);
  }
  syncShowcaseRotationTimer();
  if (raw.colorSchemePref === "light" || raw.colorSchemePref === "dark" || raw.colorSchemePref === "system") {
    colorSchemePref.set(raw.colorSchemePref);
  }
  if (raw.uiTheme === "limbus" || raw.uiTheme === "fluent") {
    applyUiTheme(raw.uiTheme, false);
  } else {
    applyColorScheme(colorSchemePref(), false);
  }
}

async function probeMockCatalogHttpBase(): Promise<void> {
  if (dataMode() !== "mock" || getCatalogHttpBase()) return;
  if (typeof globalThis.fetch !== "function") return;
  const controller = typeof AbortController === "function" ? new AbortController() : null;
  const timer = controller ? setTimeout(() => controller.abort(), 1500) : null;
  try {
    const res = await globalThis.fetch(
      `${DEFAULT_BASE_URL}/api/catalog/image?path=${encodeURIComponent("sinners/1.webp")}`,
      controller ? { signal: controller.signal } : undefined,
    );
    if (res.ok && dataMode() === "mock" && !getCatalogHttpBase()) {
      setCatalogHttpBase(`${DEFAULT_BASE_URL}/api/catalog/image?path=`);
    }
  } catch {
    // Stay on local fallback when backend is not running in mock mode
  } finally {
    if (timer !== null) clearTimeout(timer);
  }
}

export async function initUiPrefs(): Promise<void> {
  if (uiPrefsLoaded) return;
  uiPrefsLoaded = true;
  applyUiTheme(uiTheme(), false);
  try {
    const text = await Storage.getItem(UI_PREFS_STORAGE_KEY);
    if (text) {
      const parsed = JSON.parse(text) as unknown;
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        hydrateUiPrefsObject(parsed as Record<string, unknown>);
      }
    }
  } catch {
    // Ignore storage unavailable in tests
  }
  if (desktopAvailable && dataMode() === "mock") {
    setDataMode("real", true);
    return;
  }
  void probeMockCatalogHttpBase();
}

export async function loadRemoteUiPrefs(): Promise<void> {
  if (dataMode() !== "real") return;
  try {
    const remote = await fetchUiPrefs();
    if (remote && Object.keys(remote).length > 0) {
      hydrateUiPrefsObject(remote);
    }
  } catch {
    // Backend may not have prefs yet
  }
}

export function applyColorScheme(pref: ColorSchemePref, persist = true): void {
  colorSchemePref.set(pref);
  if (uiTheme() === "limbus") {
    if (persist) persistUiPrefs();
    return;
  }
  try {
    setColorScheme(pref);
  } catch {
    // Headless / unsupported host
  }
  if (persist) persistUiPrefs();
}

export function applyUiTheme(next: UiThemeId, persist = true): void {
  uiTheme.set(next);
  try {
    if (next === "limbus") {
      setTheme(LIMBUS_THEME);
      setColorScheme("dark");
      Window.get("main")?.set({ backdrop: "none" });
    } else {
      setTheme(null);
      setColorScheme(colorSchemePref());
      Window.get("main")?.set({ backdrop: "sidebar" });
    }
  } catch {
    // Headless / unsupported host
  }
  if (persist) persistUiPrefs();
}

export function toggleQuickTheme(): void {
  if (uiTheme() === "limbus") {
    applyUiTheme("fluent");
    return;
  }
  applyColorScheme(colorSchemePref() === "dark" ? "light" : "dark");
}

export function setLimbusBackdrop(next: LimbusBackdropId): void {
  limbusBackdrop.set(next);
  persistUiPrefs();
}

export function toggleLimbusHomePanel(): void {
  limbusHomePanelCollapsed.update((v) => !v);
  persistUiPrefs();
}

export function setShowcaseFocus(next: ShowcaseFocus): void {
  showcaseFocus.set(next);
  persistUiPrefs();
}

export function setShowcaseDim(next: ShowcaseDim): void {
  showcaseDim.set(next);
  persistUiPrefs();
}

export function setAmbientMotionLevel(next: AmbientMotionLevel): void {
  ambientMotionLevel.set(next);
  persistUiPrefs();
}

export interface ShowcaseSwapSnapshot {
  seq: number;
  src: string | ImageAsset;
  pos: string;
}

export const showcaseSwapPrev = signal<ShowcaseSwapSnapshot | null>(null);
let nextShowcaseSwapSeq = 1;
let showcaseSwapTimer: ReturnType<typeof setTimeout> | null = null;

function captureShowcasePrev(): void {
  const cur = resolvedShowcase();
  const src = resolveShowcaseArtUrl(cur.kind, cur.id, cur.variant);
  const pos = LIMBUS_FOCUS_POSITION[showcaseFocus()];
  const seq = nextShowcaseSwapSeq++;
  showcaseSwapPrev.set({ seq, src, pos });
  if (showcaseSwapTimer !== null) clearTimeout(showcaseSwapTimer);
  showcaseSwapTimer = setTimeout(() => {
    showcaseSwapTimer = null;
    if (showcaseSwapPrev()?.seq === seq) {
      showcaseSwapPrev.set(null);
    }
  }, 800);
}

export function setShowcaseMode(next: ShowcaseMode): void {
  captureShowcasePrev();
  showcaseMode.set(next);
  if (next === "favorites" && showcaseFavorites().length > 0) {
    const len = showcaseFavorites().length;
    showcaseFavoriteIdx.set(
      showcaseRotateOrder() === "random" ? Math.floor(Math.random() * len) : showcaseFavoriteIdx() % len,
    );
  }
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function setShowcaseRotateIntervalSec(sec: number): void {
  const clamped = Math.max(0, Math.min(86400, Math.round(sec)));
  showcaseRotateIntervalSec.set(clamped);
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function setShowcaseRotateOrder(order: ShowcaseRotateOrder): void {
  showcaseRotateOrder.set(order);
  persistUiPrefs();
}

let showcaseRotateTimer: ReturnType<typeof setInterval> | null = null;

export function stopShowcaseRotationTimer(): void {
  if (showcaseRotateTimer !== null) {
    clearInterval(showcaseRotateTimer);
    showcaseRotateTimer = null;
  }
}

export function syncShowcaseRotationTimer(): void {
  stopShowcaseRotationTimer();
  const intervalSec = showcaseRotateIntervalSec();
  if (showcaseMode() !== "favorites") return;
  if (showcaseFavorites().length <= 1) return;
  if (intervalSec <= 0) return;
  showcaseRotateTimer = setInterval(() => {
    cycleShowcaseFavorite(false);
  }, intervalSec * 1000);
}

export function setShowcaseSelection(
  kind: ShowcaseKind,
  id: string,
  variant: ShowcaseVariant,
  mode: ShowcaseMode = "fixed",
): void {
  captureShowcasePrev();
  showcaseKind.set(kind);
  showcaseId.set(id);
  showcaseVariant.set(variant);
  showcaseMode.set(mode);
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function setShowcaseCustomImage(localUrl: string, serverName?: string): void {
  captureShowcasePrev();
  showcaseCustomLocalUrl.set(localUrl);
  if (serverName !== undefined) showcaseCustomName.set(serverName);
  showcaseKind.set("custom");
  showcaseMode.set("fixed");
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function toggleShowcaseVariant(): void {
  const cur = resolvedShowcase();
  if (cur.kind !== "identity") return;
  const nextVar: ShowcaseVariant = cur.variant === "gacksung" ? "normal" : "gacksung";
  if (showcaseMode() === "favorites" && showcaseFavorites().length > 0) {
    const idx = showcaseFavoriteIdx() % showcaseFavorites().length;
    const list = showcaseFavorites().slice();
    const target = list[idx];
    if (target && target.kind === "identity") {
      captureShowcasePrev();
      list[idx] = { ...target, variant: nextVar };
      showcaseFavorites.set(list);
      persistUiPrefs();
      return;
    }
  }
  captureShowcasePrev();
  showcaseKind.set("identity");
  showcaseId.set(cur.id);
  showcaseVariant.set(nextVar);
  persistUiPrefs();
}

export function isShowcaseFavorite(kind: "identity" | "ego", id: string, variant: ShowcaseVariant): boolean {
  return showcaseFavorites().some((f) => f.kind === kind && f.id === id && f.variant === variant);
}

export function toggleShowcaseFavorite(kind: "identity" | "ego", id: string, variant: ShowcaseVariant): void {
  const list = showcaseFavorites().slice();
  const idx = list.findIndex((f) => f.kind === kind && f.id === id && f.variant === variant);
  if (idx >= 0) {
    list.splice(idx, 1);
    const cur = showcaseFavoriteIdx();
    if (list.length === 0) showcaseFavoriteIdx.set(0);
    else if (idx < cur) showcaseFavoriteIdx.set(cur - 1);
    else if (cur >= list.length) showcaseFavoriteIdx.set(list.length - 1);
  } else {
    list.push({ kind, id, variant });
  }
  showcaseFavorites.set(list);
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function moveShowcaseFavorite(index: number, delta: -1 | 1): void {
  const list = showcaseFavorites().slice();
  const target = index + delta;
  if (index < 0 || index >= list.length || target < 0 || target >= list.length) return;
  const tmp = list[index]!;
  list[index] = list[target]!;
  list[target] = tmp;
  const cur = showcaseFavoriteIdx();
  if (cur === index) showcaseFavoriteIdx.set(target);
  else if (cur === target) showcaseFavoriteIdx.set(index);
  showcaseFavorites.set(list);
  persistUiPrefs();
}

export function removeShowcaseFavoriteAt(index: number): void {
  const list = showcaseFavorites().slice();
  if (index < 0 || index >= list.length) return;
  list.splice(index, 1);
  const cur = showcaseFavoriteIdx();
  if (list.length === 0) showcaseFavoriteIdx.set(0);
  else if (index < cur) showcaseFavoriteIdx.set(cur - 1);
  else if (cur >= list.length) showcaseFavoriteIdx.set(list.length - 1);
  showcaseFavorites.set(list);
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function clearShowcaseFavorites(): void {
  showcaseFavorites.set([]);
  showcaseFavoriteIdx.set(0);
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function selectShowcaseFavoriteAt(index: number): void {
  const list = showcaseFavorites();
  if (index < 0 || index >= list.length) return;
  captureShowcasePrev();
  showcaseFavoriteIdx.set(index);
  showcaseMode.set("favorites");
  syncShowcaseRotationTimer();
  persistUiPrefs();
}

export function cycleShowcaseFavorite(resetTimer = true): void {
  const list = showcaseFavorites();
  if (list.length === 0) return;
  if (list.length === 1) {
    showcaseFavoriteIdx.set(0);
    return;
  }
  const cur = showcaseFavoriteIdx() % list.length;
  captureShowcasePrev();
  if (showcaseRotateOrder() === "random") {
    let next = cur;
    while (next === cur) {
      next = Math.floor(Math.random() * list.length);
    }
    showcaseFavoriteIdx.set(next);
  } else {
    showcaseFavoriteIdx.set((cur + 1) % list.length);
  }
  if (resetTimer) syncShowcaseRotationTimer();
}

export function resolvedShowcase(): {
  kind: ShowcaseKind;
  id: string;
  variant: ShowcaseVariant;
  label: string;
  subLabel: string;
  sinnerId: number;
  isBaseIdentity: boolean;
} {
  const mode = showcaseMode();
  if (mode === "favorites" && showcaseFavorites().length > 0) {
    const fav = showcaseFavorites()[showcaseFavoriteIdx() % showcaseFavorites().length]!;
    if (fav.kind === "ego") {
      const e = getEgo(fav.id);
      return {
        kind: "ego",
        id: fav.id,
        variant: "cg",
        label: e?.nameZh || e?.nameEn || fav.id,
        subLabel: e ? `${e.rank} · E.G.O CG` : "E.G.O CG",
        sinnerId: e?.sinnerId ?? 1,
        isBaseIdentity: false,
      };
    }
    const entry = getIdentity(fav.id);
    const isBase = Boolean(entry && entry.rarity <= 1 && entry.idMod === 1);
    const variant: ShowcaseVariant = isBase ? "normal" : fav.variant === "normal" ? "normal" : "gacksung";
    return {
      kind: "identity",
      id: fav.id,
      variant,
      label: entry?.titleZh || entry?.nameEn || fav.id,
      subLabel: `${entry?.nameZh ?? "罪人"} · ${variant === "gacksung" ? "同步后" : "同步前"}`,
      sinnerId: entry?.sinnerId ?? 1,
      isBaseIdentity: isBase,
    };
  }

  if (showcaseKind() === "custom" && (showcaseCustomLocalUrl() || showcaseCustomName())) {
    return {
      kind: "custom",
      id: "custom",
      variant: "normal",
      label: "自定义皮肤卡面",
      subLabel: showcaseCustomName() || "本地图片",
      sinnerId: 0,
      isBaseIdentity: false,
    };
  }

  if (mode === "leader") {
    const activeTeam = orderedRotationTeams()[0] ?? teams()[0] ?? null;
    const leadLoadout = activeTeam
      ? activeTeam.loadouts.filter((l) => l.order > 0 && l.identityId).sort((a, b) => a.order - b.order)[0]
      : undefined;
    const id = leadLoadout?.identityId || LIMBUS_DEFAULT_IDENTITY_ID;
    const entry = getIdentity(id);
    const isBase = Boolean(entry && entry.rarity <= 1 && entry.idMod === 1);
    const variant: ShowcaseVariant = isBase ? "normal" : showcaseVariant() === "normal" ? "normal" : "gacksung";
    return {
      kind: "identity",
      id,
      variant,
      label: entry?.titleZh || entry?.nameEn || id,
      subLabel: `${entry?.nameZh ?? "良秀"} · ${variant === "gacksung" ? "同步后" : "同步前"}`,
      sinnerId: entry?.sinnerId ?? 4,
      isBaseIdentity: isBase,
    };
  }

  if (showcaseKind() === "ego") {
    const id = showcaseId();
    const e = getEgo(id);
    return {
      kind: "ego",
      id,
      variant: "cg",
      label: e?.nameZh || e?.nameEn || id,
      subLabel: e ? `${e.rank} · E.G.O CG` : "E.G.O CG",
      sinnerId: e?.sinnerId ?? 1,
      isBaseIdentity: false,
    };
  }

  const id = showcaseId() || LIMBUS_DEFAULT_IDENTITY_ID;
  const entry = getIdentity(id);
  const isBase = Boolean(entry && entry.rarity <= 1 && entry.idMod === 1);
  const variant: ShowcaseVariant = isBase ? "normal" : showcaseVariant() === "normal" ? "normal" : "gacksung";
  return {
    kind: "identity",
    id,
    variant,
    label: entry?.titleZh || entry?.nameEn || id,
    subLabel: `${entry?.nameZh ?? "罪人"} · ${variant === "gacksung" ? "同步后" : "同步前"}`,
    sinnerId: entry?.sinnerId ?? 4,
    isBaseIdentity: isBase,
  };
}

export function resolveShowcaseArtUrl(
  kind: ShowcaseKind,
  id: string,
  variant: ShowcaseVariant,
): ImageAsset | string {
  if (kind === "custom") {
    if (showcaseCustomLocalUrl()) return showcaseCustomLocalUrl();
    if ((dataMode() === "real" || Boolean(getCatalogHttpBase())) && showcaseCustomName()) {
      return showcaseImageUrl({ kind: "custom", name: showcaseCustomName() });
    }
    return LIMBUS_ASSETS.defaultGacksung;
  }
  if (dataMode() === "real" || Boolean(getCatalogHttpBase())) {
    return showcaseImageUrl({ kind, id, variant });
  }
  if (kind === "identity" && id === LIMBUS_DEFAULT_IDENTITY_ID) {
    return variant === "normal" ? LIMBUS_ASSETS.defaultNormal : LIMBUS_ASSETS.defaultGacksung;
  }
  // Mock mode fallback for non-bundled IDs: use catalog portrait if available, else bundled showcase art
  return identityImageUrl(id);
}

export async function refreshShowcaseCacheStats(): Promise<void> {
  if (dataMode() !== "real") return;
  try {
    const s = await fetchShowcaseStats();
    showcaseCacheStats.set(s);
  } catch {
    // Ignore when server is offline
  }
}

export async function clearShowcaseCacheAction(includeCustom = false): Promise<void> {
  if (dataMode() !== "real") {
    pushToast("Mock 模式下无磁盘卡面缓存", "info");
    return;
  }
  try {
    const r = await clearShowcaseCache(includeCustom);
    if (includeCustom) {
      showcaseCustomName.set("");
      showcaseCustomLocalUrl.set("");
    }
    await refreshShowcaseCacheStats();
    pushToast(`已清理 ${r.removed} 个缓存文件`, "ok");
  } catch (err) {
    pushToast(`清理失败：${err instanceof Error ? err.message : String(err)}`, "error");
  }
}

export async function importCustomShowcaseFromServerPath(localPath: string): Promise<boolean> {
  if (dataMode() !== "real") return false;
  try {
    const r = await importCustomShowcasePath(localPath);
    if (r.ok && r.name) {
      captureShowcasePrev();
      showcaseCustomName.set(r.name);
      showcaseCustomLocalUrl.set("");
      showcaseKind.set("custom");
      showcaseMode.set("fixed");
      persistUiPrefs();
      await refreshShowcaseCacheStats();
      pushToast("已导入自定义皮肤卡面", "ok");
      return true;
    }
  } catch (err) {
    pushToast(`导入失败：${err instanceof Error ? err.message : String(err)}`, "error");
  }
  return false;
}

export function toggleGroupCollapsed(group: string): void {
  collapsedGroups.update((cur) => ({ ...cur, [group]: !cur[group] }));
}

export function selectHome(): void {
  activePage.set("home");
}

export function selectTeams(subView?: TeamsSubView): void {
  if (subView) teamsSubView.set(subView);
  if (editingDraft() === null && teams().length > 0) {
    const first = teams().slice().sort((a, b) => a.number - b.number)[0]!;
    openEditTeam(first);
    narrowTeamDetailOpen.set(false);
  }
  if (dataMode() === "real") {
    void loadRemoteCollection();
    if (!remoteTeamsLoaded()) {
      void loadRemoteTeams({ force: true });
    }
  }
  activePage.set("teams");
}

export function selectThemePacks(): void {
  activePage.set("theme-packs");
}

export function selectStats(): void {
  activePage.set("stats");
  if (dataMode() === "real") {
    void refreshStats();
  }
}

export function selectSettings(): void {
  activePage.set("settings");
}

export function selectTask(taskId: string, openMonitor = false): void {
  selectedTaskId.set(taskId);
  activePage.set("task");
  if (openMonitor) compactTab.set("monitor");
}

// ---------------------------------------------------------------- Toast / Notice

export interface ToastItem {
  id: number;
  tone: "info" | "ok" | "warn" | "error";
  text: string;
}

let nextToastId = 1;
export const toasts = signal<ToastItem[]>([]);

export function pushToast(text: string, tone: ToastItem["tone"] = "info"): void {
  const id = nextToastId++;
  toasts.update((list) => [...list.slice(-3), { id, tone, text }]);
  setTimeout(() => {
    toasts.update((list) => list.filter((item) => item.id !== id));
  }, 3200);
}

export function dismissToast(id: number): void {
  toasts.update((list) => list.filter((item) => item.id !== id));
}

// ---------------------------------------------------------------- Child Session & Viewer

export const childStage = signal<ChildStage>("idle");
export const childDetail = signal("");
export const childNotes = signal("mock ready");
export const childSessionId = signal<number | null>(null);
export const signInName = signal("MicrosoftAccount\\demo@outlook.com");
export const hasSavedCred = signal(true);
export const savedUser = signal("MicrosoftAccount\\demo@outlook.com");
export const rememberCred = signal(true);
export const manualMode = signal(true);
export const showCreds = signal(false);
export const credUsername = signal("MicrosoftAccount\\demo@outlook.com");
export const credPassword = signal("");
export const viewMode = signal<ViewMode>("none");
export const suppressViewFocus = signal(false);
export const previewPaused = signal(false);
export const shotSeq = signal(42);
export const previewSynced = signal(false);

let previewRef: NativeComponentRef | null = null;
let pendingOpenViewer: "interactive" | "silent" | null = null;
let autoKeepaliveViewer = false;

function dispatchRealOpenViewer(silent = false): void {
  if (!silent) {
    autoKeepaliveViewer = false;
    if (viewMode() === "parked") {
      sendReal("restore");
      return;
    }
    if (
      viewMode() === "shown" &&
      ["connected", "connecting", "logging_in", "starting"].includes(childStage())
    ) {
      sendReal("focus");
      return;
    }
  } else {
    autoKeepaliveViewer = true;
    if (["connected", "connecting", "logging_in", "starting"].includes(childStage())) {
      sendReal("park", { offscreen: true, shrink: true });
      return;
    }
  }
  const user = credUsername() || savedUser() || signInName();
  if (credPassword()) {
    sendReal("connect", { user, password: credPassword(), remember: rememberCred(), silent });
  } else {
    sendReal("connect", { silent });
  }
}

/** Silently keep child session Active via a shrunk off-screen viewer during PC tasks. */
export function ensureSilentKeepaliveForTask(): void {
  if (dataMode() !== "real" || deviceTargetMode() !== "pc") return;
  if (!previewRef) {
    pendingOpenViewer = "silent";
    selectTask("preview", true);
    return;
  }
  dispatchRealOpenViewer(true);
}

/** Release the silent keepalive viewer once idle so RDP drops back to 0 MB / 0% CPU. */
export function releaseSilentKeepaliveIfIdle(): void {
  if (dataMode() !== "real" || !autoKeepaliveViewer) return;
  autoKeepaliveViewer = false;
  sendReal("close");
}

export function bindPreviewRef(
  node: NativeComponentRef | null,
  expectedPrev?: NativeComponentRef | null,
): void {
  if (node === null && expectedPrev !== undefined && previewRef !== expectedPrev) {
    return;
  }
  previewRef = node;
  if (node && dataMode() === "real") {
    previewSynced.set(true);
    node.command("setAgentLogs", { active: true });
    node.command("setPreviewActive", { active: !previewPaused() });
    node.command("sync", {});
    if (pendingOpenViewer !== null) {
      const mode = pendingOpenViewer;
      pendingOpenViewer = null;
      dispatchRealOpenViewer(mode === "silent");
    }
  }
}

export function togglePreviewPaused(): void {
  const next = !previewPaused();
  previewPaused.set(next);
  if (dataMode() === "real") {
    sendReal("setPreviewActive", { active: !next });
  }
}

export function onNativeUiMode(payload: { mock?: boolean }): void {
  if (payload.mock && dataMode() !== "mock") {
    setDataMode("mock", true);
  }
}

export function setDataMode(next: DataMode, silent = false): void {
  dataMode.set(next);
  if (next === "mock") {
    clearRealElapsedTimer();
    clearKeepaliveSyncTimer();
    stopAgentStatusPolling();
    sendReal("setAgentLogs", { active: false });
    lastAgentLogId = 0;
    lastAgentStatusMs = 0;
    lastAgentStatusRev = 0;
    resetRemoteTeamsSync();
    setCatalogHttpBase(null);
    availableDevices.set(MOCK_DEVICES);
    deviceStatusNote.set("");
    childNotes.set("mock mode");
    statsSummary.set(null);
    statsRuns.set([]);
    mirrorHistory.set(INITIAL_MIRROR_HISTORY);
    dailyStats.set(INITIAL_DAILY_STATS);
    collection.set({ updatedAtMs: 0, identities: new Set(), egos: new Set() });
    if (!silent) pushToast("已切换为 Mock 演示模式", "info");
  } else {
    lastAgentLogId = 0;
    lastAgentStatusMs = 0;
    lastAgentStatusRev = 0;
    logs.set([]);
    setCatalogHttpBase(`${DEFAULT_BASE_URL}/api/catalog/image?path=`);
    previewSynced.set(false);
    childNotes.set("real preview bridge");
    if (previewRef) {
      previewSynced.set(true);
      previewRef.command("setAgentLogs", { active: true });
      previewRef.command("sync", {});
    }
    void refreshDevices();
    startAgentStatusPolling();
    void loadRemoteSystemSettings();
    resetRemoteTeamsSync();
    void loadRemoteTeams({ force: true });
    void loadRemoteCollection();
    void loadRemoteUiPrefs();
    void refreshShowcaseCacheStats();
    void refreshStats();
    if (!silent) pushToast("已切换为真实桥接模式", "info");
  }
}

// ---------------------------------------------------------------- Device Target (PC vs MuMu / ADB)

const MOCK_DEVICES: DeviceInfo[] = [
  { serial: "win:session", name: "PC 子会话", state: "ready", kind: "win", is_emulator: false, current: true },
  { serial: "mumu:0", name: "MuMu 模拟器 #0", state: "device", kind: "mumu", is_emulator: true, current: false },
  { serial: "mumu:1", name: "MuMu 模拟器 #1", state: "stopped", kind: "mumu", is_emulator: true, current: false },
];

export const availableDevices = signal<DeviceInfo[]>(MOCK_DEVICES);
export const selectedDeviceSerial = signal<string>("win:session");
export const deviceConnecting = signal<boolean>(false);
export const deviceStatusNote = signal<string>("");

export function deviceTargetMode(): DeviceTargetMode {
  const s = selectedDeviceSerial();
  if (s.startsWith("mumu:")) return "mumu";
  if (!s || s === "win:session") return "pc";
  return "adb";
}

export function emulatorDevices(): DeviceInfo[] {
  return availableDevices().filter((d) => d.kind === "mumu" || d.kind === "adb");
}

export function selectedDeviceInfo(): DeviceInfo | null {
  const s = selectedDeviceSerial();
  return availableDevices().find((d) => d.serial === s) ?? null;
}

export async function refreshDevices(): Promise<DeviceInfo[]> {
  if (dataMode() !== "real") {
    return availableDevices();
  }
  if (typeof globalThis.fetch !== "function") return availableDevices();
  try {
    const list = await fetchDevices();
    availableDevices.set(list);
    const cur = list.find((d) => d.current);
    if (cur) {
      selectedDeviceSerial.set(cur.serial);
    }
    return list;
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    deviceStatusNote.set(`获取设备列表失败：${msg}`);
    return availableDevices();
  }
}

export async function connectSelectedDevice(serialOverride?: string): Promise<boolean> {
  const serial = (serialOverride ?? selectedDeviceSerial()) || "win:session";
  selectedDeviceSerial.set(serial);
  if (dataMode() !== "real") {
    availableDevices.update((list) =>
      list.map((d) => ({ ...d, current: d.serial === serial })),
    );
    const label = serial === "win:session" ? "PC 子会话" : serial;
    deviceStatusNote.set(`Mock：已切换到 ${label}`);
    pushToast(`已切换到 ${label}（Mock）`, "ok");
    return true;
  }
  if (deviceConnecting()) return false;
  deviceConnecting.set(true);
  deviceStatusNote.set(`正在连接 ${serial}…`);
  try {
    await connectDevice(serial);
    await refreshDevices();
    deviceStatusNote.set(`已连接：${serial}`);
    pushToast(`已连接设备：${serial}`, "ok");
    return true;
  } catch (e) {
    const raw = e instanceof Error ? e.message : String(e);
    const m = raw.match(/^\d+\s+\S+:\s*(.*)$/);
    const detail = m ? m[1] : raw;
    deviceStatusNote.set(detail);
    pushToast(`连接失败：${detail}`, "error");
    return false;
  } finally {
    deviceConnecting.set(false);
  }
}

export function selectDeviceTargetMode(mode: "pc" | "mumu"): void {
  if (mode === "pc") {
    selectedDeviceSerial.set("win:session");
    deviceStatusNote.set("已选择 PC 子会话");
    if (dataMode() === "real") {
      void connectSelectedDevice("win:session");
    } else {
      availableDevices.update((list) =>
        list.map((d) => ({ ...d, current: d.serial === "win:session" })),
      );
      pushToast("已切换为 PC 子会话模式（Mock）", "info");
    }
    return;
  }
  const emus = emulatorDevices();
  const preferred =
    emus.find((d) => d.kind === "mumu" && d.state === "device") ??
    emus.find((d) => d.kind === "mumu") ??
    emus[0];
  if (preferred) {
    selectedDeviceSerial.set(preferred.serial);
    deviceStatusNote.set(
      preferred.state === "stopped"
        ? `已选择 ${preferred.name || preferred.serial}（未启动，请先启动模拟器再连接）`
        : `已选择 ${preferred.name || preferred.serial}`,
    );
  } else {
    selectedDeviceSerial.set("mumu:0");
    deviceStatusNote.set("未检测到 MuMu 实例，请先启动模拟器后点击刷新");
  }
  if (dataMode() === "real") {
    void refreshDevices();
  } else if (preferred) {
    availableDevices.update((list) =>
      list.map((d) => ({ ...d, current: d.serial === preferred.serial })),
    );
    pushToast(`已切换为模拟器模式（${preferred.serial}）`, "info");
  }
}

export const STAGE_LABEL: Record<string, string> = {
  idle: "远程窗口未打开",
  starting: "正在打开远程窗口…",
  connecting: "连接中…",
  logging_in: "登录子会话…",
  connected: "子会话已连接",
  disconnected: "远程窗口已关闭",
  closed: "远程窗口已退出（游戏继续）",
  logged_off: "子会话已注销",
  logoff_failed: "注销失败",
  error: "错误",
};

function sendReal(name: string, args?: unknown): void {
  previewRef?.command(name, args ?? {});
}

export function onPreviewCreds(e: CredStatePayload): void {
  if (dataMode() !== "real") return;
  hasSavedCred.set(Boolean(e.hasSavedCred));
  const u = e.savedUser ?? "";
  savedUser.set(u);
  if (u && !credUsername()) credUsername.set(u);
}

export function onPreviewState(e: PreviewStatePayload): void {
  if (dataMode() !== "real") return;
  childStage.set(e.state as ChildStage);
  childDetail.set(e.detail ?? "");
  childNotes.set(e.notes ?? "");
  childSessionId.set(e.session ?? null);
  if (e.hasSavedCred !== undefined) {
    hasSavedCred.set(Boolean(e.hasSavedCred));
    savedUser.set(e.savedUser ?? "");
    if (e.savedUser && !credUsername()) credUsername.set(e.savedUser);
  }
  if (e.signInName) {
    signInName.set(e.signInName);
    if (!credUsername()) credUsername.set(e.signInName);
  }
  if (e.state === "logoff_failed") {
    pendingQuit.set(false);
    exitError.set(e.detail ?? "注销子会话失败");
    showCreds.set(false);
    return;
  }
  if (e.state === "logged_off") {
    exitError.set("");
    showCreds.set(false);
    viewMode.set("none");
    return;
  }
  if (
    e.state === "starting" ||
    e.state === "connected" ||
    e.state === "connecting" ||
    e.state === "logging_in"
  ) {
    showCreds.set(false);
    exitError.set("");
  } else if (e.state === "error") {
    credPassword.set("");
    showCreds.set(true);
  } else if (e.state === "closed" || e.state === "disconnected" || e.state === "idle") {
    showCreds.set(false);
    if (e.state !== "disconnected") viewMode.set("none");
  }
}

export function onPreviewView(e: PreviewViewPayload): void {
  if (dataMode() !== "real") return;
  if (e.view === "parked") {
    viewMode.set("parked");
    if (!suppressViewFocus()) Window.get("main")?.focus();
  } else if (e.view === "offscreen") {
    viewMode.set("parked");
  } else if (e.view === "shown") {
    viewMode.set("shown");
    suppressViewFocus.set(false);
  }
}

export function openCredsDialog(): void {
  if (!credUsername()) {
    const preferred = savedUser() || signInName();
    if (preferred) credUsername.set(preferred);
  }
  showCreds.set(true);
}

export function openViewer(): void {
  if (dataMode() === "mock") {
    childStage.set("connected");
    childSessionId.set(3);
    viewMode.set("shown");
    childDetail.set("");
    childNotes.set("mock · 1920×1080 WGC");
    shotSeq.update((s) => s + 1);
    appendLog("info", "[子会话] Mock：远程窗口已打开并连接 session=3");
    pushToast("已连接 Mock 子会话（session=3）", "ok");
    return;
  }
  if (!previewRef) {
    pendingOpenViewer = "interactive";
    selectTask("preview", true);
    return;
  }
  dispatchRealOpenViewer(false);
}

export function submitCreds(): void {
  const user = credUsername() || savedUser() || signInName();
  if (!user) return;
  credUsername.set(user);
  if (dataMode() === "mock") {
    if (rememberCred()) {
      hasSavedCred.set(true);
      savedUser.set(user);
    }
    childStage.set("connected");
    childSessionId.set(3);
    viewMode.set("shown");
    childDetail.set("");
    credPassword.set("");
    showCreds.set(false);
    appendLog("info", `[子会话] Mock：已使用 ${user} 登录子会话`);
    pushToast("凭据校验通过（Mock）", "ok");
    return;
  }
  sendReal("connect", { user, password: credPassword(), remember: rememberCred() });
}

export function clearSavedCred(): void {
  if (dataMode() === "mock") {
    hasSavedCred.set(false);
    savedUser.set("");
    pushToast("已清除已保存凭据（Mock）", "info");
    return;
  }
  sendReal("clearSavedCred", {});
}

export function setManualMode(next: boolean): void {
  manualMode.set(next);
  if (dataMode() === "real") {
    sendReal("viewOnly", { on: !next });
    if (next) sendReal("focus");
  }
}

export function parkViewer(): void {
  if (dataMode() === "mock") {
    if (childStage() !== "connected") {
      pushToast("远程窗口未打开", "warn");
      return;
    }
    viewMode.set("parked");
    exitError.set("");
    appendLog("info", "[子会话] Mock：远程窗口已隐藏到后台，游戏与预览继续");
    pushToast("已隐藏远程窗口（游戏继续）", "info");
    return;
  }
  sendReal("park");
  exitError.set("");
}

export function quitViewer(): void {
  if (dataMode() === "mock") {
    viewMode.set("none");
    if (childStage() === "connected") {
      childStage.set("closed");
      childDetail.set("远程窗口已退出；游戏仍在子会话中运行，预览暂停");
    }
    showCreds.set(false);
    appendLog("info", "[子会话] Mock：远程窗口进程已退出（游戏继续）");
    pushToast("远程窗口已退出（游戏继续）", "info");
    return;
  }
  sendReal("close");
  showCreds.set(false);
  childDetail.set("");
}

export function logoffChild(): void {
  if (dataMode() === "mock") {
    stopTask(true);
    childStage.set("logged_off");
    childSessionId.set(null);
    viewMode.set("none");
    childDetail.set("子会话已注销");
    pendingQuit.set(false);
    exitError.set("");
    appendLog("warn", "[子会话] Mock：子会话已注销");
    pushToast("子会话已注销（Mock）", "info");
    return;
  }
  sendReal("logoff");
}

export function restoreMainWindow(): void {
  suppressViewFocus.set(false);
  if (dataMode() === "real") {
    void syncAgentStatus();
  }
  if (!desktopAvailable) return;
  const win = Window.get("main");
  if (!win) return;
  win.show();
  win.restore();
  win.focus();
}

export function keepRunningOnExit(): void {
  exitRequested.set(false);
  exitError.set("");
  showCreds.set(false);
  suppressViewFocus.set(true);
  if (dataMode() === "mock") {
    if (childStage() === "connected") viewMode.set("parked");
    if (desktopAvailable && appSettings().minimizeToTray) {
      Application.setQuitMode("explicit");
      Window.get("main")?.hide();
    } else {
      Window.get("main")?.minimize();
    }
    return;
  }
  sendReal("park", { offscreen: true });
  if (desktopAvailable && appSettings().minimizeToTray) {
    Application.setQuitMode("explicit");
    Window.get("main")?.hide();
  } else {
    Window.get("main")?.minimize();
  }
}

export function stopAndLogoffOnExit(): void {
  if (pendingQuit()) return;
  exitError.set("");
  if (dataMode() === "mock") {
    logoffChild();
    exitRequested.set(false);
    return;
  }
  pendingQuit.set(true);
  sendReal("logoff");
}

// ---------------------------------------------------------------- Teams & Theme Packs

export const teams = signal<TeamRecord[]>(INITIAL_TEAMS);
export const dailyTeams = signal<DailyTeamMapping>({
  expByType: { slash: 2, pierce: 2, blunt: 2, all: 2 },
  threadByDay: [3, 3, 3, 3, 3, 3, 3],
});
export const teamsSubView = signal<TeamsSubView>("roster");
export const rotationQueue = signal<string[]>(
  INITIAL_TEAMS.filter((t) => t.purpose === "mirror" && t.enabledInRotation)
    .sort((a, b) => (a.queuePosition || a.number) - (b.queuePosition || b.number))
    .map((t) => t.id),
);
export const hardMirrorTeamId = signal<string>("");
export const teamFilter = signal<"all" | "mirror" | "luxcavation" | "general">("all");
export const teamSelectMode = signal<"name" | "number">("name");
export const editingDraft = signal<TeamRecord | null>(null);
export const editingIsNew = signal(false);
export const editingTab = signal<TeamEditorTab>("basic");
export const narrowTeamDetailOpen = signal(false);
export const presetPickerOpen = signal(false);
export const deletingTeamId = signal<string | null>(null);

export const remoteTeamsLoaded = signal(false);
const REMOTE_TEAMS_RETRY_MS = 5000;
let remoteTeamsLoadPromise: Promise<boolean> | null = null;
let remoteTeamsLoadGen = 0;
let lastRemoteTeamsAttemptMs = 0;
let lastRemoteTeamsError = "";

function resetRemoteTeamsSync(): void {
  remoteTeamsLoadGen += 1;
  remoteTeamsLoaded.set(false);
  remoteTeamsLoadPromise = null;
  lastRemoteTeamsAttemptMs = 0;
  lastRemoteTeamsError = "";
}

export async function loadRemoteTeams(opts?: { force?: boolean }): Promise<boolean> {
  if (dataMode() !== "real" || typeof globalThis.fetch !== "function") return false;
  if (remoteTeamsLoadPromise !== null) return remoteTeamsLoadPromise;
  const force = opts?.force === true;
  const now = Date.now();
  if (!force && !remoteTeamsLoaded() && lastRemoteTeamsAttemptMs > 0 && now - lastRemoteTeamsAttemptMs < REMOTE_TEAMS_RETRY_MS) {
    return false;
  }
  lastRemoteTeamsAttemptMs = now;
  const gen = ++remoteTeamsLoadGen;
  const runPromise = (async (): Promise<boolean> => {
    try {
      const payload = await fetchTeams();
      if (dataMode() !== "real" || remoteTeamsLoadGen !== gen) return false;
      if (!payload || !Array.isArray(payload.teams)) {
        if (lastRemoteTeamsError !== "invalid_payload") {
          lastRemoteTeamsError = "invalid_payload";
          appendLog("warn", "[编队] 后端返回的编队数据格式无效，保留本地列表");
        }
        return false;
      }
      if (payload.teams.length === 0) {
        remoteTeamsLoaded.set(true);
        lastRemoteTeamsError = "";
        return true;
      }
      const res = importTeamsJson(JSON.stringify(payload), "all");
      if (res.ok) {
        remoteTeamsLoaded.set(true);
        lastRemoteTeamsError = "";
        appendLog("info", `[编队] 已从后端加载 ${payload.teams.length} 个编队`);
        return true;
      }
      if (lastRemoteTeamsError !== res.error) {
        lastRemoteTeamsError = res.error;
        appendLog("warn", `[编队] 后端编队校验失败，保留本地列表：${res.error}`);
      }
      return false;
    } catch (err) {
      if (dataMode() !== "real" || remoteTeamsLoadGen !== gen) return false;
      const msg = err instanceof Error ? err.message : String(err);
      if (lastRemoteTeamsError !== msg) {
        lastRemoteTeamsError = msg;
        appendLog("warn", `[编队] 暂未加载后端编队，稍后自动重试：${msg}`);
      }
      return false;
    } finally {
      if (remoteTeamsLoadGen === gen) {
        remoteTeamsLoadPromise = null;
      }
    }
  })();
  remoteTeamsLoadPromise = runPromise;
  return runPromise;
}

// ---------------------------------------------------------------- Owned Collection (BOX)

export interface OwnedCollectionState {
  updatedAtMs: number;
  identities: Set<string>;
  egos: Set<string>;
}

export interface CollectionMissingItem {
  id: string;
  label: string;
}

export interface CollectionMissing {
  identities: CollectionMissingItem[];
  egos: CollectionMissingItem[];
  total: number;
}

export const collection = signal<OwnedCollectionState>({
  updatedAtMs: 0,
  identities: new Set(),
  egos: new Set(),
});

/** True after a successful scan produced a collection snapshot (or backend had one). */
export function collectionReady(): boolean {
  return collection().updatedAtMs > 0;
}

export function collectionCounts(): { identities: number; egos: number; updatedAtMs: number } {
  const c = collection();
  return { identities: c.identities.size, egos: c.egos.size, updatedAtMs: c.updatedAtMs };
}

export async function loadRemoteCollection(): Promise<void> {
  if (dataMode() !== "real" || typeof globalThis.fetch !== "function") return;
  try {
    const payload = await fetchCollection();
    const ids = Array.isArray(payload?.identities)
      ? payload.identities.filter((v): v is string => typeof v === "string" && /^\d+$/.test(v))
      : [];
    const egos = Array.isArray(payload?.egos)
      ? payload.egos.filter((v): v is string => typeof v === "string" && /^\d+$/.test(v))
      : [];
    const updatedAtMs =
      typeof payload?.updatedAtMs === "number" && Number.isFinite(payload.updatedAtMs)
        ? payload.updatedAtMs
        : 0;
    collection.set({
      updatedAtMs,
      identities: new Set(ids),
      egos: new Set(egos),
    });
    if (updatedAtMs > 0) {
      appendLog("info", `[收藏] 已加载已拥有：人格 ${ids.length}，E.G.O ${egos.length}`);
    }
  } catch {
    // Keep previous snapshot when backend is older or offline
  }
}

/** Base LCB identity / base ZAYIN E.G.O are always owned. */
export function isIdentityOwned(id: string): boolean {
  if (!id) return false;
  const entry = getIdentity(id);
  if (entry && entry.idMod === 1) return true;
  return collection().identities.has(id);
}

export function isEgoOwned(id: string): boolean {
  if (!id) return false;
  const entry = getEgo(id);
  if (entry && entry.egoMod === 1) return true;
  return collection().egos.has(id);
}

export function loadoutMissing(loadouts: SinnerLoadout[] | undefined): CollectionMissing {
  const identities: CollectionMissingItem[] = [];
  const egos: CollectionMissingItem[] = [];
  const seen = new Set<string>();
  for (const s of loadouts ?? []) {
    if (s.identityId && !isIdentityOwned(s.identityId) && !seen.has(`i:${s.identityId}`)) {
      seen.add(`i:${s.identityId}`);
      identities.push({
        id: s.identityId,
        label: formatIdentityTitle(getIdentity(s.identityId)),
      });
    }
    for (const egoId of s.egos ?? []) {
      if (egoId && !isEgoOwned(egoId) && !seen.has(`e:${egoId}`)) {
        seen.add(`e:${egoId}`);
        egos.push({ id: egoId, label: formatEgoName(getEgo(egoId)) });
      }
    }
  }
  return { identities, egos, total: identities.length + egos.length };
}

export function missingSummaryText(missing: CollectionMissing): string {
  const parts = [...missing.identities.map((x) => x.label), ...missing.egos.map((x) => `E.G.O ${x.label}`)];
  return parts.join("、");
}

export function persistTeamsRemote(): void {
  if (dataMode() !== "real" || typeof globalThis.fetch !== "function") return;
  if (!remoteTeamsLoaded()) {
    appendLog("warn", "[编队] 尚未同步后端编队，已跳过覆盖写入以免丢失远端配置");
    return;
  }
  const payload = {
    version: 1,
    teams: teams().slice().sort((a, b) => a.number - b.number),
    dailyTeams: dailyTeams(),
    rotationQueue: rotationQueue(),
    hardMirrorTeamId: hardMirrorTeamId(),
  };
  void saveTeams(payload).catch(() => {
    // Silent fallback when running against an older agent binary without /api/teams
  });
}

export function setDailyExpTeam(kind: keyof DailyTeamMapping["expByType"], teamNumber: number): void {
  const num = Math.max(1, Math.min(40, Math.round(teamNumber) || 1));
  dailyTeams.update((cur) => ({
    ...cur,
    expByType: { ...cur.expByType, [kind]: num },
  }));
  persistTeamsRemote();
}

export function setDailyThreadTeam(dayIndex: number, teamNumber: number): void {
  if (dayIndex < 0 || dayIndex > 6) return;
  const num = Math.max(1, Math.min(40, Math.round(teamNumber) || 1));
  dailyTeams.update((cur) => {
    const next = [...cur.threadByDay] as DailyTeamMapping["threadByDay"];
    next[dayIndex] = num;
    return { ...cur, threadByDay: next };
  });
  persistTeamsRemote();
}

export function applyPresetToDraft(preset: TeamPreset, slot: number): TeamRecord {
  const base = createBlankTeam(slot);
  const loadouts = preset.loadouts ? cloneLoadouts(preset.loadouts) : createDefaultLoadouts();
  const fb = orderedSinnerKeys(loadouts);
  return {
    ...base,
    name: preset.name,
    purpose: preset.purpose,
    system: preset.system,
    difficultyLimit: preset.difficultyLimit,
    code: preset.code,
    source: preset.code ? "code" : "manual",
    loadouts,
    frontSinners: fb.front,
    backSinners: fb.back,
    strategy: defaultStrategyConfig(preset.strategyId),
    presetId: preset.id,
    mirror: buildMirrorConfigFromPreset(preset),
  };
}

function validateLoadoutsRaw(raw: unknown): SinnerLoadout[] | string {
  if (!Array.isArray(raw) || raw.length !== 12) {
    return "loadouts 必须为长度为 12 的罪人数组";
  }
  const seen = new Set<number>();
  const out: SinnerLoadout[] = [];
  for (let i = 0; i < raw.length; i++) {
    const item = raw[i] as Record<string, unknown> | null;
    if (!item || typeof item !== "object") return `loadouts[${i}] 格式无效`;
    const sinnerId = Number(item.sinnerId);
    if (!Number.isInteger(sinnerId) || sinnerId < 1 || sinnerId > 12 || seen.has(sinnerId)) {
      return `loadouts[${i}].sinnerId 必须是 1–12 的唯一整数`;
    }
    seen.add(sinnerId);
    const identityId = typeof item.identityId === "string" ? item.identityId : "";
    const order = Number(item.order);
    if (!Number.isInteger(order) || order < 0 || order > 12) {
      return `loadouts[${i}].order 必须是 0–12 的整数`;
    }
    if (!Array.isArray(item.egos) || item.egos.length !== 5 || item.egos.some((e) => typeof e !== "string")) {
      return `loadouts[${i}].egos 必须是长度为 5 的字符串数组`;
    }
    out.push({
      sinnerId,
      identityId,
      order,
      egos: [...(item.egos as [string, string, string, string, string])],
    });
  }
  return out.sort((a, b) => a.sinnerId - b.sinnerId);
}

function isValidPurpose(v: unknown): v is TeamPurpose {
  return v === "mirror" || v === "luxcavation" || v === "general";
}

function isValidSystem(v: unknown): v is SystemName {
  return typeof v === "string" && (SYSTEM_NAMES as readonly string[]).includes(v);
}

function isValidStrategyId(v: unknown): v is StrategyId {
  return typeof v === "string" && Object.prototype.hasOwnProperty.call(STRATEGY_BY_ID, v);
}

function normalizeMirrorFromRaw(rawMirror: unknown, system: SystemName): TeamMirrorConfig | string {
  const base = defaultMirrorConfig(system);
  if (!rawMirror || typeof rawMirror !== "object") return base;
  const m = rawMirror as Record<string, unknown>;

  let ignoreShop = base.ignoreShop;
  if (m.ignoreShop !== undefined) {
    if (!Array.isArray(m.ignoreShop) || (m.ignoreShop.length !== 5 && m.ignoreShop.length !== 15)) {
      return "mirror.ignoreShop 必须为长度为 5 或 15 的数组（0=进店，1=跳过）";
    }
    const vals = m.ignoreShop.map((x) => Number(x));
    if (vals.some((v) => v !== 0 && v !== 1)) {
      return "mirror.ignoreShop 仅允许 0 或 1";
    }
    ignoreShop = vals;
  }

  let starlightLevels = base.starlightLevels;
  if (m.starlightLevels !== undefined) {
    if (!Array.isArray(m.starlightLevels) || m.starlightLevels.length !== 10) {
      return "mirror.starlightLevels 必须为长度为 10 的数组";
    }
    const vals = m.starlightLevels.map((x) => Number(x));
    if (vals.some((v) => !Number.isInteger(v) || v < 0 || v > 3)) {
      return "mirror.starlightLevels 仅允许 0–3 的整数";
    }
    starlightLevels = vals;
  }

  const discardSystems = defaultDiscardSystems();
  if (Array.isArray(m.discardSystems)) {
    for (const s of m.discardSystems) {
      if (isValidSystem(s)) discardSystems[s] = true;
    }
  } else if (m.discardSystems && typeof m.discardSystems === "object") {
    for (const s of SYSTEM_NAMES) {
      discardSystems[s] = Boolean((m.discardSystems as Record<string, unknown>)[s]);
    }
  }

  const rawMode = Number(m.skillReplacementMode ?? base.skillReplacementMode);
  const skillReplacementMode = (
    Number.isInteger(rawMode) && rawMode >= 0 && rawMode <= 4 ? rawMode : 0
  ) as 0 | 1 | 2 | 3 | 4;

  const floorCount: 5 | 15 = m.floorCount === 15 ? 15 : 5;
  const openingItemsSystem: SystemName = isValidSystem(m.openingItemsSystem) ? m.openingItemsSystem : system;
  const secondSystem: SystemName = isValidSystem(m.secondSystem) ? m.secondSystem : base.secondSystem;
  const observeGifts = Array.isArray(m.observeGifts)
    ? m.observeGifts.filter((x): x is string => typeof x === "string").slice(0, 3)
    : [];

  return {
    ...base,
    routeId: typeof m.routeId === "string" && m.routeId.trim() ? m.routeId : base.routeId,
    floorCount,
    shopStrategy: typeof m.shopStrategy === "string" ? m.shopStrategy : base.shopStrategy,
    rewardCardPriority:
      typeof m.rewardCardPriority === "string" ? m.rewardCardPriority : base.rewardCardPriority,
    customShopping: typeof m.customShopping === "boolean" ? m.customShopping : base.customShopping,
    openingItems: typeof m.openingItems === "boolean" ? m.openingItems : base.openingItems,
    openingItemsSystem,
    openingItemsSelect: Number.isInteger(Number(m.openingItemsSelect))
      ? Math.max(0, Number(m.openingItemsSelect))
      : base.openingItemsSelect,
    discardSystems,
    secondSystemEnabled:
      typeof m.secondSystemEnabled === "boolean" ? m.secondSystemEnabled : base.secondSystemEnabled,
    secondSystem,
    secondSystemStartFloor: Math.max(1, Math.min(15, Number(m.secondSystemStartFloor) || base.secondSystemStartFloor)),
    secondSystemFuseIV:
      typeof m.secondSystemFuseIV === "boolean" ? m.secondSystemFuseIV : base.secondSystemFuseIV,
    secondSystemBuy: typeof m.secondSystemBuy === "boolean" ? m.secondSystemBuy : base.secondSystemBuy,
    secondSystemReward:
      typeof m.secondSystemReward === "boolean" ? m.secondSystemReward : base.secondSystemReward,
    secondSystemUpgrade:
      typeof m.secondSystemUpgrade === "boolean" ? m.secondSystemUpgrade : base.secondSystemUpgrade,
    avoidSkill3: typeof m.avoidSkill3 === "boolean" ? m.avoidSkill3 : base.avoidSkill3,
    prioritizeSkill3: typeof m.prioritizeSkill3 === "boolean" ? m.prioritizeSkill3 : base.prioritizeSkill3,
    useDamageP: typeof m.useDamageP === "boolean" ? m.useDamageP : base.useDamageP,
    reFormationEachFloor:
      typeof m.reFormationEachFloor === "boolean" ? m.reFormationEachFloor : base.reFormationEachFloor,
    defenseStrategy:
      m.defenseStrategy === "ryoshuSolo" || m.defenseStrategy === "firstTurn" || m.defenseStrategy === "none"
        ? m.defenseStrategy
        : base.defenseStrategy,
    useStarlight: typeof m.useStarlight === "boolean" ? m.useStarlight : base.useStarlight,
    starlightLevels,
    ignoreShop,
    doNotBuy: typeof m.doNotBuy === "boolean" ? m.doNotBuy : base.doNotBuy,
    doNotFuse: typeof m.doNotFuse === "boolean" ? m.doNotFuse : base.doNotFuse,
    doNotEnhance: typeof m.doNotEnhance === "boolean" ? m.doNotEnhance : base.doNotEnhance,
    doNotSell: typeof m.doNotSell === "boolean" ? m.doNotSell : base.doNotSell,
    doNotHeal: typeof m.doNotHeal === "boolean" ? m.doNotHeal : base.doNotHeal,
    onlySystemFuse: typeof m.onlySystemFuse === "boolean" ? m.onlySystemFuse : base.onlySystemFuse,
    maxKeywordRefresh: Math.max(0, Math.min(20, Math.round(Number(m.maxKeywordRefresh ?? base.maxKeywordRefresh) || 0))),
    maxNormalRefresh: Math.max(0, Math.min(20, Math.round(Number(m.maxNormalRefresh ?? base.maxNormalRefresh) || 0))),
    skillReplacement:
      typeof m.skillReplacement === "boolean" ? m.skillReplacement : base.skillReplacement,
    skillReplacementSelect: Math.max(0, Math.round(Number(m.skillReplacementSelect ?? base.skillReplacementSelect) || 0)),
    skillReplacementMode,
    observeGifts,
    openingGiftQuery: typeof m.openingGiftQuery === "string" ? m.openingGiftQuery : base.openingGiftQuery,
    restartRuleHint: typeof m.restartRuleHint === "string" ? m.restartRuleHint : base.restartRuleHint,
  };
}

function parseTeamRecordRaw(raw: unknown, fallbackNumber?: number): TeamRecord | string {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return "编队 JSON 必须是对象";
  }
  const obj = raw as Record<string, unknown>;
  const num = obj.number !== undefined ? Number(obj.number) : (fallbackNumber ?? 1);
  if (!Number.isInteger(num) || num < 1 || num > 40) {
    return "number 必须是 1–40 的整数";
  }
  if (!isValidSystem(obj.system)) {
    return `system 无效（允许：${SYSTEM_NAMES.join(", ")}）`;
  }
  const purpose: TeamPurpose = obj.purpose === undefined ? "mirror" : isValidPurpose(obj.purpose) ? obj.purpose : ("" as TeamPurpose);
  if (!purpose) {
    return "purpose 无效（允许：mirror / luxcavation / general）";
  }
  const rawStratObj = obj.strategy && typeof obj.strategy === "object" ? (obj.strategy as Record<string, unknown>) : null;
  const rawStratId = obj.strategyId ?? rawStratObj?.strategyId;
  if (!isValidStrategyId(rawStratId)) {
    return "strategyId 无效或未提供";
  }

  const code = typeof obj.code === "string" ? obj.code.trim() : "";
  let loadouts: SinnerLoadout[];
  if (obj.loadouts !== undefined) {
    const validated = validateLoadoutsRaw(obj.loadouts);
    if (typeof validated === "string") return validated;
    loadouts = validated;
  } else if (code) {
    const decoded = tryDecodeTeamCode(code);
    if (!decoded) return "code 无法解析为有效编队码";
    loadouts = decoded.loadouts;
  } else {
    return "必须提供 loadouts（长度 12）或可解析的 code";
  }

  const mirror = normalizeMirrorFromRaw(obj.mirror, obj.system);
  if (typeof mirror === "string") return mirror;

  const baseStrat = defaultStrategyConfig(rawStratId);
  const strategy = rawStratObj
    ? {
        ...baseStrat,
        autoPMode: rawStratObj.autoPMode === "damage" || rawStratObj.autoPMode === "winrate" ? rawStratObj.autoPMode : baseStrat.autoPMode,
        skillBias:
          rawStratObj.skillBias === "auto" ||
          rawStratObj.skillBias === "prioritize_s3" ||
          rawStratObj.skillBias === "avoid_s3"
            ? rawStratObj.skillBias
            : baseStrat.skillBias,
        normalDefenseTurns: Math.max(0, Number(rawStratObj.normalDefenseTurns ?? baseStrat.normalDefenseTurns) || 0),
        focusedDefenseTurns: Math.max(0, Number(rawStratObj.focusedDefenseTurns ?? baseStrat.focusedDefenseTurns) || 0),
        soloFallbackTurns: Math.max(1, Number(rawStratObj.soloFallbackTurns ?? baseStrat.soloFallbackTurns) || 1),
        avoidUnknownEvents:
          typeof rawStratObj.avoidUnknownEvents === "boolean"
            ? rawStratObj.avoidUnknownEvents
            : baseStrat.avoidUnknownEvents,
        defeatLimit: (rawStratObj.defeatLimit === 1 ? 1 : 5) as 1 | 5,
      }
    : baseStrat;

  const fb = orderedSinnerKeys(loadouts);
  const diff =
    obj.difficultyLimit === "normal" || obj.difficultyLimit === "hard" || obj.difficultyLimit === "all"
      ? obj.difficultyLimit
      : "all";
  const name = typeof obj.name === "string" && obj.name.trim() ? obj.name.trim() : `编队 ${num}`;
  return {
    id: typeof obj.id === "string" && obj.id.trim() ? obj.id.trim() : `team-${num}`,
    number: num,
    name,
    purpose,
    system: obj.system,
    source: obj.source === "manual" || obj.source === "code" ? obj.source : code ? "code" : "manual",
    code,
    loadouts,
    frontSinners: fb.front,
    backSinners: fb.back,
    difficultyLimit: diff,
    enabledInRotation: purpose === "mirror" && Boolean(obj.enabledInRotation),
    queuePosition: 0,
    strategy,
    mirror: {
      ...mirror,
      useDamageP: strategy.autoPMode === "damage",
      prioritizeSkill3: strategy.skillBias === "prioritize_s3",
      avoidSkill3: strategy.skillBias === "avoid_s3",
    },
    presetId: typeof obj.presetId === "string" ? obj.presetId : undefined,
    statsRuns: Math.max(0, Math.round(Number(obj.statsRuns) || 0)),
    statsAvgSec: Math.max(0, Math.round(Number(obj.statsAvgSec) || 0)),
  };
}

export function exportTeamsJson(scope: "single" | "all", team?: TeamRecord): string {
  if (scope === "single") {
    const target = team ?? editingDraft() ?? teams()[0];
    if (!target) return "{}";
    return JSON.stringify(
      {
        version: 1,
        ...target,
        strategyId: target.strategy.strategyId,
      },
      null,
      2,
    );
  }
  return JSON.stringify(
    {
      version: 1,
      teams: teams()
        .slice()
        .sort((a, b) => a.number - b.number)
        .map((t) => ({ ...t, strategyId: t.strategy.strategyId })),
      dailyTeams: dailyTeams(),
      rotationQueue: rotationQueue(),
      hardMirrorTeamId: hardMirrorTeamId(),
    },
    null,
    2,
  );
}

export function importTeamsJson(
  raw: string,
  mode: "single" | "all",
): { ok: true; message: string; team?: TeamRecord; count?: number } | { ok: false; error: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { ok: false, error: "JSON 语法错误，请检查括号与引号" };
  }

  if (mode === "single") {
    const fallbackNum = editingDraft()?.number ?? 1;
    const res = parseTeamRecordRaw(parsed, fallbackNum);
    if (typeof res === "string") return { ok: false, error: res };
    const current = editingDraft();
    const merged: TeamRecord = current ? { ...res, id: current.id, number: current.number } : res;
    return { ok: true, message: `已校验并导入编队「${merged.name}」`, team: merged };
  }

  const arr = Array.isArray(parsed)
    ? parsed
    : parsed && typeof parsed === "object" && Array.isArray((parsed as Record<string, unknown>).teams)
      ? ((parsed as Record<string, unknown>).teams as unknown[])
      : null;
  if (!arr || arr.length === 0) {
    return { ok: false, error: "全量导入需为编队数组或包含非空 teams 数组的对象" };
  }
  const nextTeams: TeamRecord[] = [];
  const usedNums = new Set<number>();
  for (let i = 0; i < arr.length; i++) {
    const item = parseTeamRecordRaw(arr[i]);
    if (typeof item === "string") {
      return { ok: false, error: `teams[${i}]: ${item}` };
    }
    if (usedNums.has(item.number)) {
      return { ok: false, error: `编队号 #${item.number} 重复` };
    }
    usedNums.add(item.number);
    nextTeams.push(item);
  }
  teams.set(nextTeams);
  if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
    const obj = parsed as Record<string, unknown>;
    if (Array.isArray(obj.rotationQueue)) {
      const ids = obj.rotationQueue.filter((x): x is string => typeof x === "string");
      rotationQueue.set(ids);
    } else {
      rotationQueue.set(
        nextTeams
          .filter((t) => t.purpose === "mirror" && t.enabledInRotation)
          .sort((a, b) => (a.queuePosition || a.number) - (b.queuePosition || b.number))
          .map((t) => t.id),
      );
    }
    if (typeof obj.hardMirrorTeamId === "string") {
      hardMirrorTeamId.set(obj.hardMirrorTeamId);
    }
  } else {
    rotationQueue.set(
      nextTeams
        .filter((t) => t.purpose === "mirror" && t.enabledInRotation)
        .sort((a, b) => (a.queuePosition || a.number) - (b.queuePosition || b.number))
        .map((t) => t.id),
    );
  }
  recomputeRotationPositions();

  if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
    const dt = (parsed as Record<string, unknown>).dailyTeams as Record<string, unknown> | undefined;
    if (dt && typeof dt === "object") {
      const exp = dt.expByType as Record<string, unknown> | undefined;
      const thr = dt.threadByDay;
      if (
        exp &&
        typeof exp === "object" &&
        Array.isArray(thr) &&
        thr.length === 7 &&
        thr.every((n) => Number.isInteger(Number(n)) && Number(n) >= 1 && Number(n) <= 40)
      ) {
        dailyTeams.set({
          expByType: {
            slash: Math.max(1, Math.min(40, Math.round(Number(exp.slash) || 1))),
            pierce: Math.max(1, Math.min(40, Math.round(Number(exp.pierce) || 1))),
            blunt: Math.max(1, Math.min(40, Math.round(Number(exp.blunt) || 1))),
            all: Math.max(1, Math.min(40, Math.round(Number(exp.all) || 1))),
          },
          threadByDay: thr.map((n) => Number(n)) as DailyTeamMapping["threadByDay"],
        });
      }
    }
  }
  return { ok: true, message: `已导入全部 ${nextTeams.length} 个编队`, count: nextTeams.length };
}

export function teamChoices(): OptionChoice[] {
  const mode = teamSelectMode();
  return teams()
    .slice()
    .sort((a, b) => a.number - b.number)
    .map((t) => ({
      value: String(t.number),
      label: mode === "number" ? `#${String(t.number).padStart(2, "0")}` : `#${t.number} ${t.name}`,
    }));
}

export function openNewTeam(slot?: number): void {
  const used = new Set(teams().map((t) => t.number));
  let target = slot ?? 1;
  if (slot === undefined) {
    while (used.has(target) && target <= 40) target++;
  }
  editingDraft.set(createBlankTeam(Math.min(40, Math.max(1, target))));
  editingIsNew.set(true);
  editingTab.set("basic");
  narrowTeamDetailOpen.set(true);
}

export function openEditTeam(team: TeamRecord): void {
  editingDraft.set({
    ...team,
    loadouts: cloneLoadouts(team.loadouts),
    frontSinners: [...team.frontSinners],
    backSinners: [...team.backSinners],
    strategy: { ...team.strategy },
    mirror: {
      ...team.mirror,
      discardSystems: { ...team.mirror.discardSystems },
      starlightLevels: [...team.mirror.starlightLevels],
      ignoreShop: [...team.mirror.ignoreShop],
      observeGifts: [...team.mirror.observeGifts],
    },
  });
  editingIsNew.set(false);
  editingTab.set("basic");
  narrowTeamDetailOpen.set(true);
}

export function closeTeamEditor(): void {
  editingDraft.set(null);
  narrowTeamDetailOpen.set(false);
}

export function saveTeamDraft(): void {
  const d = editingDraft();
  if (!d) return;
  const check = validateTeamForStrategy(d.strategy.strategyId, d.loadouts);
  if (check.errors.length > 0) {
    pushToast(check.errors[0]!, "error");
    return;
  }
  const fb = orderedSinnerKeys(d.loadouts);
  const legacyDefense: "none" | "firstTurn" | "ryoshuSolo" =
    d.strategy.strategyId === "ryoshu_pseudo_solo"
      ? "ryoshuSolo"
      : d.strategy.strategyId === "first_turn_defense" ||
          d.strategy.strategyId === "opening_defense_split" ||
          d.strategy.strategyId === "all_defense"
        ? "firstTurn"
        : "none";
  const normalized: TeamRecord = {
    ...d,
    name: d.name.trim() || `编队 ${d.number}`,
    frontSinners: fb.front,
    backSinners: fb.back,
    enabledInRotation: d.purpose === "mirror" ? d.enabledInRotation : false,
    mirror: {
      ...d.mirror,
      defenseStrategy: legacyDefense,
      useDamageP: d.strategy.autoPMode === "damage",
      prioritizeSkill3: d.strategy.skillBias === "prioritize_s3",
      avoidSkill3: d.strategy.skillBias === "avoid_s3",
    },
  };
  teams.update((list) => {
    const idx = list.findIndex((t) => t.id === normalized.id || t.number === normalized.number);
    if (idx >= 0) {
      const next = list.slice();
      next[idx] = normalized;
      return next;
    }
    return [...list, normalized].sort((a, b) => a.number - b.number);
  });
  if (normalized.purpose === "mirror" && normalized.enabledInRotation) {
    if (!rotationQueue().includes(normalized.id)) {
      rotationQueue.update((q) => [...q, normalized.id]);
    }
  } else {
    rotationQueue.update((q) => q.filter((id) => id !== normalized.id));
  }
  recomputeRotationPositions();
  editingDraft.set(normalized);
  editingIsNew.set(false);
  persistTeamsRemote();
  pushToast(`已保存 #${String(normalized.number).padStart(2, "0")} ${normalized.name}`, "ok");
}

function recomputeRotationPositions(): void {
  const curTeams = teams();
  const eligibleById = new Map<string, TeamRecord>();
  for (const t of curTeams) {
    if (t.purpose === "mirror" && t.enabledInRotation) {
      eligibleById.set(t.id, t);
    }
  }
  const seen = new Set<string>();
  const ordered: string[] = [];
  for (const id of rotationQueue()) {
    if (eligibleById.has(id) && !seen.has(id)) {
      ordered.push(id);
      seen.add(id);
    }
  }
  const missing = Array.from(eligibleById.values())
    .filter((t) => !seen.has(t.id))
    .sort((a, b) => a.number - b.number);
  for (const t of missing) ordered.push(t.id);

  rotationQueue.set(ordered);
  const posMap = new Map<string, number>();
  ordered.forEach((id, i) => posMap.set(id, i + 1));

  teams.update((list) =>
    list
      .slice()
      .sort((a, b) => a.number - b.number)
      .map((t) => {
        const pos = posMap.get(t.id) ?? 0;
        return {
          ...t,
          enabledInRotation: pos > 0,
          queuePosition: pos,
        };
      }),
  );

  const hardId = hardMirrorTeamId();
  if (hardId && hardId !== "most_rested" && !curTeams.some((t) => t.id === hardId && t.purpose === "mirror")) {
    hardMirrorTeamId.set("");
  }
}

export function orderedRotationTeams(): TeamRecord[] {
  const byId = new Map(teams().map((t) => [t.id, t]));
  const out: TeamRecord[] = [];
  for (const id of rotationQueue()) {
    const t = byId.get(id);
    if (t && t.purpose === "mirror" && t.enabledInRotation) out.push(t);
  }
  return out;
}

export function toggleTeamRotation(teamId: string): void {
  const target = teams().find((t) => t.id === teamId);
  if (!target || target.purpose !== "mirror") return;
  const enabling = !target.enabledInRotation;
  teams.update((list) =>
    list.map((t) => (t.id === teamId ? { ...t, enabledInRotation: enabling } : t)),
  );
  if (enabling) {
    rotationQueue.update((q) => (q.includes(teamId) ? q : [...q, teamId]));
  } else {
    rotationQueue.update((q) => q.filter((id) => id !== teamId));
  }
  recomputeRotationPositions();
  persistTeamsRemote();
}

export function moveRotationTeam(teamId: string, delta: -1 | 1): void {
  const cur = rotationQueue().slice();
  const idx = cur.indexOf(teamId);
  const swapIdx = idx + delta;
  if (idx < 0 || swapIdx < 0 || swapIdx >= cur.length) return;
  const tmp = cur[idx]!;
  cur[idx] = cur[swapIdx]!;
  cur[swapIdx] = tmp;
  rotationQueue.set(cur);
  recomputeRotationPositions();
  persistTeamsRemote();
}

export function pinRotationTeamFirst(teamId: string): void {
  const cur = rotationQueue();
  if (!cur.includes(teamId)) return;
  rotationQueue.set([teamId, ...cur.filter((id) => id !== teamId)]);
  recomputeRotationPositions();
  persistTeamsRemote();
  const name = teams().find((t) => t.id === teamId)?.name ?? teamId;
  pushToast(`已将「${name}」设为下一轮出战`, "ok");
}

export function rotateQueueOnce(): void {
  const cur = rotationQueue();
  if (cur.length <= 1) {
    pushToast("队列至少需要 2 支队伍才能轮转", "warn");
    return;
  }
  const [head, ...rest] = cur;
  rotationQueue.set([...rest, head!]);
  recomputeRotationPositions();
  persistTeamsRemote();
  const nextHead = orderedRotationTeams()[0];
  if (nextHead) pushToast(`已轮转一次，下一轮：#${String(nextHead.number).padStart(2, "0")} ${nextHead.name}`, "info");
}

export function setHardMirrorTeam(teamId: string): void {
  hardMirrorTeamId.set(teamId);
  persistTeamsRemote();
}

function deployedIdentitySet(team: TeamRecord): Set<string> {
  return new Set(team.loadouts.filter((s) => s.order > 0 && s.identityId).map((s) => s.identityId));
}

export function rotationOverlaps(): RotationOverlap[] {
  const list = orderedRotationTeams();
  if (list.length < 2) return [];
  const pairs: RotationOverlap[] = [];
  for (let i = 0; i < list.length; i++) {
    const a = list[i]!;
    const b = list[(i + 1) % list.length]!;
    const isWrap = i === list.length - 1;
    if (list.length === 2 && isWrap) continue;
    const setA = deployedIdentitySet(a);
    const shared = Array.from(deployedIdentitySet(b)).filter((id) => setA.has(id));
    if (shared.length > 0) {
      pairs.push({ teamAId: a.id, teamBId: b.id, isWrap, identityIds: shared });
    }
  }
  return pairs;
}

export function applyRotationPreset(kind: "single" | "ab" | "three"): void {
  const mirrors = teams()
    .filter((t) => t.purpose === "mirror")
    .sort((a, b) => a.number - b.number);
  if (mirrors.length === 0) {
    pushToast("暂无镜牢用途队伍，请先新建或从预设载入", "warn");
    return;
  }
  const targetCount = kind === "single" ? 1 : kind === "ab" ? 2 : 3;
  const picked: TeamRecord[] = [mirrors[0]!];
  const usedIds = new Set(deployedIdentitySet(mirrors[0]!));
  while (picked.length < Math.min(targetCount, mirrors.length)) {
    let best: TeamRecord | null = null;
    let bestOverlap = Number.POSITIVE_INFINITY;
    for (const cand of mirrors) {
      if (picked.some((p) => p.id === cand.id)) continue;
      const overlap = Array.from(deployedIdentitySet(cand)).filter((id) => usedIds.has(id)).length;
      if (overlap < bestOverlap) {
        bestOverlap = overlap;
        best = cand;
      }
    }
    if (!best) break;
    picked.push(best);
    for (const id of deployedIdentitySet(best)) usedIds.add(id);
  }
  const pickedIds = new Set(picked.map((t) => t.id));
  teams.update((list) =>
    list.map((t) => (t.purpose === "mirror" ? { ...t, enabledInRotation: pickedIds.has(t.id) } : t)),
  );
  rotationQueue.set(picked.map((t) => t.id));
  recomputeRotationPositions();
  persistTeamsRemote();
  if (picked.length < targetCount) {
    pushToast(`已启用 ${picked.length} 队（当前镜牢队不足 ${targetCount} 支，可从预设再添加）`, "warn");
  } else {
    pushToast(`已套用 ${targetCount} 队轮换模板`, "ok");
  }
}

export function estimateTeamRestBonus(team: TeamRecord): {
  restBonus: number;
  maxPossible: number;
  totalPoints: number;
  runsSinceLast: number | null;
  deployedCount: number;
} {
  const deployed = team.loadouts.filter((s) => s.order > 0 && s.identityId);
  const completedRuns = mirrorHistory().filter((r) => !r.failed && r.status !== "aborted");
  const lastIdxByIdentity = new Map<string, number>();
  const teamById = new Map(teams().map((t) => [t.id, t]));
  const teamByNum = new Map(teams().map((t) => [t.number, t]));

  for (let i = 0; i < completedRuns.length; i++) {
    const run = completedRuns[i]!;
    const matched = teamById.get(run.teamId) ?? (run.teamNumber > 0 ? teamByNum.get(run.teamNumber) : undefined);
    if (!matched) continue;
    for (const s of matched.loadouts) {
      if (s.order > 0 && s.identityId && !lastIdxByIdentity.has(s.identityId)) {
        lastIdxByIdentity.set(s.identityId, i);
      }
    }
  }

  let bonusSum = 0;
  let minGap: number | null = null;
  for (const s of deployed) {
    const lastIdx = lastIdxByIdentity.get(s.identityId);
    const gap = lastIdx === undefined ? 5 : Math.min(5, lastIdx);
    bonusSum += gap;
    if (minGap === null || gap < minGap) minGap = gap;
  }
  const maxPossible = deployed.length * 5;
  return {
    restBonus: bonusSum,
    maxPossible,
    totalPoints: 60 + bonusSum,
    runsSinceLast: minGap,
    deployedCount: deployed.length,
  };
}

export function deleteTeamById(teamId: string): void {
  teams.update((list) => list.filter((t) => t.id !== teamId));
  rotationQueue.update((q) => q.filter((id) => id !== teamId));
  if (editingDraft()?.id === teamId) {
    editingDraft.set(null);
    narrowTeamDetailOpen.set(false);
  }
  recomputeRotationPositions();
  persistTeamsRemote();
  deletingTeamId.set(null);
  pushToast("已删除编队", "info");
}

export const STARLIGHT_BASE_COSTS = [10, 10, 20, 20, 30, 30, 40, 40, 50, 60] as const;

export function starlightBaseCost(levels: number[]): number {
  return levels.reduce((sum, lvl, i) => sum + (lvl >= 1 ? (STARLIGHT_BASE_COSTS[i] ?? 0) : 0), 0);
}

export function starlightCost(levels: number[]): number {
  return levels.reduce((sum, lvl) => sum + (lvl === 1 ? 40 : lvl === 2 ? 62 : lvl >= 3 ? 90 : 0), 0);
}

// Theme Packs
export const themePacks = signal<ThemePack[]>(INITIAL_THEME_PACKS);
export const packSortByWeight = signal(false);
export const hardMirrorCycle = signal(true);

export function toggleThemePack(id: string): void {
  themePacks.update((list) =>
    list.map((p) => (p.id === id ? { ...p, enabled: !p.enabled } : p)),
  );
}

export function setThemePackWeight(id: string, weight: number): void {
  const clamped = Math.max(0, Math.min(10, Math.round(weight)));
  themePacks.update((list) =>
    list.map((p) => (p.id === id ? { ...p, weight: clamped } : p)),
  );
}

export function setAllThemePacksEnabled(enabled: boolean): void {
  themePacks.update((list) => list.map((p) => ({ ...p, enabled })));
  pushToast(enabled ? "已启用全部主题包" : "已停用全部主题包", "info");
}

export function resetThemePackWeights(): void {
  themePacks.set(INITIAL_THEME_PACKS.map((p) => ({ ...p })));
  pushToast("已恢复默认权重", "info");
}

// ---------------------------------------------------------------- Tasks & Queue & Execution

export const tasks: TaskMeta[] = createTasks(teamChoices);

function buildDefaultTaskOptions(): Record<string, Record<string, string>> {
  const out: Record<string, Record<string, string>> = {};
  for (const t of tasks) {
    out[t.id] = {};
    for (const opt of t.options) {
      out[t.id][opt.key] = opt.defaultValue;
    }
  }
  return out;
}

export const taskOptsMap = signal<Record<string, Record<string, string>>>(buildDefaultTaskOptions());
export const queueEnabled = signal<Record<string, boolean>>(
  Object.fromEntries(tasks.filter((t) => t.queueable).map((t) => [t.id, Boolean(t.defaultEnabled)])),
);

export const afterCompletion = signal<AfterCompletionConfig>({
  actions: [],
  power: "none",
  keep: true,
});

export function afterCompletionSummary(): string {
  const cfg = afterCompletion();
  const labels = cfg.actions
    .map((id) => AFTER_EXIT_ACTIONS.find((a) => a.value === id)?.label ?? id);
  if (cfg.power !== "none") {
    labels.push(AFTER_POWER_ACTIONS.find((a) => a.value === cfg.power)?.label ?? cfg.power);
  }
  const core = labels.length > 0 ? labels.join(" · ") : "什么也不干";
  return `${core}（${cfg.keep ? "默认" : "仅本次"}）`;
}

export function currentTask(): TaskMeta {
  return tasks.find((t) => t.id === selectedTaskId()) ?? tasks[0];
}

export function getTaskOpt(taskId: string, key: string): string {
  const def = tasks.find((t) => t.id === taskId)?.options.find((o) => o.key === key)?.defaultValue ?? "";
  return taskOptsMap()[taskId]?.[key] ?? def;
}

export function setTaskOpt(taskId: string, key: string, value: string): void {
  taskOptsMap.update((cur) => ({
    ...cur,
    [taskId]: {
      ...(cur[taskId] ?? {}),
      [key]: value,
    },
  }));
}

export function resetTaskOpts(taskId: string): void {
  const meta = tasks.find((t) => t.id === taskId);
  if (!meta) return;
  const fresh: Record<string, string> = {};
  for (const opt of meta.options) fresh[opt.key] = opt.defaultValue;
  taskOptsMap.update((cur) => ({ ...cur, [taskId]: fresh }));
  pushToast(`已重置「${meta.name}」参数`, "info");
}

export function toggleQueueTask(taskId: string): void {
  queueEnabled.update((cur) => ({ ...cur, [taskId]: !cur[taskId] }));
}

export function setAllQueueTasks(on: boolean): void {
  queueEnabled.set(Object.fromEntries(tasks.filter((t) => t.queueable).map((t) => [t.id, on])));
}

export function taskSummaryLine(task: TaskMeta): string {
  const opts = taskOptsMap()[task.id] ?? {};
  const parts: string[] = [];
  for (const o of task.options) {
    if (!o.summary) continue;
    const v = opts[o.key] ?? o.defaultValue;
    if (o.kind === "switch") {
      if (v === "on") parts.push(o.label);
    } else {
      const list = typeof o.choices === "function" ? o.choices() : (o.choices ?? []);
      const label = list.find((c) => c.value === v)?.label ?? v;
      parts.push(label);
    }
  }
  return parts.join(" · ") || (task.options.length === 0 ? "免配置任务" : "默认参数");
}

// ---------------------------------------------------------------- Logs & Stats & Mock Runner

let nextLogId = 4;

function nowTime(): string {
  const d = new Date();
  const p = (n: number) => String(n).padStart(2, "0");
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

export const logs = signal<LogEntry[]>([
  { id: 1, time: "23:52:10", level: "info", message: "[系统] Mock UI 已就绪，当前未连接后端（可随时体验所有页面与模拟任务）" },
  { id: 2, time: "23:52:11", level: "info", message: "[配置] 已加载 3 个编队、12 个镜牢主题包、8 条历史运行记录" },
  { id: 3, time: "23:52:12", level: "info", message: "[提示] 默认 740×615 为 Tab 切换；拉宽至 ≥960px 自动展开三栏监控" },
]);

export const logAutoScroll = signal(true);
export const logEnabled = signal(true);

let lastAgentLogId = 0;
let lastAgentEpoch = 0;
let lastAgentStatusMs = 0;
let lastAgentStatusRev = 0;

function formatIsoTimeLocal(iso: string | undefined): string {
  if (!iso) return nowTime();
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return nowTime();
  const p = (n: number) => String(n).padStart(2, "0");
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

function normalizeLogLevel(raw: string | undefined): LogEntry["level"] {
  if (raw === "warn" || raw === "warning") return "warn";
  if (raw === "error") return "error";
  return "info";
}

let lastKeepaliveTaskId = "";
let realElapsedTimer: ReturnType<typeof setInterval> | null = null;
let keepaliveSyncTimer: ReturnType<typeof setTimeout> | null = null;

function clearKeepaliveSyncTimer(): void {
  if (keepaliveSyncTimer !== null) {
    clearTimeout(keepaliveSyncTimer);
    keepaliveSyncTimer = null;
  }
}

function scheduleKeepaliveSync(): void {
  clearKeepaliveSyncTimer();
  // Coalesce bursty SSE status replays on startup so we only spawn or close the
  // silent keepalive viewer once the final running/idle status settles.
  keepaliveSyncTimer = setTimeout(() => {
    keepaliveSyncTimer = null;
    if (dataMode() !== "real") return;
    const st = taskStatus();
    if (!st.running) {
      lastKeepaliveTaskId = "";
      releaseSilentKeepaliveIfIdle();
      return;
    }
    if (
      deviceTargetMode() === "pc" &&
      lastKeepaliveTaskId !== st.taskId &&
      !["connected", "connecting", "logging_in", "starting"].includes(childStage()) &&
      (hasSavedCred() || Boolean(credPassword()))
    ) {
      lastKeepaliveTaskId = st.taskId;
      ensureSilentKeepaliveForTask();
    }
  }, 450);
}

function clearRealElapsedTimer(): void {
  if (realElapsedTimer !== null) {
    clearInterval(realElapsedTimer);
    realElapsedTimer = null;
  }
}

function tickRealElapsed(): void {
  const m = runMetrics();
  if (!taskStatus().running || m.startedAtMs === null) return;
  const elapsed = Math.max(0, Math.floor((Date.now() - m.startedAtMs) / 1000));
  if (elapsed !== m.elapsedSec) {
    runMetrics.update((cur) => ({ ...cur, elapsedSec: elapsed }));
  }
}

function ensureRealElapsedTimer(): void {
  if (realElapsedTimer !== null) return;
  tickRealElapsed();
  realElapsedTimer = setInterval(() => {
    if (dataMode() !== "real" || !taskStatus().running) {
      clearRealElapsedTimer();
      return;
    }
    tickRealElapsed();
  }, 1000);
}

function syncRunMetricsFromLive(
  summary: StatsSummary | null,
  taskId: string,
  resetIfNoLive: boolean,
): void {
  const live = summary?.live;
  const liveUpdated = summary?.live_updated_ms ?? 0;
  const liveElapsedS = live?.elapsed_s;
  const freshLive =
    taskId === "mirror_dungeon" &&
    live !== undefined &&
    live !== null &&
    typeof liveElapsedS === "number" &&
    liveElapsedS > 0 &&
    liveUpdated > 0 &&
    Date.now() - liveUpdated < 10 * 60 * 1000;
  if (freshLive) {
    const backendStartMs = liveUpdated - Math.round(liveElapsedS * 1000);
    const initElapsed = Math.max(0, Math.floor((Date.now() - backendStartMs) / 1000));
    runMetrics.update((m) => {
      const shouldSnap =
        resetIfNoLive || m.startedAtMs === null || Math.abs(m.startedAtMs - backendStartMs) > 5000;
      return {
        ...m,
        startedAtMs: shouldSnap ? backendStartMs : m.startedAtMs,
        elapsedSec: shouldSnap ? initElapsed : m.elapsedSec,
        floor: typeof live?.floor === "number" && live.floor > 0 ? live.floor : m.floor,
      };
    });
    return;
  }
  if (resetIfNoLive) {
    runMetrics.update((m) => ({
      ...m,
      startedAtMs: Date.now(),
      elapsedSec: 0,
      floor: 0,
    }));
  }
}

export function onAgentStatus(payload: AgentStatusPayload): void {
  if (dataMode() !== "real") return;
  const epoch =
    typeof payload.instance_id === "number" && Number.isFinite(payload.instance_id)
      ? payload.instance_id
      : 0;
  let epochChanged = false;
  if (epoch > 0 && epoch !== lastAgentEpoch) {
    // 后端/agent 重启：事件 id 与日志去重游标都从 0 重新开始。
    epochChanged = true;
    lastAgentEpoch = epoch;
    lastAgentLogId = 0;
    lastAgentStatusMs = 0;
    lastAgentStatusRev = 0;
    lastKeepaliveTaskId = "";
  }
  const rev =
    typeof payload.status_rev === "number" && Number.isFinite(payload.status_rev)
      ? payload.status_rev
      : 0;
  const updatedRaw = payload.updated_at ? new Date(payload.updated_at).getTime() : 0;
  const updatedMs = Number.isFinite(updatedRaw) && updatedRaw > 0 ? updatedRaw : 0;
  // 忽略旧状态（SSE 补发历史/缓存回放/乱序返回），避免把刚同步到的运行中翻回空闲。
  if (rev > 0) {
    if (rev < lastAgentStatusRev) return;
    lastAgentStatusRev = rev;
  } else if (updatedMs > 0 && updatedMs < lastAgentStatusMs) {
    return;
  }
  if (updatedMs > 0) lastAgentStatusMs = updatedMs;

  if (epochChanged) {
    resetRemoteTeamsSync();
    void loadRemoteTeams({ force: true });
  } else if (!remoteTeamsLoaded()) {
    void loadRemoteTeams();
  }

  const taskId = typeof payload.task_id === "string" ? payload.task_id : "";
  const running = taskId.length > 0;
  const prev = taskStatus();
  if (!running) {
    lastKeepaliveTaskId = "";
    clearRealElapsedTimer();
    if (prev.running || epochChanged) {
      taskStatus.set({
        running: false,
        taskId: "",
        taskName: "",
        stage: payload.stage || "空闲",
        progress: null,
      });
      runMetrics.update((m) => ({ ...m, startedAtMs: null, elapsedSec: 0 }));
    }
    scheduleKeepaliveSync();
    return;
  }
  const sameTask = !epochChanged && prev.running && prev.taskId === taskId;
  taskStatus.set({
    running: true,
    taskId,
    taskName: payload.task_name || tasks.find((t) => t.id === taskId)?.name || taskId,
    stage: payload.stage || "执行中",
    progress: prev.progress,
    source: prev.source,
    queueIndex: prev.queueIndex,
    queueTotal: prev.queueTotal,
  });
  syncRunMetricsFromLive(epochChanged ? null : statsSummary(), taskId, !sameTask);
  ensureRealElapsedTimer();
  scheduleKeepaliveSync();
}

const AGENT_STATUS_POLL_MS = 3000;
let agentStatusPollTimer: ReturnType<typeof setInterval> | null = null;

function stopAgentStatusPolling(): void {
  if (agentStatusPollTimer !== null) {
    clearInterval(agentStatusPollTimer);
    agentStatusPollTimer = null;
  }
}

function startAgentStatusPolling(): void {
  if (agentStatusPollTimer !== null) return;
  void syncAgentStatus();
  // 低频兜底轮询：SSE 断流/后端重启后，UI 仍能在数秒内收敛到真实任务状态。
  agentStatusPollTimer = setInterval(() => {
    if (dataMode() !== "real") {
      stopAgentStatusPolling();
      return;
    }
    void syncAgentStatus();
  }, AGENT_STATUS_POLL_MS);
}

export async function syncAgentStatus(): Promise<void> {
  if (dataMode() !== "real" || typeof globalThis.fetch !== "function") return;
  const controller = typeof AbortController === "function" ? new AbortController() : null;
  const timer = controller ? setTimeout(() => controller.abort(), 2500) : null;
  try {
    const res = await globalThis.fetch(
      `${DEFAULT_BASE_URL}/api/status`,
      controller ? { signal: controller.signal } : undefined,
    );
    if (!res.ok) return;
    const data = (await res.json()) as AgentStatusPayload;
    onAgentStatus(data);
  } catch {
    // Ignore transient offline backend
  } finally {
    if (timer !== null) clearTimeout(timer);
  }
}

function parseFloorFromLog(message: string): number {
  const mTitle = message.match(/当前为第\s*(\d+)\s*层/);
  if (mTitle) {
    const f = Number(mTitle[1]);
    if (Number.isInteger(f) && f >= 1 && f <= 15) return f;
  }
  const mTag = message.match(/\[(?:theme_pack|road|event|floor|shop)\s+F(\d+)\b/);
  if (mTag) {
    const f = Number(mTag[1]);
    if (Number.isInteger(f) && f >= 1 && f <= 15) return f;
  }
  return 0;
}

export function onAgentLog(payload: AgentLogPayload): void {
  if (dataMode() !== "real" || !logEnabled()) return;
  const incoming: AgentLogItem[] = Array.isArray(payload.items) ? payload.items : [payload];
  const fresh: LogEntry[] = [];
  let latestFloor = 0;
  for (const it of incoming) {
    if (!it.message) continue;
    const evId = typeof it.id === "number" && Number.isFinite(it.id) ? it.id : 0;
    if (evId > 0) {
      if (evId <= lastAgentLogId) continue;
      lastAgentLogId = evId;
    }
    const parsedFloor = parseFloorFromLog(it.message);
    if (parsedFloor > 0) latestFloor = parsedFloor;
    fresh.push({
      id: nextLogId++,
      time: formatIsoTimeLocal(it.time),
      level: normalizeLogLevel(it.level),
      message: it.message,
    });
  }
  if (fresh.length === 0) return;
  logs.update((list) => [...list, ...fresh].slice(-200));
  if (latestFloor > 0 && isMirrorTask(taskStatus().taskId) && latestFloor !== runMetrics().floor) {
    runMetrics.update((m) => ({ ...m, floor: latestFloor }));
  }
}

export function appendLog(level: LogEntry["level"], message: string): void {
  if (!logEnabled()) return;
  logs.update((list) => [...list.slice(-199), { id: nextLogId++, time: nowTime(), level, message }]);
}

export function clearLogs(): void {
  logs.set([]);
}

export const mirrorHistory = signal<MirrorHistoryEntry[]>(INITIAL_MIRROR_HISTORY);
export const dailyStats = signal<DailyStatEntry[]>(INITIAL_DAILY_STATS);
export const statsSummary = signal<StatsSummary | null>(null);
export const statsRuns = signal<StatRunRecord[]>([]);
export const statsLoading = signal(false);

function formatStatTimestamp(tsMs: number, fallbackDay: string): string {
  if (!Number.isFinite(tsMs) || tsMs <= 0) return fallbackDay || "-";
  const d = new Date(tsMs);
  const mm = String(d.getMonth() + 1).padStart(2, "0");
  const dd = String(d.getDate()).padStart(2, "0");
  const hh = String(d.getHours()).padStart(2, "0");
  const mi = String(d.getMinutes()).padStart(2, "0");
  return `${mm}-${dd} ${hh}:${mi}`;
}

function mapStatRunToHistory(r: StatRunRecord): MirrorHistoryEntry {
  const matchedTeam =
    r.team_number > 0 ? teams().find((t) => t.number === r.team_number) : undefined;
  const fallbackName = r.team
    ? r.team_number > 0
      ? `${r.team} #${r.team_number}`
      : r.team
    : r.team_number > 0
      ? `队伍 #${r.team_number}`
      : "未指定";
  return {
    id: String(r.id),
    completedAt: formatStatTimestamp(r.ts_ms, r.game_day),
    hardMode: r.mode === "hard",
    failed: r.status === "defeated",
    status: r.status,
    complete: r.complete,
    totalSeconds: Math.round(r.duration_s),
    battleSeconds: Math.round(r.battle_s),
    eventSeconds: Math.round(r.event_s),
    shopSeconds: Math.round(r.shop_s),
    findRoadSeconds: Math.round(r.road_s),
    otherSeconds: Math.round(r.other_s),
    battleCount: r.battle_count,
    eventCount: r.event_count,
    shopCount: r.shop_count,
    passCoins: r.pass_coins,
    floorCount: r.floors_cleared || r.floors.length || 0,
    failFloor: r.fail_floor,
    floors: r.floors,
    screenshotIntervalMs: r.screenshot_interval_ms,
    mouseActionIntervalMs: r.mouse_action_interval_ms,
    system: r.team,
    teamId: matchedTeam ? matchedTeam.id : r.team_number > 0 ? `num:${r.team_number}` : "unknown",
    teamName: matchedTeam ? matchedTeam.name : fallbackName,
    teamNumber: r.team_number,
  };
}

export async function refreshStats(): Promise<void> {
  if (dataMode() !== "real" || typeof globalThis.fetch !== "function") return;
  statsLoading.set(true);
  try {
    const [sumRes, runsRes] = await Promise.all([
      globalThis.fetch("http://127.0.0.1:60815/api/stats/summary"),
      globalThis.fetch("http://127.0.0.1:60815/api/stats/runs?limit=200"),
    ]);
    if (sumRes.ok) {
      const summary = (await sumRes.json()) as StatsSummary;
      statsSummary.set(summary);
      if (taskStatus().running) {
        syncRunMetricsFromLive(summary, taskStatus().taskId, false);
        ensureRealElapsedTimer();
      }
      if (Array.isArray(summary.daily) && summary.daily.length > 0) {
        const mappedDaily: DailyStatEntry[] = summary.daily
          .slice()
          .reverse()
          .map((d) => ({
            date: d.game_day,
            exp: d.exp_count,
            thread: d.thread_count,
            enkephalin: d.enkephalin_count,
            mirror: d.mirror_total,
            mirrorCleared: d.mirror_cleared,
            mirrorDefeated: d.mirror_defeated,
            passCoins: d.pass_coins,
            durationSec: Math.round(d.duration_s),
          }));
        dailyStats.set(mappedDaily);
      }
    }
    if (runsRes.ok) {
      const payload = (await runsRes.json()) as { runs?: StatRunRecord[] };
      const list = Array.isArray(payload.runs) ? payload.runs : [];
      statsRuns.set(list);
      mirrorHistory.set(list.map(mapStatRunToHistory));
    }
  } catch {
    // Keep existing snapshot when agent is temporarily unreachable
  } finally {
    statsLoading.set(false);
  }
}

export async function clearStatsHistory(): Promise<boolean> {
  if (dataMode() === "real") {
    if (typeof globalThis.fetch !== "function") return false;
    try {
      const res = await globalThis.fetch("http://127.0.0.1:60815/api/stats/runs", {
        method: "DELETE",
      });
      if (!res.ok) {
        pushToast("清空统计记录失败", "error");
        return false;
      }
      await refreshStats();
      pushToast("已清空刷取统计记录", "ok");
      return true;
    } catch {
      pushToast("无法连接后端，清空失败", "error");
      return false;
    }
  }
  mirrorHistory.set([]);
  pushToast("已清空当前 Mock 统计记录", "ok");
  return true;
}

function buildLocalCsv(): string {
  const esc = (v: unknown): string => {
    const s = String(v ?? "");
    return /[",\r\n]/.test(s) ? `"${s.replaceAll('"', '""')}"` : s;
  };
  const header = "id,date,mode,status,complete,team,team_number,total_s,battle_s,event_s,shop_s,road_s,other_s,pass_coins,floors";
  const rows = mirrorHistory().map((r) =>
    [
      r.id,
      r.completedAt,
      r.hardMode ? "hard" : "normal",
      r.status ?? (r.failed ? "defeated" : "cleared"),
      r.complete !== false && !r.failed ? "true" : "false",
      r.teamName,
      r.teamNumber,
      r.totalSeconds,
      r.battleSeconds,
      r.eventSeconds,
      r.shopSeconds,
      r.findRoadSeconds,
      r.otherSeconds,
      r.passCoins ?? 0,
      r.floorCount,
    ]
      .map(esc)
      .join(","),
  );
  return `\uFEFF${header}\r\n${rows.join("\r\n")}\r\n`;
}

export async function exportStatsCsv(): Promise<void> {
  let csv = "";
  if (dataMode() === "real" && typeof globalThis.fetch === "function") {
    try {
      const res = await globalThis.fetch("http://127.0.0.1:60815/api/stats/export.csv");
      if (!res.ok) {
        pushToast("导出 CSV 失败", "error");
        return;
      }
      csv = await res.text();
    } catch {
      pushToast("无法连接后端，CSV 导出失败", "error");
      return;
    }
  } else {
    csv = buildLocalCsv();
  }
  const g = globalThis as unknown as {
    document?: {
      createElement?: (tag: string) => {
        href: string;
        download: string;
        click: () => void;
      };
    };
    URL?: { createObjectURL?: (b: Blob) => string; revokeObjectURL?: (u: string) => void };
    Blob?: typeof Blob;
  };
  if (g.document?.createElement && g.URL?.createObjectURL && g.Blob) {
    try {
      const blob = new g.Blob([csv], { type: "text/csv;charset=utf-8" });
      const url = g.URL.createObjectURL(blob);
      const a = g.document.createElement("a");
      a.href = url;
      a.download = "limbus_stats.csv";
      a.click();
      g.URL.revokeObjectURL?.(url);
      pushToast("已导出 limbus_stats.csv", "ok");
      return;
    } catch {
      // Fallback toast below
    }
  }
  const lines = Math.max(0, csv.trim().split(/\r?\n/).length - 1);
  pushToast(`CSV 已就绪（${lines} 条）：/api/stats/export.csv`, "ok");
}

export const taskStatus = signal<TaskStatus>({
  running: false,
  taskId: "",
  taskName: "",
  stage: "空闲",
  progress: null,
});

export const runMetrics = signal<RunMetrics>({
  currentRun: 0,
  targetRuns: 0,
  floor: 0,
  maxFloor: 5,
  turn: 0,
  elapsedSec: 0,
  startedAtMs: null,
});

const MIRROR_STEP_LOGS = [
  "扫描局部 ROI 命中 Start_Btn (score=0.02)",
  "正在选择主题包：震荡回响 (权重 9)",
  "进入常规战斗 · 启用伤害 P",
  "第 2 回合：优先三技能释放完成",
  "战斗结算完成，进入奖励卡选择",
  "进入商店 · 购买本体系饰品并检查合成",
  "识别楼层进度更新，继续寻路",
];

const COUNTING_TASK_IDS = new Set([
  "exp_luxcavation",
  "thread_luxcavation",
  "event_stages",
  "spring_cultivation",
  "enkephalin",
  "enkephalin_assembly",
]);

const TASK_STEP_STAGES: Record<string, readonly string[]> = {
  schemacraft: ["读取图式模板", "放置核心构件", "校验构筑结果"],
  daily_task: ["检查每日清单", "执行资源本", "结算每日奖励"],
  claim_rewards: ["打开邮箱与任务", "领取可领奖励", "确认弹窗关闭"],
  enkephalin: ["打开体力面板", "确认换体次数", "兑换完成"],
  exp_luxcavation: ["进入经验本", "自动战斗中", "领取经验奖励"],
  thread_luxcavation: ["进入纽本", "自动战斗中", "领取纺锤奖励"],
  event_stages: ["进入活动关卡", "自动战斗中", "结算关卡掉落"],
  event_exchange: ["打开活动商店", "核对兑换库存", "兑换指定奖励"],
  spring_cultivation: ["进入养成关卡", "执行战斗循环", "结算养成资源"],
  enkephalin_assembly: ["检查体力余量", "合成脑啡肽模块", "合成完成"],
  team_formation: ["打开编队界面", "应用目标配队", "确认编队保存"],
  back_init_menu: ["检测当前界面", "返回主菜单", "确认到达主菜单"],
  restart_game: ["关闭游戏进程", "重新启动客户端", "等待主界面就绪"],
  resonance: ["进入共鸣界面", "同步共鸣预设", "确认完成"],
  infinite_battle: ["检测战斗界面", "自动出牌与 P", "等待回合结算"],
  collection_scan: ["打开罪人图鉴", "逐罪人识别人格", "识别 E.G.O 并保存"],
};

export interface RunningSummary {
  isMirror: boolean;
  isCounting: boolean;
  isQueue: boolean;
  queueLabel: string;
  metricLabel: string;
  metricValue: string;
  compactMetric: string;
  stopButtonLabel: string;
  stopAriaLabel: string;
}

export function isMirrorTask(taskId: string): boolean {
  return taskId === "mirror_dungeon";
}

export function runningSummary(): RunningSummary {
  const st = taskStatus();
  const m = runMetrics();
  const live = statsSummary()?.live ?? null;
  const mirror = isMirrorTask(st.taskId);
  const counting = COUNTING_TASK_IDS.has(st.taskId);
  const isQueue = st.source === "queue" && Boolean(st.queueTotal && st.queueTotal > 0);
  const queueLabel = isQueue ? `${st.queueIndex ?? 1}/${st.queueTotal}` : "";
  const pct = st.progress !== null ? `${Math.round(st.progress)}%` : "执行中";
  const floor = m.floor > 0 ? m.floor : (live?.floor ?? 0);
  const metricLabel = mirror ? "当前楼层" : counting ? "当前进度" : "当前状态";
  const metricValue = mirror
    ? m.maxFloor > 0 && floor > 0
      ? `F${floor}/${m.maxFloor}`
      : st.stage || "执行中"
    : counting
      ? pct
      : "执行中";
  const compactMetric = mirror
    ? m.maxFloor > 0 && floor > 0
      ? `F${floor}/${m.maxFloor}`
      : st.stage || "执行中"
    : st.stage || pct;
  const stopButtonLabel = isQueue ? "停止队列" : "停止任务";
  const stopAriaLabel = isQueue
    ? `停止执行队列（当前：${st.taskName} ${queueLabel}）`
    : `停止「${st.taskName || "当前任务"}」`;

  return {
    isMirror: mirror,
    isCounting: counting,
    isQueue,
    queueLabel,
    metricLabel,
    metricValue,
    compactMetric,
    stopButtonLabel,
    stopAriaLabel,
  };
}

let runnerTimer: ReturnType<typeof setInterval> | null = null;
let mockTick = 0;
let activeQueue: { ids: string[]; index: number } | null = null;

export function formatElapsed(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  const m = Math.floor(s / 60);
  const r = s % 60;
  return `${String(m).padStart(2, "0")}:${String(r).padStart(2, "0")}`;
}

function clearRunnerTimer(): void {
  if (runnerTimer !== null) {
    clearInterval(runnerTimer);
    runnerTimer = null;
  }
}

function launchMockTask(
  taskId: string,
  queueMeta?: { index: number; total: number },
  silentStart = false,
): void {
  const target = tasks.find((t) => t.id === taskId) ?? currentTask();
  clearRunnerTimer();
  if (childStage() !== "connected") {
    childStage.set("connected");
    childSessionId.set(3);
    if (viewMode() === "none") viewMode.set("parked");
  }
  const mirror = isMirrorTask(target.id);
  const stages = TASK_STEP_STAGES[target.id] ?? ["准备执行", "执行中", "收尾确认"];
  const targetRuns = mirror
    ? Number(getTaskOpt("mirror_dungeon", "runs")) || 1
    : 1;
  const maxFloor = mirror
    ? Number(getTaskOpt("mirror_dungeon", "hardTarget")) || 5
    : 0;
  const isQueue = Boolean(queueMeta && queueMeta.total > 0);
  const qIndex = queueMeta ? queueMeta.index + 1 : undefined;
  const qTotal = queueMeta ? queueMeta.total : undefined;
  const qTag = isQueue ? `（队列 ${qIndex}/${qTotal}）` : "";

  mockTick = 0;
  taskStatus.set({
    running: true,
    taskId: target.id,
    taskName: target.name,
    stage: mirror ? "第 1 层 · 寻路中" : stages[0]!,
    progress: mirror ? 8 : 16,
    source: isQueue ? "queue" : "single",
    queueIndex: qIndex,
    queueTotal: qTotal,
  });
  runMetrics.set({
    currentRun: 1,
    targetRuns,
    floor: mirror ? 1 : 0,
    maxFloor,
    turn: mirror ? 1 : 0,
    elapsedSec: 0,
    startedAtMs: Date.now(),
  });
  appendLog("info", `[启动] Mock：开始运行「${target.name}」${qTag}`);
  if (!silentStart) {
    pushToast(
      isQueue
        ? `开始执行队列 ${qIndex}/${qTotal}：${target.name}`
        : `开始模拟运行：${target.name}`,
      "ok",
    );
  }

  runnerTimer = setInterval(() => {
    mockTick++;
    const stepPct = mirror ? 8 : 20;
    const startPct = mirror ? 8 : 16;
    const pct = Math.min(100, startPct + mockTick * stepPct);
    const floor = mirror ? Math.min(maxFloor, 1 + Math.floor((pct / 100) * maxFloor)) : 0;
    const turn = mirror ? 1 + (mockTick % 4) : 0;
    if (!previewPaused()) shotSeq.update((s) => s + 1);
    runMetrics.update((m) => ({
      ...m,
      floor,
      turn,
      elapsedSec: m.elapsedSec + 1,
    }));
    const logLine = mirror
      ? MIRROR_STEP_LOGS[mockTick % MIRROR_STEP_LOGS.length]!
      : stages[Math.min(stages.length - 1, Math.floor((pct / 100) * stages.length))]!;
    taskStatus.set({
      running: true,
      taskId: target.id,
      taskName: target.name,
      stage: mirror ? `第 ${floor}/${maxFloor} 层 · ${logLine.slice(0, 8)}` : logLine,
      progress: pct,
      source: isQueue ? "queue" : "single",
      queueIndex: qIndex,
      queueTotal: qTotal,
    });
    if (mockTick % 2 === 1) appendLog("info", `[${target.name}] ${logLine}`);
    if (pct >= 100) {
      appendLog("info", `[完成] Mock：「${target.name}」${qTag}本轮模拟完成`);
      if (mirror) {
        dailyStats.update((list) =>
          list.map((d, i) => (i === 0 ? { ...d, mirror: d.mirror + 1 } : d)),
        );
      }
      if (activeQueue && activeQueue.index + 1 < activeQueue.ids.length) {
        activeQueue = { ids: activeQueue.ids, index: activeQueue.index + 1 };
        const nextId = activeQueue.ids[activeQueue.index]!;
        launchMockTask(
          nextId,
          { index: activeQueue.index, total: activeQueue.ids.length },
          false,
        );
        return;
      }
      const completedTotal = activeQueue?.ids.length ?? 0;
      activeQueue = null;
      stopTask(true);
      if (completedTotal > 0) {
        appendLog("info", `[完成] Mock：执勤队列已全部完成（${completedTotal}/${completedTotal}）`);
        pushToast(`执勤队列已全部完成（${completedTotal}/${completedTotal}）`, "ok");
      } else {
        pushToast(`模拟完成：${target.name}`, "ok");
      }
    }
  }, 1000);
}

async function launchRealMirrorTask(): Promise<void> {
  if (typeof globalThis.fetch !== "function") {
    pushToast("当前环境不支持发起后端请求", "error");
    return;
  }
  if (!remoteTeamsLoaded()) {
    await loadRemoteTeams({ force: true });
    if (!remoteTeamsLoaded()) {
      appendLog("warn", "[编队] 尚未从后端加载编队，当前使用本地列表启动");
    }
  }
  const hardMirror = getTaskOpt("mirror_dungeon", "difficulty") === "hard";
  const allTeams = teams();
  let rot = orderedRotationTeams().filter((t) =>
    hardMirror ? t.difficultyLimit !== "normal" : t.difficultyLimit !== "hard",
  );
  if (hardMirror) {
    const fixedId = hardMirrorTeamId();
    if (fixedId && fixedId !== "most_rested") {
      const fixed = allTeams.find((t) => t.id === fixedId && t.purpose === "mirror" && t.difficultyLimit !== "normal");
      if (fixed) rot = [fixed];
    }
  }
  const compatibleMirror = allTeams.find(
    (t) => t.purpose === "mirror" && (hardMirror ? t.difficultyLimit !== "normal" : t.difficultyLimit !== "hard"),
  );
  const fallback = rot[0] ?? compatibleMirror ?? allTeams.find((t) => t.purpose === "mirror") ?? allTeams[0] ?? null;
  const optOn = (key: string) => getTaskOpt("mirror_dungeon", key) === "on";
  const settings = appSettings();
  const payload = buildMirrorStartPayload({
    rotationTeams: rot,
    fallbackTeam: fallback,
    mirrorCount: Number(getTaskOpt("mirror_dungeon", "runs")) || 1,
    hardMirror,
    infiniteDungeons: optOn("infinite"),
    noWeeklyBonuses: optOn("noWeekly"),
    floor3Exit: optOn("floorThree"),
    saveRewards: optOn("saveRewards"),
    hardMirrorSingleBonuses: optOn("singleBonus"),
    selectEventPack: optOn("selectEvent"),
    skipEventPack: optOn("skipEvent"),
    reClaimRewards: optOn("reclaim"),
    notSkipWhitegossypium: optOn("cotton"),
    fightToLastMan: optOn("lastMan"),
    trialStrategy: getTaskOpt("mirror_dungeon", "trialStrategy") || "auto",
    achievementMode: getTaskOpt("mirror_dungeon", "achievementMode") || "none",
    allowCoinPowerTrial: optOn("allowCoinPowerTrial"),
    screenshotIntervalMs: settings.screenshotIntervalMs,
    mouseActionIntervalMs: settings.mouseActionIntervalMs,
  });

  try {
    const res = await globalThis.fetch(`${DEFAULT_BASE_URL}/api/tasks/start`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    if (!res.ok) {
      const body = await res.text().catch(() => "");
      appendLog("error", `[镜牢] 启动失败（HTTP ${res.status}）${body ? `: ${body}` : ""}`);
      pushToast(`启动镜牢失败（HTTP ${res.status}）`, "error");
      return;
    }
    const label =
      rot.length >= 2
        ? `${rot.length} 队轮换：${rot.map((t) => `#${t.number} ${t.name}`).join(" → ")}`
        : fallback
          ? `单队：#${fallback.number} ${fallback.name}`
          : "默认配置";
    appendLog("info", `[镜牢] 已提交启动（${label}，${payload.set_mirror_count} 轮）`);
    pushToast(`已启动镜牢（${rot.length >= 2 ? `${rot.length}队轮换` : "单队"}）`, "ok");
    void syncAgentStatus();
  } catch (err) {
    appendLog("error", `[镜牢] 启动请求异常: ${String(err)}`);
    pushToast("无法连接本地 agent，启动镜牢失败", "error");
  }
}

export function startTask(taskId?: string): void {
  const target = taskId
    ? tasks.find((t) => t.id === taskId) ?? currentTask()
    : currentTask();
  if (target.id === "screenshot") {
    shotSeq.update((s) => s + 1);
    appendLog("info", `[截图] Mock：已保存截图 #${shotSeq()} 至本地目录`);
    pushToast(`已保存模拟截图 #${shotSeq()}`, "ok");
    return;
  }
  activeQueue = null;
  if (dataMode() === "real" && target.id === "mirror_dungeon") {
    void launchRealMirrorTask();
    return;
  }
  launchMockTask(target.id);
}

export function startQueue(): void {
  const enabledIds = tasks
    .filter((t) => t.queueable && queueEnabled()[t.id])
    .map((t) => t.id);
  if (enabledIds.length === 0) {
    pushToast("请至少勾选一个队列任务", "warn");
    return;
  }
  activeQueue = { ids: enabledIds, index: 0 };
  launchMockTask(enabledIds[0]!, { index: 0, total: enabledIds.length });
}

export function stopTask(silent = false): void {
  clearRunnerTimer();
  const prev = taskStatus();
  const wasQueue = prev.source === "queue" && Boolean(prev.queueTotal && prev.queueTotal > 0);
  const qTag = wasQueue ? `${prev.queueIndex ?? 1}/${prev.queueTotal}` : "";
  activeQueue = null;
  if (dataMode() === "real" && !silent && typeof globalThis.fetch === "function") {
    void globalThis.fetch(`${DEFAULT_BASE_URL}/api/tasks/stop`, { method: "POST" }).catch(() => {});
    releaseSilentKeepaliveIfIdle();
  }
  taskStatus.set({
    running: false,
    taskId: "",
    taskName: "",
    stage: "空闲",
    progress: null,
    source: undefined,
    queueIndex: undefined,
    queueTotal: undefined,
  });
  runMetrics.update((m) => ({ ...m, startedAtMs: null }));
  if (!silent && prev.taskName) {
    const modePrefix = dataMode() === "real" ? "" : "Mock：";
    if (wasQueue) {
      appendLog("warn", `[停止] ${modePrefix}已停止执勤队列（当前：${prev.taskName} ${qTag}）`);
      pushToast(`已停止队列（当前：${prev.taskName} ${qTag}）`, "warn");
    } else {
      appendLog("warn", `[停止] ${modePrefix}已停止「${prev.taskName}」`);
      pushToast(`已停止：${prev.taskName}`, "warn");
    }
  }
}

// ---------------------------------------------------------------- Settings

export const appSettings = signal<AppSettings>({
  language: "zhCn",
  autoConnectChild: false,
  hotkeysEnabled: true,
  hotkeyToggle: "Ctrl+Shift+S",
  hotkeyPause: "Ctrl+Shift+P",
  memoryProtection: true,
  minimizeToTray: true,
  autostart: false,
  humanInputEnabled: true,
  humanInputPreset: "fast",
  screenshotIntervalMs: 200,
  mouseActionIntervalMs: 60,
  mouseDownDurationMs: null,
  keepScreenAwake: true,
  hdrWarning: true,
  templateBlur: false,
  previewChannel: false,
  updateSource: "github",
  mirrorCdk: "",
  feishuEnabled: false,
  feishuWebhook: "",
  wxpusherSpt: "",
});

export function patchSettings(patch: Partial<AppSettings>): void {
  appSettings.update((cur) => ({ ...cur, ...patch }));
}

function randFloat(): number {
  try {
    if (typeof globalThis.crypto !== "undefined" && typeof globalThis.crypto.getRandomValues === "function") {
      const buf = new Uint32Array(1);
      globalThis.crypto.getRandomValues(buf);
      return buf[0] / 4294967296;
    }
  } catch {
    // Fallback below when host JS runtime lacks WebCrypto
  }
  return Math.random();
}

function randRange(lo: number, hi: number): number {
  return lo + randFloat() * (hi - lo);
}

export function rollLocalPersona(): HumanPersonaSummary {
  const idNum = Math.max(1, Math.floor(randFloat() * 0xffffff));
  return {
    id: idNum.toString(16).toUpperCase().padStart(6, "0"),
    speedFactor: Number(randRange(0.62, 0.80).toFixed(3)),
    arcBias: Number(randRange(-0.18, 0.18).toFixed(3)),
    arcAmp: Number(randRange(0.06, 0.16).toFixed(3)),
    overshootRate: Number(randRange(0.03, 0.10).toFixed(3)),
    clickHoldMeanMs: Number(randRange(115.0, 150.0).toFixed(1)),
    tremorFreqHz: Number(randRange(7.5, 12.5).toFixed(2)),
    sampleHz: Math.round(randRange(130, 240)),
  };
}

export const humanPersona = signal<HumanPersonaSummary>(rollLocalPersona());

async function syncHumanizerRemote(path: string, body: Record<string, unknown>): Promise<HumanPersonaSummary | null> {
  if (dataMode() !== "real") return null;
  if (typeof globalThis.fetch !== "function") return null;
  try {
    const res = await globalThis.fetch(`http://127.0.0.1:60815${path}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
    if (!res.ok) return null;
    const data = (await res.json()) as { persona?: HumanPersonaSummary };
    return data.persona ?? null;
  } catch {
    return null;
  }
}

async function loadRemoteSystemSettings(): Promise<void> {
  if (dataMode() !== "real" || typeof globalThis.fetch !== "function") return;
  try {
    const [humRes, uiRes] = await Promise.all([
      globalThis.fetch("http://127.0.0.1:60815/api/input/humanizer"),
      globalThis.fetch("http://127.0.0.1:60815/api/ui-settings"),
    ]);
    if (humRes.ok) {
      const hum = (await humRes.json()) as {
        enabled?: boolean;
        preset?: HumanInputPreset;
        persona?: HumanPersonaSummary;
      };
      if (hum.persona) humanPersona.set(hum.persona);
      patchSettings({
        ...(typeof hum.enabled === "boolean" ? { humanInputEnabled: hum.enabled } : {}),
        ...(hum.preset ? { humanInputPreset: hum.preset } : {}),
      });
    }
    if (uiRes.ok) {
      const ui = (await uiRes.json()) as Record<string, unknown>;
      const patch: Partial<AppSettings> = {};
      if (typeof ui.screenshotIntervalMs === "number") patch.screenshotIntervalMs = ui.screenshotIntervalMs;
      if (typeof ui.mouseActionIntervalMs === "number") patch.mouseActionIntervalMs = ui.mouseActionIntervalMs;
      if (typeof ui.mouseDownDurationMs === "number" && ui.mouseDownDurationMs >= 50) {
        patch.mouseDownDurationMs = ui.mouseDownDurationMs;
      } else if (ui.mouseDownDurationMs === null) {
        patch.mouseDownDurationMs = null;
      }
      if (Object.keys(patch).length > 0) patchSettings(patch);
    }
  } catch {
    // Keep local defaults when agent is offline
  }
}

async function saveUiSettingsPatch(patch: Record<string, unknown>): Promise<void> {
  if (dataMode() !== "real" || typeof globalThis.fetch !== "function") return;
  try {
    let cur: Record<string, unknown> = { version: 1 };
    const getRes = await globalThis.fetch("http://127.0.0.1:60815/api/ui-settings");
    if (getRes.ok) {
      const data = (await getRes.json()) as unknown;
      if (data && typeof data === "object" && !Array.isArray(data)) {
        cur = data as Record<string, unknown>;
      }
    }
    const next = { ...cur, ...patch };
    await globalThis.fetch("http://127.0.0.1:60815/api/ui-settings", {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(next),
    });
  } catch {
    // Ignore transient network failures
  }
}

export function setInputTimings(patch: {
  screenshotIntervalMs?: number;
  mouseActionIntervalMs?: number;
  mouseDownDurationMs?: number | null;
}): void {
  const next: Partial<AppSettings> = {};
  const remote: Record<string, unknown> = {};
  if (patch.screenshotIntervalMs !== undefined) {
    const v = Math.max(50, Math.min(5000, Math.round(patch.screenshotIntervalMs)));
    next.screenshotIntervalMs = v;
    remote.screenshotIntervalMs = v;
  }
  if (patch.mouseActionIntervalMs !== undefined) {
    const v = Math.max(0, Math.min(5000, Math.round(patch.mouseActionIntervalMs)));
    next.mouseActionIntervalMs = v;
    remote.mouseActionIntervalMs = v;
  }
  if (patch.mouseDownDurationMs !== undefined) {
    const v =
      patch.mouseDownDurationMs === null
        ? null
        : Math.max(50, Math.min(250, Math.round(patch.mouseDownDurationMs)));
    next.mouseDownDurationMs = v;
    remote.mouseDownDurationMs = v;
  }
  patchSettings(next);
  void saveUiSettingsPatch(remote);
}

export function setHumanInputEnabled(enabled: boolean): void {
  patchSettings({ humanInputEnabled: enabled });
  pushToast(enabled ? "已开启拟人化滑动与点击" : "已关闭拟人化输入（恢复原始直线/即时模式）", "info");
  void saveUiSettingsPatch({ humanInputEnabled: enabled });
  void syncHumanizerRemote("/api/input/humanizer", { enabled }).then((p) => {
    if (p) humanPersona.set(p);
  });
}

const PRESET_OUTER_THROTTLE: Record<
  HumanInputPreset,
  { screenshotIntervalMs: number; mouseActionIntervalMs: number }
> = {
  fast: { screenshotIntervalMs: 200, mouseActionIntervalMs: 60 },
  balanced: { screenshotIntervalMs: 280, mouseActionIntervalMs: 150 },
  relaxed: { screenshotIntervalMs: 380, mouseActionIntervalMs: 240 },
};

export function setHumanInputPreset(preset: HumanInputPreset): void {
  const throttle = PRESET_OUTER_THROTTLE[preset];
  patchSettings({
    humanInputPreset: preset,
    screenshotIntervalMs: throttle.screenshotIntervalMs,
    mouseActionIntervalMs: throttle.mouseActionIntervalMs,
  });
  const label = preset === "fast" ? "偏快" : preset === "balanced" ? "均衡" : "舒缓";
  pushToast(`拟人化手速档位：${label}（外层节流 ${throttle.screenshotIntervalMs}/${throttle.mouseActionIntervalMs}ms）`, "info");
  void saveUiSettingsPatch({
    humanInputPreset: preset,
    screenshotIntervalMs: throttle.screenshotIntervalMs,
    mouseActionIntervalMs: throttle.mouseActionIntervalMs,
  });
  void syncHumanizerRemote("/api/input/humanizer", { preset }).then((p) => {
    if (p) humanPersona.set(p);
  });
}

export function rerollHumanPersona(): void {
  if (dataMode() === "real" && typeof globalThis.fetch === "function") {
    void syncHumanizerRemote("/api/input/humanizer/reroll", {}).then((p) => {
      const next = p ?? rollLocalPersona();
      humanPersona.set(next);
      pushToast(`已重摇手部画像 #${next.id}（手速 ×${next.speedFactor.toFixed(2)}）`, "ok");
    });
    return;
  }
  const next = rollLocalPersona();
  humanPersona.set(next);
  pushToast(`已重摇手部画像 #${next.id}（手速 ×${next.speedFactor.toFixed(2)}）`, "ok");
}

export function safeQuit(): void {
  stopTask(true);
  Application.quit();
}
