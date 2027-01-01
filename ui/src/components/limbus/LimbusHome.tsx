import { createMotion, effect, Scroll, signal, Text, View, windowSize, type JSX, type NativeComponentRef, type ViewRef } from "nsh";
import { Button } from "nsh/base";
import { CATALOG_EGOS, CATALOG_IDENTITIES } from "../../catalog";
import {
  afterCompletionOpen,
  afterCompletionSummary,
  ambientMotionLevel,
  bindPreviewRef,
  childStage,
  cycleShowcaseFavorite,
  dailyStats,
  dataMode,
  deviceTargetMode,
  formatElapsed,
  limbusHomePanelCollapsed,
  logs,
  mirrorHistory,
  onAgentLog,
  onNativeUiMode,
  onPreviewCreds,
  onPreviewState,
  onPreviewView,
  openViewer,
  orderedRotationTeams,
  previewPaused,
  queueEnabled,
  resolvedShowcase,
  runMetrics,
  runningSummary,
  selectStats,
  selectTask,
  setAllQueueTasks,
  showcaseDim,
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
  LIMBUS_DIM_OVERLAY,
  resolveCurrentSeason,
} from "../../themes/limbus";
import { PreviewNative } from "../MonitorPane";
import { ActionButton, MiniSwitch } from "../ui";
import { ClockSecondHand, ClockWatermark, HazardStripe } from "./LimbusFrame";

const MINI_PHASES = [
  { key: "battleSeconds" as const, bar: "bg-chart-1" },
  { key: "eventSeconds" as const, bar: "bg-chart-2" },
  { key: "shopSeconds" as const, bar: "bg-chart-3" },
  { key: "findRoadSeconds" as const, bar: "bg-chart-4" },
  { key: "otherSeconds" as const, bar: "bg-chart-5" },
];

const AMBIENT_MOTES = [
  { left: "6%", bottom: "12%", size: 3.5, color: "rgba(248, 220, 158, 0.94)", glow: "rgba(244, 210, 136, 0.72)", duration: 7600, delay: 0, rise: -230, drift: 26, peak: 0.76 },
  { left: "14%", bottom: "20%", size: 2.5, color: "rgba(226, 98, 86, 0.90)", glow: "rgba(206, 58, 50, 0.68)", duration: 9200, delay: 1400, rise: -265, drift: -22, peak: 0.68 },
  { left: "22%", bottom: "8%", size: 4, color: "rgba(250, 226, 174, 0.92)", glow: "rgba(244, 212, 144, 0.74)", duration: 8400, delay: 2800, rise: -245, drift: 20, peak: 0.78 },
  { left: "31%", bottom: "18%", size: 3, color: "rgba(246, 218, 156, 0.88)", glow: "rgba(244, 210, 136, 0.62)", duration: 10100, delay: 700, rise: -210, drift: -18, peak: 0.64 },
  { left: "39%", bottom: "10%", size: 3, color: "rgba(224, 102, 92, 0.88)", glow: "rgba(206, 58, 50, 0.60)", duration: 8900, delay: 3900, rise: -255, drift: 24, peak: 0.66 },
  { left: "47%", bottom: "24%", size: 4.5, color: "rgba(252, 232, 184, 0.92)", glow: "rgba(244, 214, 152, 0.70)", duration: 9800, delay: 2100, rise: -220, drift: -16, peak: 0.72 },
  { left: "54%", bottom: "12%", size: 2.5, color: "rgba(246, 218, 156, 0.86)", glow: "rgba(244, 210, 136, 0.58)", duration: 8200, delay: 4600, rise: -275, drift: 18, peak: 0.60 },
  { left: "62%", bottom: "20%", size: 3.5, color: "rgba(228, 108, 96, 0.88)", glow: "rgba(206, 58, 50, 0.62)", duration: 10600, delay: 1100, rise: -205, drift: -24, peak: 0.66 },
  { left: "68%", bottom: "8%", size: 3, color: "rgba(248, 222, 162, 0.90)", glow: "rgba(244, 212, 144, 0.66)", duration: 9000, delay: 3300, rise: -260, drift: 14, peak: 0.70 },
  { left: "76%", bottom: "26%", size: 4, color: "rgba(250, 228, 178, 0.88)", glow: "rgba(244, 214, 152, 0.64)", duration: 8600, delay: 5400, rise: -215, drift: -20, peak: 0.62 },
  { left: "83%", bottom: "14%", size: 2.5, color: "rgba(226, 98, 86, 0.86)", glow: "rgba(206, 58, 50, 0.58)", duration: 11200, delay: 1900, rise: -240, drift: 16, peak: 0.58 },
  { left: "90%", bottom: "22%", size: 3.5, color: "rgba(248, 220, 158, 0.88)", glow: "rgba(244, 210, 136, 0.62)", duration: 9400, delay: 4100, rise: -225, drift: -14, peak: 0.64 },
] as const;

