import { expect, open, test } from "nsh/test";
import { TEAM_PRESETS } from "./src/mockData";
import { MIRROR_ROUTES, OBSERVE_GIFTS } from "./src/presets.generated";
import {
  applyPresetToDraft,
  clearShowcaseFavorites,
  cycleShowcaseFavorite,
  exportTeamsJson,
  importTeamsJson,
  loadRemoteTeams,
  moveRotationTeam,
  moveShowcaseFavorite,
  onAgentStatus,
  orderedRotationTeams,
  persistTeamsRemote,
  pinRotationTeamFirst,
  remoteTeamsLoaded,
  removeShowcaseFavoriteAt,
  rotateQueueOnce,
  rotationOverlaps,
  runningSummary,
  setDataMode,
  setShowcaseMode,
  setShowcaseRotateIntervalSec,
  setShowcaseRotateOrder,
  showcaseFavoriteIdx,
  showcaseFavorites,
  showcaseRotateIntervalSec,
  showcaseRotateOrder,
  startTask,
  stopShowcaseRotationTimer,
  stopTask,
  teams,
  toggleShowcaseFavorite,
  toggleTeamRotation,
} from "./src/store";
import { BUILTIN_STRATEGIES, validateTeamForStrategy } from "./src/strategies";
import { buildMirrorStartPayload, MIRROR_SYSTEM_INDEX } from "./src/mirrorPayload";
import { createBlankTeam } from "./src/mockData";
import { decodeTeamCode, encodeTeamCode } from "./src/teamCode";
import { resolveCurrentSeason } from "./src/themes/limbus";

const DESKTOP = { width: 740, height: 615, platform: "windows" as const };
const WIDE = { width: 1120, height: 720, platform: "windows" as const };

test("renders the Neo Limbus shell in default Limbus theme", async () => {
  const app = await open("./App.tsx", DESKTOP);
  expect(app.texts()).toContain("NEO LIMBUS");
  expect(app.texts()).toContain("PC");
  expect(app.texts().some((t) => t.startsWith("S8 · 刺点"))).toBe(true);
});

test("opens live preview by default and hides monitor sub-tab inside other tasks", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-drive-btn");
  await app.waitFor("实时预览");
  await app.waitFor("打开远程");
  await app.waitFor("运行日志");
  await app.press("id:limbus-task-tab-mirror_dungeon");
  await app.waitFor("轮次");
  await app.waitFor("已就绪");
  expect(app.texts()).not.toContain("运行监控");
  expect(app.texts()).not.toContain("任务配置");
});

test("shows three-column split when window is wide (>= 960px)", async () => {
  const app = await open("./App.tsx", WIDE);
  await app.press("id:dock-drive-btn");
  await app.waitFor("打开远程");
  await app.press("id:limbus-task-tab-mirror_dungeon");
  await app.waitFor("轮次");
  await app.waitFor("运行日志");
  expect(app.texts()).not.toContain("任务配置");
});

test("navigates to teams, opens 4-tab inline editor, rotation, daily mapping, theme packs, stats, and settings", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-teams-btn");
  await app.waitFor("队伍编成");
  await app.waitFor("镜牢轮换");
  await app.waitFor("日常映射");
  await app.press("id:team-card-team-1");
  await app.waitFor("编辑编队 #01");
  await app.waitFor("阵容卡面");
  await app.waitFor("战斗策略");
  await app.waitFor("路线商店");
  await app.waitFor("开局准备");
  await app.press("id:save-team-btn");
  await app.press("id:back-to-teams-btn");

  await app.press("镜牢轮换");
  await app.waitFor("镜牢队伍轮换（FIFO 队列）");
  await app.waitFor("困难周常出战策略");

  await app.press("日常映射");
  await app.waitFor("日常本按属性 / 星期配队");

  await app.press("id:dock-packs-btn");
  await app.waitFor("总权重");
  await app.waitFor("震荡回响");

  await app.press("id:dock-stats-btn");
  await app.waitFor("通关率");
  await app.waitFor("每日统计");

  await app.press("id:dock-settings-btn");
  await app.waitFor("运行环境与设备");
  await app.waitFor("PC 子会话");
  await app.waitFor("MuMu 模拟器");
  await app.waitFor("Mock 演示");
});

