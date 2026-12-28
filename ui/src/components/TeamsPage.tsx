import { createMotion, Scroll, signal, Text, View, windowSize, type JSX } from "nsh";
import {
  Accordion,
  AccordionHeader,
  AccordionItem,
  AccordionPanel,
  AccordionTrigger,
  Button,
  Tab,
  Tabs,
} from "nsh/base";
import {
  formatIdentityTitle,
  getIdentity,
  getSinner,
  identityImageUrl,
  keywordIconUrl,
  type EgoRank,
} from "../catalog";
import {
  REWARD_PRIORITY_CHOICES,
  ROUTE_CHOICES,
  SHOP_STRATEGY_CHOICES,
  SKILL_REPLACEMENT_MODE_CHOICES,
  SYSTEM_LABELS,
  TEAM_PRESETS,
} from "../mockData";
import { MIRROR_ROUTES, OBSERVE_GIFTS } from "../presets.generated";
import {
  AUTO_P_ITEMS,
  BUILTIN_STRATEGIES,
  SKILL_BIAS_ITEMS,
  STRATEGY_BY_ID,
  defaultStrategyConfig,
} from "../strategies";
import {
  applyPresetToDraft,
  applyRotationPreset,
  closeTeamEditor,
  collectionCounts,
  collectionReady,
  dailyTeams,
  deleteTeamById,
  deletingTeamId,
  editingDraft,
  editingIsNew,
  editingTab,
  estimateTeamRestBonus,
  exportTeamsJson,
  formatElapsed,
  hardMirrorTeamId,
  importTeamsJson,
  loadoutMissing,
  missingSummaryText,
  moveRotationTeam,
  narrowTeamDetailOpen,
  openEditTeam,
  openNewTeam,
  orderedRotationTeams,
  persistTeamsRemote,
  pinRotationTeamFirst,
  presetPickerOpen,
  pushToast,
  rotateQueueOnce,
  rotationOverlaps,
  saveTeamDraft,
  selectTask,
  setDailyExpTeam,
  setDailyThreadTeam,
  setHardMirrorTeam,
  starlightBaseCost,
  starlightCost,
  teamChoices,
  teamFilter,
  teams,
  teamSelectMode,
  teamsSubView,
  toggleTeamRotation,
} from "../store";
import {
  cloneLoadouts,
  decodeTeamCode,
  encodeTeamCode,
  orderedSinnerKeys,
  toggleLoadoutDeploy,
} from "../teamCode";
import {
  SYSTEM_NAMES,
  type AutoPMode,
  type SkillBias,
  type SinnerLoadout,
  type StrategyId,
  type SystemName,
  type TeamEditorTab,
  type TeamPreset,
  type TeamPurpose,
  type TeamRecord,
  type TeamsSubView,
} from "../types";
import { LimbusPickerDialog, type LimbusPickerTarget } from "./LimbusPicker";
import { SinnerFormationGrid } from "./SinnerFormationGrid";
import {
  ActionButton,
  CenteredDialog,
  CompactNumberInput,
  FieldInput,
  GROUP_CARD_CLASS,
  MiniSwitch,
  ROW_DIVIDER_CLASS,
  SafeImage,
  SectionBlock,
  SegmentedPills,
  SelectBox,
  StatusBadge,
  SwitchRow,
} from "./ui";

const WIDE_SPLIT_WIDTH = 960;

const PURPOSE_LABELS: Record<TeamPurpose, string> = {
  mirror: "镜牢",
  luxcavation: "资源本",
  general: "通用",
};

const PURPOSE_DOT: Record<TeamPurpose, string> = {
  mirror: "bg-primary",
  luxcavation: "bg-[#15803D] dark:bg-[#4ADE80]",
  general: "bg-[#B45309] dark:bg-[#FBBF24]",
};

const DIFF_ITEMS = [
  { value: "all", label: "不限" },
  { value: "normal", label: "普通" },
  { value: "hard", label: "困难" },
];

const SYSTEM_ITEMS = SYSTEM_NAMES.map((s) => ({ value: s, title: SYSTEM_LABELS[s] }));
const STRATEGY_ITEMS = BUILTIN_STRATEGIES.map((s) => ({ value: s.id, title: s.name }));
const SKILL_REPLACE_ITEMS = SKILL_REPLACEMENT_MODE_CHOICES.map((c) => ({
  value: c.value,
  title: c.label,
}));
const SKILL_REPLACE_TARGET_ITEMS = [
  { value: "0", title: "第 1 顺位" },
  { value: "1", title: "前 3 顺位" },
  { value: "2", title: "前 7 顺位" },
  { value: "3", title: "全部出战" },
];
const WEEKDAY_LABELS = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"] as const;
const EXP_SLOTS: readonly { key: "slash" | "pierce" | "blunt" | "all"; label: string }[] = [
  { key: "slash", label: "斩击（一/二）" },
  { key: "pierce", label: "突刺（三/四）" },
  { key: "blunt", label: "打击（五/六）" },
  { key: "all", label: "全属性（周日）" },
];
const PRESET_TIER_ITEMS = [
  { value: "all", label: "全部" },
  { value: "S", label: "S" },
  { value: "A", label: "A" },
  { value: "B", label: "B" },
  { value: "DAILY", label: "日常" },
];

const TIER_TONE: Record<string, "ok" | "info" | "warn" | "neutral"> = {
  S: "ok",
  A: "info",
  B: "warn",
  DAILY: "neutral",
};

const ROUTE_BY_ID = Object.fromEntries(MIRROR_ROUTES.map((r) => [r.routeId, r]));

const EDITOR_TABS: readonly { id: TeamEditorTab; label: string }[] = [
  { id: "basic", label: "阵容卡面" },
  { id: "combat", label: "战斗策略" },
  { id: "route", label: "路线商店" },
  { id: "opening", label: "开局准备" },
];

const STARLIGHT_NODES = [
  "1 · 起始之星 (10)",
  "2 · 层积星云 (10)",
  "3 · 星际旅行 (20)",
  "4 · 倾落的流星雨 (20)",
  "5 · 双星商店 (30)",
  "6 · 卫星商店 (30)",
  "7 · 星云的宠爱 (40)",
  "8 · 星芒的引导 (40)",
  "9 · 偶然的彗星 (50)",
  "10 · 全面的可能性 (60)",
];

const pickerTarget = signal<LimbusPickerTarget | null>(null);
const pickerSelectedId = signal("");
const pickerRankSel = signal<"all" | EgoRank>("all");
const slotsAccordionOpen = signal<string[]>([]);

function openIdentityPicker(sinnerId: number): void {
  const loadout = editingDraft()?.loadouts.find((s) => s.sinnerId === sinnerId);
  pickerSelectedId.set(loadout?.identityId ?? "");
  pickerTarget.set({ mode: "identity", sinnerId });
}

function openEgoPicker(sinnerId: number, slotIdx: number, rank: EgoRank): void {
  const loadout = editingDraft()?.loadouts.find((s) => s.sinnerId === sinnerId);
  pickerRankSel.set(rank);
  pickerSelectedId.set(loadout?.egos[slotIdx] ?? "");
  pickerTarget.set({ mode: "ego", sinnerId, slotIdx, rank });
}

function updateDraft(patch: (cur: TeamRecord) => TeamRecord): void {
  const cur = editingDraft();
  if (!cur) return;
  editingDraft.set(patch(cur));
}

function updateDraftLoadouts(nextLoadouts: SinnerLoadout[]): void {
  updateDraft((cur) => {
    const fb = orderedSinnerKeys(nextLoadouts);
    return {
      ...cur,
      loadouts: nextLoadouts,
      frontSinners: fb.front,
      backSinners: fb.back,
    };
  });
}

function applyStrategyPreset(strategyId: StrategyId): void {
  const preset = defaultStrategyConfig(strategyId);
  updateDraft((cur) => ({
    ...cur,
    strategy: preset,
    mirror: {
      ...cur.mirror,
      useDamageP: preset.autoPMode === "damage",
      prioritizeSkill3: preset.skillBias === "prioritize_s3",
      avoidSkill3: preset.skillBias === "avoid_s3",
      defenseStrategy:
        strategyId === "ryoshu_pseudo_solo"
          ? "ryoshuSolo"
          : strategyId === "first_turn_defense" ||
              strategyId === "opening_defense_split" ||
              strategyId === "all_defense"
            ? "firstTurn"
            : "none",
    },
  }));
}

function copyTextSafe(text: string, okLabel: string): void {
  if (!text) {
    pushToast("没有可复制的内容", "warn");
    return;
  }
  const clip = (globalThis as { navigator?: { clipboard?: { writeText?: (s: string) => Promise<void> } } })
    .navigator?.clipboard;
  if (clip && typeof clip.writeText === "function") {
    void clip
      .writeText(text)
      .then(() => pushToast(okLabel, "ok"))
      .catch(() => pushToast("当前环境不支持剪贴板写入，请手动选中复制", "warn"));
    return;
  }
  pushToast("当前环境不支持剪贴板写入，请手动选中复制", "warn");
}

function DeployedPortraitStrip(props: {
  loadouts: readonly SinnerLoadout[];
  limit?: number;
  featuredLead?: boolean;
}) {
  const limit = props.limit ?? 7;
  const deployed = () =>
    props.loadouts
      .filter((s) => s.order > 0)
      .sort((a, b) => a.order - b.order);
  const lead = () => (props.featuredLead ? deployed()[0] : undefined);
  const rest = () => (props.featuredLead ? deployed().slice(1, limit) : deployed().slice(0, limit));
  const shownCount = () => (props.featuredLead ? Math.min(deployed().length, limit) : Math.min(deployed().length, limit));
  const extra = () => Math.max(0, deployed().length - shownCount());

  return (
    <View class="flex-row items-center gap-1.5 flex-wrap">
      <If when={lead() !== undefined}>
        <View class="relative w-[46px] h-[46px] rounded-[7px] border border-primary/50 overflow-hidden bg-[#181E27] shrink-0">
          <SafeImage
            src={identityImageUrl(lead()!.identityId)}
            label={getSinner(lead()!.sinnerId)?.nameZh ?? String(lead()!.sinnerId)}
            class="w-full h-full bg-[#1F2733]"
            textClass="text-[11px] font-bold text-white/90"
          />
          <View
            class="absolute left-0 top-0 px-1 rounded-br-[4px]"
            style={{ backgroundColor: "rgba(0, 103, 192, 0.92)" }}
          >
            <Text class="text-[8px] leading-[11px] font-bold text-white">#1</Text>
          </View>
        </View>
      </If>
      <View class="flex-row items-center gap-1 flex-wrap flex-1 min-w-0">
        <Each of={rest()} key={(s) => `mini-${s.sinnerId}`}>
          {(s) => (
            <View
              class={`relative w-[32px] h-[32px] rounded-[5px] border overflow-hidden bg-[#181E27] ${
                s().order <= 7 ? "border-border" : "border-[#D97706]/50"
              }`}
            >
              <SafeImage
                src={identityImageUrl(s().identityId)}
                label={getSinner(s().sinnerId)?.nameZh ?? String(s().sinnerId)}
                class="w-full h-full bg-[#1F2733]"
                textClass="text-[9px] text-white/80"
              />
              <View
                class="absolute left-0 top-0 px-[3px] rounded-br-[3px]"
                style={{
                  backgroundColor:
                    s().order <= 7 ? "rgba(0, 103, 192, 0.88)" : "rgba(217, 119, 6, 0.9)",
                }}
              >
                <Text class="text-[8px] leading-[10px] font-bold text-white">{String(s().order)}</Text>
              </View>
            </View>
          )}
        </Each>
        <If when={extra() > 0}>
          <View class="h-[32px] px-1.5 rounded-[5px] bg-foreground/[0.08] items-center justify-center">
            <Text class="text-[10px] font-semibold text-muted-foreground">{`+${extra()}`}</Text>
          </View>
        </If>
      </View>
    </View>
  );
}

