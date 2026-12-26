import { Image, Text, View, type JSX } from "nsh";
import { Button, TitleBar } from "nsh/base";
import { isAvailable as desktopAvailable } from "nsh/desktop";
import appIcon from "../../../assets/app_icon.png";
import {
  dailyStats,
  dataMode,
  selectStats,
  statsSummary,
} from "../../store";
import { DeviceMenuButton } from "../DeviceMenuButton";
import { ThemeMenuButton } from "../ThemeMenuButton";

function ResourcePill(props: { label: string; value: string; accent: string; onPress?: () => void }) {
  return (
    <Button
      accessibilityLabel={`${props.label} ${props.value}`}
      onPress={props.onPress}
      class="h-[24px] px-2 rounded-[2px] bg-[#1E1813]/75 hover:bg-[#2A2118] flex-row items-center gap-1.5 transition-colors shrink-0"
    >
      <View class="size-1.5 rounded-full shrink-0" style={{ backgroundColor: props.accent }} />
      <Text class="text-[10px] leading-[12px] text-[#A4957D]">{props.label}</Text>
      <Text
        class="text-[11px] leading-[14px] font-semibold text-[#EDE6D6]"
        style={{ fontVariant: ["tabular-nums"] }}
      >
        {props.value}
      </Text>
    </Button>
  );
}

export function LimbusTitleBar() {
  const BarContainer = (p: { children?: JSX.Element }) => {
    if (desktopAvailable) {
      return (
        <TitleBar
          class="h-[40px] items-center shrink-0"
          style={{
            backgroundColor: "#110E0A",
            backgroundImage: "linear-gradient(180deg, #191410 0%, #0F0C09 100%)",
            boxShadow: "0 2px 10px rgba(0, 0, 0, 0.45)",
          }}
        >
          <View class="flex-1 flex-row items-center justify-between gap-2 pl-2.5 pr-1.5">
            {p.children}
          </View>
        </TitleBar>
      );
    }
    return (
      <View
        class="h-[40px] pl-2.5 pr-2 flex-row items-center justify-between gap-2 shrink-0"
        style={{
          backgroundColor: "#110E0A",
          backgroundImage: "linear-gradient(180deg, #191410 0%, #0F0C09 100%)",
          boxShadow: "0 2px 10px rgba(0, 0, 0, 0.45)",
        }}
      >
        {p.children}
      </View>
    );
  };

  const summary = () => statsSummary();
  const todayMock = () => dailyStats()[0] ?? { date: "-", exp: 0, thread: 0, mirror: 0, enkephalin: 0, passCoins: 0 };
  const todayExp = () => summary()?.today.exp_count ?? todayMock().exp;
  const todayThread = () => summary()?.today.thread_count ?? todayMock().thread;
  const todayMirror = () => summary()?.today.mirror_total ?? todayMock().mirror;

  return (
    <BarContainer>
      {/* Left: Clean brand emblem + title (plus subtle MOCK tag only in mock mode) */}
      <View class="flex-row items-center gap-2 min-w-0">
        <Image
          src={appIcon}
          class="w-[22px] h-[22px] shrink-0"
          style={{ objectFit: "contain" }}
          fadeDuration={0}
        />
        <View class="flex-row items-baseline gap-1.5 shrink-0">
          <Text
            class="text-[13px] leading-[16px] font-bold text-[#EDE6D6]"
            style={{ letterSpacing: 1.2 }}
          >
            NEO LIMBUS
          </Text>
          <If when={dataMode() === "mock"}>
            <Text
              class="text-[9.5px] leading-[12px] text-[#A4957D]/80"
              style={{ letterSpacing: 0.8 }}
            >
              MOCK
            </Text>
          </If>
        </View>
      </View>

      {/* Right: Daily resource strip + paired Device & Theme buttons */}
      <View class="flex-row items-center gap-1.5 shrink-0">
        <ResourcePill label="经验" value={String(todayExp())} accent="#5E849C" onPress={selectStats} />
        <ResourcePill label="纽本" value={`${todayThread()}/3`} accent="#6B9F55" onPress={selectStats} />
        <ResourcePill label="镜牢" value={String(todayMirror())} accent="#D4A94E" onPress={selectStats} />
        <DeviceMenuButton />
        <ThemeMenuButton />
      </View>
    </BarContainer>
  );
}
