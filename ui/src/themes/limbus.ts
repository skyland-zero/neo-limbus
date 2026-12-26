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

export interface ShowcaseFavorite {
  kind: "identity" | "ego";
  id: string;
  variant: ShowcaseVariant;
}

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
  { id: "dark", label: "纯粹暗铜", labelEn: "DARK BRASS" },
];

export const LIMBUS_COLORS = {
  bg: "#0D0B09",
  surface: "#1B1612",
  surfaceAlt: "#231D17",
  muted: "#13100C",
  border: "#2C231A",
  borderBright: "#6E5431",
  borderSubtle: "#221B14",
  gold: "#D4A94E",
  goldBright: "#E8C670",
  goldDim: "#8F6F31",
  amber: "#C47B2B",
  parchment: "#EDE6D6",
  mutedText: "#A69881",
  crimson: "#B92626",
  crimsonBright: "#E04040",
  ok: "#6B9F55",
  info: "#5E849C",
} as const;

/**
 * Runtime theme passed to NSH `setTheme()` when `uiTheme === "limbus"`.
 * Uses surface contrast (warm obsidian slabs vs deep charcoal ground) instead of
 * bright wireframe borders — matching Limbus Company's actual in-game aesthetic.
 */
const LIMBUS_VARS: Record<string, string | number> = {
  background: "#0D0B09",
  foreground: "#EDE6D6",
  card: "#1B1612",
  "card-foreground": "#EDE6D6",
  popover: "#221C16",
  "popover-foreground": "#EDE6D6",
  primary: "#D4A94E",
  "primary-foreground": "#16110B",
  secondary: "#28211A",
  "secondary-foreground": "#EDE6D6",
  muted: "#14100C",
  "muted-foreground": "#A4957D",
  accent: "#362815",
  "accent-foreground": "#F0CF7A",
  destructive: "#B92626",
  border: "#2C231A",
  input: "#362B20",
  ring: "#D4A94E",
  sidebar: "#120F0B",
  "sidebar-foreground": "#EDE6D6",
  "sidebar-primary": "#D4A94E",
  "sidebar-primary-foreground": "#16110B",
  "sidebar-accent": "#2C2214",
  "sidebar-accent-foreground": "#F0CF7A",
  "sidebar-border": "#261E16",
  "sidebar-ring": "#D4A94E",
  "chart-1": "#D4A94E",
  "chart-2": "#6B9F55",
  "chart-3": "#C47B2B",
  "chart-4": "#5E849C",
  "chart-5": "#B92626",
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
  light: "linear-gradient(90deg, rgba(14,12,10,0) 0%, rgba(14,12,10,0) 56%, rgba(14,12,10,0.48) 100%)",
  medium: "linear-gradient(90deg, rgba(14,12,10,0) 0%, rgba(14,12,10,0) 48%, rgba(14,12,10,0.28) 64%, rgba(14,12,10,0.66) 100%)",
  heavy: "linear-gradient(90deg, rgba(14,12,10,0) 0%, rgba(14,12,10,0.12) 44%, rgba(14,12,10,0.52) 66%, rgba(14,12,10,0.82) 100%)",
};