test("starts mock task and shows global status bar outside monitor view", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-settings-btn");
  await app.waitFor("Mock 演示");
  await app.press("Mock 演示");
  await app.press("id:dock-drive-btn");
  await app.press("id:limbus-task-tab-mirror_dungeon");
  await app.waitFor("轮次");
  await app.press("id:task-start-btn");
  await app.waitFor("停止");
  await app.waitFor("实时预览 ›");
  await app.press("id:runbar-stop-btn");
  await app.waitFor("启动");
});

test("opens after-completion dialog cleanly from home", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:home-after-completion-btn");
  await app.waitFor("结束后操作");
  await app.waitFor("保存为默认");
});

test("shows humanizer controls in system settings and rerolls persona", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-settings-btn");
  await app.waitFor("运行环境与设备");
  await app.press("系统与防护");
  await app.waitFor("拟人化输入");
  await app.waitFor("启用拟人化滑动与点击");
  await app.waitFor("偏快");
  await app.waitFor("均衡");
  await app.waitFor("舒缓");
  const before = app.texts().find((t) => t.startsWith("#") && t.includes("手速 ×")) ?? "";
  expect(before.length).toBeGreaterThan(0);
  await app.press("id:reroll-human-persona-btn");
  await app.waitFor("重新随机手部特征");
  const after = app.texts().find((t) => t.startsWith("#") && t.includes("手速 ×")) ?? "";
  expect(after.length).toBeGreaterThan(0);
  expect(after).not.toBe(before);
  await app.waitFor("操作节奏（类似 AALC）");
  await app.waitFor("截图间隔 (ms)");
  await app.waitFor("点击间隔 (ms)");
  await app.waitFor("鼠标按下时长 (ms)");
});

test("shows in-app update panel in settings", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-settings-btn");
  await app.press("更新与源配置");
  await app.waitFor("关于与更新");
  await app.waitFor("应用内更新");
  await app.waitFor("检查更新");
});

test("switches between PC child session and MuMu emulator in settings", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-settings-btn");
  await app.waitFor("运行环境与设备");
  await app.press("MuMu 模拟器");
  await app.waitFor("模拟器实例");
  await app.waitFor("连接");
  await app.press("PC 子会话");
  await app.waitFor("Windows 凭据");
});

test("renders 6x2 sinner formation editor inline, picks identity and ego, and validates strategy", async () => {
  const app = await open("./App.tsx", WIDE);
  await app.press("id:dock-teams-btn");
  await app.waitFor("蜘蛛巢全家桶（普牢）");
  await app.waitFor("6×2 罪人编队");
  await app.waitFor("蜘蛛巢之刃");
  await app.waitFor("罪孽供给");

  // Select Ryoshu (#04) badge card, then open Identity picker from the detail strip
  await app.press("id:sinner-id-btn-4");
  await app.press("id:selected-open-id-picker-btn");
  await app.waitFor("选择人格 · 04 良秀");
  await app.press("id:pick-identity-10401");
  await app.press("id:picker-confirm-btn");
  await app.waitFor("LCB 罪人");

  // Select Yi Sang (#01) badge card, then open WAW E.G.O slot (index 3)
  await app.press("id:sinner-id-btn-1");
  await app.press("id:sinner-1-ego-3");
  await app.waitFor("选择 E.G.O · 01 李箱 (WAW)");
  await app.press("id:pick-ego-20108");
  await app.press("id:picker-confirm-btn");

  // Regenerate share code from current 6x2 panel
  await app.press("id:generate-team-code-btn");
  await app.waitFor("已生成编队码（132 字符）");

  // Strategy config lives on the dedicated combat tab
  await app.press("战斗策略");
  await app.waitFor("内置战斗策略");

  // Save edited team
  await app.press("id:save-team-btn");
  await app.waitFor("已保存 #01 蜘蛛巢全家桶（普牢）");
});

test("opens real built-in presets dialog and applies spiderweb exp preset", async () => {
  const app = await open("./App.tsx", WIDE);
  await app.press("id:dock-teams-btn");
  await app.press("日常映射");
  await app.waitFor("日常本按属性 / 星期配队");
  await app.waitFor("经验采光（按属性）");
  await app.waitFor("纽本采光（按星期）");
  await app.press("id:preset-new-btn");
  await app.waitFor("从内置预设新建（共 21 套）");
  await app.press("id:preset-card-spiderweb_exp_lux");
  await app.press("id:preset-apply-btn");
  await app.waitFor("新建编队 #04");
  await app.waitFor("出战 8/12 · 首发 7 · 替补 1");
  await app.press("id:decode-team-code-btn");
  await app.waitFor("已解析 8 名出战罪人");
});