const AMBIENT_BOKEH = [
  { left: "12%", bottom: "16%", size: 16, color: "rgba(244, 212, 146, 0.28)", glow: "rgba(244, 210, 136, 0.34)", duration: 13500, delay: 0, rise: -95, drift: 28, peak: 0.24 },
  { left: "34%", bottom: "26%", size: 22, color: "rgba(218, 92, 82, 0.24)", glow: "rgba(204, 62, 54, 0.30)", duration: 15800, delay: 2400, rise: -115, drift: -24, peak: 0.20 },
  { left: "56%", bottom: "12%", size: 14, color: "rgba(250, 226, 174, 0.28)", glow: "rgba(244, 214, 152, 0.32)", duration: 12400, delay: 4200, rise: -85, drift: 22, peak: 0.22 },
  { left: "78%", bottom: "20%", size: 18, color: "rgba(232, 122, 102, 0.22)", glow: "rgba(206, 72, 62, 0.26)", duration: 14600, delay: 1200, rise: -105, drift: -26, peak: 0.18 },
] as const;

function AmbientMote(props: (typeof AMBIENT_MOTES)[number] & { boost: number }) {
  const motion = createMotion({
    initial: { opacity: 0, translateY: 0, translateX: 0 },
  });
  effect(() => {
    const p = Math.min(0.95, props.peak * props.boost);
    void motion.play({
      keyframes: {
        opacity: [0, p, p * 0.72, 0],
        translateY: [0, props.rise],
        translateX: [0, props.drift, props.drift * -0.35],
      },
      duration: props.duration,
      delay: props.delay,
      easing: "easeInOut",
      iterations: "infinite",
      frameRate: 24,
    });
  });
  return (
    <View
      class="absolute rounded-full"
      style={{
        left: props.left,
        bottom: props.bottom,
        width: props.size,
        height: props.size,
        backgroundColor: props.color,
        boxShadow: `0 0 ${Math.round(props.size * 3.2)}px ${props.glow}`,
        pointerEvents: "none",
        ...motion.style,
      }}
    />
  );
}

function AmbientBokeh(props: (typeof AMBIENT_BOKEH)[number] & { boost: number }) {
  const motion = createMotion({
    initial: { opacity: 0, translateY: 0, translateX: 0 },
  });
  effect(() => {
    const p = Math.min(0.45, props.peak * props.boost);
    void motion.play({
      keyframes: {
        opacity: [0, p, p * 0.65, 0],
        translateY: [0, props.rise],
        translateX: [0, props.drift],
      },
      duration: props.duration,
      delay: props.delay,
      easing: "easeInOut",
      iterations: "infinite",
      frameRate: 24,
    });
  });
  return (
    <View
      class="absolute rounded-full"
      style={{
        left: props.left,
        bottom: props.bottom,
        width: props.size,
        height: props.size,
        backgroundColor: props.color,
        boxShadow: `0 0 ${Math.round(props.size * 1.4)}px ${props.glow}`,
        pointerEvents: "none",
        ...motion.style,
      }}
    />
  );
}

