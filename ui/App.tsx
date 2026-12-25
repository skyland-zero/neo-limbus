import { effect, mount, signal, Text, View, nativeComponent, type NativeComponentRef, type Signal } from "nsh";
import { Application, Window } from "nsh/desktop";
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
  hasSavedCred?: boolean;
  savedUser?: string | null;
};

type PreviewViewState = { view: "shown" | "parked" | "offscreen" };
type CredState = { hasSavedCred?: boolean; savedUser?: string | null };

// `neo-limbus.preview` (native/neo-limbus-native/src/preview.rs) starts the
// separate `neo-limbus-viewer.exe` window, which hosts the RDP ActiveX
// control in child-session mode (1920x1080), and captures its window with
// Windows Graphics Capture for this stage. NSH itself never hosts RDP.
const Preview = nativeComponent<{}, { state: PreviewState; view: PreviewViewState; creds: CredState }>("neo-limbus.preview", {
  props: [],
  events: ["state", "view", "creds"],
});

const STAGE_LABEL: Record<string, string> = {
  idle: "远程窗口未打开",
  starting: "正在打开远程窗口…",
  connecting: "连接中…",
  logging_in: "登录子会话…",
  connected: "子会话已连接",
  disconnected: "远程窗口已关闭",
  closed: "远程窗口已退出（游戏继续）",
  logged_off: "子会话已注销",
  logoff_failed: "注销失败",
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
  logged_off: "#94a3b8",
  logoff_failed: "#f87171",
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

const BTN_DANGER = {
  height: 30,
  paddingLeft: 12,
  paddingRight: 12,
  borderRadius: 6,
  backgroundColor: "#b91c1c",
  alignItems: "center",
  justifyContent: "center",
} as const;

const BTN_TEXT = { color: "#f8fafc", fontSize: 13 } as const;

type AppProps = { exitRequested: Signal<boolean> };

function App(props: AppProps) {
  let previewRef: NativeComponentRef | null = null;

  const stage = signal("idle");
  const detail = signal("");
  const notes = signal("");
  const sessionId = signal<number | null>(null);
  const signInName = signal("");
  const hasSavedCred = signal(false);
  const savedUser = signal("");
  const rememberCred = signal(true);
  const manual = signal(true);
  const showCreds = signal(false);
  const username = signal("");
  const password = signal("");
  const synced = signal(false);
  const viewMode = signal<"none" | "shown" | "parked">("none");
  const suppressViewFocus = signal(false);
  const pendingQuit = signal(false);
  const exitError = signal("");

  const send = (name: string, args?: unknown) => {
    previewRef?.command(name, args ?? {});
  };

  const defaultUser = () => username() || savedUser() || signInName() || "";

  const applySavedCred = (saved: boolean, user?: string | null) => {
    hasSavedCred.set(saved);
    const nextUser = user ?? "";
    savedUser.set(nextUser);
    if (nextUser && !username()) username.set(nextUser);
  };

  const onCreds = (e: CredState) => {
    applySavedCred(Boolean(e.hasSavedCred), e.savedUser);
  };

  const onState = (e: PreviewState) => {
    stage.set(e.state);
    detail.set(e.detail ?? "");
    notes.set(e.notes ?? "");
    sessionId.set(e.session ?? null);
    if (e.hasSavedCred !== undefined) {
      applySavedCred(Boolean(e.hasSavedCred), e.savedUser);
    }
    const name = e.signInName ?? "";
    if (name) {
      signInName.set(name);
      if (!username()) username.set(name);
    }
    if (e.state === "logoff_failed") {
      pendingQuit.set(false);
      exitError.set(e.detail ?? "注销子会话失败");
      showCreds.set(false);
      return;
    }
    if (e.state === "logged_off") {
      exitError.set("");
      showCreds.set(false);
      viewMode.set("none");
      return;
    }
    if (e.state === "starting" || e.state === "connected" || e.state === "connecting" || e.state === "logging_in") {
      showCreds.set(false);
      exitError.set("");
      if (e.state === "connected" && e.hasSavedCred && e.savedUser && e.savedUser === username()) {
        password.set("");
      }
    } else if (e.state === "error") {
      // A rejected credential / failed automatic sign-in: keep the in-app
      // form open so the password can be corrected; the native preflight
      // refuses to retry on its own (10 wrong attempts lock the account).
      password.set("");
      showCreds.set(true);
    } else if (e.state === "closed" || e.state === "disconnected" || e.state === "idle") {
      showCreds.set(false);
      if (e.state !== "disconnected") viewMode.set("none");
    }
  };

  // After "keep running" the app minimizes; an arriving `view=parked` event
  // must not bring the minimized window back. The next `shown` clears it.
  const onView = (e: PreviewViewState) => {
    if (e.view === "parked") {
      viewMode.set("parked");
      if (!suppressViewFocus()) Window.get("main")?.focus();
    } else if (e.view === "offscreen") {
      viewMode.set("parked");
    } else if (e.view === "shown") {
      viewMode.set("shown");
      suppressViewFocus.set(false);
    }
  };

  effect(() => {
    if (pendingQuit() && stage() === "logged_off") {
      Application.quit();
    }
  });

  const openCreds = () => {
    if (!username()) {
      const preferred = savedUser() || signInName();
      if (preferred) username.set(preferred);
    }
    showCreds.set(true);
  };

  const onOpen = () => {
    if (viewMode() === "parked") {
      send("restore");
      return;
    }
    if (viewMode() === "shown") {
      if (stage() === "connected" || stage() === "connecting" || stage() === "logging_in" || stage() === "starting") {
        send("focus");
        return;
      }
    }
    if (password()) {
      send("connect", { user: defaultUser(), password: password(), remember: rememberCred() });
    } else {
      // Reuse saved Credential Manager entry (or try automatic CredSSP first
      // when nothing is saved; the viewer reports an error and the form opens).
      send("connect", {});
    }
  };

  const submitCreds = () => {
    if (!defaultUser()) openCreds();
    const user = defaultUser();
    if (!user) return;
    username.set(user);
    send("connect", { user, password: password(), remember: rememberCred() });
  };

  const clearSavedCred = () => {
    send("clearSavedCred", {});
  };

  const toggleManual = () => {
    const next = !manual();
    manual.set(next);
    send("viewOnly", { on: !next });
    if (next) send("focus");
  };

  const parkViewer = () => {
    send("park");
    exitError.set("");
  };

  const quitViewer = () => {
    send("close");
    showCreds.set(false);
    detail.set("");
  };

  const keepRunning = () => {
    props.exitRequested.set(false);
    exitError.set("");
    showCreds.set(false);
    suppressViewFocus.set(true);
    send("park", { offscreen: true });
    Window.get("main")?.minimize();
  };

  const stopAndLogoff = () => {
    if (pendingQuit()) return;
    exitError.set("");
    pendingQuit.set(true);
    send("logoff");
  };

  return (
    <View style={{ flex: 1, backgroundColor: "#0f172a", padding: 12, gap: 8 }}>
      <View style={{ gap: 8 }}>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 8, flexWrap: "wrap", rowGap: 6 }}>
          <Text style={{ color: "#f1f5f9", fontSize: 17, fontWeight: "700" }}>Neo Limbus</Text>
          <Text style={{ color: "#64748b", fontSize: 12 }}>边狱巴士小助手</Text>
          <Text style={{ color: STAGE_COLOR[stage()] ?? "#94a3b8", fontSize: 13 }}>
            {STAGE_LABEL[stage()] ?? stage()}
          </Text>
          <If when={viewMode() === "parked" && stage() === "connected"}>
            <Text style={{ color: "#fbbf24", fontSize: 12 }}>窗口已隐藏</Text>
          </If>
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
        </View>
        <View style={{ flexDirection: "row", alignItems: "center", gap: 8, flexWrap: "wrap", rowGap: 6, justifyContent: "flex-end" }}>
          <Button onPress={onOpen} style={BTN_PRIMARY}>
            <Text style={BTN_TEXT}>打开远程窗口</Text>
          </Button>
          <Button onPress={openCreds} style={BTN_SECONDARY}>
            <Text style={BTN_TEXT}>凭据连接…</Text>
          </Button>
          <Button onPress={parkViewer} style={BTN_SECONDARY}>
            <Text style={BTN_TEXT}>隐藏远程窗口</Text>
          </Button>
          <Button onPress={quitViewer} style={BTN_SECONDARY}>
            <Text style={BTN_TEXT}>退出远程窗口</Text>
          </Button>
          <Button onPress={() => send("logoff")} style={BTN_SECONDARY}>
            <Text style={BTN_TEXT}>注销子会话</Text>
          </Button>
        </View>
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
          onView={onView}
          onCreds={onCreds}
          style={{ position: "absolute", top: 0, left: 0, right: 0, bottom: 0 }}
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
                : stage() === "error" || stage() === "logoff_failed"
                  ? detail() || "打开远程窗口失败"
                  : STAGE_LABEL[stage()] ?? stage()}
            </Text>
            <Text style={{ color: "#475569", fontSize: 11 }}>
              {stage() === "closed"
                ? "游戏仍在子会话中运行；点「打开远程窗口」重新连接预览"
                : "远程窗口是独立窗口；NSH 只显示低频预览，键鼠操作在远程窗口里进行"}
            </Text>
          </View>
        </If>
      </View>

      <View style={{ flexDirection: "row", alignItems: "center", gap: 12 }}>
        <Text style={{ color: "#94a3b8", fontSize: 12 }}>
          {`子会话 ${DESKTOP_SIZE()} · 预览 WGC ≈2 秒/帧 · session=${sessionId() ?? "-"} · 凭据: ${
            hasSavedCred() ? `已保存(${savedUser() || "-"})` : "未保存"
          } · 窗口: ${
            viewMode() === "parked" ? "已隐藏（游戏继续）" : viewMode() === "shown" ? "显示中" : "未打开"
          } · 输入: ${manual() ? "手动操作（在远程窗口里点击/键盘）" : "仅观看（view-only，拦截输入）"}`}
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
          <View style={{ width: 480, maxWidth: "92%", padding: 20, gap: 10, backgroundColor: "#f8fafc", borderRadius: 10 }}>
            <Text style={{ fontSize: 16, fontWeight: "600", color: "#0f172a" }}>子会话登录凭据</Text>
            <Text style={{ fontSize: 12, color: "#475569" }}>
              {"默认使用当前 Windows 用户（微软账户为 MicrosoftAccount\\邮箱，不是 Windows Hello PIN）。开启「记住密码」后，仅在连接成功后加密保存到 Windows 凭据管理器（Neo Limbus/child-session/localhost）；连续输错 10 次会锁定账户 10 分钟。"}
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
              placeholder={hasSavedCred() && username() === savedUser() ? "留空则复用已保存密码，或输入新密码" : "账户密码（不是 PIN）"}
              onChange={(e) => password.set(e.value)}
              onSubmit={submitCreds}
              class="h-[32px] px-2 rounded-[6px] border border-black/10 text-[13px]"
            />
            <View style={{ flexDirection: "row", alignItems: "center", gap: 8, flexWrap: "wrap", rowGap: 6 }}>
              <Button
                onPress={() => rememberCred.set(!rememberCred())}
                style={{
                  height: 28,
                  paddingLeft: 10,
                  paddingRight: 10,
                  borderRadius: 6,
                  backgroundColor: rememberCred() ? "#2563eb" : "#cbd5e1",
                  alignItems: "center",
                  justifyContent: "center",
                }}
              >
                <Text style={{ color: rememberCred() ? "#f8fafc" : "#0f172a", fontSize: 12 }}>
                  {rememberCred() ? "记住密码（凭据管理器）：开" : "记住密码（仅本次）：关"}
                </Text>
              </Button>
              <If when={hasSavedCred()}>
                <Button
                  onPress={clearSavedCred}
                  style={{
                    height: 28,
                    paddingLeft: 10,
                    paddingRight: 10,
                    borderRadius: 6,
                    backgroundColor: "#b91c1c",
                    alignItems: "center",
                    justifyContent: "center",
                  }}
                >
                  <Text style={{ color: "#f8fafc", fontSize: 12 }}>清除已保存凭据</Text>
                </Button>
              </If>
            </View>
            <If when={hasSavedCred()}>
              <Text style={{ fontSize: 11, color: "#0f766e" }}>
                {`当前已保存：${savedUser()}`}
              </Text>
            </If>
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

      <If when={props.exitRequested()}>
        <View
          style={{
            position: "absolute",
            top: 0,
            left: 0,
            right: 0,
            bottom: 0,
            backgroundColor: "rgba(2, 6, 23, 0.9)",
            alignItems: "center",
            justifyContent: "center",
          }}
        >
          <View style={{ width: 480, maxWidth: "92%", padding: 20, gap: 12, backgroundColor: "#f8fafc", borderRadius: 10 }}>
            <Text style={{ fontSize: 16, fontWeight: "600", color: "#0f172a" }}>退出 Neo Limbus？</Text>
            <Text style={{ fontSize: 12, color: "#475569" }}>
              {"游戏若仍在子会话里运行：保持挂机会把 NSH 最小化到任务栏，远程窗口隐藏但 RDP 连接不断开；停止并注销会结束游戏和子会话（需要管理员权限；没有子会话时直接退出）。"}
            </Text>
            <If when={exitError() !== ""}>
              <Text style={{ fontSize: 12, color: "#b91c1c" }}>{exitError()}</Text>
            </If>
            <View style={{ flexDirection: "row", gap: 8, justifyContent: "flex-end", flexWrap: "wrap", rowGap: 8 }}>
              <Button onPress={() => { props.exitRequested.set(false); exitError.set(""); }} style={BTN_SECONDARY}>
                <Text style={BTN_TEXT}>取消</Text>
              </Button>
              <Button onPress={stopAndLogoff} style={BTN_DANGER}>
                <Text style={BTN_TEXT}>
                  {pendingQuit() ? "正在注销…" : "停止并注销子会话"}
                </Text>
              </Button>
              <Button onPress={keepRunning} style={BTN_PRIMARY}>
                <Text style={BTN_TEXT}>保持挂机（最小化）</Text>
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

function Root() {
  const exitRequested = signal(false);
  return (
    <Window
      id="main"
      defaultSize={{ width: 1280, height: 800 }}
      closeOnPress={false}
      onClosePress={() => {
        Window.get("main")?.focus();
        exitRequested.set(true);
      }}
    >
      <App exitRequested={exitRequested} />
    </Window>
  );
}

mount(Root);
