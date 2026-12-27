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
  clearShowcaseFavorites,
  cycleShowcaseFavorite,
  isShowcaseFavorite,
  limbusBackdrop,
  moveShowcaseFavorite,
  pushToast,
  removeShowcaseFavoriteAt,
  resolvedShowcase,
  resolveShowcaseArtUrl,
  selectShowcaseFavoriteAt,
  setLimbusBackdrop,
  setShowcaseCustomImage,
  setShowcaseDim,
  setShowcaseFocus,
  setShowcaseMode,
  setShowcaseRotateIntervalSec,
  setShowcaseRotateOrder,
  setShowcaseSelection,
  showcaseDim,
  showcaseFavoriteIdx,
  showcaseFavorites,
  showcaseFocus,
  showcaseMode,
  showcasePickerOpen,
  showcaseRotateIntervalSec,
  showcaseRotateOrder,
  toggleShowcaseFavorite,
} from "../../store";
import {
  LIMBUS_BACKDROP_OPTIONS,
  LIMBUS_FOCUS_POSITION,
  SHOWCASE_INTERVAL_OPTIONS,
  type LimbusBackdropId,
  type ShowcaseDim,
  type ShowcaseFocus,
  type ShowcaseMode,
  type ShowcaseRotateOrder,
  type ShowcaseVariant,
} from "../../themes/limbus";
import { ActionButton, CenteredDialog, FieldInput, SafeImage, SegmentedPills, SelectBox } from "../ui";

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

const ROTATE_ORDER_ITEMS: readonly { value: ShowcaseRotateOrder; label: string }[] = [
  { value: "sequential", label: "顺序" },
  { value: "random", label: "随机" },
];

const INTERVAL_SELECT_ITEMS = SHOWCASE_INTERVAL_OPTIONS.map((o) => ({
  value: o.value,
  title: o.label,
}));

