import { Scroll, signal, Text, View } from "nsh";
import { Button } from "nsh/base";
import { Bar, Grid, Plot, PlotAxis } from "nsh/base/plot";
import {
  clearStatsHistory,
  dailyStats,
  dataMode,
  exportStatsCsv,
  formatElapsed,
  mirrorHistory,
  refreshStats,
  statsLoading,
  statsSummary,
  teams,
} from "../store";
import type { MirrorHistoryEntry } from "../types";
import {
  ActionButton,
  CenteredDialog,
  GROUP_CARD_CLASS,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  SegmentedPills,
  SelectBox,
  StatusBadge,
} from "./ui";

const PHASE_SERIES = [
  { key: "battleSeconds" as const, countKey: "battleCount" as const, label: "战斗", fill: "fill-chart-1", bar: "bg-chart-1" },
  { key: "eventSeconds" as const, countKey: "eventCount" as const, label: "事件", fill: "fill-chart-2", bar: "bg-chart-2" },
  { key: "shopSeconds" as const, countKey: "shopCount" as const, label: "商店", fill: "fill-chart-3", bar: "bg-chart-3" },
  { key: "findRoadSeconds" as const, countKey: null, label: "寻路", fill: "fill-chart-4", bar: "bg-chart-4" },
  { key: "otherSeconds" as const, countKey: null, label: "其他", fill: "fill-chart-5", bar: "bg-chart-5" },
];

function medianOf(nums: number[]): number {
  if (nums.length === 0) return 0;
  const s = nums.slice().sort((a, b) => a - b);
  const mid = Math.floor(s.length / 2);
  return s.length % 2 === 1 ? s[mid] : Math.round((s[mid - 1] + s[mid]) / 2);
}

function statusBadge(run: MirrorHistoryEntry): { text: string; tone: "ok" | "warn" | "error" | "neutral" } {
  if (run.status === "aborted") return { text: "中止", tone: "neutral" };
  if (run.failed || run.status === "defeated") return { text: "失败", tone: "error" };
  if (run.complete === false) return { text: "残局", tone: "warn" };
  return { text: run.hardMode ? "困难" : "普通", tone: run.hardMode ? "warn" : "ok" };
}

