import { Scroll, signal, Text, View, windowSize } from "nsh";
import { Button, Popover, Tab, Tabs } from "nsh/base";
import { selectedTaskId, selectTask, taskStatus, tasks } from "../../store";
import type { TaskMeta } from "../../types";
import { FieldInput } from "../ui";

const QUICK_TASK_IDS = [
  "preview",
  "mirror_dungeon",
  "infinite_battle",
  "schemacraft",
  "daily_task",
  "claim_rewards",
  "enkephalin",
] as const;

const QUICK_TASK_SET = new Set<string>(QUICK_TASK_IDS);

export function LimbusTaskStrip() {
  const popoverOpen = signal(false);
  const query = signal("");

  const quickTasks = () =>
    QUICK_TASK_IDS.map((id) => tasks.find((t) => t.id === id)).filter(
      (t): t is TaskMeta => Boolean(t),
    );

  const activeOverflowTask = () => {
    const id = selectedTaskId();
    if (QUICK_TASK_SET.has(id)) return null;
    return tasks.find((t) => t.id === id) ?? null;
  };

  const overflowRunning = () =>
    taskStatus().running && !QUICK_TASK_SET.has(taskStatus().taskId);

  const groupedTasks = () => {
    const q = query().trim().toLowerCase();
    const groups = new Map<string, TaskMeta[]>();
    for (const t of tasks) {
      if (q) {
        const hay = `${t.name} ${t.id} ${t.group} ${t.description}`.toLowerCase();
        if (!hay.includes(q)) continue;
      }
      const list = groups.get(t.group) ?? [];
      list.push(t);
      groups.set(t.group, list);
    }
    return Array.from(groups.entries()).map(([group, items]) => ({ group, items }));
  };

  const winW = () => windowSize().width || 680;
  const winH = () => windowSize().height || 476;
  const popupWidth = () => Math.min(540, Math.round(winW() * 0.92));
  const popupMaxHeight = () => Math.round(winH() * 0.72);
  const popupCols = () => (popupWidth() >= 480 ? 3 : 2);

  const pickTask = (taskId: string) => {
    selectTask(taskId);
    popoverOpen.set(false);
    query.set("");
  };

  return (
    <View
      testID="limbus-task-strip"
      class="shrink-0 flex-row items-center gap-1 px-2 py-1 border-b border-[#E8E2D8]/10"
      style={{
        backgroundColor: "rgba(52, 43, 38, 0.88)",
        backdropFilter: "blur(32px) saturate(1.1)",
      }}
    >
      <Scroll
        horizontal
        scrollbar={false}
        class="flex-1 min-w-0"
        contentClass="flex-row items-center"
      >
        <Tabs
          orientation="horizontal"
          accessibilityLabel="高频任务切换"
          indicatorClass="inset-y-0 rounded-[2px] bg-[#5A2D29]"
          indicatorStyle={{
            borderBottomWidth: 2,
            borderBottomColor: "#C93832",
          }}
          class="flex-row items-center gap-1"
        >
          <Each of={quickTasks()} key={(t) => t.id}>
            {(task) => {
              const active = () => selectedTaskId() === task().id;
              const running = () =>
                task().id !== "preview" &&
                taskStatus().running &&
                taskStatus().taskId === task().id;
              return (
                <Tab
                  testID={`limbus-task-tab-${task().id}`}
                  accessibilityLabel={task().name}
                  selected={active()}
                  onPress={() => selectTask(task().id)}
                  class="relative h-[26px] px-2 rounded-[2px] flex-row items-center gap-1 shrink-0 bg-transparent hover:bg-[#493D35]/45 transition-colors duration-150 ease-out active:scale-[0.97]"
                >
                  <If when={running()}>
                    <View class="size-1.5 rounded-full bg-[#5E9960]" />
                  </If>
                  <Text
                    class={`text-[12px] leading-[16px] font-medium ${
                      active() ? "text-[#F7F1E8]" : "text-[#CFC4B8]"
                    }`}
                    style={{ numberOfLines: 1 }}
                  >
                    {task().name}
                  </Text>
                </Tab>
              );
            }}
          </Each>
        </Tabs>
      </Scroll>

      <View class="w-px h-4 bg-[#E8E2D8]/14 shrink-0" />

      <Popover
        open={popoverOpen()}
        onOpenChange={(e) => {
          popoverOpen.set(e.open);
          if (!e.open) query.set("");
        }}
        placement="bottom"
        align="end"
        offset={6}
        popupClass="bg-popover rounded-[2px] border border-[#5D4F46] shadow-2xl p-2.5 gap-2 origin-top transition-all duration-150 ease-out"
        popupStartingClass="opacity-0 scale-95 -translate-y-1"
        popupEndingClass="opacity-0 scale-95 -translate-y-1 transition-all duration-100"
        trigger={
          <View
            testID="limbus-all-tasks-trigger"
            role="button"
            accessibilityLabel={
              activeOverflowTask()
                ? `当前任务 ${activeOverflowTask()!.name}，展开全部任务`
                : `展开全部 ${tasks.length} 个任务`
            }
            class={`h-[26px] px-2 rounded-[2px] flex-row items-center gap-1 shrink-0 border border-transparent transition-colors duration-150 ease-out active:scale-[0.97] ${
              activeOverflowTask()
                ? "bg-[#5A2D29] text-[#F7F1E8]"
                : "bg-[#3F342E]/75 hover:bg-[#4D4038]"
            }`}
            style={
              activeOverflowTask()
                ? { borderBottomWidth: 2, borderBottomColor: "#C93832" }
                : undefined
            }
          >
            <If when={overflowRunning()}>
              <View class="size-1.5 rounded-full bg-[#5E9960] shrink-0" />
            </If>
            <Text
              class={`text-[12px] leading-[16px] font-medium max-w-[112px] ${
                activeOverflowTask() ? "text-[#F7F1E8]" : "text-[#E8E2D8]"
              }`}
              style={{ numberOfLines: 1 }}
            >
              {activeOverflowTask() ? activeOverflowTask()!.name : `全部 ${tasks.length}`}
            </Text>
            <Text class="text-[10px] leading-[12px] text-[#C7BCB0] shrink-0">▾</Text>
          </View>
        }
      >
        <View
          class="gap-2"
          style={{ width: popupWidth() - 22, maxHeight: popupMaxHeight() }}
        >
          <View class="flex-row items-center gap-1.5 shrink-0">
            <View class="flex-1 min-w-0">
              <FieldInput
                testID="limbus-task-search-input"
                accessibilityLabel="搜索任务"
                value={query()}
                placeholder="搜索任务名称或分组…"
                onChange={(v) => query.set(v)}
              />
            </View>
            <If when={query().trim().length > 0}>
              <Button
                accessibilityLabel="清空搜索"
                onPress={() => query.set("")}
                class="h-[28px] px-2 rounded-[2px] bg-[#3F342E] hover:bg-[#4D4038] items-center justify-center shrink-0"
              >
                <Text class="text-[11px] text-[#E8E2D8]">清空</Text>
              </Button>
            </If>
          </View>

          <Scroll
            class="min-h-0"
            style={{ maxHeight: Math.max(160, popupMaxHeight() - 56) }}
            contentClass="gap-2.5 pb-1"
          >
            <If
              when={groupedTasks().length > 0}
              else={
                <View class="py-6 items-center justify-center">
                  <Text class="text-[12px] text-muted-foreground">没有匹配的任务</Text>
                </View>
              }
            >
              <Each of={groupedTasks()} key={(g) => g.group}>
                {(section) => (
                  <View class="gap-1">
                    <View class="flex-row items-center gap-1.5 px-0.5">
                      <View class="w-[2px] h-2.5 bg-[#C93832]" />
                      <Text class="text-[11px] leading-[14px] font-medium text-[#C7BCB0]">
                        {`${section().group} · ${section().items.length}`}
                      </Text>
                    </View>
                    <View class="flex-row flex-wrap gap-1.5">
                      <Each of={section().items} key={(t) => t.id}>
                        {(task) => {
                          const active = () => selectedTaskId() === task().id;
                          const running = () =>
                            task().id !== "preview" &&
                            taskStatus().running &&
                            taskStatus().taskId === task().id;
                          return (
                            <Button
                              testID={`limbus-popover-task-${task().id}`}
                              accessibilityLabel={task().name}
                              onPress={() => pickTask(task().id)}
                              class={`h-[30px] px-2 rounded-[2px] flex-row items-center justify-between gap-1 border transition-colors duration-150 ease-out active:scale-[0.98] ${
                                active()
                                  ? "bg-[#5A2D29] border-[#C93832]/75"
                                  : "bg-[#3A302A]/85 border-[#5D4F46]/60 hover:bg-[#493D35]"
                              }`}
                              style={{
                                width: popupCols() === 3 ? "32%" : "48.5%",
                              }}
                            >
                              <View class="flex-row items-center gap-1 flex-1 min-w-0">
                                <If when={running()}>
                                  <View class="size-1.5 rounded-full bg-[#5E9960] shrink-0" />
                                </If>
                                <Text
                                  class={`text-[12px] leading-[16px] font-medium flex-1 min-w-0 ${
                                    active() ? "text-[#F7F1E8]" : "text-[#E8E2D8]"
                                  }`}
                                  style={{ numberOfLines: 1 }}
                                >
                                  {task().name}
                                </Text>
                              </View>
                              <If when={Boolean(task().queueable)}>
                                <Text class="text-[9.5px] leading-[12px] text-[#DDA6A2] shrink-0">
                                  队列
                                </Text>
                              </If>
                            </Button>
                          );
                        }}
                      </Each>
                    </View>
                  </View>
                )}
              </Each>
            </If>
          </Scroll>
        </View>
      </Popover>
    </View>
  );
}
