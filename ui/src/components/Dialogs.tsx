import { Scroll, signal, Text, View, windowSize } from "nsh";
import { Button } from "nsh/base";
import { AFTER_EXIT_ACTIONS, AFTER_POWER_ACTIONS } from "../mockData";
import {
  afterCompletion,
  afterCompletionOpen,
  childDetail,
  clearSavedCred,
  credPassword,
  credUsername,
  deviceTargetMode,
  exitError,
  exitRequested,
  hasSavedCred,
  keepRunningOnExit,
  logDetailsOpen,
  logs,
  pendingQuit,
  pushToast,
  rememberCred,
  safeQuit,
  savedUser,
  showCreds,
  stopAndLogoffOnExit,
  submitCreds,
} from "../store";
import {
  ActionButton,
  CenteredDialog,
  FieldInput,
  GROUP_CARD_CLASS,
  MiniSwitch,
  ROW_DIVIDER_CLASS,
  SegmentedPills,
} from "./ui";

export function CredsDialog() {
  return (
    <CenteredDialog
      testID="creds-dialog"
      open={showCreds()}
      accessibilityLabel="子会话登录凭据"
      onOpenChange={(e) => {
        if (!e.open) showCreds.set(false);
      }}
      class="w-[460px]"
    >
      <View class="px-5 py-4 gap-3.5">
        <View class="gap-1">
          <Text class="text-[16px] leading-[22px] font-semibold text-foreground">
            子会话登录凭据
          </Text>
          <Text class="text-[12px] leading-[17px] text-muted-foreground">
            {"默认使用当前 Windows 用户（微软账户为 MicrosoftAccount\\邮箱，不是 PIN）。开启「记住密码」后仅在连接成功后加密保存至 Windows 凭据管理器。"}
          </Text>
        </View>

        <View class="gap-2.5">
          <View class="gap-1">
            <Text class="text-[12px] leading-[16px] font-medium text-foreground">用户名</Text>
            <FieldInput
              testID="cred-username-input"
              accessibilityLabel="用户名"
              value={credUsername()}
              placeholder={"MicrosoftAccount\\you@outlook.com 或 计算机名\\用户名"}
              onChange={(v) => credUsername.set(v)}
            />
          </View>
          <View class="gap-1">
            <Text class="text-[12px] leading-[16px] font-medium text-foreground">密码</Text>
            <FieldInput
              testID="cred-password-input"
              accessibilityLabel="账户密码"
              value={credPassword()}
              masked
              autoFocus
              autoComplete="current-password"
              placeholder={
                hasSavedCred() && credUsername() === savedUser()
                  ? "留空则复用已保存密码，或输入新密码"
                  : "账户密码（不是 PIN）"
              }
              onChange={(v) => credPassword.set(v)}
              onSubmit={submitCreds}
            />
          </View>
        </View>

        <View class={GROUP_CARD_CLASS}>
          <View class="flex-row items-center justify-between gap-3 px-3.5 py-2.5">
            <View class="flex-1 min-w-0 gap-0.5">
              <Text class="text-[13px] leading-[18px] font-medium text-foreground">记住密码</Text>
              <Text class="text-[11px] leading-[15px] text-muted-foreground">
                {rememberCred()
                  ? "连接成功后写入 Windows 凭据管理器"
                  : "仅本次连接有效"}
              </Text>
            </View>
            <MiniSwitch
              testID="remember-cred-switch"
              label="记住密码"
              checked={rememberCred()}
              onChange={(c) => rememberCred.set(c)}
            />
          </View>
          <If when={hasSavedCred()}>
            <View class={`flex-row items-center justify-between gap-3 px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
              <Text class="text-[12px] leading-[16px] text-[#15803D] dark:text-[#86EFAC] flex-1 min-w-0">
                {`已保存：${savedUser()}`}
              </Text>
              <ActionButton
                label="清除凭据"
                size="xs"
                variant="destructive"
                onPress={clearSavedCred}
              />
            </View>
          </If>
        </View>

        <If when={Boolean(childDetail())}>
          <View class="px-3 py-2 rounded-[6px] bg-[#FDE8E8] dark:bg-[#3F1919] border border-[#DC2626]/25">
            <Text class="text-[12px] leading-[16px] text-[#B91C1C] dark:text-[#FCA5A5]">
              {childDetail()}
            </Text>
          </View>
        </If>

        <View class="flex-row items-center justify-end gap-2 pt-2 border-t border-border/80">
          <ActionButton label="取消" variant="secondary" onPress={() => showCreds.set(false)} />
          <ActionButton label="连接子会话" variant="primary" onPress={submitCreds} />
        </View>
      </View>
    </CenteredDialog>
  );
}

export function ExitDialog() {
  const close = () => {
    exitRequested.set(false);
    exitError.set("");
  };
  return (
    <CenteredDialog
      testID="exit-dialog"
      open={exitRequested()}
      accessibilityLabel="退出 Neo Limbus？"
      onOpenChange={(e) => {
        if (!e.open && !pendingQuit()) close();
      }}
      class="w-[460px]"
    >
      <View class="px-5 py-4 gap-3.5">
        <View class="gap-1">
          <Text class="text-[16px] leading-[22px] font-semibold text-foreground">
            退出 Neo Limbus？
          </Text>
          <Text class="text-[12px] leading-[17px] text-muted-foreground">
            {deviceTargetMode() === "pc"
              ? "保持挂机会最小化到系统托盘并保留远程子会话运行；停止并注销会结束游戏和子会话（真实模式需要管理员权限）。"
              : "退出后将停止当前任务（模拟器本身不会被关闭）。"}
          </Text>
        </View>

        <If when={exitError() !== ""}>
          <View class="px-3 py-2 rounded-[6px] bg-[#FDE8E8] dark:bg-[#3F1919] border border-[#DC2626]/25">
            <Text class="text-[12px] leading-[16px] text-[#B91C1C] dark:text-[#FCA5A5]">
              {exitError()}
            </Text>
          </View>
        </If>

        <View class="flex-row items-center justify-end gap-2 flex-wrap pt-2 border-t border-border/80">
          <ActionButton label="取消" variant="secondary" disabled={pendingQuit()} onPress={close} />
          <If
            when={deviceTargetMode() === "pc"}
            else={
              <ActionButton
                label="退出"
                variant="primary"
                onPress={safeQuit}
              />
            }
          >
            <ActionButton
              label={pendingQuit() ? "正在注销…" : "停止并注销子会话"}
              variant="destructive"
              disabled={pendingQuit()}
              onPress={stopAndLogoffOnExit}
            />
            <ActionButton
              label="保持挂机（最小化到托盘）"
              variant="primary"
              disabled={pendingQuit()}
              onPress={keepRunningOnExit}
            />
          </If>
        </View>
      </View>
    </CenteredDialog>
  );
}

function AfterCompletionBody() {
  const draftActions = signal<string[]>([...afterCompletion().actions]);
  const draftPower = signal<string>(afterCompletion().power);

  const toggleAction = (id: string) => {
    draftActions.update((list) =>
      list.includes(id) ? list.filter((x) => x !== id) : [...list, id],
    );
  };

  const commit = (keep: boolean) => {
    afterCompletion.set({
      actions: [...draftActions()],
      power: draftPower(),
      keep,
    });
    afterCompletionOpen.set(false);
    pushToast(keep ? "已保存为默认结束后操作" : "已设为仅本次生效", "ok");
  };

  return (
    <View class="px-5 py-4 gap-3.5">
      <View class="gap-1">
        <Text class="text-[16px] leading-[22px] font-semibold text-foreground">
          结束后操作
        </Text>
        <Text class="text-[12px] leading-[17px] text-muted-foreground">
          任务队列执行完毕后依次执行的退出与电源动作。
        </Text>
      </View>

      <View class={GROUP_CARD_CLASS}>
        <Each of={[...AFTER_EXIT_ACTIONS]} key={(a) => a.value}>
          {(item, idx) => (
            <View
              class={`flex-row items-center justify-between gap-3 px-3.5 py-2.5 ${
                idx() > 0 ? ROW_DIVIDER_CLASS : ""
              }`}
            >
              <Text class="text-[13px] leading-[18px] text-foreground">{item().label}</Text>
              <MiniSwitch
                label={item().label}
                checked={draftActions().includes(item().value)}
                onChange={() => toggleAction(item().value)}
              />
            </View>
          )}
        </Each>
      </View>

      <View class="gap-1.5">
        <Text class="text-[12px] leading-[16px] text-muted-foreground">电源动作</Text>
        <SegmentedPills
          items={AFTER_POWER_ACTIONS}
          value={draftPower()}
          onChange={(v) => draftPower.set(v)}
        />
      </View>

      <View class="flex-row items-center justify-end gap-2 flex-wrap pt-2 border-t border-border/80">
        <ActionButton
          label="取消"
          variant="ghost"
          onPress={() => afterCompletionOpen.set(false)}
        />
        <ActionButton
          label="仅本次生效"
          variant="secondary"
          onPress={() => commit(false)}
        />
        <ActionButton
          label="保存为默认"
          variant="primary"
          onPress={() => commit(true)}
        />
      </View>
    </View>
  );
}

export function AfterCompletionDialog() {
  return (
    <CenteredDialog
      testID="after-completion-dialog"
      open={afterCompletionOpen()}
      accessibilityLabel="结束后操作"
      onOpenChange={(e) => {
        if (!e.open) afterCompletionOpen.set(false);
      }}
      class="w-[460px]"
    >
      <AfterCompletionBody />
    </CenteredDialog>
  );
}

export function LogDetailsDialog() {
  const winW = () => windowSize().width || 680;
  const winH = () => windowSize().height || 476;
  const dlgW = () => Math.min(600, Math.max(380, Math.round(winW() * 0.9)));
  const listMaxH = () => Math.max(140, Math.round(winH() * 0.88 - 132));
  return (
    <CenteredDialog
      testID="log-details-dialog"
      open={logDetailsOpen()}
      accessibilityLabel="运行日志明细"
      onOpenChange={(e) => {
        if (!e.open) logDetailsOpen.set(false);
      }}
      style={{ width: dlgW() }}
    >
      <View class="px-4 py-3.5 gap-2.5 flex-col min-h-0">
        <View class="flex-row items-center justify-between shrink-0">
          <Text class="text-[16px] leading-[22px] font-semibold text-foreground">
            运行日志明细（{logs().length} 条）
          </Text>
          <Button
            accessibilityLabel="关闭"
            onPress={() => logDetailsOpen.set(false)}
            class="px-2 py-1 rounded-[5px] hover:bg-foreground/[0.06]"
          >
            <Text class="text-[13px] text-muted-foreground">✕</Text>
          </Button>
        </View>
        <Scroll
          class="rounded-[8px] border border-border bg-muted/40"
          style={{ maxHeight: listMaxH() }}
          contentClass="p-2.5 gap-1"
        >
          <Each of={logs().slice(-24)} key={(l) => l.id}>
            {(entry) => (
              <View class="flex-row items-start gap-2">
                <Text
                  class="text-[11px] leading-[16px] text-muted-foreground shrink-0 w-[56px]"
                  style={{ fontVariant: ["tabular-nums"] }}
                >
                  {entry().time}
                </Text>
                <Text
                  class={`text-[12px] leading-[16px] flex-1 min-w-0 ${
                    entry().level === "error"
                      ? "text-destructive"
                      : entry().level === "warn"
                        ? "text-[#B45309] dark:text-[#FCD34D]"
                        : "text-foreground"
                  }`}
                >
                  {entry().message}
                </Text>
              </View>
            )}
          </Each>
        </Scroll>
        <View class="flex-row justify-end shrink-0">
          <ActionButton label="关闭" variant="secondary" onPress={() => logDetailsOpen.set(false)} />
        </View>
      </View>
    </CenteredDialog>
  );
}
