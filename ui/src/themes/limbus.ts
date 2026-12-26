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
  { id: "dark", label: "纯粹铁灰", labelEn: "IRON DARK" },
];

export const LIMBUS_COLORS = {
  bg: "#0E0E10",
  surface: "#18181B",
  surfaceAlt: "#222126",
  muted: "#131316",
  border: "#2C2B30",
  borderBright: "#4A4750",
  borderSubtle: "#222126",
  crimson: "#B02A26",
  crimsonBright: "#C93832",
  crimsonSoft: "#D89C98",
  amber: "#C98A32",
  bone: "#E8E2D8",
  mutedText: "#9E9890",
  ok: "#5E9960",
  info: "#5A82A6",
} as const;

/**
 * Runtime theme passed to NSH `setTheme()` when `uiTheme === "limbus"`.
 * Cold iron-charcoal slabs + Limbus crimson accent + bone-white text, keeping
 * amber strictly as a minor hazard/rarity pip so colorful Identity art never clashes.
 */
const LIMBUS_VARS: Record<string, string | number> = {
  background: "#0E0E10",
  foreground: "#E8E2D8",
  card: "#18181B",
  "card-foreground": "#E8E2D8",
  popover: "#1F1E22",
  "popover-foreground": "#E8E2D8",
  primary: "#B02A26",
  "primary-foreground": "#F5EFE6",
  secondary: "#242327",
  "secondary-foreground": "#E8E2D8",
  muted: "#131316",
  "muted-foreground": "#9E9890",
  accent: "#321C1C",
  "accent-foreground": "#F2CFCB",
  destructive: "#D9463E",
  border: "#2C2B30",
  input: "#36343B",
  ring: "#B02A26",
  sidebar: "#121215",
  "sidebar-foreground": "#E8E2D8",
  "sidebar-primary": "#B02A26",
  "sidebar-primary-foreground": "#F5EFE6",
  "sidebar-accent": "#2B1919",
  "sidebar-accent-foreground": "#F2CFCB",
  "sidebar-border": "#26252A",
  "sidebar-ring": "#B02A26",
  "chart-1": "#C9423B",
  "chart-2": "#5E9960",
  "chart-3": "#C98A32",
  "chart-4": "#5A82A6",
  "chart-5": "#8A6AA8",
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
  light: "linear-gradient(90deg, rgba(14,14,16,0) 0%, rgba(14,14,16,0) 56%, rgba(14,14,16,0.5) 100%)",
  medium: "linear-gradient(90deg, rgba(14,14,16,0) 0%, rgba(14,14,16,0) 48%, rgba(14,14,16,0.3) 64%, rgba(14,14,16,0.7) 100%)",
  heavy: "linear-gradient(90deg, rgba(14,14,16,0) 0%, rgba(14,14,16,0.12) 44%, rgba(14,14,16,0.54) 66%, rgba(14,14,16,0.84) 100%)",
};