function PresetPickerDialog() {
  const chosenPresetId = signal(TEAM_PRESETS[0]?.id ?? "");
  const tierFilter = signal<"all" | "S" | "A" | "B" | "DAILY">("all");
  const ownedFilter = signal<"all" | "owned">("all");
  const missingFor = (preset: TeamPreset) => loadoutMissing(preset.loadouts);
  const missingCount = (preset: TeamPreset) => missingFor(preset).total;
  const visiblePresets = () => {
    const f = tierFilter();
    const ownedOnly = collectionReady() && ownedFilter() === "owned";
    return TEAM_PRESETS.filter(
      (p) => (f === "all" || p.tier === f) && (!ownedOnly || missingCount(p) === 0),
    );
  };
  const selectedPreset = () => TEAM_PRESETS.find((p) => p.id === chosenPresetId()) ?? null;
  const freeSlot = () => {
    const used = new Set(teams().map((t) => t.number));
    for (let i = 1; i <= 40; i++) {
      if (!used.has(i)) return i;
    }
    return 1;
  };
  const apply = () => {
    const preset = selectedPreset();
    if (!preset) return;
    const slot = freeSlot();
    presetPickerOpen.set(false);
    teamsSubView.set("roster");
    openNewTeam(slot);
    editingDraft.set(applyPresetToDraft(preset, slot));
    pushToast(`已载入预设：${preset.name}`, "info");
  };

  const winW = () => windowSize().width || 680;
  const winH = () => windowSize().height || 476;
  const dlgW = () => Math.min(760, Math.max(440, Math.round(winW() * 0.92)));
  const listMaxH = () => Math.max(150, Math.round(winH() * 0.88 - 175));

  return (
    <CenteredDialog
      testID="preset-picker-dialog"
      open={presetPickerOpen()}
      accessibilityLabel="从预设新建"
      onOpenChange={(e) => {
        if (!e.open) presetPickerOpen.set(false);
      }}
      style={{ width: dlgW() }}
    >
      <View class="px-4 py-3.5 gap-2.5 flex-col min-h-0">
        <View class="flex-row flex-wrap items-start justify-between gap-2">
          <View class="gap-0.5 flex-1 min-w-[200px]">
            <Text class="text-[16px] leading-[22px] font-semibold text-foreground">
              {`从内置预设新建（共 ${visiblePresets().length} 套）`}
            </Text>
            <Text class="text-[12px] leading-[16px] text-muted-foreground">
              {`将填入空编队位 #${String(freeSlot()).padStart(2, "0")}，自动载入路线、商店、星光、换技与观测配置。`}
            </Text>
          </View>
          <View class="flex-row flex-wrap items-center gap-1.5">
            <SegmentedPills
              items={PRESET_TIER_ITEMS}
              value={tierFilter()}
              onChange={(v) => {
                const next = v as "all" | "S" | "A" | "B" | "DAILY";
                tierFilter.set(next);
                const list = visiblePresets();
                if (list.length > 0 && !list.some((p) => p.id === chosenPresetId())) {
                  chosenPresetId.set(list[0]!.id);
                }
              }}
            />
            <If when={collectionReady()}>
              <SegmentedPills
                items={[
                  { value: "all", label: "全部预设" },
                  { value: "owned", label: "仅可组建" },
                ]}
                value={ownedFilter()}
                onChange={(v) => {
                  ownedFilter.set(v as "all" | "owned");
                  const list = visiblePresets();
                  if (list.length > 0 && !list.some((p) => p.id === chosenPresetId())) {
                    chosenPresetId.set(list[0]!.id);
                  }
                }}
              />
            </If>
          </View>
        </View>
        <Scroll style={{ maxHeight: listMaxH() }} contentClass="flex-row flex-wrap gap-2 pr-1">
          <Each of={visiblePresets()} key={(p) => p.id}>
            {(preset) => {
              const selected = () => chosenPresetId() === preset().id;
              const stratDef = () => STRATEGY_BY_ID[preset().strategyId];
              const routeName = () => ROUTE_BY_ID[preset().routeId ?? "default"]?.nameZh ?? "默认路线";
              return (
                <Button
                  testID={`preset-card-${preset().id}`}
                  accessibilityLabel={preset().name}
                  onPress={() => chosenPresetId.set(preset().id)}
                  class={`w-[48.5%] p-2.5 rounded-[8px] border items-start gap-1.5 ${
                    selected()
                      ? "bg-accent border-primary"
                      : "bg-card border-border hover:bg-foreground/[0.04]"
                  }`}
                >
                  <View class="w-full flex-row items-center justify-between gap-1">
                    <View class="flex-row items-center gap-1 flex-1 min-w-0">
                      <If when={Boolean(preset().tier)}>
                        <StatusBadge
                          text={preset().tier === "DAILY" ? "日常" : preset().tier!}
                          tone={TIER_TONE[preset().tier!] ?? "neutral"}
                          textClass="text-[9px] leading-[12px]"
                        />
                      </If>
                      <Text
                        class="text-[12px] leading-[16px] font-semibold text-foreground flex-1"
                        style={{ numberOfLines: 1 }}
                      >
                        {preset().name}
                      </Text>
                    </View>
                    <StatusBadge
                      text={stratDef().shortLabel}
                      tone={stratDef().badgeTone}
                      textClass="text-[9px] leading-[12px]"
                    />
                  </View>
                  <If when={Boolean(preset().loadouts)}>
                    <DeployedPortraitStrip loadouts={preset().loadouts!} limit={6} featuredLead />
                  </If>
                  <Text
                    class="text-[11px] leading-[14px] text-muted-foreground text-left"
                    style={{ numberOfLines: 2 }}
                  >
                    {preset().description}
                  </Text>
                  <View class="w-full flex-row flex-wrap items-center gap-1 pt-0.5">
                    <If when={collectionReady()}>
                      <StatusBadge
                        text={missingCount(preset()) === 0 ? "可组建" : `缺 ${missingCount(preset())}`}
                        tone={missingCount(preset()) === 0 ? "ok" : "warn"}
                        textClass="text-[9px] leading-[12px]"
                      />
                    </If>
                    <If when={Boolean(preset().timeHint)}>
                      <StatusBadge text={preset().timeHint!} tone="neutral" textClass="text-[9px] leading-[12px]" />
                    </If>
                    <If when={preset().floorCount === 15}>
                      <StatusBadge text="15层" tone="warn" textClass="text-[9px] leading-[12px]" />
                    </If>
                    <If when={preset().purpose === "mirror"}>
                      <Text class="text-[10px] leading-[13px] text-muted-foreground" style={{ numberOfLines: 1 }}>
                        {routeName()}
                      </Text>
                    </If>
                  </View>
                </Button>
              );
            }}
          </Each>
        </Scroll>
        <If when={Boolean(selectedPreset()?.requirements)}>
          <View class="px-3 py-2 rounded-[7px] bg-muted/60 border border-border/80">
            <Text class="text-[11px] leading-[15px] text-muted-foreground">
              {`配队要求：${selectedPreset()!.requirements!}`}
            </Text>
          </View>
        </If>
        <If when={collectionReady() && selectedPreset() !== null}>
          <View class="px-3 py-2 rounded-[7px] bg-muted/60 border border-border/80">
            <Text
              class="text-[11px] leading-[15px]"
              style={{ color: missingCount(selectedPreset()!) === 0 ? "#16A34A" : "#B45309" }}
            >
              {missingCount(selectedPreset()!) === 0
                ? "已拥有收藏齐全，可直接组建。"
                : `缺少（${missingCount(selectedPreset()!)}）：${missingSummaryText(missingFor(selectedPreset()!))}`}
            </Text>
          </View>
        </If>
        <View class="flex-row justify-end gap-2 pt-2 border-t border-border/80">
          <ActionButton label="取消" variant="secondary" onPress={() => presetPickerOpen.set(false)} />
          <ActionButton testID="preset-apply-btn" label="使用并编辑" variant="primary" onPress={apply} />
        </View>
      </View>
    </CenteredDialog>
  );
}

