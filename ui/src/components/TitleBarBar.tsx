import { Image, LayoutAnimation, Text, View, type JSX } from "nsh";
import { Button, Popover, TitleBar } from "nsh/base";
import { isAvailable as desktopAvailable } from "nsh/desktop";
import appIcon from "../../assets/app_icon.png";
import {
  activePage,
  childSessionId,
  childStage,
  colorSchemePref,
  connectSelectedDevice,
  dataMode,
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
  selectHome,
  selectSettings,
  selectStats,
  selectTask,
  selectTeams,
  selectThemePacks,
  selectedTaskId,
  setManualMode,
  sidebarCollapsed,
  STAGE_LABEL,
  tasks,
  toggleQuickTheme,
  viewMode,
} from "../store";
import { ActionButton, MiniSwitch, SelectBox, StatusBadge, type BadgeTone } from "./ui";

function stageTone(stage: string): BadgeTone {
  if (stage === "connected") return "ok";
  if (stage === "starting" || stage === "connecting" || stage === "logging_in") return "warn";
  if (stage === "error" || stage === "logoff_failed") return "error";
  if (stage === "closed") return "info";
  return "neutral";
}

function SidebarToggleGlyph(props: { collapsed: boolean }) {
  return (
    <View class="w-[15px] h-[12px] rounded-[2.5px] border border-[#374151] dark:border-[#CBD5E1] flex-row overflow-hidden">
      <View
        class={`w-[5px] h-full border-r border-[#374151] dark:border-[#CBD5E1] transition-colors duration-150 ${
          props.collapsed ? "bg-transparent" : "bg-[#374151]/25 dark:bg-[#CBD5E1]/30"
        }`}
      />
    </View>
  );
}

