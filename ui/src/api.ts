// Minimal HTTP client for Neo Limbus backend version & self-update routes.

import type {
  DailyTeamMapping,
  DeviceInfo,
  SinnerLoadout,
  TeamPreset,
  TeamRecord,
  UpdateStatus,
  VersionInfo,
} from "./types";

export const DEFAULT_BASE_URL = "http://127.0.0.1:60815";

async function requestJson<T>(
  method: "GET" | "POST" | "PUT",
  baseUrl: string,
  path: string,
  body?: unknown,
  token?: string,
): Promise<T> {
  const headers: Record<string, string> = {};
  if (method === "POST" || method === "PUT") headers["Content-Type"] = "application/json";
  if (token) headers["X-Api-Token"] = token;

  const res = await fetch(baseUrl + path, {
    method,
    headers: Object.keys(headers).length > 0 ? headers : undefined,
    body: method === "POST" || method === "PUT" ? JSON.stringify(body ?? {}) : undefined,
  });
  if (!res.ok) {
    let detail = res.statusText;
    try {
      const errBody = (await res.json()) as { error?: string };
      if (errBody.error) detail = errBody.error;
    } catch {
      // Keep statusText when error body is not JSON.
    }
    throw new Error(`${res.status} ${path}: ${detail}`);
  }
  return (await res.json()) as T;
}

