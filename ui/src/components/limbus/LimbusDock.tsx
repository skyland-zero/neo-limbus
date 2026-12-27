import { Canvas, Text, View, type CanvasRenderingContext2D } from "nsh";
import { Progress, Tab, Tabs } from "nsh/base";
import {
  activePage,
  selectHome,
  selectSettings,
  selectStats,
  selectTask,
  selectTeams,
  selectThemePacks,
  selectedTaskId,
  taskStatus,
} from "../../store";
import type { NavPage } from "../../types";

type DockGlyphKind = "window" | "drive" | "sinners" | "packs" | "theater" | "config";

function DockGlyph(props: { kind: DockGlyphKind; active: boolean }) {
  return (
    <Canvas
      style={{ width: 16, height: 16 }}
      draw={(cx: CanvasRenderingContext2D) => {
        const tint = props.active ? "#F7F1E8" : "#C2B6A9";
        cx.strokeStyle = tint;
        cx.fillStyle = tint;
        cx.lineWidth = 1.3;
        cx.lineCap = "square";
        cx.lineJoin = "miter";

        if (props.kind === "window") {
          cx.strokeRect(2, 2.5, 12, 11);
          cx.beginPath();
          cx.moveTo(2, 6.2);
          cx.lineTo(14, 6.2);
          cx.moveTo(8, 6.2);
          cx.lineTo(8, 13.5);
          cx.stroke();
        } else if (props.kind === "drive") {
          cx.beginPath();
          cx.moveTo(2.5, 12.5);
          cx.lineTo(8, 2.5);
          cx.lineTo(13.5, 12.5);
          cx.closePath();
          cx.stroke();
          cx.beginPath();
          cx.moveTo(8, 6.5);
          cx.lineTo(8, 10.5);
          cx.stroke();
        } else if (props.kind === "sinners") {
          cx.strokeRect(2, 3, 3.3, 10);
          cx.strokeRect(6.35, 3, 3.3, 10);
          cx.strokeRect(10.7, 3, 3.3, 10);
        } else if (props.kind === "packs") {
          cx.strokeRect(2.2, 2.5, 4.8, 4.8);
          cx.strokeRect(9, 2.5, 4.8, 4.8);
          cx.strokeRect(2.2, 9, 4.8, 4.8);
          cx.strokeRect(9, 9, 4.8, 4.8);
        } else if (props.kind === "theater") {
          cx.beginPath();
          cx.moveTo(2, 13);
          cx.lineTo(14, 13);
          cx.moveTo(4, 13);
          cx.lineTo(4, 8);
          cx.moveTo(8, 13);
          cx.lineTo(8, 4);
          cx.moveTo(12, 13);
          cx.lineTo(12, 6.5);
          cx.stroke();
        } else {
          cx.beginPath();
          cx.arc(8, 8, 5, 0, Math.PI * 2);
          cx.stroke();
          cx.beginPath();
          cx.arc(8, 8, 2, 0, Math.PI * 2);
          cx.fill();
        }
      }}
    />
  );
}

interface DockItemDef {
  id: NavPage;
  testID: string;
  zh: string;
  en: string;
  glyph: DockGlyphKind;
  onPress: () => void;
}

export function LimbusDock() {
  const items: readonly DockItemDef[] = [
    { id: "home", testID: "dock-home-btn", zh: "车窗", en: "WINDOW", glyph: "window", onPress: selectHome },
    {
      id: "task",
      testID: "dock-drive-btn",
      zh: "驾驶",
      en: "DRIVE",
      glyph: "drive",
      onPress: () => selectTask(selectedTaskId() || "mirror_dungeon"),
    },
    { id: "teams", testID: "dock-teams-btn", zh: "罪人", en: "SINNERS", glyph: "sinners", onPress: () => selectTeams() },
    { id: "theme-packs", testID: "dock-packs-btn", zh: "主题", en: "PACKS", glyph: "packs", onPress: selectThemePacks },
    { id: "stats", testID: "dock-stats-btn", zh: "档案", en: "THEATER", glyph: "theater", onPress: selectStats },
    { id: "settings", testID: "dock-settings-btn", zh: "终端", en: "CONFIG", glyph: "config", onPress: selectSettings },
  ];

  const isHome = () => activePage() === "home";

  return (
    <View class="relative shrink-0">
      <Tabs
        testID="limbus-dock"
        orientation="horizontal"
        accessibilityLabel="主导航"
        indicatorClass="inset-y-0 bg-[#6E2A25]/82"
        indicatorStyle={{
          borderBottomWidth: 2,
          borderBottomColor: "#D84239",
        }}
        class="h-[54px] shrink-0 flex-row items-stretch border-t border-[#E8E2D8]/12 transition-colors duration-200 ease-out"
        style={{
          backdropFilter: "blur(40px) saturate(1.15)",
          backgroundColor: isHome() ? "rgba(46, 37, 32, 0.82)" : "rgba(46, 37, 32, 0.90)",
        }}
      >
        <Each of={[...items]} key={(it) => it.id}>
          {(item) => {
            const active = () => activePage() === item().id;
            const runningDot = () => item().id === "task" && taskStatus().running;
            return (
              <Tab
                testID={item().testID}
                accessibilityLabel={`${item().zh} ${item().en}`}
                selected={active()}
                onPress={item().onPress}
                class="relative flex-1 min-w-0 items-center justify-center gap-0.5 bg-transparent hover:bg-[#493D35]/45 transition-colors duration-150 ease-out active:scale-[0.96]"
              >
                <View class="flex-row items-center gap-1.5">
                  <DockGlyph kind={item().glyph} active={active()} />
                  <Text
                    class={`text-[13px] leading-[16px] font-medium ${
                      active() ? "text-[#F7F1E8]" : "text-[#DDD4C8]"
                    }`}
                  >
                    {item().zh}
                  </Text>
                  <If when={runningDot()}>
                    <View class="size-1.5 rounded-full bg-[#5E9960]" />
                  </If>
                </View>
                <Text
                  class={`text-[8.5px] leading-[10px] ${
                    active() ? "text-[#E6B2AE]" : "text-[#A99D91]"
                  }`}
                  style={{ letterSpacing: 1.2 }}
                >
                  {item().en}
                </Text>
              </Tab>
            );
          }}
        </Each>
      </Tabs>
      <If when={taskStatus().running && taskStatus().progress !== null}>
        <View class="absolute top-0 left-0 right-0" style={{ pointerEvents: "none" }}>
          <Progress
            value={taskStatus().progress ?? 0}
            class="w-full"
            trackClass="h-[2px] w-full bg-transparent"
            indicatorClass="h-full bg-[#67A86A] transition-all duration-300 ease-out"
          />
        </View>
      </If>
    </View>
  );
}