test("applies full 9-dimension preset, switches route/opening tabs, checks 15F ignoreShop, and runs JSON export/import", async () => {
  const app = await open("./App.tsx", WIDE);
  await app.press("id:dock-teams-btn");
  await app.press("id:preset-new-btn");
  await app.waitFor("从内置预设新建（共 21 套）");
  await app.press("id:preset-card-hos_ryoshu_solo_hard");
  await app.press("id:preset-apply-btn");
  await app.waitFor("出战 12/12 · 首发 7 · 替补 5");

  // Route & Shop tab: route summary + 15F + dynamic F15 ignoreShop toggles
  await app.press("路线商店");
  await app.waitFor("逐层跳过商店（ignore_shop · 15 层）");
  await app.waitFor("F15进");
  await app.press("id:ignore-shop-f1");
  await app.press("id:ignore-shop-f15");
  await app.waitFor("F15跳");
  await app.waitFor("商店禁用项（do_not_*，点击切换）");

  // Opening tab: calibrated base cost + legacy estimate + observe gifts + JSON export/import
  await app.press("开局准备");
  await app.waitFor("西西弗的星之恩惠");
  await app.waitFor("总消耗 900 点（旧估算）");
  await app.waitFor("全部 3++");
  await app.waitFor("待后端接入自动重开");
  await app.waitFor("赤红纠缠的蜘蛛巢");
  await app.press("id:team-json-export-btn");
  const exportedText = app.texts().find((t) => t.startsWith("已导出当前编队（")) ?? "";
  expect(exportedText.length).toBeGreaterThan(0);
  await app.press("id:team-json-import-btn");
  await app.waitFor("已校验并导入编队「小指良伪单通（困牢 15层 12人）」");
});

test("supports custom FIFO rotation ordering independent of team number and detects identity overlaps", () => {
  const burn = TEAM_PRESETS.find((p) => p.id === "burn_glimpse_speed")!;
  const bleed = TEAM_PRESETS.find((p) => p.id === "bloodfiend_bleed_mist")!;
  const draftA = applyPresetToDraft(burn, 10);
  const draftB = applyPresetToDraft(bleed, 11);
  const fullJson = JSON.stringify({
    version: 1,
    teams: [
      { ...draftA, id: "rot-a", number: 10, enabledInRotation: true },
      { ...draftB, id: "rot-b", number: 11, enabledInRotation: true },
    ],
    rotationQueue: ["rot-b", "rot-a"],
  });
  const res = importTeamsJson(fullJson, "all");
  expect(res.ok).toBe(true);
  expect(orderedRotationTeams().map((t) => t.id)).toEqual(["rot-b", "rot-a"]);

  rotateQueueOnce();
  expect(orderedRotationTeams().map((t) => t.id)).toEqual(["rot-a", "rot-b"]);

  moveRotationTeam("rot-b", -1);
  expect(orderedRotationTeams().map((t) => t.id)).toEqual(["rot-b", "rot-a"]);

  pinRotationTeamFirst("rot-a");
  expect(orderedRotationTeams().map((t) => t.id)).toEqual(["rot-a", "rot-b"]);

  const overlaps = rotationOverlaps();
  expect(Array.isArray(overlaps)).toBe(true);

  toggleTeamRotation("rot-b");
  expect(orderedRotationTeams().map((t) => t.id)).toEqual(["rot-a"]);
});

test("switches stats views (runs/days/teams), opens run detail dialog, and confirms clear", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-stats-btn");
  await app.waitFor("通关率");
  await app.waitFor("均值 / P50");
  await app.waitFor("1–5 层平均耗时（含商店）");
  await app.waitFor("每日统计");

  await app.press("id:stats-run-row-r1");
  await app.waitFor("总耗时 05:34");
  await app.press("关闭");

  await app.press("按天");
  await app.waitFor("每日统计（最近 14 个游戏日）");
  await app.press("按队伍");
  await app.waitFor("队伍对比（基于当前筛选范围）");

  await app.press("id:stats-clear-btn");
  await app.waitFor("清空刷取统计记录？");
  await app.press("取消");
});

