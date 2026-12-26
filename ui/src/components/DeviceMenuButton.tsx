import { Canvas, Text, token, View, type CanvasRenderingContext2D } from "nsh";
import { Popover } from "nsh/base";
import {
  childSessionId,
  childStage,
  connectSelectedDevice,
  deviceConnecting,
  devicePopoverOpen,
  deviceTargetMode,
  hasSavedCred,
  logoffChild,
  manualMode,
  openCredsDialog,
  openViewer,
  parkViewer,
  quitViewer,
  refreshDevices,
  savedUser,
  selectDeviceTargetMode,
  selectedDeviceInfo,
  selectedDeviceSerial,
  setManualMode,
  STAGE_LABEL,
  uiTheme,
  viewMode,
} from "../store";
import { ActionButton, MiniSwitch, SegmentedPills, StatusBadge, type BadgeTone } from "./ui";

function stageTone(stage: string): BadgeTone {
  if (stage === "connected") return "ok";
  if (stage === "starting" || stage === "connecting" || stage === "logging_in") return "warn";
  if (stage === "error" || stage === "logoff_failed") return "error";
  if (stage === "closed") return "info";
  return "neutral";
}

function DeviceGlyph(props: { isEmulator: boolean; isLimbus: boolean }) {
  return (
    <Canvas
      style={{ width: 14, height: 14 }}
      draw={(cx: CanvasRenderingContext2D) => {
        const tint = props.isLimbus ? "#D2CCC2" : (token("foreground") as string) || "#374151";
        cx.strokeStyle = tint;
        cx.fillStyle = tint;
        cx.lineWidth = 1.25;
        cx.lineCap = "round";
        cx.lineJoin = "round";

        if (props.isEmulator) {
          // Compact mobile/emulator outline
          cx.beginPath();
          cx.roundRect(3.6, 1.8, 6.8, 10.4, 1.2);
          cx.stroke();
          cx.beginPath();
          cx.moveTo(6.1, 10.1);
          cx.lineTo(7.9, 10.1);
          cx.stroke();
        } else {
          // Compact desktop monitor outline
          cx.beginPath();
          cx.roundRect(1.6, 2.2, 10.8, 7.2, 1);
          cx.stroke();
          cx.beginPath();
          cx.moveTo(7, 9.4);
          cx.lineTo(7, 11.8);
          cx.moveTo(4.6, 11.8);
          cx.lineTo(9.4, 11.8);
          cx.stroke();
        }
      }}
    />
  );
}

