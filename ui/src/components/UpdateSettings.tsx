import { appInfo, createMotion, signal, Text, View } from "nsh";
import { Button, Progress } from "nsh/base";
import {
  applyAppUpdate,
  cancelAppUpdateDownload,
  checkAppUpdate,
  serverVersion,
  setAppUpdateSource,
  updateApplying,
  updateChecking,
  updateStatus,
} from "../updater";
import {
  ActionButton,
  FieldInput,
  GROUP_CARD_CLASS,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  SegmentedPills,
  SettingRow,
  StatusBadge,
} from "./ui";
import type { BadgeTone } from "./ui";

const MIRROR_PRESETS = [
  { label: "github.akams.cn", url: "https://github.akams.cn/" },
  { label: "gh-proxy.com", url: "https://gh-proxy.com/" },
  { label: "ghproxy.net", url: "https://ghproxy.net/" },
] as const;

const SOURCE_MODES = [
  { value: "auto", label: "自动镜像" },
  { value: "custom", label: "指定镜像" },
  { value: "direct", label: "直连" },
] as const;

function fmtMb(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 MB";
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export function UpdateSettings() {
  const _motion = createMotion({ enter: "fadeIn", duration: 180 });
  const info = appInfo();
  const appVersionLabel = info.version ? `v${info.version}` : "未知版本";
  const appBuildMeta = [
    info.build !== null ? `Build ${info.build}` : "",
    info.development ? "开发构建" : "正式构建",
  ]
    .filter(Boolean)
    .join(" · ");

  const st = () => updateStatus();
  const mirrorDraft = signal<string | null>(null);
  const currentMode = () => st()?.mirror_mode ?? "auto";
  const currentPrefix = () => st()?.mirror_prefix ?? "";
  const inputPrefix = () => mirrorDraft() ?? currentPrefix();
  const activeMirrorText = () => {
    const am = st()?.active_mirror ?? "";
    if (!am) return "未检测；所有资源均经 Ed25519 + SHA-256 校验，镜像失效自动切换";
    if (am === "direct") return "当前命中：GitHub 直连";
    return `当前命中：${am}（失效时自动切换备用镜像或直连）`;
  };
  const busy = () =>
    updateChecking() ||
    updateApplying() ||
    st()?.state === "downloading" ||
    st()?.state === "applying";
  const canSaveSource = () => !busy() && !!st();
  const pickMode = (val: string) => {
    const next = val === "direct" ? "direct" : val === "custom" ? "custom" : "auto";
    const prefix =
      next === "custom"
        ? inputPrefix().trim() || MIRROR_PRESETS[0].url
        : inputPrefix().trim();
    if (next === "custom" && !inputPrefix().trim()) {
      mirrorDraft.set(prefix);
    }
    void setAppUpdateSource(next, prefix).then((res) => {
      if (res) mirrorDraft.set(null);
    });
  };
  const pickPresetMirror = (url: string) => {
    mirrorDraft.set(url);
    void setAppUpdateSource("custom", url).then((res) => {
      if (res) mirrorDraft.set(null);
    });
  };
  const saveCustomMirror = () => {
    const trimmed = inputPrefix().trim();
    void setAppUpdateSource(trimmed ? "custom" : "auto", trimmed).then((res) => {
      if (res) mirrorDraft.set(null);
    });
  };
  const installedVersion = () => {
    const s = st();
    if (s?.current_version) return s.current_version;
    return serverVersion()?.version || info.version || "未知";
  };
  const installedBuild = () => {
    const s = st();
    if (s && s.current_build > 0) return s.current_build;
    return serverVersion()?.build ?? 0;
  };
  const stateLabel = () => {
    const s = st();
    if (!s) return "尚未检查更新";
    switch (s.state) {
      case "checking":
        return "正在检查更新…";
      case "up_to_date":
        return `已是最新版本（v${s.current_version}）`;
      case "available": {
        const dlSize = s.download_size ?? s.progress.total ?? 0;
        const fullSize = s.full_size ?? 0;
        const kind =
          s.update_kind === "patch"
            ? "二进制补丁"
            : s.update_kind === "delta" || s.is_delta
              ? "文件增量"
              : "完整包";
        const isInc = s.update_kind === "patch" || s.update_kind === "delta" || s.is_delta;
        const sizeMeta =
          dlSize > 0
            ? isInc && fullSize > dlSize
              ? ` · ${fmtMb(dlSize)}，省 ${Math.round(((fullSize - dlSize) / fullSize) * 100)}%`
              : ` · ${fmtMb(dlSize)}`
            : "";
        return `发现新版本 v${s.version}（${kind}${sizeMeta}）`;
      }
      case "downloading": {
        const pct =
          s.progress.total > 0
            ? Math.min(100, Math.round((s.progress.received / s.progress.total) * 100))
            : 0;
        return `正在下载 v${s.version}：${pct}%（${fmtMb(s.progress.received)} / ${fmtMb(s.progress.total)}）`;
      }
      case "ready":
        return `v${s.version} 已下载并校验完成，可以安装并重启`;
      case "applying":
        return `正在应用 v${s.version} 并重启应用…`;
      case "error":
        return s.error ? `更新失败：${s.error}` : "更新失败";
      default:
        return s.installed
          ? `当前版本 v${s.current_version}，可检查更新`
          : "当前为开发/非安装版，应用内更新不可用";
    }
  };
  const stateBadge = (): { text: string; tone: BadgeTone } => {
    const s = st();
    if (!s) return { text: "未知", tone: "neutral" };
    switch (s.state) {
      case "checking":
        return { text: "检查中", tone: "info" };
      case "up_to_date":
        return { text: "最新", tone: "ok" };
      case "available":
        return { text: "可更新", tone: "warn" };
      case "downloading":
        return { text: "下载中", tone: "info" };
      case "ready":
        return { text: "待安装", tone: "warn" };
      case "applying":
        return { text: "应用中", tone: "info" };
      case "error":
        return { text: "失败", tone: "error" };
      default:
        return s.installed
          ? { text: "待检查", tone: "neutral" }
          : { text: "开发态", tone: "neutral" };
    }
  };
  const progressPct = () => {
    const s = st();
    if (!s || s.progress.total <= 0) return 0;
    return Math.min(100, (s.progress.received / s.progress.total) * 100);
  };
  const notesText = () => {
    const s = st();
    if (!s || !s.version || !s.notes) return "";
    if (
      s.state !== "available" &&
      s.state !== "downloading" &&
      s.state !== "ready" &&
      s.state !== "error"
    ) {
      return "";
    }
    return s.notes.trim().replace(/\s*\r?\n+\s*/g, " · ");
  };
  const canCheck = () =>
    !updateChecking() &&
    !updateApplying() &&
    st()?.state !== "downloading" &&
    st()?.state !== "applying";
  const canDownload = () => {
    const s = st();
    return !!s && s.installed && s.can_update && s.state === "available" && !updateApplying();
  };
  const canRetry = () => {
    const s = st();
    return (
      !!s &&
      s.installed &&
      s.can_update &&
      s.state === "error" &&
      !!s.version &&
      !updateApplying()
    );
  };
  const canInstall = () => {
    const s = st();
    return !!s && s.can_update && s.state === "ready" && !updateApplying();
  };
  const downloading = () => st()?.state === "downloading";

  const hintText = () => {
    const s = st();
    if (!s) return "点击“检查更新”获取签名清单并校验最新版本。";
    if (!s.installed) {
      return "未在安装目录找到 version.json：开发环境不支持应用内更新，请通过正式安装包运行。";
    }
    if (!s.can_update) {
      return "缺少 bin/automation-updater.exe 更新助手，无法应用内更新；请重新运行安装包修复。";
    }
    if (s.last_update_ok === false && s.last_update_error) {
      return `上次更新未完成：${s.last_update_error}`;
    }
    if (s.state === "downloading") {
      return "下载支持断点续传，取消后保留已下载部分，下次继续。";
    }
    if (s.state === "ready") {
      return "点击“安装并重启”后应用会退出，更新助手会备份旧文件、原子替换并自动重启。";
    }
    if (s.state === "available") {
      return "优先下载最小增量补丁并校验 SHA-256；若本地文件差异导致校验不通过，会自动回退文件增量或完整包。";
    }
    return "更新包使用 Ed25519 签名清单校验来源，替换失败会自动回滚。";
  };

  return (
    <SectionBlock>
      <Text class="text-[14px] font-semibold text-foreground">关于与更新</Text>
      <View class={GROUP_CARD_CLASS}>
        <SettingRow label={`Neo Limbus ${appVersionLabel}`} subtitle={appBuildMeta} grouped>
          <ActionButton
            testID="check-update-btn"
            label={updateChecking() ? "检查中…" : "检查更新"}
            size="xs"
            variant="secondary"
            disabled={!canCheck()}
            onPress={() => void checkAppUpdate({ silent: false })}
          />
        </SettingRow>
        <SettingRow
          label="后端引擎"
          subtitle={
            serverVersion()
              ? `${serverVersion()!.impl || "limbus-automation-server"} · 协议 v${serverVersion()!.protocol}`
              : installedVersion() !== "未知"
                ? `已安装版本 v${installedVersion()}`
                : "尚未获取到引擎版本信息"
          }
          grouped
          divider
        >
          <Text
            testID="engine-version-text"
            class="text-[12px] leading-[16px] font-normal text-muted-foreground shrink-0"
            style={{ fontVariant: ["tabular-nums"] }}
          >
            {installedVersion() !== "未知"
              ? `v${installedVersion()}${installedBuild() > 0 ? ` (${installedBuild()})` : ""}`
              : "未连接"}
          </Text>
        </SettingRow>

        <View class={`px-3.5 py-3 gap-2.5 ${ROW_DIVIDER_CLASS}`}>
          <View class="flex-row items-center justify-between gap-2">
            <View class="flex-1 min-w-0 gap-0.5">
              <Text class="text-[13px] leading-[18px] font-medium text-foreground">应用内更新</Text>
              <Text
                testID="update-state-text"
                class="text-[12px] leading-[16px] font-normal text-muted-foreground"
              >
                {stateLabel()}
              </Text>
            </View>
            <StatusBadge text={stateBadge().text} tone={stateBadge().tone} />
          </View>

          <If when={downloading()}>
            <Progress
              value={progressPct()}
              class="w-full"
              trackClass="h-1.5 w-full rounded-full bg-black/[0.06] dark:bg-white/[0.1]"
              indicatorClass="h-full rounded-full bg-primary transition-all duration-300 ease-out"
            />
          </If>

          <If when={Boolean(notesText())}>
            <View class="rounded-[6px] bg-black/[0.03] dark:bg-white/[0.04] px-2.5 py-2">
              <Text class="text-[12px] leading-[18px] font-normal text-muted-foreground">
                {notesText()}
              </Text>
            </View>
          </If>

          <View class="flex-row items-center gap-2 flex-wrap">
            <If when={canDownload()}>
              <ActionButton
                testID="update-download-btn"
                label="下载并安装"
                size="xs"
                variant="primary"
                disabled={updateApplying()}
                onPress={() => void applyAppUpdate()}
              />
            </If>
            <If when={canInstall()}>
              <ActionButton
                testID="update-install-btn"
                label="安装并重启"
                size="xs"
                variant="primary"
                disabled={updateApplying()}
                onPress={() => void applyAppUpdate()}
              />
            </If>
            <If when={canRetry()}>
              <ActionButton
                testID="update-retry-btn"
                label="重试下载"
                size="xs"
                variant="primary"
                disabled={updateApplying()}
                onPress={() => void applyAppUpdate()}
              />
            </If>
            <If when={downloading()}>
              <ActionButton
                testID="update-cancel-btn"
                label="取消下载"
                size="xs"
                variant="outline"
                onPress={() => void cancelAppUpdateDownload()}
              />
            </If>
          </View>

          <Text class="text-[11px] leading-[16px] font-normal text-muted-foreground">
            {hintText()}
          </Text>
        </View>

        <View class={`px-3.5 py-3 gap-2.5 ${ROW_DIVIDER_CLASS}`}>
          <View class="flex-row items-center justify-between gap-2">
            <View class="flex-1 min-w-0 gap-0.5">
              <Text class="text-[13px] leading-[18px] font-medium text-foreground">下载源</Text>
              <Text class="text-[11px] leading-[16px] font-normal text-muted-foreground">
                {activeMirrorText()}
              </Text>
            </View>
            <SegmentedPills
              testID="update-source-mode"
              items={SOURCE_MODES}
              value={currentMode()}
              disabled={!canSaveSource()}
              onChange={pickMode}
            />
          </View>

          <If when={currentMode() !== "direct"}>
            <View class="gap-2">
              <View class="flex-row items-center gap-1.5 flex-wrap">
                <Each of={[...MIRROR_PRESETS]} key={(p) => p.url}>
                  {(preset) => {
                    const selected = () =>
                      currentMode() === "custom" && currentPrefix() === preset().url;
                    return (
                      <Button
                        testID={`update-mirror-preset-${preset().label}`}
                        disabled={!canSaveSource()}
                        onPress={() => pickPresetMirror(preset().url)}
                        class={`px-2 py-1 rounded-[5px] border text-[11px] leading-[14px] transition-colors ${
                          selected()
                            ? "bg-primary/15 border-primary/60 text-foreground font-medium"
                            : "bg-card border-border/60 text-muted-foreground hover:bg-muted"
                        }`}
                      >
                        <Text
                          class={`text-[11px] leading-[14px] ${
                            selected() ? "text-foreground font-medium" : "text-muted-foreground"
                          }`}
                        >
                          {preset().label}
                        </Text>
                      </Button>
                    );
                  }}
                </Each>
              </View>

              <View class="flex-row items-center gap-2">
                <View class="flex-1 min-w-0">
                  <FieldInput
                    testID="update-mirror-input"
                    value={inputPrefix()}
                    placeholder="自定义镜像前缀（如 https://gh-proxy.com/）"
                    disabled={!canSaveSource()}
                    onChange={(v) => mirrorDraft.set(v)}
                  />
                </View>
                <ActionButton
                  testID="update-mirror-save-btn"
                  label="保存"
                  size="xs"
                  variant="secondary"
                  disabled={!canSaveSource()}
                  onPress={saveCustomMirror}
                />
              </View>
            </View>
          </If>
        </View>
      </View>
    </SectionBlock>
  );
}