test("validates all 21 presets, 19 routes, embedded team codes, strategies, and JSON codec", () => {
  expect(TEAM_PRESETS.length).toBe(21);
  expect(MIRROR_ROUTES.length).toBe(19);
  expect(OBSERVE_GIFTS.length).toBe(12);
  expect(OBSERVE_GIFTS.find((g) => g.key === "spiderweb_entangled_in_red")?.verified).toBe(true);
  expect(BUILTIN_STRATEGIES.length).toBe(8);

  const mirrorCount = TEAM_PRESETS.filter((p) => p.purpose === "mirror").length;
  const dailyCount = TEAM_PRESETS.filter((p) => p.purpose === "luxcavation").length;
  expect(mirrorCount).toBe(18);
  expect(dailyCount).toBe(3);

  const routeIds = new Set(MIRROR_ROUTES.map((r) => r.routeId));
  for (const preset of TEAM_PRESETS) {
    expect(routeIds.has(preset.routeId ?? "default")).toBe(true);
    const draft = applyPresetToDraft(preset, 10);
    expect(draft.loadouts.length).toBe(12);
    expect(draft.mirror.ignoreShop.length).toBe(5);
    expect(draft.mirror.starlightLevels.length).toBe(10);
    const check = validateTeamForStrategy(draft.strategy.strategyId, draft.loadouts);
    expect(check.errors.length).toBe(0);

    if (preset.code) {
      const decoded = decodeTeamCode(preset.code);
      expect(decoded.loadouts.length).toBe(12);
      const reencoded = encodeTeamCode(decoded.loadouts);
      const redecoded = decodeTeamCode(reencoded);
      expect(redecoded.loadouts).toEqual(decoded.loadouts);
      expect(redecoded.deployedCount).toBe(decoded.deployedCount);
    }
  }

  expect(() => decodeTeamCode("not-a-valid-team-code")).toThrow();

  // Full 9-dimension preset assertion for burn_glimpse_speed
  const burnPreset = TEAM_PRESETS.find((p) => p.id === "burn_glimpse_speed")!;
  const burnDraft = applyPresetToDraft(burnPreset, 12);
  expect(burnDraft.mirror.routeId).toBe("burn_glimpse_route");
  const hcPreset = TEAM_PRESETS.find((p) => p.id === "haute_couture_dual_template")!;
  const hcDraft = applyPresetToDraft(hcPreset, 4);
  expect(hcDraft.mirror.routeId).toBe("haute_couture_charge_tremor_route");
  expect(hcDraft.difficultyLimit).toBe("normal");
  expect(hcDraft.mirror.floorCount).toBe(5);
  expect(hcDraft.mirror.ignoreShop).toEqual([0, 0, 0, 0, 1]);
  expect(hcDraft.mirror.secondSystemFuseIV).toBe(false);
  expect(hcDraft.mirror.skillReplacement).toBe(true);
  expect(hcDraft.mirror.skillReplacementSelect).toBe(2);
  const rougePreset = TEAM_PRESETS.find((p) => p.id === "le_rouge_bleed_s8")!;
  const rougeDraft = applyPresetToDraft(rougePreset, 7);
  expect(rougeDraft.mirror.routeId).toBe("le_rouge_bleed_route");
  expect(rougeDraft.mirror.secondSystem).toBe("charge");
  const poiseModernPreset = TEAM_PRESETS.find((p) => p.id === "poise_modern_spider_bl")!;
  const poiseModernDraft = applyPresetToDraft(poiseModernPreset, 8);
  expect(poiseModernDraft.mirror.routeId).toBe("poise_modern_route");
  expect(poiseModernDraft.mirror.secondSystem).toBe("slash");
  const hc15Preset = TEAM_PRESETS.find((p) => p.id === "haute_couture_dual_15f_hard")!;
  const hc15Draft = applyPresetToDraft(hc15Preset, 6);
  expect(hc15Draft.mirror.routeId).toBe("haute_couture_charge_tremor_15f_route");
  expect(hc15Draft.difficultyLimit).toBe("hard");
  expect(hc15Draft.mirror.floorCount).toBe(15);
  expect(hc15Draft.mirror.ignoreShop).toEqual([0, 0, 0, 0, 0]);
  expect(hc15Draft.mirror.secondSystemFuseIV).toBe(true);
  const low15Preset = TEAM_PRESETS.find((p) => p.id === "hos_ryoshu_solo_15f_low_starlight")!;
  const low15Draft = applyPresetToDraft(low15Preset, 5);
  expect(low15Draft.mirror.routeId).toBe("hos_ryoshu_solo_15f_low_starlight_route");
  expect(low15Draft.mirror.floorCount).toBe(15);
  expect(low15Draft.mirror.starlightLevels.every((v) => v === 0)).toBe(true);
  expect(low15Draft.mirror.observeGifts).toEqual(["spiderweb_entangled_in_red"]);
  expect(hcDraft.mirror.secondSystemEnabled).toBe(true);
  expect(hcDraft.mirror.secondSystem).toBe("tremor");
  expect(burnDraft.mirror.observeGifts.length).toBeGreaterThan(0);
  expect(burnDraft.mirror.restartRuleHint.length).toBeGreaterThan(0);

  // Single & full JSON round-trip and validation errors
  const singleJson = exportTeamsJson("single", burnDraft);
  const singleOk = importTeamsJson(singleJson, "single");
  expect(singleOk.ok).toBe(true);

  const snapshot = teams();
  const allJson = exportTeamsJson("all");
  const allOk = importTeamsJson(allJson, "all");
  expect(allOk.ok).toBe(true);
  expect(teams().length).toBe(snapshot.length);

  expect(importTeamsJson("{bad json", "single").ok).toBe(false);
  expect(
    importTeamsJson(
      JSON.stringify({ name: "bad", system: "poise", strategyId: "nope", loadouts: burnDraft.loadouts }),
      "single",
    ).ok,
  ).toBe(false);
  expect(
    importTeamsJson(
      JSON.stringify({
        name: "bad-shop",
        system: "poise",
        strategyId: "standard_winrate",
        loadouts: burnDraft.loadouts,
        mirror: { ignoreShop: [0, 1] },
      }),
      "single",
    ).ok,
  ).toBe(false);
  expect(
    importTeamsJson(
      JSON.stringify({
        name: "bad-star",
        system: "poise",
        strategyId: "standard_winrate",
        loadouts: burnDraft.loadouts,
        mirror: { starlightLevels: [1, 2] },
      }),
      "single",
    ).ok,
  ).toBe(false);
  expect(
    importTeamsJson(
      JSON.stringify([
        { ...burnDraft, number: 5 },
        { ...burnDraft, number: 5 },
      ]),
      "all",
    ).ok,
  ).toBe(false);
});

