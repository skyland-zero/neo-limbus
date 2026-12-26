import { Canvas, Scroll, Text, View, type CanvasRenderingContext2D } from "nsh";
import { Button, Collapsible, Input } from "nsh/base";
import { GROUP_ORDER } from "../mockData";
import {
  activePage,
  collapsedGroups,
  searchQuery,
  selectHome,
  selectSettings,
  selectStats,
  selectTask,
  selectTeams,
  selectThemePacks,
  selectedTaskId,
  sidebarWidth,
  taskStatus,
  tasks,
  toggleGroupCollapsed,
} from "../store";
import type { TaskMeta } from "../types";

type GlyphKind =
  | "home"
  | "teams"
  | "packs"
  | "pinned"
  | "battle"
  | "daily"
  | "tools"
  | "stats"
  | "settings";

const GROUP_GLYPH: Record<string, GlyphKind> = {
  镜牢与战斗: "battle",
  日常与资源: "daily",
  工具与控制: "tools",
};

function NavGlyph(props: { kind: GlyphKind; active?: boolean }) {
  return (
    <View class="w-[14px] h-[14px] items-center justify-center shrink-0">
      <Canvas
        style={{ width: 14, height: 14 }}
        draw={(cx: CanvasRenderingContext2D) => {
          const tint = props.active ? "#005A9E" : "#57606A";
          cx.strokeStyle = tint;
          cx.fillStyle = tint;
          cx.lineWidth = 1.2;
          cx.lineCap = "round";
          cx.lineJoin = "round";

          if (props.kind === "home") {
            cx.beginPath();
            cx.moveTo(1.8, 6.6);
            cx.lineTo(7, 2.2);
            cx.lineTo(12.2, 6.6);
            cx.moveTo(3.2, 6);
            cx.lineTo(3.2, 11.6);
            cx.lineTo(10.8, 11.6);
            cx.lineTo(10.8, 6);
            cx.stroke();
          } else if (props.kind === "teams") {
            cx.beginPath();
            cx.roundRect(1.6, 2.2, 3.1, 6.4, 0.7);
            cx.roundRect(5.45, 2.2, 3.1, 6.4, 0.7);
            cx.roundRect(9.3, 2.2, 3.1, 6.4, 0.7);
            cx.stroke();
            cx.beginPath();
            cx.moveTo(2.6, 11.4);
            cx.lineTo(11.4, 11.4);
            cx.stroke();
          } else if (props.kind === "packs") {
            cx.beginPath();
            cx.roundRect(2, 2.5, 4.2, 4.2, 0.8);
            cx.roundRect(7.8, 2.5, 4.2, 4.2, 0.8);
            cx.roundRect(2, 7.8, 4.2, 4.2, 0.8);
            cx.roundRect(7.8, 7.8, 4.2, 4.2, 0.8);
            cx.stroke();
          } else if (props.kind === "pinned") {
            cx.beginPath();
            for (let i = 0; i < 10; i++) {
              const r = i % 2 === 0 ? 5.2 : 2.3;
              const a = -Math.PI / 2 + (i * Math.PI) / 5;
              const x = 7 + r * Math.cos(a);
              const y = 7.2 + r * Math.sin(a);
              if (i === 0) cx.moveTo(x, y);
              else cx.lineTo(x, y);
            }
            cx.closePath();
            cx.stroke();
          } else if (props.kind === "battle") {
            cx.beginPath();
            cx.moveTo(2.6, 11.4);
            cx.lineTo(11, 3);
            cx.moveTo(11.4, 11.4);
            cx.lineTo(3, 3);
            cx.stroke();
          } else if (props.kind === "daily") {
            cx.beginPath();
            cx.roundRect(2.2, 2.2, 9.6, 9.6, 1.5);
            cx.moveTo(4.6, 5.2);
            cx.lineTo(9.4, 5.2);
            cx.moveTo(4.6, 8.2);
            cx.lineTo(8.2, 8.2);
            cx.stroke();
          } else if (props.kind === "tools") {
            cx.beginPath();
            cx.arc(7, 7, 4.2, 0, Math.PI * 2);
            cx.moveTo(7, 2.2);
            cx.lineTo(7, 4);
            cx.moveTo(7, 10);
            cx.lineTo(7, 11.8);
            cx.moveTo(2.2, 7);
            cx.lineTo(4, 7);
            cx.moveTo(10, 7);
            cx.lineTo(11.8, 7);
            cx.stroke();
          } else if (props.kind === "stats") {
            cx.beginPath();
            cx.moveTo(2.4, 11.4);
            cx.lineTo(11.6, 11.4);
            cx.moveTo(4, 11.4);
            cx.lineTo(4, 7.2);
            cx.moveTo(7, 11.4);
            cx.lineTo(7, 4.2);
            cx.moveTo(10, 11.4);
            cx.lineTo(10, 6);
            cx.stroke();
          } else {
            cx.beginPath();
            cx.arc(7, 7, 2.2, 0, Math.PI * 2);
            cx.stroke();
            cx.beginPath();
            cx.arc(7, 7, 4.8, 0, Math.PI * 2);
            cx.stroke();
          }
        }}
      />
    </View>
  );
}

