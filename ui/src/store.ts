import { setColorScheme, signal, type NativeComponentRef } from "nsh";
import { Application, Window } from "nsh/desktop";
import {
  AFTER_EXIT_ACTIONS,
  AFTER_POWER_ACTIONS,
  createBlankTeam,
  createTasks,
  INITIAL_DAILY_STATS,
  INITIAL_MIRROR_HISTORY,
  INITIAL_TEAMS,
  INITIAL_THEME_PACKS,
} from "./mockData";
import type {
  AfterCompletionConfig,
  AppSettings,
  ChildStage,
  ColorSchemePref,
  CompactTaskTab,
  CredStatePayload,
  DailyStatEntry,
  DataMode,
  HumanInputPreset,
  HumanPersonaSummary,
  LogEntry,
  MirrorHistoryEntry,
  NavPage,
  OptionChoice,
  PreviewStatePayload,
  PreviewViewPayload,
  RunMetrics,
  TaskMeta,
  TaskStatus,
  TeamRecord,
  ThemePack,
  ViewMode,
} from "./types";

// ---------------------------------------------------------------- Navigation & Shell

export const activePage = signal<NavPage>("home");
export const selectedTaskId = signal<string>("mirror_dungeon");
export const compactTab = signal<CompactTaskTab>("config");
export const searchQuery = signal("");
export const sidebarCollapsed = signal(false);
export const sidebarWidth = signal(168);
export const monitorWidth = signal(310);
export const collapsedGroups = signal<Record<string, boolean>>({});
export const colorSchemePref = signal<ColorSchemePref>("light");
export const dataMode = signal<DataMode>("mock");
export const devicePopoverOpen = signal(false);
export const afterCompletionOpen = signal(false);
export const logDetailsOpen = signal(false);
export const exitRequested = signal(false);
export const pendingQuit = signal(false);
export const exitError = signal("");

export function applyColorScheme(pref: ColorSchemePref): void {
  colorSchemePref.set(pref);
  try {
    setColorScheme(pref);
  } catch {
    // Headless / unsupported host
  }
}

export function toggleQuickTheme(): void {
  applyColorScheme(colorSchemePref() === "dark" ? "light" : "dark");
}

export function toggleGroupCollapsed(group: string): void {
  collapsedGroups.update((cur) => ({ ...cur, [group]: !cur[group] }));
}

export function selectHome(): void {
  activePage.set("home");
}

export function selectTeams(): void {
  activePage.set("teams");
}

export function selectThemePacks(): void {
  activePage.set("theme-packs");
}

