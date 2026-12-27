import { createMotion, effect, signal, Text, View } from "nsh";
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
  formatEgoName,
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

function OrderPip(props: {
  sinnerId: number;
  nameZh: string;
  order: () => number;
  isStarter: () => boolean;
  onToggleDeploy: (sinnerId: number) => void;
}) {
  const motion = createMotion({ enter: "popIn", duration: 160, easing: "easeOut" });
  return (
    <Button
      testID={`sinner-order-toggle-${props.sinnerId}`}
      accessibilityLabel={`取消 ${props.nameZh} 出战（当前顺位 ${props.order()}）`}
      onPress={() => props.onToggleDeploy(props.sinnerId)}
      class="absolute top-[14px] left-[7px] h-[16px] min-w-[20px] px-1 rounded-[2px] items-center justify-center transition-transform duration-150 active:scale-90"
      style={{
        ...motion.style,
        backgroundColor: props.isStarter() ? "#B5302B" : "#9E6620",
        boxShadow: "0 1px 4px rgba(0, 0, 0, 0.45)",
      }}
    >
      <Text
        class="text-[9.5px] leading-[11px] font-bold text-[#F7F1E8]"
        style={{ fontVariant: ["tabular-nums"] }}
      >
        {`#${props.order()}`}
      </Text>
    </Button>
  );
}

function SinnerBadgeCard(props: {
  sinnerId: number;
  nameZh: string;
  loadout: () => SinnerLoadout;
  compact?: () => boolean;
  isSelected: () => boolean;
  selectedForSwap: () => boolean;
  onSelect: (sinnerId: number) => void;
  onToggleDeploy: (sinnerId: number) => void;
}) {
  const deployed = () => props.loadout().order > 0;
  const isStarter = () => props.loadout().order >= 1 && props.loadout().order <= 7;
  const order = () => props.loadout().order;
  const identity = () => getIdentity(props.loadout().identityId);
  const compact = () => Boolean(props.compact?.());

  return (
    <View
      testID={`sinner-card-${props.sinnerId}`}
      class={`relative flex-1 min-w-0 rounded-[4px] border overflow-hidden transition-colors ${
        props.selectedForSwap()
          ? "border-[#E6B2AE]"
          : props.isSelected()
            ? "border-[#D84942]"
            : deployed()
              ? "border-[#7E332D]"
              : "border-[#51443D]"
      }`}
      style={{
        backgroundColor: deployed() ? "#54221F" : "#352D29",
        backgroundImage: deployed()
          ? "linear-gradient(180deg, #642824 0%, #441B18 100%)"
          : "linear-gradient(180deg, #3D3430 0%, #2D2622 100%)",
        boxShadow: props.isSelected()
          ? "0 0 0 1px rgba(216, 73, 66, 0.55), 0 4px 12px rgba(20, 13, 10, 0.35)"
          : "0 2px 8px rgba(20, 13, 10, 0.25)",
      }}
    >
      {/* Wiki-style ID badge lanyard slot */}
      <View class="h-[11px] items-center justify-center shrink-0">
        <View
          class="w-[24px] h-[3.5px] rounded-full"
          style={{
            backgroundColor: deployed() ? "rgba(28, 12, 10, 0.62)" : "rgba(24, 19, 16, 0.62)",
          }}
        />
      </View>

      {/* Main clickable portrait body (selects sinner into detail bar below) */}
      <Button
        testID={`sinner-id-btn-${props.sinnerId}`}
        accessibilityLabel={`选中 ${props.nameZh}`}
        onPress={() => props.onSelect(props.sinnerId)}
        class="w-full px-[4px] pb-[5px] gap-[4px] transition-all duration-150 ease-out hover:opacity-95 active:scale-[0.97]"
      >
        {/* Clean portrait window (~80% visual weight, zero rainbow overlays) */}
        <View
          class={`relative w-full rounded-[2px] overflow-hidden ${
            compact() ? "h-[90px]" : "h-[116px]"
          }`}
          style={{ backgroundColor: "#28201C" }}
        >
          <View class={`absolute inset-0 ${deployed() ? "" : "opacity-50"}`}>
            <SafeImage
              src={identityImageUrl(props.loadout().identityId)}
              label={props.nameZh}
              class="w-full h-full bg-[#28201C]"
              textClass="text-[12px] font-semibold text-[#C7BCB0]/80"
            />
          </View>
        </View>

        {/* Minimal nameplate: short identity title + bold sinner name + 5 tiny E.G.O dots */}
        <View class="items-center px-0.5 gap-[1px]">
          <Text
            class={`text-[9.5px] leading-[12px] w-full text-center ${
              deployed() ? "text-[#E6C5BE]/90" : "text-[#B3A79B]/80"
            }`}
            style={{ numberOfLines: 1 }}
          >
            {formatIdentityTitle(identity())}
          </Text>
          <Text
            class={`text-[12px] leading-[15px] font-bold w-full text-center ${
              deployed() ? "text-[#F7EDE0]" : "text-[#CFC4B8]"
            }`}
            style={{ numberOfLines: 1 }}
          >
            {props.nameZh}
          </Text>
          <View class="pt-[2px] flex-row items-center justify-center gap-[3px]">
            <Each of={[...EGO_RANKS]} key={(r) => `${props.sinnerId}-dot-${r}`}>
              {(rank, idx) => {
                const hasEgo = () => Boolean(props.loadout().egos[idx()]);
                return (
                  <View
                    class="w-[4px] h-[4px] rounded-full"
                    style={{
                      backgroundColor: hasEgo()
                        ? EGO_RANK_COLOR[rank()]
                        : "rgba(240, 234, 225, 0.16)",
                      opacity: hasEgo() ? 0.9 : 1,
                    }}
                  />
                );
              }}
            </Each>
          </View>
        </View>
      </Button>

      {/* Single subtle deploy order pip (only shown when deployed) */}
      <If when={deployed()}>
        <OrderPip
          sinnerId={props.sinnerId}
          nameZh={props.nameZh}
          order={order}
          isStarter={isStarter}
          onToggleDeploy={props.onToggleDeploy}
        />
      </If>
    </View>
  );
}

