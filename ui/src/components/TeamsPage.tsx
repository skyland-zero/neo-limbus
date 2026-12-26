import { computed, Scroll, signal, Text, View } from "nsh";
import { Button, Tab, Tabs } from "nsh/base";
import {
  ROUTE_CHOICES,
  REWARD_PRIORITY_CHOICES,
  SHOP_STRATEGY_CHOICES,
  SINNER_NAME_MAP,
  SINNERS,
  SYSTEM_LABELS,
  TEAM_PRESETS,
} from "../mockData";
import {
  closeTeamEditor,
  deleteTeamById,
  deletingTeamId,
  editingDraft,
  editingIsNew,
  editingTab,
  formatElapsed,
  openEditTeam,
  openNewTeam,
  presetPickerOpen,
  pushToast,
  saveTeamDraft,
  starlightCost,
  teamFilter,
  teams,
  teamSelectMode,
  toggleTeamRotation,
} from "../store";
import { SYSTEM_NAMES, type SystemName, type TeamPurpose, type TeamRecord } from "../types";
import {
  ActionButton,
  CenteredDialog,
  CompactNumberInput,
  FieldInput,
  GROUP_CARD_CLASS,
  MiniSwitch,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  SegmentedPills,
  SelectBox,
  StatusBadge,
  SwitchRow,
} from "./ui";

const PURPOSE_LABELS: Record<TeamPurpose, string> = {
  mirror: "镜牢",
  luxcavation: "资源本",
  general: "通用",
};

const PURPOSE_DOT: Record<TeamPurpose, string> = {
  mirror: "bg-[#0067C0] dark:bg-[#3B82F6]",
  luxcavation: "bg-[#15803D] dark:bg-[#4ADE80]",
  general: "bg-[#B45309] dark:bg-[#FBBF24]",
};

const DIFF_ITEMS = [
  { value: "all", label: "不限" },
  { value: "normal", label: "普通" },
  { value: "hard", label: "困难" },
];

const SYSTEM_ITEMS = SYSTEM_NAMES.map((s) => ({ value: s, title: SYSTEM_LABELS[s] }));

const EDITOR_TABS: readonly { id: "basic" | "shop" | "combat" | "starlight" | "advanced"; label: string }[] = [
  { id: "basic", label: "基础编成" },
  { id: "shop", label: "商店与合成" },
  { id: "combat", label: "二体系与战斗" },
  { id: "starlight", label: "开局星光" },
  { id: "advanced", label: "观测与高级" },
];

const STARLIGHT_NODES = [
  "起始经费 +",
  "商店刷新 -",
  "饰品折扣",
  "初始随机饰品",
  "事件奖励 +",
  "体力恢复",
  "合成概率 +",
  "经验获取 +",
  "星光返还",
  "高级商店",
];

function updateDraft(patch: (cur: TeamRecord) => TeamRecord): void {
  const cur = editingDraft();
  if (!cur) return;
  editingDraft.set(patch(cur));
}

function toggleSinner(sinnerId: string, listKey: "frontSinners" | "backSinners"): void {
  updateDraft((cur) => {
    const otherKey = listKey === "frontSinners" ? "backSinners" : "frontSinners";
    const inThis = cur[listKey].includes(sinnerId);
    const nextThis = inThis
      ? cur[listKey].filter((id) => id !== sinnerId)
      : [...cur[listKey], sinnerId];
    const nextOther = cur[otherKey].filter((id) => id !== sinnerId);
    return { ...cur, [listKey]: nextThis, [otherKey]: nextOther };
  });
}

