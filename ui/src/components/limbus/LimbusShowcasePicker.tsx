import { Image, Picker, Scroll, signal, Text, View, windowSize } from "nsh";
import { Button } from "nsh/base";
import {
  CATALOG_EGOS,
  CATALOG_IDENTITIES,
  CATALOG_SINNERS,
  egoImageUrl,
  egoRankIconUrl,
  formatEgoName,
  formatIdentityTitle,
  getEgo,
  getIdentity,
  identityImageUrl,
  rarityIconUrl,
  sinnerIconUrl,
} from "../../catalog";
import {
  isShowcaseFavorite,
  limbusBackdrop,
  pushToast,
  resolvedShowcase,
  resolveShowcaseArtUrl,
  setLimbusBackdrop,
  setShowcaseCustomImage,
  setShowcaseDim,
  setShowcaseFocus,
  setShowcaseMode,
  setShowcaseSelection,
  showcaseDim,
  showcaseFavorites,
  showcaseFocus,
  showcaseMode,
  showcasePickerOpen,
  toggleShowcaseFavorite,
} from "../../store";
import {
  LIMBUS_BACKDROP_OPTIONS,
  LIMBUS_FOCUS_POSITION,
  type LimbusBackdropId,
  type ShowcaseDim,
  type ShowcaseFocus,
  type ShowcaseMode,
  type ShowcaseVariant,
} from "../../themes/limbus";
import { ActionButton, CenteredDialog, FieldInput, SafeImage, SegmentedPills } from "../ui";

const MODE_ITEMS: readonly { value: ShowcaseMode; label: string }[] = [
  { value: "leader", label: "领队" },
  { value: "fixed", label: "自选" },
  { value: "favorites", label: "轮播" },
];

const FOCUS_ITEMS: readonly { value: ShowcaseFocus; label: string }[] = [
  { value: "left", label: "偏左" },
  { value: "center", label: "居中" },
  { value: "right", label: "偏右" },
];

const DIM_ITEMS: readonly { value: ShowcaseDim; label: string }[] = [
  { value: "light", label: "轻" },
  { value: "medium", label: "中" },
  { value: "heavy", label: "重" },
];