function SelectedSinnerBar(props: {
  sinnerId: () => number;
  loadout: () => SinnerLoadout;
  totalDeployed: () => number;
  onPickIdentity: (sinnerId: number) => void;
  onPickEgo: (sinnerId: number, slotIdx: number, rank: EgoRank) => void;
  onToggleDeploy: (sinnerId: number) => void;
  onPinFirst: (sinnerId: number) => void;
  onMove: (sinnerId: number, delta: -1 | 1) => void;
}) {
  const sinner = () => CATALOG_SINNERS.find((s) => s.id === props.sinnerId());
  const identity = () => getIdentity(props.loadout().identityId);
  const deployed = () => props.loadout().order > 0;
  const order = () => props.loadout().order;
  const isStarter = () => order() >= 1 && order() <= 7;
  const rarityInfo = () => RARITY_BADGE[identity()?.rarity ?? 1] ?? RARITY_BADGE[1]!;
  const keywords = () => (identity()?.keywords ?? []).slice(0, 3);
  const barMotion = createMotion();
  let lastSinnerId = 0;
  effect(() => {
    const sid = props.sinnerId();
    if (lastSinnerId && sid !== lastSinnerId) {
      void barMotion.play("fadeIn", { duration: 150, easing: "easeOut" });
    }
    lastSinnerId = sid;
  });

  return (
    <View
      testID="selected-sinner-bar"
      style={barMotion.style}
      class="p-2.5 rounded-[4px] border border-border/80 bg-card flex-row flex-wrap items-center justify-between gap-2.5"
    >
      {/* Left: Selected identity summary + Pick button */}
      <View class="flex-row items-center gap-2.5 min-w-0 flex-1">
        <Button
          testID={`selected-pick-id-btn`}
          accessibilityLabel={`更换 ${sinner()?.nameZh ?? ""} 人格`}
          onPress={() => props.onPickIdentity(props.sinnerId())}
          class="relative w-[46px] h-[46px] rounded-[3px] overflow-hidden shrink-0 border border-[#7E332D] hover:opacity-90"
        >
          <SafeImage
            src={identityImageUrl(props.loadout().identityId)}
            label={sinner()?.nameZh ?? ""}
            class="w-full h-full bg-[#28201C]"
            textClass="text-[11px] font-semibold text-[#C7BCB0]"
          />
        </Button>

        <View class="min-w-0 flex-1 gap-0.5">
          <View class="flex-row items-center gap-1.5 min-w-0">
            <Text class="text-[12.5px] leading-[16px] font-bold text-foreground shrink-0">
              {`${String(props.sinnerId()).padStart(2, "0")} ${sinner()?.nameZh ?? ""}`}
            </Text>
            <SafeImage
              src={rarityIconUrl(identity()?.rarity ?? 1)}
              label={rarityInfo().label}
              class="h-[11px] w-[24px] bg-transparent shrink-0"
              textClass="text-[9px] font-bold text-[#E8B84B]"
              objectFit="contain"
            />
            <If when={keywords().length > 0}>
              <View class="flex-row items-center gap-0.5 shrink-0">
                <Each of={keywords()} key={(k) => `sel-kw-${k}`}>
                  {(kw) => (
                    <SafeImage
                      src={keywordIconUrl(kw())}
                      label={kw().slice(0, 1).toUpperCase()}
                      class="w-[14px] h-[14px] bg-transparent"
                      textClass="text-[8px] font-bold text-muted-foreground"
                      objectFit="contain"
                    />
                  )}
                </Each>
              </View>
            </If>
          </View>
          <Text class="text-[11px] leading-[14px] text-muted-foreground" style={{ numberOfLines: 1 }}>
            {formatIdentityTitle(identity())}
          </Text>
          <View class="flex-row flex-wrap items-center gap-1 pt-0.5">
            <ActionButton
              testID="selected-open-id-picker-btn"
              label="更换人格"
              size="xs"
              variant="secondary"
              onPress={() => props.onPickIdentity(props.sinnerId())}
            />
            <ActionButton
              testID="selected-toggle-deploy-btn"
              label={deployed() ? (isStarter() ? `首发 #${order()} · 下阵` : `替补 #${order()} · 下阵`) : "设为出战"}
              size="xs"
              variant={deployed() ? "outline" : "primary"}
              onPress={() => props.onToggleDeploy(props.sinnerId())}
            />
            <If when={deployed() && order() > 1}>
              <ActionButton
                label="‹"
                size="xs"
                variant="ghost"
                onPress={() => props.onMove(props.sinnerId(), -1)}
              />
            </If>
            <If when={deployed() && order() < props.totalDeployed()}>
              <ActionButton
                label="›"
                size="xs"
                variant="ghost"
                onPress={() => props.onMove(props.sinnerId(), 1)}
              />
            </If>
            <If when={deployed() && order() > 1}>
              <ActionButton
                label="置顶 #1"
                size="xs"
                variant="ghost"
                onPress={() => props.onPinFirst(props.sinnerId())}
              />
            </If>
          </View>
        </View>
      </View>

      {/* Right: 5 clean E.G.O slots for the selected sinner */}
      <View class="flex-row items-center gap-1.5 shrink-0">
        <Each of={[...EGO_RANKS]} key={(r) => `sel-ego-${props.sinnerId()}-${r}`}>
          {(rank, idx) => {
            const egoId = () => props.loadout().egos[idx()] ?? "";
            const egoEntry = () => (egoId() ? getEgo(egoId()) : undefined);
            const hasEgo = () => Boolean(egoId());
            return (
              <Button
                testID={`sinner-${props.sinnerId()}-ego-${idx()}`}
                accessibilityLabel={`${sinner()?.nameZh ?? ""} ${rank()} E.G.O：${formatEgoName(egoEntry())}`}
                onPress={() => props.onPickEgo(props.sinnerId(), idx(), rank())}
                class="w-[46px] gap-0.5 items-center hover:opacity-90"
              >
                <View
                  class="w-[46px] h-[34px] rounded-[3px] border overflow-hidden items-center justify-center"
                  style={{
                    backgroundColor: hasEgo() ? "#28201C" : "rgba(240, 234, 225, 0.04)",
                    borderColor: hasEgo() ? EGO_RANK_COLOR[rank()] : "rgba(240, 234, 225, 0.16)",
                  }}
                >
                  <If
                    when={hasEgo()}
                    else={
                      <SafeImage
                        src={egoRankIconUrl(rank())}
                        label={EGO_RANK_SHORT[rank()]}
                        class="w-[16px] h-[16px] bg-transparent opacity-65"
                        textClass="text-[9px] font-bold text-muted-foreground"
                        objectFit="contain"
                      />
                    }
                  >
                    <SafeImage
                      src={egoImageUrl(egoId())}
                      label={EGO_RANK_SHORT[rank()]}
                      class="w-full h-full bg-[#28201C]"
                      textClass="text-[9px] font-bold text-[#F0EAE1]"
                    />
                  </If>
                </View>
                <Text
                  class="text-[9px] leading-[11px] font-medium"
                  style={{ color: hasEgo() ? EGO_RANK_COLOR[rank()] : "#A99D91" }}
                >
                  {rank()}
                </Text>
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
  const selectedSinnerId = signal<number>(1);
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
    selectedSinnerId.set(sinnerId);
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
    const isSelected = () => swapSourceId() === s().sinnerId;
    const isPseudoLast = () =>
      props.strategyId() === "ryoshu_pseudo_solo" && idx() === total - 1 && total >= 2;
    return (
      <View
        class={`flex-row items-center gap-0.5 pl-1.5 pr-1 py-0.5 rounded-[3px] border ${
          isSelected()
            ? "bg-accent border-primary"
            : isBackup
              ? "bg-[#3F2E1A]/60 border-[#9E6620]/60"
              : "bg-card border-[#7E332D]/70"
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
            class={`text-[10px] font-bold ${isBackup ? "text-[#E7B570]" : "text-[#E6A09B]"}`}
            style={{ fontVariant: ["tabular-nums"] }}
          >
            {`#${s().order}`}
          </Text>
          <Text class="text-[11px] font-medium text-foreground">
            {sinnerName(s().sinnerId)}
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
            class="px-0.5 rounded hover:bg-foreground/[0.1]"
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
            class="px-0.5 rounded hover:bg-foreground/[0.1]"
          >
            <Text class="text-[10px] text-muted-foreground">›</Text>
          </Button>
        </If>
      </View>
    );
  };

  const renderRow = (list: typeof ROW_1_SINNERS) => (
    <View class="flex-row items-stretch gap-2">
      <Each of={[...list]} key={(s) => `sinner-tile-${s.id}`}>
        {(s) => (
          <SinnerBadgeCard
            sinnerId={s().id}
            nameZh={s().nameZh}
            loadout={() => bySinner(s().id)}
            compact={props.compact}
            isSelected={() => selectedSinnerId() === s().id}
            selectedForSwap={() => swapSourceId() === s().id}
            onSelect={(sid) => selectedSinnerId.set(sid)}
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
    <View class="gap-2.5">
      {/* Compact single-line header */}
      <View class="flex-row flex-wrap items-center justify-between gap-2">
        <View class="flex-row items-center gap-2">
          <Text class="text-[12.5px] font-semibold text-foreground">
            6×2 罪人编队
          </Text>
          <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
            {`出战 ${deployed().length}/12 · 首发 ${starters().length} · 替补 ${backups().length}`}
          </Text>
        </View>
        <Text class="text-[11px] text-muted-foreground">
          点工牌选中，在下方更换人格与 E.G.O
        </Text>
      </View>

      {/* Clean Wiki-style 6x2 crimson ID badge wall */}
      <View class="gap-2">
        {renderRow(ROW_1_SINNERS)}
        {renderRow(ROW_2_SINNERS)}
      </View>

      {/* Single focused inspector strip for the currently selected sinner */}
      <SelectedSinnerBar
        sinnerId={selectedSinnerId}
        loadout={() => bySinner(selectedSinnerId())}
        totalDeployed={() => deployed().length}
        onPickIdentity={props.onPickIdentity}
        onPickEgo={props.onPickEgo}
        onToggleDeploy={(sid) => {
          swapSourceId.set(null);
          props.onChangeLoadouts(toggleLoadoutDeploy(props.loadouts(), sid));
        }}
        onPinFirst={(sid) => {
          swapSourceId.set(null);
          props.onChangeLoadouts(pinLoadoutFirst(props.loadouts(), sid));
        }}
        onMove={(sid, delta) => {
          props.onChangeLoadouts(moveLoadoutOrder(props.loadouts(), sid, delta));
        }}
      />

      {/* Minimal deployment order & affinity strip */}
      <View class="px-2.5 py-2 rounded-[4px] border border-border/70 bg-muted/45 gap-1.5">
        <View class="flex-row flex-wrap items-center justify-between gap-2">
          <Text class="text-[11px] text-muted-foreground">
            {swapSourceId() !== null
              ? `已选「${sinnerName(swapSourceId()!)}」：点另一位罪人互换顺位`
              : "出战顺位（绯红首发 #1–#7 · 琥珀替补 #8–#12，点击两人互换）"}
          </Text>
          <View class="flex-row items-center gap-1">
            <If when={swapSourceId() !== null}>
              <ActionButton
                label="置顶 #1"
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
              尚未选择出战罪人，点选上方工牌后在操作条中点击「设为出战」。
            </Text>
          }
        >
          <View class="flex-row flex-wrap items-center gap-1.5">
            <Each of={starters()} key={(s) => `ord-st-${s.sinnerId}`}>
              {(s, idx) => renderOrderChip(s, idx, deployed().length, false)}
            </Each>
            <If when={backups().length > 0}>
              <View class="h-[16px] w-px bg-[#9E6620]/60 mx-0.5" />
              <Each of={backups()} key={(s) => `ord-bk-${s.sinnerId}`}>
                {(s, idx) =>
                  renderOrderChip(s, () => starters().length + idx(), deployed().length, true)
                }
              </Each>
            </If>
          </View>
        </If>

        {/* Compact 7-Sin affinity distribution */}
        <If when={deployed().length > 0}>
          <View class="pt-1 border-t border-border/50 flex-row flex-wrap items-center gap-2">
            <Text class="text-[10px] text-muted-foreground shrink-0">罪孽供给</Text>
            <View class="flex-row flex-wrap items-center gap-1.5">
              <Each of={[...SIN_KEYS]} key={(k) => `sin-${k}`}>
                {(sin) => {
                  const count = () => sinCounts()[sin()] ?? 0;
                  return (
                    <View
                      class={`flex-row items-center gap-1 px-1 py-0.5 rounded-[3px] ${
                        count() > 0 ? "" : "opacity-35"
                      }`}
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
          class={`px-2.5 py-1.5 rounded-[4px] border gap-0.5 ${
            validation().errors.length > 0
              ? "bg-[#4A201E] border-[#CF3E37]/50"
              : "bg-[#42301A] border-[#CE913A]/50"
          }`}
        >
          <Each of={validation().errors} key={(e) => `err-${e}`}>
            {(msg) => (
              <Text class="text-[11px] leading-[15px] font-medium text-[#FCA5A5]">
                {`✕ ${msg()}`}
              </Text>
            )}
          </Each>
          <Each of={validation().warnings} key={(w) => `warn-${w}`}>
            {(msg) => (
              <Text class="text-[11px] leading-[15px] text-[#FCD34D]">
                {`⚠ ${msg()}`}
              </Text>
            )}
          </Each>
        </View>
      </If>
    </View>
  );
}