function PresetPickerDialog() {
  const chosenPresetId = signal(TEAM_PRESETS[0]?.id ?? "");
  const freeSlot = () => {
    const used = new Set(teams().map((t) => t.number));
    for (let i = 1; i <= 40; i++) {
      if (!used.has(i)) return i;
    }
    return 1;
  };
  const apply = () => {
    const preset = TEAM_PRESETS.find((p) => p.id === chosenPresetId());
    if (!preset) return;
    const slot = freeSlot();
    presetPickerOpen.set(false);
    openNewTeam(slot);
    updateDraft((cur) => ({
      ...cur,
      name: preset.name,
      purpose: preset.purpose,
      system: preset.system,
      difficultyLimit: preset.difficultyLimit,
      code: preset.code,
      source: preset.code ? "code" : "manual",
      frontSinners: [...preset.frontSinners],
      backSinners: [...preset.backSinners],
    }));
  };

  return (
    <CenteredDialog
      testID="preset-picker-dialog"
      open={presetPickerOpen()}
      accessibilityLabel="从预设新建"
      onOpenChange={(e) => {
        if (!e.open) presetPickerOpen.set(false);
      }}
      class="w-[560px]"
    >
      <View class="px-5 py-4 gap-3.5">
        <View class="gap-0.5">
          <Text class="text-[16px] leading-[22px] font-semibold text-foreground">从预设新建</Text>
          <Text class="text-[12px] leading-[16px] text-muted-foreground">
            {`选择模板后将填入首个空编队位 #${String(freeSlot()).padStart(2, "0")}，保存前可继续调整。`}
          </Text>
        </View>
        <View class="flex-row flex-wrap gap-2">
          <Each of={TEAM_PRESETS} key={(p) => p.id}>
            {(preset) => {
              const selected = () => chosenPresetId() === preset().id;
              return (
                <Button
                  accessibilityLabel={preset().name}
                  onPress={() => chosenPresetId.set(preset().id)}
                  class={`w-[48%] p-3 rounded-[8px] border items-start gap-1 ${
                    selected()
                      ? "bg-accent border-primary"
                      : "bg-card border-border hover:bg-black/[0.02] dark:hover:bg-white/[0.04]"
                  }`}
                >
                  <View class="w-full flex-row items-center justify-between gap-1">
                    <Text class="text-[13px] leading-[18px] font-semibold text-foreground" style={{ numberOfLines: 1 }}>
                      {preset().name}
                    </Text>
                    <StatusBadge text={SYSTEM_LABELS[preset().system]} tone="info" textClass="text-[10px] leading-[14px]" />
                  </View>
                  <Text class="text-[11px] leading-[15px] text-muted-foreground text-left">
                    {preset().description}
                  </Text>
                </Button>
              );
            }}
          </Each>
        </View>
        <View class="flex-row justify-end gap-2 pt-2 border-t border-black/[0.06] dark:border-white/[0.08]">
          <ActionButton label="取消" variant="secondary" onPress={() => presetPickerOpen.set(false)} />
          <ActionButton label="使用并编辑" variant="primary" onPress={apply} />
        </View>
      </View>
    </CenteredDialog>
  );
}