function AmbientLightLayers(props: { rich: boolean }) {
  const ray1 = createMotion({ initial: { opacity: 0.08, translateX: -28, rotate: -18 } });
  const ray2 = createMotion({ initial: { opacity: 0.05, translateX: 20, rotate: -18 } });
  const sweep = createMotion({ initial: { opacity: 0, translateX: -480, rotate: -16 } });
  const vignette = createMotion({ initial: { opacity: 0.14 } });

  effect(() => {
    const rich = props.rich;
    void ray1.play({
      keyframes: {
        opacity: rich ? [0.10, 0.24, 0.10] : [0.06, 0.16, 0.06],
        translateX: [-32, 34],
        rotate: [-18, -18],
      },
      duration: rich ? 8800 : 11200,
      easing: "easeInOut",
      iterations: "infinite",
      direction: "alternate",
      frameRate: 24,
    });
    void ray2.play({
      keyframes: {
        opacity: rich ? [0.06, 0.18, 0.06] : [0.04, 0.11, 0.04],
        translateX: [28, -28],
        rotate: [-18, -18],
      },
      duration: rich ? 10400 : 13600,
      delay: 1400,
      easing: "easeInOut",
      iterations: "infinite",
      direction: "alternate",
      frameRate: 24,
    });
    // Mephistopheles passing bus-window lamp glow sweeping across every ~8.5s
    void sweep.play({
      keyframes: {
        opacity: rich ? [0, 0, 0.24, 0, 0] : [0, 0, 0.16, 0, 0],
        translateX: [-480, -320, 460, 1180, 1180],
        rotate: [-16, -16, -16, -16, -16],
      },
      duration: rich ? 7200 : 8800,
      easing: "easeInOut",
      iterations: "infinite",
      frameRate: 24,
    });
    // Subtle breathing warm-crimson cabin vignette
    void vignette.play({
      keyframes: {
        opacity: rich ? [0.16, 0.36, 0.16] : [0.10, 0.24, 0.10],
      },
      duration: rich ? 5800 : 7400,
      easing: "easeInOut",
      iterations: "infinite",
      frameRate: 20,
    });
  });

  return (
    <View class="absolute inset-0 overflow-hidden" style={{ pointerEvents: "none" }}>
      {/* Diagonal warm-gold God Rays */}
      <View
        class="absolute -top-28 -bottom-28 w-[220px]"
        style={{
          left: "14%",
          backgroundImage:
            "linear-gradient(90deg, rgba(246,214,148,0) 0%, rgba(246,214,148,0.42) 50%, rgba(246,214,148,0) 100%)",
          ...ray1.style,
        }}
      />
      <View
        class="absolute -top-28 -bottom-28 w-[160px]"
        style={{
          left: "48%",
          backgroundImage:
            "linear-gradient(90deg, rgba(226,118,98,0) 0%, rgba(232,162,126,0.34) 50%, rgba(226,118,98,0) 100%)",
          ...ray2.style,
        }}
      />
      {/* Passing bus-window amber lamp sweep */}
      <View
        class="absolute -top-32 -bottom-32 w-[280px]"
        style={{
          left: 0,
          backgroundImage:
            "linear-gradient(90deg, rgba(244,186,112,0) 0%, rgba(248,208,142,0.52) 45%, rgba(212,92,76,0.32) 70%, rgba(212,92,76,0) 100%)",
          ...sweep.style,
        }}
      />
      {/* Subtle breathing warm-crimson bottom/edge vignette */}
      <View
        class="absolute inset-0"
        style={{
          backgroundImage:
            "linear-gradient(180deg, rgba(168,42,36,0.22) 0%, rgba(46,38,33,0) 24%, rgba(46,38,33,0) 70%, rgba(128,34,28,0.40) 100%)",
          ...vignette.style,
        }}
      />
    </View>
  );
}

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

