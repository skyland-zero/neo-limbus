import { computed, Scroll, signal, Text, View, windowSize } from "nsh";
import { Button } from "nsh/base";
import {
  AFFINITY_COLORS,
  AFFINITY_LABELS,
  EGO_RANKS,
  EGO_RANK_COLOR,
  KEYWORD_LABELS,
  RARITY_BADGE,
  affinityIconUrl,
  egoImageUrl,
  egoRankIconUrl,
  formatEgoName,
  formatIdentityTitle,
  getEgo,
  getEgosForSinner,
  getIdentitiesForSinner,
  getIdentity,
  getSinner,
  identityImageUrl,
  keywordIconUrl,
  rarityIconUrl,
  type EgoCatalogEntry,
  type EgoRank,
  type IdentityCatalogEntry,
} from "../catalog";
import type { SinnerLoadout } from "../types";
import { collectionReady, isEgoOwned, isIdentityOwned } from "../store";
import {
  ActionButton,
  CenteredDialog,
  FieldInput,
  SegmentedPills,
  SelectBox,
  StatusBadge,
  SafeImage,
} from "./ui";

export type LimbusPickerTarget =
  | { mode: "identity"; sinnerId: number }
  | { mode: "ego"; sinnerId: number; slotIdx: number; rank: EgoRank };

const KEYWORD_FILTER_ITEMS = [
  { value: "all", title: "全部关键字" },
  { value: "burn", title: "燃烧" },
  { value: "bleed", title: "流血" },
  { value: "tremor", title: "震颤" },
  { value: "rupture", title: "破裂" },
  { value: "sinking", title: "沉沦" },
  { value: "poise", title: "呼吸" },
  { value: "charge", title: "充能" },
  { value: "slash", title: "斩击" },
  { value: "pierce", title: "突刺" },
  { value: "blunt", title: "打击" },
];

const RARITY_FILTER_ITEMS = [
  { value: "all", label: "全部" },
  { value: "3", label: "000" },
  { value: "2", label: "00" },
  { value: "1", label: "0" },
];

export interface LimbusPickerState {
  target: LimbusPickerTarget | null;
  selectedId: string;
  rankSel: "all" | EgoRank;
}

