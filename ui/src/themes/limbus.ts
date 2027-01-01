import type { Theme } from "nsh";
import mephiBackdoorImg from "../../assets/limbus/mephi_backdoor.webp";
import mephiBusImg from "../../assets/limbus/mephi_bus.webp";
import showcaseDefaultGacksungImg from "../../assets/limbus/showcase_default_gacksung.webp";
import showcaseDefaultNormalImg from "../../assets/limbus/showcase_default_normal.webp";

export type UiThemeId = "fluent" | "limbus";
export type LimbusBackdropId = "mephi" | "backdoor" | "dark";
export type ShowcaseMode = "leader" | "fixed" | "favorites";
export type ShowcaseKind = "identity" | "ego" | "custom";
export type ShowcaseVariant = "normal" | "gacksung" | "cg";
export type ShowcaseFocus = "left" | "center" | "right";
export type ShowcaseDim = "light" | "medium" | "heavy";
export type ShowcaseRotateOrder = "sequential" | "random";
export type AmbientMotionLevel = "off" | "standard" | "rich";

export const AMBIENT_MOTION_OPTIONS: readonly { id: AmbientMotionLevel; label: string }[] = [
  { id: "off", label: "静态" },
  { id: "standard", label: "标准" },
  { id: "rich", label: "浓郁" },
];

export interface ShowcaseFavorite {
  kind: "identity" | "ego";
  id: string;
  variant: ShowcaseVariant;
}

export const SHOWCASE_INTERVAL_OPTIONS: readonly { value: string; label: string; seconds: number }[] = [
  { value: "0", label: "仅手动", seconds: 0 },
  { value: "15", label: "15 秒", seconds: 15 },
  { value: "30", label: "30 秒", seconds: 30 },
  { value: "60", label: "1 分钟", seconds: 60 },
  { value: "300", label: "5 分钟", seconds: 300 },
  { value: "900", label: "15 分钟", seconds: 900 },
  { value: "1800", label: "30 分钟", seconds: 1800 },
];

export const LIMBUS_ASSETS = {
  mephiBus: mephiBusImg,
  mephiBackdoor: mephiBackdoorImg,
  defaultNormal: showcaseDefaultNormalImg,
  defaultGacksung: showcaseDefaultGacksungImg,
} as const;

export const LIMBUS_DEFAULT_IDENTITY_ID = "10415";

export const LIMBUS_BACKDROP_OPTIONS: readonly {
  id: LimbusBackdropId;
  label: string;
  labelEn: string;
}[] = [
  { id: "mephi", label: "梅菲斯托车厢", labelEn: "BUS INTERIOR" },
  { id: "backdoor", label: "巴士后门长廊", labelEn: "BACKDOOR CORRIDOR" },
  { id: "dark", label: "纯粹铁灰", labelEn: "IRON DARK" },
];

export const LIMBUS_COLORS = {
  bg: "#2B2420",
  surface: "#3A302A",
  surfaceAlt: "#4B3F37",
  muted: "#332A25",
  border: "#5D4F46",
  borderBright: "#76655A",
  borderSubtle: "#483C35",
  crimson: "#B5302B",
  crimsonBright: "#CF3E37",
  crimsonSoft: "#E6B2AE",
  amber: "#CE913A",
  bone: "#F0EAE1",
  mutedText: "#C7BCB0",
  ok: "#67A86A",
  info: "#6690B5",
} as const;

/**
 * Runtime theme passed to NSH `setTheme()` when `uiTheme === "limbus"`.
 * Mid-dark weathered umber-slate closer to Mephistopheles' in-game dashboard
 * and bottom ledger bar, avoiding crushed black bars around bright card art.
 */
const LIMBUS_VARS: Record<string, string | number> = {
  background: "#2B2420",
  foreground: "#F0EAE1",
  card: "#3A302A",
  "card-foreground": "#F0EAE1",
  popover: "#3D332D",
  "popover-foreground": "#F0EAE1",
  primary: "#B5302B",
  "primary-foreground": "#F7F1E8",
  secondary: "#4B3F37",
  "secondary-foreground": "#F0EAE1",
  muted: "#332A25",
  "muted-foreground": "#C7BCB0",
  accent: "#5A2D29",
  "accent-foreground": "#F7D9D5",
  destructive: "#DC4B42",
  border: "#5D4F46",
  input: "#66564C",
  ring: "#B5302B",
  sidebar: "#312823",
  "sidebar-foreground": "#F0EAE1",
  "sidebar-primary": "#B5302B",
  "sidebar-primary-foreground": "#F7F1E8",
  "sidebar-accent": "#5A2D29",
  "sidebar-accent-foreground": "#F7D9D5",
  "sidebar-border": "#52453D",
  "sidebar-ring": "#B5302B",
  "chart-1": "#D44942",
  "chart-2": "#67A86A",
  "chart-3": "#CE913A",
  "chart-4": "#6690B5",
  "chart-5": "#9878B6",
};

