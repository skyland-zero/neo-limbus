import { nativeComponent, Scroll, Text, View } from "nsh";
import { Progress } from "nsh/base";
import {
  bindPreviewRef,
  childSessionId,
  childStage,
  clearLogs,
  dataMode,
  formatElapsed,
  logDetailsOpen,
  logs,
  manualMode,
  onPreviewCreds,
  onPreviewState,
  onPreviewView,
  openCredsDialog,
  openViewer,
  parkViewer,
  previewPaused,
  quitViewer,
  runMetrics,
  setManualMode,
  shotSeq,
  STAGE_LABEL,
  startTask,
  taskStatus,
  togglePreviewPaused,
  viewMode,
} from "../store";
import type { CredStatePayload, PreviewStatePayload, PreviewViewPayload } from "../types";
import { ActionButton, GROUP_CARD_CLASS, MiniSwitch, StatusBadge } from "./ui";

const Preview = nativeComponent<
  { previewActive?: boolean },
  { state: PreviewStatePayload; view: PreviewViewPayload; creds: CredStatePayload }
>("neo-limbus.preview", {
  props: ["previewActive"],
  events: ["state", "view", "creds"],
});

export function MonitorPane(props: {
  compact?: () => boolean;
  isPreviewTask?: () => boolean;
}) {
  const stageText = () => STAGE_LABEL[childStage()] ?? childStage();
  const isConnected = () => childStage() === "connected";

  return (
    <View class="flex-1 min-h-0 flex-col">
      <If when={Boolean(props.isPreviewTask?.())}>
        <View class="px-3.5 py-2 bg-white/25 dark:bg-white/[0.02] border-b border-black/[0.06] dark:border-white/[0.08] flex-row flex-wrap items-center justify-between gap-2 shrink-0">
          <View class="flex-row items-center gap-2">
            <View
              class={`size-2 rounded-full ${
                isConnected() ? (viewMode() === "parked" ? "bg-[#F59E0B]" : "bg-[#16A34A]") : "bg-[#94A3B8]"
              }`}
            />
            <Text class="text-[14px] leading-[20px] font-semibold text-foreground">
              实时预览
            </Text>
            <StatusBadge
              text={isConnected() ? `Session ${childSessionId() ?? "-"}` : stageText()}
              tone={isConnected() ? "ok" : "neutral"}
            />
          </View>
          <View class="flex-row flex-wrap items-center gap-1.5">
            <ActionButton
              label="辅助截图"
              size="xs"
              variant="outline"
              onPress={() => startTask("screenshot")}
            />
            <ActionButton
              label={previewPaused() ? "恢复刷新" : "暂停刷新"}
              size="xs"
              variant="ghost"
              onPress={togglePreviewPaused}
            />
          </View>
        </View>
      </If>

      <View class="flex-1 min-h-0 p-3 gap-2.5 flex-col">
        {/* 16:9 WGC preview card */}
        <View class={`${GROUP_CARD_CLASS} p-2 gap-2 shrink-0`}>
          <View class="w-full aspect-video rounded-[6px] overflow-hidden bg-[#020617] border border-black/[0.06] dark:border-white/[0.08]">
            <If when={dataMode() === "real"}>
              <Preview
                ref={(node) => bindPreviewRef(node)}
                previewActive={!previewPaused()}
                onState={onPreviewState}
                onView={onPreviewView}
                onCreds={onPreviewCreds}
                style={{ position: "absolute", top: 0, left: 0, right: 0, bottom: 0 }}
              />
            </If>

            <If when={dataMode() === "mock" || !isConnected()}>
              <View class="absolute inset-0 bg-[#EEF1F5] dark:bg-[#14171C] items-center justify-center gap-1.5 px-4">
                <Text
                  class="text-[13px] leading-[18px] font-medium text-foreground text-center"
                  style={{ fontVariant: ["tabular-nums"] }}
                >
                  {dataMode() === "mock"
                    ? isConnected()
                      ? `Mock 子会话画面 · 1920×1080 · 帧 #${shotSeq()}`
                      : `Mock 预览 · ${stageText()}`
                    : stageText()}
                </Text>
                <Text
                  class="text-[11px] leading-[15px] text-muted-foreground text-center"
                  style={{ fontVariant: ["tabular-nums"] }}
                >
                  {taskStatus().running
                    ? `${taskStatus().taskName} · 第 ${runMetrics().floor}/${runMetrics().maxFloor} 层 · ${formatElapsed(runMetrics().elapsedSec)}`
                    : previewPaused()
                      ? "预览刷新已暂停 · WGC ≈2s/帧"
                      : "WGC ≈2s/帧 · 点击下方按钮控制远程窗口"}
                </Text>
                <If when={isConnected() && viewMode() === "parked"}>
                  <StatusBadge text="远程窗口已隐藏（游戏继续）" tone="warn" textClass="text-[11px] leading-[14px]" />
                </If>
              </View>
            </If>
          </View>

          <View class="flex-row flex-wrap items-center justify-between gap-1.5 px-0.5">
            <View class="flex-row flex-wrap items-center gap-1">
              <ActionButton label="打开远程" size="xs" variant="primary" onPress={openViewer} />
              <ActionButton label="隐藏" size="xs" variant="outline" onPress={parkViewer} />
              <ActionButton label="退出" size="xs" variant="outline" onPress={quitViewer} />
              <ActionButton label="凭据…" size="xs" variant="ghost" onPress={openCredsDialog} />
            </View>
            <View class="flex-row items-center gap-1.5">
              <Text class="text-[11px] leading-[15px] text-muted-foreground">
                {manualMode() ? "手动" : "仅看"}
              </Text>
              <MiniSwitch
                label="手动操作"
                checked={manualMode()}
                onChange={(c) => setManualMode(c)}
              />
            </View>
          </View>
        </View>

        {/* Active run progress bar */}
        <If when={taskStatus().running}>
          <View class={`${GROUP_CARD_CLASS} px-3 py-2 gap-1.5 shrink-0`}>
            <View class="flex-row items-center justify-between gap-2">
              <Text class="text-[12px] leading-[16px] font-medium text-foreground" style={{ numberOfLines: 1 }}>
                {`${taskStatus().taskName} · ${taskStatus().stage}`}
              </Text>
              <Text
                class="text-[11px] leading-[15px] text-muted-foreground shrink-0"
                style={{ fontVariant: ["tabular-nums"] }}
              >
                {`${Math.round(taskStatus().progress ?? 0)}% · ${formatElapsed(runMetrics().elapsedSec)}`}
              </Text>
            </View>
            <Progress
              value={taskStatus().progress ?? 0}
              class="w-full"
              trackClass="h-[4px] w-full rounded-full bg-black/[0.06] dark:bg-white/[0.1]"
              indicatorClass="h-full rounded-full bg-primary transition-all duration-300 ease-out"
            />
          </View>
        </If>

        {/* Log panel */}
        <If when={!props.isPreviewTask?.() || !props.compact?.()}>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-h-[120px] flex-col`}>
            <View class="px-3 py-1.5 border-b border-black/[0.06] dark:border-white/[0.08] flex-row items-center justify-between gap-2 shrink-0">
              <View class="flex-row items-center gap-1.5">
                <Text class="text-[12px] leading-[16px] font-semibold text-foreground">运行日志</Text>
                <Text class="text-[11px] leading-[15px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                  {`${logs().length} 条`}
                </Text>
              </View>
              <View class="flex-row items-center gap-1">
                <ActionButton
                  label="明细"
                  size="xs"
                  variant="ghost"
                  onPress={() => logDetailsOpen.set(true)}
                />
                <ActionButton label="清空" size="xs" variant="ghost" onPress={clearLogs} />
              </View>
            </View>

            <Scroll class="flex-1 min-h-0" contentClass="px-3 py-2 gap-1">
              <If
                when={logs().length > 0}
                else={
                  <Text class="text-[12px] leading-[16px] text-muted-foreground">
                    暂无日志，启动任务后将实时输出
                  </Text>
                }
              >
                <Each of={logs().slice(-80)} key={(l) => l.id}>
                  {(entry) => (
                    <View class="flex-row items-start gap-2">
                      <Text
                        class="text-[11px] leading-[15px] text-muted-foreground shrink-0 w-[52px]"
                        style={{ fontVariant: ["tabular-nums"] }}
                      >
                        {entry().time}
                      </Text>
                      <Text
                        class={`text-[12px] leading-[16px] flex-1 min-w-0 ${
                          entry().level === "error"
                            ? "text-destructive"
                            : entry().level === "warn"
                              ? "text-[#B45309] dark:text-[#FCD34D]"
                              : "text-foreground"
                        }`}
                      >
                        {entry().message}
                      </Text>
                    </View>
                  )}
                </Each>
              </If>
            </Scroll>
          </View>
        </If>
      </View>
    </View>
  );
}