export function DeviceMenuButton() {
  const isLimbus = () => uiTheme() === "limbus";
  const isEmulator = () => deviceTargetMode() !== "pc";

  const dotColor = () => {
    if (isEmulator()) {
      return selectedDeviceInfo()?.current ? "#16A34A" : "#94A3B8";
    }
    if (childStage() === "connected") {
      return viewMode() === "parked" ? "#F59E0B" : "#16A34A";
    }
    if (childStage() === "error" || childStage() === "logoff_failed") return "#DC2626";
    return "#94A3B8";
  };

  const compactLabel = () => {
    if (isEmulator()) {
      const s = selectedDeviceSerial();
      return s.startsWith("mumu:") ? `#${s.slice("mumu:".length)}` : "MuMu";
    }
    if (childStage() === "connected") {
      const sid = childSessionId() ?? "-";
      return viewMode() === "parked" ? `S${sid} · 隐` : `S${sid}`;
    }
    if (childStage() === "starting" || childStage() === "connecting" || childStage() === "logging_in") {
      return "连接中";
    }
    if (childStage() === "error" || childStage() === "logoff_failed") return "异常";
    return "PC";
  };

  return (
    <Popover
      open={devicePopoverOpen()}
      onOpenChange={(e) => devicePopoverOpen.set(e.open)}
      placement="bottom"
      align="end"
      offset={6}
      popupClass={
        isLimbus()
          ? "w-[310px] bg-popover rounded-[2px] border border-[#323036] shadow-2xl p-3 gap-2.5 origin-top transition-all duration-150 ease-out"
          : "w-[310px] bg-popover rounded-[8px] border border-border shadow-xl p-3 gap-2.5 origin-top transition-all duration-150 ease-out"
      }
      popupStartingClass="opacity-0 scale-95 -translate-y-1"
      popupEndingClass="opacity-0 scale-95 -translate-y-1 transition-all duration-100"
      trigger={
        <View
          testID="session-popover-trigger"
          role="button"
          accessibilityLabel="设备与远程窗口"
          class={
            isLimbus()
              ? "h-[26px] px-2 rounded-[2px] bg-[#201F24]/80 hover:bg-[#2C2A31] flex-row items-center gap-1.5 transition-colors shrink-0"
              : "h-[26px] px-2 rounded-[6px] bg-transparent hover:bg-foreground/[0.06] active:scale-[0.98] flex-row items-center gap-1.5 transition-all duration-150 shrink-0"
          }
        >
          <View class="relative items-center justify-center shrink-0">
            <DeviceGlyph isEmulator={isEmulator()} isLimbus={isLimbus()} />
            <View
              class="absolute -right-[2px] -bottom-[1px] size-[6px] rounded-full"
              style={{
                backgroundColor: dotColor(),
                borderWidth: 1,
                borderColor: isLimbus() ? "#18181B" : "#FFFFFF",
              }}
            />
          </View>
          <Text
            class={
              isLimbus()
                ? "text-[11px] leading-[14px] font-medium text-[#E8E2D8]"
                : "text-[11.5px] leading-[15px] font-medium text-foreground"
            }
            style={{ fontVariant: ["tabular-nums"], numberOfLines: 1 }}
          >
            {compactLabel()}
          </Text>
        </View>
      }
    >
      <View class="flex-row items-center justify-between gap-2 pb-2 border-b border-border/70">
        <Text class="text-[13px] leading-[18px] font-semibold text-foreground">
          {isEmulator() ? "模拟器设备" : "子会话与远程窗口"}
        </Text>
        <StatusBadge
          text={
            isEmulator()
              ? selectedDeviceInfo()?.current
                ? "已连接"
                : "未连接"
              : (STAGE_LABEL[childStage()] ?? childStage())
          }
          tone={
            isEmulator()
              ? selectedDeviceInfo()?.current
                ? "ok"
                : "neutral"
              : stageTone(childStage())
          }
        />
      </View>

      <SegmentedPills
        fullWidth
        testID="device-popover-mode-pills"
        items={[
          { value: "pc", label: "PC 子会话" },
          { value: "mumu", label: "MuMu 模拟器" },
        ]}
        value={deviceTargetMode() === "pc" ? "pc" : "mumu"}
        onChange={(v) => selectDeviceTargetMode(v as "pc" | "mumu")}
      />

      <If
        when={!isEmulator()}
        else={
          <>
            <View class="gap-1">
              <Text class="text-[12px] leading-[16px] text-muted-foreground">
                {`当前实例：${selectedDeviceInfo()?.name || selectedDeviceSerial()}`}
              </Text>
              <Text class="text-[11.5px] leading-[16px] text-muted-foreground">
                模拟器模式下无需打开 RDP 远程窗口，语言与主题自动识别。
              </Text>
            </View>
            <View class="flex-row items-center gap-1.5">
              <ActionButton
                label={deviceConnecting() ? "连接中…" : "连接模拟器"}
                size="xs"
                variant="primary"
                disabled={deviceConnecting()}
                onPress={() => void connectSelectedDevice()}
              />
              <ActionButton
                label="刷新设备"
                size="xs"
                variant="outline"
                onPress={() => void refreshDevices()}
              />
            </View>
          </>
        }
      >
        <View class="gap-0.5">
          <Text
            class="text-[11.5px] leading-[16px] text-muted-foreground"
            style={{ fontVariant: ["tabular-nums"] }}
          >
            {`分辨率 1920×1080 · Session: ${childSessionId() ?? "-"}`}
          </Text>
          <Text class="text-[11.5px] leading-[16px] text-muted-foreground">
            {`凭据：${hasSavedCred() ? `已保存（${savedUser() || "-"}）` : "未保存"}`}
          </Text>
        </View>

        <View class="flex-row flex-wrap items-center gap-1.5">
          <ActionButton
            label={viewMode() === "parked" ? "恢复窗口" : "打开远程"}
            size="xs"
            variant="primary"
            onPress={() => {
              openViewer();
              devicePopoverOpen.set(false);
            }}
          />
          <ActionButton label="隐藏" size="xs" variant="outline" onPress={() => parkViewer()} />
          <ActionButton label="退出远程" size="xs" variant="outline" onPress={() => quitViewer()} />
        </View>

        <View class="flex-row items-center justify-between gap-2 pt-2 border-t border-border/70">
          <Text class="text-[12px] leading-[16px] text-foreground">手动操作（接管键鼠）</Text>
          <MiniSwitch
            testID="popover-manual-switch"
            label="手动操作"
            checked={manualMode()}
            onChange={(c) => setManualMode(c)}
          />
        </View>

        <View class="flex-row items-center justify-between gap-2">
          <ActionButton
            label="凭据连接…"
            size="xs"
            variant="secondary"
            onPress={() => {
              devicePopoverOpen.set(false);
              openCredsDialog();
            }}
          />
          <ActionButton
            label="注销子会话"
            size="xs"
            variant="ghost"
            textClass="text-destructive"
            onPress={() => {
              devicePopoverOpen.set(false);
              logoffChild();
            }}
          />
        </View>
      </If>
    </Popover>
  );
}