test("defaults to Limbus theme, toggles panel/variant/picker, and switches cleanly to Fluent", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.waitFor("id:limbus-season-badge");
  expect(
    app.texts().some((t) => t.startsWith("S8 · PUNCTUM · 第十章 · 2026-09-17")),
  ).toBe(false);
  await app.press("id:limbus-season-badge");
  await app.waitFor("id:limbus-season-detail");
  expect(
    app.texts().some((t) => t.startsWith("S8 · PUNCTUM · 第十章 · 2026-09-17")),
  ).toBe(true);
  await app.press("id:limbus-season-badge");
  expect(
    app.texts().some((t) => t.startsWith("S8 · PUNCTUM · 第十章 · 2026-09-17")),
  ).toBe(false);
  await app.waitFor("id:home-open-showcase-picker-btn");
  await app.waitFor("车窗");
  await app.waitFor("驾驶");
  await app.waitFor("罪人");
  await app.waitFor("主题");
  await app.waitFor("档案");
  await app.waitFor("终端");

  // Toggle normal / gacksung variant via frameless ⇄ icon
  await app.waitFor("id:home-toggle-variant-btn");
  await app.press("id:home-toggle-variant-btn");
  await app.waitFor("id:home-toggle-variant-btn");

  // Toggle collapse / expand right dossier panel on home
  await app.press("id:home-collapse-panel-btn");
  await app.waitFor("id:home-expand-panel-btn");
  await app.press("id:home-expand-panel-btn");
  await app.waitFor("执勤队列（4/5）");

  // Open showcase picker and check E.G.O CG + backdrop controls
  await app.press("id:home-open-showcase-picker-btn");
  await app.waitFor("SHOWCASE TERMINAL");
  await app.waitFor("导入本地皮肤图片…");
  await app.press("id:showcase-apply-btn");

  // Navigate dock pages
  await app.press("id:dock-drive-btn");
  await app.waitFor("打开远程");
  await app.press("id:limbus-task-tab-mirror_dungeon");
  await app.waitFor("轮次");
  await app.press("id:dock-teams-btn");
  await app.waitFor("队伍编成");
  await app.press("id:dock-stats-btn");
  await app.waitFor("通关率");
  await app.press("id:dock-settings-btn");
  await app.waitFor("外观与语言");

  // Switch back to Fluent via theme menu popover
  await app.press("id:theme-menu-trigger");
  await app.waitFor("专属深色");
  await app.waitFor("车窗背景");
  await app.press("Fluent");
  await app.press("id:nav-home-btn");
  await app.waitFor("今日与本周概览");
});