function stripLogPrefix(message: string, taskName: string): string {
  const trimmed = message.trim();
  if (taskName) {
    const prefix = `[${taskName}]`;
    if (trimmed.startsWith(prefix)) {
      return trimmed.slice(prefix.length).trim();
    }
  }
  return trimmed;
}

function RunningStatusPill() {
  let rowRef: ViewRef | null = null;
  let mountedPreviewNode: NativeComponentRef | null = null;
  const st = () => taskStatus();
  const rs = () => runningSummary();
  const isConnected = () => childStage() === "connected";
  const useNativePreview = () => dataMode() === "real" && deviceTargetMode() === "pc";
  const previewFallbackText = () => {
    if (dataMode() === "mock") return "Mock 预览";
    if (deviceTargetMode() !== "pc") return "实时预览";
    if (previewPaused()) return "已暂停";
    if (childStage() === "connecting" || childStage() === "starting" || childStage() === "logging_in") {
      return "连接中";
    }
    return "无画面";
  };
  const badgeText = () => {
    if (rs().isMirror) return rs().compactMetric;
    if (rs().isCounting) return rs().metricValue;
    return "";
  };
  const tickerText = () => {
    const list = logs();
    if (list.length > 0) {
      const cleaned = stripLogPrefix(list[list.length - 1]!.message, st().taskName);
      if (cleaned) return cleaned;
    }
    return st().stage || "执行中";
  };

  const taskMotion = createMotion();
  const tickerMotion = createMotion();
  let lastTaskKey = "";
  let lastTicker = "";

  effect(() => {
    const key = `${st().taskId}|${rs().isQueue ? "q" : "s"}|${Boolean(badgeText())}`;
    if (lastTaskKey && key !== lastTaskKey) {
      rowRef?.animateLayout({ type: "spring", springDamping: 0.88, duration: 220 });
      void taskMotion.play("fadeIn", { duration: 180, easing: "easeOut" });
    }
    lastTaskKey = key;
  });

  effect(() => {
    const text = tickerText();
    if (lastTicker && text !== lastTicker) {
      void tickerMotion.play("fadeInUp", { duration: 200, easing: "easeOut" });
    }
    lastTicker = text;
  });

  return (
    <LimbusEnter preset="fadeInDown" duration={160} class="w-full max-w-[388px]">
      <Button
        testID="home-running-status-pill"
        accessibilityLabel="查看实时预览与任务日志"
        onPress={() => {
          selectTask("preview");
        }}
        class="w-full pl-1.5 pr-2.5 py-1.5 rounded-[2px] bg-[#2E2621]/82 hover:bg-[#42362F]/88 flex-row items-center gap-2.5 overflow-hidden transition-colors duration-150 ease-out active:scale-[0.98]"
        style={{
          backdropFilter: "blur(20px) saturate(1.18)",
          backgroundImage:
            "linear-gradient(180deg, rgba(255, 248, 240, 0.06) 0%, rgba(255, 248, 240, 0) 60%)",
          boxShadow:
            "inset 0 1px 0 rgba(255, 248, 240, 0.16), inset 0 0 0 1px rgba(255, 248, 240, 0.07), 0 4px 12px rgba(20, 14, 10, 0.30)",
        }}
      >
        <View
          testID="home-running-preview-thumb"
          class="w-[112px] h-[63px] shrink-0 rounded-[2px] overflow-hidden bg-[#120F0D] border border-[#E8E2D8]/16 relative"
        >
          <If when={useNativePreview()}>
            <PreviewNative
              ref={(node) => {
                if (node) mountedPreviewNode = node;
                bindPreviewRef(node, node ? undefined : mountedPreviewNode);
                if (!node) mountedPreviewNode = null;
              }}
              previewActive={!previewPaused()}
              onState={onPreviewState}
              onView={onPreviewView}
              onCreds={onPreviewCreds}
              onAgentLog={onAgentLog}
              onUiMode={onNativeUiMode}
              style={{ position: "absolute", top: 0, left: 0, right: 0, bottom: 0 }}
            />
          </If>
          <If when={!useNativePreview() || !isConnected() || previewPaused()}>
            <View
              class="absolute inset-0 items-center justify-center bg-[#1A1512]/82"
              style={{ pointerEvents: "none" }}
            >
              <Text class="text-[10px] leading-[12px] text-[#C7BCB0]">
                {previewFallbackText()}
              </Text>
            </View>
          </If>
        </View>

        <View class="flex-1 min-w-0 h-[63px] flex-col justify-start gap-1 overflow-hidden">
          <View
            ref={(node) => {
              rowRef = node;
            }}
            class="w-full min-w-0 shrink-0 flex-row items-center gap-1.5 overflow-hidden"
          >
            <View class="size-1.5 rounded-full bg-[#67A86A] shrink-0" />
            <View style={taskMotion.style} class="flex-1 min-w-0 flex-row items-center gap-1.5 overflow-hidden">
              <Text
                class="text-[11px] leading-[14px] font-medium text-[#F0EAE1] shrink-0"
                style={{ numberOfLines: 1 }}
              >
                {st().taskName || "任务执行中"}
              </Text>
              <If when={rs().isQueue}>
                <Text
                  class="text-[11px] leading-[14px] font-medium text-[#DDA6A2] shrink-0"
                  style={{ fontVariant: ["tabular-nums"] }}
                >
                  {rs().queueLabel}
                </Text>
              </If>
              <If when={Boolean(badgeText())}>
                <Text
                  class="text-[11px] leading-[14px] font-medium text-[#8AC28C] shrink-0"
                  style={{ fontVariant: ["tabular-nums"], numberOfLines: 1 }}
                >
                  {badgeText()}
                </Text>
              </If>
            </View>
            <Text
              class="text-[11px] leading-[14px] text-[#C7BCB0] shrink-0"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {formatElapsed(runMetrics().elapsedSec)}
            </Text>
          </View>
          <View class="flex-1 min-h-0 w-full min-w-0 overflow-hidden pl-3">
            <View style={tickerMotion.style} class="w-full min-w-0">
              <Text
                class="text-[11px] leading-[14px] text-[#D8CEC2]"
                style={{ numberOfLines: 3 }}
              >
                {tickerText()}
              </Text>
            </View>
          </View>
        </View>
      </Button>
    </LimbusEnter>
  );
}

