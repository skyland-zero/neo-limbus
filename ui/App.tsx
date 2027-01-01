import { createMotion, effect, Image, mount, nativeComponent, signal, Text, View, windowSize, type ImageAsset, type JSX } from "nsh";
import { Button, Progress, ResizablePanel, ResizablePanelGroup } from "nsh/base";
import { Application, isAvailable as desktopAvailable, Tray, Window } from "nsh/desktop";
import appIcon from "./assets/app_icon.png";
import {
  AfterCompletionDialog,
  CredsDialog,
  ExitDialog,
  LogDetailsDialog,
} from "./src/components/Dialogs";
import { HomeOverview } from "./src/components/HomeOverview";
import { MonitorPane } from "./src/components/MonitorPane";
import { SettingsPage } from "./src/components/SettingsPage";
import { StatsPage } from "./src/components/StatsPage";
import { TaskSidebar } from "./src/components/TaskSidebar";
import { TaskHeader, TaskWorkbench } from "./src/components/TaskWorkbench";
import { TeamsPage } from "./src/components/TeamsPage";
import { ThemePacksPage } from "./src/components/ThemePacksPage";
import { TitleBarBar } from "./src/components/TitleBarBar";
import { ToastHost } from "./src/components/ui";
import { LimbusDock } from "./src/components/limbus/LimbusDock";
import { LimbusHome } from "./src/components/limbus/LimbusHome";
import { LimbusShowcasePicker } from "./src/components/limbus/LimbusShowcasePicker";
import { LimbusTaskStrip } from "./src/components/limbus/LimbusTaskStrip";
import { LimbusTitleBar } from "./src/components/limbus/LimbusTitleBar";
import { identityImageUrl } from "./src/catalog";
import { LIMBUS_ASSETS, LIMBUS_FOCUS_POSITION } from "./src/themes/limbus";
import { initAppUpdater } from "./src/updater";
import type { AgentLogPayload, AgentStatusPayload, NavPage } from "./src/types";
import {
  activePage,
  ambientMotionLevel,
  childStage,
  dataMode,
  exitRequested,
  formatElapsed,
  initUiPrefs,
  limbusBackdrop,
  logs,
  monitorWidth,
  onAgentLog,
  onAgentStatus,
  onNativeUiMode,
  pendingQuit,
  resolvedShowcase,
  resolveShowcaseArtUrl,
  restoreMainWindow,
  runMetrics,
  runningSummary,
  selectedTaskId,
  selectTask,
  showcaseFocus,
  showcaseSwapPrev,
  sidebarCollapsed,
  sidebarWidth,
  stopTask,
  taskStatus,
  uiTheme,
} from "./src/store";

const WIDE_SPLIT_WIDTH = 960;

const AgentEvents = nativeComponent<
  { active?: boolean },
  { agentLog: AgentLogPayload; agentStatus: AgentStatusPayload; uiMode: { mock?: boolean } }
>("neo-limbus.events", {
  props: ["active"],
  events: ["agentLog", "agentStatus", "uiMode"],
});

