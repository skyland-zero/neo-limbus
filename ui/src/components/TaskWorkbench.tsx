import { createMotion, effect, Scroll, signal, Text, View } from "nsh";
import {
  Accordion,
  AccordionHeader,
  AccordionItem,
  AccordionPanel,
  AccordionTrigger,
  Tab,
  Tabs,
} from "nsh/base";
import {
  afterCompletionOpen,
  afterCompletionSummary,
  currentTask,
  getTaskOpt,
  resetTaskOpts,
  runningSummary,
  selectTeams,
  setTaskOpt,
  startTask,
  stopTask,
  taskStatus,
} from "../store";
import type { CompactTaskTab, OptionDef, TaskMeta } from "../types";
import {
  ActionButton,
  CenteredDialog,
  CompactNumberInput,
  FieldInput,
  GROUP_CARD_CLASS,
  MiniSwitch,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  SelectBox,
  StatusBadge,
} from "./ui";

export function TaskHeader(props: {
  showTabs?: () => boolean;
  activeTab?: () => CompactTaskTab;
  onSelectTab?: (tab: CompactTaskTab) => void;
}) {
  const task = () => currentTask();
  const isThisRunning = () => taskStatus().running && taskStatus().taskId === task().id;
  const isOtherRunning = () =>
    task().id !== "screenshot" && taskStatus().running && taskStatus().taskId !== task().id;
  const switchConfirmOpen = signal(false);
  const rs = () => runningSummary();

  return (
    <View class="px-3.5 py-2 bg-card/55 border-b border-border/80 flex-row flex-wrap items-center justify-between gap-2 shrink-0">
      <View class="flex-row items-center gap-2 min-w-0 flex-1 flex-wrap">
        <View
          class={`size-2 rounded-full shrink-0 ${
            isThisRunning() ? "bg-[#16A34A]" : "bg-[#94A3B8]"
          }`}
        />
        <Text class="text-[14px] leading-[20px] font-semibold text-foreground shrink-0">
          {task().name}
        </Text>
        <If when={!props.showTabs?.()}>
          <StatusBadge
            text={isThisRunning() ? taskStatus().stage : "已就绪"}
            tone={isThisRunning() ? "ok" : "info"}
          />
        </If>

        <If when={Boolean(props.showTabs?.())}>
          <View class="h-4 w-px bg-border shrink-0" />
          <Tabs
            orientation="horizontal"
            indicatorClass="inset-y-[2px] rounded-[5px] bg-card border border-border"
            class="flex-row items-center p-0.5 rounded-[7px] bg-muted border border-border/60 gap-0.5 shrink-0"
            accessibilityLabel="任务视图切换"
          >
            <Tab
              testID="tab-task-config"
              selected={props.activeTab?.() === "config"}
              onPress={() => props.onSelectTab?.("config")}
              class="h-[26px] px-2.5 rounded-[5px] border border-transparent items-center justify-center shrink-0 bg-transparent hover:bg-card/35 transition-colors duration-150"
            >
              <Text
                class={`text-[12px] leading-[16px] font-medium shrink-0 ${
                  props.activeTab?.() === "config"
                    ? "text-foreground"
                    : "text-muted-foreground"
                }`}
                style={{ numberOfLines: 1 }}
              >
                任务配置
              </Text>
            </Tab>
            <Tab
              testID="tab-task-monitor"
              selected={props.activeTab?.() === "monitor"}
              onPress={() => props.onSelectTab?.("monitor")}
              class="h-[26px] px-2.5 rounded-[5px] border border-transparent flex-row items-center justify-center gap-1.5 shrink-0 bg-transparent hover:bg-card/35 transition-colors duration-150"
            >
              <Text
                class={`text-[12px] leading-[16px] font-medium shrink-0 ${
                  props.activeTab?.() === "monitor"
                    ? "text-foreground"
                    : "text-muted-foreground"
                }`}
                style={{ numberOfLines: 1 }}
              >
                运行监控
              </Text>
              <If when={taskStatus().running}>
                <View class="size-1.5 rounded-full bg-[#16A34A]" />
              </If>
            </Tab>
          </Tabs>
        </If>
      </View>

      <View class="flex-row items-center gap-1.5 shrink-0">
        <If when={task().options.length > 0}>
          <ActionButton
            label="重置"
            size="xs"
            variant="ghost"
            onPress={() => resetTaskOpts(task().id)}
          />
        </If>
        <If
          when={isThisRunning()}
          else={
            <ActionButton
              testID="task-start-btn"
              label={
                task().id === "screenshot"
                  ? "截图"
                  : isOtherRunning()
                    ? "切换并启动"
                    : "启动"
              }
              size="sm"
              variant={isOtherRunning() ? "outline" : "primary"}
              onPress={() => {
                if (isOtherRunning()) switchConfirmOpen.set(true);
                else startTask(task().id);
              }}
            />
          }
        >
          <ActionButton
            testID="task-stop-btn"
            label="停止"
            size="sm"
            variant="destructive"
            onPress={() => stopTask()}
          />
        </If>
      </View>

      <CenteredDialog
        testID="switch-task-confirm-dialog"
        open={switchConfirmOpen()}
        accessibilityLabel="切换正在运行的任务"
        onOpenChange={(e) => {
          if (!e.open) switchConfirmOpen.set(false);
        }}
        class="w-[400px]"
      >
        <View class="px-5 py-4 gap-3.5">
          <View class="gap-1.5">
            <Text class="text-[15px] leading-[22px] font-semibold text-foreground">
              切换正在运行的任务？
            </Text>
            <Text class="text-[12px] leading-[18px] text-muted-foreground">
              {`当前正在运行「${taskStatus().taskName}」${rs().isQueue ? `（队列 ${rs().queueLabel}）` : ""}，切换后将停止当前运行并立即启动「${task().name}」。`}
            </Text>
          </View>
          <View class="flex-row items-center justify-end gap-2 pt-2 border-t border-border/80">
            <ActionButton
              testID="switch-task-cancel-btn"
              label="取消"
              variant="secondary"
              onPress={() => switchConfirmOpen.set(false)}
            />
            <ActionButton
              testID="switch-task-confirm-btn"
              label="停止并启动"
              variant="destructive"
              onPress={() => {
                switchConfirmOpen.set(false);
                startTask(task().id);
              }}
            />
          </View>
        </View>
      </CenteredDialog>
    </View>
  );
}

