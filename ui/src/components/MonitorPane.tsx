import { List, nativeComponent, Text, View, windowSize, type NativeComponentRef } from "nsh";
import { Button, Progress } from "nsh/base";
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
  onAgentLog,
  onNativeUiMode,
  onPreviewCreds,
  onPreviewState,
  onPreviewView,
  openCredsDialog,
  openViewer,
  parkViewer,
  previewPaused,
  quitViewer,
  runMetrics,
  runningSummary,
  setManualMode,
  shotSeq,
  STAGE_LABEL,
  startTask,
  taskStatus,
  togglePreviewPaused,
  uiTheme,
  viewMode,
} from "../store";
import type {
  AgentLogPayload,
  CredStatePayload,
  PreviewStatePayload,
  PreviewViewPayload,
} from "../types";
import { ActionButton, GROUP_CARD_CLASS, MiniSwitch, StatusBadge } from "./ui";

export const PreviewNative = nativeComponent<
  { previewActive?: boolean },
  {
    state: PreviewStatePayload;
    view: PreviewViewPayload;
    creds: CredStatePayload;
    agentLog: AgentLogPayload;
    uiMode: { mock?: boolean };
  }
>("neo-limbus.preview", {
  props: ["previewActive"],
  events: ["state", "view", "creds", "agentLog", "uiMode"],
});