export const LIMBUS_THEME: Theme = {
  cssVars: {
    theme: {
      radius: "2px",
    },
    light: LIMBUS_VARS,
    dark: LIMBUS_VARS,
  },
};

export const LIMBUS_FOCUS_POSITION: Record<ShowcaseFocus, string> = {
  left: "20% 25%",
  center: "50% 25%",
  right: "80% 25%",
};

export const LIMBUS_DIM_OVERLAY: Record<ShowcaseDim, string> = {
  light: "linear-gradient(90deg, rgba(46,38,33,0) 0%, rgba(46,38,33,0) 56%, rgba(46,38,33,0.36) 100%)",
  medium: "linear-gradient(90deg, rgba(46,38,33,0) 0%, rgba(46,38,33,0) 48%, rgba(46,38,33,0.22) 64%, rgba(46,38,33,0.52) 100%)",
  heavy: "linear-gradient(90deg, rgba(46,38,33,0) 0%, rgba(46,38,33,0.08) 44%, rgba(46,38,33,0.42) 66%, rgba(46,38,33,0.70) 100%)",
};

export interface LimbusSeasonMeta {
  number: number;
  nameEn?: string;
  nameZh?: string;
  canto?: string;
  /** YYYY-MM-DD local launch date used to compute elapsed season days. */
  startDate?: string;
}

export const LIMBUS_SEASONS: Record<number, LimbusSeasonMeta> = {
  8: {
    number: 8,
    nameEn: "PUNCTUM",
    nameZh: "刺点",
    canto: "第十章",
    startDate: "2026-09-17",
  },
};

export interface CurrentSeasonInfo {
  number: number;
  nameEn: string;
  nameZh: string;
  canto: string;
  startDate: string;
  dayCount: number | null;
  identityCount: number;
  egoCount: number;
  label: string;
  badgeText: string;
  detailLine: string;
}

function parseIsoDateUtcMs(value: string): number | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value.trim());
  if (!m) return null;
  const y = Number(m[1]);
  const mo = Number(m[2]);
  const d = Number(m[3]);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  const ms = Date.UTC(y, mo - 1, d);
  const dt = new Date(ms);
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) {
    return null;
  }
  return ms;
}

/**
 * Derive the current regular Limbus Company season from catalog entries,
 * ignoring Walpurgis Night event codes (>= 100, e.g. 91xx).
 */
export function resolveCurrentSeason(
  identities: readonly { season: number }[],
  egos: readonly { season: number }[],
  now: Date = new Date(),
): CurrentSeasonInfo {
  let seasonNum = 0;
  for (const item of identities) {
    if (item.season > 0 && item.season < 100 && item.season > seasonNum) {
      seasonNum = item.season;
    }
  }
  for (const item of egos) {
    if (item.season > 0 && item.season < 100 && item.season > seasonNum) {
      seasonNum = item.season;
    }
  }
  if (seasonNum === 0) {
    for (const key of Object.keys(LIMBUS_SEASONS)) {
      const n = Number(key);
      if (n > seasonNum) seasonNum = n;
    }
  }

  const meta = LIMBUS_SEASONS[seasonNum];
  const nameEn = meta?.nameEn ?? "";
  const nameZh = meta?.nameZh ?? "";
  const canto = meta?.canto ?? "";
  const startDate = meta?.startDate ?? "";

  let dayCount: number | null = null;
  if (startDate) {
    const startMs = parseIsoDateUtcMs(startDate);
    if (startMs !== null) {
      const todayMs = Date.UTC(now.getFullYear(), now.getMonth(), now.getDate());
      const diffDays = Math.floor((todayMs - startMs) / 86_400_000) + 1;
      if (diffDays >= 1) dayCount = diffDays;
    }
  }

  let identityCount = 0;
  for (const item of identities) {
    if (item.season === seasonNum) identityCount++;
  }
  let egoCount = 0;
  for (const item of egos) {
    if (item.season === seasonNum) egoCount++;
  }

  const label = nameZh
    ? `S${seasonNum} · ${nameZh}`
    : nameEn
      ? `SEASON ${seasonNum} · ${nameEn}`
      : `SEASON ${seasonNum}`;
  const badgeText = dayCount !== null ? `${label} · 第 ${dayCount} 天` : label;

  const detailParts = [nameEn ? `S${seasonNum} · ${nameEn}` : `SEASON ${seasonNum}`];
  if (canto) detailParts.push(canto);
  if (startDate) detailParts.push(startDate);
  if (identityCount > 0 || egoCount > 0) {
    detailParts.push(`${identityCount} 人格 / ${egoCount} E.G.O`);
  }

  return {
    number: seasonNum,
    nameEn,
    nameZh,
    canto,
    startDate,
    dayCount,
    identityCount,
    egoCount,
    label,
    badgeText,
    detailLine: detailParts.join(" · "),
  };
}