test("resolves current season ignoring Walpurgis codes and falls back for future seasons", () => {
  const s8 = resolveCurrentSeason(
    [{ season: 7 }, { season: 8 }, { season: 8 }, { season: 9110 }],
    [{ season: 8 }, { season: 9109 }],
    new Date(2026, 8, 17),
  );
  expect(s8.number).toBe(8);
  expect(s8.dayCount).toBe(1);
  expect(s8.identityCount).toBe(2);
  expect(s8.egoCount).toBe(1);
  expect(s8.badgeText).toBe("S8 · 刺点 · 第 1 天");

  const s9 = resolveCurrentSeason(
    [{ season: 8 }, { season: 9 }, { season: 9110 }],
    [],
    new Date(2027, 2, 1),
  );
  expect(s9.number).toBe(9);
  expect(s9.dayCount).toBe(null);
  expect(s9.badgeText).toBe("SEASON 9");
});

test("builds single-team and multi-team rotation mirror_dungeon start payloads", () => {
  expect(MIRROR_SYSTEM_INDEX.poise).toBe(4);
  expect(MIRROR_SYSTEM_INDEX.sinking).toBe(5);
  const baseTeam = createBlankTeam(1);
  const solo = {
    ...baseTeam,
    id: "team-1",
    number: 1,
    name: "小指良伪单通",
    system: "poise" as const,
    code: "CODE_A",
    difficultyLimit: "normal" as const,
    strategy: { ...baseTeam.strategy, strategyId: "ryoshu_pseudo_solo" as const, soloFallbackTurns: 5, defeatLimit: 1 as const },
    mirror: {
      ...baseTeam.mirror,
      routeId: "hos_ryoshu_solo_normal_route",
      shopStrategy: "skip_shop",
      ignoreShop: [1, 1, 1, 1, 1],
      useStarlight: true,
      starlightLevels: [0, 0, 1, 0, 0, 0, 0, 0, 0, 0],
      observeGifts: ["spiderweb_entangled_in_red"],
    },
  };
  const farm = {
    ...baseTeam,
    id: "team-4",
    number: 4,
    name: "蜘蛛巢全家桶",
    system: "poise" as const,
    code: "CODE_B",
    difficultyLimit: "all" as const,
    strategy: { ...baseTeam.strategy, strategyId: "standard_winrate" as const, defeatLimit: 5 as const },
    mirror: {
      ...baseTeam.mirror,
      routeId: "spiderweb_family_normal_farm_route",
      shopStrategy: "aggressive_fuse",
      ignoreShop: [0, 0, 0, 1, 1],
      useStarlight: false,
      starlightLevels: [1, 1, 1, 1, 0, 0, 0, 0, 0, 0],
      observeGifts: ["spiderweb_entangled_in_red"],
      onlySystemFuse: true,
      skillReplacement: true,
      skillReplacementSelect: 2,
      skillReplacementMode: 3 as const,
      secondSystemEnabled: true,
      secondSystem: "tremor" as const,
      secondSystemStartFloor: 2,
      secondSystemFuseIV: false,
      secondSystemBuy: true,
      secondSystemReward: true,
      secondSystemUpgrade: false,
      rewardCardPriority: "system_first",
      discardSystems: { ...baseTeam.mirror.discardSystems, sinking: true },
    },
  };

  const single15 = buildMirrorStartPayload({
    rotationTeams: [{ ...solo, mirror: { ...solo.mirror, floorCount: 15 } }],
    mirrorCount: 1,
    hardMirror: false,
    screenshotIntervalMs: 200,
    mouseActionIntervalMs: 90,
  });
  expect(single15.floor_count).toBe(15);
  const single = buildMirrorStartPayload({
    rotationTeams: [solo],
    mirrorCount: 1,
    hardMirror: false,
    screenshotIntervalMs: 200,
    mouseActionIntervalMs: 90,
  });
  expect(single.rotation_teams).toBe(undefined);
  expect(single.team_number).toBe(1);
  expect(single.defense_for_solo).toBe(true);
  expect(single.observe_ego_gift).toBe(true);
  expect(single.starlight_auto_tier).toBe(true);

  const rotated = buildMirrorStartPayload({
    rotationTeams: [solo, farm],
    mirrorCount: 2,
    hardMirror: false,
    screenshotIntervalMs: 200,
    mouseActionIntervalMs: 90,
  });
  expect(rotated.rotation_teams?.length).toBe(2);
  const r0 = rotated.rotation_teams![0]!;
  const r1 = rotated.rotation_teams![1]!;
  expect(r0.queue_slot).toBe(1);
  expect(r1.queue_slot).toBe(4);
  expect(r0.team_number).toBe(1);
  expect(r1.team_number).toBe(1);
  expect(r0.team_code).toBe("CODE_A");
  expect(r1.team_code).toBe("CODE_B");
  expect(r0.defense_for_solo).toBe(true);
  expect(r1.defense_for_solo).toBe(false);
  expect(r1.observe_ego_gift).toBe(false);
  expect(r1.use_starlight).toBe(false);
  expect(r1.starlight_auto_tier).toBe(false);
  expect(r1.shop_strategy).toBe(2);
  expect(r1.discard_systems).toEqual(["sinking"]);
  expect(r1.skill_replacement_mode).toBe(3);
  expect(r1.skill_replacement_select).toBe(2);
  expect(r1.second_system).toBe(true);
  expect(r1.second_system_select).toBe(2);
  expect(r1.second_system_setting).toBe(1);
  expect(r1.second_system_start_floor).toBe(2);
  expect(r1.second_system_action).toEqual([0, 1, 1, 0]);
  expect(r1.reward_cards).toBe(true);
  expect(r1.reward_cards_select).toBe(3);
  expect(r0.difficulty_limit).toBe("normal");
  expect(r1.difficulty_limit).toBe("all");
});

