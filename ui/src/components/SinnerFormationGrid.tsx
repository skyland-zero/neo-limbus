import { signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import {
  AFFINITY_COLORS,
  AFFINITY_LABELS,
  CATALOG_SINNERS,
  EGO_RANKS,
  EGO_RANK_COLOR,
  EGO_RANK_SHORT,
  RARITY_BADGE,
  affinityIconUrl,
  egoImageUrl,
  egoRankIconUrl,
  formatIdentityTitle,
  getEgo,
  getIdentity,
  identityImageUrl,
  keywordIconUrl,
  rarityIconUrl,
  type EgoRank,
} from "../catalog";
import { validateTeamForStrategy } from "../strategies";
import {
  moveLoadoutOrder,
  pinLoadoutFirst,
  swapLoadoutOrder,
  toggleLoadoutDeploy,
} from "../teamCode";
import type { SinnerLoadout, StrategyId } from "../types";
import { ActionButton, SafeImage, StatusBadge } from "./ui";

const ROW_1_SINNERS = CATALOG_SINNERS.slice(0, 6);
const ROW_2_SINNERS = CATALOG_SINNERS.slice(6, 12);
const SIN_KEYS = ["wrath", "lust", "sloth", "gluttony", "gloom", "pride", "envy"] as const;

function SinnerTile(props: {
  sinnerId: number;
  nameZh: string;
  accentHex: string;
  loadout: () => SinnerLoadout;
  compact?: () => boolean;
  selectedForSwap: () => boolean;
  onPickIdentity: (sinnerId: number) => void;
  onPickEgo: (sinnerId: number, slotIdx: number, rank: EgoRank) => void;
  onToggleDeploy: (sinnerId: number) => void;
}) {
  const deployed = () => props.loadout().order > 0;
  const isStarter = () => props.loadout().order >= 1 && props.loadout().order <= 7;
  const order = () => props.loadout().order;
  const identity = () => getIdentity(props.loadout().identityId);
  const rarityInfo = () => RARITY_BADGE[identity()?.rarity ?? 1] ?? RARITY_BADGE[1]!;
  const keywords = () => (identity()?.keywords ?? []).slice(0, 2);
  const compact = () => Boolean(props.compact?.());

  return (
    <View
      testID={`sinner-card-${props.sinnerId}`}
      class={`flex-1 min-w-0 rounded-[8px] border overflow-hidden ${
        props.selectedForSwap()
          ? "bg-accent/50 border-primary"
          : deployed()
            ? isStarter()
              ? "bg-card border-primary/50 shadow-xs"
              : "bg-card border-[#D97706]/45"
            : "bg-[#EEF1F5]/75 dark:bg-[#161920]/80 border-black/[0.08] dark:border-white/[0.07]"
      }`}
    >
      {/* Top accent bar matching sinner signature color */}
      <View class="h-[3px] w-full" style={{ backgroundColor: props.accentHex }} />

      {/* Identity portrait card button (opens Identity Picker) */}
      <Button
        testID={`sinner-id-btn-${props.sinnerId}`}
        accessibilityLabel={`选择 ${props.nameZh} 人格`}
        onPress={() => props.onPickIdentity(props.sinnerId)}
        class={`relative w-full overflow-hidden bg-[#181E27] ${compact() ? "h-[84px]" : "h-[108px]"} hover:opacity-95 active:opacity-85`}
      >
        <View class={`absolute inset-0 ${deployed() ? "" : "opacity-50"}`}>
          <SafeImage
            src={identityImageUrl(props.loadout().identityId)}
            label={props.nameZh}
            class="w-full h-full bg-[#1F2733]"
            textClass="text-[13px] font-semibold text-white/80"
          />
        </View>

        {/* Top-left keyword icon strip */}
        <If when={keywords().length > 0}>
          <View class="absolute top-1 left-1 flex-row items-center gap-0.5">
            <Each of={keywords()} key={(k) => `${props.sinnerId}-kw-${k}`}>
              {(kw) => (
                <View
                  class="w-[16px] h-[16px] rounded-[3px] overflow-hidden items-center justify-center"
                  style={{ backgroundColor: "rgba(10, 12, 18, 0.72)" }}
                >
                  <SafeImage
                    src={keywordIconUrl(kw())}
                    label={kw().slice(0, 1).toUpperCase()}
                    class="w-[14px] h-[14px] bg-transparent"
                    textClass="text-[8px] font-bold text-white"
                    objectFit="contain"
                  />
                </View>
              )}
            </Each>
          </View>
        </If>

        {/* Top-right rarity icon badge */}
        <View
          class="absolute top-1 right-1 px-1 h-[16px] rounded-[3px] flex-row items-center justify-center"
          style={{ backgroundColor: "rgba(10, 12, 18, 0.78)" }}
        >
          <If
            when={Boolean(rarityIconUrl(identity()?.rarity ?? 1))}
            else={
              <Text
                class="text-[9px] leading-[12px] font-bold"
                style={{ color: rarityInfo().color }}
              >
                {rarityInfo().label}
              </Text>
            }
          >
            <SafeImage
              src={rarityIconUrl(identity()?.rarity ?? 1)}
              label={rarityInfo().label}
              class="h-[11px] w-[24px] bg-transparent"
              textClass="text-[8px] font-bold text-[#FACC15]"
              objectFit="contain"
            />
          </If>
        </View>

        {/* Bottom dark caption for Identity title */}
        <View
          class="absolute left-0 right-0 bottom-0 px-1.5 py-0.5"
          style={{ backgroundColor: "rgba(10, 14, 20, 0.82)" }}
        >
          <Text
            class="text-[10px] leading-[13px] font-medium text-white"
            style={{ numberOfLines: 1 }}
          >
            {formatIdentityTitle(identity())}
          </Text>
        </View>
      </Button>

      {/* Sinner header + deploy order toggle */}
      <View class="px-1.5 py-1 flex-row items-center justify-between gap-1 border-b border-black/[0.06] dark:border-white/[0.07]">
        <Button
          testID={`sinner-order-toggle-${props.sinnerId}`}
          accessibilityLabel={
            deployed()
              ? `取消 ${props.nameZh} 出战（当前顺位 ${order()}）`
              : `让 ${props.nameZh} 出战`
          }
          onPress={() => props.onToggleDeploy(props.sinnerId)}
          class={`h-[18px] px-1.5 rounded-[4px] items-center justify-center shrink-0 ${
            deployed()
              ? isStarter()
                ? "bg-primary"
                : "bg-[#D97706]"
              : "bg-black/[0.07] dark:bg-white/[0.1] hover:bg-black/[0.14] dark:hover:bg-white/[0.18]"
          }`}
        >
          <Text
            class={`text-[10px] leading-[12px] font-bold ${
              deployed() ? "text-white" : "text-muted-foreground"
            }`}
            style={{ fontVariant: ["tabular-nums"] }}
          >
            {deployed() ? `#${order()}` : "后备"}
          </Text>
        </Button>
        <Text
          class={`text-[10px] leading-[13px] flex-1 text-right ${
            deployed() ? "font-semibold text-foreground" : "text-muted-foreground"
          }`}
          style={{ numberOfLines: 1 }}
        >
          {`${String(props.sinnerId).padStart(2, "0")} ${props.nameZh}`}
        </Text>
      </View>

      {/* 5 E.G.O Slots (Z / T / H / W / A) */}
      <View class="p-1 flex-row items-center gap-[3px] bg-black/[0.025] dark:bg-white/[0.02]">
        <Each of={[...EGO_RANKS]} key={(r) => `${props.sinnerId}-ego-${r}`}>
          {(rank, idx) => {
            const egoId = () => props.loadout().egos[idx()] ?? "";
            const egoEntry = () => (egoId() ? getEgo(egoId()) : undefined);
            const hasEgo = () => Boolean(egoId());
            return (
              <Button
                testID={`sinner-${props.sinnerId}-ego-${idx()}`}
                accessibilityLabel={`${props.nameZh} ${rank()} E.G.O：${egoEntry()?.nameZh ?? "未装备"}`}
                onPress={() => props.onPickEgo(props.sinnerId, idx(), rank())}
                class={`flex-1 min-w-0 h-[22px] rounded-[3px] border overflow-hidden items-center justify-center ${
                  hasEgo()
                    ? "bg-[#181E27]"
                    : "bg-black/[0.04] dark:bg-white/[0.04] hover:bg-black/[0.08] dark:hover:bg-white/[0.09]"
                }`}
                style={{
                  borderColor: hasEgo() ? EGO_RANK_COLOR[rank()] : "rgba(148,163,184,0.3)",
                }}
              >
                <If
                  when={hasEgo()}
                  else={
                    <SafeImage
                      src={egoRankIconUrl(rank())}
                      label={EGO_RANK_SHORT[rank()]}
                      class="w-[12px] h-[12px] bg-transparent opacity-65"
                      textClass="text-[8px] font-bold text-muted-foreground"
                      objectFit="contain"
                    />
                  }
                >
                  <SafeImage
                    src={egoImageUrl(egoId())}
                    label={EGO_RANK_SHORT[rank()]}
                    class="w-full h-full bg-[#1F2733]"
                    textClass="text-[8px] font-bold text-white"
                  />
                </If>
              </Button>
            );
          }}
        </Each>
      </View>
    </View>
  );
}

export function SinnerFormationGrid(props: {
  loadouts: () => readonly SinnerLoadout[];
  strategyId: () => StrategyId;
  compact?: () => boolean;
  onChangeLoadouts: (next: SinnerLoadout[]) => void;
  onPickIdentity: (sinnerId: number) => void;
  onPickEgo: (sinnerId: number, slotIdx: number, rank: EgoRank) => void;
}) {
  const swapSourceId = signal<number | null>(null);

  const bySinner = (sinnerId: number): SinnerLoadout =>
    props.loadouts().find((s) => s.sinnerId === sinnerId) ?? {
      sinnerId,
      identityId: String(10000 + sinnerId * 100 + 1),
      order: 0,
      egos: ["", "", "", "", ""],
    };

  const deployed = () =>
    props
      .loadouts()
      .filter((s) => s.order > 0)
      .sort((a, b) => a.order - b.order);

  const starters = () => deployed().filter((s) => s.order <= 7);
  const backups = () => deployed().filter((s) => s.order > 7);

  const sinCounts = () => {
    const counts: Record<string, number> = {
      wrath: 0,
      lust: 0,
      sloth: 0,
      gluttony: 0,
      gloom: 0,
      pride: 0,
      envy: 0,
    };
    for (const s of deployed()) {
      const idEntry = getIdentity(s.identityId);
      if (!idEntry) continue;
      for (const aff of idEntry.affinities) {
        if (aff in counts) counts[aff] = (counts[aff] ?? 0) + 1;
      }
    }
    return counts;
  };

  const validation = () => validateTeamForStrategy(props.strategyId(), props.loadouts());

  const sinnerName = (sid: number) =>
    CATALOG_SINNERS.find((s) => s.id === sid)?.nameZh ?? String(sid);

  const handleChipPress = (sinnerId: number) => {
    const src = swapSourceId();
    if (src === null) {
      swapSourceId.set(sinnerId);
      return;
    }
    if (src === sinnerId) {
      swapSourceId.set(null);
      return;
    }
    props.onChangeLoadouts(swapLoadoutOrder(props.loadouts(), src, sinnerId));
    swapSourceId.set(null);
  };

  const renderOrderChip = (s: () => SinnerLoadout, idx: () => number, total: number, isBackup: boolean) => {
    const idEntry = () => getIdentity(s().identityId);
    const isSelected = () => swapSourceId() === s().sinnerId;
    const isPseudoLast = () =>
      props.strategyId() === "ryoshu_pseudo_solo" && idx() === total - 1 && total >= 2;
    return (
      <View
        class={`flex-row items-center gap-0.5 pl-1 pr-1 py-0.5 rounded-[5px] border ${
          isSelected()
            ? "bg-accent border-primary"
            : isBackup
              ? "bg-[#FEF3C7]/40 dark:bg-[#3A2B12]/40 border-[#D97706]/35"
              : "bg-card border-primary/35"
        }`}
      >
        <Button
          testID={`order-chip-${s().sinnerId}`}
          accessibilityLabel={
            isSelected()
              ? `取消选中 ${sinnerName(s().sinnerId)}`
              : swapSourceId() !== null
                ? `与 ${sinnerName(s().sinnerId)} 互换顺位`
                : `选中 ${sinnerName(s().sinnerId)} 以互换顺位`
          }
          onPress={() => handleChipPress(s().sinnerId)}
          class="flex-row items-center gap-1 pr-0.5"
        >
          <Text
            class={`text-[10px] font-bold ${
              isBackup ? "text-[#B45309] dark:text-[#FCD34D]" : "text-primary"
            }`}
            style={{ fontVariant: ["tabular-nums"] }}
          >
            {`#${s().order}`}
          </Text>
          <Text class="text-[11px] font-medium text-foreground">
            {sinnerName(s().sinnerId)}
          </Text>
          <Text
            class="text-[10px] text-muted-foreground max-w-[60px]"
            style={{ numberOfLines: 1 }}
          >
            {`·${formatIdentityTitle(idEntry()).slice(0, 5)}`}
          </Text>
          <If when={isPseudoLast()}>
            <StatusBadge text="先死" tone="error" textClass="text-[9px] leading-[11px]" class="px-1 py-0" />
          </If>
        </Button>
        <If when={idx() > 0}>
          <Button
            accessibilityLabel={`左移 ${sinnerName(s().sinnerId)}`}
            onPress={() =>
              props.onChangeLoadouts(moveLoadoutOrder(props.loadouts(), s().sinnerId, -1))
            }
            class="px-0.5 rounded hover:bg-black/[0.08] dark:hover:bg-white/[0.12]"
          >
            <Text class="text-[10px] text-muted-foreground">‹</Text>
          </Button>
        </If>
        <If when={idx() < total - 1}>
          <Button
            accessibilityLabel={`右移 ${sinnerName(s().sinnerId)}`}
            onPress={() =>
              props.onChangeLoadouts(moveLoadoutOrder(props.loadouts(), s().sinnerId, 1))
            }
            class="px-0.5 rounded hover:bg-black/[0.08] dark:hover:bg-white/[0.12]"
          >
            <Text class="text-[10px] text-muted-foreground">›</Text>
          </Button>
        </If>
      </View>
    );
  };

  const renderRow = (list: typeof ROW_1_SINNERS) => (
    <View class="flex-row items-stretch gap-1.5">
      <Each of={[...list]} key={(s) => `sinner-tile-${s.id}`}>
        {(s) => (
          <SinnerTile
            sinnerId={s().id}
            nameZh={s().nameZh}
            accentHex={s().accentHex}
            loadout={() => bySinner(s().id)}
            compact={props.compact}
            selectedForSwap={() => swapSourceId() === s().id}
            onPickIdentity={props.onPickIdentity}
            onPickEgo={props.onPickEgo}
            onToggleDeploy={(sid) => {
              swapSourceId.set(null);
              props.onChangeLoadouts(toggleLoadoutDeploy(props.loadouts(), sid));
            }}
          />
        )}
      </Each>
    </View>
  );

  return (
    <View class="gap-2">
      {/* Header hint */}
      <View class="flex-row flex-wrap items-center justify-between gap-2">
        <View class="flex-row items-center gap-2">
          <Text class="text-[12px] font-semibold text-foreground">
            游戏内 6×2 编队面板
          </Text>
          <StatusBadge
            text={`已出战 ${deployed().length}/12`}
            tone={deployed().length > 0 ? "info" : "warn"}
            textClass="text-[10px] leading-[13px]"
          />
          <StatusBadge
            text={`首发 ${starters().length} · 替补 ${backups().length}`}
            tone="neutral"
            textClass="text-[10px] leading-[13px]"
          />
        </View>
        <Text class="text-[11px] text-muted-foreground">
          点卡面换人格 · 点 #N/后备 切换出战 · 点 Z/T/H/W/A 换 E.G.O
        </Text>
      </View>

      {/* 2 x 6 Sinner grid mirroring in-game layout */}
      <View class="gap-1.5">
        {renderRow(ROW_1_SINNERS)}
        {renderRow(ROW_2_SINNERS)}
      </View>

      {/* Deployment order strip with starter/backup split and click-to-swap */}
      <View class="px-2.5 py-2 rounded-[8px] border border-black/[0.06] dark:border-white/[0.08] bg-black/[0.02] dark:bg-white/[0.025] gap-1.5">
        <View class="flex-row flex-wrap items-center justify-between gap-2">
          <Text class="text-[11px] font-medium text-muted-foreground">
            {swapSourceId() !== null
              ? `已选「${sinnerName(swapSourceId()!)}」：点另一名罪人直接互换顺位`
              : "出战顺位（点两位罪人直接互换 · 蓝框首发 #1–#7 / 橙框替补 #8–#12）"}
          </Text>
          <View class="flex-row items-center gap-1">
            <If when={swapSourceId() !== null}>
              <ActionButton
                label="置顶为 #1"
                size="xs"
                variant="outline"
                onPress={() => {
                  const sid = swapSourceId();
                  if (sid !== null) {
                    props.onChangeLoadouts(pinLoadoutFirst(props.loadouts(), sid));
                  }
                  swapSourceId.set(null);
                }}
              />
              <ActionButton
                label="取消"
                size="xs"
                variant="ghost"
                onPress={() => swapSourceId.set(null)}
              />
            </If>
            <If when={deployed().length > 0}>
              <ActionButton
                label="清空出战"
                size="xs"
                variant="ghost"
                onPress={() => {
                  swapSourceId.set(null);
                  props.onChangeLoadouts(props.loadouts().map((s) => ({ ...s, order: 0 })));
                }}
              />
            </If>
          </View>
        </View>

        <If
          when={deployed().length > 0}
          else={
            <Text class="text-[11px] text-muted-foreground">
              尚未选择出战罪人，点击上方罪人卡片左下角「后备」加入编队（未出战罪人提供支援被动）。
            </Text>
          }
        >
          <View class="flex-row flex-wrap items-center gap-1.5">
            <Each of={starters()} key={(s) => `ord-st-${s.sinnerId}`}>
              {(s, idx) => renderOrderChip(s, idx, deployed().length, false)}
            </Each>
            <If when={backups().length > 0}>
              <View class="h-[18px] w-px bg-[#D97706]/50 mx-0.5" />
              <Text class="text-[10px] font-medium text-[#B45309] dark:text-[#FCD34D]">替补</Text>
              <Each of={backups()} key={(s) => `ord-bk-${s.sinnerId}`}>
                {(s, idx) =>
                  renderOrderChip(s, () => starters().length + idx(), deployed().length, true)
                }
              </Each>
            </If>
          </View>
        </If>

        {/* 7-Sin affinity distribution across deployed identities */}
        <If when={deployed().length > 0}>
          <View class="pt-1.5 border-t border-black/[0.05] dark:border-white/[0.06] flex-row flex-wrap items-center gap-2">
            <Text class="text-[10px] text-muted-foreground shrink-0">罪孽供给</Text>
            <View class="flex-row flex-wrap items-center gap-1.5">
              <Each of={[...SIN_KEYS]} key={(k) => `sin-${k}`}>
                {(sin) => {
                  const count = () => sinCounts()[sin()] ?? 0;
                  return (
                    <View
                      class={`flex-row items-center gap-1 px-1.5 py-0.5 rounded-[4px] ${
                        count() > 0 ? "" : "opacity-35"
                      }`}
                      style={{ backgroundColor: `${AFFINITY_COLORS[sin()]}1A` }}
                    >
                      <SafeImage
                        src={affinityIconUrl(sin())}
                        label={AFFINITY_LABELS[sin()]?.slice(0, 1) ?? "?"}
                        class="w-[12px] h-[12px] bg-transparent"
                        textClass="text-[8px] font-bold"
                        objectFit="contain"
                      />
                      <Text
                        class="text-[10px] leading-[12px] font-semibold"
                        style={{ color: AFFINITY_COLORS[sin()], fontVariant: ["tabular-nums"] }}
                      >
                        {String(count())}
                      </Text>
                    </View>
                  );
                }}
              </Each>
            </View>
          </View>
        </If>
      </View>

      {/* Strategy validation banner */}
      <If when={validation().errors.length > 0 || validation().warnings.length > 0}>
        <View
          class={`px-2.5 py-1.5 rounded-[7px] border gap-0.5 ${
            validation().errors.length > 0
              ? "bg-[#FDE8E8] dark:bg-[#3F1919] border-[#DC2626]/35"
              : "bg-[#FEF3C7] dark:bg-[#3A2B12] border-[#D97706]/35"
          }`}
        >
          <Each of={validation().errors} key={(e) => `err-${e}`}>
            {(msg) => (
              <Text class="text-[11px] leading-[15px] font-medium text-[#B91C1C] dark:text-[#FCA5A5]">
                {`✕ ${msg()}`}
              </Text>
            )}
          </Each>
          <Each of={validation().warnings} key={(w) => `warn-${w}`}>
            {(msg) => (
              <Text class="text-[11px] leading-[15px] text-[#9A5B13] dark:text-[#FCD34D]">
                {`⚠ ${msg()}`}
              </Text>
            )}
          </Each>
        </View>
      </If>
    </View>
  );
}