function TaskStatusBar() {
  const runBarExpanded = signal(false);
  const latestLog = () => {
    const list = logs();
    return list.length > 0 ? list[list.length - 1] : null;
  };
  const recentLogs = () => logs().slice(-4);
  const m = () => runMetrics();
  const st = () => taskStatus();
  const rs = () => runningSummary();

  const openMonitor = () => {
    selectTask("preview");
  };

  return (
    <View
      testID="task-status-bar"
      class="border-t border-border/80 bg-card/90 shrink-0 overflow-hidden"
    >
      <If when={st().progress !== null}>
        <Progress
          value={st().progress ?? 0}
          class="w-full"
          trackClass="h-[2px] w-full bg-foreground/10"
          indicatorClass="h-full bg-primary transition-all duration-300 ease-out"
        />
      </If>

      <View class="min-h-[34px] px-3.5 py-1 flex-row items-center justify-between gap-2">
        <Button
          testID="task-status-bar-toggle"
          accessibilityLabel={runBarExpanded() ? "收起运行进度" : "展开运行进度"}
          onPress={() => runBarExpanded.update((v) => !v)}
          class="flex-1 min-w-0 flex-row items-center gap-1.5 hover:opacity-85 transition-opacity"
        >
          <View class="size-1.5 rounded-full bg-[#16A34A] shrink-0" />
          <Text
            class="text-[12px] leading-[16px] font-semibold text-foreground shrink-0"
            style={{ numberOfLines: 1 }}
          >
            {st().taskName || "任务执行中"}
          </Text>
          <If when={rs().isQueue}>
            <Text
              class="text-[12px] leading-[16px] font-medium text-muted-foreground shrink-0"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {rs().queueLabel}
            </Text>
          </If>
          <Text
            class="text-[12px] leading-[16px] font-semibold text-primary shrink-0"
            style={{ fontVariant: ["tabular-nums"] }}
          >
            {rs().compactMetric}
          </Text>
          <Text
            class="text-[12px] leading-[16px] text-muted-foreground shrink-0"
            style={{ fontVariant: ["tabular-nums"] }}
          >
            {formatElapsed(m().elapsedSec)}
          </Text>
          <If when={!runBarExpanded() && Boolean(latestLog()?.message)}>
            <Text class="text-[12px] leading-[16px] text-muted-foreground shrink-0">·</Text>
            <Text
              class="text-[12px] leading-[16px] text-muted-foreground flex-1 min-w-0"
              style={{ numberOfLines: 1 }}
            >
              {latestLog()?.message ?? ""}
            </Text>
          </If>
          <Text class="text-[11px] leading-[14px] text-muted-foreground shrink-0 pl-0.5">
            {runBarExpanded() ? "▾" : "▴"}
          </Text>
        </Button>

        <View class="flex-row items-center gap-2 shrink-0">
          <Button
            testID="runbar-stop-btn"
            accessibilityLabel="停止当前任务"
            onPress={() => stopTask()}
            class="h-[22px] px-2 rounded-[5px] border border-[#DC2626]/30 bg-[#FEF2F2] hover:bg-[#FEE2E2] dark:bg-[#DC2626]/15 dark:hover:bg-[#DC2626]/25 items-center justify-center transition-colors"
          >
            <Text class="text-[11px] leading-[14px] font-medium text-[#DC2626]">
              {rs().isQueue ? "停止队列" : "停止"}
            </Text>
          </Button>
          <Button
            testID="runbar-monitor-btn"
            accessibilityLabel="打开实时预览"
            onPress={openMonitor}
            class="h-[22px] px-1 items-center justify-center hover:opacity-80 transition-opacity"
          >
            <Text class="text-[12px] leading-[16px] font-medium text-primary">实时预览 ›</Text>
          </Button>
        </View>
      </View>

      <If when={runBarExpanded()}>
        <View class="border-t border-border/70 px-3.5 py-2 gap-1 bg-muted/50">
          <Text class="text-[12px] leading-[16px] text-foreground">
            {`当前阶段：${st().stage || "执行中"}（${Math.round(st().progress ?? 0)}%）`}
          </Text>
          <Each of={recentLogs()} key={(l) => l.id}>
            {(entry) => (
              <View class="flex-row items-center gap-2">
                <Text
                  class="text-[11px] leading-[15px] text-muted-foreground shrink-0 w-[52px]"
                  style={{ fontVariant: ["tabular-nums"] }}
                >
                  {entry().time}
                </Text>
                <Text class="text-[11px] leading-[15px] text-muted-foreground flex-1 min-w-0" style={{ numberOfLines: 1 }}>
                  {entry().message}
                </Text>
              </View>
            )}
          </Each>
        </View>
      </If>
    </View>
  );
}

const NAV_ORDER: readonly NavPage[] = ["home", "task", "teams", "theme-packs", "stats", "settings"];
let lastPageIdx = 0;

function takePageEnterMotion(page: NavPage): "fadeIn" | "fadeInLeft" | "fadeInRight" {
  const idx = NAV_ORDER.indexOf(page);
  const enter = idx > lastPageIdx ? "fadeInRight" : idx < lastPageIdx ? "fadeInLeft" : "fadeIn";
  if (idx >= 0) lastPageIdx = idx;
  return enter;
}

