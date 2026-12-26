import type { AutoPMode, SkillBias, SinnerLoadout, StrategyId, TeamStrategyConfig } from "./types";

export interface StrategyDefinition {
  id: StrategyId;
  name: string;
  shortLabel: string;
  badgeTone: "neutral" | "info" | "ok" | "warn" | "error";
  description: string;
  recommendedFor: string;
  caution?: string;
  defaults: TeamStrategyConfig;
}

export const BUILTIN_STRATEGIES: readonly StrategyDefinition[] = [
  {
    id: "standard_winrate",
    name: "常规胜率 P",
    shortLabel: "胜率P",
    badgeTone: "neutral",
    description: "每回合直接按胜率 P + Enter，优先确保拼点胜利，容错最稳。",
    recommendedFor: "镜牢道中、充能队、血雾流血、日常开荒",
    defaults: {
      strategyId: "standard_winrate",
      autoPMode: "winrate",
      skillBias: "auto",
      normalDefenseTurns: 0,
      focusedDefenseTurns: 0,
      soloFallbackTurns: 5,
      avoidUnknownEvents: false,
      defeatLimit: 5,
    },
  },
  {
    id: "fast_damage_p",
    name: "极速伤害 P",
    shortLabel: "伤害P",
    badgeTone: "info",
    description: "连按两次 P 切换伤害优先，优先倾泻高伤技能与弱点打击，压缩战斗回合。",
    recommendedFor: "高练度经验本 / 纽本速刷、成型呼吸/破裂/血雾碾压局",
    caution: "拼点优势不足时易吃伤，低练度开荒不建议启用。",
    defaults: {
      strategyId: "fast_damage_p",
      autoPMode: "damage",
      skillBias: "auto",
      normalDefenseTurns: 0,
      focusedDefenseTurns: 0,
      soloFallbackTurns: 5,
      avoidUnknownEvents: false,
      defeatLimit: 5,
    },
  },
  {
    id: "prioritize_s3",
    name: "优先三技能",
    shortLabel: "优先S3",
    badgeTone: "ok",
    description: "普通链战优先拖拽三技能，失败时安全回退 P + Enter。",
    recommendedFor: "商店已换三技能的明镜止水/福袋呼吸队、黑兽/菜刀爆发队",
    defaults: {
      strategyId: "prioritize_s3",
      autoPMode: "winrate",
      skillBias: "prioritize_s3",
      normalDefenseTurns: 0,
      focusedDefenseTurns: 0,
      soloFallbackTurns: 5,
      avoidUnknownEvents: false,
      defeatLimit: 5,
    },
  },
  {
    id: "avoid_s3",
    name: "避免三技能",
    shortLabel: "避免S3",
    badgeTone: "neutral",
    description: "普通链战避开三技能，留给 Boss/混乱目标或避免长动画拖节奏。",
    recommendedFor: "需保留 S3 控层/防自耗队伍、长动画 S3 降耗速刷",
    defaults: {
      strategyId: "avoid_s3",
      autoPMode: "winrate",
      skillBias: "avoid_s3",
      normalDefenseTurns: 0,
      focusedDefenseTurns: 0,
      soloFallbackTurns: 5,
      avoidUnknownEvents: false,
      defeatLimit: 5,
    },
  },
  {
    id: "first_turn_defense",
    name: "首回合守备",
    shortLabel: "首回合守",
    badgeTone: "warn",
    description: "每场第 1 回合全员守备，第 2 回合起恢复自动战斗。",
    recommendedFor: "君主鸿璐+黑兽开局攒资源/防集火、低练度队伍扛开局红字",
    defaults: {
      strategyId: "first_turn_defense",
      autoPMode: "winrate",
      skillBias: "auto",
      normalDefenseTurns: 1,
      focusedDefenseTurns: 1,
      soloFallbackTurns: 5,
      avoidUnknownEvents: false,
      defeatLimit: 5,
    },
  },
  {
    id: "opening_defense_split",
    name: "分战型开局守备",
    shortLabel: "分战守备",
    badgeTone: "warn",
    description: "区分普通战与集中遭遇战分别设定前 N 回合守备（用于慢热单通/主核启动）。",
    recommendedFor: "绝望罗（泪锋之剑，常规1T/集中2T）、慢热单核人格",
    defaults: {
      strategyId: "opening_defense_split",
      autoPMode: "winrate",
      skillBias: "auto",
      normalDefenseTurns: 1,
      focusedDefenseTurns: 2,
      soloFallbackTurns: 5,
      avoidUnknownEvents: true,
      defeatLimit: 1,
    },
  },
  {
    id: "all_defense",
    name: "全程守备",
    shortLabel: "全守备",
    badgeTone: "info",
    description: "每回合全员使用守备技能。",
    recommendedFor: "震颤-快感真伤流（靠守备触发饰品真伤清场）、无限战斗挂机",
    defaults: {
      strategyId: "all_defense",
      autoPMode: "winrate",
      skillBias: "auto",
      normalDefenseTurns: 99,
      focusedDefenseTurns: 99,
      soloFallbackTurns: 5,
      avoidUnknownEvents: false,
      defeatLimit: 5,
    },
  },
  {
    id: "ryoshu_pseudo_solo",
    name: "蜘蛛巢良秀假单通",
    shortLabel: "良秀假单通",
    badgeTone: "error",
    description: "动态识别存活人数并守备献祭队友（配合赤红纠缠蜘蛛巢做单调账本），剩良秀后切自动战斗；事件避开 ??? 防诅咒饰品，全灭 1 次即重开。",
    recommendedFor: "蜘蛛巢普牢 7/10 人、困牢 12 人、经验本 8 人、纽本 7 人",
    caution: "献祭顺序是反的：良秀守备天杀优先击杀「编队顺序最靠后」的蜘蛛巢队友（辛克莱固定最后）。",
    defaults: {
      strategyId: "ryoshu_pseudo_solo",
      autoPMode: "winrate",
      skillBias: "auto",
      normalDefenseTurns: 0,
      focusedDefenseTurns: 0,
      soloFallbackTurns: 5,
      avoidUnknownEvents: true,
      defeatLimit: 1,
    },
  },
];

