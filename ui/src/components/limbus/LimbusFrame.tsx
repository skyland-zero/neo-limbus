import { Canvas, View, type CanvasRenderingContext2D, type JSX } from "nsh";
import { LIMBUS_COLORS } from "../../themes/limbus";

export function HazardStripe(props: { height?: number; class?: string; opacity?: number }) {
  const h = () => props.height ?? 4;
  return (
    <View
      class={`w-full overflow-hidden shrink-0 ${props.class ?? ""}`}
      style={{ height: h(), opacity: props.opacity ?? 0.9, pointerEvents: "none" }}
    >
      <Canvas
        style={{ width: "100%", height: h() }}
        draw={(cx: CanvasRenderingContext2D, size) => {
          const w = size.width;
          const ch = size.height;
          cx.fillStyle = "#2E2622";
          cx.fillRect(0, 0, w, ch);
          cx.fillStyle = LIMBUS_COLORS.amber;
          const step = 12;
          const stripeW = 5;
          for (let x = -ch; x < w + ch; x += step) {
            cx.beginPath();
            cx.moveTo(x, ch);
            cx.lineTo(x + ch, 0);
            cx.lineTo(x + ch + stripeW, 0);
            cx.lineTo(x + stripeW, ch);
            cx.closePath();
            cx.fill();
          }
        }}
      />
    </View>
  );
}

export function CornerBrackets(props: { color?: string; size?: number }) {
  const c = () => props.color ?? LIMBUS_COLORS.crimsonBright;
  const s = () => props.size ?? 8;
  return (
    <View class="absolute inset-0" style={{ pointerEvents: "none" }}>
      <Canvas
        style={{ width: "100%", height: "100%" }}
        draw={(cx: CanvasRenderingContext2D, size) => {
          const w = size.width;
          const h = size.height;
          const len = s();
          cx.strokeStyle = c();
          cx.lineWidth = 1.5;
          cx.beginPath();
          // Top-left
          cx.moveTo(1, len);
          cx.lineTo(1, 1);
          cx.lineTo(len, 1);
          // Top-right
          cx.moveTo(w - len, 1);
          cx.lineTo(w - 1, 1);
          cx.lineTo(w - 1, len);
          // Bottom-left
          cx.moveTo(1, h - len);
          cx.lineTo(1, h - 1);
          cx.lineTo(len, h - 1);
          // Bottom-right
          cx.moveTo(w - len, h - 1);
          cx.lineTo(w - 1, h - 1);
          cx.lineTo(w - 1, h - len);
          cx.stroke();
        }}
      />
    </View>
  );
}

export function ClockWatermark(props: { class?: string }) {
  return (
    <View class={`overflow-hidden ${props.class ?? ""}`} style={{ pointerEvents: "none" }}>
      <Canvas
        style={{ width: "100%", height: "100%" }}
        draw={(cx: CanvasRenderingContext2D, size) => {
          const cx0 = size.width * 0.5;
          const cy0 = size.height * 0.5;
          const r = Math.min(size.width, size.height) * 0.44;
          if (r < 20) return;

          cx.strokeStyle = "rgba(232, 226, 216, 0.14)";
          cx.lineWidth = 1.2;
          cx.beginPath();
          cx.arc(cx0, cy0, r, 0, Math.PI * 2);
          cx.stroke();

          cx.strokeStyle = "rgba(232, 226, 216, 0.08)";
          cx.lineWidth = 1;
          cx.beginPath();
          cx.arc(cx0, cy0, r * 0.84, 0, Math.PI * 2);
          cx.stroke();

          cx.strokeStyle = "rgba(232, 226, 216, 0.20)";
          cx.lineWidth = 1.4;
          for (let i = 0; i < 12; i++) {
            const ang = (i * Math.PI) / 6;
            const inner = i % 3 === 0 ? r * 0.76 : r * 0.87;
            cx.beginPath();
            cx.moveTo(cx0 + Math.cos(ang) * inner, cy0 + Math.sin(ang) * inner);
            cx.lineTo(cx0 + Math.cos(ang) * r, cy0 + Math.sin(ang) * r);
            cx.stroke();
          }

          // Fine minute ticks + inner gear ring for stronger Dante watch silhouette
          cx.strokeStyle = "rgba(244, 214, 152, 0.14)";
          cx.lineWidth = 0.8;
          for (let i = 0; i < 36; i++) {
            if (i % 3 === 0) continue;
            const ang = (i * Math.PI) / 18;
            cx.beginPath();
            cx.moveTo(cx0 + Math.cos(ang) * (r * 0.93), cy0 + Math.sin(ang) * (r * 0.93));
            cx.lineTo(cx0 + Math.cos(ang) * r, cy0 + Math.sin(ang) * r);
            cx.stroke();
          }
          cx.strokeStyle = "rgba(207, 62, 55, 0.16)";
          cx.lineWidth = 1;
          cx.beginPath();
          cx.arc(cx0, cy0, r * 0.52, 0, Math.PI * 2);
          cx.stroke();

          cx.strokeStyle = "rgba(232, 226, 216, 0.11)";
          cx.lineWidth = 1;
          cx.beginPath();
          cx.moveTo(cx0 - r * 1.12, cy0);
          cx.lineTo(cx0 + r * 1.12, cy0);
          cx.moveTo(cx0, cy0 - r * 1.12);
          cx.lineTo(cx0, cy0 + r * 1.12);
          cx.stroke();
        }}
      />
    </View>
  );
}

export function ClockSecondHand(props: { class?: string }) {
  return (
    <View class={`overflow-hidden ${props.class ?? ""}`} style={{ pointerEvents: "none" }}>
      <Canvas
        style={{ width: "100%", height: "100%" }}
        draw={(cx: CanvasRenderingContext2D, size) => {
          const cx0 = size.width * 0.5;
          const cy0 = size.height * 0.5;
          const r = Math.min(size.width, size.height) * 0.44;
          if (r < 20) return;

          cx.strokeStyle = "rgba(218, 76, 68, 0.72)";
          cx.lineWidth = 1.6;
          cx.lineCap = "round";
          cx.beginPath();
          cx.moveTo(cx0, cy0 + r * 0.18);
          cx.lineTo(cx0, cy0 - r * 0.80);
          cx.stroke();

          cx.fillStyle = "rgba(244, 214, 152, 0.82)";
          cx.beginPath();
          cx.arc(cx0, cy0, 3.2, 0, Math.PI * 2);
          cx.fill();
        }}
      />
    </View>
  );
}

export function LimbusPanel(props: {
  class?: string;
  brackets?: boolean;
  bracketSize?: number;
  translucent?: boolean;
  children?: JSX.Element;
}) {
  return (
    <View
      class={`relative rounded-[2px] overflow-hidden ${props.class ?? ""}`}
      style={{
        backgroundColor: props.translucent ? "rgba(56, 46, 40, 0.84)" : "#3A302A",
        backgroundImage: "linear-gradient(180deg, rgba(240, 234, 225, 0.065) 0%, rgba(240, 234, 225, 0) 20px)",
        boxShadow: "0 6px 18px rgba(24, 18, 14, 0.32)",
      }}
    >
      {props.children}
      <If when={Boolean(props.brackets)}>
        <CornerBrackets size={props.bracketSize ?? 6} color="rgba(201, 56, 50, 0.65)" />
      </If>
    </View>
  );
}