function PageScene(props: { page: NavPage; children?: JSX.Element }) {
  const motion = createMotion({
    enter: takePageEnterMotion(props.page),
    duration: 180,
    easing: "easeOut",
  });
  return (
    <View style={motion.style} class="flex-1 min-h-0 flex-col">
      {props.children}
    </View>
  );
}

function MainPages(props: { wideSplit: () => boolean; isPreviewTask: () => boolean }) {
  return (
    <>
      <If when={activePage() === "teams"}>
        <PageScene page="teams">
          <TeamsPage />
        </PageScene>
      </If>
      <If when={activePage() === "theme-packs"}>
        <PageScene page="theme-packs">
          <ThemePacksPage />
        </PageScene>
      </If>
      <If when={activePage() === "stats"}>
        <PageScene page="stats">
          <StatsPage />
        </PageScene>
      </If>
      <If when={activePage() === "settings"}>
        <PageScene page="settings">
          <SettingsPage />
        </PageScene>
      </If>
      <If when={activePage() === "task"}>
        <PageScene page="task">
          <If
            when={props.isPreviewTask()}
            else={
              <If
                when={props.wideSplit()}
                else={
                  /* Default compact mode (< 960px): direct TaskWorkbench (monitor lives in 实时预览 tab) */
                  <TaskWorkbench />
                }
              >
                {/* Wide three-column mode (>= 960px): Resizable TaskWorkbench + MonitorPane */}
                <ResizablePanelGroup
                  axis="horizontal"
                  handleClass="w-[5px] bg-transparent group-hover:bg-primary/25 transition-colors"
                  onResize={(e) => {
                    if (e.sizes.length >= 2) monitorWidth.set(e.sizes[1]);
                  }}
                >
                  <ResizablePanel minSize={380}>
                    <TaskWorkbench />
                  </ResizablePanel>
                  <ResizablePanel
                    size={monitorWidth()}
                    minSize={260}
                    maxSize={460}
                    class="border-l border-border/70"
                  >
                    <MonitorPane compact={() => true} />
                  </ResizablePanel>
                </ResizablePanelGroup>
              </If>
            }
          >
            <MonitorPane isPreviewTask={() => true} />
          </If>
        </PageScene>
      </If>
    </>
  );
}

function ShowcaseArtLayer(props: {
  src: string | ImageAsset;
  position: string;
  animate: boolean;
  glint: boolean;
  onError: () => void;
}) {
  // Mounted fresh per keyed art change so opacity starts at 0 on frame zero (zero flash).
  const enterMotion = createMotion(
    props.animate
      ? {
          initial: { opacity: 0, scale: 1.08 },
          enter: {
            keyframes: {
              opacity: [0, 1],
              scale: [1.08, 1.0],
            },
            duration: 520,
            easing: "easeOut",
          },
        }
      : undefined,
  );
  const glintMotion = createMotion(
    props.glint
      ? {
          initial: { opacity: 0, translateX: -520, rotate: -22 },
          enter: {
            keyframes: {
              opacity: [0, 0.44, 0],
              translateX: [-520, 920],
              rotate: [-22, -22],
            },
            duration: 760,
            easing: "easeInOut",
          },
        }
      : undefined,
  );
  return (
    <View class="absolute inset-0 overflow-hidden" style={enterMotion.style}>
      <Image
        src={props.src}
        class="w-full h-full"
        style={{
          objectFit: "cover",
          objectPosition: props.position,
        }}
        fadeDuration={0}
        onError={props.onError}
      />
      <If when={props.glint}>
        <View
          class="absolute -top-24 -bottom-24 w-[180px]"
          style={{
            left: 0,
            backgroundImage:
              "linear-gradient(90deg, rgba(255,232,188,0) 0%, rgba(255,236,196,0.62) 48%, rgba(255,250,236,0.86) 52%, rgba(244,196,120,0) 100%)",
            pointerEvents: "none",
            ...glintMotion.style,
          }}
        />
      </If>
    </View>
  );
}