function TeamEditorDialog() {
  // Keep open strictly boolean-derived so typing inside the draft does not rebuild the dialog.
  const isOpen = computed(() => editingDraft() !== null);
  const jsonText = signal("");

  const draft = () => editingDraft();
  const visibleTabs = () =>
    draft()?.purpose === "mirror" ? EDITOR_TABS : [EDITOR_TABS[0]];

  return (
    <CenteredDialog
      testID="team-editor-dialog"
      open={isOpen()}
      accessibilityLabel="编辑编队"
      onOpenChange={(e) => {
        if (!e.open) closeTeamEditor();
      }}
      class="w-[620px]"
    >
      <If when={draft() !== null}>
        <View class="p-4 gap-3">
          <View class="flex-row items-center justify-between gap-2">
            <Text class="text-[16px] leading-[22px] font-semibold text-foreground">
              {`${editingIsNew() ? "新建" : "编辑"}编队 #${String(draft()!.number).padStart(2, "0")}`}
            </Text>
            <StatusBadge text={PURPOSE_LABELS[draft()!.purpose]} tone="info" />
          </View>

          <If when={visibleTabs().length > 1}>
            <Tabs
              orientation="horizontal"
              class="flex-row flex-wrap items-center p-0.5 rounded-[7px] bg-black/[0.045] dark:bg-white/[0.06] gap-0.5"
              accessibilityLabel="编队编辑分组"
            >
              <Each of={[...visibleTabs()]} key={(t) => t.id}>
                {(tab) => {
                  const active = () => editingTab() === tab().id;
                  return (
                    <Tab
                      selected={active()}
                      onPress={() => editingTab.set(tab().id)}
                      class={`h-[26px] px-2.5 rounded-[5px] items-center justify-center ${
                        active() ? "bg-white dark:bg-white/15 border border-black/[0.06]" : ""
                      }`}
                    >
                      <Text
                        class={`text-[12px] leading-[16px] ${
                          active() ? "font-semibold text-foreground" : "text-muted-foreground"
                        }`}
                      >
                        {tab().label}
                      </Text>
                    </Tab>
                  );
                }}
              </Each>
            </Tabs>
          </If>

          <Scroll class="max-h-[380px]" contentClass="gap-3 pr-1 pb-1">
            {/* 基础编成 */}
            <If when={editingTab() === "basic"}>
              <View class="gap-3">
                <View class="flex-row flex-wrap gap-2">
                  <View class="flex-1 min-w-[180px] gap-1">
                    <Text class="text-[12px] text-muted-foreground">队伍名称</Text>
                    <FieldInput
                      accessibilityLabel="队伍名称"
                      value={draft()!.name}
                      onChange={(v) => updateDraft((c) => ({ ...c, name: v }))}
                    />
                  </View>
                  <View class="w-[120px] gap-1">
                    <Text class="text-[12px] text-muted-foreground">饰品体系</Text>
                    <SelectBox
                      accessibilityLabel="饰品体系"
                      items={SYSTEM_ITEMS}
                      value={draft()!.system}
                      onChange={(v) => updateDraft((c) => ({ ...c, system: v as SystemName }))}
                    />
                  </View>
                </View>

                <View class="flex-row flex-wrap items-center justify-between gap-2">
                  <View class="gap-1">
                    <Text class="text-[12px] text-muted-foreground">用途</Text>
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
                  <View class="gap-1">
                    <Text class="text-[12px] text-muted-foreground">编队来源</Text>
                    <SegmentedPills
                      items={[
                        { value: "code", label: "编队码" },
                        { value: "manual", label: "手动顺序" },
                      ]}
                      value={draft()!.source}
                      onChange={(v) => updateDraft((c) => ({ ...c, source: v as "code" | "manual" }))}
                    />
                  </View>
                </View>

                <If when={draft()!.source === "code"}>
                  <View class="gap-1">
                    <Text class="text-[12px] text-muted-foreground">编队码</Text>
                    <FieldInput
                      accessibilityLabel="编队码"
                      value={draft()!.code}
                      monospace
                      placeholder="粘贴游戏内导出的编队码…"
                      onChange={(v) => updateDraft((c) => ({ ...c, code: v }))}
                    />
                  </View>
                </If>

                <View class="gap-1.5">
                  <Text class="text-[12px] text-muted-foreground">
                    {`前排人格（${draft()!.frontSinners.length}/7，点击切换）`}
                  </Text>
                  <View class="flex-row flex-wrap gap-1.5">
                    <Each of={[...SINNERS]} key={(s) => `f-${s.id}`}>
                      {(s) => {
                        const on = () => draft()!.frontSinners.includes(s().id);
                        return (
                          <Button
                            accessibilityLabel={`前排 ${s().name}`}
                            onPress={() => toggleSinner(s().id, "frontSinners")}
                            class={`px-2 py-1 rounded-[5px] border ${
                              on()
                                ? "bg-accent border-primary"
                                : "bg-card border-border"
                            }`}
                          >
                            <Text class={`text-[12px] ${on() ? "font-semibold text-accent-foreground" : "text-foreground"}`}>
                              {s().name}
                            </Text>
                          </Button>
                        );
                      }}
                    </Each>
                  </View>
                </View>

                <If when={draft()!.purpose === "mirror"}>
                  <View class={GROUP_CARD_CLASS}>
                    <SwitchRow
                      label="加入镜牢轮换"
                      grouped
                      checked={draft()!.enabledInRotation}
                      onChange={(c) => updateDraft((cur) => ({ ...cur, enabledInRotation: c }))}
                    />
                    <View class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${ROW_DIVIDER_CLASS}`}>
                      <Text class="text-[13px] font-medium text-foreground">限定难度</Text>
                      <SegmentedPills
                        items={DIFF_ITEMS}
                        value={draft()!.difficultyLimit}
                        onChange={(v) =>
                          updateDraft((c) => ({ ...c, difficultyLimit: v as "all" | "normal" | "hard" }))
                        }
                      />
                    </View>
                  </View>
                </If>
              </View>
            </If>

            {/* 商店与合成 */}
            <If when={editingTab() === "shop"}>
              <View class="gap-3">
                <View class={GROUP_CARD_CLASS}>
                  <View class="flex-row items-center justify-between gap-3 px-3.5 py-2.5">
                    <Text class="text-[13px] font-medium text-foreground">镜牢路线</Text>
                    <SelectBox
                      items={ROUTE_CHOICES.map((c) => ({ value: c.value, title: c.label }))}
                      value={draft()!.mirror.routeId}
                      triggerClass="w-[180px]"
                      onChange={(v) =>
                        updateDraft((c) => ({ ...c, mirror: { ...c.mirror, routeId: v } }))
                      }
                    />
                  </View>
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
                            class={`px-2.5 py-1 rounded-[6px] border ${
                              discarded()
                                ? "bg-[#FDE8E8] dark:bg-[#3F1919] border-[#DC2626]/40"
                                : "bg-card border-border"
                            }`}
                          >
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

            {/* 二体系与战斗 */}
            <If when={editingTab() === "combat"}>
              <View class="gap-3">
                <View class={GROUP_CARD_CLASS}>
                  <SwitchRow
                    label="启用第二体系"
                    grouped
                    checked={draft()!.mirror.secondSystemEnabled}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, secondSystemEnabled: v } }))
                    }
                  />
                  <View class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${ROW_DIVIDER_CLASS}`}>
                    <Text class="text-[13px] font-medium text-foreground">第二体系 / 起始楼层</Text>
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
                    label="四级合成"
                    grouped
                    divider
                    checked={draft()!.mirror.secondSystemFuseIV}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, secondSystemFuseIV: v } }))
                    }
                  />
                  <SwitchRow
                    label="购买饰品"
                    grouped
                    divider
                    checked={draft()!.mirror.secondSystemBuy}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, secondSystemBuy: v } }))
                    }
                  />
                </View>

                <View class={GROUP_CARD_CLASS}>
                  <SwitchRow
                    label="启用伤害 P"
                    grouped
                    checked={draft()!.mirror.useDamageP}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, useDamageP: v } }))
                    }
                  />
                  <SwitchRow
                    label="优先三技能"
                    grouped
                    divider
                    checked={draft()!.mirror.prioritizeSkill3}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, prioritizeSkill3: v } }))
                    }
                  />
                  <SwitchRow
                    label="避免三技能"
                    grouped
                    divider
                    checked={draft()!.mirror.avoidSkill3}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, avoidSkill3: v } }))
                    }
                  />
                  <SwitchRow
                    label="每层重新编队"
                    grouped
                    divider
                    checked={draft()!.mirror.reFormationEachFloor}
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, reFormationEachFloor: v } }))
                    }
                  />
                  <View class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${ROW_DIVIDER_CLASS}`}>
                    <Text class="text-[13px] font-medium text-foreground">防御策略（互斥）</Text>
                    <SegmentedPills
                      items={[
                        { value: "none", label: "关闭" },
                        { value: "firstTurn", label: "首回合" },
                        { value: "ryoshuSolo", label: "良秀单通" },
                      ]}
                      value={draft()!.mirror.defenseStrategy}
                      onChange={(v) =>
                        updateDraft((c) => ({
                          ...c,
                          mirror: {
                            ...c.mirror,
                            defenseStrategy: v as "none" | "firstTurn" | "ryoshuSolo",
                          },
                        }))
                      }
                    />
                  </View>
                </View>
              </View>
            </If>

            {/* 开局星光 */}
            <If when={editingTab() === "starlight"}>
              <View class="gap-3">
                <View class={`${GROUP_CARD_CLASS} px-3.5 py-2.5 flex-row flex-wrap items-center justify-between gap-2`}>
                  <View class="flex-row items-center gap-2">
                    <MiniSwitch
                      label="使用开局星光"
                      checked={draft()!.mirror.useStarlight}
                      onChange={(v) =>
                        updateDraft((c) => ({ ...c, mirror: { ...c.mirror, useStarlight: v } }))
                      }
                    />
                    <Text class="text-[13px] font-medium text-foreground">使用开局星光</Text>
                    <StatusBadge
                      text={`总消耗 ${starlightCost(draft()!.mirror.starlightLevels)} 点`}
                      tone="info"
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

                <View class="flex-row flex-wrap gap-1.5">
                  <Each of={STARLIGHT_NODES} key={(n) => n}>
                    {(label, idx) => (
                      <View class={`w-[48%] px-3 py-2 rounded-[7px] border border-border bg-card flex-row items-center justify-between gap-2 ${draft()!.mirror.useStarlight ? "" : "opacity-50"}`}>
                        <Text class="text-[12px] text-foreground">{label()}</Text>
                        <SegmentedPills
                          items={[
                            { value: "0", label: "0" },
                            { value: "1", label: "1" },
                            { value: "2", label: "2" },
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
              </View>
            </If>

            {/* 观测与高级 */}
            <If when={editingTab() === "advanced"}>
              <View class="gap-3">
                <View class="gap-1">
                  <Text class="text-[12px] text-muted-foreground">开局礼物搜索</Text>
                  <FieldInput
                    value={draft()!.mirror.openingGiftQuery}
                    placeholder="输入饰品名称关键字…"
                    onChange={(v) =>
                      updateDraft((c) => ({ ...c, mirror: { ...c.mirror, openingGiftQuery: v } }))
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
                  <Text class="text-[12px] text-muted-foreground">JSON 导入 / 导出预览</Text>
                  <FieldInput
                    value={jsonText()}
                    multiline
                    monospace
                    placeholder='{"name":"...", "system":"tremor"}'
                    onChange={(v) => jsonText.set(v)}
                  />
                  <View class="flex-row gap-2">
                    <ActionButton
                      label="导出当前草稿"
                      size="xs"
                      variant="secondary"
                      onPress={() => jsonText.set(JSON.stringify({ name: draft()!.name, system: draft()!.system, code: draft()!.code }, null, 2))}
                    />
                    <ActionButton
                      label="校验并覆盖"
                      size="xs"
                      variant="outline"
                      onPress={() => pushToast("Mock：JSON 校验通过", "ok")}
                    />
                  </View>
                </View>
              </View>
            </If>
          </Scroll>

          <View class="flex-row items-center justify-end gap-2 pt-2 border-t border-black/[0.06] dark:border-white/[0.08]">
            <ActionButton label="取消" variant="secondary" onPress={closeTeamEditor} />
            <ActionButton testID="save-team-btn" label="保存编队" variant="primary" onPress={saveTeamDraft} />
          </View>
        </View>
      </If>
    </CenteredDialog>
  );
}

export function TeamsPage() {
  const slots = Array.from({ length: 40 }, (_, i) => i + 1);
  const filtered = () => {
    const f = teamFilter();
    return teams()
      .filter((t) => f === "all" || t.purpose === f)
      .sort((a, b) => a.number - b.number);
  };
  const rotation = () =>
    teams()
      .filter((t) => t.purpose === "mirror" && t.enabledInRotation)
      .sort((a, b) => a.queuePosition - b.queuePosition);

  return (
    <View class="flex-1 min-h-0 flex-col">
      {/* Toolbar */}
      <View class="px-3.5 py-2 bg-white/25 dark:bg-white/[0.02] border-b border-black/[0.06] dark:border-white/[0.08] flex-row flex-wrap items-center justify-between gap-2 shrink-0">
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
        <View class="flex-row flex-wrap items-center gap-1.5">
          <SegmentedPills
            items={[
              { value: "name", label: "按队名" },
              { value: "number", label: "按序号" },
            ]}
            value={teamSelectMode()}
            onChange={(v) => teamSelectMode.set(v as "name" | "number")}
          />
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
            onPress={() => openNewTeam()}
          />
        </View>
      </View>

      <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3.5 pb-6">
        {/* Mirror rotation strip */}
        <View class={`${GROUP_CARD_CLASS} px-3.5 py-2.5 flex-row flex-wrap items-center gap-2`}>
          <Text class="text-[12px] font-semibold text-foreground shrink-0">镜牢轮换</Text>
          <If
            when={rotation().length > 0}
            else={
              <Text class="text-[12px] text-muted-foreground">未配置轮换队伍，镜牢任务不会启动</Text>
            }
          >
            <Each of={rotation()} key={(t) => `rot-${t.id}`}>
              {(t, idx) => (
                <View class="flex-row items-center gap-1.5">
                  <If when={idx() > 0}>
                    <Text class="text-[11px] text-muted-foreground">→</Text>
                  </If>
                  <Button
                    accessibilityLabel={`编辑 ${t().name}`}
                    onPress={() => openEditTeam(t())}
                    class="px-2 py-0.5 rounded-[5px] bg-accent hover:opacity-85"
                  >
                    <Text class="text-[12px] font-medium text-accent-foreground">
                      {`#${String(t().number).padStart(2, "0")} ${t().name}`}
                    </Text>
                  </Button>
                </View>
              )}
            </Each>
          </If>
        </View>

        {/* 1-40 Slot Map (8x5) */}
        <SectionBlock>
          <Text class="px-0.5 text-[12px] leading-[16px] text-muted-foreground">
            编队位（游戏内 1–40，点击空位新建 / 点击已用格编辑）
          </Text>
          <View class="flex-row flex-wrap gap-1.5">
            <Each of={slots} key={(n) => `slot-${n}`}>
              {(num) => {
                const found = () => teams().find((t) => t.number === num());
                return (
                  <Button
                    testID={`slot-${num()}`}
                    accessibilityLabel={found() ? `编队 ${num()} ${found()!.name}` : `空编队位 ${num()}`}
                    onPress={() => (found() ? openEditTeam(found()!) : openNewTeam(num()))}
                    class={`w-[11.5%] min-w-[64px] px-1.5 py-1.5 rounded-[6px] border items-start gap-0.5 ${
                      found()
                        ? "bg-card border-primary/35 hover:bg-accent/50"
                        : "bg-white/40 dark:bg-white/[0.02] border-black/[0.06] dark:border-white/[0.06] hover:bg-white/75 dark:hover:bg-white/[0.06]"
                    }`}
                  >
                    <View class="w-full flex-row items-center justify-between">
                      <Text
                        class="text-[10px] leading-[13px] font-semibold text-muted-foreground"
                        style={{ fontVariant: ["tabular-nums"] }}
                      >
                        {`#${String(num()).padStart(2, "0")}`}
                      </Text>
                      <If when={Boolean(found())}>
                        <View class={`size-1.5 rounded-full ${PURPOSE_DOT[found()!.purpose]}`} />
                      </If>
                    </View>
                    <Text
                      class={`text-[11px] leading-[14px] ${found() ? "text-foreground" : "text-muted-foreground/60"}`}
                      style={{ numberOfLines: 1 }}
                    >
                      {found() ? found()!.name : "未配置"}
                    </Text>
                  </Button>
                );
              }}
            </Each>
          </View>
        </SectionBlock>

        {/* Configured team cards */}
        <SectionBlock>
          <Text class="px-0.5 text-[12px] leading-[16px] text-muted-foreground">
            {`已配置队伍（${filtered().length}）`}
          </Text>
          <View class="flex-row flex-wrap gap-2.5">
            <Each of={filtered()} key={(t) => t.id}>
              {(team) => (
                <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[260px] p-3 gap-2`}>
                  <View class="flex-row items-start justify-between gap-2">
                    <View class="gap-0.5 flex-1 min-w-0">
                      <Text class="text-[14px] leading-[20px] font-semibold text-foreground" style={{ numberOfLines: 1 }}>
                        {`#${String(team().number).padStart(2, "0")} ${team().name}`}
                      </Text>
                      <View class="flex-row flex-wrap items-center gap-1">
                        <StatusBadge text={PURPOSE_LABELS[team().purpose]} tone="info" textClass="text-[10px] leading-[14px]" />
                        <StatusBadge text={SYSTEM_LABELS[team().system]} tone="neutral" textClass="text-[10px] leading-[14px]" />
                        <If when={team().queuePosition > 0}>
                          <StatusBadge text={`轮换 #${team().queuePosition}`} tone="ok" textClass="text-[10px] leading-[14px]" />
                        </If>
                      </View>
                    </View>
                    <If when={team().purpose === "mirror"}>
                      <MiniSwitch
                        label={`轮换 ${team().name}`}
                        checked={team().enabledInRotation}
                        onChange={() => toggleTeamRotation(team().id)}
                      />
                    </If>
                  </View>
                  <Text class="text-[11px] leading-[16px] text-muted-foreground" style={{ numberOfLines: 2 }}>
                    {`来源：${team().source === "code" ? "编队码" : "手动顺序"} · 前排：${team()
                      .frontSinners.map((id) => SINNER_NAME_MAP[id] ?? id)
                      .join("、")}`}
                  </Text>
                  <View class="flex-row justify-end gap-1.5 pt-1 border-t border-black/[0.05] dark:border-white/[0.06]">
                    <ActionButton
                      label="删除"
                      size="xs"
                      variant="ghost"
                      textClass="text-destructive"
                      onPress={() => deletingTeamId.set(team().id)}
                    />
                    <ActionButton
                      label="编辑"
                      size="xs"
                      variant="secondary"
                      onPress={() => openEditTeam(team())}
                    />
                  </View>
                </View>
              )}
            </Each>
          </View>
        </SectionBlock>
      </Scroll>

      <PresetPickerDialog />
      <TeamEditorDialog />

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