export function LimbusHome() {
  const width = () => windowSize().width || 740;
  const isWide = () => width() >= 960;
  const seasonDetailOpen = signal(false);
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
  const rs = () => runningSummary();
  const motionLevel = () => ambientMotionLevel();
  const isAmbientOn = () => motionLevel() !== "off";
  const isAmbientRich = () => motionLevel() === "rich";
  const clockMotion = createMotion();
  const handMotion = createMotion();
  effect(() => {
    const level = motionLevel();
    if (level !== "off") {
      const rich = level === "rich";
      void clockMotion.play({
        keyframes: { rotate: [0, 360] },
        duration: rich ? 64000 : 90000,
        easing: "linear",
        iterations: "infinite",
        frameRate: 24,
      });
      void handMotion.play({
        keyframes: { rotate: [0, 360] },
        duration: rich ? 16000 : 24000,
        easing: "linear",
        iterations: "infinite",
        frameRate: 24,
      });
    } else {
      clockMotion.stop();
      handMotion.stop();
    }
  });

  return (
    <View testID="limbus-home" class="flex-1 min-h-0 relative overflow-hidden bg-transparent">
      {/* Subtle right-side dim behind expanded drawer + bottom legibility vignette over shell backdrop */}
      <View class="absolute inset-0 overflow-hidden" style={{ pointerEvents: "none" }}>
        <If when={!limbusHomePanelCollapsed()}>
          <View
            class="absolute inset-0"
            style={{
              backgroundImage: LIMBUS_DIM_OVERLAY[showcaseDim()],
            }}
          />
        </If>
        <View
          class="absolute inset-0"
          style={{
            backgroundImage: "linear-gradient(180deg, rgba(46,38,33,0.06) 0%, rgba(46,38,33,0) 14%, rgba(46,38,33,0) 78%, rgba(46,38,33,0.26) 100%)",
          }}
        />
      </View>

      {/* Layer 3: God rays, passing bus-window lamp sweep, breathing vignette, embers/bokeh & Dante clock */}
      <If when={isAmbientOn()}>
        <AmbientLightLayers rich={isAmbientRich()} />
        <View class="absolute inset-0 overflow-hidden" style={{ pointerEvents: "none" }}>
          <Each of={AMBIENT_BOKEH} key={(b) => `bk-${b.left}-${b.delay}`}>
            {(b) => <AmbientBokeh {...b()} boost={isAmbientRich() ? 1.35 : 1.0} />}
          </Each>
          <Each of={AMBIENT_MOTES} key={(m) => `mt-${m.left}-${m.delay}`}>
            {(m) => <AmbientMote {...m()} boost={isAmbientRich() ? 1.25 : 1.0} />}
          </Each>
        </View>
      </If>
      <View
        class="absolute -top-14 -left-14 w-[268px] h-[268px]"
        style={{
          pointerEvents: "none",
          opacity: isAmbientRich() ? 0.42 : isAmbientOn() ? 0.30 : 0.16,
        }}
      >
        <View class="absolute inset-0" style={clockMotion.style}>
          <ClockWatermark class="w-full h-full" />
        </View>
        <View class="absolute inset-0" style={handMotion.style}>
          <ClockSecondHand class="w-full h-full" />
        </View>
      </View>

      {/* Foreground interactive stage */}
      <View class="flex-1 min-h-0 flex-row items-stretch justify-between">
        {/* Left/center window showcase area + single-row bottom strip aligned with right CTA */}
        <View class="flex-1 min-w-0 justify-between pt-2.5 px-2 pb-1.5">
          {/* Top-left floating current season badge (click to toggle details) */}
          <View class="gap-1 items-start self-stretch">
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

            {/* Lightweight running task pill (only visible while a task is running) */}
            <If when={taskStatus().running}>
              <RunningStatusPill />
            </If>
          </View>

          {/* Bottom-left frameless gallery label: click name to change showcase, ⇄ to toggle phase */}
          <View class="flex-row items-center gap-1 min-w-0 max-w-full">
            <Button
              testID="home-open-showcase-picker-btn"
              accessibilityLabel={`${sc().label}（${sc().subLabel}），点击更换看板`}
              onPress={() => showcasePickerOpen.set(true)}
              class="h-[32px] px-1.5 rounded-[2px] bg-transparent hover:bg-[#342A25]/45 flex-row items-center shrink min-w-0 transition-all duration-150 ease-out active:scale-[0.98]"
            >
              <Text
                class="text-[12.5px] leading-[16px] font-bold text-[#F5EFE6] shrink min-w-0"
                style={{
                  numberOfLines: 1,
                  textShadow: "0 1px 4px rgba(0, 0, 0, 0.78), 0 0 10px rgba(0, 0, 0, 0.48)",
                }}
              >
                {sc().label}
              </Text>
            </Button>

            <If when={sc().kind === "identity" && !sc().isBaseIdentity}>
              <Button
                testID="home-toggle-variant-btn"
                accessibilityLabel={sc().variant === "gacksung" ? "切换为同步前卡面" : "切换为同步后卡面"}
                onPress={toggleShowcaseVariant}
                class="h-[28px] px-1.5 rounded-[2px] bg-transparent hover:bg-[#342A25]/45 items-center justify-center shrink-0 transition-all duration-150 ease-out active:scale-[0.94]"
              >
                <Text
                  class="text-[12px] leading-[14px] text-[#F0EAE1]/90"
                  style={{
                    textShadow: "0 1px 4px rgba(0, 0, 0, 0.78), 0 0 10px rgba(0, 0, 0, 0.48)",
                  }}
                >
                  ⇄
                </Text>
              </Button>
            </If>
            <If when={showcaseMode() === "favorites"}>
              <Button
                accessibilityLabel="切换下一张收藏看板"
                onPress={cycleShowcaseFavorite}
                class="h-[28px] px-1.5 rounded-[2px] bg-transparent hover:bg-[#342A25]/45 items-center justify-center shrink-0 transition-all duration-150 ease-out active:scale-[0.94]"
              >
                <Text
                  class="text-[12px] leading-[14px] text-[#F0EAE1]/90"
                  style={{
                    textShadow: "0 1px 4px rgba(0, 0, 0, 0.78), 0 0 10px rgba(0, 0, 0, 0.48)",
                  }}
                >
                  ⟳
                </Text>
              </Button>
            </If>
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
                  backdropFilter: "blur(28px) saturate(1.12)",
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
                        {taskStatus().running
                          ? rs().isQueue
                            ? `${taskStatus().taskName} · ${rs().queueLabel}`
                            : taskStatus().taskName
                          : nextTeam()?.name ?? "今日执勤简报"}
                      </Text>
                    </View>
                    <Button onPress={selectStats} class="px-0.5 hover:opacity-80 shrink-0">
                      <Text class="text-[11px] text-[#DDA6A2]">档案 ›</Text>
                    </Button>
                  </View>

                  <View class="flex-row items-stretch gap-1">
                    <View class="flex-1 rounded-[2px] bg-[#2B231E]/70 px-1.5 py-1">
                      <Text class="text-[9.5px] leading-[12px] text-[#C7BCB0]">
                        {taskStatus().running ? rs().metricLabel : "今日镜牢"}
                      </Text>
                      <Text
                        class="text-[16px] leading-[20px] font-bold text-[#F5EFE6]"
                        style={{ fontVariant: ["tabular-nums"], numberOfLines: 1 }}
                      >
                        {taskStatus().running
                          ? rs().metricValue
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

                  <If
                    when={taskStatus().running && !rs().isMirror}
                    else={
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
                    }
                  >
                    <View class="gap-1">
                      <View class="flex-row items-center justify-between gap-2">
                        <Text class="text-[10.5px] leading-[13px] text-[#E8E2D8] flex-1" style={{ numberOfLines: 1 }}>
                          {taskStatus().stage || "执行中"}
                        </Text>
                        <Text class="text-[10.5px] leading-[13px] text-[#C7BCB0] shrink-0" style={{ fontVariant: ["tabular-nums"] }}>
                          {formatElapsed(runMetrics().elapsedSec)}
                        </Text>
                      </View>
                      <View class="w-full h-1 rounded-[1px] overflow-hidden bg-[#4B3F37]">
                        <View
                          class="h-full bg-[#67A86A] transition-all duration-300 ease-out"
                          style={{ width: `${Math.max(0, Math.min(100, taskStatus().progress ?? 0))}%` }}
                        />
                      </View>
                    </View>
                  </If>
                </View>

                {/* Queue list (flush, compact rows separated by subtle tonal tint) */}
                <View class="border-t border-[#E8E2D8]/8">
                  <View class="px-2.5 pt-1.5 pb-1 flex-row items-center justify-between gap-2">
                    <Text class="text-[12px] font-semibold text-[#E8E2D8]">
                      {rs().isQueue
                        ? `执勤队列 · ${rs().queueLabel}`
                        : `执勤队列（${enabledCount()}/${queueTasks().length}）`}
                    </Text>
                    <View class="flex-row items-center gap-0.5">
                      <ActionButton label="全选" size="xs" variant="ghost" onPress={() => setAllQueueTasks(true)} />
                      <ActionButton label="清空" size="xs" variant="ghost" onPress={() => setAllQueueTasks(false)} />
                    </View>
                  </View>
                  <If when={taskStatus().running && !rs().isQueue}>
                    <View class="px-2.5 pb-1">
                      <Text class="text-[10.5px] leading-[14px] text-[#DDA6A2]">
                        {`当前为单任务执行：${taskStatus().taskName}`}
                      </Text>
                    </View>
                  </If>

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
                ? { backgroundColor: "rgba(44, 36, 31, 0)" }
                : {
                    backdropFilter: "blur(28px) saturate(1.12)",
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
                    ? "bg-[#2E2621]/68 hover:bg-[#4A3E36]/78"
                    : "bg-[#4D4038] hover:bg-[#5C4D43]"
                }`}
                style={
                  limbusHomePanelCollapsed()
                    ? {
                        backdropFilter: "blur(16px) saturate(1.18)",
                        backgroundImage:
                          "linear-gradient(180deg, rgba(255, 248, 240, 0.08) 0%, rgba(255, 248, 240, 0) 55%)",
                        boxShadow:
                          "inset 0 1px 0 rgba(255, 248, 240, 0.22), inset 0 0 0 1px rgba(255, 248, 240, 0.09), 0 4px 12px rgba(20, 14, 10, 0.30)",
                      }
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
                    ? "bg-[#2E2621]/68 hover:bg-[#4A3E36]/78"
                    : "bg-[#4D4038] hover:bg-[#5C4D43]"
                }`}
                style={
                  limbusHomePanelCollapsed()
                    ? {
                        backdropFilter: "blur(16px) saturate(1.18)",
                        backgroundImage:
                          "linear-gradient(180deg, rgba(255, 248, 240, 0.08) 0%, rgba(255, 248, 240, 0) 55%)",
                        boxShadow:
                          "inset 0 1px 0 rgba(255, 248, 240, 0.22), inset 0 0 0 1px rgba(255, 248, 240, 0.09), 0 4px 12px rgba(20, 14, 10, 0.30)",
                      }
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
                    style={
                      limbusHomePanelCollapsed()
                        ? {
                            backgroundColor: "rgba(176, 42, 38, 0.86)",
                            backdropFilter: "blur(16px) saturate(1.18)",
                            backgroundImage:
                              "linear-gradient(180deg, rgba(255, 232, 224, 0.16) 0%, rgba(200, 56, 50, 0.10) 45%, rgba(145, 32, 28, 0.28) 100%)",
                            boxShadow:
                              "inset 0 1px 0 rgba(255, 232, 224, 0.30), inset 0 0 0 1px rgba(255, 224, 214, 0.14), 0 4px 14px rgba(20, 12, 10, 0.34)",
                          }
                        : {
                            backgroundColor: "#B02A26",
                            backgroundImage: "linear-gradient(180deg, #C2342E 0%, #91201C 100%)",
                          }
                    }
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
                  testID="home-stop-btn"
                  accessibilityLabel={rs().stopAriaLabel}
                  onPress={() => stopTask()}
                  class={`flex-1 h-[32px] rounded-[2px] border items-center justify-center transition-all duration-150 ease-out active:scale-[0.97] ${
                    limbusHomePanelCollapsed()
                      ? "bg-[#3B2624]/72 border-[#CF3E37]/80 hover:bg-[#5A2D29]/82"
                      : "bg-[#3D332D] border-[#CF3E37] hover:bg-[#5A2D29]"
                  }`}
                  style={
                    limbusHomePanelCollapsed()
                      ? {
                          backdropFilter: "blur(16px) saturate(1.18)",
                          backgroundImage:
                            "linear-gradient(180deg, rgba(255, 220, 214, 0.10) 0%, rgba(255, 220, 214, 0) 55%)",
                          boxShadow:
                            "inset 0 1px 0 rgba(255, 212, 206, 0.24), 0 4px 12px rgba(20, 12, 10, 0.32)",
                        }
                      : undefined
                  }
                >
                  <Text class="text-[13px] leading-[16px] font-bold text-[#F08A86]" style={{ letterSpacing: 0.6 }}>
                    {`■ ${rs().stopButtonLabel}`}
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