export function LimbusShowcasePicker() {
  const cur = () => resolvedShowcase();
  const pickerTab = signal<"identity" | "ego" | "pool">("identity");
  const pickerKind = (): "identity" | "ego" => {
    const tab = pickerTab();
    if (tab === "ego") return "ego";
    if (tab === "pool") {
      const fav = showcaseFavorites()[showcaseFavoriteIdx() % Math.max(1, showcaseFavorites().length)];
      if (fav) return fav.kind;
    }
    return "identity";
  };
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
    if (pickerTab() === "pool") {
      if (showcaseFavorites().length === 0) {
        pushToast("请先在「人格」或「E.G.O CG」中加入至少 1 张看板", "warn");
        return;
      }
      setShowcaseMode("favorites");
      showcasePickerOpen.set(false);
      pushToast(`已启用看板轮播（共 ${showcaseFavorites().length} 张）`, "ok");
      return;
    }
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
              onChange={(v) => {
                const next = v as ShowcaseMode;
                setShowcaseMode(next);
                if (next === "favorites") {
                  pickerTab.set("pool");
                }
              }}
            />
            <SegmentedPills
              testID="showcase-kind-pills"
              items={[
                { value: "identity", label: "人格" },
                { value: "ego", label: "E.G.O CG" },
                { value: "pool", label: `轮播池 (${showcaseFavorites().length})` },
              ]}
              value={pickerTab()}
              onChange={(v) => {
                const next = v as "identity" | "ego" | "pool";
                pickerTab.set(next);
                previewFailed.set(false);
                if (next === "ego" && CATALOG_EGOS.length > 0 && !getEgo(draftId())) {
                  draftId.set(CATALOG_EGOS[0]!.id);
                } else if (next === "identity" && !getIdentity(draftId())) {
                  draftId.set("10415");
                } else if (next === "pool") {
                  const fav = showcaseFavorites()[showcaseFavoriteIdx() % Math.max(1, showcaseFavorites().length)];
                  if (fav) {
                    draftId.set(fav.id);
                    draftVariant.set(fav.variant);
                  }
                }
              }}
            />
          </View>
          <If when={pickerTab() !== "pool"}>
            <View class="w-[156px] shrink-0">
              <FieldInput
                testID="showcase-search-input"
                accessibilityLabel="搜索人格或 E.G.O"
                value={query()}
                placeholder="搜索名称 / 编号…"
                onChange={(v) => query.set(v)}
              />
            </View>
          </If>
        </View>

        {/* 12 sinner avatar strip (hidden when managing rotation pool) */}
        <If when={pickerTab() !== "pool"}>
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
        </If>

        {/* Main split: 1:1 grid (or rotation pool list) + 16:9 live preview */}
        <View class="flex-1 min-h-0 flex-row gap-2.5">
          <Scroll
            class="flex-1 min-w-0 min-h-0 rounded-[2px] bg-[#29211D]"
            contentClass={pickerTab() === "pool" ? "p-2 gap-1.5" : "p-2 flex-row flex-wrap gap-1.5 pb-2"}
          >
            <If when={pickerTab() === "pool"}>
              <If
                when={showcaseFavorites().length > 0}
                else={
                  <View class="flex-1 items-center justify-center py-10 px-4 gap-2">
                    <Text class="text-[12.5px] font-medium text-[#E8E2D8]">轮播池还是空的</Text>
                    <Text class="text-[11px] text-[#C7BCB0]">
                      切到「人格」或「E.G.O CG」，点击预览图右上角「☆ 加入轮换」即可添加多张看板。
                    </Text>
                  </View>
                }
              >
                <Each of={[...showcaseFavorites()]} key={(f, i) => `${f.kind}-${f.id}-${f.variant}-${i}`}>
                  {(fav, idx) => {
                    const isCurrent = () =>
                      showcaseMode() === "favorites" &&
                      showcaseFavoriteIdx() % Math.max(1, showcaseFavorites().length) === idx();
                    const isDraft = () => draftId() === fav().id && draftVariant() === fav().variant;
                    const entryLabel = () =>
                      fav().kind === "ego"
                        ? formatEgoName(getEgo(fav().id))
                        : formatIdentityTitle(getIdentity(fav().id));
                    const subMeta = () => {
                      if (fav().kind === "ego") {
                        const e = getEgo(fav().id);
                        return `${e?.nameZh ?? ""} · ${e?.rank ?? "E.G.O"} CG`;
                      }
                      const id = getIdentity(fav().id);
                      return `${id?.nameZh ?? ""} · ${fav().variant === "normal" ? "同步前" : "同步后"}`;
                    };
                    return (
                      <View
                        testID={`showcase-pool-item-${idx()}`}
                        class={`flex-row items-center gap-2 p-1.5 rounded-[2px] border transition-colors ${
                          isCurrent() || isDraft()
                            ? "border-[#CF3E37] bg-[#5A2D29]/65"
                            : "border-transparent bg-[#3D332D] hover:bg-[#4B3F37]"
                        }`}
                      >
                        <Button
                          accessibilityLabel={`预览第 ${idx() + 1} 张轮播 ${entryLabel()}`}
                          onPress={() => {
                            draftId.set(fav().id);
                            draftVariant.set(fav().variant);
                            previewFailed.set(false);
                            selectShowcaseFavoriteAt(idx());
                          }}
                          class="flex-1 min-w-0 flex-row items-center gap-2"
                        >
                          <View class="w-[42px] h-[42px] rounded-[2px] overflow-hidden shrink-0 bg-[#2B2420]">
                            <SafeImage
                              src={fav().kind === "ego" ? egoImageUrl(fav().id) : identityImageUrl(fav().id)}
                              label={entryLabel()}
                              class="w-full h-full"
                            />
                          </View>
                          <View class="flex-1 min-w-0 gap-0.5">
                            <View class="flex-row items-center gap-1.5 min-w-0">
                              <Text
                                class="text-[10.5px] font-semibold text-[#DDA6A2] shrink-0"
                                style={{ fontVariant: ["tabular-nums"] }}
                              >
                                {`#${idx() + 1}`}
                              </Text>
                              <Text
                                class="text-[12px] leading-[16px] font-medium text-[#F0EAE1] shrink min-w-0"
                                style={{ numberOfLines: 1 }}
                              >
                                {entryLabel()}
                              </Text>
                            </View>
                            <Text class="text-[10.5px] leading-[13px] text-[#C7BCB0]" style={{ numberOfLines: 1 }}>
                              {subMeta()}
                            </Text>
                          </View>
                        </Button>
                        <View class="flex-row items-center gap-0.5 shrink-0">
                          <Button
                            testID={`showcase-pool-up-${idx()}`}
                            accessibilityLabel="上移"
                            disabled={idx() === 0}
                            onPress={() => moveShowcaseFavorite(idx(), -1)}
                            class="w-[24px] h-[24px] rounded-[2px] bg-[#2B2420]/70 hover:bg-[#4B3F37] disabled:opacity-30 items-center justify-center"
                          >
                            <Text class="text-[12px] text-[#E8E2D8]">↑</Text>
                          </Button>
                          <Button
                            testID={`showcase-pool-down-${idx()}`}
                            accessibilityLabel="下移"
                            disabled={idx() >= showcaseFavorites().length - 1}
                            onPress={() => moveShowcaseFavorite(idx(), 1)}
                            class="w-[24px] h-[24px] rounded-[2px] bg-[#2B2420]/70 hover:bg-[#4B3F37] disabled:opacity-30 items-center justify-center"
                          >
                            <Text class="text-[12px] text-[#E8E2D8]">↓</Text>
                          </Button>
                          <Button
                            testID={`showcase-pool-remove-${idx()}`}
                            accessibilityLabel="移出轮播池"
                            onPress={() => removeShowcaseFavoriteAt(idx())}
                            class="w-[24px] h-[24px] rounded-[2px] bg-[#2B2420]/70 hover:bg-[#6E2A25] items-center justify-center"
                          >
                            <Text class="text-[11px] text-[#E6B2AE]">✕</Text>
                          </Button>
                        </View>
                      </View>
                    );
                  }}
                </Each>
              </If>
            </If>
            <If when={pickerTab() === "ego"}>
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
            </If>
            <If when={pickerTab() === "identity"}>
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
                  objectFit: previewFailed() ? "contain" : "cover",
                  objectPosition: LIMBUS_FOCUS_POSITION[showcaseFocus()],
                }}
                fadeDuration={0}
                onError={() => previewFailed.set(true)}
              />
              <Button
                testID="showcase-toggle-fav-btn"
                accessibilityLabel="加入或移出轮播池"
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
                  {isShowcaseFavorite(pickerKind(), draftId(), effectiveVariant()) ? "★ 已在轮换" : "☆ 加入轮换"}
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
                      : `轮播池：${showcaseFavorites().length} 张 · 实时模式自动缓存`
                    : `E.G.O 觉醒 CG · 轮播池：${showcaseFavorites().length} 张`}
                </Text>
              </View>

              <If when={pickerTab() === "pool" || showcaseMode() === "favorites"}>
                <View class="p-2 rounded-[2px] bg-[#2B2420]/65 gap-1.5">
                  <View class="flex-row items-center justify-between gap-2">
                    <Text class="text-[11px] text-[#C7BCB0]">轮换间隔</Text>
                    <SelectBox
                      testID="showcase-interval-select"
                      accessibilityLabel="轮换间隔"
                      items={INTERVAL_SELECT_ITEMS}
                      value={String(showcaseRotateIntervalSec())}
                      triggerClass="w-[96px] h-[26px]"
                      onChange={(v) => setShowcaseRotateIntervalSec(Number(v))}
                    />
                  </View>
                  <View class="flex-row items-center justify-between gap-2">
                    <Text class="text-[11px] text-[#C7BCB0]">轮换顺序</Text>
                    <SegmentedPills
                      testID="showcase-order-pills"
                      items={ROTATE_ORDER_ITEMS}
                      value={showcaseRotateOrder()}
                      onChange={(v) => setShowcaseRotateOrder(v as ShowcaseRotateOrder)}
                    />
                  </View>
                  <View class="flex-row items-center justify-between gap-1.5 pt-0.5">
                    <ActionButton
                      testID="showcase-next-now-btn"
                      label="切下一张 ⟳"
                      size="xs"
                      variant="secondary"
                      disabled={showcaseFavorites().length < 2}
                      onPress={() => {
                        cycleShowcaseFavorite(true);
                        const fav = showcaseFavorites()[showcaseFavoriteIdx() % Math.max(1, showcaseFavorites().length)];
                        if (fav) {
                          draftId.set(fav.id);
                          draftVariant.set(fav.variant);
                          previewFailed.set(false);
                        }
                      }}
                    />
                    <ActionButton
                      testID="showcase-clear-pool-btn"
                      label="清空池"
                      size="xs"
                      variant="ghost"
                      textClass="text-destructive"
                      disabled={showcaseFavorites().length === 0}
                      onPress={() => {
                        clearShowcaseFavorites();
                        pushToast("已清空轮播池", "info");
                      }}
                    />
                  </View>
                </View>
              </If>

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
              label={pickerTab() === "pool" ? "启用轮播" : "设为首页看板"}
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
