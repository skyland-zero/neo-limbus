import { signal } from "nsh";
import {
  CATALOG_EGOS,
  CATALOG_IDENTITIES,
  CATALOG_SINNERS,
  type EgoCatalogEntry,
  type EgoRank,
  type IdentityCatalogEntry,
  type SinnerCatalogEntry,
} from "./catalog.generated";

export type { EgoCatalogEntry, EgoRank, IdentityCatalogEntry, SinnerCatalogEntry };
export { CATALOG_EGOS, CATALOG_IDENTITIES, CATALOG_SINNERS };

export const EGO_RANKS: readonly EgoRank[] = ["ZAYIN", "TETH", "HE", "WAW", "ALEPH"];

export const EGO_RANK_SHORT: Record<EgoRank, string> = {
  ZAYIN: "Z",
  TETH: "T",
  HE: "H",
  WAW: "W",
  ALEPH: "A",
};

export const EGO_RANK_COLOR: Record<EgoRank, string> = {
  ZAYIN: "#4ADE80",
  TETH: "#60A5FA",
  HE: "#FACC15",
  WAW: "#A855F7",
  ALEPH: "#EF4444",
};

export const AFFINITY_LABELS: Record<string, string> = {
  wrath: "暴怒",
  lust: "色欲",
  sloth: "怠惰",
  gluttony: "暴食",
  gloom: "忧郁",
  pride: "傲慢",
  envy: "嫉妒",
};

export const AFFINITY_COLORS: Record<string, string> = {
  wrath: "#DC2626",
  lust: "#EA580C",
  sloth: "#CA8A04",
  gluttony: "#65A30D",
  gloom: "#0284C7",
  pride: "#1D4ED8",
  envy: "#7C3AED",
};

export const KEYWORD_LABELS: Record<string, string> = {
  burn: "燃烧",
  bleed: "流血",
  tremor: "震颤",
  rupture: "破裂",
  sinking: "沉沦",
  poise: "呼吸",
  charge: "充能",
  slash: "斩击",
  pierce: "突刺",
  blunt: "打击",
  guard: "防御",
  evade: "闪避",
  counter: "反击",
};

export const RARITY_BADGE: Record<number, { label: string; color: string }> = {
  1: { label: "0", color: "#94A3B8" },
  2: { label: "00", color: "#F59E0B" },
  3: { label: "000", color: "#EAB308" },
};

const SINNER_BY_ID = new Map<number, SinnerCatalogEntry>(
  CATALOG_SINNERS.map((s) => [s.id, s]),
);

const IDENTITY_BY_ID = new Map<string, IdentityCatalogEntry>(
  CATALOG_IDENTITIES.map((x) => [x.id, x]),
);

const EGO_BY_ID = new Map<string, EgoCatalogEntry>(
  CATALOG_EGOS.map((x) => [x.id, x]),
);

const IDENTITIES_BY_SINNER = new Map<number, IdentityCatalogEntry[]>();
for (const entry of CATALOG_IDENTITIES) {
  const list = IDENTITIES_BY_SINNER.get(entry.sinnerId) ?? [];
  list.push(entry);
  IDENTITIES_BY_SINNER.set(entry.sinnerId, list);
}
for (const list of IDENTITIES_BY_SINNER.values()) {
  list.sort((a, b) => b.rarity - a.rarity || b.idMod - a.idMod);
}

const EGOS_BY_SINNER = new Map<number, EgoCatalogEntry[]>();
for (const entry of CATALOG_EGOS) {
  const list = EGOS_BY_SINNER.get(entry.sinnerId) ?? [];
  list.push(entry);
  EGOS_BY_SINNER.set(entry.sinnerId, list);
}

export function getSinner(sinnerId: number): SinnerCatalogEntry | undefined {
  return SINNER_BY_ID.get(sinnerId);
}

export function getSinnerKey(sinnerId: number): string {
  return SINNER_BY_ID.get(sinnerId)?.key ?? String(sinnerId);
}