export function TitleBarBar(props: { compactSidebar: () => boolean }) {
  const BarContainer = (p: { children?: JSX.Element }) => {
    if (desktopAvailable) {
      return (
        <TitleBar class="h-[36px] bg-transparent items-center">
          <View class="flex-1 flex-row items-center justify-between gap-1.5 pl-3 pr-1.5">
            {p.children}
          </View>
        </TitleBar>
      );
    }
    return (
      <View class="h-[36px] pl-3 pr-2.5 bg-transparent flex-row items-center justify-between gap-1.5 shrink-0">
        {p.children}
      </View>
    );
  };

  const navSelectItems = () => [
    { value: "__home__", title: "首页 · 概览与队列", group: "导航" },
    { value: "__teams__", title: "队伍 · 编队管理", group: "导航" },
    { value: "__packs__", title: "主题包 · 镜牢权重", group: "导航" },
    { value: "__stats__", title: "统计 · 历史耗时", group: "导航" },
    { value: "__settings__", title: "设置", group: "导航" },
    ...tasks.map((t) => ({ value: t.id, title: t.name, group: t.group })),
  ];

  const currentNavValue = () => {
    const p = activePage();
    if (p === "home") return "__home__";
    if (p === "teams") return "__teams__";
    if (p === "theme-packs") return "__packs__";
    if (p === "stats") return "__stats__";
    if (p === "settings") return "__settings__";
    return selectedTaskId();
  };

  const statusText = () => {
    if (deviceTargetMode() !== "pc") {
      const info = selectedDeviceInfo();
      const label = selectedDeviceSerial().startsWith("mumu:")
        ? `MuMu #${selectedDeviceSerial().slice("mumu:".length)}`
        : selectedDeviceSerial();
      return info?.current ? `${label} · 已连接` : `${label} · 未连接`;
    }
    if (childStage() === "connected") {
      return viewMode() === "parked"
        ? `Session ${childSessionId() ?? "-"} · 已隐藏`
        : `Session ${childSessionId() ?? "-"} · 已连接`;
    }
    return STAGE_LABEL[childStage()] ?? childStage();
  };

  return (
    <BarContainer>
      {/* Left cluster: brand + mock badge + sidebar toggle + narrow select */}
      <View class="flex-row items-center gap-1.5 min-w-0">
        <Image
          src={appIcon}
          class="w-[20px] h-[20px] shrink-0"
          style={{ objectFit: "contain" }}
          fadeDuration={0}
        />
        <Text class="text-[14px] leading-[20px] font-semibold tracking-[0.02em] text-foreground shrink-0">
          Neo Limbus
        </Text>
        <StatusBadge
          text={dataMode() === "mock" ? "Mock" : "实时"}
          tone={dataMode() === "mock" ? "neutral" : "ok"}
        />

        <If when={!props.compactSidebar()}>
          <View class="w-px h-3.5 bg-black/[0.1] dark:bg-white/[0.14] mx-0.5 shrink-0" />
          <Button
            testID="toggle-sidebar-btn"
            accessibilityLabel={sidebarCollapsed() ? "展开侧边栏" : "收起侧边栏"}
            onPress={() => {
              LayoutAnimation.configureNext({
                duration: 180,
                create: { type: "easeOut", property: "opacity", duration: 150 },
                update: { type: "spring", springDamping: 0.88 },
                delete: { type: "easeOut", property: "opacity", duration: 120 },
              });
              sidebarCollapsed.update((v) => !v);
            }}
            class="h-[26px] w-[26px] rounded-[6px] bg-transparent hover:bg-black/[0.05] dark:hover:bg-white/[0.08] transition-all duration-150 ease-out active:scale-95 items-center justify-center shrink-0"
          >
            <SidebarToggleGlyph collapsed={sidebarCollapsed()} />
          </Button>
        </If>

        <If when={props.compactSidebar() || sidebarCollapsed()}>
          <SelectBox
            testID="titlebar-nav-select"
            accessibilityLabel="切换页面或任务"
            items={navSelectItems()}
            value={currentNavValue()}
            onChange={(id) => {
              if (id === "__home__") selectHome();
              else if (id === "__teams__") selectTeams();
              else if (id === "__packs__") selectThemePacks();
              else if (id === "__stats__") selectStats();
              else if (id === "__settings__") selectSettings();
              else selectTask(id);
            }}
            triggerClass="w-[148px] h-[26px]"
          />
        </If>
      </View>

      {/* Right cluster: child-session popover pill + light/dark toggle */}
      <View class="flex-row items-center gap-1.5 shrink-0">
        <Popover
          open={devicePopoverOpen()}
          onOpenChange={(e) => devicePopoverOpen.set(e.open)}
          placement="bottom"
          align="end"
          offset={6}
          popupClass="w-[320px] bg-popover border border-border rounded-[8px] shadow-lg p-3 gap-2.5 origin-top transition-all duration-150 ease-out"
          popupStartingClass="opacity-0 scale-95 -translate-y-1"
          popupEndingClass="opacity-0 scale-95 -translate-y-1 transition-all duration-100"
          trigger={
            <View
              testID="session-popover-trigger"
              role="button"
              accessibilityLabel="子会话与远程窗口"
              class="h-[26px] px-2 rounded-full bg-white/55 hover:bg-white/75 border border-black/[0.06] dark:bg-white/[0.06] dark:hover:bg-white/[0.1] dark:border-white/[0.08] transition-all duration-150 ease-out active:scale-[0.98] flex-row items-center gap-1.5"
            >
              <View
                class={`size-2 rounded-full ${
                  deviceTargetMode() !== "pc"
                    ? selectedDeviceInfo()?.current
                      ? "bg-[#16A34A]"
                      : "bg-[#94A3B8]"
                    : childStage() === "connected"
                      ? viewMode() === "parked"
                        ? "bg-[#F59E0B]"
                        : "bg-[#16A34A]"
                      : childStage() === "error" || childStage() === "logoff_failed"
                        ? "bg-[#DC2626]"
                        : "bg-[#94A3B8]"
                }`}
              />
              <Text
                class="text-[12px] leading-[16px] font-normal text-foreground"
                style={{ fontVariant: ["tabular-nums"], numberOfLines: 1 }}
              >
                {statusText()}
              </Text>
              <Text class="text-[11px] leading-[14px] text-muted-foreground">▾</Text>
            </View>
          }
        >
          <View class="flex-row items-center justify-between pb-2 border-b border-border">
            <Text class="text-[14px] leading-[20px] font-semibold text-foreground">
              {deviceTargetMode() === "pc" ? "子会话与远程窗口" : "模拟器设备"}
            </Text>
            <StatusBadge
              text={
                deviceTargetMode() === "pc"
                  ? (STAGE_LABEL[childStage()] ?? childStage())
                  : selectedDeviceInfo()?.current
                    ? "已连接"
                    : "未连接"
              }
              tone={
                deviceTargetMode() === "pc"
                  ? stageTone(childStage())
                  : selectedDeviceInfo()?.current
                    ? "ok"
                    : "neutral"
              }
            />
          </View>

          <View class="flex-row items-center justify-between gap-1.5">
            <ActionButton
              label="PC 子会话"
              size="xs"
              variant={deviceTargetMode() === "pc" ? "primary" : "outline"}
              onPress={() => selectDeviceTargetMode("pc")}
            />
            <ActionButton
              label="MuMu 模拟器"
              size="xs"
              variant={deviceTargetMode() !== "pc" ? "primary" : "outline"}
              onPress={() => selectDeviceTargetMode("mumu")}
            />
          </View>

          <If
            when={deviceTargetMode() === "pc"}
            else={
              <>
                <View class="gap-1">
                  <Text class="text-[12px] leading-[16px] text-muted-foreground">
                    {`当前实例：${selectedDeviceInfo()?.name || selectedDeviceSerial()}`}
                  </Text>
                  <Text class="text-[12px] leading-[16px] text-muted-foreground">
                    模拟器模式下无需打开 RDP 远程窗口，游戏语言与主题自动识别。
                  </Text>
                </View>
                <View class="flex-row flex-wrap items-center gap-1.5">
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
            <View class="gap-1">
              <Text class="text-[12px] leading-[16px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                {`分辨率 1920×1080 · Session: ${childSessionId() ?? "-"}`}
              </Text>
              <Text class="text-[12px] leading-[16px] text-muted-foreground">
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

            <View class="flex-row items-center justify-between gap-2 pt-2 border-t border-border">
              <Text class="text-[12px] leading-[16px] text-foreground">手动操作（接管键鼠）</Text>
              <MiniSwitch
                testID="popover-manual-switch"
                label="手动操作"
                checked={manualMode()}
                onChange={(c) => setManualMode(c)}
              />
            </View>

            <View class="flex-row items-center justify-between gap-2 pt-1">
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

        <ActionButton
          testID="theme-toggle-btn"
          label={colorSchemePref() === "dark" ? "深色" : "浅色"}
          size="xs"
          variant="ghost"
          accessibilityLabel={colorSchemePref() === "dark" ? "切换为浅色主题" : "切换为深色主题"}
          onPress={toggleQuickTheme}
        />
      </View>
    </BarContainer>
  );
}
