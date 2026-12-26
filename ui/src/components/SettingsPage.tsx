import { Image, Scroll, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import appIcon from "../../assets/app_icon.png";
import {
  applyColorScheme,
  applyUiTheme,
  appSettings,
  clearSavedCred,
  clearShowcaseCacheAction,
  colorSchemePref,
  connectSelectedDevice,
  dataMode,
  deviceConnecting,
  deviceStatusNote,
  deviceTargetMode,
  emulatorDevices,
  hasSavedCred,
  humanPersona,
  limbusBackdrop,
  openCredsDialog,
  patchSettings,
  pushToast,
  refreshDevices,
  refreshShowcaseCacheStats,
  rerollHumanPersona,
  savedUser,
  selectDeviceTargetMode,
  selectedDeviceInfo,
  selectedDeviceSerial,
  setDataMode,
  setHumanInputEnabled,
  setHumanInputPreset,
  setInputTimings,
  setLimbusBackdrop,
  showcaseCacheStats,
  showcasePickerOpen,
  uiTheme,
} from "../store";
import { LIMBUS_BACKDROP_OPTIONS, type LimbusBackdropId, type UiThemeId } from "../themes/limbus";
import type { ColorSchemePref, DataMode, HumanInputPreset, LanguagePref } from "../types";
import {
  ActionButton,
  CompactNumberInput,
  FieldInput,
  GROUP_CARD_CLASS,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  SegmentedPills,
  SelectBox,
  SettingRow,
  SwitchRow,
} from "./ui";
import { UpdateSettings } from "./UpdateSettings";
import { refreshUpdateStatus } from "../updater";

const SECTIONS = [
  { id: "session", label: "运行环境与设备" },
  { id: "appearance", label: "外观与语言" },
  { id: "hotkeys", label: "全局热键" },
  { id: "system", label: "系统与防护" },
  { id: "experimental", label: "实验性功能" },
  { id: "updates", label: "更新与源配置" },
  { id: "notify", label: "任务通知" },
  { id: "about", label: "关于与帮助" },
] as const;

type SectionId = (typeof SECTIONS)[number]["id"];

export function SettingsPage() {
  const activeSection = signal<SectionId>("session");

  return (
    <View class="flex-1 min-h-0 flex-row">
      {/* Left quick-nav (modeled on AALC Settings) */}
      <View class="w-[144px] shrink-0 px-2 py-2.5 border-r border-border/80 gap-0.5">
        <Text class="px-2 pb-1 text-[11px] text-muted-foreground">快速导航</Text>
        <Each of={[...SECTIONS]} key={(s) => s.id}>
          {(sec) => {
            const selected = () => activeSection() === sec().id;
            return (
              <Button
                accessibilityLabel={sec().label}
                selected={selected()}
                onPress={() => {
                  activeSection.set(sec().id);
                  if (sec().id === "updates") void refreshUpdateStatus();
                  if (sec().id === "session") void refreshDevices();
                  if (sec().id === "appearance") void refreshShowcaseCacheStats();
                }}
                class={`w-full min-h-[28px] px-2 py-0.5 rounded-[6px] items-start justify-center ${
                  selected()
                    ? "bg-primary/15 border border-primary/25"
                    : "border border-transparent hover:bg-foreground/[0.05]"
                }`}
              >
                <Text
                  class={`text-[12px] leading-[16px] ${
                    selected() ? "font-semibold text-primary" : "text-foreground"
                  }`}
                >
                  {sec().label}
                </Text>
              </Button>
            );
          }}
        </Each>
        <View class="flex-1" />
        <Text class="px-2 text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
          v1.0.0 · Mock UI
        </Text>
      </View>

      {/* Right section content */}
      <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3.5 pb-6">
        <If when={activeSection() === "session"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">运行环境与设备</Text>
            <View class={GROUP_CARD_CLASS}>
              <SettingRow
                label="目标设备"
                subtitle="支持在 PC 子会话与 MuMu 模拟器间切换；默认自动连接优先 PC"
                grouped
              >
                <SegmentedPills
                  testID="device-target-mode-pills"
                  items={[
                    { value: "pc", label: "PC 子会话" },
                    { value: "mumu", label: "MuMu 模拟器" },
                  ]}
                  value={deviceTargetMode() === "pc" ? "pc" : "mumu"}
                  onChange={(v) => selectDeviceTargetMode(v as "pc" | "mumu")}
                />
              </SettingRow>
              <SettingRow
                label="运行模式"
                subtitle="Mock 用于预览界面；真实桥接模式下连接后端服务与目标设备"
                grouped
                divider
              >
                <SegmentedPills
                  items={[
                    { value: "mock", label: "Mock 演示" },
                    { value: "real", label: "真实桥接" },
                  ]}
                  value={dataMode()}
                  onChange={(v) => setDataMode(v as DataMode)}
                />
              </SettingRow>

              <If
                when={deviceTargetMode() === "pc"}
                else={
                  <>
                    <SettingRow
                      label="模拟器实例"
                      subtitle={
                        selectedDeviceInfo()?.name?.includes("高速通道不可用")
                          ? "MuMuManager 版本低于 6.3.2.0，高速通道不可用，请升级或改用 ADB"
                          : "游戏语言（中/英）与主题会自动识别；拟人化触摸同步生效"
                      }
                      grouped
                      divider
                    >
                      <View class="flex-row items-center gap-1.5">
                        <SelectBox
                          testID="emulator-instance-select"
                          accessibilityLabel="选择模拟器实例"
                          items={emulatorDevices().map((d) => ({
                            value: d.serial,
                            title: `${d.name || d.serial}${d.state === "stopped" ? "（未启动）" : ""}`,
                          }))}
                          value={selectedDeviceSerial()}
                          placeholder="未检测到实例"
                          triggerClass="w-[180px]"
                          onChange={(val) => selectedDeviceSerial.set(val)}
                        />
                        <ActionButton
                          testID="refresh-devices-btn"
                          label="刷新"
                          size="xs"
                          variant="outline"
                          onPress={() => void refreshDevices()}
                        />
                        <ActionButton
                          testID="connect-emulator-btn"
                          label={deviceConnecting() ? "连接中…" : "连接"}
                          size="xs"
                          variant="primary"
                          disabled={deviceConnecting()}
                          onPress={() => void connectSelectedDevice()}
                        />
                      </View>
                    </SettingRow>
                  </>
                }
              >
                <SettingRow
                  label="Windows 凭据"
                  subtitle={hasSavedCred() ? `已保存：${savedUser()}` : "未保存子会话账户密码"}
                  grouped
                  divider
                >
                  <View class="flex-row items-center gap-1.5">
                    <ActionButton label="修改凭据…" size="xs" variant="secondary" onPress={openCredsDialog} />
                    <If when={hasSavedCred()}>
                      <ActionButton label="清除" size="xs" variant="ghost" textClass="text-destructive" onPress={clearSavedCred} />
                    </If>
                  </View>
                </SettingRow>
                <SwitchRow
                  label="启动时自动连接子会话"
                  grouped
                  divider
                  checked={appSettings().autoConnectChild}
                  onChange={(v) => patchSettings({ autoConnectChild: v })}
                />
              </If>

              <If when={deviceStatusNote() !== ""}>
                <View class={`px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
                  <Text class="text-[11px] leading-[15px] text-muted-foreground">
                    {deviceStatusNote()}
                  </Text>
                </View>
              </If>
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "appearance"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">外观与语言</Text>
            <View class={GROUP_CARD_CLASS}>
              <SettingRow
                label="界面风格"
                subtitle="Win11 Fluent 原生毛玻璃 或 边狱巴士 · 梅菲斯托车窗专属布局"
                grouped
              >
                <SegmentedPills
                  testID="ui-theme-pills"
                  items={[
                    { value: "fluent", label: "Win11 Fluent" },
                    { value: "limbus", label: "边狱巴士" },
                  ]}
                  value={uiTheme()}
                  onChange={(v) => applyUiTheme(v as UiThemeId)}
                />
              </SettingRow>
              <If when={uiTheme() === "limbus"}>
                <SettingRow
                  label="车窗背景"
                  subtitle="切换巴士内景、后门长廊或纯暗铜底"
                  grouped
                  divider
                >
                  <SegmentedPills
                    testID="limbus-backdrop-pills"
                    items={LIMBUS_BACKDROP_OPTIONS.map((b) => ({ value: b.id, label: b.label.slice(0, 4) }))}
                    value={limbusBackdrop()}
                    onChange={(v) => setLimbusBackdrop(v as LimbusBackdropId)}
                  />
                </SettingRow>
                <SettingRow
                  label="首页展示看板"
                  subtitle={
                    dataMode() === "real"
                      ? `卡面按需缓存：${showcaseCacheStats().files} 个文件 · ${(showcaseCacheStats().bytes / (1024 * 1024)).toFixed(2)} MiB`
                      : "Mock 模式使用内置样例高清卡面与本地头像"
                  }
                  grouped
                  divider
                >
                  <View class="flex-row items-center gap-1.5">
                    <ActionButton
                      testID="settings-open-showcase-picker-btn"
                      label="更换看板…"
                      size="xs"
                      variant="secondary"
                      onPress={() => showcasePickerOpen.set(true)}
                    />
                    <If when={dataMode() === "real"}>
                      <ActionButton
                        label="清空缓存"
                        size="xs"
                        variant="ghost"
                        onPress={() => void clearShowcaseCacheAction(false)}
                      />
                    </If>
                  </View>
                </SettingRow>
              </If>
              <If when={uiTheme() !== "limbus"}>
                <SettingRow label="主题模式" subtitle="Win11 Fluent 浅色 / 深色双套 token" grouped divider>
                  <SegmentedPills
                    items={[
                      { value: "light", label: "浅色" },
                      { value: "dark", label: "深色" },
                      { value: "system", label: "跟随系统" },
                    ]}
                    value={colorSchemePref()}
                    onChange={(v) => applyColorScheme(v as ColorSchemePref)}
                  />
                </SettingRow>
              </If>
              <SettingRow label="界面语言" grouped divider>
                <SegmentedPills
                  items={[
                    { value: "zhCn", label: "简体中文" },
                    { value: "enUs", label: "English" },
                  ]}
                  value={appSettings().language}
                  onChange={(v) => patchSettings({ language: v as LanguagePref })}
                />
              </SettingRow>
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "hotkeys"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">全局热键</Text>
            <View class={GROUP_CARD_CLASS}>
              <SwitchRow
                label="启用全局热键"
                grouped
                checked={appSettings().hotkeysEnabled}
                onChange={(v) => patchSettings({ hotkeysEnabled: v })}
              />
              <SettingRow label="启动 / 停止热键" grouped divider controlWidth="w-[140px]">
                <FieldInput
                  value={appSettings().hotkeyToggle}
                  onChange={(v) => patchSettings({ hotkeyToggle: v })}
                />
              </SettingRow>
              <SettingRow label="暂停 / 继续热键" grouped divider controlWidth="w-[140px]">
                <FieldInput
                  value={appSettings().hotkeyPause}
                  onChange={(v) => patchSettings({ hotkeyPause: v })}
                />
              </SettingRow>
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "system"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">系统与防护</Text>
            <View class={GROUP_CARD_CLASS}>
              <SwitchRow
                label="内存占用保护"
                subtitle="电脑总内存超过 90% 时自动清理防崩溃"
                grouped
                checked={appSettings().memoryProtection}
                onChange={(v) => patchSettings({ memoryProtection: v })}
              />
              <SwitchRow
                label="最小化到托盘"
                grouped
                divider
                checked={appSettings().minimizeToTray}
                onChange={(v) => patchSettings({ minimizeToTray: v })}
              />
              <SwitchRow
                label="开机自动启动"
                grouped
                divider
                checked={appSettings().autostart}
                onChange={(v) => patchSettings({ autostart: v })}
              />
            </View>
          </SectionBlock>

          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">拟人化输入</Text>
            <View class={GROUP_CARD_CLASS}>
              <SwitchRow
                label="启用拟人化滑动与点击"
                subtitle="同时作用于 Windows 窗口输入与 MuMu 模拟器触摸；每次启动自动随机全新手部特征"
                grouped
                checked={appSettings().humanInputEnabled}
                onChange={(v) => setHumanInputEnabled(v)}
              />
              <SettingRow
                label="手速档位"
                subtitle={
                  appSettings().humanInputEnabled
                    ? "偏快档贴近熟练玩家手速，切换档位会同步调整下方外层截图/点击节流"
                    : "已关闭拟人化，当前按原始直线与固定节奏执行"
                }
                grouped
                divider
              >
                <SegmentedPills
                  items={[
                    { value: "fast", label: "偏快" },
                    { value: "balanced", label: "均衡" },
                    { value: "relaxed", label: "舒缓" },
                  ]}
                  value={appSettings().humanInputPreset}
                  onChange={(v) => setHumanInputPreset(v as HumanInputPreset)}
                />
              </SettingRow>
              <SettingRow
                label="当前手部画像"
                subtitle={`#${humanPersona().id} · 手速 ×${humanPersona().speedFactor.toFixed(2)} · 弧偏 ${humanPersona().arcBias >= 0 ? "+" : ""}${humanPersona().arcBias.toFixed(2)} · 按住 ${humanPersona().clickHoldMeanMs.toFixed(1)}ms · 微颤 ${humanPersona().tremorFreqHz.toFixed(1)}Hz · ${humanPersona().sampleHz}Hz`}
                grouped
                divider
              >
                <ActionButton
                  testID="reroll-human-persona-btn"
                  label="重新随机手部特征"
                  size="xs"
                  variant="secondary"
                  onPress={rerollHumanPersona}
                />
              </SettingRow>
            </View>
          </SectionBlock>

          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">操作节奏（类似 AALC）</Text>
            <View class={GROUP_CARD_CLASS}>
              <SettingRow
                label="截图间隔 (ms)"
                subtitle="偏快档默认 200ms（均衡 280 / 舒缓 380）；任务启动时自动生效"
                grouped
              >
                <View class="w-[116px]">
                  <CompactNumberInput
                    testID="setting-screenshot-interval-ms"
                    accessibilityLabel="截图间隔 (ms)"
                    value={String(appSettings().screenshotIntervalMs)}
                    min={50}
                    max={5000}
                    step={20}
                    onChange={(v) => {
                      const n = Number.parseInt(v, 10);
                      if (Number.isFinite(n)) setInputTimings({ screenshotIntervalMs: n });
                    }}
                  />
                </View>
              </SettingRow>
              <SettingRow
                label="点击间隔 (ms)"
                subtitle="偏快档默认 90ms（均衡 150 / 舒缓 240）；叠加拟人化移动与按住后约 0.18–0.24s/次"
                grouped
                divider
              >
                <View class="w-[116px]">
                  <CompactNumberInput
                    testID="setting-mouse-action-interval-ms"
                    accessibilityLabel="点击间隔 (ms)"
                    value={String(appSettings().mouseActionIntervalMs)}
                    min={0}
                    max={5000}
                    step={20}
                    onChange={(v) => {
                      const n = Number.parseInt(v, 10);
                      if (Number.isFinite(n)) setInputTimings({ mouseActionIntervalMs: n });
                    }}
                  />
                </View>
              </SettingRow>
              <SettingRow
                label="鼠标按下时长 (ms)"
                subtitle="留空则跟随手部画像（PC 54–78ms / 下限 50ms；触控端保底 70ms 防漏点）"
                grouped
                divider
              >
                <View class="w-[116px]">
                  <CompactNumberInput
                    testID="setting-mouse-down-duration-ms"
                    accessibilityLabel="鼠标按下时长 (ms)"
                    value={appSettings().mouseDownDurationMs === null ? "" : String(appSettings().mouseDownDurationMs)}
                    min={50}
                    max={250}
                    step={10}
                    placeholder="跟随画像"
                    onChange={(v) => {
                      const trimmed = v.trim();
                      if (!trimmed) {
                        setInputTimings({ mouseDownDurationMs: null });
                        return;
                      }
                      const n = Number.parseInt(trimmed, 10);
                      if (Number.isFinite(n)) setInputTimings({ mouseDownDurationMs: n });
                    }}
                  />
                </View>
              </SettingRow>
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "experimental"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">实验性功能</Text>
            <View class={GROUP_CARD_CLASS}>
              <SwitchRow
                label="运行时阻止休眠"
                subtitle="任务执行期间阻止系统与显示器进入休眠"
                grouped
                checked={appSettings().keepScreenAwake}
                onChange={(v) => patchSettings({ keepScreenAwake: v })}
              />
              <SwitchRow
                label="显示器 HDR 检测提示"
                grouped
                divider
                checked={appSettings().hdrWarning}
                onChange={(v) => patchSettings({ hdrWarning: v })}
              />
              <SwitchRow
                label="模板高斯模糊"
                subtitle="子会话无 H.264 压缩噪点，默认关闭"
                grouped
                divider
                checked={appSettings().templateBlur}
                onChange={(v) => patchSettings({ templateBlur: v })}
              />
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "updates"}>
          <UpdateSettings />
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">更新源配置</Text>
            <View class={GROUP_CARD_CLASS}>
              <SwitchRow
                label="参与预览版渠道"
                grouped
                checked={appSettings().previewChannel}
                onChange={(v) => patchSettings({ previewChannel: v })}
              />
              <SettingRow label="更新源" grouped divider>
                <SegmentedPills
                  items={[
                    { value: "github", label: "GitHub" },
                    { value: "mirrorc", label: "Mirror 酱" },
                  ]}
                  value={appSettings().updateSource}
                  onChange={(v) => patchSettings({ updateSource: v as "github" | "mirrorc" })}
                />
              </SettingRow>
              <SettingRow label="Mirror 酱 CDK" grouped divider controlWidth="w-[180px]">
                <FieldInput
                  masked
                  value={appSettings().mirrorCdk}
                  placeholder="可选"
                  onChange={(v) => patchSettings({ mirrorCdk: v })}
                />
              </SettingRow>
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "notify"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">任务通知</Text>
            <View class={GROUP_CARD_CLASS}>
              <SwitchRow
                label="启用飞书通知"
                subtitle="对接 framework 已有飞书通知模块"
                grouped
                checked={appSettings().feishuEnabled}
                onChange={(v) => patchSettings({ feishuEnabled: v })}
              />
              <SettingRow label="飞书 Webhook" grouped divider controlWidth="w-[220px]">
                <FieldInput
                  value={appSettings().feishuWebhook}
                  placeholder="https://open.feishu.cn/..."
                  onChange={(v) => patchSettings({ feishuWebhook: v })}
                />
              </SettingRow>
              <SettingRow label="WxPusher SPT" grouped divider controlWidth="w-[220px]">
                <FieldInput
                  masked
                  value={appSettings().wxpusherSpt}
                  placeholder="SPT_..."
                  onChange={(v) => patchSettings({ wxpusherSpt: v })}
                />
              </SettingRow>
              <View class={`px-3.5 py-2.5 flex-row justify-end ${ROW_DIVIDER_CLASS}`}>
                <ActionButton
                  label="发送测试通知"
                  size="xs"
                  variant="secondary"
                  onPress={() => pushToast("测试通知已发送（Mock）", "ok")}
                />
              </View>
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "about"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">关于与帮助</Text>
            <View class={`${GROUP_CARD_CLASS} p-4 gap-2`}>
              <View class="flex-row items-center gap-2.5">
                <Image
                  src={appIcon}
                  class="w-[36px] h-[36px] shrink-0"
                  style={{ objectFit: "contain" }}
                  fadeDuration={0}
                />
                <View class="gap-0.5">
                  <Text class="text-[15px] font-semibold text-foreground">Neo Limbus v1.0.0</Text>
                  <Text class="text-[11px] text-muted-foreground">Windows 子会话自动化控制台</Text>
                </View>
              </View>
              <Text class="text-[12px] leading-[18px] text-muted-foreground">
                基于 Win11 Fluent（neo-fgo 布局体系）与 AALC 功能架构重构的《边狱巴士》Windows 子会话自动化控制台。
              </Text>
              <Text class="text-[12px] leading-[18px] text-muted-foreground">
                当前界面运行于 Mock 模式，后端逻辑与子会话远程窗口暂未改动；后续可直接将 store.ts 的方法替换为后端 REST/WS 与 neo-limbus.preview。
              </Text>
            </View>
          </SectionBlock>
        </If>
      </Scroll>
    </View>
  );
}
