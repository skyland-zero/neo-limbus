import { Scroll, signal, Text, View } from "nsh";
import { Bar, Grid, Plot, PlotAxis } from "nsh/base/plot";
import { dailyStats, formatElapsed, mirrorHistory, teams } from "../store";
import {
  GROUP_CARD_CLASS,
  ROW_DIVIDER_CLASS,
  SectionBlock,
  SegmentedPills,
  SelectBox,
  StatusBadge,
} from "./ui";

const PHASE_SERIES = [
  { key: "battleSeconds" as const, label: "战斗", fill: "fill-chart-1", bar: "bg-chart-1" },
  { key: "eventSeconds" as const, label: "事件", fill: "fill-chart-2", bar: "bg-chart-2" },
  { key: "shopSeconds" as const, label: "商店", fill: "fill-chart-3", bar: "bg-chart-3" },
  { key: "findRoadSeconds" as const, label: "找路", fill: "fill-chart-4", bar: "bg-chart-4" },
  { key: "otherSeconds" as const, label: "其他", fill: "fill-chart-5", bar: "bg-chart-5" },
];

export function StatsPage() {
  const range = signal("10");
  const mode = signal("all");
  const teamId = signal("all");

  const filtered = () => {
    const list = mirrorHistory().filter((r) => {
      if (mode() === "hard" && !r.hardMode) return false;
      if (mode() === "normal" && r.hardMode) return false;
      if (teamId() !== "all" && r.teamId !== teamId()) return false;
      return true;
    });
    return range() === "all" ? list : list.slice(0, Number(range()));
  };

  const completed = () => filtered().filter((r) => !r.failed);
  const avgSec = () => {
    const list = completed();
    if (list.length === 0) return 0;
    return Math.round(list.reduce((s, r) => s + r.totalSeconds, 0) / list.length);
  };
  const recent5Avg = () => {
    const list = completed().slice(0, 5);
    if (list.length === 0) return 0;
    return Math.round(list.reduce((s, r) => s + r.totalSeconds, 0) / list.length);
  };
  const passRate = () => {
    const list = filtered();
    if (list.length === 0) return 0;
    return Math.round((completed().length / list.length) * 100);
  };

  const totalPhaseSec = () =>
    Math.max(1, completed().reduce((s, r) => s + r.totalSeconds, 0));

  const teamItems = () => [
    { value: "all", title: "全部队伍" },
    ...teams().map((t) => ({ value: t.id, title: `#${String(t.number).padStart(2, "0")} ${t.name}` })),
  ];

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

  return (
    <View class="flex-1 min-h-0 flex-col">
      <View class="px-3.5 py-2 bg-white/25 dark:bg-white/[0.02] border-b border-black/[0.06] dark:border-white/[0.08] flex-row flex-wrap items-center justify-between gap-2 shrink-0">
        <View class="flex-row flex-wrap items-center gap-2">
          <SegmentedPills
            items={[
              { value: "5", label: "5 次" },
              { value: "10", label: "10 次" },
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
        </View>
        <SelectBox
          items={teamItems()}
          value={teamId()}
          triggerClass="w-[152px]"
          onChange={(v) => teamId.set(v)}
        />
      </View>

      <Scroll class="flex-1 min-h-0" contentClass="p-3.5 gap-3.5 pb-6">
        {/* KPI Row */}
        <View class="flex-row flex-wrap gap-2.5">
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[120px] px-3.5 py-2.5 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">镜牢次数</Text>
            <Text class="text-[20px] leading-[26px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {String(filtered().length)}
            </Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[120px] px-3.5 py-2.5 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">平均用时</Text>
            <Text class="text-[20px] leading-[26px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {avgSec() > 0 ? formatElapsed(avgSec()) : "--"}
            </Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[120px] px-3.5 py-2.5 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">最近 5 次均值</Text>
            <Text class="text-[20px] leading-[26px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {recent5Avg() > 0 ? formatElapsed(recent5Avg()) : "--"}
            </Text>
          </View>
          <View class={`${GROUP_CARD_CLASS} flex-1 min-w-[120px] px-3.5 py-2.5 gap-0.5`}>
            <Text class="text-[11px] text-muted-foreground">通关率</Text>
            <Text class="text-[20px] leading-[26px] font-semibold text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
              {`${passRate()}%`}
            </Text>
          </View>
        </View>

        {/* Stacked bar chart */}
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
            <Plot
              data={chartData()}
              xScale={{ type: "band", paddingInner: 0.32, paddingOuter: 0.16 }}
              yScale={{ type: "linear" }}
              class="flex-1"
            >
              <Grid />
              <PlotAxis placement="left" ticks={4} />
              <PlotAxis placement="bottom" />
              <Each of={PHASE_SERIES} key={(s) => s.key}>
                {(series) => (
                  <Bar
                    stack="phase"
                    value={series().key}
                    class={series().fill}
                  />
                )}
              </Each>
            </Plot>
          </View>
        </SectionBlock>

        {/* Phase share bars */}
        <SectionBlock>
          <Text class="px-0.5 text-[12px] text-muted-foreground">环节耗时占比</Text>
          <View class={`${GROUP_CARD_CLASS} p-3 gap-2`}>
            <Each of={PHASE_SERIES} key={(s) => `share-${s.key}`}>
              {(series) => {
                const sec = () => completed().reduce((sum, r) => sum + r[series().key], 0);
                const pct = () => Math.round((sec() / totalPhaseSec()) * 100);
                return (
                  <View class="flex-row items-center gap-2.5">
                    <Text class="w-10 text-[12px] text-muted-foreground">{series().label}</Text>
                    <View class="flex-1 h-2 rounded-full bg-black/[0.06] dark:bg-white/[0.08] overflow-hidden">
                      <View class={`h-full rounded-full ${series().bar}`} style={{ width: `${pct()}%` }} />
                    </View>
                    <Text class="w-10 text-right text-[12px] text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {`${pct()}%`}
                    </Text>
                  </View>
                );
              }}
            </Each>
          </View>
        </SectionBlock>

        {/* Daily & recent runs */}
        <View class="flex-row flex-wrap gap-3">
          <SectionBlock class="flex-1 min-w-[220px]">
            <Text class="px-0.5 text-[12px] text-muted-foreground">每日统计</Text>
            <View class={GROUP_CARD_CLASS}>
              <Each of={dailyStats()} key={(d) => d.date}>
                {(day, idx) => (
                  <View class={`flex-row items-center justify-between px-3.5 py-2 ${idx() > 0 ? ROW_DIVIDER_CLASS : ""}`}>
                    <Text class="text-[12px] font-medium text-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {day().date}
                    </Text>
                    <Text class="text-[12px] text-muted-foreground" style={{ fontVariant: ["tabular-nums"] }}>
                      {`经验 ${day().exp} · 纽 ${day().thread} · 镜牢 ${day().mirror}`}
                    </Text>
                  </View>
                )}
              </Each>
            </View>
          </SectionBlock>

          <SectionBlock class="flex-1 min-w-[260px]">
            <Text class="px-0.5 text-[12px] text-muted-foreground">最近记录</Text>
            <View class={GROUP_CARD_CLASS}>
              <Each of={filtered().slice(0, 6)} key={(r) => r.id}>
                {(run, idx) => (
                  <View class={`flex-row items-center justify-between gap-2 px-3.5 py-2 ${idx() > 0 ? ROW_DIVIDER_CLASS : ""}`}>
                    <View class="flex-row items-center gap-1.5 min-w-0 flex-1">
                      <StatusBadge
                        text={run().failed ? "失败" : run().hardMode ? "困难" : "普通"}
                        tone={run().failed ? "error" : run().hardMode ? "warn" : "ok"}
                        textClass="text-[10px] leading-[14px]"
                      />
                      <Text class="text-[12px] text-foreground" style={{ numberOfLines: 1 }}>
                        {`${run().teamName} · ${run().floorCount}层`}
                      </Text>
                    </View>
                    <Text class="text-[12px] text-muted-foreground shrink-0" style={{ fontVariant: ["tabular-nums"] }}>
                      {formatElapsed(run().totalSeconds)}
                    </Text>
                  </View>
                )}
              </Each>
            </View>
          </SectionBlock>
        </View>
      </Scroll>
    </View>
  );
}