export function LimbusPickerDialog(props: {
  target: () => LimbusPickerTarget | null;
  selectedId: () => string;
  rankSel: () => "all" | EgoRank;
  loadout: () => SinnerLoadout | undefined;
  onChangeSelectedId: (id: string) => void;
  onChangeRankSel: (rank: "all" | EgoRank) => void;
  onSelectIdentity: (sinnerId: number, identityId: string, deployIfBench: boolean) => void;
  onSelectEgo: (sinnerId: number, slotIdx: number, egoId: string) => void;
  onClose: () => void;
}) {
  const query = signal("");
  const raritySel = signal("all");
  const keywordSel = signal("all");
  const ownFilter = signal("all");

  const isOpen = computed(() => props.target() !== null);
  const selectedId = props.selectedId;
  const rankSel = props.rankSel;
  const closeAndReset = () => {
    query.set("");
    raritySel.set("all");
    keywordSel.set("all");
    ownFilter.set("all");
    props.onClose();
  };

  const sinnerInfo = () => {
    const t = props.target();
    return t ? getSinner(t.sinnerId) : undefined;
  };

  const filteredIdentities = (): readonly IdentityCatalogEntry[] => {
    const t = props.target();
    if (!t || t.mode !== "identity") return [];
    const q = query().trim().toLowerCase();
    const rar = raritySel();
    const kw = keywordSel();
    const ownedOnly = collectionReady() && ownFilter() === "owned";
    return getIdentitiesForSinner(t.sinnerId).filter((item) => {
      if (ownedOnly && !isIdentityOwned(item.id)) return false;
      if (rar !== "all" && String(item.rarity) !== rar) return false;
      if (kw !== "all") {
        const hitKw = item.keywords.includes(kw) || item.types.includes(kw);
        if (!hitKw) return false;
      }
      if (!q) return true;
      const hay = `${item.id} ${item.titleZh} ${item.nameZh} ${item.nameEn} ${item.tags.join(" ")} ${item.keywords.join(" ")}`.toLowerCase();
      return hay.includes(q);
    });
  };

  const filteredEgos = (): readonly EgoCatalogEntry[] => {
    const t = props.target();
    if (!t || t.mode !== "ego") return [];
    const q = query().trim().toLowerCase();
    const ownedOnly = collectionReady() && ownFilter() === "owned";
    return getEgosForSinner(t.sinnerId, rankSel()).filter((item) => {
      if (ownedOnly && !isEgoOwned(item.id)) return false;
      if (!q) return true;
      const hay = `${item.id} ${item.nameZh} ${item.nameEn} ${item.rank} ${item.affinity}`.toLowerCase();
      return hay.includes(q);
    });
  };

  const previewIdentity = () => getIdentity(selectedId());
  const previewEgo = () => getEgo(selectedId());

  const winW = () => windowSize().width || 680;
  const winH = () => windowSize().height || 476;
  const dlgW = () => Math.min(820, Math.max(460, Math.round(winW() * 0.92)));
  const dlgH = () => Math.min(580, Math.max(320, Math.round(winH() * 0.88)));
  const rightW = () => Math.min(230, Math.max(176, Math.round((dlgW() - 28 - 10) * 0.34)));
  const cols = () => (dlgW() >= 720 ? 4 : 3);
  const leftInnerW = () => Math.max(180, dlgW() - 28 - 10 - rightW() - 6);
  const cardW = () => Math.max(82, Math.floor((leftInnerW() - (cols() - 1) * 8) / cols()));
  const previewSquare = () => Math.min(180, Math.max(110, rightW() - 20));

  return (
    <CenteredDialog
      testID="limbus-picker-dialog"
      open={isOpen()}
      accessibilityLabel="选择人格或 E.G.O"
      onOpenChange={(e) => {
        if (!e.open) closeAndReset();
      }}
      style={{ width: dlgW(), height: dlgH() }}
    >
      <If when={props.target() !== null}>
        <View class="p-3.5 gap-2.5 flex-col min-h-0" style={{ width: dlgW(), height: dlgH() }}>
          {/* Header */}
          <View class="flex-row items-center justify-between gap-2">
            <View class="flex-row items-center gap-2 min-w-0">
              <View
                class="w-[8px] h-[20px] rounded-full shrink-0"
                style={{ backgroundColor: sinnerInfo()?.accentHex ?? "#D4A94E" }}
              />
              <Text class="text-[16px] leading-[22px] font-semibold text-foreground">
                {props.target()!.mode === "identity"
                  ? `选择人格 · ${String(props.target()!.sinnerId).padStart(2, "0")} ${sinnerInfo()?.nameZh ?? ""}`
                  : `选择 E.G.O · ${String(props.target()!.sinnerId).padStart(2, "0")} ${sinnerInfo()?.nameZh ?? ""} (${(props.target() as { rank: EgoRank }).rank})`}
              </Text>
            </View>
            <StatusBadge
              text={
                props.target()!.mode === "identity"
                  ? `${filteredIdentities().length} 项`
                  : `${filteredEgos().length} 项`
              }
              tone="info"
              textClass="text-[11px] leading-[14px]"
            />
          </View>

          {/* Filter bar */}
          <View class="flex-row flex-wrap items-center gap-2">
            <View class="flex-1 min-w-[180px]">
              <FieldInput
                testID="picker-search-input"
                accessibilityLabel="搜索名称、ID 或标签"
                value={query()}
                placeholder={
                  props.target()!.mode === "identity"
                    ? "搜索称号 / 英文 / ID / 标签（如 蜘蛛巢）…"
                    : "搜索 E.G.O 名称 / 英文 / ID…"
                }
                onChange={(v) => query.set(v)}
              />
            </View>
            <If when={props.target()!.mode === "identity"}>
              <SelectBox
                accessibilityLabel="关键字筛选"
                items={KEYWORD_FILTER_ITEMS}
                value={keywordSel()}
                triggerClass="w-[116px]"
                onChange={(v) => keywordSel.set(v)}
              />
              <SegmentedPills
                items={RARITY_FILTER_ITEMS}
                value={raritySel()}
                onChange={(v) => raritySel.set(v)}
              />
            </If>
            <If when={props.target()!.mode === "ego"}>
              <SegmentedPills
                items={[
                  { value: "all", label: "全部" },
                  ...EGO_RANKS.map((r) => ({ value: r, label: r === "ZAYIN" ? "Z" : r === "TETH" ? "T" : r === "HE" ? "H" : r === "WAW" ? "W" : "A" })),
                ]}
                value={rankSel()}
                onChange={(v) => props.onChangeRankSel(v as "all" | EgoRank)}
              />
            </If>
            <If when={collectionReady()}>
              <SegmentedPills
                items={[
                  { value: "all", label: "全部" },
                  { value: "owned", label: "仅已拥有" },
                ]}
                value={ownFilter()}
                onChange={(v) => ownFilter.set(v)}
              />
            </If>
          </View>

          {/* Body: Left 1:1 grid + Right 1:1 preview */}
          <View class="flex-1 min-h-0 flex-row gap-2.5">
            {/* Left scrollable grid */}
            <Scroll class="flex-1 min-w-0 min-h-0" contentClass="flex-row flex-wrap gap-2 pr-1 pb-1">
              <If when={props.target()!.mode === "identity"}>
                <Each of={[...filteredIdentities()]} key={(item) => item.id}>
                  {(item) => {
                    const active = () => selectedId() === item().id;
                    const rar = () => RARITY_BADGE[item().rarity] ?? RARITY_BADGE[1]!;
                    return (
                      <Button
                        testID={`pick-identity-${item().id}`}
                        accessibilityLabel={formatIdentityTitle(item())}
                        onPress={() => props.onChangeSelectedId(item().id)}
                        class={`rounded-[7px] border overflow-hidden items-stretch shrink-0 ${
                          active()
                            ? "border-primary bg-accent/50"
                            : "border-border bg-card hover:border-primary/40"
                        }`}
                        style={{ width: cardW() }}
                      >
                        <View class="relative w-full bg-[#28201C]" style={{ height: cardW() }}>
                          <SafeImage
                            src={identityImageUrl(item().id)}
                            label={item().titleZh}
                            class="w-full h-full bg-[#1F2733]"
                            textClass="text-[11px] text-white/80"
                          />
                          <If when={item().keywords.length > 0}>
                            <View class="absolute top-1 left-1 flex-row items-center gap-0.5">
                              <Each of={item().keywords.slice(0, 2)} key={(k) => `${item().id}-pk-${k}`}>
                                {(kw) => (
                                  <View
                                    class="w-[15px] h-[15px] rounded-[3px] items-center justify-center"
                                    style={{ backgroundColor: "rgba(10, 12, 18, 0.72)" }}
                                  >
                                    <SafeImage
                                      src={keywordIconUrl(kw())}
                                      label={kw().slice(0, 1).toUpperCase()}
                                      class="w-[12px] h-[12px] bg-transparent"
                                      textClass="text-[7px] font-bold text-white"
                                      objectFit="contain"
                                    />
                                  </View>
                                )}
                              </Each>
                            </View>
                          </If>
                          <View
                            class="absolute top-1 right-1 px-1 h-[15px] rounded-[3px] items-center justify-center"
                            style={{ backgroundColor: "rgba(10, 12, 18, 0.78)" }}
                          >
                            <SafeImage
                              src={rarityIconUrl(item().rarity)}
                              label={rar().label}
                              class="h-[10px] w-[22px] bg-transparent"
                              textClass="text-[8px] font-bold text-[#FACC15]"
                              objectFit="contain"
                            />
                          </View>
                          <If when={collectionReady() && !isIdentityOwned(item().id)}>
                            <View
                              class="absolute inset-0 items-center justify-center"
                              style={{ backgroundColor: "rgba(10, 8, 12, 0.55)" }}
                            >
                              <View
                                class="px-1.5 py-0.5 rounded-[3px]"
                                style={{ backgroundColor: "rgba(120, 72, 30, 0.92)" }}
                              >
                                <Text class="text-[9px] leading-[12px] font-medium text-white">未拥有</Text>
                              </View>
                            </View>
                          </If>
                        </View>
                        <View class="px-1.5 py-1 gap-0.5">
                          <Text
                            class="text-[10px] leading-[13px] font-medium text-foreground text-left"
                            style={{ numberOfLines: 2 }}
                          >
                            {formatIdentityTitle(item())}
                          </Text>
                        </View>
                      </Button>
                    );
                  }}
                </Each>
              </If>

              <If when={props.target()!.mode === "ego"}>
                <Each of={[...filteredEgos()]} key={(item) => item.id}>
                  {(item) => {
                    const active = () => selectedId() === item().id;
                    return (
                      <Button
                        testID={`pick-ego-${item().id}`}
                        accessibilityLabel={formatEgoName(item())}
                        onPress={() => props.onChangeSelectedId(item().id)}
                        class={`rounded-[7px] border overflow-hidden items-stretch shrink-0 ${
                          active()
                            ? "border-primary bg-accent/50"
                            : "border-border bg-card hover:border-primary/40"
                        }`}
                        style={{ width: cardW() }}
                      >
                        <View class="relative w-full bg-[#28201C]" style={{ height: cardW() }}>
                          <SafeImage
                            src={egoImageUrl(item().id)}
                            label={item().nameZh}
                            class="w-full h-full bg-[#1F2733]"
                            textClass="text-[11px] text-white/80"
                          />
                          <View
                            class="absolute top-1 left-1 px-1 rounded-[3px]"
                            style={{ backgroundColor: "rgba(10, 12, 18, 0.8)" }}
                          >
                            <Text
                              class="text-[9px] leading-[12px] font-bold"
                              style={{ color: EGO_RANK_COLOR[item().rank] }}
                            >
                              {item().rank}
                            </Text>
                          </View>
                          <If when={collectionReady() && !isEgoOwned(item().id)}>
                            <View
                              class="absolute inset-0 items-center justify-center"
                              style={{ backgroundColor: "rgba(10, 8, 12, 0.55)" }}
                            >
                              <View
                                class="px-1.5 py-0.5 rounded-[3px]"
                                style={{ backgroundColor: "rgba(120, 72, 30, 0.92)" }}
                              >
                                <Text class="text-[9px] leading-[12px] font-medium text-white">未拥有</Text>
                              </View>
                            </View>
                          </If>
                        </View>
                        <View class="px-1.5 py-1">
                          <Text
                            class="text-[10px] leading-[13px] font-medium text-foreground text-left"
                            style={{ numberOfLines: 2 }}
                          >
                            {formatEgoName(item())}
                          </Text>
                        </View>
                      </Button>
                    );
                  }}
                </Each>
              </If>
            </Scroll>

            {/* Right preview panel */}
            <Scroll
              class="shrink-0 rounded-[8px] border border-border bg-muted/45 min-h-0"
              style={{ width: rightW() }}
              scrollbar={false}
              contentClass="p-2.5 gap-2"
            >
              <If when={props.target()!.mode === "identity" && previewIdentity() !== undefined}>
                <View class="gap-2">
                  <View
                    class="relative self-center rounded-[6px] overflow-hidden border border-border bg-[#28201C]"
                    style={{ width: previewSquare(), height: previewSquare() }}
                  >
                    <SafeImage
                      src={identityImageUrl(previewIdentity()!.id)}
                      label={previewIdentity()!.titleZh}
                      class="w-full h-full bg-[#1F2733]"
                    />
                    <View
                      class="absolute top-1.5 right-1.5 px-1.5 h-[18px] rounded-[4px] items-center justify-center"
                      style={{ backgroundColor: "rgba(10, 12, 18, 0.8)" }}
                    >
                      <SafeImage
                        src={rarityIconUrl(previewIdentity()!.rarity)}
                        label={(RARITY_BADGE[previewIdentity()!.rarity] ?? RARITY_BADGE[1]!).label}
                        class="h-[12px] w-[28px] bg-transparent"
                        textClass="text-[9px] font-bold text-[#FACC15]"
                        objectFit="contain"
                      />
                    </View>
                  </View>
                  <View class="gap-0.5">
                    <Text class="text-[13px] leading-[17px] font-semibold text-foreground">
                      {formatIdentityTitle(previewIdentity())}
                    </Text>
                    <Text class="text-[11px] leading-[14px] text-muted-foreground" style={{ numberOfLines: 2 }}>
                      {previewIdentity()!.nameEn}
                    </Text>
                    <Text
                      class="text-[10px] text-muted-foreground"
                      style={{ fontVariant: ["tabular-nums"] }}
                    >
                      {`ID ${previewIdentity()!.id} · 赛季 ${previewIdentity()!.season}`}
                    </Text>
                    <If when={collectionReady()}>
                      <Text
                        class="text-[10px] font-medium"
                        style={{ color: isIdentityOwned(previewIdentity()!.id) ? "#16A34A" : "#B45309" }}
                      >
                        {isIdentityOwned(previewIdentity()!.id) ? "已拥有" : "未拥有"}
                      </Text>
                    </If>
                  </View>
                  <View class="flex-row flex-wrap gap-1">
                    <Each of={previewIdentity()!.affinities} key={(a) => `aff-${a}`}>
                      {(aff) => (
                        <View
                          class="flex-row items-center gap-1 px-1.5 py-0.5 rounded-[4px]"
                          style={{ backgroundColor: `${AFFINITY_COLORS[aff()] ?? "#64748B"}22` }}
                        >
                          <SafeImage
                            src={affinityIconUrl(aff())}
                            label={(AFFINITY_LABELS[aff()] ?? aff()).slice(0, 1)}
                            class="w-[12px] h-[12px] bg-transparent"
                            textClass="text-[8px]"
                            objectFit="contain"
                          />
                          <Text
                            class="text-[10px] font-medium"
                            style={{ color: AFFINITY_COLORS[aff()] ?? "#475569" }}
                          >
                            {AFFINITY_LABELS[aff()] ?? aff()}
                          </Text>
                        </View>
                      )}
                    </Each>
                    <Each of={previewIdentity()!.keywords} key={(k) => `kw-${k}`}>
                      {(kw) => (
                        <View class="flex-row items-center gap-1 px-1.5 py-0.5 rounded-[4px] bg-secondary">
                          <SafeImage
                            src={keywordIconUrl(kw())}
                            label={(KEYWORD_LABELS[kw()] ?? kw()).slice(0, 1)}
                            class="w-[12px] h-[12px] bg-transparent"
                            textClass="text-[8px]"
                            objectFit="contain"
                          />
                          <Text class="text-[10px] text-foreground">{KEYWORD_LABELS[kw()] ?? kw()}</Text>
                        </View>
                      )}
                    </Each>
                    <Each of={previewIdentity()!.types} key={(tp) => `tp-${tp}`}>
                      {(tp) => (
                        <View class="flex-row items-center gap-1 px-1.5 py-0.5 rounded-[4px] bg-[#EBF3FC] dark:bg-[#1E3A5F]">
                          <SafeImage
                            src={keywordIconUrl(tp())}
                            label={(KEYWORD_LABELS[tp()] ?? tp()).slice(0, 1)}
                            class="w-[12px] h-[12px] bg-transparent"
                            textClass="text-[8px]"
                            objectFit="contain"
                          />
                          <Text class="text-[10px] text-accent-foreground">{KEYWORD_LABELS[tp()] ?? tp()}</Text>
                        </View>
                      )}
                    </Each>
                  </View>
                </View>
              </If>

              <If when={props.target()!.mode === "ego" && previewEgo() !== undefined}>
                <View class="gap-2">
                  <View
                    class="relative self-center rounded-[6px] overflow-hidden border border-border bg-[#28201C]"
                    style={{ width: previewSquare(), height: previewSquare() }}
                  >
                    <SafeImage
                      src={egoImageUrl(previewEgo()!.id)}
                      label={previewEgo()!.nameZh}
                      class="w-full h-full bg-[#1F2733]"
                    />
                    <View
                      class="absolute top-1.5 left-1.5 px-1.5 h-[18px] rounded-[4px] flex-row items-center gap-1"
                      style={{ backgroundColor: "rgba(10, 12, 18, 0.8)" }}
                    >
                      <SafeImage
                        src={egoRankIconUrl(previewEgo()!.rank)}
                        label={previewEgo()!.rank.slice(0, 1)}
                        class="w-[12px] h-[12px] bg-transparent"
                        textClass="text-[8px] font-bold text-white"
                        objectFit="contain"
                      />
                      <Text class="text-[9px] font-bold" style={{ color: EGO_RANK_COLOR[previewEgo()!.rank] }}>
                        {previewEgo()!.rank}
                      </Text>
                    </View>
                  </View>
                  <View class="gap-0.5">
                    <Text class="text-[13px] leading-[17px] font-semibold text-foreground">
                      {formatEgoName(previewEgo())}
                    </Text>
                    <Text class="text-[11px] leading-[14px] text-muted-foreground" style={{ numberOfLines: 2 }}>
                      {previewEgo()!.nameEn}
                    </Text>
                    <Text class="text-[10px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {`ID ${previewEgo()!.id} · ${previewEgo()!.rank}`}
                    </Text>
                    <If when={collectionReady()}>
                      <Text
                        class="text-[10px] font-medium"
                        style={{ color: isEgoOwned(previewEgo()!.id) ? "#16A34A" : "#B45309" }}
                      >
                        {isEgoOwned(previewEgo()!.id) ? "已拥有" : "未拥有"}
                      </Text>
                    </If>
                  </View>
                  <View class="flex-row flex-wrap gap-1">
                    <View
                      class="flex-row items-center gap-1 px-1.5 py-0.5 rounded-[4px]"
                      style={{ backgroundColor: `${AFFINITY_COLORS[previewEgo()!.affinity] ?? "#64748B"}22` }}
                    >
                      <SafeImage
                        src={affinityIconUrl(previewEgo()!.affinity)}
                        label={(AFFINITY_LABELS[previewEgo()!.affinity] ?? previewEgo()!.affinity).slice(0, 1)}
                        class="w-[12px] h-[12px] bg-transparent"
                        textClass="text-[8px]"
                        objectFit="contain"
                      />
                      <Text
                        class="text-[10px] font-medium"
                        style={{ color: AFFINITY_COLORS[previewEgo()!.affinity] ?? "#475569" }}
                      >
                        {AFFINITY_LABELS[previewEgo()!.affinity] ?? previewEgo()!.affinity}
                      </Text>
                    </View>
                  </View>
                </View>
              </If>
            </Scroll>
          </View>

          {/* Footer actions */}
          <View class="flex-row items-center justify-between gap-2 pt-2 border-t border-border/80 shrink-0">
            <View class="flex-row gap-2">
              <If when={props.target()!.mode === "ego"}>
                <ActionButton
                  label="清空该槽位"
                  variant="ghost"
                  textClass="text-destructive"
                  onPress={() => {
                    const t = props.target();
                    if (t && t.mode === "ego") {
                      props.onSelectEgo(t.sinnerId, t.slotIdx, "");
                    }
                    closeAndReset();
                  }}
                />
              </If>
            </View>
            <View class="flex-row gap-2">
              <ActionButton label="取消" variant="secondary" onPress={closeAndReset} />
              <If when={props.target()!.mode === "identity" && (props.loadout()?.order ?? 0) === 0}>
                <ActionButton
                  label="装备并出战"
                  variant="outline"
                  disabled={!selectedId()}
                  onPress={() => {
                    const t = props.target();
                    if (t && t.mode === "identity" && selectedId()) {
                      props.onSelectIdentity(t.sinnerId, selectedId(), true);
                    }
                    closeAndReset();
                  }}
                />
              </If>
              <ActionButton
                testID="picker-confirm-btn"
                label="确认选择"
                variant="primary"
                disabled={!selectedId()}
                onPress={() => {
                  const t = props.target();
                  if (!t || !selectedId()) return;
                  if (t.mode === "identity") {
                    props.onSelectIdentity(t.sinnerId, selectedId(), false);
                  } else {
                    props.onSelectEgo(t.sinnerId, t.slotIdx, selectedId());
                  }
                  closeAndReset();
                }}
              />
            </View>
          </View>
        </View>
      </If>
    </CenteredDialog>
  );
}
