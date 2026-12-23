import { mount, signal, Text, View, nativeComponent, type NativeComponentRef } from "nsh";
import { Window } from "nsh/desktop";
import { Button, Input } from "nsh/base";

type SessionEvent = {
  state: string;
  detail?: string | null;
  session?: number | null;
  notes?: string;
  width?: number;
  height?: number;
};

// `neo-aalc.session` is the Windows native component registered by
// `ext/neo-aalc-native` (`src/rdp.rs`): a child window hosting the RDP ActiveX
// control in child-session mode (1920x1080 desktop).
const SessionView = nativeComponent<{ viewOnly: boolean; suspended: boolean }, { state: SessionEvent }>(
  "neo-aalc.session",
  { props: ["viewOnly", "suspended"], events: ["state"] },
);

const STAGE_LABEL: Record<string, string> = {
  idle: "未连接",
  connecting: "连接中…",
  logging_in: "登录子会话…",
  connected: "已连接",
  disconnected: "已断开",
  error: "错误",
};

const STAGE_COLOR: Record<string, string> = {
  idle: "#94a3b8",
  connecting: "#fbbf24",
  logging_in: "#fbbf24",
  connected: "#34d399",
  disconnected: "#94a3b8",
  error: "#f87171",
};

const BTN_PRIMARY = {
  height: 30,
  paddingLeft: 12,
  paddingRight: 12,
  borderRadius: 6,
  backgroundColor: "#2563eb",
  alignItems: "center",
  justifyContent: "center",
} as const;

const BTN_SECONDARY = {
  height: 30,
  paddingLeft: 12,
  paddingRight: 12,
  borderRadius: 6,
  backgroundColor: "#334155",
  alignItems: "center",
  justifyContent: "center",
} as const;

const BTN_TEXT = { color: "#f8fafc", fontSize: 13 } as const;

function App() {
  let sessionRef: NativeComponentRef | null = null;

  const stage = signal("idle");
  const detail = signal("");
  const notes = signal("");
  const sessionId = signal<number | null>(null);
  const manual = signal(false);
  const showCreds = signal(false);
  const username = signal("");
  const password = signal("");

  const send = (name: string, args?: unknown) => {
    sessionRef?.command(name, args ?? {});
  };

  const onState = (e: SessionEvent) => {
    stage.set(e.state);
    detail.set(e.detail ?? "");
    notes.set(e.notes ?? "");
    sessionId.set(e.session ?? null);
  };

  const connect = (withCreds: boolean) => {
    if (withCreds) {
      send("connect", { user: username(), password: password() });
      showCreds.set(false);
    } else {
      send("connect", {});
    }
  };

  return (
    <View style={{ flex: 1, backgroundColor: "#0f172a", padding: 12, gap: 8 }}>
      <View style={{ flexDirection: "row", alignItems: "center", gap: 8 }}>
        <Text style={{ color: "#f1f5f9", fontSize: 16, fontWeight: "700" }}>neo-aalc · NSH 内嵌 RDP 子会话</Text>
        <Text style={{ color: STAGE_COLOR[stage()] ?? "#94a3b8", fontSize: 13 }}>
          {STAGE_LABEL[stage()] ?? stage()}
        </Text>
        <View style={{ flex: 1 }} />
        <Button
          onPress={() => manual.set(!manual())}
          style={{
            height: 30,
            paddingLeft: 12,
            paddingRight: 12,
            borderRadius: 6,
            backgroundColor: manual() ? "#2563eb" : "#334155",
            alignItems: "center",
            justifyContent: "center",
          }}
        >
          <Text style={BTN_TEXT}>{manual() ? "手动操作: 开" : "手动操作: 关（仅观看）"}</Text>
        </Button>
        <Button onPress={() => connect(false)} style={BTN_PRIMARY}>
          <Text style={BTN_TEXT}>连接</Text>
        </Button>
        <Button onPress={() => showCreds.set(true)} style={BTN_SECONDARY}>
          <Text style={BTN_TEXT}>凭据连接…</Text>
        </Button>
        <Button onPress={() => send("disconnect")} style={BTN_SECONDARY}>
          <Text style={BTN_TEXT}>断开</Text>
        </Button>
        <Button onPress={() => send("logoff")} style={BTN_SECONDARY}>
          <Text style={BTN_TEXT}>注销子会话</Text>
        </Button>
      </View>

      <View style={{ flex: 1, backgroundColor: "#020617", borderRadius: 8, overflow: "hidden" }}>
        <SessionView
          ref={(node) => {
            sessionRef = node;
          }}
          viewOnly={!manual()}
          suspended={showCreds()}
          onState={onState}
          style={{ width: "100%", height: "100%" }}
        />
      </View>

      <Text style={{ color: "#94a3b8", fontSize: 12 }}>
        {`子会话桌面 1920×1080 · 输入: ${manual() ? "手动操作（点击画面后键鼠进子会话）" : "仅观看（view-only，拦截宿主键鼠）"} · session=${sessionId() ?? "-"}`}
      </Text>
      <Text style={{ color: "#64748b", fontSize: 11 }}>
        {`detail=${detail() || "-"}   notes=${notes() || "-"}`}
      </Text>

      <If when={showCreds()}>
        <View
          style={{
            position: "absolute",
            top: 0,
            left: 0,
            right: 0,
            bottom: 0,
            backgroundColor: "rgba(2, 6, 23, 0.86)",
            alignItems: "center",
            justifyContent: "center",
          }}
        >
          <View style={{ width: 460, padding: 20, gap: 10, backgroundColor: "#f8fafc", borderRadius: 10 }}>
            <Text style={{ fontSize: 16, fontWeight: "600", color: "#0f172a" }}>子会话登录凭据（仅本次有效）</Text>
            <Text style={{ fontSize: 12, color: "#475569" }}>
              {"无密码 CredSSP 失败时使用。本地账户填 skyland，Microsoft 账户填 MicrosoftAccount\\邮箱；密码为 Windows 账户密码，不是 PIN。"}
            </Text>
            <Input
              value={username()}
              placeholder={"用户名，如 <user> 或 MicrosoftAccount\\you@outlook.com"}
              onChange={(e) => username.set(e.value)}
              class="h-[32px] px-2 rounded-[6px] border border-black/10 text-[13px]"
            />
            <Input
              value={password()}
              placeholder="Windows 账户密码"
              onChange={(e) => password.set(e.value)}
              class="h-[32px] px-2 rounded-[6px] border border-black/10 text-[13px]"
            />
            <View style={{ flexDirection: "row", gap: 8, justifyContent: "flex-end" }}>
              <Button onPress={() => showCreds.set(false)} style={BTN_SECONDARY}>
                <Text style={BTN_TEXT}>取消</Text>
              </Button>
              <Button onPress={() => connect(true)} style={BTN_PRIMARY}>
                <Text style={BTN_TEXT}>连接子会话</Text>
              </Button>
            </View>
          </View>
        </View>
      </If>
    </View>
  );
}

mount(() => (
  <Window id="main" defaultSize={{ width: 1280, height: 800 }}>
    {App}
  </Window>
));