export function StatsPage() {
  const range = signal("10");
  const mode = signal("all");
  const teamId = signal("all");
  const viewTab = signal("runs");
  const selectedRun = signal<MirrorHistoryEntry | null>(null);
  const clearConfirmOpen = signal(false);

  const filtered = () => {
    const list = mirrorHistory().filter((r) => {
      if (mode() === "hard" && !r.hardMode) return false;
      if (mode() === "normal" && r.hardMode) return false;
      if (teamId() !== "all" && r.teamId !== teamId()) return false;
      return true;
    });
    return range() === "all" ? list : list.slice(0, Number(range()));
  };

  // Only complete cleared runs feed speed/median/best/worst/efficiency metrics.
  const completeRuns = () =>
    filtered().filter(
      (r) => !r.failed && r.status !== "aborted" && r.complete !== false && r.totalSeconds > 0,
    );

  // Aborted runs are excluded from pass rate denominator.
  const passEligible = () => filtered().filter((r) => r.status !== "aborted");
  const clearedCount = () => filtered().filter((r) => !r.failed && r.status !== "aborted").length;

  const avgSec = () => {
    const list = completeRuns();
    if (list.length === 0) return 0;
    return Math.round(list.reduce((s, r) => s + r.totalSeconds, 0) / list.length);
  };
  const medianSec = () => medianOf(completeRuns().map((r) => r.totalSeconds));
  const recent5Avg = () => {
    const list = completeRuns().slice(0, 5);
    if (list.length === 0) return 0;
    return Math.round(list.reduce((s, r) => s + r.totalSeconds, 0) / list.length);
  };
  const recent10Avg = () => {
    const list = completeRuns().slice(0, 10);
    if (list.length === 0) return 0;
    return Math.round(list.reduce((s, r) => s + r.totalSeconds, 0) / list.length);
  };
  const bestSec = () => {
    const list = completeRuns();
    if (list.length === 0) return 0;
    return Math.min(...list.map((r) => r.totalSeconds));
  };
  const worstSec = () => {
    const list = completeRuns();
    if (list.length === 0) return 0;
    return Math.max(...list.map((r) => r.totalSeconds));
  };
  const passRate = () => {
    const denom = passEligible().length;
    if (denom === 0) return 0;
    return Math.round((clearedCount() / denom) * 100);
  };

  const passCoinsTotal = () => filtered().reduce((s, r) => s + (r.passCoins ?? 0), 0);
  const coinsPerHour = () => {
    const list = completeRuns();
    const sumSec = list.reduce((s, r) => s + r.totalSeconds, 0);
    if (sumSec <= 0) return 0;
    const sumCoins = list.reduce((s, r) => s + (r.passCoins ?? 0), 0);
    return Math.round((sumCoins * 3600) / sumSec);
  };
  const runsPerHour = () => {
    const avg = avgSec();
    return avg > 0 ? (3600 / avg).toFixed(2) : "--";
  };
  const shopAvgSec = () => {
    const list = completeRuns();
    const totalShop = list.reduce((s, r) => s + r.shopSeconds, 0);
    const totalCnt = list.reduce((s, r) => s + (r.shopCount ?? 0), 0);
    if (totalCnt > 0) return Math.round(totalShop / totalCnt);
    if (list.length > 0 && totalShop > 0) return Math.round(totalShop / list.length);
    return 0;
  };
  const battleAvgSec = () => {
    const list = completeRuns();
    const totalBattle = list.reduce((s, r) => s + r.battleSeconds, 0);
    const totalCnt = list.reduce((s, r) => s + (r.battleCount ?? 0), 0);
    if (totalCnt > 0) return Math.round(totalBattle / totalCnt);
    return 0;
  };

  const totalPhaseSec = () =>
    Math.max(1, completeRuns().reduce((s, r) => s + r.totalSeconds, 0));

  const teamItems = () => {
    const seen = new Set<string>();
    const out: { value: string; title: string }[] = [{ value: "all", title: "全部队伍" }];
    for (const t of teams()) {
      seen.add(t.id);
      out.push({ value: t.id, title: `#${String(t.number).padStart(2, "0")} ${t.name}` });
    }
    for (const r of mirrorHistory()) {
      if (!seen.has(r.teamId)) {
        seen.add(r.teamId);
        out.push({ value: r.teamId, title: r.teamName });
      }
    }
    return out;
  };

  const floorAvgs = () => {
    const sums = [0, 0, 0, 0, 0];
    const shops = [0, 0, 0, 0, 0];
    const cnts = [0, 0, 0, 0, 0];
    for (const r of filtered()) {
      if (!r.floors) continue;
      for (const fl of r.floors) {
        if (!fl.complete || fl.total_s <= 0 || fl.floor < 1 || fl.floor > 5) continue;
        const i = fl.floor - 1;
        sums[i] += fl.total_s;
        shops[i] += fl.shop_s;
        cnts[i] += 1;
      }
    }
    const maxAvg = Math.max(
      1,
      ...sums.map((s, i) => (cnts[i] > 0 ? s / cnts[i] : 0)),
    );
    return [1, 2, 3, 4, 5].map((floor, i) => {
      const avg = cnts[i] > 0 ? Math.round(sums[i] / cnts[i]) : 0;
      const shopAvg = cnts[i] > 0 ? Math.round(shops[i] / cnts[i]) : 0;
      return {
        floor,
        samples: cnts[i],
        avgSec: avg,
        shopAvgSec: shopAvg,
        pct: avg > 0 ? Math.round((avg / maxAvg) * 100) : 0,
      };
    });
  };

  const teamRows = () => {
    const map = new Map<
      string,
      {
        key: string;
        name: string;
        total: number;
        cleared: number;
        defeated: number;
        complete: number;
        durSum: number;
        best: number;
        coins: number;
        shopSum: number;
        shopCnt: number;
        battleSum: number;
        battleCnt: number;
      }
    >();
    for (const r of filtered()) {
      const cur = map.get(r.teamId) ?? {
        key: r.teamId,
        name: r.teamName,
        total: 0,
        cleared: 0,
        defeated: 0,
        complete: 0,
        durSum: 0,
        best: 0,
        coins: 0,
        shopSum: 0,
        shopCnt: 0,
        battleSum: 0,
        battleCnt: 0,
      };
      cur.total += 1;
      if (r.status !== "aborted") {
        if (r.failed || r.status === "defeated") cur.defeated += 1;
        else cur.cleared += 1;
      }
      cur.coins += r.passCoins ?? 0;
      if (!r.failed && r.status !== "aborted" && r.complete !== false && r.totalSeconds > 0) {
        cur.complete += 1;
        cur.durSum += r.totalSeconds;
        if (cur.best === 0 || r.totalSeconds < cur.best) cur.best = r.totalSeconds;
        cur.shopSum += r.shopSeconds;
        cur.shopCnt += r.shopCount ?? 0;
        cur.battleSum += r.battleSeconds;
        cur.battleCnt += r.battleCount ?? 0;
      }
      map.set(r.teamId, cur);
    }
    return Array.from(map.values())
      .map((t) => ({
        ...t,
        passRate: t.cleared + t.defeated > 0 ? Math.round((t.cleared / (t.cleared + t.defeated)) * 100) : 0,
        avgSec: t.complete > 0 ? Math.round(t.durSum / t.complete) : 0,
        shopAvgSec: t.shopCnt > 0 ? Math.round(t.shopSum / t.shopCnt) : 0,
        battleAvgSec: t.battleCnt > 0 ? Math.round(t.battleSum / t.battleCnt) : 0,
      }))
      .sort((a, b) => b.total - a.total);
  };

  const chartData = () =>
    filtered()
      .slice()
      .reverse()
      .map((r, i) => ({
        idx: `#${i + 1}`,
        battleSeconds: r.battleSeconds,
        eventSeconds: r.eventSeconds,
        shopSeconds: r.shopSeconds,
        findRoadSeconds: r.findRoadSeconds,
        otherSeconds: r.otherSeconds,
      }));

  const resetNote = () => statsSummary()?.reset_note ?? "游戏日按 05:00 (UTC+8) 重置";

  return (
    <View class="flex-1 min-h-0 flex-col">
      {/* Toolbar */}
      <View class="px-3.5 py-2 bg-card/55 border-b border-border/80 flex-row flex-wrap items-center justify-between gap-2 shrink-0">
        <View class="flex-row flex-wrap items-center gap-2">
          <SegmentedPills
            items={[
              { value: "5", label: "5 次" },
              { value: "10", label: "10 次" },
              { value: "30", label: "30 次" },
              { value: "all", label: "全部" },
            ]}
            value={range()}
            onChange={(v) => range.set(v)}
          />
          <SegmentedPills
            items={[
              { value: "all", label: "全部" },
              { value: "hard", label: "困难" },
              { value: "normal", label: "普通" },
            ]}
            value={mode()}
            onChange={(v) => mode.set(v)}
          />
          <SegmentedPills
            testID="stats-view-switch"
            items={[
              { value: "runs", label: "按轮" },
              { value: "days", label: "按天" },
              { value: "teams", label: "按队伍" },
            ]}
            value={viewTab()}
            onChange={(v) => viewTab.set(v)}
          />
        </View>
        <View class="flex-row flex-wrap items-center gap-1.5">
          <SelectBox
            items={teamItems()}
            value={teamId()}
            triggerClass="w-[144px]"
            onChange={(v) => teamId.set(v)}
          />
          <If when={dataMode() === "real"}>
            <ActionButton
              label={statsLoading() ? "刷新中" : "刷新"}
              size="xs"
              variant="secondary"
              disabled={statsLoading()}
              onPress={() => void refreshStats()}
            />
          </If>
          <ActionButton
            testID="stats-export-csv-btn"
            label="导出 CSV"
            size="xs"
            variant="secondary"
            onPress={() => void exportStatsCsv()}
          />
          <ActionButton
            testID="stats-clear-btn"
            label="清空"
            size="xs"
            variant="ghost"
            onPress={() => clearConfirmOpen.set(true)}
          />
        </View>
      </View>

      <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3.5 pb-6">
        {/* KPI Row */}
        <View class="flex-row flex-wrap gap-2">
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[105px] px-3 py-2 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">镜牢次数</Text>
            <Text class="text-[18px] leading-[24px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {String(filtered().length)}
            </Text>
            <Text class="text-[10px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`完整 ${completeRuns().length} · ${runsPerHour()}/h`}
            </Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[125px] px-3 py-2 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">均值 / P50</Text>
            <Text class="text-[18px] leading-[24px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {avgSec() > 0 ? `${formatElapsed(avgSec())} / ${formatElapsed(medianSec())}` : "--"}
            </Text>
            <Text class="text-[10px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`近5 ${recent5Avg() > 0 ? formatElapsed(recent5Avg()) : "--"} · 近10 ${recent10Avg() > 0 ? formatElapsed(recent10Avg()) : "--"}`}
            </Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[115px] px-3 py-2 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">最快 / 最慢</Text>
            <Text class="text-[18px] leading-[24px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {bestSec() > 0 ? `${formatElapsed(bestSec())} / ${formatElapsed(worstSec())}` : "--"}
            </Text>
            <Text class="text-[10px] text-muted-foreground">仅计完整 5 层局</Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[95px] px-3 py-2 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">通关率</Text>
            <Text class="text-[18px] leading-[24px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`${passRate()}%`}
            </Text>
            <Text class="text-[10px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`${clearedCount()}/${passEligible().length}（不含中止）`}
            </Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[105px] px-3 py-2 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">通行证经验</Text>
            <Text class="text-[18px] leading-[24px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`${passCoinsTotal()}`}
            </Text>
            <Text class="text-[10px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`${coinsPerHour() > 0 ? `${coinsPerHour()} XP/h` : "--"}`}
            </Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[105px] px-3 py-2 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">商店次均</Text>
            <Text class="text-[18px] leading-[24px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {shopAvgSec() > 0 ? formatElapsed(shopAvgSec()) : "--"}
            </Text>
            <Text class="text-[10px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`战斗次均 ${battleAvgSec() > 0 ? formatElapsed(battleAvgSec()) : "--"}`}
            </Text>
          </View>
        </View>

        <Text class="px-0.5 text-[11px] text-muted-foreground">{resetNote()}</Text>

        {/* View: 按轮 (default) */}
        <If when={viewTab() === "runs"}>
          <SectionBlock>
            <View class="flex-row flex-wrap items-center justify-between gap-2 px-0.5">
              <Text class="text-[12px] text-muted-foreground">最近镜牢耗时分布（秒）</Text>
              <View class="flex-row flex-wrap items-center gap-2.5">
                <Each of={PHASE_SERIES} key={(s) => s.key}>
                  {(series) => (
                    <View class="flex-row items-center gap-1">
                      <View class={`size-2 rounded-[2px] ${series().bar}`} />
                      <Text class="text-[11px] text-muted-foreground">{series().label}</Text>
                    </View>
                  )}
                </Each>
              </View>
            </View>
            <View class={`${GROUP_CARD_CLASS} p-3 h-[210px]`}>
              <If
                when={chartData().length > 0}
                else={
                  <View class="flex-1 items-center justify-center">
                    <Text class="text-[12px] text-muted-foreground">暂无镜牢统计记录</Text>
                  </View>
                }
              >
                <Plot
                  data={chartData()}
                  xScale={{ type: "band", paddingInner: 0.32, paddingOuter: 0.16 }}
                  yScale={{ type: "linear" }}
                  appearGeneration={1}
                  motion={{
                    appear: { duration: 400, easing: "easeOut" },
                    update: { duration: 240, easing: "easeOut" },
                    enter: { duration: 120, easing: "easeOut" },
                    exit: { duration: 120, easing: "easeOut" },
                  }}
                  class="flex-1"
                >
                  <Grid />
                  <PlotAxis placement="left" ticks={4} />
                  <PlotAxis placement="bottom" />
                  <Each of={PHASE_SERIES} key={(s) => s.key}>
                    {(series) => <Bar stack="phase" value={series().key} stagger={28} class={series().fill} />}
                  </Each>
                </Plot>
              </If>
            </View>
          </SectionBlock>

          {/* Phase share bars + Floor avg bars side-by-side */}
          <View class="flex-row flex-wrap gap-3">
            <SectionBlock class="flex-1 min-w-[260px]">
              <Text class="px-0.5 text-[12px] text-muted-foreground">环节耗时占比（完整局）</Text>
              <View class={`${GROUP_CARD_CLASS} p-3 gap-2`}>
                <Each of={PHASE_SERIES} key={(s) => `share-${s.key}`}>
                  {(series) => {
                    const sec = () => completeRuns().reduce((sum, r) => sum + r[series().key], 0);
                    const pct = () => Math.round((sec() / totalPhaseSec()) * 100);
                    const cnt = () => {
                      const ck = series().countKey;
                      if (!ck) return null;
                      const sum = completeRuns().reduce((acc, r) => acc + (r[ck] ?? 0), 0);
                      return sum > 0 ? sum : null;
                    };
                    return (
                      <View class="flex-row items-center gap-2">
                        <Text class="w-9 text-[12px] text-muted-foreground">{series().label}</Text>
                        <View class="flex-1 h-2 rounded-full bg-foreground/[0.09] overflow-hidden">
                          <View class={`h-full rounded-full ${series().bar}`} style={{ width: `${pct()}%` }} />
                        </View>
                        <Text class="w-24 text-right text-[11px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                          {`${pct()}% · ${formatElapsed(sec())}${cnt() !== null ? ` (${cnt()})` : ""}`}
                        </Text>
                      </View>
                    );
                  }}
                </Each>
              </View>
            </SectionBlock>

            <SectionBlock class="flex-1 min-w-[240px]">
              <Text class="px-0.5 text-[12px] text-muted-foreground">1–5 层平均耗时（含商店）</Text>
              <View class={`${GROUP_CARD_CLASS} p-3 gap-2`}>
                <Each of={floorAvgs()} key={(f) => `fl-${f.floor}`}>
                  {(fl) => (
                    <View class="flex-row items-center gap-2">
                      <Text class="w-8 text-[12px] text-muted-foreground">{`F${fl().floor}`}</Text>
                      <View class="flex-1 h-2 rounded-full bg-foreground/[0.09] overflow-hidden">
                        <View class="h-full rounded-full bg-primary" style={{ width: `${fl().pct}%` }} />
                      </View>
                      <Text class="w-28 text-right text-[11px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {fl().samples > 0
                          ? `${formatElapsed(fl().avgSec)} · 店 ${fl().shopAvgSec}s`
                          : "暂无"}
                      </Text>
                    </View>
                  )}
                </Each>
              </View>
            </SectionBlock>
          </View>

          {/* Daily & recent runs (clickable for detail modal) */}
          <View class="flex-row flex-wrap gap-3">
            <SectionBlock class="flex-1 min-w-[240px]">
              <Text class="px-0.5 text-[12px] text-muted-foreground">每日统计</Text>
              <View class={GROUP_CARD_CLASS}>
                <Each of={dailyStats().slice(0, 7)} key={(d) => d.date}>
                  {(day, idx) => (
                    <View class={`flex-row items-center justify-between px-3.5 py-2 ${idx() > 0 ? ROW_DIVIDER_CLASS : ""}`}>
                      <Text class="text-[12px] font-medium text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {day().date}
                      </Text>
                      <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {`经验 ${day().exp} · 纽 ${day().thread} · 换饼 ${day().enkephalin ?? 0} · 镜牢 ${day().mirror}`}
                      </Text>
                    </View>
                  )}
                </Each>
              </View>
            </SectionBlock>

            <SectionBlock class="flex-1 min-w-[270px]">
              <Text class="px-0.5 text-[12px] text-muted-foreground">最近记录（点击查看详情）</Text>
              <View class={GROUP_CARD_CLASS}>
                <If
                  when={filtered().length > 0}
                  else={
                    <View class="px-3.5 py-4 items-center">
                      <Text class="text-[12px] text-muted-foreground">暂无记录</Text>
                    </View>
                  }
                >
                  <Each of={filtered().slice(0, 8)} key={(r) => r.id}>
                    {(run, idx) => {
                      const badge = () => statusBadge(run());
                      return (
                        <Button
                          testID={`stats-run-row-${run().id}`}
                          accessibilityLabel={`查看镜牢记录 ${run().teamName}`}
                          onPress={() => selectedRun.set(run())}
                          class={`flex-row items-center justify-between gap-2 px-3.5 py-2 hover:bg-foreground/[0.04] transition-colors ${idx() > 0 ? ROW_DIVIDER_CLASS : ""}`}
                        >
                          <View class="flex-row items-center gap-1.5 min-w-0 flex-1">
                            <StatusBadge
                              text={badge().text}
                              tone={badge().tone}
                              textClass="text-[10px] leading-[14px]"
                            />
                            <Text class="text-[12px] text-foreground" style={{ numberOfLines: 1 }}>
                              {`${run().teamName} · ${run().floorCount}层`}
                            </Text>
                          </View>
                          <View class="flex-row items-center gap-2 shrink-0">
                            <If when={(run().passCoins ?? 0) > 0}>
                              <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                                {`${run().passCoins} XP`}
                              </Text>
                            </If>
                            <Text class="text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                              {formatElapsed(run().totalSeconds)}
                            </Text>
                            <Text class="text-[11px] text-muted-foreground">›</Text>
                          </View>
                        </Button>
                      );
                    }}
                  </Each>
                </If>
              </View>
            </SectionBlock>
          </View>
        </If>

        {/* View: 按天 */}
        <If when={viewTab() === "days"}>
          <SectionBlock>
            <Text class="px-0.5 text-[12px] text-muted-foreground">每日统计（最近 14 个游戏日）</Text>
            <View class={GROUP_CARD_CLASS}>
              <View class="flex-row items-center px-3.5 py-2 bg-muted/55">
                <Text class="w-24 text-[11px] font-medium text-muted-foreground">游戏日</Text>
                <Text class="flex-1 text-[11px] font-medium text-muted-foreground">镜牢（胜/败）</Text>
                <Text class="w-24 text-[11px] font-medium text-muted-foreground">经验/纽/换饼</Text>
                <Text class="w-16 text-right text-[11px] font-medium text-muted-foreground">通行证</Text>
                <Text class="w-16 text-right text-[11px] font-medium text-muted-foreground">总时长</Text>
              </View>
              <Each of={dailyStats()} key={(d) => d.date}>
                {(day) => (
                  <View class={`flex-row items-center px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
                    <Text class="w-24 text-[12px] font-medium text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {day().date}
                    </Text>
                    <Text class="flex-1 text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {`${day().mirror}（${day().mirrorCleared ?? day().mirror}/${day().mirrorDefeated ?? 0}）`}
                    </Text>
                    <Text class="w-24 text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {`${day().exp} / ${day().thread} / ${day().enkephalin ?? 0}`}
                    </Text>
                    <Text class="w-16 text-right text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {`${day().passCoins ?? 0}`}
                    </Text>
                    <Text class="w-16 text-right text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {formatElapsed(day().durationSec ?? 0)}
                    </Text>
                  </View>
                )}
              </Each>
            </View>
          </SectionBlock>
        </If>

        {/* View: 按队伍 */}
        <If when={viewTab() === "teams"}>
          <SectionBlock>
            <Text class="px-0.5 text-[12px] text-muted-foreground">队伍对比（基于当前筛选范围）</Text>
            <View class={GROUP_CARD_CLASS}>
              <View class="flex-row items-center px-3.5 py-2 bg-muted/55">
                <Text class="flex-1 text-[11px] font-medium text-muted-foreground">队伍</Text>
                <Text class="w-12 text-right text-[11px] font-medium text-muted-foreground">次数</Text>
                <Text class="w-14 text-right text-[11px] font-medium text-muted-foreground">通关率</Text>
                <Text class="w-16 text-right text-[11px] font-medium text-muted-foreground">完整均值</Text>
                <Text class="w-16 text-right text-[11px] font-medium text-muted-foreground">最快</Text>
                <Text class="w-14 text-right text-[11px] font-medium text-muted-foreground">经验</Text>
                <Text class="w-16 text-right text-[11px] font-medium text-muted-foreground">商店次均</Text>
              </View>
              <If
                when={teamRows().length > 0}
                else={
                  <View class="px-3.5 py-4 items-center">
                    <Text class="text-[12px] text-muted-foreground">暂无队伍数据</Text>
                  </View>
                }
              >
                <Each of={teamRows()} key={(t) => t.key}>
                  {(row) => (
                    <View class={`flex-row items-center px-3.5 py-2 ${ROW_DIVIDER_CLASS}`}>
                      <Text class="flex-1 text-[12px] font-medium text-foreground" style={{ numberOfLines: 1 }}>
                        {row().name}
                      </Text>
                      <Text class="w-12 text-right text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {String(row().total)}
                      </Text>
                      <Text class="w-14 text-right text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {`${row().passRate}%`}
                      </Text>
                      <Text class="w-16 text-right text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {row().avgSec > 0 ? formatElapsed(row().avgSec) : "--"}
                      </Text>
                      <Text class="w-16 text-right text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {row().best > 0 ? formatElapsed(row().best) : "--"}
                      </Text>
                      <Text class="w-14 text-right text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {String(row().coins)}
                      </Text>
                      <Text class="w-16 text-right text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {row().shopAvgSec > 0 ? formatElapsed(row().shopAvgSec) : "--"}
                      </Text>
                    </View>
                  )}
                </Each>
              </If>
            </View>
          </SectionBlock>
        </If>
      </Scroll>

      {/* Run Detail Modal */}
      <CenteredDialog
        open={selectedRun() !== null}
        onOpenChange={(e) => {
          if (!e.open) selectedRun.set(null);
        }}
        testID="stats-run-detail-dialog"
        accessibilityLabel="镜牢单轮明细"
        class="w-[460px] p-4 gap-3"
      >
        <If when={selectedRun() !== null}>
          <View class="gap-3">
            <View class="flex-row items-center justify-between gap-2">
              <View class="flex-row items-center gap-2 min-w-0">
                <StatusBadge
                  text={statusBadge(selectedRun()!).text}
                  tone={statusBadge(selectedRun()!).tone}
                />
                <Text class="text-[14px] font-semibold text-foreground" style={{ numberOfLines: 1 }}>
                  {`${selectedRun()!.teamName} · ${selectedRun()!.completedAt}`}
                </Text>
              </View>
              <ActionButton label="关闭" size="xs" variant="ghost" onPress={() => selectedRun.set(null)} />
            </View>

            <View class="flex-row flex-wrap gap-2">
              <Text class="text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                {`总耗时 ${formatElapsed(selectedRun()!.totalSeconds)}`}
              </Text>
              <Text class="text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                {`· ${selectedRun()!.floorCount} 层 · ${selectedRun()!.passCoins ?? 0} 通行证经验`}
              </Text>
              <If when={(selectedRun()!.failFloor ?? 0) > 0}>
                <Text class="text-[12px] text-destructive" style={{ fontVariant: ["tabular-nums"] }}>
                  {`· 止步 F${selectedRun()!.failFloor}`}
                </Text>
              </If>
            </View>

            <View class={`${GROUP_CARD_CLASS} p-2.5 gap-1.5`}>
              <Each of={PHASE_SERIES} key={(p) => `dt-${p.key}`}>
                {(phase) => {
                  const sec = () => selectedRun()?.[phase().key] ?? 0;
                  const pct = () =>
                    Math.round((sec() / Math.max(1, selectedRun()?.totalSeconds ?? 1)) * 100);
                  const cnt = () => {
                    const ck = phase().countKey;
                    return ck ? selectedRun()?.[ck] ?? null : null;
                  };
                  return (
                    <View class="flex-row items-center gap-2">
                      <Text class="w-9 text-[11px] text-muted-foreground">{phase().label}</Text>
                      <View class="flex-1 h-1.5 rounded-full bg-foreground/[0.09] overflow-hidden">
                        <View class={`h-full rounded-full ${phase().bar}`} style={{ width: `${pct()}%` }} />
                      </View>
                      <Text class="w-28 text-right text-[11px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {`${formatElapsed(sec())} (${pct()}%)${cnt() !== null ? ` · ${cnt()}次` : ""}`}
                      </Text>
                    </View>
                  );
                }}
              </Each>
            </View>

            <If when={(selectedRun()!.floors?.length ?? 0) > 0}>
              <View class={GROUP_CARD_CLASS}>
                <Each of={selectedRun()!.floors ?? []} key={(fl) => `dfl-${fl.floor}`}>
                  {(fl, idx) => (
                    <View class={`flex-row items-center justify-between px-3 py-1.5 ${idx() > 0 ? ROW_DIVIDER_CLASS : ""}`}>
                      <Text class="text-[11px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {`F${fl().floor} · ${fl().pack || "未知卡包"}${fl().complete ? "" : "（不完整）"}`}
                      </Text>
                      <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                        {`${formatElapsed(fl().total_s)} · 店 ${Math.round(fl().shop_s)}s`}
                      </Text>
                    </View>
                  )}
                </Each>
              </View>
            </If>

            <If when={(selectedRun()!.screenshotIntervalMs ?? 0) > 0 || (selectedRun()!.mouseActionIntervalMs ?? 0) > 0}>
              <Text class="text-[11px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                {`操作节奏：截图 ${selectedRun()!.screenshotIntervalMs ?? "-"}ms · 点击 ${selectedRun()!.mouseActionIntervalMs ?? "-"}ms`}
              </Text>
            </If>
          </View>
        </If>
      </CenteredDialog>

      {/* Clear Confirmation Modal */}
      <CenteredDialog
        open={clearConfirmOpen()}
        onOpenChange={(e) => clearConfirmOpen.set(e.open)}
        testID="stats-clear-dialog"
        accessibilityLabel="确认清空统计记录"
        class="w-[380px] p-4 gap-3"
      >
        <Text class="text-[14px] font-semibold text-foreground">清空刷取统计记录？</Text>
        <Text class="text-[12px] text-muted-foreground">
          此操作将删除所有已记录的镜牢与日常刷取统计（不影响性能监控日志）。
        </Text>
        <View class="flex-row items-center justify-end gap-2">
          <ActionButton label="取消" size="sm" variant="secondary" onPress={() => clearConfirmOpen.set(false)} />
          <ActionButton
            testID="stats-clear-confirm-btn"
            label="确认清空"
            size="sm"
            variant="destructive"
            onPress={() => {
              clearConfirmOpen.set(false);
              void clearStatsHistory();
            }}
          />
        </View>
      </CenteredDialog>
    </View>
  );
}
