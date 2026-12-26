import { Scroll, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import {
  applyColorScheme,
  appSettings,
  clearSavedCred,
  colorSchemePref,
  dataMode,
  hasSavedCred,
  humanPersona,
  openCredsDialog,
  patchSettings,
  pushToast,
  rerollHumanPersona,
  savedUser,
  setDataMode,
  setHumanInputEnabled,
  setHumanInputPreset,
} from "../store";
import type { ColorSchemePref, DataMode, HumanInputPreset, LanguagePref } from "../types";
import {
  ActionButton,
  FieldInput,
  GROUP_CARD_CLASS,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  SegmentedPills,
  SettingRow,
  SwitchRow,
} from "./ui";

const SECTIONS = [
  { id: "session", label: "子会话与凭据" },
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
      <View class="w-[144px] shrink-0 px-2 py-2.5 border-r border-black/[0.06] dark:border-white/[0.08] gap-0.5">
        <Text class="px-2 pb-1 text-[11px] text-muted-foreground">快速导航</Text>
        <Each of={[...SECTIONS]} key={(s) => s.id}>
          {(sec) => {
            const selected = () => activeSection() === sec().id;
            return (
              <Button
                accessibilityLabel={sec().label}
                selected={selected()}
                onPress={() => activeSection.set(sec().id)}
                class={`w-full min-h-[28px] px-2 py-0.5 rounded-[6px] items-start justify-center ${
                  selected()
                    ? "bg-[#0067C0]/[0.12] dark:bg-[#3B82F6]/[0.2]"
                    : "hover:bg-black/[0.04] dark:hover:bg-white/[0.05]"
                }`}
              >
                <Text
                  class={`text-[12px] leading-[16px] ${
                    selected() ? "font-semibold text-[#005A9E] dark:text-[#93C5FD]" : "text-foreground"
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
            <Text class="text-[14px] font-semibold text-foreground">子会话与凭据</Text>
            <View class={GROUP_CARD_CLASS}>
              <SettingRow
                label="运行模式"
                subtitle="当前先在 Mock 模式下完善界面；切到真实桥接后会驱动 neo-limbus.preview"
                grouped
              >
                <SegmentedPills
                  items={[
                    { value: "mock", label: "Mock 演示" },
                    { value: "real", label: "真实子会话" },
                  ]}
                  value={dataMode()}
                  onChange={(v) => setDataMode(v as DataMode)}
                />
              </SettingRow>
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
            </View>
          </SectionBlock>
        </If>

        <If when={activeSection() === "appearance"}>
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">外观与语言</Text>
            <View class={GROUP_CARD_CLASS}>
              <SettingRow label="主题模式" subtitle="Win11 Fluent 浅色 / 深色双套 token" grouped>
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
                    ? "偏快档贴近熟练玩家手速，兼顾效率与自然轨迹"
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
          <SectionBlock>
            <Text class="text-[14px] font-semibold text-foreground">更新与源配置</Text>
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
              <View class={`px-3.5 py-2.5 flex-row justify-end ${ROW_DIVIDER_CLASS}`}>
                <ActionButton
                  label="检查更新"
                  size="xs"
                  variant="secondary"
                  onPress={() => pushToast("当前已是最新版本（Mock）", "ok")}
                />
              </View>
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
              <Text class="text-[15px] font-semibold text-foreground">Neo Limbus v1.0.0</Text>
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
