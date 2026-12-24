import { mount, signal, Text, View, nativeComponent, type NativeComponentRef } from "nsh";
import { Window } from "nsh/desktop";
import { Button, Input } from "nsh/base";

type PreviewState = {
  state: string;
  detail?: string | null;
  reason?: number | null;
  session?: number | null;
  notes?: string;
  width?: number;
  height?: number;
  signInName?: string;
};

// `neo-limbus.preview` (ext/neo-limbus-native/src/preview.rs) starts the
// separate `neo-limbus-viewer.exe` window, which hosts the RDP ActiveX
// control in child-session mode (1920x1080), and captures its window with
// Windows Graphics Capture for this stage. NSH itself never hosts RDP.
const Preview = nativeComponent<{}, { state: PreviewState }>("neo-limbus.preview", {
  props: [],
  events: ["state"],
});

const STAGE_LABEL: Record<string, string> = {
  idle: "远程窗口未打开",
  starting: "正在打开远程窗口…",
  connecting: "连接中…",
  logging_in: "登录子会话…",
  connected: "子会话已连接",
  disconnected: "远程窗口已关闭",
  closed: "远程窗口已关闭",
  error: "错误",
};

const STAGE_COLOR: Record<string, string> = {
  idle: "#94a3b8",
  starting: "#fbbf24",
  connecting: "#fbbf24",
  logging_in: "#fbbf24",
  connected: "#34d399",
  disconnected: "#94a3b8",
  closed: "#94a3b8",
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
  let previewRef: NativeComponentRef | null = null;

  const stage = signal("idle");
  const detail = signal("");
  const notes = signal("");
  const sessionId = signal<number | null>(null);
  const signInName = signal("");
  const manual = signal(false);
  const showCreds = signal(false);
  const username = signal("");
  const password = signal("");
  const synced = signal(false);

  const send = (name: string, args?: unknown) => {
    previewRef?.command(name, args ?? {});
  };

  const defaultUser = () => username() || signInName() || "";

  const onState = (e: PreviewState) => {
    stage.set(e.state);
    detail.set(e.detail ?? "");
    notes.set(e.notes ?? "");
    sessionId.set(e.session ?? null);
    const name = e.signInName ?? "";
    if (name) {
      signInName.set(name);
      if (!username()) username.set(name);
    }
    if (e.state === "starting" || e.state === "connected" || e.state === "connecting" || e.state === "logging_in") {
      showCreds.set(false);
    } else if (e.state === "error") {
      // A rejected credential / failed automatic sign-in: keep the in-app
      // form open so the password can be corrected; the native preflight
      // refuses to retry on its own (10 wrong attempts lock the account).
      password.set("");
      showCreds.set(true);
    } else if (e.state === "closed" || e.state === "disconnected" || e.state === "idle") {
      showCreds.set(false);
    }
  };

  const openCreds = () => {
    if (!username() && signInName()) username.set(signInName());
    showCreds.set(true);
  };

  const onOpen = () => {
    if (password()) {
      send("connect", { user: defaultUser(), password: password() });
    } else {
      // Automatic first (CredSSP has no way to answer a credential prompt;
      // the viewer reports an error and the form opens).
      send("connect", {});
    }
  };

  const submitCreds = () => {
    if (!defaultUser()) openCreds();
    const user = defaultUser();
    if (!user) return;
    username.set(user);
    send("connect", { user, password: password() });
  };

  const toggleManual = () => {
    const next = !manual();
    manual.set(next);
    send("viewOnly", { on: !next });
    if (next) send("focus");
  };

  const closeViewer = () => {
    send("close");
    showCreds.set(false);
  };

  return (
    <View style={{ flex: 1, backgroundColor: "#0f172a", padding: 12, gap: 8 }}>
      <View style={{ flexDirection: "row", alignItems: "center", gap: 8 }}>
        <Text style={{ color: "#f1f5f9", fontSize: 17, fontWeight: "700" }}>Neo Limbus</Text>
        <Text style={{ color: "#64748b", fontSize: 12 }}>边狱巴士小助手</Text>
        <Text style={{ color: STAGE_COLOR[stage()] ?? "#94a3b8", fontSize: 13 }}>
          {STAGE_LABEL[stage()] ?? stage()}
        </Text>
        <View style={{ flex: 1 }} />
        <Button
          onPress={toggleManual}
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
          <Text style={BTN_TEXT}>{manual() ? "手动操作: 开" : "仅观看"}</Text>
        </Button>
        <Button onPress={onOpen} style={BTN_PRIMARY}>
          <Text style={BTN_TEXT}>打开远程窗口</Text>
        </Button>
        <Button onPress={openCreds} style={BTN_SECONDARY}>
          <Text style={BTN_TEXT}>凭据连接…</Text>
        </Button>
        <Button onPress={closeViewer} style={BTN_SECONDARY}>
          <Text style={BTN_TEXT}>关闭远程窗口</Text>
        </Button>
        <Button onPress={() => send("logoff")} style={BTN_SECONDARY}>
          <Text style={BTN_TEXT}>注销子会话</Text>
        </Button>
      </View>

      <View style={{ flex: 1, backgroundColor: "#020617", borderRadius: 8, overflow: "hidden" }}>
        <Preview
          ref={(node) => {
            previewRef = node;
            if (node && !synced()) {
              synced.set(true);
              node.command("sync", {});
            }
          }}
          onState={onState}
          style={{ width: "100%", height: "100%" }}
        />
        <If when={stage() !== "connected"}>
          <View
            style={{
              position: "absolute",
              top: 0,
              left: 0,
              right: 0,
              bottom: 0,
              alignItems: "center",
              justifyContent: "center",
              pointerEvents: "none",
            }}
          >
            <Text style={{ color: "#64748b", fontSize: 14 }}>
              {stage() === "idle"
                ? "打开远程窗口后，这里每 2 秒显示一帧子会话画面"
                : stage() === "error"
                  ? detail() || "打开远程窗口失败"
                  : STAGE_LABEL[stage()] ?? stage()}
            </Text>
            <Text style={{ color: "#475569", fontSize: 11 }}>
              远程窗口是独立窗口；NSH 只显示低频预览，键鼠操作在远程窗口里进行
            </Text>
          </View>
        </If>
      </View>

      <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
        <Text style={{ color: "#94a3b8", fontSize: 12 }}>
          {`子会话 ${DESKTOP_SIZE()} · 预览 WGC ≈2 秒/帧 · session=${sessionId() ?? "-"} · 输入: ${
            manual() ? "手动操作（在远程窗口里点击/键盘）" : "仅观看（view-only，拦截输入）"
          }`}
        </Text>
        <View style={{ flex: 1 }} />
        <Text style={{ color: "#64748b", fontSize: 11 }}>
          {`detail=${detail() || "-"}  notes=${notes() || "-"}`}
        </Text>
      </View>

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
          <View style={{ width: 480, padding: 20, gap: 10, backgroundColor: "#f8fafc", borderRadius: 10 }}>
            <Text style={{ fontSize: 16, fontWeight: "600", color: "#0f172a" }}>子会话登录凭据（仅本次有效）</Text>
            <Text style={{ fontSize: 12, color: "#475569" }}>
              {"默认使用当前 Windows 用户（微软账户为 MicrosoftAccount\\邮箱，不是 Windows Hello PIN）。密码只用于本次连接，不写入磁盘；连续输错 10 次会锁定账户 10 分钟。"}
            </Text>
            <Input
              value={username()}
              placeholder={"用户名，如 MicrosoftAccount\\you@outlook.com 或 计算机名\\aalc"}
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
              onSubmit={submitCreds}
              class="h-[32px] px-2 rounded-[6px] border border-black/10 text-[13px]"
            />
            <Text style={{ fontSize: 11, color: "#64748b" }}>
              {detail() ? `上次失败：${detail()}` : "回车或点「连接子会话」提交"}
            </Text>
            <View style={{ flexDirection: "row", gap: 8, justifyContent: "flex-end" }}>
              <Button onPress={() => showCreds.set(false)} style={BTN_SECONDARY}>
                <Text style={BTN_TEXT}>取消</Text>
              </Button>
              <Button onPress={submitCreds} style={BTN_PRIMARY}>
                <Text style={BTN_TEXT}>连接子会话</Text>
              </Button>
            </View>
          </View>
        </View>
      </If>
    </View>
  );
}

function DESKTOP_SIZE() {
  return "1920×1080";
}

mount(() => (
  <Window id="main" defaultSize={{ width: 1280, height: 800 }}>
    {App}
  </Window>
));
