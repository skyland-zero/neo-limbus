import { Canvas, Text, View, type CanvasRenderingContext2D } from "nsh";
import { Button } from "nsh/base";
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
        const tint = props.active ? "#E8C670" : "#9C8F7A";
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

  return (
    <View
      testID="limbus-dock"
      class="h-[54px] shrink-0 flex-row items-stretch"
      style={{
        backgroundColor: "#110E0A",
        backgroundImage: "linear-gradient(180deg, #1B1510 0%, #0C0907 100%)",
        boxShadow: "0 -4px 18px rgba(0, 0, 0, 0.55)",
      }}
    >
      <Each of={[...items]} key={(it) => it.id}>
        {(item) => {
          const active = () => activePage() === item().id;
          const runningDot = () => item().id === "task" && taskStatus().running;
          return (
            <Button
              testID={item().testID}
              accessibilityLabel={`${item().zh} ${item().en}`}
              selected={active()}
              onPress={item().onPress}
              class={`relative flex-1 min-w-0 items-center justify-center gap-0.5 transition-colors ${
                active() ? "bg-[#2A2013]" : "bg-transparent hover:bg-[#1D160F]"
              }`}
            >
              <If when={active()}>
                <View
                  class="absolute bottom-0 left-3 right-3 h-[2px]"
                  style={{
                    backgroundColor: "#E8C670",
                    boxShadow: "0 0 8px rgba(232,198,112,0.7)",
                  }}
                />
              </If>
              <View class="flex-row items-center gap-1.5">
                <DockGlyph kind={item().glyph} active={active()} />
                <Text
                  class={`text-[13px] leading-[16px] ${
                    active() ? "font-bold text-[#F0CF7A]" : "font-medium text-[#C8BBA4]"
                  }`}
                >
                  {item().zh}
                </Text>
                <If when={runningDot()}>
                  <View class="size-1.5 rounded-full bg-[#6B9F55]" />
                </If>
              </View>
              <Text
                class={`text-[8.5px] leading-[10px] ${
                  active() ? "text-[#D4A94E]" : "text-[#7A6D5A]"
                }`}
                style={{ letterSpacing: 1.2 }}
              >
                {item().en}
              </Text>
            </Button>
          );
        }}
      </Each>
    </View>
  );
}
