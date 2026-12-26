import { expect, open, test } from "nsh/test";

const DESKTOP = { width: 740, height: 615, platform: "windows" as const };
const WIDE = { width: 1120, height: 720, platform: "windows" as const };

test("renders the Neo Limbus shell and mock home overview", async () => {
  const app = await open("./App.tsx", DESKTOP);
  expect(app.texts()).toContain("Neo Limbus");
  expect(app.texts()).toContain("远程窗口未打开");
  expect(app.texts()).toContain("今日与本周概览");
});

test("switches between task config and monitor tabs in default 740x615 window", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:pin-task-item-mirror_dungeon");
  await app.waitFor("任务配置");
  await app.waitFor("运行监控");
  await app.waitFor("轮次");
  await app.press("id:tab-task-monitor");
  await app.waitFor("运行日志");
  await app.waitFor("打开远程");
});

test("shows three-column split when window is wide (>= 960px)", async () => {
  const app = await open("./App.tsx", WIDE);
  await app.press("id:pin-task-item-mirror_dungeon");
  await app.waitFor("轮次");
  await app.waitFor("运行日志");
  expect(app.texts()).not.toContain("任务配置");
});

test("navigates to teams, opens 5-tab editor, theme packs, stats, and settings", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:nav-teams-btn");
  await app.waitFor("镜牢轮换");
  await app.press("id:slot-1");
  await app.waitFor("编辑编队 #01");
  await app.waitFor("基础编成");
  await app.waitFor("商店与合成");
  await app.waitFor("二体系与战斗");
  await app.waitFor("开局星光");
  await app.waitFor("观测与高级");
  await app.press("id:save-team-btn");

  await app.press("id:nav-packs-btn");
  await app.waitFor("总权重");
  await app.waitFor("震荡回响");

  await app.press("id:nav-stats-btn");
  await app.waitFor("通关率");
  await app.waitFor("每日统计");

  await app.press("id:nav-settings-btn");
  await app.waitFor("子会话与凭据");
  await app.waitFor("Mock 演示");
});

test("starts mock task and shows global status bar outside monitor view", async () => {
  const app = await open("./App.tsx", DESKTOP);
  await app.press("id:pin-task-item-mirror_dungeon");
  await app.waitFor("任务配置");
  await app.press("id:task-start-btn");
  await app.waitFor("停止");
  await app.waitFor("运行监控 ›");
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
  await app.press("id:nav-settings-btn");
  await app.waitFor("子会话与凭据");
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
});
