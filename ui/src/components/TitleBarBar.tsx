import { Image, LayoutAnimation, Text, View, type JSX } from "nsh";
import { Button, TitleBar } from "nsh/base";
import { isAvailable as desktopAvailable } from "nsh/desktop";
import appIcon from "../../assets/app_icon.png";
import {
  activePage,
  dataMode,
  selectHome,
  selectSettings,
  selectStats,
  selectTask,
  selectTeams,
  selectThemePacks,
  selectedTaskId,
  sidebarCollapsed,
  tasks,
} from "../store";
import { DeviceMenuButton } from "./DeviceMenuButton";
import { ThemeMenuButton } from "./ThemeMenuButton";
import { SelectBox } from "./ui";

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
        <If when={dataMode() === "mock"}>
          <Text class="text-[10px] leading-[14px] text-muted-foreground/80 shrink-0">
            Mock
          </Text>
        </If>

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

      {/* Right cluster: device popover + theme popover */}
      <View class="flex-row items-center gap-1 shrink-0">
        <DeviceMenuButton />
        <ThemeMenuButton />
      </View>
    </BarContainer>
  );
}