test("manages showcase rotation pool order, interval, random non-repeat cycle, and cleanup", () => {
  clearShowcaseFavorites();
  toggleShowcaseFavorite("identity", "10415", "gacksung");
  toggleShowcaseFavorite("identity", "11009", "gacksung");
  toggleShowcaseFavorite("ego", "20108", "cg");
  expect(showcaseFavorites().length).toBe(3);

  // Move last item to middle
  moveShowcaseFavorite(2, -1);
  expect(showcaseFavorites()[1]!.id).toBe("20108");

  // Sequential cycle wraps cleanly
  setShowcaseMode("favorites");
  setShowcaseRotateOrder("sequential");
  setShowcaseRotateIntervalSec(30);
  expect(showcaseRotateIntervalSec()).toBe(30);
  expect(showcaseRotateOrder()).toBe("sequential");
  const start = showcaseFavoriteIdx();
  cycleShowcaseFavorite(false);
  expect(showcaseFavoriteIdx()).toBe((start + 1) % 3);

  // Random cycle avoids repeating the same card when pool >= 2
  setShowcaseRotateOrder("random");
  const beforeRandom = showcaseFavoriteIdx();
  cycleShowcaseFavorite(false);
  expect(showcaseFavoriteIdx()).not.toBe(beforeRandom);

  // Remove middle item and clean up timer
  removeShowcaseFavoriteAt(1);
  expect(showcaseFavorites().length).toBe(2);
  setShowcaseMode("leader");
  stopShowcaseRotationTimer();
});

