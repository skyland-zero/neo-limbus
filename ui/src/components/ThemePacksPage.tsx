import { Scroll, Text, View } from "nsh";
import { Slider } from "nsh/base";
import {
  hardMirrorCycle,
  packSortByWeight,
  resetThemePackWeights,
  setAllThemePacksEnabled,
  setThemePackWeight,
  themePacks,
  toggleThemePack,
} from "../store";
import {
  ActionButton,
  GROUP_CARD_CLASS,
  MiniSwitch,
  ROW_DIVIDER_CLASS,
  StatusBadge,
} from "./ui";

export function ThemePacksPage() {
  const ordered = () => {
    const list = themePacks().slice();
    if (packSortByWeight()) {
      list.sort((a, b) => b.weight - a.weight || a.name.localeCompare(b.name));
    }
    return list;
  };
  const totalWeight = () =>
    themePacks()
      .filter((p) => p.enabled)
      .reduce((sum, p) => sum + p.weight, 0);

  return (
    <View class="flex-1 min-h-0 flex-col">
      <View class="px-3.5 py-2 bg-white/25 dark:bg-white/[0.02] border-b border-black/[0.06] dark:border-white/[0.08] flex-row flex-wrap items-center justify-between gap-2 shrink-0">
        <View class="flex-row items-center gap-2">
          <Text class="text-[12px] text-muted-foreground">总权重</Text>
          <StatusBadge text={String(totalWeight())} tone="info" />
        </View>
        <View class="flex-row flex-wrap items-center gap-1.5">
          <ActionButton
            label="按权重排序"
            size="xs"
            variant={packSortByWeight() ? "secondary" : "outline"}
            selected={packSortByWeight()}
            onPress={() => packSortByWeight.update((v) => !v)}
          />
          <ActionButton
            label="全部启用"
            size="xs"
            variant="outline"
            onPress={() => setAllThemePacksEnabled(true)}
          />
          <ActionButton
            label="全部停用"
            size="xs"
            variant="outline"
            onPress={() => setAllThemePacksEnabled(false)}
          />
          <ActionButton
            label="恢复默认"
            size="xs"
            variant="ghost"
            onPress={resetThemePackWeights}
          />
        </View>
      </View>

      <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3 pb-6">
        <If when={hardMirrorCycle()}>
          <View class="px-3 py-2 rounded-[7px] bg-[#FEF3C7] dark:bg-[#3A2B12] border border-[#F59E0B]/30">
            <Text class="text-[12px] leading-[16px] text-[#9A5B13] dark:text-[#FCD34D]">
              困难镜牢周期进行中：建议优先保留高阶主题包并提高其权重。
            </Text>
          </View>
        </If>

        <View class={GROUP_CARD_CLASS}>
          <Each of={ordered()} key={(p) => p.id}>
            {(pack, idx) => (
              <View
                class={`flex-row flex-wrap items-center gap-3 px-3.5 py-2.5 ${
                  idx() > 0 ? ROW_DIVIDER_CLASS : ""
                } ${pack().enabled ? "" : "opacity-55"}`}
              >
                <MiniSwitch
                  label={`启用 ${pack().name}`}
                  checked={pack().enabled}
                  onChange={() => toggleThemePack(pack().id)}
                />
                <View class="w-[172px] flex-row items-center gap-2">
                  <Text class="text-[13px] font-medium text-foreground" style={{ numberOfLines: 1 }}>
                    {pack().name}
                  </Text>
                  <StatusBadge
                    text={pack().tier}
                    tone={pack().tier === "T4" ? "warn" : "neutral"}
                    textClass="text-[10px] leading-[14px]"
                  />
                </View>
                <View class="flex-1 min-w-[140px] flex-row items-center gap-2.5">
                  <Text class="text-[11px] text-muted-foreground shrink-0">权重</Text>
                  <Slider
                    value={pack().weight}
                    min={0}
                    max={10}
                    step={1}
                    disabled={!pack().enabled}
                    accessibilityLabel={`${pack().name} 权重`}
                    class="flex-1 h-6 justify-center"
                    trackClass="h-1.5 rounded-full bg-black/[0.08] dark:bg-white/[0.12]"
                    rangeClass="h-full rounded-full bg-primary"
                    thumbClass="size-4 rounded-full bg-white border border-black/15 shadow-sm"
                    onChange={(e) => {
                      if (typeof e.value === "number") setThemePackWeight(pack().id, e.value);
                    }}
                  />
                  <Text
                    class="w-6 text-right text-[12px] font-semibold text-foreground shrink-0"
                    style={{ fontVariant: ["tabular-nums"] }}
                  >
                    {String(pack().weight)}
                  </Text>
                </View>
              </View>
            )}
          </Each>
        </View>
      </Scroll>
    </View>
  );
}
