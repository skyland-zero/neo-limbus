import { createMotion, Image, Scroll, signal, Text, View, windowSize, type JSX } from "nsh";
import { Button } from "nsh/base";
import { CATALOG_EGOS, CATALOG_IDENTITIES, identityImageUrl } from "../../catalog";
import {
  afterCompletionOpen,
  afterCompletionSummary,
  cycleShowcaseFavorite,
  dailyStats,
  formatElapsed,
  limbusBackdrop,
  limbusHomePanelCollapsed,
  mirrorHistory,
  openViewer,
  orderedRotationTeams,
  queueEnabled,
  resolvedShowcase,
  resolveShowcaseArtUrl,
  runMetrics,
  selectStats,
  selectTask,
  setAllQueueTasks,
  showcaseDim,
  showcaseFocus,
  showcaseMode,
  showcasePickerOpen,
  startQueue,
  statsSummary,
  stopTask,
  taskStatus,
  taskSummaryLine,
  tasks,
  teams,
  toggleLimbusHomePanel,
  toggleQueueTask,
  toggleShowcaseVariant,
} from "../../store";
import {
  LIMBUS_ASSETS,
  LIMBUS_DIM_OVERLAY,
  LIMBUS_FOCUS_POSITION,
  resolveCurrentSeason,
} from "../../themes/limbus";
import { ActionButton, MiniSwitch, SafeImage } from "../ui";
import { ClockWatermark, HazardStripe, LimbusPanel } from "./LimbusFrame";

const MINI_PHASES = [
  { key: "battleSeconds" as const, bar: "bg-chart-1" },
  { key: "eventSeconds" as const, bar: "bg-chart-2" },
  { key: "shopSeconds" as const, bar: "bg-chart-3" },
  { key: "findRoadSeconds" as const, bar: "bg-chart-4" },
  { key: "otherSeconds" as const, bar: "bg-chart-5" },
];

function LimbusEnter(props: {
  preset: "fadeIn" | "fadeInDown" | "fadeInRight";
  duration?: number;
  class?: string;
  children?: JSX.Element;
}) {
  const motion = createMotion({
    enter: props.preset,
    duration: props.duration ?? 170,
    easing: "easeOut",
  });
  return (
    <View style={motion.style} class={props.class}>
      {props.children}
    </View>
  );
}