export function fetchVersion(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<VersionInfo> {
  return requestJson<VersionInfo>("GET", baseUrl, "/api/version", undefined, token);
}

/** Enumerate available targets (PC child session `win:session`, MuMu instances, ADB devices). */
export function fetchDevices(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<DeviceInfo[]> {
  return requestJson<DeviceInfo[]>("GET", baseUrl, "/api/devices", undefined, token);
}

/** Connect/switch backend target device (`win:session`, `mumu:<idx>`, `<host>:<port>`, or `""` for PC-first auto). */
export function connectDevice(
  serial: string,
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<{ ok: boolean }> {
  return requestJson<{ ok: boolean }>("POST", baseUrl, "/api/device/connect", { serial }, token);
}

/** In-app update status (GET /api/update/status). */
export function fetchUpdateStatus(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<UpdateStatus> {
  return requestJson<UpdateStatus>("GET", baseUrl, "/api/update/status", undefined, token);
}

/** Check updates: backend downloads and Ed25519-verifies latest.json. */
export function checkUpdate(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<UpdateStatus> {
  return requestJson<UpdateStatus>("POST", baseUrl, "/api/update/check", {}, token);
}

/** Start asynchronous Range-resumable download of the update package. */
export function startUpdateDownload(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<UpdateStatus> {
  return requestJson<UpdateStatus>("POST", baseUrl, "/api/update/download", {}, token);
}

/** Cancel the active update download (keeps partial file for resume). */
export function cancelUpdateDownload(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<UpdateStatus> {
  return requestJson<UpdateStatus>("POST", baseUrl, "/api/update/cancel", {}, token);
}

/** Apply the staged update: backend spawns automation-updater.exe and exits. */
export function applyUpdate(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<UpdateStatus> {
  return requestJson<UpdateStatus>("POST", baseUrl, "/api/update/apply", {}, token);
}

/** Persist download source choice (auto / custom mirror prefix / direct GitHub). */
export function saveUpdateSource(
  payload: { mode: "auto" | "custom" | "direct"; mirror_prefix: string },
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<UpdateStatus> {
  return requestJson<UpdateStatus>("POST", baseUrl, "/api/update/source", payload, token);
}

// ---------------------------------------------------------------- Teams & Catalog Stubs
// Typed client routes reserved for backend integration after live test runs finish.

export interface TeamsPayload {
  version?: number;
  teams: TeamRecord[];
  dailyTeams?: DailyTeamMapping;
}

export interface CollectionPayload {
  version?: number;
  updatedAtMs?: number;
  identities: string[];
  egos: string[];
}

export interface TeamCodeInspectResponse {
  loadouts: SinnerLoadout[];
  deployedCount: number;
  warnings: string[];
}

export interface TeamCodeGenerateResponse {
  code: string;
}

/** Fetch persisted team roster and daily Luxcavation mappings (GET /api/teams). */
export function fetchTeams(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<TeamsPayload> {
  return requestJson<TeamsPayload>("GET", baseUrl, "/api/teams", undefined, token);
}

/** Persist full team roster and daily Luxcavation mappings (PUT /api/teams). */
export function saveTeams(
  payload: TeamsPayload,
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<{ ok: boolean }> {
  return requestJson<{ ok: boolean }>("PUT", baseUrl, "/api/teams", payload, token);
}

/** Fetch identified owned identities / E.G.O (GET /api/collection). */
export function fetchCollection(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<CollectionPayload> {
  return requestJson<CollectionPayload>("GET", baseUrl, "/api/collection", undefined, token);
}

/** Replace identified owned identities / E.G.O (PUT /api/collection). */
export function saveCollection(
  payload: CollectionPayload,
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<{ ok: boolean }> {
  return requestJson<{ ok: boolean }>("PUT", baseUrl, "/api/collection", payload, token);
}

/** Fetch built-in team presets & routes from backend (GET /api/teams/presets). */
export function fetchTeamPresets(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<{ presets: TeamPreset[] }> {
  return requestJson<{ presets: TeamPreset[] }>("GET", baseUrl, "/api/teams/presets", undefined, token);
}

/** Decode and validate a Limbus share code server-side (POST /api/teams/code/inspect). */
export function inspectTeamCode(
  code: string,
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<TeamCodeInspectResponse> {
  return requestJson<TeamCodeInspectResponse>(
    "POST",
    baseUrl,
    "/api/teams/code/inspect",
    { code },
    token,
  );
}

/** Encode a 12-sinner formation into a share code server-side (POST /api/teams/code/generate). */
export function generateTeamCode(
  loadouts: SinnerLoadout[],
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<TeamCodeGenerateResponse> {
  return requestJson<TeamCodeGenerateResponse>(
    "POST",
    baseUrl,
    "/api/teams/code/generate",
    { loadouts },
    token,
  );
}

/** Build backend catalog image URL (GET /api/catalog/image?path=...). */
export function catalogImageUrl(
  relPath: string,
  baseUrl: string = DEFAULT_BASE_URL,
): string {
  const clean = relPath.replace(/^\/+/, "");
  return `${baseUrl}/api/catalog/image?path=${encodeURIComponent(clean)}`;
}

// ---------------------------------------------------------------- Showcase Art & UI Prefs

export interface ShowcaseCacheStats {
  files: number;
  bytes: number;
  customName: string;
}

export function showcaseImageUrl(
  params: {
    kind: "identity" | "ego" | "custom";
    id?: string;
    variant?: "normal" | "gacksung" | "cg";
    name?: string;
  },
  baseUrl: string = DEFAULT_BASE_URL,
): string {
  if (params.kind === "custom") {
    return `${baseUrl}/api/catalog/showcase?kind=custom&name=${encodeURIComponent(params.name ?? "")}`;
  }
  return `${baseUrl}/api/catalog/showcase?kind=${params.kind}&id=${encodeURIComponent(params.id ?? "")}&variant=${encodeURIComponent(params.variant ?? "normal")}`;
}

export function fetchShowcaseStats(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<ShowcaseCacheStats> {
  return requestJson<ShowcaseCacheStats>("GET", baseUrl, "/api/catalog/showcase/stats", undefined, token);
}

export function clearShowcaseCache(
  includeCustom = false,
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<{ ok: boolean; removed: number }> {
  const qs = includeCustom ? "?includeCustom=1" : "";
  return requestJson<{ ok: boolean; removed: number }>(
    "POST",
    baseUrl,
    `/api/catalog/showcase/clear${qs}`,
    {},
    token,
  );
}

export function importCustomShowcasePath(
  path: string,
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<{ ok: boolean; name: string }> {
  return requestJson<{ ok: boolean; name: string }>(
    "POST",
    baseUrl,
    "/api/catalog/showcase/custom",
    { path },
    token,
  );
}

export function fetchUiPrefs(
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<Record<string, unknown>> {
  return requestJson<Record<string, unknown>>("GET", baseUrl, "/api/ui/prefs", undefined, token);
}

export function saveUiPrefs(
  prefs: Record<string, unknown>,
  baseUrl: string = DEFAULT_BASE_URL,
  token?: string,
): Promise<{ ok: boolean }> {
  return requestJson<{ ok: boolean }>("PUT", baseUrl, "/api/ui/prefs", prefs, token);
}