export function getIdentity(id: string): IdentityCatalogEntry | undefined {
  return IDENTITY_BY_ID.get(id);
}

export function getBaseIdentityId(sinnerId: number): string {
  return String(10000 + sinnerId * 100 + 1);
}

export function getBaseEgoId(sinnerId: number): string {
  return String(20000 + sinnerId * 100 + 1);
}

export function getIdentitiesForSinner(sinnerId: number): readonly IdentityCatalogEntry[] {
  return IDENTITIES_BY_SINNER.get(sinnerId) ?? [];
}

export function getEgosForSinner(sinnerId: number, rank?: EgoRank | "all"): readonly EgoCatalogEntry[] {
  const list = EGOS_BY_SINNER.get(sinnerId) ?? [];
  if (!rank || rank === "all") return list;
  return list.filter((e) => e.rank === rank);
}

export function getEgo(id: string): EgoCatalogEntry | undefined {
  return EGO_BY_ID.get(id);
}

export function formatIdentityTitle(entry: IdentityCatalogEntry | undefined): string {
  if (!entry) return "未配置人格";
  return entry.titleZh || entry.nameEn || entry.id;
}

export function formatEgoName(entry: EgoCatalogEntry | undefined): string {
  if (!entry) return "未装备";
  return entry.nameZh || entry.nameEn || entry.id;
}

const catalogHttpBaseOverride = signal<string | null>(null);

/** Later backend integration can set e.g. `http://127.0.0.1:60815/api/catalog/image?path=` */
export function setCatalogHttpBase(base: string | null): void {
  catalogHttpBaseOverride.set(base);
}

export function getCatalogHttpBase(): string | null {
  return catalogHttpBaseOverride();
}

export function catalogAssetUrl(relPath: string): string {
  const clean = relPath.replace(/^\/+/, "");
  if (!clean) return "";
  const base = catalogHttpBaseOverride();
  if (base) {
    return `${base}${encodeURIComponent(clean)}`;
  }
  return `asset:/catalog/${clean}`;
}

export function identityImageUrl(identityId: string): string {
  const entry = IDENTITY_BY_ID.get(identityId);
  return catalogAssetUrl(entry?.image ?? (identityId ? `identities/${identityId}.webp` : ""));
}

export function egoImageUrl(egoId: string): string {
  if (!egoId) return "";
  const entry = EGO_BY_ID.get(egoId);
  return catalogAssetUrl(entry?.image ?? `egos/${egoId}.webp`);
}

export function sinnerIconUrl(sinnerId: number): string {
  return catalogAssetUrl(`sinners/${sinnerId}.webp`);
}

export function iconAssetUrl(name: string): string {
  return catalogAssetUrl(`icons/${name}.webp`);
}

const KEYWORD_ICON_FILE: Record<string, string> = {
  burn: "Burn",
  bleed: "Bleed",
  tremor: "Tremor",
  rupture: "Rupture",
  sinking: "Sinking",
  poise: "Poise",
  charge: "Charge",
  slash: "Slash",
  pierce: "Pierce",
  blunt: "Blunt",
  guard: "Guard",
  evade: "Evade",
  counter: "Counter",
};

export function rarityIconUrl(rarity: number): string {
  if (rarity >= 3) return iconAssetUrl("000");
  if (rarity === 2) return iconAssetUrl("00");
  return iconAssetUrl("0");
}

export function affinityIconUrl(affinity: string): string {
  const key = affinity.trim().toLowerCase();
  if (!AFFINITY_LABELS[key]) return "";
  return iconAssetUrl(key);
}

export function keywordIconUrl(keyword: string): string {
  const file = KEYWORD_ICON_FILE[keyword.trim().toLowerCase()];
  return file ? iconAssetUrl(file) : "";
}

export function egoRankIconUrl(rank: EgoRank): string {
  return iconAssetUrl(rank.toLowerCase());
}
