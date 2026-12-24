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
  signInName?: string;
};

// `neo-aalc.session` is the Windows native component registered by
// `ext/neo-aalc-native` (`src/rdp.rs`): hosts the RDP ActiveX control in
// child-session mode (1920x1080 desktop) over the NSH stage (owned popup
// tracked to an invisible anchor child, see README).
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
  const signInName = signal("");

  const send = (name: string, args?: unknown) => {
    sessionRef?.command(name, args ?? {});
  };

  const onState = (e: SessionEvent) => {
    stage.set(e.state);
    detail.set(e.detail ?? "");
    notes.set(e.notes ?? "");
    sessionId.set(e.session ?? null);
    const name = e.signInName ?? "";
    signInName.set(name);
    if (name && !username()) username.set(name);
    // A rejected credential / failed automatic sign-in: keep the in-app form
    // open (it stays mounted across submit) so the password can be corrected
    // without a retry loop elsewhere.
    if (e.state === "error") {
      password.set("");
      showCreds.set(true);
    } else if (e.state === "connecting" || e.state === "logging_in" || e.state === "connected" || e.state === "disconnected") {
      showCreds.set(false);
    }
  };

  const openCreds = () => {
    if (!username() && signInName()) username.set(signInName());
    if (!username()) send("sync");
    showCreds.set(true);
  };

  const connect = (withCreds: boolean) => {
    if (withCreds) {
      const args = { user: username(), password: password() };
      // Do not close the form here: the native connect command reports
      // "connecting" (closes it) or "error" (keeps it open, clears password).
      send("connect", args);
    } else {
      send("connect", {});
    }
  };

  const onConnectClick = () => {
    // Passwordless CredSSP does not work for a Microsoft account on this
    // machine (the OS prompt would cover and disable the window), so "连接"
    // asks for the Windows password once and reuses it for this session.
    if (password()) {
      send("connect", { user: username(), password: password() });
    } else {
      openCreds();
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
        <Button onPress={onConnectClick} style={BTN_PRIMARY}>
          <Text style={BTN_TEXT}>连接</Text>
        </Button>
        <Button onPress={openCreds} style={BTN_SECONDARY}>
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
          suspended={showCreds() || stage() === "idle" || stage() === "disconnected" || stage() === "error"}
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
              {"默认使用本机专用本地子会话账户（用户名自动填为 计算机名\\aalc）。密码只用于本次连接，不写入磁盘；微软账户请填 MicrosoftAccount\\邮箱（不是 Windows Hello PIN / 6 位数字）。连续输错 10 次会锁定账户 10 分钟。"}
            </Text>
            <Input
              value={username()}
              placeholder={"用户名，如 DESKTOP-XXXX\\aalc 或 MicrosoftAccount\\you@outlook.com"}
              onChange={(e) => username.set(e.value)}
              class="h-[32px] px-2 rounded-[6px] border border-black/10 text-[13px]"
            />
            <Input
              value={password()}
              masked
              autoFocus
              autoComplete="current-password"
              placeholder="账户密码（不是 PIN）"
              onChange={(e) => password.set(e.value)}
              onSubmit={() => connect(true)}
              class="h-[32px] px-2 rounded-[6px] border border-black/10 text-[13px]"
            />
            <Text style={{ fontSize: 11, color: "#64748b" }}>
              {detail() ? `上次失败：${detail()}` : "回车或点「连接子会话」提交"}
            </Text>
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
  <Window id="main" defaultSize={{ width: 1280, height: 800 }} transparent={false}>
    {App}
  </Window>
));