function OptionRow(props: {
  task: TaskMeta;
  opt: OptionDef;
  divider: boolean;
}) {
  const val = () => getTaskOpt(props.task.id, props.opt.key);
  const items = () => {
    const raw = typeof props.opt.choices === "function" ? props.opt.choices() : (props.opt.choices ?? []);
    return raw.map((c) => ({ value: c.value, title: c.label }));
  };

  return (
    <View
      class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${
        props.divider ? ROW_DIVIDER_CLASS : ""
      }`}
    >
      <View class="flex-1 min-w-0 gap-0.5">
        <Text class="text-[13px] leading-[18px] font-medium text-foreground">
          {props.opt.label}
        </Text>
        <If when={Boolean(props.opt.help)}>
          <Text class="text-[11px] leading-[15px] text-muted-foreground">
            {props.opt.help}
          </Text>
        </If>
      </View>

      <View class="shrink-0">
        <If when={props.opt.kind === "switch"}>
          <MiniSwitch
            testID={`opt-${props.task.id}-${props.opt.key}`}
            label={props.opt.label}
            checked={val() === "on"}
            onChange={(checked) => setTaskOpt(props.task.id, props.opt.key, checked ? "on" : "off")}
          />
        </If>
        <If when={props.opt.kind === "select"}>
          <SelectBox
            testID={`opt-${props.task.id}-${props.opt.key}`}
            accessibilityLabel={props.opt.label}
            items={items()}
            value={val()}
            triggerClass="w-[156px]"
            onChange={(next) => setTaskOpt(props.task.id, props.opt.key, next)}
          />
        </If>
        <If when={props.opt.kind === "number"}>
          <View class="w-[110px]">
            <CompactNumberInput
              testID={`opt-${props.task.id}-${props.opt.key}`}
              accessibilityLabel={props.opt.label}
              value={val()}
              min={props.opt.min}
              max={props.opt.max}
              step={props.opt.step}
              onChange={(next) => setTaskOpt(props.task.id, props.opt.key, next)}
            />
          </View>
        </If>
        <If when={props.opt.kind === "text"}>
          <View class="w-[180px]">
            <FieldInput
              testID={`opt-${props.task.id}-${props.opt.key}`}
              accessibilityLabel={props.opt.label}
              value={val()}
              onChange={(next) => setTaskOpt(props.task.id, props.opt.key, next)}
            />
          </View>
        </If>
      </View>
    </View>
  );
}

export function TaskWorkbench(props: { hideHeader?: () => boolean }) {
  const advancedOpen = signal<string[]>([]);
  const task = () => currentTask();

  const regularGroups = () => {
    const map = new Map<string, OptionDef[]>();
    for (const o of task().options) {
      if (o.advanced) continue;
      const sec = o.section?.trim() || "参数配置";
      const arr = map.get(sec) ?? [];
      arr.push(o);
      map.set(sec, arr);
    }
    return Array.from(map.entries()).map(([name, opts]) => ({ name, opts }));
  };

  const advancedOptions = () => task().options.filter((o) => o.advanced);
  const advancedModified = () =>
    advancedOptions().filter((o) => getTaskOpt(task().id, o.key) !== o.defaultValue).length;

  const contentMotion = createMotion();
  let lastTaskId = "";
  effect(() => {
    const id = task().id;
    if (lastTaskId && id !== lastTaskId) {
      void contentMotion.play("fadeIn", { duration: 160, easing: "easeOut" });
    }
    lastTaskId = id;
  });

  return (
    <View class="flex-1 min-h-0 flex-col">
      <If when={!props.hideHeader?.()}>
        <TaskHeader />
      </If>

      <View style={contentMotion.style} class="flex-1 min-h-0">
      <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3 pb-6">
        <View class="flex-row flex-wrap items-center justify-between gap-2">
          <Text class="text-[12px] leading-[17px] text-muted-foreground flex-1 min-w-[200px]">
            {task().description}
          </Text>
          <If when={task().id === "mirror_dungeon"}>
            <ActionButton
              label="管理镜牢轮换 ›"
              size="xs"
              variant="outline"
              onPress={() => selectTeams("rotation")}
            />
          </If>
          <If when={task().id === "daily_task"}>
            <ActionButton
              label="管理日常配队 ›"
              size="xs"
              variant="outline"
              onPress={() => selectTeams("daily")}
            />
          </If>
        </View>

        <If when={task().options.length === 0}>
          <View class={`${GROUP_CARD_CLASS} p-5 items-center gap-1.5`}>
            <Text class="text-[14px] leading-[20px] font-medium text-foreground">
              免配置任务
            </Text>
            <Text class="text-[12px] leading-[16px] text-muted-foreground text-center">
              直接点击右上角按钮即可执行；可在运行监控 Tab 中查看日志与画面。
            </Text>
          </View>
        </If>

        <Each of={regularGroups()} key={(g) => `${task().id}-${g.name}`}>
          {(sec) => (
            <SectionBlock>
              <Text class="px-0.5 text-[12px] leading-[16px] text-muted-foreground">
                {sec().name}
              </Text>
              <View class={GROUP_CARD_CLASS}>
                <Each of={sec().opts} key={(o) => `${task().id}-${o.key}`}>
                  {(opt, idx) => (
                    <OptionRow task={task()} opt={opt()} divider={idx() > 0} />
                  )}
                </Each>
              </View>
            </SectionBlock>
          )}
        </Each>

        <If when={advancedOptions().length > 0}>
          <Accordion value={advancedOpen()} onChange={(e) => advancedOpen.set(e.value)}>
            <AccordionItem value="advanced" class={GROUP_CARD_CLASS}>
              <AccordionHeader level={3}>
                <AccordionTrigger class="w-full min-h-[38px] px-3.5 py-1.5 bg-transparent hover:bg-foreground/[0.04] flex-row items-center justify-between transition-colors">
                  <View class="flex-row items-center gap-2">
                    <Text class="text-[13px] leading-[18px] font-medium text-foreground">
                      {`高级配置（${advancedOptions().length} 项）`}
                    </Text>
                    <If when={advancedModified() > 0}>
                      <StatusBadge
                        text={`已改 ${advancedModified()}`}
                        tone="info"
                        textClass="text-[11px] leading-[14px]"
                      />
                    </If>
                  </View>
                  <Text
                    class={`text-[12px] text-muted-foreground transition-transform duration-150 ease-out ${
                      advancedOpen().includes("advanced") ? "rotate-90" : "rotate-0"
                    }`}
                  >
                    ▸
                  </Text>
                </AccordionTrigger>
              </AccordionHeader>
              <AccordionPanel reveal>
                <View class={ROW_DIVIDER_CLASS}>
                  <Each of={advancedOptions()} key={(o) => `${task().id}-adv-${o.key}`}>
                    {(opt, idx) => (
                      <OptionRow task={task()} opt={opt()} divider={idx() > 0} />
                    )}
                  </Each>
                </View>
              </AccordionPanel>
            </AccordionItem>
          </Accordion>
        </If>

        <If when={task().queueable}>
          <View class={`${GROUP_CARD_CLASS} px-3.5 py-2.5 flex-row flex-wrap items-center justify-between gap-2`}>
            <View class="gap-0.5 flex-1 min-w-0">
              <Text class="text-[13px] leading-[18px] font-medium text-foreground">结束后操作</Text>
              <Text class="text-[11px] leading-[15px] text-muted-foreground">
                {afterCompletionSummary()}
              </Text>
            </View>
            <ActionButton
              label="配置…"
              size="xs"
              variant="secondary"
              onPress={() => afterCompletionOpen.set(true)}
            />
          </View>
        </If>
      </Scroll>
      </View>
    </View>
  );
}