function TopNavItem(props: {
  testID: string;
  label: string;
  glyph: GlyphKind;
  selected: boolean;
  onPress: () => void;
}) {
  return (
    <Button
      testID={props.testID}
      accessibilityLabel={props.label}
      selected={props.selected}
      onPress={props.onPress}
      class={`w-full min-h-[30px] pl-2 pr-2 py-0.5 rounded-[7px] flex-row items-center gap-1.5 transition-all duration-150 ease-out active:scale-[0.985] ${
        props.selected
          ? "bg-[#0067C0]/[0.12] dark:bg-[#3B82F6]/[0.2]"
          : "bg-transparent hover:bg-black/[0.04] dark:hover:bg-white/[0.05]"
      }`}
    >
      <NavGlyph kind={props.glyph} active={props.selected} />
      <Text
        class={`text-[13px] leading-[18px] flex-1 ${
          props.selected
            ? "font-semibold text-[#005A9E] dark:text-[#93C5FD]"
            : "font-normal text-[#374151] dark:text-foreground/85"
        }`}
        style={{ numberOfLines: 1 }}
      >
        {props.label}
      </Text>
    </Button>
  );
}

function TaskNavRow(props: { task: TaskMeta; testPrefix?: string }) {
  const isSelected = () =>
    activePage() === "task" &&
    selectedTaskId() === props.task.id &&
    (props.testPrefix === "pin-task-item" || !props.task.pinned || searchQuery().trim() !== "");
  const isActiveRun = () => taskStatus().running && taskStatus().taskId === props.task.id;

  return (
    <Button
      testID={`${props.testPrefix ?? "task-item"}-${props.task.id}`}
      accessibilityLabel={props.task.name}
      selected={isSelected()}
      onPress={() => selectTask(props.task.id)}
      class={`w-full min-h-[26px] pr-1.5 pl-[26px] py-0.5 rounded-[6px] flex-row items-center justify-between gap-1.5 transition-all duration-150 ease-out active:scale-[0.985] ${
        isSelected()
          ? "bg-[#0067C0]/[0.12] dark:bg-[#3B82F6]/[0.2]"
          : "bg-transparent hover:bg-black/[0.04] dark:hover:bg-white/[0.05]"
      }`}
    >
      <Text
        class={`text-[13px] leading-[18px] flex-1 min-w-0 ${
          isSelected()
            ? "font-semibold text-[#005A9E] dark:text-[#93C5FD]"
            : "font-normal text-[#374151] dark:text-foreground/85"
        }`}
        style={{ numberOfLines: 1 }}
      >
        {props.task.name}
      </Text>
      <If when={isActiveRun()}>
        <View class="size-1.5 rounded-full bg-[#16A34A] shrink-0" />
      </If>
    </Button>
  );
}

