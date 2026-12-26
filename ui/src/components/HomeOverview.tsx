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
  selectStats,
  selectTask,
  setAllQueueTasks,
  STAGE_LABEL,
  startQueue,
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

export function HomeOverview() {
  const queueTasks = () => tasks.filter((t) => t.queueable);
  const enabledCount = () => queueTasks().filter((t) => queueEnabled()[t.id]).length;
  const today = () => dailyStats()[0] ?? { date: "-", exp: 0, thread: 0, mirror: 0 };
  const weekMirror = () => dailyStats().reduce((s, d) => s + d.mirror, 0);
  const lastMirror = () => mirrorHistory().find((r) => !r.failed) ?? null;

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
          <View class="flex-1 min-w-[110px] gap-0.5">
            <Text class="text-[11px] leading-[15px] text-muted-foreground">经验本</Text>
            <Text
              class="text-[20px] leading-[26px] font-semibold text-foreground"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {`${today().exp}`}
              <Text class="text-[12px] font-normal text-muted-foreground"> / 1 今日</Text>
            </Text>
          </View>
          <View class="flex-1 min-w-[110px] gap-0.5">
            <Text class="text-[11px] leading-[15px] text-muted-foreground">纽本</Text>
            <Text
              class="text-[20px] leading-[26px] font-semibold text-foreground"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {`${today().thread}`}
              <Text class="text-[12px] font-normal text-muted-foreground"> / 3 今日</Text>
            </Text>
          </View>
          <View class="flex-1 min-w-[120px] gap-0.5">
            <Text class="text-[11px] leading-[15px] text-muted-foreground">
              {taskStatus().running ? "当前楼层 / 用时" : `镜牢（本周 ${weekMirror()}）`}
            </Text>
            <Text
              class="text-[20px] leading-[26px] font-semibold text-foreground"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {taskStatus().running
                ? `${runMetrics().floor}/${runMetrics().maxFloor}`
                : `${today().mirror}`}
              <Text class="text-[12px] font-normal text-muted-foreground">
                {taskStatus().running ? ` · ${formatElapsed(runMetrics().elapsedSec)}` : " 次今日"}
              </Text>
            </Text>
          </View>
        </View>

        <View class="pt-2.5 border-t border-black/[0.06] dark:border-white/[0.08] flex-row flex-wrap items-center justify-between gap-2">
          <Text class="text-[12px] leading-[16px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
            {lastMirror()
              ? `上次镜牢 ${formatElapsed(lastMirror()!.totalSeconds)} · ${lastMirror()!.floorCount} 层（${lastMirror()!.hardMode ? "困难" : "普通"}）`
              : "暂无镜牢记录"}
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
                label="停止任务"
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
