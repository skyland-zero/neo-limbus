import { createMotion, Image, signal, Text, View, windowSize, type JSX } from "nsh";
import {
  Button,
  Dialog,
  Input,
  NumberInput,
  Select,
  Switch,
  Tab,
  Tabs,
  type DialogChangeReason,
  type SelectItem,
} from "nsh/base";
import { dismissToast, toasts } from "../store";

export type BadgeTone = "neutral" | "info" | "ok" | "warn" | "error" | "primary";

const BADGE_BG: Record<BadgeTone, string> = {
  neutral: "bg-secondary",
  info: "bg-accent",
  ok: "bg-[#E6F4EA] dark:bg-[#143523]",
  warn: "bg-[#FEF3C7] dark:bg-[#3A2B12]",
  error: "bg-[#FDE8E8] dark:bg-[#3F1919]",
  primary: "bg-primary",
};

const BADGE_TEXT: Record<BadgeTone, string> = {
  neutral: "text-secondary-foreground",
  info: "text-accent-foreground",
  ok: "text-[#15803D] dark:text-[#86EFAC]",
  warn: "text-[#9A5B13] dark:text-[#FCD34D]",
  error: "text-[#B91C1C] dark:text-[#FCA5A5]",
  primary: "text-primary-foreground",
};

export function StatusBadge(props: {
  text: string;
  tone?: BadgeTone;
  class?: string;
  textClass?: string;
}) {
  const tone = () => props.tone ?? "neutral";
  return (
    <View
      class={`px-2 py-0.5 rounded-full items-center justify-center shrink-0 ${BADGE_BG[tone()]} ${props.class ?? ""}`}
    >
      <Text class={`${props.textClass ?? "text-[12px] leading-[16px]"} font-normal ${BADGE_TEXT[tone()]}`}>
        {props.text}
      </Text>
    </View>
  );
}

export type ButtonVariant = "primary" | "secondary" | "outline" | "destructive" | "ghost";
export type ButtonSize = "xs" | "sm" | "md";

const BTN_VARIANT: Record<ButtonVariant, string> = {
  primary: "bg-primary hover:bg-primary/90 active:bg-primary/85",
  secondary:
    "bg-secondary border border-input hover:bg-accent active:bg-secondary/80",
  outline:
    "bg-card border border-input hover:bg-foreground/[0.04] active:bg-foreground/[0.07]",
  destructive: "bg-destructive hover:bg-destructive/90 active:bg-destructive/80",
  ghost:
    "bg-transparent hover:bg-foreground/[0.05] active:bg-foreground/[0.09]",
};

const BTN_TEXT: Record<ButtonVariant, string> = {
  primary: "text-primary-foreground font-semibold",
  secondary: "text-foreground font-normal",
  outline: "text-foreground font-normal",
  destructive: "text-white font-normal",
  ghost: "text-foreground font-normal",
};

const BTN_SIZE: Record<ButtonSize, string> = {
  xs: "h-[24px] px-2",
  sm: "h-[30px] px-2.5",
  md: "h-[32px] px-3",
};

export function ActionButton(props: {
  label: string;
  variant?: ButtonVariant;
  size?: ButtonSize;
  disabled?: boolean;
  selected?: boolean;
  class?: string;
  textClass?: string;
  testID?: string;
  accessibilityLabel?: string;
  onPress?: () => void;
}) {
  const variant = () => props.variant ?? "outline";
  const size = () => props.size ?? "sm";
  return (
    <Button
      testID={props.testID}
      accessibilityLabel={props.accessibilityLabel ?? props.label}
      disabled={props.disabled}
      selected={props.selected}
      onPress={props.onPress}
      class={`flex-row items-center justify-center rounded-[6px] shrink-0 transition-all duration-150 ease-out active:scale-[0.97] focus-visible:outline-2 focus-visible:outline-ring disabled:opacity-40 disabled:active:scale-100 ${BTN_SIZE[size()]} ${BTN_VARIANT[variant()]} ${props.class ?? ""}`}
    >
      <Text
        class={`${size() === "xs" ? "text-[12px] leading-[16px]" : "text-[13px] leading-[18px]"} ${BTN_TEXT[variant()]} ${props.textClass ?? ""}`}
      >
        {props.label}
      </Text>
    </Button>
  );
}

/** 卡片与分组底板（自动随 Fluent / Limbus 主题 token 切换）。 */
export const SETTING_CARD_CLASS =
  "px-3 py-1.5 rounded-[7px] bg-card/75 border border-border/80";

export const GROUP_CARD_CLASS =
  "rounded-[10px] bg-card/85 border border-border/80 overflow-hidden";

