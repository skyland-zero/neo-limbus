import { Scroll, Text, View } from "nsh";
import { Button } from "nsh/base";
import { selectedTaskId, selectTask, taskStatus, tasks } from "../../store";

export function LimbusTaskStrip() {
  return (
    <View
      testID="limbus-task-strip"
      class="shrink-0 bg-[#14100C]"
    >
      <Scroll
        horizontal
        scrollbar={false}
        contentClass="px-2.5 py-1.5 flex-row items-center gap-1"
      >
        <Each of={tasks} key={(t) => t.id}>
          {(task) => {
            const active = () => selectedTaskId() === task().id;
            const running = () => taskStatus().running && taskStatus().taskId === task().id;
            return (
              <Button
                testID={`limbus-task-tab-${task().id}`}
                accessibilityLabel={task().name}
                selected={active()}
                onPress={() => selectTask(task().id)}
                class={`relative h-[26px] px-2.5 rounded-[2px] flex-row items-center gap-1.5 shrink-0 transition-colors ${
                  active()
                    ? "bg-[#2C2113]"
                    : "bg-transparent hover:bg-[#1F1811]"
                }`}
              >
                <If when={running()}>
                  <View class="size-1.5 rounded-full bg-[#6B9F55]" />
                </If>
                <Text
                  class={`text-[12px] leading-[16px] ${
                    active() ? "font-semibold text-[#F0CF7A]" : "text-[#B5A790]"
                  }`}
                >
                  {task().name}
                </Text>
                <If when={active()}>
                  <View class="absolute bottom-0 left-1 right-1 h-[2px] bg-[#D4A94E]" />
                </If>
              </Button>
            );
          }}
        </Each>
      </Scroll>
    </View>
  );
}