test("distinguishes mirror vs non-mirror status, queue stop label, and switch confirmation", async () => {
  // Counting task summary uses percentage rather than floor numbers
  startTask("thread_luxcavation");
  const countSum = runningSummary();
  expect(countSum.isMirror).toBe(false);
  expect(countSum.isCounting).toBe(true);
  expect(countSum.isQueue).toBe(false);
  expect(countSum.metricLabel).toBe("当前进度");
  expect(countSum.metricValue.endsWith("%")).toBe(true);
  expect(countSum.compactMetric.includes("F")).toBe(false);
  stopTask(true);

  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:home-start-queue-btn");
  await app.waitFor("■ 停止队列");
  expect(app.texts().some((t) => /^F\d+\//.test(t))).toBe(true);

  await app.press("id:dock-drive-btn");
  await app.press("id:limbus-task-tab-claim_rewards");
  await app.waitFor("切换并启动");

  // Cancel keeps queue running
  await app.press("id:task-start-btn");
  await app.waitFor("切换正在运行的任务？");
  await app.press("id:switch-task-cancel-btn");
  await app.waitFor("切换并启动");

  // Confirm switches to single claim_rewards task
  await app.press("id:task-start-btn");
  await app.waitFor("切换正在运行的任务？");
  await app.press("id:switch-task-confirm-btn");
  await app.waitFor("停止");

  // Home reflects non-mirror single task with one-click stop
  await app.press("id:dock-home-btn");
  await app.waitFor("■ 停止任务");
  expect(app.texts().some((t) => t.startsWith("F0/") || t.startsWith("F1/"))).toBe(false);
  expect(app.texts().some((t) => t.includes("领取奖励"))).toBe(true);

  await app.press("id:home-stop-btn");
  await app.waitFor("今日镜牢");
  expect(app.texts().some((t) => t.startsWith("▶ 出发"))).toBe(true);
});

test("defaults drive tab to preview and picks overflow tasks via grouped popover", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:dock-drive-btn");
  await app.waitFor("实时预览");
  await app.waitFor("打开远程");
  await app.waitFor("暂停刷新");

  await app.press("id:limbus-all-tasks-trigger");
  await app.waitFor("经验本");
  await app.type("id:limbus-task-search-input", "经验本");
  await app.press("id:limbus-popover-task-exp_luxcavation");
  await app.waitFor("启动");
  expect(app.texts()).toContain("经验本");
  expect(app.texts()).not.toContain("运行监控");
});

test("retries remote team loading when backend comes online or restarts and skips mock overwrite", async () => {
  const savedFetch = globalThis.fetch;
  const savedExport = exportTeamsJson("all");
  const baseTeam = teams()[0]!;
  const backendPayload = {
    version: 1,
    teams: [
      { ...baseTeam, id: "team-1", number: 1, name: "远端单通", purpose: "mirror", enabledInRotation: true, queuePosition: 1 },
      { ...baseTeam, id: "team-4", number: 4, name: "远端黑派", purpose: "mirror", enabledInRotation: true, queuePosition: 2 },
    ],
  };
  let teamsGetCount = 0;
  let teamsPutCount = 0;
  let failTeams = true;

  globalThis.fetch = (async (input: string | URL, init?: RequestInit) => {
    const url = String(input);
    const method = (init?.method ?? "GET").toUpperCase();
    if (url.endsWith("/api/teams")) {
      if (method === "PUT") {
        teamsPutCount++;
        return new Response(JSON.stringify({ ok: true }), { status: 200 });
      }
      teamsGetCount++;
      if (failTeams) {
        throw new Error("backend offline");
      }
      return new Response(JSON.stringify(backendPayload), { status: 200 });
    }
    if (url.endsWith("/api/status")) {
      return new Response(JSON.stringify({ connected: true, status_rev: 1, task_id: "", stage: "空闲", instance_id: 100 }), { status: 200 });
    }
    return new Response(JSON.stringify({ ok: true, items: [], devices: [], identities: [], egos: [] }), { status: 200 });
  }) as typeof globalThis.fetch;

  try {
    setDataMode("real", true);
    await new Promise((r) => setTimeout(r, 20));
    expect(remoteTeamsLoaded()).toBe(false);
    expect(teamsGetCount >= 1).toBe(true);

    // Must not overwrite backend with mock teams before remote load succeeds
    persistTeamsRemote();
    expect(teamsPutCount).toBe(0);

    // Backend comes online with a new instance_id: onAgentStatus triggers reload
    failTeams = false;
    onAgentStatus({ connected: true, status_rev: 2, task_id: "", stage: "空闲", instance_id: 101 });
    await new Promise((r) => setTimeout(r, 40));
    expect(remoteTeamsLoaded()).toBe(true);
    expect(orderedRotationTeams().map((t) => t.number)).toEqual([1, 4]);

    // Backend restarts (new instance_id): reloads remote teams again
    const prevGets = teamsGetCount;
    onAgentStatus({ connected: true, status_rev: 1, task_id: "", stage: "空闲", instance_id: 202 });
    await new Promise((r) => setTimeout(r, 40));
    expect(teamsGetCount > prevGets).toBe(true);
    expect(remoteTeamsLoaded()).toBe(true);

    // Direct loadRemoteTeams resolves true
    expect(await loadRemoteTeams({ force: true })).toBe(true);

    // Now that remote teams are loaded, persistTeamsRemote is allowed to PUT
    persistTeamsRemote();
    expect(teamsPutCount).toBe(1);
  } finally {
    setDataMode("mock", true);
    globalThis.fetch = savedFetch;
    importTeamsJson(savedExport, "all");
  }
});