export function selectStats(): void {
  activePage.set("stats");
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

export function bindPreviewRef(node: NativeComponentRef | null): void {
  previewRef = node;
  if (node && !previewSynced() && dataMode() === "real") {
    previewSynced.set(true);
    node.command("sync", {});
  }
}

export function setDataMode(next: DataMode): void {
  dataMode.set(next);
  if (next === "mock") {
    childNotes.set("mock mode");
    pushToast("已切换为 Mock 演示模式", "info");
  } else {
    previewSynced.set(false);
    childNotes.set("real preview bridge");
    if (previewRef) {
      previewSynced.set(true);
      previewRef.command("sync", {});
    }
    pushToast("已切换为真实子会话桥接模式", "info");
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
  const user = credUsername() || savedUser() || signInName();
  if (credPassword()) {
    sendReal("connect", { user, password: credPassword(), remember: rememberCred() });
  } else {
    sendReal("connect", {});
  }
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

export function keepRunningOnExit(): void {
  exitRequested.set(false);
  exitError.set("");
  showCreds.set(false);
  suppressViewFocus.set(true);
  if (dataMode() === "mock") {
    if (childStage() === "connected") viewMode.set("parked");
    Window.get("main")?.minimize();
    return;
  }
  sendReal("park", { offscreen: true });
  Window.get("main")?.minimize();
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
export const teamFilter = signal<"all" | "mirror" | "luxcavation" | "general">("all");
export const teamSelectMode = signal<"name" | "number">("name");
export const editingDraft = signal<TeamRecord | null>(null);
export const editingIsNew = signal(false);
export const editingTab = signal<"basic" | "shop" | "combat" | "starlight" | "advanced">("basic");
export const presetPickerOpen = signal(false);
export const deletingTeamId = signal<string | null>(null);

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
}

export function openEditTeam(team: TeamRecord): void {
  editingDraft.set({
    ...team,
    frontSinners: [...team.frontSinners],
    backSinners: [...team.backSinners],
    mirror: {
      ...team.mirror,
      discardSystems: { ...team.mirror.discardSystems },
      starlightLevels: [...team.mirror.starlightLevels],
    },
  });
  editingIsNew.set(false);
  editingTab.set("basic");
}

export function closeTeamEditor(): void {
  editingDraft.set(null);
}

export function saveTeamDraft(): void {
  const d = editingDraft();
  if (!d) return;
  const normalized: TeamRecord = {
    ...d,
    name: d.name.trim() || `编队 ${d.number}`,
    enabledInRotation: d.purpose === "mirror" ? d.enabledInRotation : false,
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
  recomputeRotationPositions();
  editingDraft.set(null);
  pushToast(`已保存 #${String(normalized.number).padStart(2, "0")} ${normalized.name}`, "ok");
}

function recomputeRotationPositions(): void {
  teams.update((list) => {
    let pos = 1;
    return list
      .slice()
      .sort((a, b) => a.number - b.number)
      .map((t) => ({
        ...t,
        queuePosition: t.purpose === "mirror" && t.enabledInRotation ? pos++ : 0,
      }));
  });
}

export function toggleTeamRotation(teamId: string): void {
  teams.update((list) =>
    list.map((t) =>
      t.id === teamId && t.purpose === "mirror"
        ? { ...t, enabledInRotation: !t.enabledInRotation }
        : t,
    ),
  );
  recomputeRotationPositions();
}

export function deleteTeamById(teamId: string): void {
  teams.update((list) => list.filter((t) => t.id !== teamId));
  recomputeRotationPositions();
  deletingTeamId.set(null);
  pushToast("已删除编队", "info");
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

export function appendLog(level: LogEntry["level"], message: string): void {
  if (!logEnabled()) return;
  logs.update((list) => [...list.slice(-199), { id: nextLogId++, time: nowTime(), level, message }]);
}

export function clearLogs(): void {
  logs.set([]);
}

export const mirrorHistory = signal<MirrorHistoryEntry[]>(INITIAL_MIRROR_HISTORY);
export const dailyStats = signal<DailyStatEntry[]>(INITIAL_DAILY_STATS);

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

const MOCK_STEP_LOGS = [
  "扫描局部 ROI 命中 Start_Btn (score=0.02)",
  "正在选择主题包：震荡回响 (权重 9)",
  "进入常规战斗 · 启用伤害 P",
  "第 2 回合：优先三技能释放完成",
  "战斗结算完成，进入奖励卡选择",
  "进入商店 · 购买本体系饰品并检查合成",
  "识别楼层进度更新，继续寻路",
];

let runnerTimer: ReturnType<typeof setInterval> | null = null;
let mockTick = 0;

export function formatElapsed(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  const m = Math.floor(s / 60);
  const r = s % 60;
  return `${String(m).padStart(2, "0")}:${String(r).padStart(2, "0")}`;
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
  stopTask(true);
  if (childStage() !== "connected") {
    childStage.set("connected");
    childSessionId.set(3);
    if (viewMode() === "none") viewMode.set("parked");
  }
  const targetRuns =
    target.id === "mirror_dungeon"
      ? Number(getTaskOpt("mirror_dungeon", "runs")) || 1
      : 1;
  const maxFloor =
    target.id === "mirror_dungeon"
      ? Number(getTaskOpt("mirror_dungeon", "hardTarget")) || 5
      : 3;
  mockTick = 0;
  taskStatus.set({
    running: true,
    taskId: target.id,
    taskName: target.name,
    stage: target.id === "mirror_dungeon" ? "第 1 层 · 寻路中" : "执行中",
    progress: 8,
  });
  runMetrics.set({
    currentRun: 1,
    targetRuns,
    floor: 1,
    maxFloor,
    turn: 1,
    elapsedSec: 0,
    startedAtMs: Date.now(),
  });
  appendLog("info", `[启动] Mock：开始运行「${target.name}」`);
  pushToast(`开始模拟运行：${target.name}`, "ok");

  runnerTimer = setInterval(() => {
    mockTick++;
    const pct = Math.min(100, 8 + mockTick * 7);
    const floor = Math.min(maxFloor, 1 + Math.floor((pct / 100) * maxFloor));
    const turn = 1 + (mockTick % 4);
    if (!previewPaused()) shotSeq.update((s) => s + 1);
    runMetrics.update((m) => ({
      ...m,
      floor,
      turn,
      elapsedSec: m.elapsedSec + 1,
    }));
    const line = MOCK_STEP_LOGS[mockTick % MOCK_STEP_LOGS.length];
    taskStatus.set({
      running: true,
      taskId: target.id,
      taskName: target.name,
      stage: target.id === "mirror_dungeon" ? `第 ${floor}/${maxFloor} 层 · ${line.slice(0, 8)}` : line.slice(0, 12),
      progress: pct,
    });
    if (mockTick % 2 === 1) appendLog("info", `[${target.name}] ${line}`);
    if (pct >= 100) {
      appendLog("info", `[完成] Mock：「${target.name}」本轮模拟完成`);
      if (target.id === "mirror_dungeon") {
        dailyStats.update((list) =>
          list.map((d, i) => (i === 0 ? { ...d, mirror: d.mirror + 1 } : d)),
        );
      }
      stopTask(true);
      pushToast(`模拟完成：${target.name}`, "ok");
    }
  }, 1000);
}

export function startQueue(): void {
  const first = tasks.find((t) => t.queueable && queueEnabled()[t.id]);
  if (!first) {
    pushToast("请至少勾选一个队列任务", "warn");
    return;
  }
  selectTask(first.id, true);
  startTask(first.id);
}

export function stopTask(silent = false): void {
  if (runnerTimer !== null) {
    clearInterval(runnerTimer);
    runnerTimer = null;
  }
  const prevName = taskStatus().taskName;
  taskStatus.set({
    running: false,
    taskId: "",
    taskName: "",
    stage: "空闲",
    progress: null,
  });
  runMetrics.update((m) => ({ ...m, startedAtMs: null }));
  if (!silent && prevName) {
    appendLog("warn", `[停止] Mock：已停止「${prevName}」`);
    pushToast(`已停止：${prevName}`, "warn");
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
    speedFactor: Number(randRange(0.78, 1.05).toFixed(3)),
    arcBias: Number(randRange(-0.18, 0.18).toFixed(3)),
    arcAmp: Number(randRange(0.06, 0.16).toFixed(3)),
    overshootRate: Number(randRange(0.08, 0.25).toFixed(3)),
    clickHoldMeanMs: Number(randRange(38.0, 68.0).toFixed(1)),
    tremorFreqHz: Number(randRange(7.5, 12.5).toFixed(2)),
    sampleHz: Math.round(randRange(110, 220)),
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

export function setHumanInputEnabled(enabled: boolean): void {
  patchSettings({ humanInputEnabled: enabled });
  pushToast(enabled ? "已开启拟人化滑动与点击" : "已关闭拟人化输入（恢复原始直线/即时模式）", "info");
  void syncHumanizerRemote("/api/input/humanizer", { enabled }).then((p) => {
    if (p) humanPersona.set(p);
  });
}

export function setHumanInputPreset(preset: HumanInputPreset): void {
  patchSettings({ humanInputPreset: preset });
  const label = preset === "fast" ? "偏快" : preset === "balanced" ? "均衡" : "舒缓";
  pushToast(`拟人化手速档位：${label}`, "info");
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