function StrategyConfigCard() {
  const draft = () => editingDraft();
  if (!draft()) return null;
  const strat = () => draft()!.strategy;
  const def = () => STRATEGY_BY_ID[strat().strategyId];

  return (
    <View class={GROUP_CARD_CLASS}>
      <View class="px-3.5 py-2.5 gap-2">
        <View class="flex-row flex-wrap items-center justify-between gap-2">
          <View class="flex-row items-center gap-2">
            <Text class="text-[13px] font-semibold text-foreground">内置战斗策略</Text>
            <StatusBadge
              text={def().shortLabel}
              tone={def().badgeTone}
              textClass="text-[10px] leading-[13px]"
            />
          </View>
          <SelectBox
            testID="strategy-select"
            accessibilityLabel="内置战斗策略"
            items={STRATEGY_ITEMS}
            value={strat().strategyId}
            triggerClass="w-[186px]"
            onChange={(v) => applyStrategyPreset(v as StrategyId)}
          />
        </View>
        <Text class="text-[11px] leading-[15px] text-muted-foreground">
          {`${def().description} 适用：${def().recommendedFor}`}
        </Text>
        <If when={Boolean(def().caution)}>
          <Text class="text-[11px] leading-[15px] text-[#9A5B13] dark:text-[#FCD34D]">
            {`说明：${def().caution}`}
          </Text>
        </If>
      </View>

      <View class={`flex-row flex-wrap items-center justify-between gap-2 px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
        <View class="flex-row items-center gap-2">
          <Text class="text-[12px] text-muted-foreground">自动 P</Text>
          <SegmentedPills
            items={AUTO_P_ITEMS}
            value={strat().autoPMode}
            onChange={(v) =>
              updateDraft((c) => ({
                ...c,
                strategy: { ...c.strategy, autoPMode: v as AutoPMode },
                mirror: { ...c.mirror, useDamageP: v === "damage" },
              }))
            }
          />
        </View>
        <View class="flex-row items-center gap-2">
          <Text class="text-[12px] text-muted-foreground">链战倾向</Text>
          <SegmentedPills
            items={SKILL_BIAS_ITEMS}
            value={strat().skillBias}
            onChange={(v) =>
              updateDraft((c) => ({
                ...c,
                strategy: { ...c.strategy, skillBias: v as SkillBias },
                mirror: {
                  ...c.mirror,
                  prioritizeSkill3: v === "prioritize_s3",
                  avoidSkill3: v === "avoid_s3",
                },
              }))
            }
          />
        </View>
      </View>

      <If when={strat().strategyId === "opening_defense_split"}>
        <View class={`flex-row flex-wrap items-center justify-between gap-3 px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
          <View class="flex-row items-center gap-2">
            <Text class="text-[12px] text-foreground">普通战守备回合</Text>
            <View class="w-[82px]">
              <CompactNumberInput
                accessibilityLabel="普通战守备回合"
                value={String(strat().normalDefenseTurns)}
                min={0}
                max={10}
                onChange={(v) =>
                  updateDraft((c) => ({
                    ...c,
                    strategy: { ...c.strategy, normalDefenseTurns: Math.max(0, Number(v) || 0) },
                  }))
                }
              />
            </View>
          </View>
          <View class="flex-row items-center gap-2">
            <Text class="text-[12px] text-foreground">集中战守备回合</Text>
            <View class="w-[82px]">
              <CompactNumberInput
                accessibilityLabel="集中战守备回合"
                value={String(strat().focusedDefenseTurns)}
                min={0}
                max={10}
                onChange={(v) =>
                  updateDraft((c) => ({
                    ...c,
                    strategy: { ...c.strategy, focusedDefenseTurns: Math.max(0, Number(v) || 0) },
                  }))
                }
              />
            </View>
          </View>
        </View>
      </If>

      <If when={strat().strategyId === "ryoshu_pseudo_solo"}>
        <View class={`flex-row flex-wrap items-center justify-between gap-3 px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
          <Text class="text-[12px] text-foreground">识别失败时兜底守备回合数</Text>
          <View class="w-[88px]">
            <CompactNumberInput
              accessibilityLabel="兜底守备回合数"
              value={String(strat().soloFallbackTurns)}
              min={1}
              max={11}
              onChange={(v) =>
                updateDraft((c) => ({
                  ...c,
                  strategy: { ...c.strategy, soloFallbackTurns: Math.max(1, Number(v) || 5) },
                }))
              }
            />
          </View>
        </View>
      </If>

      <View class={`flex-row flex-wrap items-center justify-between gap-3 px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
        <View class="flex-row items-center gap-2">
          <MiniSwitch
            label="避开未知事件"
            checked={strat().avoidUnknownEvents}
            onChange={(v) =>
              updateDraft((c) => ({ ...c, strategy: { ...c.strategy, avoidUnknownEvents: v } }))
            }
          />
          <Text class="text-[12px] text-foreground">镜牢事件避开 ???（防诅咒饰品）</Text>
        </View>
        <SegmentedPills
          items={[
            { value: "1", label: "全灭1次重开" },
            { value: "5", label: "常规(5次)" },
          ]}
          value={String(strat().defeatLimit)}
          onChange={(v) =>
            updateDraft((c) => ({
              ...c,
              strategy: { ...c.strategy, defeatLimit: v === "1" ? 1 : 5 },
            }))
          }
        />
      </View>
    </View>
  );
}

function SlotGridSection() {
  const slots = Array.from({ length: 40 }, (_, i) => i + 1);
  return (
    <Accordion value={slotsAccordionOpen()} onChange={(e) => slotsAccordionOpen.set(e.value)}>
      <AccordionItem value="slots" class={GROUP_CARD_CLASS}>
        <AccordionHeader level={3}>
          <AccordionTrigger class="w-full min-h-[34px] px-3 py-1 bg-transparent hover:bg-foreground/[0.04] flex-row items-center justify-between">
            <Text class="text-[12px] font-medium text-muted-foreground">
              {`游戏内编队位 1–40（已配 ${teams().length}/40）`}
            </Text>
            <Text
              class={`text-[11px] text-muted-foreground transition-transform duration-150 ease-out ${
                slotsAccordionOpen().includes("slots") ? "rotate-90" : "rotate-0"
              }`}
            >
              ▸
            </Text>
          </AccordionTrigger>
        </AccordionHeader>
        <AccordionPanel reveal>
          <View class={`p-2.5 gap-2 ${ROW_DIVIDER_CLASS}`}>
            <Text class="text-[10px] leading-[14px] text-muted-foreground">
              游戏内队名须保持默认「编队#N」或右上角切换「按序号」；点击空位新建，点击已用格打开编辑。
            </Text>
            <View class="flex-row flex-wrap gap-1">
              <Each of={slots} key={(n) => `slot-${n}`}>
                {(num) => {
                  const found = () => teams().find((t) => t.number === num());
                  const isActive = () => found() && editingDraft()?.id === found()!.id;
                  return (
                    <Button
                      testID={`slot-${num()}`}
                      accessibilityLabel={found() ? `编队 ${num()} ${found()!.name}` : `空编队位 ${num()}`}
                      onPress={() => (found() ? openEditTeam(found()!) : openNewTeam(num()))}
                      class={`w-[11.5%] min-w-[46px] px-1 py-1 rounded-[5px] border items-start gap-0.5 ${
                        isActive()
                          ? "bg-accent border-primary"
                          : found()
                            ? "bg-card border-primary/35 hover:bg-accent/40"
                            : "bg-card/55 border-border/75 hover:bg-card/90"
                      }`}
                    >
                      <View class="w-full flex-row items-center justify-between">
                        <Text
                          class="text-[9px] leading-[11px] font-semibold text-muted-foreground"
                          style={{ fontVariant: ["tabular-nums"] }}
                        >
                          {`#${String(num()).padStart(2, "0")}`}
                        </Text>
                        <If when={Boolean(found())}>
                          <View class={`size-1.5 rounded-full ${PURPOSE_DOT[found()!.purpose]}`} />
                        </If>
                      </View>
                      <Text
                        class={`text-[9px] leading-[11px] ${found() ? "text-foreground" : "text-muted-foreground/55"}`}
                        style={{ numberOfLines: 1 }}
                      >
                        {found() ? found()!.name : "空"}
                      </Text>
                    </Button>
                  );
                }}
              </Each>
            </View>
          </View>
        </AccordionPanel>
      </AccordionItem>
    </Accordion>
  );
}

function TeamDetailEditor(props: { wide: () => boolean }) {
  const jsonText = signal("");
  const jsonScope = signal<"single" | "all">("single");
  const jsonStatus = signal("");
  const codeStatus = signal("");

  const draft = () => editingDraft();
  const activeRoute = () => {
    const d = draft();
    if (!d) return ROUTE_BY_ID.default;
    return ROUTE_BY_ID[d.mirror.routeId] ?? ROUTE_BY_ID.default;
  };
  const visibleTabs = () =>
    draft()?.purpose === "mirror" ? EDITOR_TABS : [EDITOR_TABS[0]!];

  const ignoreShopFloorIndexes = () => {
    const count = draft()?.mirror.floorCount === 15 ? 15 : 5;
    return Array.from({ length: count }, (_, i) => i);
  };

  const handleDecodeCode = () => {
    const cur = draft();
    if (!cur) return;
    try {
      const res = decodeTeamCode(cur.code);
      updateDraft((c) => {
        const fb = orderedSinnerKeys(res.loadouts);
        return {
          ...c,
          loadouts: res.loadouts,
          frontSinners: fb.front,
          backSinners: fb.back,
          source: "code",
        };
      });
      if (res.warnings.length > 0) {
        const msg = `已解析 ${res.deployedCount} 人（${res.warnings[0]}）`;
        codeStatus.set(msg);
        pushToast(msg, "warn");
      } else {
        const msg = `已解析 ${res.deployedCount} 名出战罪人`;
        codeStatus.set(msg);
        pushToast(`已解析编队码：${msg}`, "ok");
      }
    } catch (e) {
      const msg = e instanceof Error ? e.message : "编队码解析失败";
      codeStatus.set(msg);
      pushToast(msg, "error");
    }
  };

  const handleGenerateCode = () => {
    const cur = draft();
    if (!cur) return;
    try {
      const generated = encodeTeamCode(cur.loadouts);
      updateDraft((c) => ({ ...c, code: generated, source: "code" }));
      const msg = `已生成编队码（${generated.length} 字符）`;
      codeStatus.set(msg);
      pushToast(msg, "ok");
    } catch (e) {
      const msg = e instanceof Error ? e.message : "生成编队码失败";
      codeStatus.set(msg);
      pushToast(msg, "error");
    }
  };

  return (
    <If
      when={draft() !== null}
      else={
        <View class="flex-1 items-center justify-center p-6 gap-2">
          <Text class="text-[14px] font-medium text-foreground">从左侧选择一支队伍，或新建编队</Text>
          <Text class="text-[12px] text-muted-foreground">可直接查看 6×2 人格卡面、顺位与镜牢策略</Text>
          <View class="flex-row gap-2 pt-1">
            <ActionButton label="从预设新建" variant="secondary" onPress={() => presetPickerOpen.set(true)} />
            <ActionButton label="+ 新建队伍" variant="primary" onPress={() => openNewTeam()} />
          </View>
        </View>
      }
    >
      <View class="flex-1 min-h-0 flex-col">
        {/* Sticky editor header */}
        <View class="px-3.5 py-2 border-b border-border/80 bg-card/55 flex-row flex-wrap items-center justify-between gap-2 shrink-0">
          <View class="flex-row items-center gap-2 min-w-0 flex-1">
            <If when={!props.wide()}>
              <ActionButton
                testID="back-to-teams-btn"
                label="‹ 列表"
                size="xs"
                variant="ghost"
                onPress={() => {
                  pickerTarget.set(null);
                  narrowTeamDetailOpen.set(false);
                }}
              />
            </If>
            <Text
              class="text-[14px] leading-[20px] font-semibold text-foreground"
              style={{ numberOfLines: 1 }}
            >
              {`${editingIsNew() ? "新建" : "编辑"}编队 #${String(draft()!.number).padStart(2, "0")}`}
            </Text>
            <StatusBadge text={PURPOSE_LABELS[draft()!.purpose]} tone="info" textClass="text-[10px] leading-[13px]" />
            <StatusBadge
              text={STRATEGY_BY_ID[draft()!.strategy.strategyId].shortLabel}
              tone={STRATEGY_BY_ID[draft()!.strategy.strategyId].badgeTone}
              textClass="text-[10px] leading-[13px]"
            />
          </View>
          <View class="flex-row items-center gap-2 shrink-0">
            <If when={draft()!.purpose === "mirror"}>
              <View class="flex-row items-center gap-1.5">
                <MiniSwitch
                  label="加入镜牢轮换"
                  checked={draft()!.enabledInRotation}
                  onChange={(c) => updateDraft((cur) => ({ ...cur, enabledInRotation: c }))}
                />
                <Text class="text-[11px] text-muted-foreground">轮换</Text>
              </View>
            </If>
            <If when={!editingIsNew()}>
              <ActionButton
                label="删除"
                size="xs"
                variant="ghost"
                textClass="text-destructive"
                onPress={() => deletingTeamId.set(draft()!.id)}
              />
            </If>
            <ActionButton
              testID="save-team-btn"
              label="保存编队"
              size="xs"
              variant="primary"
              onPress={saveTeamDraft}
            />
          </View>
        </View>

        {/* Sub-tabs (only for Mirror teams) */}
        <If when={visibleTabs().length > 1}>
          <View class="px-3.5 py-2 border-b border-border/70 shrink-0">
            <Tabs
              orientation="horizontal"
              indicatorClass="inset-y-[2px] rounded-[5px] bg-card border border-border"
              class="flex-row flex-wrap items-center p-0.5 rounded-[7px] bg-muted border border-border/60 gap-0.5 self-start"
              accessibilityLabel="编队编辑分组"
            >
              <Each of={[...visibleTabs()]} key={(t) => t.id}>
                {(tab) => {
                  const active = () => editingTab() === tab().id;
                  return (
                    <Tab
                      selected={active()}
                      onPress={() => editingTab.set(tab().id)}
                      class="h-[26px] px-2.5 rounded-[5px] border border-transparent items-center justify-center bg-transparent hover:bg-card/35 transition-colors duration-150"
                    >
                      <Text
                        class={`text-[12px] leading-[16px] font-medium ${
                          active() ? "text-foreground" : "text-muted-foreground"
                        }`}
                      >
                        {tab().label}
                      </Text>
                    </Tab>
                  );
                }}
              </Each>
            </Tabs>
          </View>
        </If>

        <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3 pb-6">
          {/* 阵容卡面：元数据 + 6x2 人格卡面面板 + 分享码 */}
          <If when={editingTab() === "basic"}>
            <View class="gap-3">
              <View class="flex-row flex-wrap items-end gap-2">
                <View class="flex-1 min-w-[160px] gap-1">
                  <Text class="text-[11px] text-muted-foreground">队伍名称</Text>
                  <FieldInput
                    accessibilityLabel="队伍名称"
                    value={draft()!.name}
                    onChange={(v) => updateDraft((c) => ({ ...c, name: v }))}
                  />
                </View>
                <View class="w-[104px] gap-1">
                  <Text class="text-[11px] text-muted-foreground">饰品体系</Text>
                  <SelectBox
                    accessibilityLabel="饰品体系"
                    items={SYSTEM_ITEMS}
                    value={draft()!.system}
                    onChange={(v) => updateDraft((c) => ({ ...c, system: v as SystemName }))}
                  />
                </View>
                <View class="gap-1">
                  <Text class="text-[11px] text-muted-foreground">用途</Text>
                  <SegmentedPills
                    items={[
                      { value: "mirror", label: "镜牢" },
                      { value: "luxcavation", label: "资源本" },
                      { value: "general", label: "通用" },
                    ]}
                    value={draft()!.purpose}
                    onChange={(v) => {
                      const p = v as TeamPurpose;
                      if (p !== "mirror") editingTab.set("basic");
                      updateDraft((c) => ({ ...c, purpose: p }));
                    }}
                  />
                </View>
                <If when={draft()!.purpose === "mirror"}>
                  <View class="gap-1">
                    <Text class="text-[11px] text-muted-foreground">难度限定</Text>
                    <SegmentedPills
                      items={DIFF_ITEMS}
                      value={draft()!.difficultyLimit}
                      onChange={(v) =>
                        updateDraft((c) => ({ ...c, difficultyLimit: v as "all" | "normal" | "hard" }))
                      }
                    />
                  </View>
                </If>
              </View>

              <SinnerFormationGrid
                loadouts={() => draft()!.loadouts}
                strategyId={() => draft()!.strategy.strategyId}
                compact={() => !props.wide()}
                onChangeLoadouts={updateDraftLoadouts}
                onPickIdentity={openIdentityPicker}
                onPickEgo={openEgoPicker}
              />

              {/* Team Share Code card */}
              <View class={`${GROUP_CARD_CLASS} px-3.5 py-2.5 gap-2`}>
                <View class="flex-row flex-wrap items-center justify-between gap-2">
                  <View class="flex-row items-center gap-2">
                    <Text class="text-[13px] font-semibold text-foreground">编队分享码</Text>
                    <SegmentedPills
                      items={[
                        { value: "code", label: "自动导码" },
                        { value: "manual", label: "手动点选" },
                      ]}
                      value={draft()!.source}
                      onChange={(v) =>
                        updateDraft((c) => ({ ...c, source: v as "code" | "manual" }))
                      }
                    />
                  </View>
                  <View class="flex-row items-center gap-1.5">
                    <ActionButton
                      testID="decode-team-code-btn"
                      label="解析到面板"
                      size="xs"
                      variant="outline"
                      onPress={handleDecodeCode}
                    />
                    <ActionButton
                      testID="generate-team-code-btn"
                      label="由面板生成"
                      size="xs"
                      variant="secondary"
                      onPress={handleGenerateCode}
                    />
                    <ActionButton
                      label="复制"
                      size="xs"
                      variant="ghost"
                      onPress={() => copyTextSafe(draft()!.code, "已复制编队码")}
                    />
                  </View>
                </View>
                <FieldInput
                  testID="team-code-input"
                  accessibilityLabel="编队码"
                  value={draft()!.code}
                  monospace
                  placeholder="粘贴游戏内编队码后点「解析到面板」，或在 6×2 面板选好人格后点「由面板生成」…"
                  onChange={(v) => updateDraft((c) => ({ ...c, code: v }))}
                />
                <If when={Boolean(codeStatus())}>
                  <Text class="text-[11px] leading-[15px] text-primary" style={{ fontVariant: ["tabular-nums"] }}>
                    {codeStatus()}
                  </Text>
                </If>
              </View>
            </View>
          </If>

          {/* 战斗策略（单一入口，不再重复渲染） */}
          <If when={editingTab() === "combat"}>
            <View class="gap-3">
              <StrategyConfigCard />
              <View class={GROUP_CARD_CLASS}>
                <SwitchRow
                  label="每层重新编队"
                  subtitle="切换楼层主题包后自动重新检查并重编顺位"
                  grouped
                  checked={draft()!.mirror.reFormationEachFloor}
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, reFormationEachFloor: v } }))
                  }
                />
              </View>
            </View>
          </If>

          {/* 路线商店（包含逐层跳过 F1-F5/F15、技能替换、第二体系与舍弃体系） */}
          <If when={editingTab() === "route"}>
            <View class="gap-3">
              <View class={GROUP_CARD_CLASS}>
                <View class="flex-row flex-wrap items-center justify-between gap-2 px-3.5 py-2.5">
                  <Text class="text-[13px] font-medium text-foreground">镜牢路线</Text>
                  <View class="flex-row items-center gap-2">
                    <SegmentedPills
                      items={[
                        { value: "5", label: "5 层" },
                        { value: "15", label: "15 层" },
                      ]}
                      value={String(draft()!.mirror.floorCount)}
                      onChange={(v) =>
                        updateDraft((c) => {
                          const fc: 5 | 15 = v === "15" ? 15 : 5;
                          const nextIgnore = c.mirror.ignoreShop.slice(0, fc);
                          while (nextIgnore.length < fc) nextIgnore.push(0);
                          return {
                            ...c,
                            mirror: { ...c.mirror, floorCount: fc, ignoreShop: nextIgnore },
                          };
                        })
                      }
                    />
                    <SelectBox
                      testID="route-select"
                      accessibilityLabel="镜牢路线"
                      items={ROUTE_CHOICES.map((c) => ({ value: c.value, title: c.label }))}
                      value={draft()!.mirror.routeId}
                      triggerClass="w-[210px]"
                      onChange={(v) =>
                        updateDraft((c) => ({ ...c, mirror: { ...c.mirror, routeId: v } }))
                      }
                    />
                  </View>
                </View>

                <If when={Boolean(activeRoute())}>
                  <View class={`px-3.5 py-2 gap-1.5 bg-muted/45 ${ROW_DIVIDER_CLASS}`}>
                    <Text class="text-[11px] leading-[15px] text-muted-foreground">
                      {activeRoute()!.summaryZh}
                    </Text>
                    <If when={activeRoute()!.floorThemePacks.length > 0}>
                      <Text class="text-[11px] leading-[15px] text-foreground">
                        {`主题包窗口：${activeRoute()!.floorThemePacks
                          .map((w) => `F${w.startFloor}${w.endFloor > w.startFloor ? `-${w.endFloor}` : ""}: ${w.packs.join(" / ")}`)
                          .join(" ｜ ")}`}
                      </Text>
                    </If>
                    <If when={activeRoute()!.targetGifts.length > 0}>
                      <Text class="text-[11px] leading-[15px] text-foreground">
                        {`目标饰品：${activeRoute()!.targetGifts
                          .map((g) => `${g.nameZh}${g.protected ? "[保护]" : ""}${g.required ? "[必拿]" : ""}`)
                          .join("、")}`}
                      </Text>
                    </If>
                    <If when={activeRoute()!.fusionRecipes.length > 0}>
                      <Text class="text-[11px] leading-[15px] text-foreground">
                        {`合成配方：${activeRoute()!.fusionRecipes
                          .map((r) => `${r.resultNameZh}(F${r.startFloor}-${r.endFloor}${r.skipIfPseudoSolo ? ", 伪单通跳过" : ""})`)
                          .join("；")}`}
                      </Text>
                    </If>
                  </View>
                </If>

                <View class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${ROW_DIVIDER_CLASS}`}>
                  <Text class="text-[13px] font-medium text-foreground">商店策略</Text>
                  <SelectBox
                    items={SHOP_STRATEGY_CHOICES.map((c) => ({ value: c.value, title: c.label }))}
                    value={draft()!.mirror.shopStrategy}
                    triggerClass="w-[180px]"
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, shopStrategy: v } }))
                    }
                  />
                </View>
                <View class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${ROW_DIVIDER_CLASS}`}>
                  <Text class="text-[13px] font-medium text-foreground">奖励卡优先度</Text>
                  <SelectBox
                    items={REWARD_PRIORITY_CHOICES.map((c) => ({ value: c.value, title: c.label }))}
                    value={draft()!.mirror.rewardCardPriority}
                    triggerClass="w-[180px]"
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, rewardCardPriority: v } }))
                    }
                  />
                </View>

                <View class={`px-3.5 py-2.5 gap-1.5 ${ROW_DIVIDER_CLASS}`}>
                  <Text class="text-[12px] font-medium text-foreground">
                    {`逐层跳过商店（ignore_shop · ${draft()!.mirror.floorCount} 层）`}
                  </Text>
                  <View class="flex-row flex-wrap items-center gap-1">
                    <Each of={ignoreShopFloorIndexes()} key={(i) => `shop-f-${i}`}>
                      {(idx) => {
                        const skipped = () => (draft()!.mirror.ignoreShop[idx()] ?? 0) === 1;
                        return (
                          <Button
                            testID={`ignore-shop-f${idx() + 1}`}
                            accessibilityLabel={`第${idx() + 1}层${skipped() ? "跳过" : "进店"}`}
                            onPress={() =>
                              updateDraft((c) => {
                                const fc = c.mirror.floorCount === 15 ? 15 : 5;
                                const next = c.mirror.ignoreShop.slice();
                                while (next.length < fc) next.push(0);
                                next[idx()] = next[idx()] === 1 ? 0 : 1;
                                return { ...c, mirror: { ...c.mirror, ignoreShop: next } };
                              })
                            }
                            class={`px-2 py-1 rounded-[5px] border ${
                              skipped()
                                ? "bg-[#FDE8E8] dark:bg-[#3F1919] border-[#DC2626]/40"
                                : "bg-accent border-primary/40"
                            }`}
                          >
                            <Text
                              class={`text-[11px] leading-[14px] ${
                                skipped()
                                  ? "text-[#B91C1C] dark:text-[#FCA5A5] font-medium"
                                  : "text-accent-foreground font-medium"
                              }`}
                            >
                              {`F${idx() + 1}${skipped() ? "跳" : "进"}`}
                            </Text>
                          </Button>
                        );
                      }}
                    </Each>
                  </View>
                </View>

                <View class={`flex-row flex-wrap items-center justify-between gap-3 px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
                  <View class="flex-row items-center gap-2">
                    <Text class="text-[12px] text-foreground">关键词刷新上限</Text>
                    <View class="w-[72px]">
                      <CompactNumberInput
                        accessibilityLabel="关键词刷新上限"
                        value={String(draft()!.mirror.maxKeywordRefresh)}
                        min={0}
                        max={20}
                        onChange={(v) =>
                          updateDraft((c) => ({
                            ...c,
                            mirror: { ...c.mirror, maxKeywordRefresh: Math.max(0, Number(v) || 0) },
                          }))
                        }
                      />
                    </View>
                  </View>
                  <View class="flex-row items-center gap-2">
                    <Text class="text-[12px] text-foreground">普通刷新上限</Text>
                    <View class="w-[72px]">
                      <CompactNumberInput
                        accessibilityLabel="普通刷新上限"
                        value={String(draft()!.mirror.maxNormalRefresh)}
                        min={0}
                        max={20}
                        onChange={(v) =>
                          updateDraft((c) => ({
                            ...c,
                            mirror: { ...c.mirror, maxNormalRefresh: Math.max(0, Number(v) || 0) },
                          }))
                        }
                      />
                    </View>
                  </View>
                </View>

                <SwitchRow
                  label="仅做本体系合成（only_system_fuse）"
                  grouped
                  divider
                  checked={draft()!.mirror.onlySystemFuse}
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, onlySystemFuse: v } }))
                  }
                />
                <SwitchRow
                  label="自定义购物策略"
                  grouped
                  divider
                  checked={draft()!.mirror.customShopping}
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, customShopping: v } }))
                  }
                />
                <SwitchRow
                  label="自选开局饰品"
                  grouped
                  divider
                  checked={draft()!.mirror.openingItems}
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, openingItems: v } }))
                  }
                />
                <If when={draft()!.mirror.openingItems}>
                  <View class={`flex-row flex-wrap items-center justify-between gap-2 px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
                    <View class="flex-row items-center gap-2">
                      <Text class="text-[12px] text-muted-foreground">开局饰品体系</Text>
                      <SelectBox
                        items={SYSTEM_ITEMS}
                        value={draft()!.mirror.openingItemsSystem}
                        triggerClass="w-[96px]"
                        onChange={(v) =>
                          updateDraft((c) => ({
                            ...c,
                            mirror: { ...c.mirror, openingItemsSystem: v as SystemName },
                          }))
                        }
                      />
                    </View>
                    <View class="flex-row items-center gap-2">
                      <Text class="text-[12px] text-muted-foreground">预设索引</Text>
                      <View class="w-[70px]">
                        <CompactNumberInput
                          accessibilityLabel="开局饰品预设索引"
                          value={String(draft()!.mirror.openingItemsSelect)}
                          min={0}
                          max={10}
                          onChange={(v) =>
                            updateDraft((c) => ({
                              ...c,
                              mirror: { ...c.mirror, openingItemsSelect: Math.max(0, Number(v) || 0) },
                            }))
                          }
                        />
                      </View>
                    </View>
                  </View>
                </If>
              </View>

              <SectionBlock>
                <Text class="px-0.5 text-[12px] text-muted-foreground">商店禁用项（do_not_*，点击切换）</Text>
                <View class="flex-row flex-wrap gap-1.5">
                  {(
                    [
                      ["doNotBuy", "不购买"],
                      ["doNotFuse", "不合成"],
                      ["doNotEnhance", "不强化"],
                      ["doNotSell", "不出售"],
                      ["doNotHeal", "不回血"],
                    ] as const
                  ).map(([field, label]) => {
                    const active = () => draft()!.mirror[field];
                    return (
                      <Button
                        accessibilityLabel={label}
                        onPress={() =>
                          updateDraft((c) => ({
                            ...c,
                            mirror: { ...c.mirror, [field]: !c.mirror[field] },
                          }))
                        }
                        class={`px-2.5 py-1 rounded-[6px] border ${
                          active()
                            ? "bg-[#FEF3C7] dark:bg-[#451A03] border-[#D97706]/40"
                            : "bg-card border-border"
                        }`}
                      >
                        <Text class={`text-[12px] ${active() ? "text-[#92400E] dark:text-[#FCD34D] font-medium" : "text-foreground"}`}>
                          {label}
                        </Text>
                      </Button>
                    );
                  })}
                </View>
              </SectionBlock>

              <View class={GROUP_CARD_CLASS}>
                <SwitchRow
                  label="商店技能替换（skill_replacement）"
                  grouped
                  checked={draft()!.mirror.skillReplacement}
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, skillReplacement: v } }))
                  }
                />
                <If when={draft()!.mirror.skillReplacement}>
                  <View class={`flex-row flex-wrap items-center justify-between gap-2 px-3.5 py-2.5 ${ROW_DIVIDER_CLASS}`}>
                    <View class="flex-row items-center gap-2">
                      <Text class="text-[12px] text-foreground">目标范围（按出战顺位）</Text>
                      <SelectBox
                        items={SKILL_REPLACE_TARGET_ITEMS}
                        value={String(
                          draft()!.mirror.skillReplacementSelect >= 3
                            ? 3
                            : Math.max(0, Math.floor(draft()!.mirror.skillReplacementSelect)),
                        )}
                        triggerClass="w-[120px]"
                        onChange={(v) =>
                          updateDraft((c) => ({
                            ...c,
                            mirror: { ...c.mirror, skillReplacementSelect: Math.max(0, Number(v) || 0) },
                          }))
                        }
                      />
                    </View>
                    <View class="flex-row items-center gap-2">
                      <Text class="text-[12px] text-foreground">替换模式</Text>
                      <SelectBox
                        items={SKILL_REPLACE_ITEMS}
                        value={String(draft()!.mirror.skillReplacementMode)}
                        triggerClass="w-[150px]"
                        onChange={(v) =>
                          updateDraft((c) => ({
                            ...c,
                            mirror: {
                              ...c.mirror,
                              skillReplacementMode: Math.max(0, Math.min(4, Number(v) || 0)) as 0 | 1 | 2 | 3 | 4,
                            },
                          }))
                        }
                      />
                    </View>
                  </View>
                </If>
              </View>

              <View class={GROUP_CARD_CLASS}>
                <SwitchRow
                  label="启用第二体系"
                  grouped
                  checked={draft()!.mirror.secondSystemEnabled}
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, secondSystemEnabled: v } }))
                  }
                />
                <If when={draft()!.mirror.secondSystemEnabled}>
                  <View class={`flex-row flex-wrap items-center justify-between gap-3 px-3.5 py-2.5 ${ROW_DIVIDER_CLASS}`}>
                    <Text class="text-[12px] font-medium text-foreground">第二体系 / 起始楼层</Text>
                    <View class="flex-row items-center gap-2">
                      <SelectBox
                        items={SYSTEM_ITEMS}
                        value={draft()!.mirror.secondSystem}
                        triggerClass="w-[100px]"
                        onChange={(v) =>
                          updateDraft((c) => ({
                            ...c,
                            mirror: { ...c.mirror, secondSystem: v as SystemName },
                          }))
                        }
                      />
                      <View class="w-[84px]">
                        <CompactNumberInput
                          accessibilityLabel="起始楼层"
                          value={String(draft()!.mirror.secondSystemStartFloor)}
                          min={1}
                          max={15}
                          onChange={(v) =>
                            updateDraft((c) => ({
                              ...c,
                              mirror: {
                                ...c.mirror,
                                secondSystemStartFloor: Math.max(1, Number(v) || 1),
                              },
                            }))
                          }
                        />
                      </View>
                    </View>
                  </View>
                  <SwitchRow
                    label="第二体系四级合成"
                    grouped
                    divider
                    checked={draft()!.mirror.secondSystemFuseIV}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, secondSystemFuseIV: v } }))
                    }
                  />
                  <SwitchRow
                    label="第二体系购买饰品"
                    grouped
                    divider
                    checked={draft()!.mirror.secondSystemBuy}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, secondSystemBuy: v } }))
                    }
                  />
                </If>
              </View>

              <SectionBlock>
                <Text class="px-0.5 text-[12px] text-muted-foreground">舍弃饰品体系（点击切换）</Text>
                <View class="flex-row flex-wrap gap-1.5">
                  <Each of={[...SYSTEM_NAMES]} key={(s) => s}>
                    {(sys) => {
                      const discarded = () => draft()!.mirror.discardSystems[sys()];
                      return (
                        <Button
                          accessibilityLabel={SYSTEM_LABELS[sys()]}
                          onPress={() =>
                            updateDraft((c) => ({
                              ...c,
                              mirror: {
                                ...c.mirror,
                                discardSystems: {
                                  ...c.mirror.discardSystems,
                                  [sys()]: !c.mirror.discardSystems[sys()],
                                },
                              },
                            }))
                          }
                          class={`flex-row items-center gap-1 px-2.5 py-1 rounded-[6px] border ${
                            discarded()
                              ? "bg-[#FDE8E8] dark:bg-[#3F1919] border-[#DC2626]/40"
                              : "bg-card border-border"
                          }`}
                        >
                          <SafeImage
                            src={keywordIconUrl(sys())}
                            label={SYSTEM_LABELS[sys()].slice(0, 1)}
                            class="w-[12px] h-[12px] bg-transparent"
                            textClass="text-[8px]"
                            objectFit="contain"
                          />
                          <Text class={`text-[12px] ${discarded() ? "text-[#B91C1C] dark:text-[#FCA5A5] font-medium" : "text-foreground"}`}>
                            {SYSTEM_LABELS[sys()]}
                          </Text>
                        </Button>
                      );
                    }}
                  </Each>
                </View>
              </SectionBlock>
            </View>
          </If>

          {/* 开局准备：合并星之恩惠 + 观测饰品 + 重开提示 + 统计与 JSON */}
          <If when={editingTab() === "opening"}>
            <View class="gap-3">
              {/* Summary banner combining starlight + observe gifts */}
              <View class={`${GROUP_CARD_CLASS} px-3.5 py-2.5 flex-row flex-wrap items-center justify-between gap-2`}>
                <View class="flex-row flex-wrap items-center gap-2">
                  <MiniSwitch
                    label="使用开局星光"
                    checked={draft()!.mirror.useStarlight}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, useStarlight: v } }))
                    }
                  />
                  <Text class="text-[13px] font-medium text-foreground">西西弗的星之恩惠</Text>
                  <StatusBadge
                    text={`基础价 ${starlightBaseCost(draft()!.mirror.starlightLevels)} 点`}
                    tone="ok"
                  />
                  <StatusBadge
                    text={`总消耗 ${starlightCost(draft()!.mirror.starlightLevels)} 点（旧估算）`}
                    tone="info"
                  />
                  <StatusBadge
                    text={`观测 ${draft()!.mirror.observeGifts.length}/3`}
                    tone="neutral"
                  />
                </View>
                <View class="flex-row items-center gap-1">
                  <ActionButton
                    label="全部 2+"
                    size="xs"
                    variant="outline"
                    onPress={() =>
                      updateDraft((c) => ({
                        ...c,
                        mirror: { ...c.mirror, useStarlight: true, starlightLevels: c.mirror.starlightLevels.map(() => 2) },
                      }))
                    }
                  />
                  <ActionButton
                    label="全部 3++"
                    size="xs"
                    variant="outline"
                    onPress={() =>
                      updateDraft((c) => ({
                        ...c,
                        mirror: { ...c.mirror, useStarlight: true, starlightLevels: c.mirror.starlightLevels.map(() => 3) },
                      }))
                    }
                  />
                  <ActionButton
                    label="清零"
                    size="xs"
                    variant="ghost"
                    onPress={() =>
                      updateDraft((c) => ({
                        ...c,
                        mirror: { ...c.mirror, starlightLevels: c.mirror.starlightLevels.map(() => 0) },
                      }))
                    }
                  />
                </View>
              </View>

              <View class="px-3 py-2 rounded-[7px] bg-[#E8F5E9]/70 dark:bg-[#14331A]/50 border border-[#15803D]/30">
                <Text class="text-[11px] leading-[15px] text-[#15803D] dark:text-[#86EFAC]">
                  10 格顺序与基础星光价（括号内）已按 1920×1080 中文实机校准；+/++ 档位及观测饰品实测价格待补全（上方蓝标为旧估算公式）。
                </Text>
              </View>

              <View class="flex-row flex-wrap gap-1.5">
                <Each of={STARLIGHT_NODES} key={(n) => n}>
                  {(label, idx) => (
                    <View class={`w-[48.5%] min-w-[240px] px-3 py-2 rounded-[7px] border border-border bg-card flex-row items-center justify-between gap-2 ${draft()!.mirror.useStarlight ? "" : "opacity-50"}`}>
                      <Text class="text-[12px] text-foreground">{label()}</Text>
                      <SegmentedPills
                        items={[
                          { value: "0", label: "0" },
                          { value: "1", label: "1" },
                          { value: "2", label: "2" },
                          { value: "3", label: "3" },
                        ]}
                        value={String(draft()!.mirror.starlightLevels[idx()] ?? 0)}
                        onChange={(v) =>
                          updateDraft((c) => {
                            const next = [...c.mirror.starlightLevels];
                            next[idx()] = Number(v) || 0;
                            return { ...c, mirror: { ...c.mirror, starlightLevels: next } };
                          })
                        }
                      />
                    </View>
                  )}
                </Each>
              </View>

              <SectionBlock>
                <View class="flex-row flex-wrap items-center justify-between px-0.5 gap-1">
                  <Text class="text-[12px] text-muted-foreground">
                    {`开局观测饰品（最多选 3 个，已选 ${draft()!.mirror.observeGifts.length}/3）`}
                  </Text>
                  <Text class="text-[10px] text-[#9A5B13] dark:text-[#FCD34D]">
                    仅赤红纠缠的蜘蛛巢已核验坐标
                  </Text>
                </View>
                <View class="flex-row flex-wrap gap-1.5">
                  <Each of={[...OBSERVE_GIFTS]} key={(g) => g.key}>
                    {(gift) => {
                      const selected = () => draft()!.mirror.observeGifts.includes(gift().key);
                      return (
                        <Button
                          testID={`observe-gift-${gift().key}`}
                          accessibilityLabel={gift().nameZh}
                          onPress={() =>
                            updateDraft((c) => {
                              const cur = c.mirror.observeGifts;
                              if (cur.includes(gift().key)) {
                                return {
                                  ...c,
                                  mirror: {
                                    ...c.mirror,
                                    observeGifts: cur.filter((k) => k !== gift().key),
                                  },
                                };
                              }
                              if (cur.length >= 3) {
                                pushToast("开局观测饰品最多选择 3 个", "warn");
                                return c;
                              }
                              return {
                                ...c,
                                mirror: {
                                  ...c.mirror,
                                  observeGifts: [...cur, gift().key],
                                },
                              };
                            })
                          }
                          class={`px-2 py-1 rounded-[6px] border flex-row items-center gap-1 ${
                            selected() ? "bg-accent border-primary" : "bg-card border-border"
                          }`}
                        >
                          <Text class={`text-[11px] leading-[14px] ${selected() ? "text-accent-foreground font-medium" : "text-foreground"}`}>
                            {gift().nameZh}
                          </Text>
                          <Text class={`text-[9px] leading-[12px] ${gift().verified ? "text-[#15803D] dark:text-[#4ADE80]" : "text-muted-foreground"}`}>
                            {gift().verified ? "✓" : "待校"}
                          </Text>
                        </Button>
                      );
                    }}
                  </Each>
                </View>
                <FieldInput
                  value={draft()!.mirror.openingGiftQuery}
                  placeholder="或输入观测关键字（如 赤红纠缠的蜘蛛巢）…"
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, openingGiftQuery: v } }))
                  }
                />
              </SectionBlock>

              <View class={`${GROUP_CARD_CLASS} p-3 gap-1.5`}>
                <View class="flex-row items-center justify-between gap-2">
                  <Text class="text-[12px] font-semibold text-foreground">重开规则提示</Text>
                  <StatusBadge text="待后端接入自动重开" tone="warn" textClass="text-[9px] leading-[12px]" />
                </View>
                <FieldInput
                  value={draft()!.mirror.restartRuleHint}
                  placeholder="如：F1 商店无明镜/关键饰品则重开；苦难避开受到伤害 -25%…"
                  onChange={(v) =>
                    updateDraft((c) => ({ ...c, mirror: { ...c.mirror, restartRuleHint: v } }))
                  }
                />
              </View>

              <View class={`${GROUP_CARD_CLASS} p-3 gap-2`}>
                <Text class="text-[13px] font-semibold text-foreground">编队统计数据（Mock）</Text>
                <View class="flex-row flex-wrap gap-4">
                  <Text class="text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                    {`总镜牢次数：${draft()!.statsRuns}`}
                  </Text>
                  <Text class="text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                    {`平均用时：${draft()!.statsAvgSec > 0 ? formatElapsed(draft()!.statsAvgSec) : "--"}`}
                  </Text>
                </View>
              </View>

              <View class="gap-1.5">
                <View class="flex-row flex-wrap items-center justify-between gap-2">
                  <Text class="text-[12px] text-muted-foreground">JSON 导入 / 导出（实时校验）</Text>
                  <SegmentedPills
                    items={[
                      { value: "single", label: "当前编队" },
                      { value: "all", label: "全量花名册" },
                    ]}
                    value={jsonScope()}
                    onChange={(v) => {
                      jsonScope.set(v as "single" | "all");
                      jsonStatus.set("");
                    }}
                  />
                </View>
                <FieldInput
                  testID="team-json-input"
                  value={jsonText()}
                  multiline
                  monospace
                  placeholder='{"version":1, "name":"...", "system":"poise", "strategyId":"ryoshu_pseudo_solo", "loadouts":[...]}'
                  onChange={(v) => jsonText.set(v)}
                />
                <View class="flex-row flex-wrap items-center gap-2">
                  <ActionButton
                    testID="team-json-export-btn"
                    label={jsonScope() === "single" ? "导出当前编队" : "导出全量 JSON"}
                    size="xs"
                    variant="secondary"
                    onPress={() => {
                      const out = exportTeamsJson(jsonScope(), draft()!);
                      jsonText.set(out);
                      jsonStatus.set(
                        jsonScope() === "single"
                          ? `已导出当前编队（${out.length} 字符）`
                          : `已导出全量 ${teams().length} 队（${out.length} 字符）`,
                      );
                    }}
                  />
                  <ActionButton
                    testID="team-json-import-btn"
                    label={jsonScope() === "single" ? "校验并覆盖草稿" : "校验并覆盖花名册"}
                    size="xs"
                    variant="outline"
                    onPress={() => {
                      const res = importTeamsJson(jsonText(), jsonScope());
                      if (!res.ok) {
                        jsonStatus.set(`校验失败：${res.error}`);
                        pushToast(res.error, "error");
                        return;
                      }
                      if (jsonScope() === "single" && res.team) {
                        editingDraft.set(res.team);
                      } else if (jsonScope() === "all") {
                        persistTeamsRemote();
                      }
                      jsonStatus.set(res.message);
                      pushToast(res.message, "ok");
                    }}
                  />
                  <ActionButton
                    label="复制 JSON"
                    size="xs"
                    variant="ghost"
                    onPress={() => copyTextSafe(jsonText(), "已复制 JSON")}
                  />
                </View>
                <If when={Boolean(jsonStatus())}>
                  <Text
                    class={`text-[11px] leading-[15px] ${
                      jsonStatus().startsWith("校验失败") ? "text-destructive" : "text-primary"
                    }`}
                  >
                    {jsonStatus()}
                  </Text>
                </If>
              </View>
            </View>
          </If>
        </Scroll>
      </View>
    </If>
  );
}