export function LimbusShowcasePicker() {
  const cur = () => resolvedShowcase();
  const pickerKind = signal<"identity" | "ego">("identity");
  const filterSinner = signal<number>(0); // 0 = all
  const query = signal("");
  const draftId = signal<string>(cur().kind === "custom" ? "10415" : cur().id);
  const draftVariant = signal<ShowcaseVariant>(
    cur().kind === "identity" ? cur().variant : cur().kind === "ego" ? "cg" : "gacksung",
  );
  const previewFailed = signal(false);

  const filteredIdentities = () => {
    const sid = filterSinner();
    const q = query().trim().toLowerCase();
    return CATALOG_IDENTITIES.filter((e) => {
      if (sid > 0 && e.sinnerId !== sid) return false;
      if (!q) return true;
      return (
        e.titleZh.toLowerCase().includes(q) ||
        e.nameZh.toLowerCase().includes(q) ||
        e.nameEn.toLowerCase().includes(q) ||
        e.id.includes(q)
      );
    }).sort((a, b) => b.rarity - a.rarity || a.sinnerId - b.sinnerId || b.idMod - a.idMod);
  };

  const filteredEgos = () => {
    const sid = filterSinner();
    const q = query().trim().toLowerCase();
    return CATALOG_EGOS.filter((e) => {
      if (sid > 0 && e.sinnerId !== sid) return false;
      if (!q) return true;
      return (
        e.nameZh.toLowerCase().includes(q) ||
        e.nameEn.toLowerCase().includes(q) ||
        e.rank.toLowerCase().includes(q) ||
        e.id.includes(q)
      );
    });
  };

  const selectedEntry = () => {
    if (pickerKind() === "ego") return getEgo(draftId()) ?? CATALOG_EGOS[0];
    return getIdentity(draftId()) ?? CATALOG_IDENTITIES.find((x) => x.id === "10415") ?? CATALOG_IDENTITIES[0];
  };

  const isSelectedBase = () => {
    if (pickerKind() !== "identity") return false;
    const e = getIdentity(draftId());
    return Boolean(e && e.rarity <= 1 && e.idMod === 1);
  };

  const effectiveVariant = (): ShowcaseVariant => {
    if (pickerKind() === "ego") return "cg";
    if (isSelectedBase()) return "normal";
    return draftVariant() === "normal" ? "normal" : "gacksung";
  };

  const previewSrc = () => {
    if (previewFailed()) {
      return pickerKind() === "ego" ? egoImageUrl(draftId()) : identityImageUrl(draftId());
    }
    return resolveShowcaseArtUrl(pickerKind(), draftId(), effectiveVariant());
  };

  const applySelection = () => {
    setShowcaseSelection(pickerKind(), draftId(), effectiveVariant(), "fixed");
    showcasePickerOpen.set(false);
    pushToast("已更新首页看板展示", "ok");
  };

  const importLocalSkin = async () => {
    try {
      const picked = await Picker.pickImages({ maxDimension: 1920 });
      if (!picked || picked.length === 0) return;
      const item = picked[0]!;
      const url = URL.createObjectURL(item.file);
      setShowcaseCustomImage(url, item.file.name || "本地皮肤图片");
      showcasePickerOpen.set(false);
      pushToast(`已加载本地皮肤：${item.file.name || "自定义图片"}`, "ok");
    } catch (err) {
      pushToast(`选择图片失败：${err instanceof Error ? err.message : String(err)}`, "warn");
    }
  };

  const winW = () => windowSize().width || 680;
  const winH = () => windowSize().height || 476;
  const dlgW = () => Math.min(820, Math.max(460, Math.round(winW() * 0.92)));
  const dlgH = () => Math.min(580, Math.max(320, Math.round(winH() * 0.88)));
  const rightW = () => Math.min(290, Math.max(204, Math.round((dlgW() - 24 - 10) * 0.40)));
  const cols = () => (dlgW() >= 740 ? 4 : 3);
  const leftInnerW = () => Math.max(180, dlgW() - 24 - 10 - rightW() - 16);
  const cardW = () => Math.max(76, Math.floor((leftInnerW() - (cols() - 1) * 6) / cols()));
  const previewImgW = () => Math.max(160, rightW() - 16);
  const previewImgH = () => Math.round((previewImgW() * 9) / 16);

  return (
    <CenteredDialog
      testID="showcase-picker-dialog"
      open={showcasePickerOpen()}
      accessibilityLabel="更换首页看板"
      onOpenChange={(e) => {
        if (!e.open) showcasePickerOpen.set(false);
      }}
      style={{ width: dlgW(), height: dlgH() }}
    >
      <View
        class="p-3 gap-2 bg-[#342B26] text-[#F0EAE1] flex-col min-h-0"
        style={{ width: dlgW(), height: dlgH() }}
      >
        {/* Header */}
        <View class="flex-row items-center justify-between pb-1 shrink-0">
          <View class="flex-row items-center gap-2 min-w-0">
            <View class="w-[3px] h-[16px] bg-[#C93832] shrink-0" />
            <Text class="text-[15px] leading-[20px] font-bold text-[#F0EAE0] shrink-0">更换首页看板</Text>
            <Text class="text-[10px] leading-[12px] text-[#D89C98]" style={{ letterSpacing: 1.0, numberOfLines: 1 }}>
              SHOWCASE TERMINAL
            </Text>
          </View>
          <Button
            testID="showcase-picker-close-btn"
            accessibilityLabel="关闭看板窗口"
            onPress={() => showcasePickerOpen.set(false)}
            class="px-2 py-0.5 rounded-[2px] border border-transparent hover:bg-[#4B3F37] shrink-0"
          >
            <Text class="text-[13px] text-[#C7BCB0]">✕</Text>
          </Button>
        </View>

        {/* Mode + Kind + Search */}
        <View class="flex-row flex-wrap items-center justify-between gap-2 shrink-0">
          <View class="flex-row items-center gap-2">
            <SegmentedPills
              testID="showcase-mode-pills"
              items={MODE_ITEMS}
              value={showcaseMode()}
              onChange={(v) => setShowcaseMode(v as ShowcaseMode)}
            />
            <SegmentedPills
              testID="showcase-kind-pills"
              items={[
                { value: "identity", label: "人格" },
                { value: "ego", label: "E.G.O CG" },
              ]}
              value={pickerKind()}
              onChange={(v) => {
                const next = v as "identity" | "ego";
                pickerKind.set(next);
                previewFailed.set(false);
                if (next === "ego" && CATALOG_EGOS.length > 0 && !getEgo(draftId())) {
                  draftId.set(CATALOG_EGOS[0]!.id);
                } else if (next === "identity" && !getIdentity(draftId())) {
                  draftId.set("10415");
                }
              }}
            />
          </View>
          <View class="w-[156px] shrink-0">
            <FieldInput
              testID="showcase-search-input"
              accessibilityLabel="搜索人格或 E.G.O"
              value={query()}
              placeholder="搜索名称 / 编号…"
              onChange={(v) => query.set(v)}
            />
          </View>
        </View>

        {/* 12 sinner avatar strip */}
        <Scroll horizontal scrollbar={false} class="shrink-0" contentClass="flex-row items-center gap-1 py-0.5">
          <Button
            accessibilityLabel="全部罪人"
            onPress={() => filterSinner.set(0)}
            class={`h-[28px] px-2 rounded-[2px] items-center justify-center shrink-0 ${
              filterSinner() === 0
                ? "bg-[#5A2D29] text-[#F7F1E8]"
                : "bg-[#433730] hover:bg-[#52453D]"
            }`}
          >
            <Text class={`text-[11px] font-medium ${filterSinner() === 0 ? "text-[#F7F1E8]" : "text-[#DDD4C8]"}`}>
              全部
            </Text>
          </Button>
          <Each of={CATALOG_SINNERS} key={(s) => s.id}>
            {(sinner) => {
              const active = () => filterSinner() === sinner().id;
              return (
                <Button
                  accessibilityLabel={sinner().nameZh}
                  onPress={() => filterSinner.set(sinner().id)}
                  class={`w-[28px] h-[28px] rounded-[2px] overflow-hidden shrink-0 ${
                    active() ? "border border-[#CF3E37] bg-[#5A2D29]" : "bg-[#433730] opacity-80 hover:opacity-100"
                  }`}
                >
                  <SafeImage
                    src={sinnerIconUrl(sinner().id)}
                    label={sinner().nameZh}
                    class="w-full h-full bg-[#433730]"
                    objectFit="contain"
                    hideFallback
                  />
                </Button>
              );
            }}
          </Each>
        </Scroll>

        {/* Main split: 1:1 thumbnail grid + 16:9 live preview */}
        <View class="flex-1 min-h-0 flex-row gap-2.5">
          <Scroll
            class="flex-1 min-w-0 min-h-0 rounded-[2px] bg-[#29211D]"
            contentClass="p-2 flex-row flex-wrap gap-1.5 pb-2"
          >
            <If
              when={pickerKind() === "identity"}
              else={
                <Each of={filteredEgos()} key={(e) => e.id}>
                  {(ego) => {
                    const active = () => draftId() === ego().id;
                    const fav = () => isShowcaseFavorite("ego", ego().id, "cg");
                    return (
                      <Button
                        accessibilityLabel={formatEgoName(ego())}
                        onPress={() => {
                          draftId.set(ego().id);
                          previewFailed.set(false);
                        }}
                        class={`relative rounded-[2px] overflow-hidden shrink-0 ${
                          active() ? "border border-[#CF3E37] bg-[#5A2D29]" : "bg-[#3D332D] hover:bg-[#4B3F37]"
                        }`}
                        style={{ width: cardW() }}
                      >
                        <View class="w-full overflow-hidden" style={{ height: cardW() }}>
                          <SafeImage src={egoImageUrl(ego().id)} label={ego().nameZh} class="w-full h-full" />
                        </View>
                        <View class="px-1 py-1 flex-row items-center gap-1 min-h-[20px]">
                          <Image src={egoRankIconUrl(ego().rank)} class="w-[12px] h-[12px] shrink-0" fadeDuration={0} />
                          <Text class="text-[10px] leading-[13px] text-[#E8E2D8] flex-1" style={{ numberOfLines: 1 }}>
                            {formatEgoName(ego())}
                          </Text>
                        </View>
                        <If when={fav()}>
                          <Text class="absolute top-0.5 right-1 text-[10px] text-[#E8B84B]">★</Text>
                        </If>
                      </Button>
                    );
                  }}
                </Each>
              }
            >
              <Each of={filteredIdentities()} key={(e) => e.id}>
                {(entry) => {
                  const active = () => draftId() === entry().id;
                  const fav = () =>
                    isShowcaseFavorite("identity", entry().id, "gacksung") ||
                    isShowcaseFavorite("identity", entry().id, "normal");
                  return (
                    <Button
                      testID={`showcase-id-card-${entry().id}`}
                      accessibilityLabel={`${entry().nameZh} ${formatIdentityTitle(entry())}`}
                      onPress={() => {
                        draftId.set(entry().id);
                        previewFailed.set(false);
                      }}
                      class={`relative rounded-[2px] overflow-hidden shrink-0 ${
                        active() ? "border border-[#CF3E37] bg-[#5A2D29]" : "bg-[#3D332D] hover:bg-[#4B3F37]"
                      }`}
                      style={{ width: cardW() }}
                    >
                      <View class="w-full overflow-hidden" style={{ height: cardW() }}>
                        <SafeImage
                          src={identityImageUrl(entry().id)}
                          label={entry().nameZh}
                          class="w-full h-full"
                        />
                      </View>
                      <View class="px-1 py-1 flex-row items-center gap-1 min-h-[20px]">
                        <Image src={rarityIconUrl(entry().rarity)} class="w-[18px] h-[10px] shrink-0" style={{ objectFit: "contain" }} fadeDuration={0} />
                        <Text class="text-[10px] leading-[13px] text-[#E8E2D8] flex-1" style={{ numberOfLines: 1 }}>
                          {formatIdentityTitle(entry())}
                        </Text>
                      </View>
                      <If when={fav()}>
                        <Text class="absolute top-0.5 right-1 text-[10px] text-[#E8B84B]">★</Text>
                      </If>
                    </Button>
                  );
                }}
              </Each>
            </If>
          </Scroll>

          {/* Right 16:9 Preview + Scrollable Display Controls */}
          <View
            class="shrink-0 rounded-[2px] bg-[#3D332D] p-2 gap-2 overflow-hidden flex-col min-h-0"
            style={{ width: rightW() }}
          >
            <View
              class="relative w-full rounded-[2px] overflow-hidden bg-[#2B2420] shrink-0"
              style={{ height: previewImgH() }}
            >
              <Image
                src={previewSrc()}
                class="w-full h-full"
                style={{
                  objectFit: "cover",
                  objectPosition: LIMBUS_FOCUS_POSITION[showcaseFocus()],
                }}
                fadeDuration={0}
                onError={() => previewFailed.set(true)}
              />
              <Button
                accessibilityLabel="收藏或取消收藏此看板"
                onPress={() => toggleShowcaseFavorite(pickerKind(), draftId(), effectiveVariant())}
                class="absolute top-1.5 right-1.5 h-[22px] px-1.5 rounded-[2px] bg-[#2B2420]/86 items-center justify-center"
              >
                <Text
                  class={`text-[11px] leading-[14px] ${
                    isShowcaseFavorite(pickerKind(), draftId(), effectiveVariant())
                      ? "text-[#E8B84B]"
                      : "text-[#C7BCB0]"
                  }`}
                >
                  {isShowcaseFavorite(pickerKind(), draftId(), effectiveVariant()) ? "★ 已收藏" : "☆ 收藏"}
                </Text>
              </Button>
            </View>

            <Scroll class="flex-1 min-h-0" scrollbar={false} contentClass="gap-1.5 pb-1">
              <View class="gap-0.5">
                <Text class="text-[12px] leading-[16px] font-semibold text-[#F0EAE0]" style={{ numberOfLines: 1 }}>
                  {pickerKind() === "ego"
                    ? formatEgoName(selectedEntry() as ReturnType<typeof getEgo>)
                    : formatIdentityTitle(selectedEntry() as ReturnType<typeof getIdentity>)}
                </Text>
                <Text class="text-[10.5px] leading-[14px] text-[#C7BCB0]">
                  {pickerKind() === "identity"
                    ? isSelectedBase()
                      ? "初始 0 星人格（仅初始卡面）"
                      : `收藏轮播池：${showcaseFavorites().length} 张 · 实时模式按需缓存`
                    : "E.G.O 觉醒 CG · 实时模式按需缓存"}
                </Text>
              </View>

              <If when={pickerKind() === "identity"}>
                <View class="flex-row items-center justify-between gap-2">
                  <Text class="text-[11px] text-[#C7BCB0]">卡面阶段</Text>
                  <SegmentedPills
                    testID="showcase-variant-pills"
                    items={[
                      { value: "normal", label: "同步前" },
                      { value: "gacksung", label: "同步后" },
                    ]}
                    value={effectiveVariant()}
                    disabled={isSelectedBase()}
                    onChange={(v) => {
                      draftVariant.set(v as ShowcaseVariant);
                      previewFailed.set(false);
                    }}
                  />
                </View>
              </If>

              <View class="flex-row items-center justify-between gap-2">
                <Text class="text-[11px] text-[#C7BCB0]">焦距位置</Text>
                <SegmentedPills
                  items={FOCUS_ITEMS}
                  value={showcaseFocus()}
                  onChange={(v) => setShowcaseFocus(v as ShowcaseFocus)}
                />
              </View>

              <View class="flex-row items-center justify-between gap-2">
                <Text class="text-[11px] text-[#C7BCB0]">暗角压暗</Text>
                <SegmentedPills
                  items={DIM_ITEMS}
                  value={showcaseDim()}
                  onChange={(v) => setShowcaseDim(v as ShowcaseDim)}
                />
              </View>

              <View class="flex-row items-center justify-between gap-2">
                <Text class="text-[11px] text-[#C7BCB0]">车厢背景</Text>
                <SegmentedPills
                  items={LIMBUS_BACKDROP_OPTIONS.map((b) => ({
                    value: b.id,
                    label: b.id === "mephi" ? "车厢" : b.id === "backdoor" ? "长廊" : "铁灰",
                  }))}
                  value={limbusBackdrop()}
                  onChange={(v) => setLimbusBackdrop(v as LimbusBackdropId)}
                />
              </View>
            </Scroll>
          </View>
        </View>

        {/* Footer */}
        <View class="flex-row items-center justify-between gap-2 pt-1 shrink-0">
          <ActionButton
            testID="showcase-import-custom-btn"
            label="导入本地皮肤图片…"
            size="sm"
            variant="outline"
            onPress={() => void importLocalSkin()}
          />
          <View class="flex-row items-center gap-2">
            <ActionButton
              label="取消"
              size="sm"
              variant="ghost"
              onPress={() => showcasePickerOpen.set(false)}
            />
            <ActionButton
              testID="showcase-apply-btn"
              label="设为首页看板"
              size="sm"
              variant="primary"
              onPress={applySelection}
            />
          </View>
        </View>
      </View>
    </CenteredDialog>
  );
}
