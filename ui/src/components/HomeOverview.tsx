import { Scroll, Text, View } from "nsh";
import { Button } from "nsh/base";
import {
  afterCompletionOpen,
  afterCompletionSummary,
  childSessionId,
  childStage,
  dailyStats,
  formatElapsed,
  mirrorHistory,
  openViewer,
  queueEnabled,
  runMetrics,
  runningSummary,
  selectStats,
  selectTask,
  setAllQueueTasks,
  STAGE_LABEL,
  startQueue,
  statsSummary,
  stopTask,
  taskStatus,
  taskSummaryLine,
  tasks,
  toggleQueueTask,
  viewMode,
} from "../store";
import {
  ActionButton,
  GROUP_CARD_CLASS,
  MiniSwitch,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  StatusBadge,
} from "./ui";

const MINI_PHASES = [
  { key: "battleSeconds" as const, label: "战斗", bar: "bg-chart-1" },
  { key: "eventSeconds" as const, label: "事件", bar: "bg-chart-2" },
  { key: "shopSeconds" as const, label: "商店", bar: "bg-chart-3" },
  { key: "findRoadSeconds" as const, label: "寻路", bar: "bg-chart-4" },
  { key: "otherSeconds" as const, label: "其他", bar: "bg-chart-5" },
];

const LIVE_PHASE_LABEL: Record<string, string> = {
  battle: "战斗",
  event: "事件",
  shop: "商店",
  road: "寻路",
  other: "其他",
};