function RotationView() {
  const queue = () => orderedRotationTeams();
  const candidates = () =>
    teams()
      .filter((t) => t.purpose === "mirror" && !t.enabledInRotation)
      .sort((a, b) => a.number - b.number);
  const overlaps = () => rotationOverlaps();
  const mirrorTeams = () =>
    teams()
      .filter((t) => t.purpose === "mirror")
      .sort((a, b) => a.number - b.number);

  const hardModeChoices = () => [
    { value: "", title: "跟随轮换队列" },
    { value: "most_rested", title: "优先休息加成最高队" },
    ...mirrorTeams().map((t) => ({
      value: t.id,
      title: `固定 #${String(t.number).padStart(2, "0")} ${t.name}`,
    })),
  ];

  const overlapBetween = (aId: string, bId: string) =>
    overlaps().find((o) => o.teamAId === aId && o.teamBId === bId);

  const formatOverlapNames = (ids: string[]) =>
    ids
      .slice(0, 4)
      .map((id) => {
        const entry = getIdentity(id);
        return entry ? `${entry.nameZh}·${entry.titleZh}` : id;
      })
      .join("、") + (ids.length > 4 ? ` 等 ${ids.length} 人` : "");

  return (
    <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3.5 pb-6">
      {/* Explainer & templates */}
      <View class={`${GROUP_CARD_CLASS} p-3.5 gap-2.5`}>
        <View class="flex-row flex-wrap items-center justify-between gap-2">
          <View class="flex-row items-center gap-2">
            <Text class="text-[14px] font-semibold text-foreground">镜牢队伍轮换（FIFO 队列）</Text>
            <StatusBadge text="已接入后端轮换" tone="ok" textClass="text-[10px] leading-[13px]" />
          </View>
          <ActionButton
            testID="rotate-once-btn"
            label="手动轮转一次"
            size="xs"
            variant="outline"
            disabled={queue().length <= 1}
            onPress={rotateQueueOnce}
          />
        </View>
        <Text class="text-[11px] leading-[16px] text-muted-foreground">
          每完成一轮镜牢，队头（下一轮出战）会移至队尾。未在上一轮出战的人格会累积 +1 休息加成（上限 5，基础 60 点 + 最多 12×5=60 点）；相邻两队使用同一人格会清零该人格加成。
        </Text>
        <View class="flex-row flex-wrap items-center gap-1.5">
          <Text class="text-[11px] text-muted-foreground mr-0.5">快捷模板：</Text>
          <ActionButton label="单队永动" size="xs" variant="secondary" onPress={() => applyRotationPreset("single")} />
          <ActionButton label="A·B 双队交替" size="xs" variant="secondary" onPress={() => applyRotationPreset("ab")} />
          <ActionButton label="3 队无重复轮换" size="xs" variant="secondary" onPress={() => applyRotationPreset("three")} />
        </View>
      </View>

      {/* Active rotation queue */}
      <SectionBlock>
        <View class="flex-row items-center justify-between px-0.5">
          <Text class="text-[12px] font-medium text-muted-foreground">
            {`当前轮换队列（${queue().length} 队 · 按实际出战顺序）`}
          </Text>
          <If when={queue().length >= 2 && overlaps().length === 0}>
            <StatusBadge text="✓ 相邻无重复人格" tone="ok" textClass="text-[10px] leading-[13px]" />
          </If>
        </View>

        <If
          when={queue().length > 0}
          else={
            <View class={`${GROUP_CARD_CLASS} p-5 items-center gap-1.5`}>
              <Text class="text-[13px] font-medium text-foreground">队列为空</Text>
              <Text class="text-[12px] text-muted-foreground">在下方候选池点击「+ 加入轮换」，或使用上方快捷模板。</Text>
            </View>
          }
        >
          <View class="gap-2">
            <Each of={queue()} key={(t) => `rotq-${t.id}`}>
              {(team, idx) => {
                const isNext = () => idx() === 0;
                const rest = () => estimateTeamRestBonus(team());
                const stratDef = () => STRATEGY_BY_ID[team().strategy.strategyId];
                const nextTeam = () => {
                  const list = queue();
                  if (list.length < 2) return undefined;
                  if (list.length === 2 && idx() === 1) return undefined;
                  return list[(idx() + 1) % list.length];
                };
                const overlap = () => {
                  const nt = nextTeam();
                  return nt ? overlapBetween(team().id, nt.id) : undefined;
                };
                return (
                  <View class="gap-1.5">
                    <View
                      testID={`rotation-item-${team().id}`}
                      class={`rounded-[10px] border p-3 gap-2 ${
                        isNext()
                          ? "bg-accent/35 border-primary"
                          : "bg-card/85 border-border/80"
                      }`}
                    >
                      <View class="flex-row flex-wrap items-center justify-between gap-2">
                        <View class="flex-row items-center gap-2 min-w-0 flex-1">
                          <StatusBadge
                            text={isNext() ? "下一轮出战" : `第 ${idx() + 1} 顺位`}
                            tone={isNext() ? "primary" : "neutral"}
                            textClass="text-[10px] leading-[13px]"
                          />
                          <Text
                            class="text-[13px] font-semibold text-foreground"
                            style={{ numberOfLines: 1 }}
                          >
                            {`#${String(team().number).padStart(2, "0")} ${team().name}`}
                          </Text>
                        </View>
                        <View class="flex-row flex-wrap items-center gap-1 shrink-0">
                          <If when={idx() > 0}>
                            <ActionButton
                              label="置顶"
                              size="xs"
                              variant="outline"
                              onPress={() => pinRotationTeamFirst(team().id)}
                            />
                            <ActionButton
                              label="↑"
                              size="xs"
                              variant="ghost"
                              accessibilityLabel={`上移 ${team().name}`}
                              onPress={() => moveRotationTeam(team().id, -1)}
                            />
                          </If>
                          <If when={idx() < queue().length - 1}>
                            <ActionButton
                              label="↓"
                              size="xs"
                              variant="ghost"
                              accessibilityLabel={`下移 ${team().name}`}
                              onPress={() => moveRotationTeam(team().id, 1)}
                            />
                          </If>
                          <ActionButton
                            label="编成 ›"
                            size="xs"
                            variant="secondary"
                            onPress={() => {
                              teamsSubView.set("roster");
                              openEditTeam(team());
                            }}
                          />
                          <ActionButton
                            label="移出"
                            size="xs"
                            variant="ghost"
                            textClass="text-destructive"
                            onPress={() => toggleTeamRotation(team().id)}
                          />
                        </View>
                      </View>

                      <DeployedPortraitStrip loadouts={team().loadouts} limit={7} featuredLead />

                      <View class="flex-row flex-wrap items-center justify-between gap-2">
                        <View class="flex-row flex-wrap items-center gap-1">
                          <StatusBadge text={SYSTEM_LABELS[team().system]} tone="neutral" textClass="text-[10px] leading-[13px]" />
                          <StatusBadge text={stratDef().shortLabel} tone={stratDef().badgeTone} textClass="text-[10px] leading-[13px]" />
                          <If when={team().difficultyLimit !== "all"}>
                            <StatusBadge
                              text={team().difficultyLimit === "hard" ? "仅困难" : "仅普通"}
                              tone="warn"
                              textClass="text-[10px] leading-[13px]"
                            />
                          </If>
                        </View>
                        <Text
                          class="text-[11px] text-muted-foreground"
                          style={{ fontVariant: ["tabular-nums"] }}
                        >
                          {`本地估算休息 +${rest().restBonus}/${rest().maxPossible}（总点 ${rest().totalPoints}）`}
                        </Text>
                      </View>
                    </View>

                    <If when={overlap() !== undefined}>
                      <View class="mx-3 px-2.5 py-1 rounded-[6px] bg-[#FEF3C7] dark:bg-[#3A2B12] border border-[#D97706]/35 flex-row flex-wrap items-center gap-1">
                        <Text class="text-[11px] text-[#9A5B13] dark:text-[#FCD34D]">
                          {overlap()!.isWrap
                            ? `⚠ 首尾轮回重复人格（重置休息加成）：${formatOverlapNames(overlap()!.identityIds)}`
                            : `↓ 重复人格（连刷重置休息加成）：${formatOverlapNames(overlap()!.identityIds)}`}
                        </Text>
                      </View>
                    </If>
                  </View>
                );
              }}
            </Each>
          </View>
        </If>
      </SectionBlock>

      {/* Hard weekly strategy */}
      <View class={`${GROUP_CARD_CLASS} px-3.5 py-2.5 flex-row flex-wrap items-center justify-between gap-2`}>
        <View class="gap-0.5 flex-1 min-w-[200px]">
          <Text class="text-[13px] font-semibold text-foreground">困难周常出战策略</Text>
          <Text class="text-[11px] text-muted-foreground">
            每周困难镜牢一次性消耗 3 次周常加成，建议派当前最强且休息最满的队伍。
          </Text>
        </View>
        <SelectBox
          testID="hard-mirror-team-select"
          accessibilityLabel="困难周常出战策略"
          items={hardModeChoices()}
          value={hardMirrorTeamId()}
          triggerClass="w-[210px]"
          onChange={(v) => setHardMirrorTeam(v)}
        />
      </View>

      {/* Candidate pool */}
      <SectionBlock>
        <Text class="px-0.5 text-[12px] font-medium text-muted-foreground">
          {`未加入轮换的镜牢队（${candidates().length}）`}
        </Text>
        <If
          when={candidates().length > 0}
          else={
            <Text class="px-0.5 text-[11px] text-muted-foreground">
              所有镜牢队伍均已在队列中，可点右上角「从预设新建」添加第二、第三支体系队。
            </Text>
          }
        >
          <View class="flex-row flex-wrap gap-2">
            <Each of={candidates()} key={(t) => `cand-${t.id}`}>
              {(team) => (
                <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[250px] p-3 gap-2`}>
                  <View class="flex-row items-center justify-between gap-2">
                    <Text class="text-[13px] font-semibold text-foreground flex-1" style={{ numberOfLines: 1 }}>
                      {`#${String(team().number).padStart(2, "0")} ${team().name}`}
                    </Text>
                    <ActionButton
                      label="+ 加入轮换"
                      size="xs"
                      variant="outline"
                      onPress={() => toggleTeamRotation(team().id)}
                    />
                  </View>
                  <DeployedPortraitStrip loadouts={team().loadouts} limit={6} featuredLead />
                </View>
              )}
            </Each>
          </View>
        </If>
      </SectionBlock>
    </Scroll>
  );
}