export const ROW_DIVIDER_CLASS =
  "border-t border-border/70";

export function SectionBlock(props: { class?: string; children?: JSX.Element }) {
  return <View class={`gap-1.5 ${props.class ?? ""}`}>{props.children}</View>;
}

export function MiniSwitch(props: {
  checked: boolean;
  label: string;
  disabled?: boolean;
  testID?: string;
  onChange: (checked: boolean) => void;
}) {
  return (
    <Switch
      testID={props.testID}
      accessibilityLabel={props.label}
      checked={props.checked}
      disabled={props.disabled}
      onChange={(e) => props.onChange(e.checked)}
      trackClass="w-9 h-5 rounded-full p-0.5 bg-foreground/20 checked:bg-primary transition-colors duration-150 ease-out"
      thumbClass="size-4 rounded-full bg-white border border-black/10 checked:translate-x-4 origin-left active:scale-x-125 checked:origin-right transition-transform duration-150 ease-out"
    />
  );
}

export function SegmentedPills(props: {
  items: readonly { value: string; label: string }[];
  value: string;
  disabled?: boolean;
  fullWidth?: boolean;
  testID?: string;
  onChange: (value: string) => void;
}) {
  return (
    <Tabs
      orientation="horizontal"
      testID={props.testID}
      indicatorClass="inset-y-[2px] rounded-[5px] bg-card border border-border shadow-xs"
      class={`flex-row items-center gap-0.5 p-0.5 rounded-[6px] bg-muted border border-border/60 ${
        props.fullWidth ? "w-full" : "shrink-0"
      }`}
    >
      <Each of={[...props.items]} key={(it) => it.value}>
        {(it) => {
          const active = () => props.value === it().value;
          return (
            <Tab
              selected={active()}
              disabled={props.disabled}
              onPress={() => props.onChange(it().value)}
              class={`group h-[24px] px-2.5 rounded-[5px] border border-transparent items-center justify-center bg-transparent hover:bg-card/35 transition-colors duration-150 ease-out active:scale-[0.98] disabled:opacity-40 ${
                props.fullWidth ? "flex-1 min-w-0" : ""
              }`}
            >
              <Text
                class={`text-[12px] leading-[16px] font-medium shrink-0 ${
                  active() ? "text-foreground" : "text-muted-foreground"
                }`}
                style={{ numberOfLines: 1 }}
              >
                {it().label}
              </Text>
            </Tab>
          );
        }}
      </Each>
    </Tabs>
  );
}

export function CompactNumberInput(props: {
  value: string;
  min?: number;
  max?: number;
  step?: number;
  placeholder?: string;
  disabled?: boolean;
  testID?: string;
  accessibilityLabel?: string;
  onChange: (value: string) => void;
}) {
  const parsed = () => {
    const t = props.value.trim();
    if (!t) return null;
    const n = Number.parseInt(t, 10);
    return Number.isFinite(n) ? n : null;
  };
  return (
    <NumberInput
      testID={props.testID}
      accessibilityLabel={props.accessibilityLabel}
      value={parsed()}
      min={props.min}
      max={props.max}
      step={props.step ?? 1}
      placeholder={props.placeholder}
      disabled={props.disabled}
      onChange={(e) => props.onChange(e.value === null ? "" : String(Math.trunc(e.value)))}
      class="w-full h-[30px] flex-row items-center rounded-[6px] border border-input bg-card overflow-hidden focus-within:border-ring disabled:opacity-50"
      decrementButtonClass="w-[24px] h-full items-center justify-center border-r border-border/70 hover:bg-foreground/[0.05] active:bg-foreground/[0.09] disabled:opacity-35"
      decrementButton={<Text class="text-[13px] leading-[16px] text-muted-foreground">−</Text>}
      inputClass="flex-1 min-w-0 h-full px-1 text-center text-[13px] leading-[18px] text-foreground placeholder:text-muted-foreground bg-transparent"
      inputStyle={{ fontVariant: ["tabular-nums"] }}
      incrementButtonClass="w-[24px] h-full items-center justify-center border-l border-border/70 hover:bg-foreground/[0.05] active:bg-foreground/[0.09] disabled:opacity-35"
      incrementButton={<Text class="text-[13px] leading-[16px] text-muted-foreground">+</Text>}
    />
  );
}