function LimbusShellBackdrop() {
  const artFailedKey = signal("");
  const sc = () => resolvedShowcase();
  const artKey = () => `${sc().kind}:${sc().id}:${sc().variant}`;
  const artSrc = () => {
    if (artFailedKey() === artKey()) {
      return sc().kind === "identity" ? identityImageUrl(sc().id) : LIMBUS_ASSETS.defaultGacksung;
    }
    return resolveShowcaseArtUrl(sc().kind, sc().id, sc().variant);
  };
  const focusPos = () => LIMBUS_FOCUS_POSITION[showcaseFocus()];
  const backdropImg = () => {
    if (limbusBackdrop() === "backdoor") return LIMBUS_ASSETS.mephiBackdoor;
    if (limbusBackdrop() === "mephi") return LIMBUS_ASSETS.mephiBus;
    return null;
  };
  const ambientMotion = createMotion();

  effect(() => {
    const onHome = activePage() === "home";
    const level = ambientMotionLevel();
    if (onHome && level !== "off") {
      const rich = level === "rich";
      void ambientMotion.play({
        keyframes: {
          scale: rich ? [1.07, 1.19] : [1.06, 1.15],
          translateX: rich ? [-26, 26] : [-18, 18],
          translateY: rich ? [-12, 12] : [-8, 8],
        },
        duration: rich ? 9500 : 12000,
        easing: "easeInOut",
        iterations: "infinite",
        direction: "alternate",
        frameRate: 30,
      });
    } else {
      ambientMotion.stop();
    }
  });

  const keyedArt = () => [{ key: artKey(), src: artSrc(), pos: focusPos() }];
  const prevSnapshot = () => showcaseSwapPrev();

  return (
    <View
      class="absolute inset-0 bg-[#2B2420] overflow-hidden"
      style={{ pointerEvents: "none" }}
    >
      <If when={backdropImg() !== null}>
        <Image
          src={backdropImg()!}
          class="absolute inset-0 w-full h-full opacity-55"
          style={{ objectFit: "cover" }}
          fadeDuration={0}
        />
      </If>
      <View class="absolute inset-0" style={ambientMotion.style}>
        <If when={prevSnapshot() !== null}>
          <Image
            src={prevSnapshot()!.src}
            class="absolute inset-0 w-full h-full"
            style={{
              objectFit: "cover",
              objectPosition: prevSnapshot()!.pos,
            }}
            fadeDuration={0}
          />
        </If>
        <Each of={keyedArt()} key={(item) => item.key}>
          {(item) => (
            <ShowcaseArtLayer
              src={item().src}
              position={item().pos}
              animate={prevSnapshot() !== null && ambientMotionLevel() !== "off"}
              glint={prevSnapshot() !== null && ambientMotionLevel() !== "off"}
              onError={() => artFailedKey.set(item().key)}
            />
          )}
        </Each>
      </View>
    </View>
  );
}

let reopenListenerRegistered = false;

