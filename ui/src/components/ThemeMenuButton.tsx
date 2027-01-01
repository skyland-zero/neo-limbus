import { Canvas, Image, signal, Text, token, View, type CanvasRenderingContext2D } from "nsh";
import { Button, Popover } from "nsh/base";
import {
  ambientMotionLevel,
  applyColorScheme,
  applyUiTheme,
  colorSchemePref,
  limbusBackdrop,
  setAmbientMotionLevel,
  setLimbusBackdrop,
  uiTheme,
} from "../store";
import {
  AMBIENT_MOTION_OPTIONS,
  LIMBUS_ASSETS,
  LIMBUS_BACKDROP_OPTIONS,
  type AmbientMotionLevel,
  type LimbusBackdropId,
} from "../themes/limbus";
import type { ColorSchemePref } from "../types";
import { SegmentedPills } from "./ui";

const SCHEME_ITEMS: readonly { value: ColorSchemePref; label: string }[] = [
  { value: "light", label: "浅色" },
  { value: "dark", label: "深色" },
  { value: "system", label: "跟随系统" },
];

function ThemeIconGlyph(props: { isLimbus: boolean; isDark: boolean }) {
  return (
    <Canvas
      style={{ width: 15, height: 15 }}
      draw={(cx: CanvasRenderingContext2D) => {
        const tint = props.isLimbus ? "#E8E2D8" : (token("foreground") as string) || "#374151";
        cx.strokeStyle = tint;
        cx.fillStyle = tint;
        cx.lineWidth = 1.3;
        cx.lineCap = "round";
        cx.lineJoin = "round";

        cx.beginPath();
        cx.arc(7.5, 7.5, 5.4, 0, Math.PI * 2);
        cx.stroke();

        cx.beginPath();
        cx.arc(7.5, 7.5, 5.2, -Math.PI / 2, Math.PI / 2);
        cx.closePath();
        cx.globalAlpha = props.isLimbus ? 0.9 : props.isDark ? 0.85 : 0.72;
        cx.fill();
        cx.globalAlpha = 1;
      }}
    />
  );
}

function ThemePreviewCards() {
  const isLimbus = () => uiTheme() === "limbus";
  const fluentDark = () => colorSchemePref() === "dark";
  const limbusBg = () =>
    limbusBackdrop() === "backdoor"
      ? LIMBUS_ASSETS.mephiBackdoor
      : limbusBackdrop() === "mephi"
        ? LIMBUS_ASSETS.mephiBus
        : null;

  return (
    <View class="flex-row items-stretch gap-2">
      {/* Win11 Fluent live mini preview */}
      <Button
        testID="theme-preview-fluent"
        accessibilityLabel="预览并切换至 Fluent 主题"
        onPress={() => applyUiTheme("fluent")}
        class={`flex-1 min-w-0 gap-1 p-1 rounded-[5px] border transition-colors ${
          !isLimbus() ? "border-primary bg-accent/40" : "border-border/70 bg-muted/40 hover:border-border"
        }`}
      >
        <View
          class={`w-full h-[54px] rounded-[3px] overflow-hidden flex-row p-1 gap-1 ${
            fluentDark() ? "bg-[#181B20]" : "bg-[#EEF1F6]"
          }`}
        >
          {/* Mini sidebar */}
          <View class="w-[22px] h-full gap-1 pt-0.5">
            <View class={`h-[5px] rounded-[1px] ${fluentDark() ? "bg-[#3B82F6]/70" : "bg-[#0067C0]/75"}`} />
            <View class={`h-[4px] w-[16px] rounded-[1px] ${fluentDark() ? "bg-white/20" : "bg-black/15"}`} />
            <View class={`h-[4px] w-[14px] rounded-[1px] ${fluentDark() ? "bg-white/15" : "bg-black/10"}`} />
            <View class={`h-[4px] w-[18px] rounded-[1px] ${fluentDark() ? "bg-white/15" : "bg-black/10"}`} />
          </View>
          {/* Mini content card */}
          <View
            class={`flex-1 h-full rounded-[3px] p-1 justify-between ${
              fluentDark() ? "bg-[#232831]" : "bg-white"
            }`}
          >
            <View class="gap-1">
              <View class={`h-[5px] w-[36px] rounded-[1px] ${fluentDark() ? "bg-white/55" : "bg-black/35"}`} />
              <View class={`h-[4px] w-full rounded-[1px] ${fluentDark() ? "bg-white/15" : "bg-black/10"}`} />
            </View>
            <View class="flex-row justify-end">
              <View class={`h-[8px] w-[24px] rounded-[2px] ${fluentDark() ? "bg-[#3B82F6]" : "bg-[#0067C0]"}`} />
            </View>
          </View>
        </View>
        <Text
          class={`text-[10.5px] leading-[14px] text-center ${
            !isLimbus() ? "font-semibold text-foreground" : "text-muted-foreground"
          }`}
        >
          Fluent
        </Text>
      </Button>

      {/* Limbus Bus Window live mini preview */}
      <Button
        testID="theme-preview-limbus"
        accessibilityLabel="预览并切换至边狱巴士主题"
        onPress={() => applyUiTheme("limbus")}
        class={`flex-1 min-w-0 gap-1 p-1 rounded-[5px] border transition-colors ${
          isLimbus() ? "border-[#B5302B] bg-[#5A2D29]/80" : "border-border/70 bg-muted/40 hover:border-border"
        }`}
      >
        <View class="relative w-full h-[54px] rounded-[2px] overflow-hidden bg-[#2B2420]">
          <If when={limbusBg() !== null}>
            <Image
              src={limbusBg()!}
              class="absolute inset-0 w-full h-full opacity-75"
              style={{ objectFit: "cover" }}
              fadeDuration={0}
            />
          </If>
          <View
            class="absolute inset-0"
            style={{
              backgroundImage:
                "linear-gradient(90deg, rgba(46,38,33,0.05) 0%, rgba(46,38,33,0.36) 58%, rgba(46,38,33,0.70) 100%)",
            }}
          />
          {/* Mini right floating panel */}
          <View class="absolute top-1.5 right-1.5 bottom-3 w-[40px] rounded-[1px] bg-[#3A302A]/88 p-1 justify-between">
            <View class="gap-0.5">
              <View class="h-[3px] w-[22px] bg-[#C93832]" />
              <View class="h-[3px] w-full bg-[#E8E2D8]/35" />
              <View class="h-[3px] w-[26px] bg-[#E8E2D8]/20" />
            </View>
            <View class="h-[6px] w-full rounded-[1px] bg-[#B02A26]" />
          </View>
          {/* Mini bottom dock */}
          <View class="absolute left-0 right-0 bottom-0 h-[8px] bg-[#342A25] flex-row items-center px-1.5 gap-1">
            <View class="h-[2px] w-[12px] bg-[#C93832]" />
            <View class="h-[2px] w-[10px] bg-[#E8E2D8]/25" />
            <View class="h-[2px] w-[10px] bg-[#E8E2D8]/25" />
            <View class="h-[2px] w-[10px] bg-[#E8E2D8]/25" />
          </View>
        </View>
        <Text
          class={`text-[10.5px] leading-[14px] text-center ${
            isLimbus() ? "font-semibold text-[#F5EFE6]" : "text-muted-foreground"
          }`}
        >
          边狱巴士
        </Text>
      </Button>
    </View>
  );
}