function DailyMappingView() {
  const teamByNumber = (num: number) => teams().find((t) => t.number === num);
  return (
    <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3.5 pb-6">
      <View class="flex-row flex-wrap items-center justify-between gap-2 px-0.5">
        <View class="flex-row items-center gap-2">
          <Text class="text-[13px] font-semibold text-foreground">日常本按属性 / 星期配队</Text>
          <StatusBadge text="待后端接入自动切换" tone="neutral" textClass="text-[9px] leading-[12px]" />
        </View>
        <SegmentedPills
          items={[
            { value: "name", label: "按队名" },
            { value: "number", label: "按序号" },
          ]}
          value={teamSelectMode()}
          onChange={(v) => teamSelectMode.set(v as "name" | "number")}
        />
      </View>

      <View class={`${GROUP_CARD_CLASS} p-3.5 gap-3`}>
        <Text class="text-[12px] font-semibold text-foreground">经验采光（按属性）</Text>
        <View class="flex-row flex-wrap gap-2.5">
          <Each of={[...EXP_SLOTS]} key={(e) => e.key}>
            {(slot) => {
              const assigned = () => teamByNumber(dailyTeams().expByType[slot().key]);
              const leadId = () =>
                assigned()?.loadouts.filter((s) => s.order > 0).sort((a, b) => a.order - b.order)[0]?.identityId ?? "";
              return (
                <View class="w-[48%] min-w-[230px] flex-row items-center gap-2">
                  <View class="w-[30px] h-[30px] rounded-[5px] overflow-hidden border border-border bg-[#181E27] shrink-0">
                    <SafeImage
                      src={identityImageUrl(leadId())}
                      label={String(dailyTeams().expByType[slot().key])}
                      class="w-full h-full bg-[#1F2733]"
                      textClass="text-[9px] text-white/80"
                    />
                  </View>
                  <Text class="text-[12px] text-muted-foreground shrink-0">{slot().label}</Text>
                  <SelectBox
                    testID={`daily-exp-${slot().key}`}
                    accessibilityLabel={`经验采光 ${slot().label}`}
                    items={teamChoices().map((c) => ({ value: c.value, title: c.label }))}
                    value={String(dailyTeams().expByType[slot().key])}
                    triggerClass="flex-1 min-w-[110px]"
                    onChange={(v) => setDailyExpTeam(slot().key, Number(v))}
                  />
                </View>
              );
            }}
          </Each>
        </View>
      </View>

      <View class={`${GROUP_CARD_CLASS} p-3.5 gap-3`}>
        <Text class="text-[12px] font-semibold text-foreground">纽本采光（按星期）</Text>
        <View class="flex-row flex-wrap gap-2.5">
          <Each of={[...WEEKDAY_LABELS]} key={(d) => d}>
            {(dayLabel, idx) => {
              const assigned = () => teamByNumber(dailyTeams().threadByDay[idx()] ?? 3);
              const leadId = () =>
                assigned()?.loadouts.filter((s) => s.order > 0).sort((a, b) => a.order - b.order)[0]?.identityId ?? "";
              return (
                <View class="w-[48%] min-w-[210px] flex-row items-center gap-2">
                  <View class="w-[28px] h-[28px] rounded-[5px] overflow-hidden border border-border bg-[#181E27] shrink-0">
                    <SafeImage
                      src={identityImageUrl(leadId())}
                      label={String(dailyTeams().threadByDay[idx()] ?? 3)}
                      class="w-full h-full bg-[#1F2733]"
                      textClass="text-[9px] text-white/80"
                    />
                  </View>
                  <Text class="text-[12px] text-muted-foreground shrink-0">{dayLabel()}</Text>
                  <SelectBox
                    testID={`daily-thread-${idx()}`}
                    accessibilityLabel={`纽本 ${dayLabel()}`}
                    items={teamChoices().map((c) => ({ value: c.value, title: c.label }))}
                    value={String(dailyTeams().threadByDay[idx()] ?? 3)}
                    triggerClass="flex-1 min-w-[110px]"
                    onChange={(v) => setDailyThreadTeam(idx(), Number(v))}
                  />
                </View>
              );
            }}
          </Each>
        </View>
      </View>
    </Scroll>
  );
}