function WorkbenchShell() {
  initAppUpdater();
  void initUiPrefs();
  if (desktopAvailable && !reopenListenerRegistered) {
    reopenListenerRegistered = true;
    Application.setQuitMode("explicit");
    Application.on("reopen", () => restoreMainWindow());
  }
  const width = () => windowSize().width || 740;
  const compactSidebar = () => width() < 660;
  const wideSplit = () => width() >= WIDE_SPLIT_WIDTH;
  const showSidebar = () => !compactSidebar() && !sidebarCollapsed();
  const isPreviewTask = () => selectedTaskId() === "preview";

  const showGlobalRunBar = () => {
    if (!taskStatus().running) return false;
    if (activePage() === "task") {
      if (isPreviewTask()) return false;
      if (wideSplit()) return false;
    }
    return true;
  };

  effect(() => {
    if (pendingQuit() && childStage() === "logged_off") {
      Application.quit();
    }
  });

  if (desktopAvailable) {
    effect(() => {
      const st = taskStatus();
      const tooltip = st.running ? `Neo Limbus · 正在运行 ${st.taskName}` : "Neo Limbus";
      Tray.set({
        icon: appIcon,
        tooltip,
        onClick: () => restoreMainWindow(),
        menu: [
          { label: "显示主窗口", onSelect: () => restoreMainWindow() },
          {
            label: "打开实时预览",
            onSelect: () => {
              restoreMainWindow();
              selectTask("preview");
            },
          },
          { type: "separator" },
          {
            label: "退出…",
            onSelect: () => {
              restoreMainWindow();
              exitRequested.set(true);
            },
          },
        ],
      });
    });
  }

  return (
    <If
      when={uiTheme() === "limbus"}
      else={
        <View class={`flex-1 flex-col ${desktopAvailable ? "bg-transparent" : "bg-background"}`}>
          <If when={dataMode() === "real"}>
            <AgentEvents
              onAgentLog={onAgentLog}
              onAgentStatus={onAgentStatus}
              onUiMode={onNativeUiMode}
              style={{ position: "absolute", width: 0, height: 0 }}
            />
          </If>
          <TitleBarBar compactSidebar={compactSidebar} />

          {/* Win11 Mica Alt shell: left sidebar directly on Mica Alt, right panel floats with rounded-tl */}
          <View class={`flex-1 min-h-0 flex-row ${showSidebar() ? "pl-1.5 gap-1.5" : ""}`}>
            <If when={showSidebar()}>
              <View style={{ width: sidebarWidth() }} class="h-full shrink-0">
                <TaskSidebar />
              </View>
            </If>

            <View
              class={`flex-1 min-w-0 h-full bg-white/50 dark:bg-white/[0.035] border-t border-black/[0.06] dark:border-white/[0.08] overflow-hidden flex-col ${
                showSidebar() ? "rounded-tl-[10px] border-l" : ""
              }`}
            >
              <If when={activePage() === "home"}>
                <PageScene page="home">
                  <HomeOverview />
                </PageScene>
              </If>
              <MainPages wideSplit={wideSplit} isPreviewTask={isPreviewTask} />

              <If when={showGlobalRunBar()}>
                <TaskStatusBar />
              </If>
            </View>
          </View>

          <CredsDialog />
          <ExitDialog />
          <AfterCompletionDialog />
          <LogDetailsDialog />
          <ToastHost />
        </View>
      }
    >
      <View testID="limbus-shell" class="relative flex-1 flex-col bg-[#2B2420] overflow-hidden">
        <If when={dataMode() === "real"}>
          <AgentEvents
            onAgentLog={onAgentLog}
            onAgentStatus={onAgentStatus}
            onUiMode={onNativeUiMode}
            style={{ position: "absolute", width: 0, height: 0 }}
          />
        </If>
        <LimbusShellBackdrop />
        <LimbusTitleBar />

        <View class="flex-1 min-h-0 flex-col overflow-hidden">
          <If when={activePage() === "home"}>
            <PageScene page="home">
              <LimbusHome />
            </PageScene>
          </If>
          <If when={activePage() !== "home"}>
            <View
              class="flex-1 min-h-0 flex-col overflow-hidden"
              style={{ backgroundColor: "rgba(43, 36, 32, 0.96)" }}
            >
              <If when={activePage() === "task"}>
                <LimbusTaskStrip />
              </If>
              <MainPages wideSplit={wideSplit} isPreviewTask={isPreviewTask} />
              <If when={showGlobalRunBar()}>
                <TaskStatusBar />
              </If>
            </View>
          </If>
        </View>

        <LimbusDock />

        <LimbusShowcasePicker />
        <CredsDialog />
        <ExitDialog />
        <AfterCompletionDialog />
        <LogDetailsDialog />
        <ToastHost class="bottom-[102px]" />
      </View>
    </If>
  );
}

function Root() {
  const windowProgress = () => {
    const p = taskStatus().progress;
    if (!taskStatus().running) return null;
    if (p === null) return { state: "indeterminate" as const };
    return { value: Math.max(0, Math.min(1, p / 100)), state: "normal" as const };
  };

  if (desktopAvailable) {
    return (
      <Window
        id="main"
        title="Neo Limbus"
        titleBar={{ style: "hidden", height: 36 }}
        backdrop={uiTheme() === "limbus" ? "none" : "sidebar"}
        defaultSize={{ width: 680, height: 476 }}
        defaultPosition="center"
        minSize={{ width: 520, height: 460 }}
        maximizable={false}
        closeOnPress={false}
        progress={windowProgress()}
        onClosePress={() => {
          Window.get("main")?.focus();
          exitRequested.set(true);
        }}
      >
        <WorkbenchShell />
      </Window>
    );
  }
  return (
    <View class="flex-1 bg-background">
      <WorkbenchShell />
    </View>
  );
}

mount(Root);