export function FieldInput(props: {
  value: string;
  placeholder?: string;
  multiline?: boolean;
  masked?: boolean;
  monospace?: boolean;
  autoFocus?: boolean;
  autoComplete?: "current-password" | "username" | "off";
  disabled?: boolean;
  testID?: string;
  accessibilityLabel?: string;
  onChange?: (val: string) => void;
  onSubmit?: () => void;
}) {
  return (
    <Input
      testID={props.testID}
      accessibilityLabel={props.accessibilityLabel}
      value={props.value}
      placeholder={props.placeholder}
      multiline={props.multiline}
      masked={props.masked}
      autoFocus={props.autoFocus}
      autoComplete={props.autoComplete}
      disabled={props.disabled}
      onChange={(e) => props.onChange?.(e.value)}
      onSubmit={props.onSubmit}
      class={`w-full rounded-[6px] border border-input bg-card px-2.5 text-[13px] leading-[18px] font-normal text-foreground placeholder:text-muted-foreground transition-colors duration-150 ease-out focus:border-ring disabled:opacity-50 ${
        props.multiline ? "min-h-[68px] py-1.5" : "h-[32px] py-0.5"
      } ${props.monospace ? "font-mono text-[12px] leading-[16px]" : ""}`}
    />
  );
}

export function SelectBox(props: {
  items: readonly SelectItem[];
  value: string;
  placeholder?: string;
  disabled?: boolean;
  testID?: string;
  accessibilityLabel?: string;
  triggerClass?: string;
  popupClass?: string;
  onChange?: (val: string) => void;
}) {
  const currentTitle = () =>
    props.items.find((i) => i.value === props.value)?.title ??
    props.placeholder ??
    "请选择";

  return (
    <Select
      testID={props.testID}
      accessibilityLabel={props.accessibilityLabel}
      items={[...props.items]}
      value={props.value}
      disabled={props.disabled}
      onChange={(e) => {
        if (e.value !== null) props.onChange?.(e.value);
      }}
      popupClass={`bg-popover border border-border rounded-[8px] shadow-lg p-1 max-h-[260px] origin-top transition-all duration-150 ease-out ${props.popupClass ?? ""}`}
      popupStartingClass="opacity-0 scale-95 -translate-y-1"
      popupEndingClass="opacity-0 scale-95 -translate-y-1 transition-all duration-100"
      listClass="gap-0.5"
      itemClass="px-2.5 py-1.5 rounded-[5px] text-[13px] leading-[18px] font-normal text-popover-foreground transition-colors duration-100 ease-out focus:bg-accent focus:text-accent-foreground selected:bg-accent selected:text-accent-foreground"
      trigger={
        <View
          class={`h-[30px] px-2.5 flex-row items-center justify-between gap-1.5 rounded-[6px] border border-input bg-card hover:bg-foreground/[0.03] transition-all duration-150 ease-out active:scale-[0.99] focus-visible:outline-2 focus-visible:outline-ring ${props.triggerClass ?? ""}`}
        >
          <Text
            class="text-[13px] leading-[18px] font-normal text-foreground flex-1"
            style={{ numberOfLines: 1 }}
          >
            {currentTitle()}
          </Text>
          <Text class="text-[11px] leading-[14px] text-muted-foreground">▾</Text>
        </View>
      }
    />
  );
}

export function SettingRow(props: {
  label: string;
  subtitle?: string;
  controlWidth?: string;
  grouped?: boolean;
  divider?: boolean;
  children?: JSX.Element;
}) {
  return (
    <View
      class={
        props.grouped
          ? `flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${props.divider ? ROW_DIVIDER_CLASS : ""}`
          : `flex-row items-center justify-between gap-3 min-h-[40px] ${SETTING_CARD_CLASS}`
      }
    >
      <View class="flex-1 min-w-0 gap-0.5">
        <Text
          class={
            props.grouped
              ? "text-[13px] leading-[18px] font-medium text-foreground"
              : "text-[13px] leading-[18px] font-normal text-foreground"
          }
        >
          {props.label}
        </Text>
        <If when={Boolean(props.subtitle)}>
          <Text class="text-[11px] leading-[15px] font-normal text-muted-foreground">
            {props.subtitle}
          </Text>
        </If>
      </View>
      <View class={`shrink-0 ${props.controlWidth ?? ""}`}>
        {props.children}
      </View>
    </View>
  );
}

export function SwitchRow(props: {
  label: string;
  subtitle?: string;
  checked: boolean;
  disabled?: boolean;
  grouped?: boolean;
  divider?: boolean;
  testID?: string;
  onChange: (checked: boolean) => void;
}) {
  return (
    <SettingRow
      label={props.label}
      subtitle={props.subtitle}
      grouped={props.grouped}
      divider={props.divider}
    >
      <MiniSwitch
        testID={props.testID}
        label={props.label}
        checked={props.checked}
        disabled={props.disabled}
        onChange={props.onChange}
      />
    </SettingRow>
  );
}