export function HomeOverview() {
  const queueTasks = () => tasks.filter((t) => t.queueable);
  const enabledCount = () => queueTasks().filter((t) => queueEnabled()[t.id]).length;
  const summary = () => statsSummary();
  const todayMock = () => dailyStats()[0] ?? { date: "-", exp: 0, thread: 0, mirror: 0, enkephalin: 0, passCoins: 0 };
  const todayExp = () => summary()?.today.exp_count ?? todayMock().exp;
  const todayThread = () => summary()?.today.thread_count ?? todayMock().thread;
  const todayEnk = () => summary()?.today.enkephalin_count ?? todayMock().enkephalin ?? 0;
  const todayMirror = () => summary()?.today.mirror_total ?? todayMock().mirror;
  const todayCoins = () => summary()?.today.pass_coins ?? todayMock().passCoins ?? 0;
  const weekMirror = () =>
    summary()?.week.mirror_total ?? dailyStats().slice(0, 7).reduce((s, d) => s + d.mirror, 0);
  const lastMirror = () =>
    mirrorHistory().find((r) => !r.failed && r.status !== "aborted") ?? null;
  const overallPassRate = () => {
    const s = summary();
    if (s) return Math.round(s.mirror.pass_rate);
    const eligible = mirrorHistory().filter((r) => r.status !== "aborted");
    if (eligible.length === 0) return 0;
    const ok = eligible.filter((r) => !r.failed).length;
    return Math.round((ok / eligible.length) * 100);
  };
  const liveStat = () => summary()?.live ?? null;
  const rs = () => runningSummary();
  const lastTotal = () => Math.max(1, lastMirror()?.totalSeconds ?? 1);
  const resetNote = () => summary()?.reset_note ?? "游戏日按 05:00 (UTC+8) 重置";

  return (
    <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3.5 pb-6">
      {/* Top Overview Card (modeled on neo-fgo HomeOverview + AALC top summary card) */}
      <View class={`${GROUP_CARD_CLASS} p-4 gap-3`}>
        <View class="flex-row flex-wrap items-center justify-between gap-2">
          <View class="flex-row items-center gap-2 min-w-0">
            <View
              class={`size-2 rounded-full shrink-0 ${
                childStage() === "connected"
                  ? viewMode() === "parked"
                    ? "bg-[#F59E0B]"
                    : "bg-[#16A34A]"
                  : "bg-[#94A3B8]"
              }`}
            />
            <Text class="text-[15px] leading-[22px] font-semibold text-foreground">
              {taskStatus().running ? `本轮进度 · ${taskStatus().taskName}` : "今日与本周概览"}
            </Text>
            <StatusBadge
              text={
                childStage() === "connected"
                  ? `Session ${childSessionId() ?? "-"}`
                  : STAGE_LABEL[childStage()] ?? childStage()
              }
              tone={childStage() === "connected" ? "ok" : "neutral"}
            />
          </View>
          <ActionButton label="明细 ›" size="xs" variant="ghost" onPress={selectStats} />
        </View>

        <View class="flex-row flex-wrap items-stretch gap-3">
          <View class="flex-1 min-w-[100px] gap-0.5">
            <Text class="text-[11px] leading-[15px] text-muted-foreground">经验本</Text>
            <Text
              class="text-[20px] leading-[26px] font-semibold text-foreground"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {`${todayExp()}`}
              <Text class="text-[11px] font-normal text-muted-foreground">
                {` 今日 · 换饼 ${todayEnk()}`}
              </Text>
            </Text>
          </View>
          <View class="flex-1 min-w-[90px] gap-0.5">
            <Text class="text-[11px] leading-[15px] text-muted-foreground">纽本</Text>
            <Text
              class="text-[20px] leading-[26px] font-semibold text-foreground"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {`${todayThread()}`}
              <Text class="text-[11px] font-normal text-muted-foreground"> / 3 今日</Text>
            </Text>
          </View>
          <View class="flex-1 min-w-[130px] gap-0.5">
            <Text class="text-[11px] leading-[15px] text-muted-foreground">
              {taskStatus().running ? `${rs().metricLabel} / 用时` : `镜牢（本周 ${weekMirror()}）`}
            </Text>
            <Text
              class="text-[20px] leading-[26px] font-semibold text-foreground"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {taskStatus().running
                ? rs().metricValue
                : `${todayMirror()}`}
              <Text class="text-[11px] font-normal text-muted-foreground">
                {taskStatus().running
                  ? ` · ${formatElapsed(rs().isMirror ? liveStat()?.elapsed_s ?? runMetrics().elapsedSec : runMetrics().elapsedSec)}`
                  : ` 次 · ${todayCoins()} XP`}
              </Text>
            </Text>
          </View>
        </View>

        {/* Live in-flight phase timers when running mirror dungeon */}
        <If when={taskStatus().running && rs().isMirror && liveStat() !== null}>
          <View class="px-2.5 py-2 rounded-[7px] bg-[#0067C0]/[0.06] dark:bg-[#3B82F6]/[0.12] flex-row flex-wrap items-center justify-between gap-2">
            <View class="flex-row items-center gap-1.5">
              <StatusBadge
                text={`进行中 · ${LIVE_PHASE_LABEL[liveStat()?.phase ?? "other"] ?? "执行中"}`}
                tone="info"
                textClass="text-[10px] leading-[14px]"
              />
              <Text class="text-[11px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                {`F${liveStat()?.floor ?? "-"}`}
              </Text>
            </View>
            <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`战斗 ${formatElapsed(liveStat()?.battle_s ?? 0)} · 商店 ${formatElapsed(liveStat()?.shop_s ?? 0)} · 事件 ${formatElapsed(liveStat()?.event_s ?? 0)} · 寻路 ${formatElapsed(liveStat()?.road_s ?? 0)}`}
            </Text>
          </View>
        </If>

        {/* Compact 5-phase mini share bar for last cleared mirror run */}
        <If when={lastMirror() !== null}>
          <Button
            accessibilityLabel="查看上次镜牢环节耗时明细"
            onPress={selectStats}
            class="gap-1.5 py-1.5 px-2.5 rounded-[7px] bg-black/[0.03] dark:bg-white/[0.04] hover:bg-black/[0.05] dark:hover:bg-white/[0.07] transition-colors"
          >
            <View class="flex-row flex-wrap items-center justify-between gap-1">
              <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                {`上次镜牢 ${formatElapsed(lastMirror()!.totalSeconds)} · ${lastMirror()!.floorCount} 层（${lastMirror()!.hardMode ? "困难" : "普通"}）`}
              </Text>
              <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                {`通关率 ${overallPassRate()}% · ${resetNote()}`}
              </Text>
            </View>
            <View class="w-full h-2 rounded-full overflow-hidden flex-row bg-black/[0.06] dark:bg-white/[0.08]">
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
          </Button>
        </If>

        <View class="pt-2.5 border-t border-black/[0.06] dark:border-white/[0.08] flex-row flex-wrap items-center justify-between gap-2">
          <Text class="text-[11px] leading-[16px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
            {lastMirror()
              ? `商店 ${formatElapsed(lastMirror()!.shopSeconds)} · 战斗 ${formatElapsed(lastMirror()!.battleSeconds)} · 通行证 ${lastMirror()!.passCoins ?? 0} XP`
              : `暂无镜牢记录 · ${resetNote()}`}
          </Text>
          <View class="flex-row flex-wrap items-center gap-1.5">
            <ActionButton
              label="打开远程窗口"
              size="sm"
              variant="secondary"
              onPress={openViewer}
            />
            <If
              when={taskStatus().running}
              else={
                <ActionButton
                  testID="home-start-queue-btn"
                  label={`启动队列（${enabledCount()}）`}
                  size="sm"
                  variant="primary"
                  onPress={startQueue}
                />
              }
            >
              <ActionButton
                label={rs().stopButtonLabel}
                size="sm"
                variant="destructive"
                onPress={() => stopTask()}
              />
            </If>
          </View>
        </View>
      </View>

      {/* Queue section (AALC 5 core tasks) */}
      <SectionBlock>
        <View class="flex-row items-center justify-between gap-2 px-0.5">
          <Text class="text-[12px] leading-[16px] text-muted-foreground">
            {`任务队列（已启用 ${enabledCount()}/${queueTasks().length}）`}
          </Text>
          <View class="flex-row items-center gap-1">
            <ActionButton label="全选" size="xs" variant="ghost" onPress={() => setAllQueueTasks(true)} />
            <ActionButton label="清空" size="xs" variant="ghost" onPress={() => setAllQueueTasks(false)} />
          </View>
        </View>

        <View class={GROUP_CARD_CLASS}>
          <Each of={queueTasks()} key={(t) => t.id}>
            {(task, idx) => {
              const isActive = () => taskStatus().running && taskStatus().taskId === task().id;
              return (
                <View
                  class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${
                    idx() > 0 ? ROW_DIVIDER_CLASS : ""
                  } ${isActive() ? "bg-[#0067C0]/[0.06] dark:bg-[#3B82F6]/[0.12]" : ""}`}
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
                    class="flex-1 min-w-0 flex-row items-center justify-between gap-2 py-0.5 hover:opacity-80 transition-opacity"
                  >
                    <View class="flex-1 min-w-0 gap-0.5">
                      <View class="flex-row items-center gap-1.5">
                        <Text class="text-[13px] leading-[18px] font-medium text-foreground">
                          {task().name}
                        </Text>
                        <If when={isActive()}>
                          <StatusBadge text="运行中" tone="ok" textClass="text-[11px] leading-[14px]" />
                        </If>
                      </View>
                      <Text
                        class="text-[11px] leading-[15px] text-muted-foreground"
                        style={{ numberOfLines: 1 }}
                      >
                        {taskSummaryLine(task())}
                      </Text>
                    </View>
                    <Text class="text-[12px] leading-[16px] text-muted-foreground shrink-0">配置 ›</Text>
                  </Button>
                </View>
              );
            }}
          </Each>
        </View>
      </SectionBlock>

      {/* After completion row */}
      <View class={`${GROUP_CARD_CLASS} px-3.5 py-2.5 flex-row flex-wrap items-center justify-between gap-2`}>
        <View class="gap-0.5 flex-1 min-w-0">
          <Text class="text-[13px] leading-[18px] font-medium text-foreground">结束后操作</Text>
          <Text class="text-[11px] leading-[15px] text-muted-foreground">
            {afterCompletionSummary()}
          </Text>
        </View>
        <ActionButton
          testID="home-after-completion-btn"
          label="配置…"
          size="xs"
          variant="secondary"
          onPress={() => afterCompletionOpen.set(true)}
        />
      </View>

      {/* Quick jump to live preview & tools */}
      <SectionBlock>
        <Text class="px-0.5 text-[12px] leading-[16px] text-muted-foreground">常用入口</Text>
        <View class="flex-row flex-wrap gap-2">
          <ActionButton
            label="打开实时预览"
            size="sm"
            variant="outline"
            onPress={() => selectTask("preview", true)}
          />
          <ActionButton
            label="窗口与抓取设置"
            size="sm"
            variant="outline"
            onPress={() => selectTask("window_settings")}
          />
          <ActionButton
            label="辅助截图"
            size="sm"
            variant="outline"
            onPress={() => selectTask("screenshot")}
          />
        </View>
      </SectionBlock>
    </Scroll>
  );
}