function SubViewScene(props: { children?: JSX.Element }) {
  const motion = createMotion({ enter: "fadeIn", duration: 160, easing: "easeOut" });
  return (
    <View style={motion.style} class="flex-1 min-h-0 flex-col">
      {props.children}
    </View>
  );
}

export function TeamsPage() {
  const width = () => windowSize().width || 740;
  const wide = () => width() >= WIDE_SPLIT_WIDTH;

  const filtered = () => {
    const f = teamFilter();
    return teams()
      .filter((t) => f === "all" || t.purpose === f)
      .sort((a, b) => a.number - b.number);
  };
  const rotation = () => orderedRotationTeams();

  const activePickerLoadout = () => {
    const t = pickerTarget();
    const d = editingDraft();
    if (!t || !d) return undefined;
    return d.loadouts.find((s) => s.sinnerId === t.sinnerId);
  };

  const renderRosterList = (compactList: boolean) => (
    <Scroll class="flex-1 min-h-0" contentClass={compactList ? "p-2.5 gap-2 pb-6" : "p-3.5 gap-3 pb-6"}>
      {/* Next-up rotation shortcut strip */}
      <Button
        testID="rotation-summary-btn"
        accessibilityLabel="查看并管理镜牢轮换队列"
        onPress={() => teamsSubView.set("rotation")}
        class={`${GROUP_CARD_CLASS} px-3 py-2 flex-row items-center justify-between gap-2 hover:bg-accent/40 transition-colors`}
      >
        <View class="flex-row items-center gap-1.5 min-w-0 flex-1">
          <StatusBadge text="下轮出战" tone="info" textClass="text-[9px] leading-[12px]" />
          <Text class="text-[11px] text-foreground flex-1 text-left" style={{ numberOfLines: 1 }}>
            {rotation().length > 0
              ? `下一轮 #${String(rotation()[0]!.number).padStart(2, "0")} ${rotation()[0]!.name}${rotation().length > 1 ? `（共 ${rotation().length} 队）` : ""}`
              : "未配置轮换队伍"}
          </Text>
        </View>
        <Text class="text-[11px] text-primary shrink-0">管理 ›</Text>
      </Button>

      {/* Filter pills */}
      <SegmentedPills
        items={[
          { value: "all", label: "全部" },
          { value: "mirror", label: "镜牢" },
          { value: "luxcavation", label: "资源本" },
          { value: "general", label: "通用" },
        ]}
        value={teamFilter()}
        onChange={(v) => teamFilter.set(v as "all" | "mirror" | "luxcavation" | "general")}
      />

      {/* Team cards with featured lead portrait */}
      <View class={compactList ? "gap-2" : "flex-row flex-wrap gap-2.5"}>
        <Each of={filtered()} key={(t) => t.id}>
          {(team) => {
            const stratDef = () => STRATEGY_BY_ID[team().strategy.strategyId];
            const selected = () => editingDraft()?.id === team().id && (!compactList || wide());
            return (
              <Button
                testID={`team-card-${team().id}`}
                accessibilityLabel={`编辑 ${team().name}`}
                onPress={() => openEditTeam(team())}
                class={`rounded-[10px] border p-2.5 gap-2 items-stretch text-left transition-colors ${
                  compactList ? "w-full" : "flex-1 min-w-[260px]"
                } ${
                  selected()
                    ? "bg-accent/40 border-primary"
                    : "bg-card/85 border-border/80 hover:border-primary/40"
                }`}
              >
                <View class="w-full flex-row items-start justify-between gap-2">
                  <View class="gap-1 flex-1 min-w-0">
                    <Text
                      class="text-[13px] leading-[18px] font-semibold text-foreground text-left"
                      style={{ numberOfLines: 1 }}
                    >
                      {`#${String(team().number).padStart(2, "0")} ${team().name}`}
                    </Text>
                    <View class="flex-row flex-wrap items-center gap-1">
                      <StatusBadge text={PURPOSE_LABELS[team().purpose]} tone="info" textClass="text-[9px] leading-[12px]" />
                      <StatusBadge text={SYSTEM_LABELS[team().system]} tone="neutral" textClass="text-[9px] leading-[12px]" />
                      <StatusBadge text={stratDef().shortLabel} tone={stratDef().badgeTone} textClass="text-[9px] leading-[12px]" />
                      <If when={team().queuePosition > 0}>
                        <StatusBadge text={`轮#${team().queuePosition}`} tone="ok" textClass="text-[9px] leading-[12px]" />
                      </If>
                    </View>
                  </View>
                </View>

                <DeployedPortraitStrip loadouts={team().loadouts} limit={compactList ? 5 : 7} featuredLead />

                <View class="w-full flex-row items-center justify-between gap-2 pt-1 border-t border-border/70">
                  <Text class="text-[10px] text-muted-foreground">
                    {`${team().source === "code" ? "编队码" : "手动顺序"} · ${team().loadouts.filter((s) => s.order > 0).length} 人`}
                  </Text>
                  <Text class="text-[11px] font-medium text-primary">
                    {selected() ? "编辑中" : "查看卡面 ›"}
                  </Text>
                </View>
              </Button>
            );
          }}
        </Each>
      </View>

      <SlotGridSection />
    </Scroll>
  );

  return (
    <View class="flex-1 min-h-0 flex-col">
      {/* Top toolbar */}
      <View class="px-3.5 py-2 bg-card/55 border-b border-border/80 flex-row flex-wrap items-center justify-between gap-2 shrink-0">
        <SegmentedPills
          items={[
            { value: "roster", label: "队伍编成" },
            { value: "rotation", label: "镜牢轮换" },
            { value: "daily", label: "日常映射" },
          ]}
          value={teamsSubView()}
          onChange={(v) => teamsSubView.set(v as TeamsSubView)}
        />
        <View class="flex-row flex-wrap items-center gap-1.5">
          <Button
            testID="collection-box-btn"
            accessibilityLabel="查看已拥有收藏识别任务"
            onPress={() => selectTask("collection_scan", true)}
            class="px-2 py-1 rounded-[6px] border border-border/80 bg-card/70 flex-row items-center gap-1.5 hover:bg-accent/40 transition-colors"
          >
            <StatusBadge text="BOX" tone="info" textClass="text-[9px] leading-[12px]" />
            <Text class="text-[10px] leading-[13px] text-muted-foreground">
              {collectionReady()
                ? `人格 ${collectionCounts().identities} · E.G.O ${collectionCounts().egos}`
                : "未识别已拥有"}
            </Text>
          </Button>
          <ActionButton
            testID="preset-new-btn"
            label="从预设新建"
            size="xs"
            variant="secondary"
            onPress={() => presetPickerOpen.set(true)}
          />
          <ActionButton
            testID="new-team-btn"
            label="+ 新建队伍"
            size="xs"
            variant="primary"
            onPress={() => {
              teamsSubView.set("roster");
              openNewTeam();
            }}
          />
        </View>
      </View>

      {/* Main sub-view area */}
      <If when={teamsSubView() === "roster"}>
        <SubViewScene>
          <If
            when={wide()}
            else={
              /* Narrow mode (< 960px): switch between rich list and full-width card editor */
              <If
                when={narrowTeamDetailOpen() && editingDraft() !== null}
                else={renderRosterList(false)}
              >
                <SubViewScene>
                  <TeamDetailEditor wide={wide} />
                </SubViewScene>
              </If>
            }
          >
            {/* Wide mode (>= 960px): side-by-side master list + inline 6x2 card editor */}
            <View class="flex-1 min-h-0 flex-row">
              <View class="w-[244px] shrink-0 h-full border-r border-border/80">
                {renderRosterList(true)}
              </View>
              <View class="flex-1 min-w-0 h-full">
                <TeamDetailEditor wide={wide} />
              </View>
            </View>
          </If>
        </SubViewScene>
      </If>

      <If when={teamsSubView() === "rotation"}>
        <SubViewScene>
          <RotationView />
        </SubViewScene>
      </If>

      <If when={teamsSubView() === "daily"}>
        <SubViewScene>
          <DailyMappingView />
        </SubViewScene>
      </If>

      <PresetPickerDialog />

      <LimbusPickerDialog
        target={pickerTarget}
        selectedId={pickerSelectedId}
        rankSel={pickerRankSel}
        loadout={activePickerLoadout}
        onChangeSelectedId={(id) => pickerSelectedId.set(id)}
        onChangeRankSel={(r) => pickerRankSel.set(r)}
        onClose={() => pickerTarget.set(null)}
        onSelectIdentity={(sinnerId, identityId, deployIfBench) => {
          const cur = editingDraft();
          if (!cur) return;
          let next = cloneLoadouts(cur.loadouts).map((s) =>
            s.sinnerId === sinnerId ? { ...s, identityId } : s,
          );
          if (deployIfBench) {
            const target = next.find((s) => s.sinnerId === sinnerId);
            if (target && target.order === 0) {
              next = toggleLoadoutDeploy(next, sinnerId);
            }
          }
          updateDraftLoadouts(next);
        }}
        onSelectEgo={(sinnerId, slotIdx, egoId) => {
          const cur = editingDraft();
          if (!cur) return;
          const next = cloneLoadouts(cur.loadouts).map((s) => {
            if (s.sinnerId !== sinnerId) return s;
            const egos = [...s.egos] as [string, string, string, string, string];
            egos[slotIdx] = egoId;
            return { ...s, egos };
          });
          updateDraftLoadouts(next);
        }}
      />

      <CenteredDialog
        open={deletingTeamId() !== null}
        accessibilityLabel="确认删除编队"
        onOpenChange={(e) => {
          if (!e.open) deletingTeamId.set(null);
        }}
        class="w-[380px]"
      >
        <View class="px-5 py-4 gap-3">
          <Text class="text-[15px] font-semibold text-foreground">删除编队？</Text>
          <Text class="text-[12px] leading-[17px] text-muted-foreground">
            删除后其统计数据与轮换顺序将一并移除，日常任务里的编队编号不会自动替换。
          </Text>
          <View class="flex-row justify-end gap-2">
            <ActionButton label="取消" variant="secondary" onPress={() => deletingTeamId.set(null)} />
            <ActionButton
              label="确认删除"
              variant="destructive"
              onPress={() => {
                const id = deletingTeamId();
                if (id) deleteTeamById(id);
              }}
            />
          </View>
        </View>
      </CenteredDialog>
    </View>
  );
}
