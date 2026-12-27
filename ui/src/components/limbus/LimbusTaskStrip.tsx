import { Scroll, Text, View } from "nsh";
import { Tab, Tabs } from "nsh/base";
import { selectedTaskId, selectTask, taskStatus, tasks } from "../../store";

export function LimbusTaskStrip() {
  return (
    <View
      testID="limbus-task-strip"
      class="shrink-0 border-b border-[#E8E2D8]/10"
      style={{
        backgroundColor: "rgba(52, 43, 38, 0.88)",
        backdropFilter: "blur(32px) saturate(1.1)",
      }}
    >
      <Scroll
        horizontal
        scrollbar={false}
        contentClass="px-2.5 py-1.5 flex-row items-center"
      >
        <Tabs
          orientation="horizontal"
          accessibilityLabel="任务切换"
          indicatorClass="inset-y-0 rounded-[2px] bg-[#5A2D29]"
          indicatorStyle={{
            borderBottomWidth: 2,
            borderBottomColor: "#C93832",
          }}
          class="flex-row items-center gap-1"
        >
          <Each of={tasks} key={(t) => t.id}>
            {(task) => {
              const active = () => selectedTaskId() === task().id;
              const running = () => taskStatus().running && taskStatus().taskId === task().id;
              return (
                <Tab
                  testID={`limbus-task-tab-${task().id}`}
                  accessibilityLabel={task().name}
                  selected={active()}
                  onPress={() => selectTask(task().id)}
                  class="relative h-[26px] px-2.5 rounded-[2px] flex-row items-center gap-1.5 shrink-0 bg-transparent hover:bg-[#493D35]/45 transition-colors duration-150 ease-out active:scale-[0.97]"
                >
                  <If when={running()}>
                    <View class="size-1.5 rounded-full bg-[#5E9960]" />
                  </If>
                  <Text
                    class={`text-[12px] leading-[16px] font-medium ${
                      active() ? "text-[#F7F1E8]" : "text-[#CFC4B8]"
                    }`}
                  >
                    {task().name}
                  </Text>
                </Tab>
              );
            }}
          </Each>
        </Tabs>
      </Scroll>
    </View>
  );
}