export const STRATEGY_BY_ID: Record<StrategyId, StrategyDefinition> = Object.fromEntries(
  BUILTIN_STRATEGIES.map((s) => [s.id, s]),
) as Record<StrategyId, StrategyDefinition>;

export const AUTO_P_ITEMS: readonly { value: AutoPMode; label: string }[] = [
  { value: "winrate", label: "胜率 P" },
  { value: "damage", label: "伤害 P" },
];

export const SKILL_BIAS_ITEMS: readonly { value: SkillBias; label: string }[] = [
  { value: "auto", label: "默认" },
  { value: "prioritize_s3", label: "优先 S3" },
  { value: "avoid_s3", label: "避免 S3" },
];

export function defaultStrategyConfig(id: StrategyId = "standard_winrate"): TeamStrategyConfig {
  return { ...STRATEGY_BY_ID[id].defaults };
}

export interface StrategyValidation {
  errors: string[];
  warnings: string[];
}

export function validateTeamForStrategy(
  strategyId: StrategyId,
  loadouts: readonly SinnerLoadout[],
): StrategyValidation {
  const errors: string[] = [];
  const warnings: string[] = [];
  const deployed = loadouts.filter((s) => s.order > 0).sort((a, b) => a.order - b.order);

  if (deployed.length === 0) {
    errors.push("至少需要选择 1 名出战罪人。");
    return { errors, warnings };
  }

  if (strategyId === "ryoshu_pseudo_solo") {
    const ryoshu = deployed.find((s) => s.sinnerId === 4);
    if (!ryoshu) {
      errors.push("蜘蛛巢良秀假单通队伍必须包含良秀（#04）。");
    } else if (ryoshu.order !== 1) {
      warnings.push(`建议将良秀设为顺位 #1（当前为 #${ryoshu.order}）。`);
    }
    if (deployed.length < 3) {
      errors.push("蜘蛛巢良秀假单通至少需要良秀和另外 2 名献祭队友（共 ≥3 人）。");
    }
    if (deployed.length >= 2) {
      const last = deployed[deployed.length - 1]!;
      if (last.sinnerId === 10) {
        warnings.push("辛克莱（小指子辈）具有最低被杀优先级，放在末尾不会最先献祭，建议把鸿璐等先死位放后。");
      }
      warnings.push("献祭顺序提示：靠后的蜘蛛巢队友会先被良秀守备击杀（辛克莱固定最后）。");
    }
  }

  return { errors, warnings };
}