export function CenteredDialog(props: {
  open: boolean;
  onOpenChange?: (e: { open: boolean; reason: DialogChangeReason }) => void;
  testID?: string;
  accessibilityLabel?: string;
  class?: string;
  style?: Record<string, string | number>;
  children?: JSX.Element;
}) {
  const winW = () => windowSize().width || 680;
  const winH = () => windowSize().height || 476;
  const maxW = () => Math.max(280, Math.round(winW() * 0.94));
  const maxH = () => Math.max(260, Math.round(winH() * 0.88));
  const hasExplicitWidth = () =>
    Boolean((props.class ?? "").includes("w-[") || (props.style && "width" in props.style));

  return (
    <Dialog
      testID={props.testID}
      open={props.open}
      animation="fade"
      accessibilityLabel={props.accessibilityLabel}
      onOpenChange={props.onOpenChange}
      backdropClass="bg-black/35 transition-opacity duration-150 ease-out"
      class={`m-auto ${hasExplicitWidth() ? props.class ?? "" : "w-[460px] " + (props.class ?? "")} bg-card border border-border rounded-[10px] shadow-xl overflow-hidden`}
      style={{
        maxWidth: maxW(),
        maxHeight: maxH(),
        ...(props.style ?? {}),
      }}
    >
      <If when={props.open}>
        <View class="flex-col min-h-0" style={{ maxHeight: maxH() }}>
          {props.children}
        </View>
      </If>
    </Dialog>
  );
}

const TOAST_TONE: Record<"info" | "ok" | "warn" | "error", string> = {
  info: "bg-card border-border text-foreground",
  ok: "bg-[#E6F4EA] dark:bg-[#143523] border-[#15803D]/25 text-[#15803D] dark:text-[#86EFAC]",
  warn: "bg-[#FEF3C7] dark:bg-[#3A2B12] border-[#B45309]/25 text-[#9A5B13] dark:text-[#FCD34D]",
  error: "bg-[#FDE8E8] dark:bg-[#3F1919] border-[#C42B1C]/25 text-[#B91C1C] dark:text-[#FCA5A5]",
};

export function SafeImage(props: {
  src: string;
  label: string;
  class?: string;
  textClass?: string;
  objectFit?: "cover" | "contain";
  hideFallback?: boolean;
}) {
  const failedSrc = signal("");
  const showImg = () => Boolean(props.src) && failedSrc() !== props.src;
  return (
    <View
      class={`relative items-center justify-center overflow-hidden bg-muted ${props.class ?? ""}`}
    >
      <If when={!props.hideFallback || !showImg()}>
        <Text
          class={
            props.textClass ??
            "text-[11px] leading-[14px] font-semibold text-muted-foreground"
          }
          style={{ numberOfLines: 1 }}
        >
          {props.label.slice(0, 2) || "?"}
        </Text>
      </If>
      <If when={showImg()}>
        <View class="absolute inset-0">
          <Image
            src={props.src}
            class="w-full h-full"
            style={{ objectFit: props.objectFit ?? "cover" }}
            fadeDuration={0}
            onError={() => failedSrc.set(props.src)}
          />
        </View>
      </If>
    </View>
  );
}

function ToastBubble(props: { text: string; tone: "info" | "ok" | "warn" | "error"; onPress: () => void }) {
  const motion = createMotion({ enter: "fadeInUp", duration: 180, easing: "easeOut" });
  return (
    <View style={motion.style}>
      <Button
        accessibilityLabel={props.text}
        onPress={props.onPress}
        class={`max-w-[320px] px-3 py-2 rounded-[8px] border shadow-md flex-row items-center gap-2 transition-all duration-150 ease-out active:scale-[0.98] ${TOAST_TONE[props.tone]}`}
      >
        <Text class="text-[12px] leading-[16px] text-foreground">{props.text}</Text>
      </Button>
    </View>
  );
}

export function ToastHost(props: { class?: string }) {
  return (
    <If when={toasts().length > 0}>
      <View
        class={`absolute right-3 gap-1.5 items-end ${props.class ?? "bottom-11"}`}
        style={{ pointerEvents: "box-none" }}
      >
        <Each of={toasts()} key={(item) => item.id}>
          {(item) => (
            <ToastBubble
              text={item().text}
              tone={item().tone}
              onPress={() => dismissToast(item().id)}
            />
          )}
        </Each>
      </View>
    </If>
  );
}