export function MonitorPane(props: {
  compact?: () => boolean;
  isPreviewTask?: () => boolean;
}) {
  let mountedPreviewNode: NativeComponentRef | null = null;
  const stageText = () => STAGE_LABEL[childStage()] ?? childStage();
  const isConnected = () => childStage() === "connected";
  const isLimbus = () => uiTheme() === "limbus";
  const sideBySide = () =>
    Boolean(props.isPreviewTask?.()) &&
    !props.compact?.() &&
    (windowSize().width || 680) >= 620;
  const rs = () => runningSummary();

  const cardClass = () =>
    isLimbus()
      ? "rounded-[2px] bg-[#362D27]/90 border border-[#5D4F46]/65 overflow-hidden"
      : GROUP_CARD_CLASS;

  const rClass = () => (isLimbus() ? "rounded-[2px]" : "rounded-[6px]");
  const primaryBtnClass = () =>
    isLimbus()
      ? "h-[28px] px-3 rounded-[2px] bg-[#B02A26] hover:bg-[#C2342E] active:bg-[#91201C] items-center justify-center flex-1 transition-all duration-150 ease-out active:scale-[0.98]"
      : "h-[28px] px-3 rounded-[6px] bg-primary hover:bg-primary/90 active:bg-primary/85 items-center justify-center flex-1 transition-all duration-150 ease-out active:scale-[0.98]";
  const segGroupClass = () =>
    isLimbus()
      ? "h-[28px] rounded-[2px] bg-[#2B231E]/85 border border-[#5D4F46]/65 flex-row items-stretch overflow-hidden shrink-0"
      : "h-[28px] rounded-[6px] bg-muted border border-border flex-row items-stretch overflow-hidden shrink-0";
  const segBtnClass = () =>
    isLimbus()
      ? "px-2.5 items-center justify-center bg-transparent hover:bg-[#493D35]/75 active:bg-[#5A2D29]/70 transition-colors duration-150"
      : "px-2.5 items-center justify-center bg-transparent hover:bg-foreground/[0.06] active:bg-foreground/[0.1] transition-colors duration-150";
  const toolChipClass = (active?: boolean) =>
    isLimbus()
      ? `h-[26px] px-2 rounded-[2px] border items-center justify-center shrink-0 transition-all duration-150 ease-out active:scale-[0.97] ${
          active
            ? "bg-[#5A2D29] border-[#C93832]/70 hover:bg-[#6A342F]"
            : "bg-[#3F342E]/75 border-[#5D4F46]/50 hover:bg-[#4D4038]"
        }`
      : `h-[26px] px-2 rounded-[6px] border items-center justify-center shrink-0 transition-all duration-150 ease-out active:scale-[0.97] ${
          active
            ? "bg-accent border-primary/40 hover:bg-accent/80"
            : "bg-secondary/80 border-border/80 hover:bg-accent"
        }`;

  const previewSection = () => (
    <View class={sideBySide() ? "w-[306px] shrink-0" : "shrink-0"}>
      <View class={`${cardClass()} p-2 gap-2 ${sideBySide() ? "flex-1 justify-between" : ""}`}>
        <View class="gap-2">
        {/* Compact status header inside card so no space is wasted */}
        <If when={Boolean(props.isPreviewTask?.())}>
          <View class="flex-row items-center justify-between gap-2 px-0.5">
            <View class="flex-row items-center gap-1.5 min-w-0">
              <View
                class={`size-2 rounded-full shrink-0 ${
                  isConnected()
                    ? viewMode() === "parked"
                      ? "bg-[#F59E0B]"
                      : "bg-[#5E9960]"
                    : "bg-[#94A3B8]"
                }`}
              />
              <Text
                class="text-[12px] leading-[16px] font-medium text-foreground shrink-0"
                style={{ numberOfLines: 1 }}
              >
                {isConnected() ? `Session ${childSessionId() ?? "-"}` : stageText()}
              </Text>
              <If when={isConnected() && viewMode() === "parked"}>
                <StatusBadge text="已隐藏" tone="warn" textClass="text-[10px] leading-[13px]" />
              </If>
            </View>
            <Text
              class="text-[11px] leading-[14px] text-muted-foreground shrink-0"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {previewPaused()
                ? "已暂停"
                : dataMode() === "mock"
                  ? "Mock · 1s/帧"
                  : "WGC · 2s/帧"}
            </Text>
          </View>
        </If>

        {/* Compact 16:9 WGC preview surface */}
        <View
          class={`w-full aspect-video overflow-hidden bg-[#120F0D] border border-border/70 relative ${rClass()} ${
            sideBySide() ? "" : "max-h-[168px]"
          }`}
        >
          <If when={dataMode() === "real"}>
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

          <If when={dataMode() === "mock" || !isConnected()}>
            <View
              class={`absolute inset-0 items-center justify-center gap-1 px-3 ${
                isLimbus() ? "bg-[#241E1A]" : "bg-muted"
              }`}
            >
              <Text
                class="text-[12.5px] leading-[17px] font-medium text-foreground text-center"
                style={{ fontVariant: ["tabular-nums"] }}
              >
                {dataMode() === "mock"
                  ? isConnected()
                    ? `Mock 画面 · 480×270 · #${shotSeq()}`
                    : `Mock 预览 · ${stageText()}`
                  : stageText()}
              </Text>
              <Text
                class="text-[11px] leading-[15px] text-muted-foreground text-center"
                style={{ fontVariant: ["tabular-nums"], numberOfLines: 1 }}
              >
                {taskStatus().running
                  ? `${taskStatus().taskName}${rs().isQueue ? ` ${rs().queueLabel}` : ""} · ${rs().compactMetric} · ${formatElapsed(runMetrics().elapsedSec)}`
                  : previewPaused()
                    ? "预览刷新已暂停 · 点击下方恢复"
                    : "WGC 实机每 2 秒刷新 1 帧"}
              </Text>
            </View>
          </If>
        </View>

        {/* Row 1: Primary remote CTA + paired Hide/Exit segmented group */}
        <View class="flex-row items-center gap-1.5">
          <Button
            accessibilityLabel="打开远程窗口"
            onPress={openViewer}
            class={primaryBtnClass()}
            style={
              isLimbus()
                ? {
                    backgroundImage: "linear-gradient(180deg, rgba(255,232,224,0.12) 0%, rgba(145,32,28,0.20) 100%)",
                    boxShadow: "inset 0 1px 0 rgba(255,232,224,0.22)",
                  }
                : undefined
            }
          >
            <Text class="text-[12px] leading-[16px] font-semibold text-[#F7F1E8]">
              打开远程
            </Text>
          </Button>
          <View class={segGroupClass()}>
            <Button
              accessibilityLabel="隐藏远程窗口"
              onPress={parkViewer}
              class={segBtnClass()}
            >
              <Text class="text-[12px] leading-[16px] font-medium text-foreground">隐藏</Text>
            </Button>
            <View class={`w-px ${isLimbus() ? "bg-[#5D4F46]/65" : "bg-border"}`} />
            <Button
              accessibilityLabel="退出远程窗口"
              onPress={quitViewer}
              class={segBtnClass()}
            >
              <Text class="text-[12px] leading-[16px] font-medium text-[#E6A29E] dark:text-[#F08A86]">
                退出
              </Text>
            </Button>
          </View>
        </View>

        {/* Row 2: Utility actions + manual input toggle */}
        <View class="flex-row items-center justify-between gap-1.5">
          <View class="flex-row items-center gap-1">
            <Button
              accessibilityLabel="辅助截图"
              onPress={() => startTask("screenshot")}
              class={toolChipClass(false)}
            >
              <Text class="text-[11.5px] leading-[15px] font-medium text-foreground">辅助截图</Text>
            </Button>
            <Button
              accessibilityLabel={previewPaused() ? "恢复刷新" : "暂停刷新"}
              onPress={togglePreviewPaused}
              class={toolChipClass(previewPaused())}
            >
              <Text class="text-[11.5px] leading-[15px] font-medium text-foreground">
                {previewPaused() ? "恢复刷新" : "暂停刷新"}
              </Text>
            </Button>
            <Button
              accessibilityLabel="子会话凭据"
              onPress={openCredsDialog}
              class={toolChipClass(false)}
            >
              <Text class="text-[11.5px] leading-[15px] font-medium text-foreground">凭据</Text>
            </Button>
          </View>
          <View class="flex-row items-center gap-1 shrink-0">
            <Text class="text-[11px] leading-[14px] text-muted-foreground">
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

        {/* Bottom run progress / idle slot inside card so both columns always align */}
        <If when={sideBySide() || taskStatus().running}>
          <View class="pt-2 border-t border-border/60 gap-1.5 shrink-0">
            <If
              when={taskStatus().running}
              else={
                <>
                  <View class="flex-row items-center justify-between gap-2">
                    <View class="flex-row items-center gap-1.5 min-w-0 flex-1">
                      <View class="size-1.5 rounded-full bg-[#94A3B8] shrink-0" />
                      <Text
                        class="text-[12px] leading-[16px] font-medium text-muted-foreground"
                        style={{ numberOfLines: 1 }}
                      >
                        当前空闲
                      </Text>
                    </View>
                    <Text
                      class="text-[11px] leading-[15px] text-muted-foreground shrink-0"
                      style={{ fontVariant: ["tabular-nums"] }}
                    >
                      {logs().length > 0 ? `上次 ${logs()[logs().length - 1]!.time}` : "待命"}
                    </Text>
                  </View>
                  <Text
                    class="text-[11px] leading-[15px] text-muted-foreground/85"
                    style={{ numberOfLines: 1 }}
                  >
                    {logs().length > 0 ? "队列已就绪，可从车窗或任务页再次启动" : "启动任务后在此显示实时进度"}
                  </Text>
                  <View
                    class={`h-[3px] w-full overflow-hidden bg-foreground/10 ${isLimbus() ? "rounded-[1px]" : "rounded-full"}`}
                  />
                </>
              }
            >
              <View class="flex-row items-center justify-between gap-2">
                <View class="flex-row items-center gap-1.5 min-w-0 flex-1">
                  <View class="size-1.5 rounded-full bg-[#5E9960] shrink-0" />
                  <Text
                    class="text-[12px] leading-[16px] font-medium text-foreground flex-1 min-w-0"
                    style={{ numberOfLines: 1 }}
                  >
                    {`${taskStatus().taskName}${rs().isQueue ? ` · ${rs().queueLabel}` : ""}`}
                  </Text>
                </View>
                <Text
                  class="text-[11px] leading-[15px] text-muted-foreground shrink-0"
                  style={{ fontVariant: ["tabular-nums"] }}
                >
                  {`${Math.round(taskStatus().progress ?? 0)}% · ${formatElapsed(runMetrics().elapsedSec)}`}
                </Text>
              </View>
              <Text
                class="text-[11px] leading-[15px] text-muted-foreground"
                style={{ numberOfLines: 1 }}
              >
                {taskStatus().stage || "执行中"}
              </Text>
              <Progress
                value={taskStatus().progress ?? 0}
                class="w-full"
                trackClass={`h-[3px] w-full overflow-hidden bg-foreground/12 ${isLimbus() ? "rounded-[1px]" : "rounded-full"}`}
                indicatorClass="h-full bg-[#67A86A] transition-all duration-300 ease-out"
              />
            </If>
          </View>
        </If>
      </View>
    </View>
  );

  const logSection = () => (
    <View class={`${cardClass()} flex-1 min-h-[120px] min-w-0 flex-col`}>
      <View class="px-2.5 py-1.5 border-b border-border/70 flex-row items-center justify-between gap-2 shrink-0">
        <View class="flex-row items-center gap-1.5">
          <Text class="text-[12px] leading-[16px] font-semibold text-foreground">运行日志</Text>
          <Text
            class="text-[11px] leading-[15px] text-muted-foreground"
            style={{ fontVariant: ["tabular-nums"] }}
          >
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

      <List
        class="flex-1 min-h-0"
        contentClass="px-2.5 py-2 gap-1"
        each={logs().slice(-200)}
        keyExtractor={(l) => String(l.id)}
        estimatedItemSize={22}
        initialScrollAtEnd
        maintainVisibleContentPosition={{ autoscrollToBottomThreshold: 64, animated: true }}
        empty={
          <View class="py-4 items-center justify-center">
            <Text class="text-[12px] leading-[16px] text-muted-foreground">
              暂无日志，启动任务后将实时输出
            </Text>
          </View>
        }
      >
        {(entry) => (
          <View class="flex-row items-start gap-2">
            <Text
              class="text-[11px] leading-[15px] text-muted-foreground shrink-0 w-[50px]"
              style={{ fontVariant: ["tabular-nums"] }}
            >
              {entry().time}
            </Text>
            <Text
              class={`text-[11.5px] leading-[16px] flex-1 min-w-0 ${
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
      </List>
    </View>
  );

  return (
    <View class="flex-1 min-h-0 flex-col">
      <If
        when={sideBySide()}
        else={
          <View class="flex-1 min-h-0 p-2.5 gap-2 flex-col">
            {previewSection()}
            <If when={!props.isPreviewTask?.() || !props.compact?.()}>
              {logSection()}
            </If>
          </View>
        }
      >
        <View class="flex-1 min-h-0 p-2.5 gap-2.5 flex-row items-stretch">
          {previewSection()}
          {logSection()}
        </View>
      </If>
    </View>
  );
}
