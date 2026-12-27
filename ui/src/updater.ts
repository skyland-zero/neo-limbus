// In-app self-update client for Neo Limbus.
// All check/download/apply calls go through the local backend REST API (/api/update/*).
// Applying an update spawns bin/automation-updater.exe and exits the server so files can be swapped and relaunched.

import { signal } from "nsh";
import {
  applyUpdate as apiApplyUpdate,
  cancelUpdateDownload as apiCancelUpdateDownload,
  checkUpdate as apiCheckUpdate,
  DEFAULT_BASE_URL,
  fetchUpdateStatus,
  fetchVersion,
  saveUpdateSource as apiSaveUpdateSource,
  startUpdateDownload as apiStartUpdateDownload,
} from "./api";
import { dataMode, pushToast } from "./store";
import type { UpdateStatus, VersionInfo } from "./types";

const STATUS_POLL_MS = 400;

export const updateStatus = signal<UpdateStatus | null>(null);
export const serverVersion = signal<VersionInfo | null>(null);
export const updateChecking = signal(false);
export const updateApplying = signal(false);

let initStarted = false;
let pollTimer: ReturnType<typeof setTimeout> | undefined;
let toastPct = -1;

function delay(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function errorText(e: unknown): string {
  const raw = e instanceof Error ? e.message : String(e);
  const m = raw.match(/^\d+\s+\S+:\s*(.*)$/);
  return m ? m[1] : raw;
}

function firstNotesLine(notes?: string | null): string {
  if (!notes) return "";
  return (
    notes
      .split(/\r?\n/)
      .map((line) => line.trim())
      .find(Boolean) ?? ""
  );
}

function stopPolling(): void {
  if (pollTimer !== undefined) {
    clearTimeout(pollTimer);
    pollTimer = undefined;
  }
}

function ensurePolling(): void {
  const st = updateStatus();
  const inFlight =
    st !== null &&
    (st.state === "downloading" || st.state === "checking" || st.state === "applying");
  if (!inFlight) {
    stopPolling();
    return;
  }
  if (pollTimer !== undefined) return;
  pollTimer = setTimeout(async () => {
    pollTimer = undefined;
    const next = await fetchUpdateStatus(DEFAULT_BASE_URL).catch(() => null);
    if (next) updateStatus.set(next);
    if (next) ensurePolling();
  }, STATUS_POLL_MS);
}

function setStatus(st: UpdateStatus): void {
  updateStatus.set(st);
  if (st.state !== "downloading") toastPct = -1;
  ensurePolling();
}

function updateKindLabel(st: UpdateStatus): string {
  if (st.update_kind === "patch") return "二进制补丁";
  if (st.update_kind === "delta" || st.is_delta) return "文件增量";
  return "完整包";
}

function showUpdateToast(st: UpdateStatus): void {
  const preview = firstNotesLine(st.notes);
  const suffix = preview ? ` · ${preview.slice(0, 36)}` : "";
  const isInc = st.update_kind === "patch" || st.update_kind === "delta" || st.is_delta;
  const delta = isInc ? `（${updateKindLabel(st)}）` : "";
  if (st.can_update) {
    pushToast(`发现新版本 v${st.version}${delta}${suffix}，可在设置 → 更新与源配置中安装`, "info");
  } else {
    pushToast(`发现新版本 v${st.version}，但当前版本不支持应用内更新${suffix}`, "warn");
  }
}

function progressToastText(st: UpdateStatus): string {
  const pct =
    st.progress.total > 0
      ? Math.min(100, Math.round((st.progress.received / st.progress.total) * 100))
      : 0;
  if (pct < toastPct) {
    // Tier fallback restarted progress against a larger candidate (patch -> delta -> full).
    toastPct = pct;
    return `增量包不可用，已切换${updateKindLabel(st)}继续下载 v${st.version}`;
  }
  if (pct === toastPct) return "";
  if (pct !== 100 && pct - toastPct < 20) return "";
  toastPct = pct;
  return `正在下载 v${st.version}：${pct}%`;
}

export async function refreshUpdateStatus(): Promise<UpdateStatus | null> {
  if (typeof globalThis.fetch !== "function") return null;
  try {
    const [st, ver] = await Promise.all([
      fetchUpdateStatus(DEFAULT_BASE_URL),
      fetchVersion(DEFAULT_BASE_URL).catch(() => null),
    ]);
    if (ver) serverVersion.set(ver);
    setStatus(st);
    return st;
  } catch {
    return null;
  }
}

export async function checkAppUpdate(opts?: { silent?: boolean }): Promise<UpdateStatus | null> {
  const silent = opts?.silent ?? true;
  if (typeof globalThis.fetch !== "function") return null;
  if (updateChecking()) return null;
  updateChecking.set(true);
  try {
    const [st, ver] = await Promise.all([
      apiCheckUpdate(DEFAULT_BASE_URL),
      fetchVersion(DEFAULT_BASE_URL).catch(() => null),
    ]);
    if (ver) serverVersion.set(ver);
    setStatus(st);
    if (st.state === "available") {
      showUpdateToast(st);
    } else if (st.state === "error") {
      throw new Error(st.error || "检查更新失败");
    } else if (!silent && st.state === "up_to_date") {
      pushToast(`当前已是最新版本 v${st.current_version}`, "ok");
    }
    return st;
  } catch (e) {
    if (!silent) {
      pushToast(`检查更新失败：${errorText(e)}`, "error");
    }
    return null;
  } finally {
    updateChecking.set(false);
  }
}

export async function cancelAppUpdateDownload(): Promise<void> {
  try {
    const st = await apiCancelUpdateDownload(DEFAULT_BASE_URL);
    setStatus(st);
    pushToast("已取消更新下载", "info");
  } catch (e) {
    pushToast(`取消下载失败：${errorText(e)}`, "error");
  }
}

export async function setAppUpdateSource(
  mode: "auto" | "custom" | "direct",
  mirrorPrefix: string,
): Promise<UpdateStatus | null> {
  try {
    const st = await apiSaveUpdateSource({ mode, mirror_prefix: mirrorPrefix.trim() }, DEFAULT_BASE_URL);
    setStatus(st);
    const label =
      mode === "direct"
        ? "GitHub 直连"
        : mode === "auto"
          ? "自动镜像切换"
          : mirrorPrefix.trim()
            ? `指定镜像（${mirrorPrefix.trim().replace(/^https?:\/\//, "").replace(/\/$/, "")}）`
            : "指定镜像";
    pushToast(`更新下载源已切换为：${label}`, "ok");
    return st;
  } catch (e) {
    pushToast(`保存更新源失败：${errorText(e)}`, "error");
    return null;
  }
}

export async function applyAppUpdate(statusOverride?: UpdateStatus): Promise<void> {
  if (updateApplying()) return;
  updateApplying.set(true);
  toastPct = -1;
  try {
    let st = statusOverride ?? updateStatus();
    if (
      !st ||
      st.state === "idle" ||
      st.state === "up_to_date" ||
      st.state === "error" ||
      st.state === "checking"
    ) {
      st = await apiCheckUpdate(DEFAULT_BASE_URL);
      setStatus(st);
    }
    if (st.state === "up_to_date" || !st.version) {
      pushToast(`当前已是最新版本 v${st.current_version}`, "ok");
      return;
    }
    if (!st.installed || !st.can_update) {
      pushToast("当前不是可更新的安装版（缺少 version.json 或更新助手）", "warn");
      return;
    }
    if (st.state === "applying") {
      pushToast("更新正在应用中，请稍候…", "info");
      return;
    }
    if (st.state !== "ready" && st.state !== "downloading") {
      st = await apiStartUpdateDownload(DEFAULT_BASE_URL);
      setStatus(st);
    }

    pushToast(`正在下载更新 v${st.version}…`, "info");

    let sawDownloading = st.state === "downloading";
    for (;;) {
      const cur = st.state === "ready" ? st : await fetchUpdateStatus(DEFAULT_BASE_URL);
      setStatus(cur);
      if (cur.state === "ready") {
        st = cur;
        break;
      }
      if (cur.state === "error") {
        throw new Error(cur.error || "更新包下载失败");
      }
      if (cur.state === "up_to_date") {
        throw new Error("当前已是最新版本");
      }
      if (cur.state === "available" && sawDownloading) {
        throw new Error(cur.error || "下载已取消");
      }
      if (cur.state === "downloading") {
        sawDownloading = true;
        const text = progressToastText(cur);
        if (text) pushToast(text, "info");
      }
      await delay(STATUS_POLL_MS);
    }

    pushToast(`下载完成，正在应用 v${st.version}…`, "ok");
    const applied = await apiApplyUpdate(DEFAULT_BASE_URL);
    setStatus(applied);
    await delay(2500);
    pushToast("更新助手正在替换文件并重启应用，请稍候…", "info");
  } catch (e) {
    pushToast(`更新失败：${errorText(e)}`, "error");
  } finally {
    updateApplying.set(false);
  }
}

export function initAppUpdater(): void {
  if (initStarted) return;
  initStarted = true;
  let tries = 0;
  const schedule = () => {
    tries += 1;
    setTimeout(async () => {
      if (dataMode() !== "real") {
        if (tries < 4) schedule();
        return;
      }
      // Read local status first so dev / non-installed builds never auto-hit GitHub on startup.
      const local = await refreshUpdateStatus();
      if (!local) {
        if (tries < 3) schedule();
        return;
      }
      if (!local.installed || !local.can_update || local.current_version.includes("dev")) {
        return;
      }
      await checkAppUpdate({ silent: true });
    }, tries === 1 ? 2500 : 4000);
  };
  schedule();
}