export function LimbusHome() {
  const width = () => windowSize().width || 740;
  const isWide = () => width() >= 960;
  const artFailedKey = signal("");
  const seasonDetailOpen = signal(true);
  const seasonInfo = resolveCurrentSeason(CATALOG_IDENTITIES, CATALOG_EGOS);

  const queueTasks = () => tasks.filter((t) => t.queueable);
  const enabledCount = () => queueTasks().filter((t) => queueEnabled()[t.id]).length;
  const summary = () => statsSummary();
  const todayMock = () => dailyStats()[0] ?? { date: "-", exp: 0, thread: 0, mirror: 0, enkephalin: 0, passCoins: 0 };
  const todayMirror = () => summary()?.today.mirror_total ?? todayMock().mirror;
  const todayCoins = () => summary()?.today.pass_coins ?? todayMock().passCoins ?? 0;
  const weekMirror = () =>
    summary()?.week.mirror_total ?? dailyStats().slice(0, 7).reduce((s, d) => s + d.mirror, 0);
  const lastMirror = () => mirrorHistory().find((r) => !r.failed && r.status !== "aborted") ?? null;
  const lastTotal = () => Math.max(1, lastMirror()?.totalSeconds ?? 1);
  const liveStat = () => summary()?.live ?? null;
  const overallPassRate = () => {
    const s = summary();
    if (s) return Math.round(s.mirror.pass_rate);
    const eligible = mirrorHistory().filter((r) => r.status !== "aborted");
    if (eligible.length === 0) return 0;
    return Math.round((eligible.filter((r) => !r.failed).length / eligible.length) * 100);
  };
  const nextTeam = () => orderedRotationTeams()[0] ?? teams()[0] ?? null;

  const sc = () => resolvedShowcase();
  const artKey = () => `${sc().kind}:${sc().id}:${sc().variant}`;
  const artSrc = () => {
    if (artFailedKey() === artKey()) {
      return sc().kind === "identity" ? identityImageUrl(sc().id) : LIMBUS_ASSETS.defaultGacksung;
    }
    return resolveShowcaseArtUrl(sc().kind, sc().id, sc().variant);
  };

  const backdropImg = () => {
    if (limbusBackdrop() === "backdoor") return LIMBUS_ASSETS.mephiBackdoor;
    if (limbusBackdrop() === "mephi") return LIMBUS_ASSETS.mephiBus;
    return null;
  };

  return (
    <View testID="limbus-home" class="flex-1 min-h-0 relative overflow-hidden bg-[#2B2420]">
      {/* Layer 1: Mephistopheles bus interior / backdoor corridor */}
      <If when={backdropImg() !== null}>
        <Image
          src={backdropImg()!}
          class="absolute inset-0 w-full h-full opacity-55"
          style={{ objectFit: "cover" }}
          fadeDuration={0}
        />
      </If>

      {/* Layer 2: Showcase full-art card window (100% vivid, unmasked over character) */}
      <View class="absolute inset-0 overflow-hidden" style={{ pointerEvents: "none" }}>
        <Image
          src={artSrc()}
          class="w-full h-full"
          style={{
            objectFit: "cover",
            objectPosition: LIMBUS_FOCUS_POSITION[showcaseFocus()],
          }}
          fadeDuration={0}
          onError={() => artFailedKey.set(artKey())}
        />
        {/* Gradient only behind right dossier when expanded; zero mask when collapsed */}
        <If when={!limbusHomePanelCollapsed()}>
          <View
            class="absolute inset-0"
            style={{
              backgroundImage: LIMBUS_DIM_OVERLAY[showcaseDim()],
            }}
          />
        </If>
        {/* Minimal bottom edge darkening strictly for floating nameplate contrast */}
        <View
          class="absolute inset-0"
          style={{
            backgroundImage: "linear-gradient(180deg, rgba(46,38,33,0.08) 0%, rgba(46,38,33,0) 14%, rgba(46,38,33,0) 78%, rgba(46,38,33,0.28) 100%)",
          }}
        />
      </View>

      {/* Layer 3: Very faint clock watermark */}
      <ClockWatermark class="absolute top-2 left-2 w-[132px] h-[132px] opacity-20" />

      {/* Foreground interactive stage */}
      <View class="flex-1 min-h-0 flex-row items-stretch justify-between">
        {/* Left/center window showcase area + bottom nameplate */}
        <View class="flex-1 min-w-0 justify-between p-3">
          {/* Top-left floating current season badge (click to toggle details) */}
          <View class="gap-1 items-start self-start">
            <Button
              testID="limbus-season-badge"
              accessibilityLabel={`当前赛季 ${seasonInfo.badgeText}，点击${seasonDetailOpen() ? "收起" : "展开"}详情`}
              onPress={() => seasonDetailOpen.update((v) => !v)}
              class="flex-row items-center gap-1.5 self-start px-2 py-0.5 rounded-[2px] bg-[#342A25]/76 hover:bg-[#42362F]/88 transition-colors"
            >
              <View class="size-1.5 rounded-full bg-[#C93832]" />
              <Text
                class="text-[10px] leading-[13px] text-[#E8E2D8]/92"
                style={{ letterSpacing: 0.6, fontVariant: ["tabular-nums"] }}
              >
                {seasonInfo.badgeText}
              </Text>
            </Button>
            <If when={seasonDetailOpen()}>
              <LimbusEnter preset="fadeInDown" duration={150}>
                <View testID="limbus-season-detail" class="px-2 py-1 rounded-[2px] bg-[#342A25]/82">
                  <Text
                    class="text-[10px] leading-[13px] text-[#E8E2D8]/85"
                    style={{ fontVariant: ["tabular-nums"], numberOfLines: 1 }}
                  >
                    {seasonInfo.detailLine}
                  </Text>
                </View>
              </LimbusEnter>
            </If>
          </View>

          {/* Bottom-left showcase card plaque */}
          <View class="gap-1.5 items-start">
            <LimbusPanel translucent class="px-2.5 py-2 flex-row items-center gap-2.5 self-start">
              <If when={sc().kind !== "custom"}>
                <View class="w-[38px] h-[38px] rounded-[2px] overflow-hidden shrink-0 bg-[#2E2622]">
                  <SafeImage
                    src={identityImageUrl(sc().id)}
                    label={sc().label}
                    class="w-full h-full"
                    objectFit="cover"
                  />
                </View>
              </If>
              <View class="min-w-0 max-w-[190px] gap-0.5">
                <Text
                  class="text-[12.5px] leading-[16px] font-bold text-[#F0EAE0]"
                  style={{ numberOfLines: 1 }}
                >
                  {sc().label}
                </Text>
                <Text
                  class="text-[10.5px] leading-[13px] text-[#D89C98]"
                  style={{ numberOfLines: 1 }}
                >
                  {sc().subLabel}
                </Text>
              </View>
            </LimbusPanel>

            <View class="flex-row items-center gap-1.5">
              <If when={sc().kind === "identity"}>
                <Button
                  testID="home-toggle-variant-btn"
                  accessibilityLabel="切换同步前或同步后卡面"
                  disabled={sc().isBaseIdentity}
                  onPress={toggleShowcaseVariant}
                  class="h-[26px] px-2.5 rounded-[2px] bg-[#3D322C]/88 hover:bg-[#4D4038] disabled:opacity-45 items-center justify-center shrink-0 transition-colors"
                >
                  <Text class="text-[11px] leading-[14px] text-[#E8E2D8]" style={{ numberOfLines: 1 }}>
                    {sc().isBaseIdentity
                      ? "仅初始卡面"
                      : sc().variant === "gacksung"
                        ? "⇄ 同步前"
                        : "⇄ 同步后"}
                  </Text>
                </Button>
              </If>
              <Button
                testID="home-open-showcase-picker-btn"
                accessibilityLabel="更换看板"
                onPress={() => showcasePickerOpen.set(true)}
                class="h-[26px] px-2.5 rounded-[2px] bg-[#5A2D29]/92 hover:bg-[#6E3631] items-center justify-center shrink-0 transition-colors"
                style={{ boxShadow: "0 2px 10px rgba(24,18,14,0.28)" }}
              >
                <Text class="text-[11px] leading-[14px] font-semibold text-[#F5EFE6]" style={{ numberOfLines: 1 }}>
                  更换看板
                </Text>
              </Button>
              <If when={showcaseMode() === "favorites"}>
                <Button
                  accessibilityLabel="切换下一张收藏看板"
                  onPress={cycleShowcaseFavorite}
                  class="h-[26px] px-2 rounded-[2px] bg-[#3D322C]/88 hover:bg-[#4D4038] items-center justify-center shrink-0"
                >
                  <Text class="text-[11px] leading-[14px] text-[#E8E2D8]">⟳</Text>
                </Button>
              </If>
            </View>
          </View>
        </View>

        {/* Right-side compact docked dossier drawer: flush top/bottom/right, zero wasted gaps */}
        <View
          class={`${isWide() ? "w-[320px]" : "w-[244px]"} shrink-0 min-h-0 flex-col justify-end`}
          style={{ pointerEvents: "box-none" }}
        >
          <If when={!limbusHomePanelCollapsed()}>
            <LimbusEnter
              preset="fadeInRight"
              duration={180}
              class="flex-1 min-h-0 flex-col"
            >
              <Scroll
                class="flex-1 min-h-0"
                scrollbar={false}
                style={{
                  backgroundColor: "rgba(48, 40, 35, 0.84)",
                  boxShadow: "inset 1px 0 0 rgba(232, 226, 216, 0.08)",
                }}
                contentClass="pb-0"
              >
                {/* Dossier summary (flush, tight spacing) */}
                <View class="px-2.5 py-2 gap-1.5">
                  <View class="flex-row items-center justify-between gap-2">
                    <View class="flex-row items-center gap-1.5 min-w-0 flex-1">
                      <View
                        class={`w-[3px] h-[13px] shrink-0 ${
                          taskStatus().running ? "bg-[#5E9960]" : "bg-[#C93832]"
                        }`}
                      />
                      <Text class="text-[13px] leading-[17px] font-bold text-[#F0EAE0]" style={{ numberOfLines: 1 }}>
                        {taskStatus().running ? taskStatus().taskName : nextTeam()?.name ?? "今日执勤简报"}
                      </Text>
                    </View>
                    <Button onPress={selectStats} class="px-0.5 hover:opacity-80 shrink-0">
                      <Text class="text-[11px] text-[#DDA6A2]">档案 ›</Text>
                    </Button>
                  </View>

                  <View class="flex-row items-stretch gap-1">
                    <View class="flex-1 rounded-[2px] bg-[#2B231E]/70 px-1.5 py-1">
                      <Text class="text-[9.5px] leading-[12px] text-[#C7BCB0]">
                        {taskStatus().running ? "当前楼层" : "今日镜牢"}
                      </Text>
                      <Text
                        class="text-[16px] leading-[20px] font-bold text-[#F5EFE6]"
                        style={{ fontVariant: ["tabular-nums"] }}
                      >
                        {taskStatus().running
                          ? `F${liveStat()?.floor ?? runMetrics().floor}/${runMetrics().maxFloor}`
                          : `${todayMirror()} 次`}
                      </Text>
                    </View>
                    <View class="flex-1 rounded-[2px] bg-[#2B231E]/70 px-1.5 py-1">
                      <Text class="text-[9.5px] leading-[12px] text-[#C7BCB0]">本周 / XP</Text>
                      <Text
                        class="text-[16px] leading-[20px] font-bold text-[#E8E2D8]"
                        style={{ fontVariant: ["tabular-nums"] }}
                      >
                        {`${weekMirror()} · ${todayCoins()}`}
                      </Text>
                    </View>
                    <View class="flex-1 rounded-[2px] bg-[#2B231E]/70 px-1.5 py-1">
                      <Text class="text-[9.5px] leading-[12px] text-[#C7BCB0]">通关率</Text>
                      <Text
                        class="text-[16px] leading-[20px] font-bold text-[#8AC28C]"
                        style={{ fontVariant: ["tabular-nums"] }}
                      >
                        {`${overallPassRate()}%`}
                      </Text>
                    </View>
                  </View>

                  <If when={lastMirror() !== null}>
                    <View class="gap-0.5">
                      <View class="flex-row items-center justify-between">
                        <Text class="text-[10.5px] leading-[13px] text-[#C7BCB0]" style={{ fontVariant: ["tabular-nums"] }}>
                          {`上次 ${formatElapsed(lastMirror()!.totalSeconds)} · ${lastMirror()!.floorCount} 层（${lastMirror()!.hardMode ? "困难" : "普通"}）`}
                        </Text>
                        <Text class="text-[10.5px] leading-[13px] text-[#C7BCB0]" style={{ fontVariant: ["tabular-nums"] }}>
                          {`商店 ${formatElapsed(lastMirror()!.shopSeconds)}`}
                        </Text>
                      </View>
                      <View class="w-full h-1 rounded-[1px] overflow-hidden flex-row bg-[#4B3F37]">
                        <Each of={MINI_PHASES} key={(p) => p.key}>
                          {(phase) => {
                            const pct = () =>
                              Math.max(0, Math.round(((lastMirror()?.[phase().key] ?? 0) / lastTotal()) * 100));
                            return (
                              <If when={pct() > 0}>
                                <View class={`h-full ${phase().bar}`} style={{ width: `${pct()}%` }} />
                              </If>
                            );
                          }}
                        </Each>
                      </View>
                    </View>
                  </If>
                </View>

                {/* Queue list (flush, compact rows separated by subtle tonal tint) */}
                <View class="border-t border-[#E8E2D8]/8">
                  <View class="px-2.5 pt-1.5 pb-1 flex-row items-center justify-between gap-2">
                    <Text class="text-[12px] font-semibold text-[#E8E2D8]">
                      {`执勤队列（${enabledCount()}/${queueTasks().length}）`}
                    </Text>
                    <View class="flex-row items-center gap-0.5">
                      <ActionButton label="全选" size="xs" variant="ghost" onPress={() => setAllQueueTasks(true)} />
                      <ActionButton label="清空" size="xs" variant="ghost" onPress={() => setAllQueueTasks(false)} />
                    </View>
                  </View>

                  <View class="px-1.5 pb-1">
                    <Each of={queueTasks()} key={(t) => t.id}>
                      {(task, idx) => {
                        const isActive = () => taskStatus().running && taskStatus().taskId === task().id;
                        return (
                          <View
                            class={`flex-row items-center justify-between gap-1.5 px-1.5 py-[3px] rounded-[2px] ${
                              isActive()
                                ? "bg-[#5A2D29]/88"
                                : idx() % 2 === 1
                                  ? "bg-[#FFFFFF]/[0.03]"
                                  : "bg-transparent"
                            }`}
                          >
                            <MiniSwitch
                              testID={`queue-switch-${task().id}`}
                              label={`启用 ${task().name}`}
                              checked={Boolean(queueEnabled()[task().id])}
                              onChange={() => toggleQueueTask(task().id)}
                            />
                            <Button
                              accessibilityLabel={`配置 ${task().name}`}
                              onPress={() => selectTask(task().id)}
                              class="flex-1 min-w-0 flex-row items-center justify-between gap-1.5 hover:opacity-85"
                            >
                              <View class="flex-1 min-w-0">
                                <Text
                                  class="text-[12.5px] leading-[16px] font-medium text-[#E8E2D8]"
                                  style={{ numberOfLines: 1 }}
                                >
                                  {task().name}
                                </Text>
                                <Text
                                  class="text-[10.5px] leading-[14px] text-[#C7BCB0]"
                                  style={{ numberOfLines: 1 }}
                                >
                                  {taskSummaryLine(task())}
                                </Text>
                              </View>
                              <Text class="text-[11px] text-[#D9CFC2] shrink-0">配置 ›</Text>
                            </Button>
                          </View>
                        );
                      }}
                    </Each>
                  </View>

                  <View class="px-2.5 py-1 flex-row items-center justify-between gap-2 bg-[#2D2520]/55">
                    <Text class="text-[11px] text-[#C7BCB0] flex-1" style={{ numberOfLines: 1 }}>
                      {`完成后：${afterCompletionSummary()}`}
                    </Text>
                    <ActionButton
                      testID="home-after-completion-btn"
                      label="配置…"
                      size="xs"
                      variant="ghost"
                      onPress={() => afterCompletionOpen.set(true)}
                    />
                  </View>
                </View>
              </Scroll>
            </LimbusEnter>
          </If>

          {/* Anchored bottom CTA strip: flush when expanded, transparent buttons when collapsed */}
          <View
            class="overflow-hidden shrink-0 transition-colors duration-180 ease-out"
            style={
              limbusHomePanelCollapsed()
                ? { backgroundColor: "rgba(48, 40, 35, 0)" }
                : {
                    backgroundColor: "rgba(48, 40, 35, 0.88)",
                    boxShadow: "inset 1px 0 0 rgba(232, 226, 216, 0.08)",
                  }
            }
          >
            <If
              when={!limbusHomePanelCollapsed()}
              else={<View style={{ height: 3 }} />}
            >
              <HazardStripe height={3} opacity={0.45} />
            </If>
            <View class="p-1.5 flex-row items-center gap-1.5">
              <Button
                testID={limbusHomePanelCollapsed() ? "home-expand-panel-btn" : "home-collapse-panel-btn"}
                accessibilityLabel={limbusHomePanelCollapsed() ? "展开执勤面板" : "收起执勤面板"}
                onPress={toggleLimbusHomePanel}
                class={`w-[72px] h-[32px] rounded-[2px] items-center justify-center shrink-0 transition-all duration-150 ease-out active:scale-[0.97] ${
                  limbusHomePanelCollapsed()
                    ? "bg-[#3D322C]/88 hover:bg-[#4D4038]"
                    : "bg-[#4D4038] hover:bg-[#5C4D43]"
                }`}
                style={
                  limbusHomePanelCollapsed()
                    ? { boxShadow: "0 4px 12px rgba(24, 18, 14, 0.32)" }
                    : undefined
                }
              >
                <Text class="text-[12px] leading-[16px] font-medium text-[#E8E2D8]" style={{ numberOfLines: 1 }}>
                  {limbusHomePanelCollapsed() ? `‹ 面板 (${enabledCount()})` : "收起 ›"}
                </Text>
              </Button>
              <Button
                accessibilityLabel="打开子会话"
                onPress={openViewer}
                class={`w-[52px] h-[32px] rounded-[2px] items-center justify-center shrink-0 transition-all duration-150 ease-out active:scale-[0.97] ${
                  limbusHomePanelCollapsed()
                    ? "bg-[#3D322C]/88 hover:bg-[#4D4038]"
                    : "bg-[#4D4038] hover:bg-[#5C4D43]"
                }`}
                style={
                  limbusHomePanelCollapsed()
                    ? { boxShadow: "0 4px 12px rgba(24, 18, 14, 0.32)" }
                    : undefined
                }
              >
                <Text class="text-[12px] leading-[16px] font-medium text-[#E8E2D8]" style={{ numberOfLines: 1 }}>
                  子会话
                </Text>
              </Button>
              <If
                when={taskStatus().running}
                else={
                  <Button
                    testID="home-start-queue-btn"
                    accessibilityLabel={`出发执行队列（${enabledCount()}）`}
                    onPress={startQueue}
                    class="flex-1 h-[32px] rounded-[2px] items-center justify-center transition-all duration-150 ease-out active:scale-[0.97]"
                    style={{
                      backgroundColor: "#B02A26",
                      backgroundImage: "linear-gradient(180deg, #C2342E 0%, #91201C 100%)",
                      ...(limbusHomePanelCollapsed()
                        ? { boxShadow: "0 4px 12px rgba(24, 18, 14, 0.34)" }
                        : {}),
                    }}
                  >
                    <Text
                      class="text-[13px] leading-[16px] font-bold text-[#F7F1E8]"
                      style={{ letterSpacing: 0.6 }}
                    >
                      {`▶ 出发（${enabledCount()}）`}
                    </Text>
                  </Button>
                }
              >
                <Button
                  accessibilityLabel="停止当前任务"
                  onPress={() => stopTask()}
                  class="flex-1 h-[32px] rounded-[2px] bg-[#3D332D] border border-[#CF3E37] hover:bg-[#5A2D29] items-center justify-center transition-all duration-150 ease-out active:scale-[0.97]"
                >
                  <Text class="text-[13px] leading-[16px] font-bold text-[#F08A86]" style={{ letterSpacing: 0.6 }}>
                    ■ 停止任务
                  </Text>
                </Button>
              </If>
            </View>
          </View>
        </View>
      </View>
    </View>
  );
}