export function ThemeMenuButton() {
  const open = signal(false);
  const isLimbus = () => uiTheme() === "limbus";
  const isDark = () => isLimbus() || colorSchemePref() === "dark";

  return (
    <Popover
      open={open()}
      onOpenChange={(e) => open.set(e.open)}
      placement="bottom"
      align="end"
      offset={6}
      popupClass={
        isLimbus()
          ? "w-[258px] bg-popover rounded-[2px] border border-[#5D4F46] shadow-2xl p-3 gap-2.5 origin-top transition-all duration-150 ease-out"
          : "w-[258px] bg-popover rounded-[8px] border border-border shadow-xl p-3 gap-2.5 origin-top transition-all duration-150 ease-out"
      }
      popupStartingClass="opacity-0 scale-95 -translate-y-1"
      popupEndingClass="opacity-0 scale-95 -translate-y-1 transition-all duration-100"
      trigger={
        <View
          testID="theme-menu-trigger"
          role="button"
          accessibilityLabel="主题与外观"
          class={
            isLimbus()
              ? "h-[26px] w-[26px] rounded-[2px] bg-[#4D4038]/86 hover:bg-[#5C4D43] items-center justify-center transition-colors shrink-0"
              : "h-[26px] w-[26px] rounded-[6px] bg-transparent hover:bg-foreground/[0.06] active:scale-95 items-center justify-center transition-all duration-150 shrink-0"
          }
        >
          <ThemeIconGlyph isLimbus={isLimbus()} isDark={isDark()} />
        </View>
      }
    >
      <View class="gap-2.5">
        <View class="gap-1.5">
          <Text class="text-[11px] leading-[14px] font-medium text-muted-foreground">
            界面主题
          </Text>
          <ThemePreviewCards />
        </View>

        <View class="gap-1.5">
          <View class="flex-row items-center justify-between gap-2">
            <Text class="text-[11px] leading-[14px] font-medium text-muted-foreground">
              明暗模式
            </Text>
            <If when={isLimbus()}>
              <Text class="text-[10px] leading-[12px] text-muted-foreground/80">
                专属深色
              </Text>
            </If>
          </View>
          <SegmentedPills
            testID="theme-menu-scheme-pills"
            fullWidth
            items={SCHEME_ITEMS}
            value={isLimbus() ? "dark" : colorSchemePref()}
            disabled={isLimbus()}
            onChange={(v) => applyColorScheme(v as ColorSchemePref)}
          />
        </View>

        <If when={isLimbus()}>
          <View class="gap-1.5">
            <Text class="text-[11px] leading-[14px] font-medium text-muted-foreground">
              车窗背景
            </Text>
            <SegmentedPills
              testID="theme-menu-backdrop-pills"
              fullWidth
              items={LIMBUS_BACKDROP_OPTIONS.map((b) => ({
                value: b.id,
                label: b.id === "mephi" ? "车厢" : b.id === "backdoor" ? "长廊" : "铁灰",
              }))}
              value={limbusBackdrop()}
              onChange={(v) => setLimbusBackdrop(v as LimbusBackdropId)}
            />
          </View>
          <View class="gap-1.5">
            <Text class="text-[11px] leading-[14px] font-medium text-muted-foreground">
              氛围动效
            </Text>
            <SegmentedPills
              testID="theme-menu-ambient-pills"
              fullWidth
              items={AMBIENT_MOTION_OPTIONS.map((o) => ({
                value: o.id,
                label: o.label,
              }))}
              value={ambientMotionLevel()}
              onChange={(v) => setAmbientMotionLevel(v as AmbientMotionLevel)}
            />
          </View>
        </If>
      </View>
    </Popover>
  );
}