export function TaskSidebar() {
  const q = () => searchQuery().trim().toLowerCase();
  const filteredTasks = () =>
    tasks.filter((t) => {
      if (!q()) return true;
      return (
        t.name.toLowerCase().includes(q()) ||
        t.id.toLowerCase().includes(q()) ||
        t.group.toLowerCase().includes(q())
      );
    });

  const pinnedTasks = () => (q() ? [] : tasks.filter((t) => t.pinned));
  const matchTop = (keys: string[]) => !q() || keys.some((k) => k.includes(q()));

  return (
    <View testID="task-sidebar" class="h-full bg-transparent flex-col">
      {/* Search box */}
      <View class="px-1.5 pt-0.5 pb-1.5">
        <Input
          testID="task-search-input"
          accessibilityLabel="搜索任务"
          value={searchQuery()}
          placeholder="搜索任务…"
          onChange={(e) => searchQuery.set(e.value)}
          class="h-[30px] px-2.5 rounded-[6px] border border-black/[0.06] dark:border-white/[0.08] bg-white/55 dark:bg-white/[0.06] text-[13px] leading-[18px] text-foreground placeholder:text-muted-foreground focus:bg-white/85 dark:focus:bg-white/[0.1] focus:border-ring"
        />
      </View>

      <Scroll scrollbar={false} class="flex-1" contentClass="px-1.5 pb-3 gap-0.5">
        <If when={matchTop(["首页", "home", "概览", "队列"])}>
          <TopNavItem
            testID="nav-home-btn"
            label="首页"
            glyph="home"
            selected={activePage() === "home"}
            onPress={selectHome}
          />
        </If>
        <If when={matchTop(["队伍", "编队", "teams", "阵容"])}>
          <TopNavItem
            testID="nav-teams-btn"
            label="队伍"
            glyph="teams"
            selected={activePage() === "teams"}
            onPress={selectTeams}
          />
        </If>
        <If when={matchTop(["主题包", "镜牢", "权重", "packs"])}>
          <TopNavItem
            testID="nav-packs-btn"
            label="主题包"
            glyph="packs"
            selected={activePage() === "theme-packs"}
            onPress={selectThemePacks}
          />
        </If>

        <If when={pinnedTasks().length > 0}>
          <View class="mt-1 gap-0.5">
            <View class="w-full min-h-[28px] pl-2 pr-1.5 flex-row items-center justify-between">
              <View class="flex-row items-center gap-1.5">
                <NavGlyph kind="pinned" />
                <Text class="text-[12px] leading-[16px] font-semibold text-muted-foreground">
                  常用
                </Text>
              </View>
              <View class="px-1.5 rounded-full bg-black/[0.045] dark:bg-white/[0.08]">
                <Text class="text-[11px] leading-[14px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                  {pinnedTasks().length}
                </Text>
              </View>
            </View>
            <Each of={pinnedTasks()} key={(t) => `pin-${t.id}`}>
              {(t) => <TaskNavRow task={t()} testPrefix="pin-task-item" />}
            </Each>
          </View>
        </If>

        <Each of={[...GROUP_ORDER]} key={(g) => g}>
          {(groupName) => {
            const items = () => filteredTasks().filter((t) => t.group === groupName());
            const collapsed = () => !q() && Boolean(collapsedGroups()[groupName()]);
            return (
              <If when={items().length > 0}>
                <View class="mt-1">
                  <Collapsible
                    open={!collapsed()}
                    reveal
                    content={
                      <View class="pt-0.5 gap-0.5">
                        <Each of={items()} key={(t) => t.id}>
                          {(t) => <TaskNavRow task={t()} />}
                        </Each>
                      </View>
                    }
                  >
                    <Button
                      accessibilityLabel={`折叠或展开 ${groupName()}`}
                      accessibilityState={{ expanded: !collapsed() }}
                      onPress={() => toggleGroupCollapsed(groupName())}
                      class="w-full min-h-[28px] pl-2 pr-1 py-0.5 rounded-[6px] flex-row items-center justify-between hover:bg-black/[0.04] dark:hover:bg-white/[0.05] transition-colors"
                    >
                      <View class="flex-row items-center gap-1.5">
                        <NavGlyph kind={GROUP_GLYPH[groupName()] ?? "tools"} />
                        <Text class="text-[12px] leading-[16px] font-semibold text-muted-foreground">
                          {groupName()}
                        </Text>
                      </View>
                      <View class="flex-row items-center gap-1">
                        <View class="px-1.5 rounded-full bg-black/[0.045] dark:bg-white/[0.08]">
                          <Text class="text-[11px] leading-[14px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                            {items().length}
                          </Text>
                        </View>
                        <Text
                          class={`w-3 text-center text-[11px] leading-[14px] text-muted-foreground transition-transform duration-150 ${
                            collapsed() ? "rotate-0" : "rotate-90"
                          }`}
                        >
                          ▸
                        </Text>
                      </View>
                    </Button>
                  </Collapsible>
                </View>
              </If>
            );
          }}
        </Each>

        <If when={filteredTasks().length === 0 && !matchTop(["首页", "队伍", "主题包"])}>
          <View class="py-6 px-2 items-center">
            <Text class="text-[12px] leading-[16px] text-muted-foreground">没有匹配的任务</Text>
          </View>
        </If>
      </Scroll>

      {/* Fixed footer: 统计 / 设置 + version */}
      <View class="shrink-0 px-1.5 py-1.5 border-t border-black/[0.06] dark:border-white/[0.08] gap-0.5">
        <TopNavItem
          testID="nav-stats-btn"
          label="统计"
          glyph="stats"
          selected={activePage() === "stats"}
          onPress={selectStats}
        />
        <Button
          testID="nav-settings-btn"
          accessibilityLabel="设置"
          selected={activePage() === "settings"}
          onPress={selectSettings}
          class={`w-full min-h-[30px] pl-2 pr-2 py-0.5 rounded-[7px] flex-row items-center gap-1.5 transition-all duration-150 ease-out active:scale-[0.985] ${
            activePage() === "settings"
              ? "bg-[#0067C0]/[0.12] dark:bg-[#3B82F6]/[0.2]"
              : "bg-transparent hover:bg-black/[0.04] dark:hover:bg-white/[0.05]"
          }`}
        >
          <NavGlyph kind="settings" active={activePage() === "settings"} />
          <Text
            class={`text-[13px] leading-[18px] flex-1 ${
              activePage() === "settings"
                ? "font-semibold text-[#005A9E] dark:text-[#93C5FD]"
                : "font-normal text-[#374151] dark:text-foreground/85"
            }`}
          >
            设置
          </Text>
          <If when={sidebarWidth() >= 148}>
            <Text class="text-[11px] leading-[15px] text-muted-foreground/70 shrink-0" style={{ fontVariant: ["tabular-nums"] }}>
              v1.0.0
            </Text>
          </If>
        </Button>
      </View>
    </View>
  );
}
