import {
  SYSTEM_NAMES,
  type DailyStatEntry,
  type MirrorHistoryEntry,
  type OptionChoice,
  type SystemName,
  type TaskGroup,
  type TaskMeta,
  type TeamMirrorConfig,
  type TeamPreset,
  type TeamRecord,
  type ThemePack,
} from "./types";

export const GROUP_ORDER: readonly TaskGroup[] = [
  "镜牢与战斗",
  "日常与资源",
  "工具与控制",
];

export const SYSTEM_LABELS: Record<SystemName, string> = {
  burn: "燃烧",
  bleed: "流血",
  tremor: "震颤",
  rupture: "破裂",
  sinking: "沉沦",
  poise: "呼吸",
  charge: "充能",
  slash: "斩击",
  pierce: "突刺",
  blunt: "打击",
};

export const SINNERS: readonly { id: string; name: string }[] = [
  { id: "yi_sang", name: "李箱" },
  { id: "faust", name: "浮士德" },
  { id: "don_quixote", name: "堂吉诃德" },
  { id: "ryoshu", name: "良秀" },
  { id: "meursault", name: "默尔索" },
  { id: "hong_lu", name: "鸿璐" },
  { id: "heathcliff", name: "希斯克利夫" },
  { id: "ishmael", name: "以实玛利" },
  { id: "rodion", name: "罗佳" },
  { id: "sinclair", name: "辛克莱" },
  { id: "outis", name: "奥提斯" },
  { id: "gregor", name: "格里高尔" },
];

export const SINNER_NAME_MAP: Record<string, string> = Object.fromEntries(
  SINNERS.map((s) => [s.id, s.name]),
);

export const AFTER_EXIT_ACTIONS: readonly OptionChoice[] = [
  { value: "exit_game", label: "退出游戏" },
  { value: "close_viewer", label: "退出远程窗口" },
  { value: "logoff_child", label: "注销子会话" },
  { value: "exit_app", label: "退出 Neo Limbus" },
];

export const AFTER_POWER_ACTIONS: readonly OptionChoice[] = [
  { value: "none", label: "无动作" },
  { value: "sleep", label: "睡眠" },
  { value: "hibernate", label: "休眠" },
  { value: "lock", label: "锁屏" },
  { value: "shutdown", label: "关机" },
];

const COUNTS_0_4: OptionChoice[] = ["0", "1", "2", "3", "4"].map((v) => ({
  value: v,
  label: `×${v}`,
}));

const COUNTS_1_5: OptionChoice[] = ["1", "2", "3", "4", "5"].map((v) => ({
  value: v,
  label: `${v} 轮`,
}));

const COUNTS_0_10: OptionChoice[] = Array.from({ length: 11 }, (_, i) => ({
  value: String(i),
  label: String(i),
}));

const COUNTS_1_10: OptionChoice[] = Array.from({ length: 10 }, (_, i) => ({
  value: String(i + 1),
  label: String(i + 1),
}));

export const ROUTE_CHOICES: readonly OptionChoice[] = [
  { value: "default", label: "默认速刷路线" },
  { value: "shop_priority", label: "优先商店与合成" },
  { value: "event_priority", label: "优先事件与饰品" },
  { value: "min_battle", label: "最少非 Boss 战斗" },
];

export const SHOP_STRATEGY_CHOICES: readonly OptionChoice[] = [
  { value: "balanced", label: "均衡购物（推荐）" },
  { value: "aggressive_fuse", label: "激进四级合成" },
  { value: "save_cost", label: "省钱只买核心饰品" },
  { value: "skip_shop", label: "尽量跳过商店" },
];

export const REWARD_PRIORITY_CHOICES: readonly OptionChoice[] = [
  { value: "system_first", label: "优先本体系饰品" },
  { value: "cost_first", label: "优先星光 / 经费" },
  { value: "tier_first", label: "优先高阶饰品" },
];

export function createTasks(teamChoices: () => OptionChoice[]): TaskMeta[] {
  const teamOpt = (
    key: string,
    label: string,
    defaultValue = "1",
    section = "常规",
    advanced = false,
  ) => ({
    key,
    label,
    kind: "select" as const,
    defaultValue,
    section,
    advanced,
    summary: false,
    choices: teamChoices,
  });

  return [
    {
      id: "mirror_dungeon",
      name: "自动镜牢",
      description: "自动完成普通 / 困难镜像地牢，支持主题包权重、商店合成与多队轮换。",
      group: "镜牢与战斗",
      pinned: true,
      queueable: true,
      defaultEnabled: true,
      options: [
        { key: "runs", label: "轮次", kind: "select", defaultValue: "1", section: "常规", summary: true, choices: COUNTS_1_5 },
        {
          key: "difficulty",
          label: "难度",
          kind: "select",
          defaultValue: "normal",
          section: "常规",
          summary: true,
          choices: [
            { value: "normal", label: "普通" },
            { value: "hard", label: "困难" },
          ],
        },
        {
          key: "hardTarget",
          label: "困牢目标",
          kind: "select",
          defaultValue: "5",
          section: "常规",
          summary: true,
          choices: [
            { value: "5", label: "5 层速刷" },
            { value: "15", label: "15 层叠加" },
          ],
        },
        { key: "infinite", label: "无限模式", kind: "switch", defaultValue: "off", section: "常规", summary: true },
        { key: "noWeekly", label: "不使用每周加成", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "floorThree", label: "只打三层", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "saveRewards", label: "保存困牢奖励", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "singleBonus", label: "困牢单次加成", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "selectEvent", label: "第 5 层选活动包", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "skipEvent", label: "第 5 层跳过活动包", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "reclaim", label: "再次领取奖励", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "cotton", label: "不跳过白棉花", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "lastMan", label: "战斗直到全灭", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "keyboard", label: "键盘寻路", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "simpleKeys", label: "简易键盘寻路", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "hatred", label: "F3/F4 优先 Hatred and Despair", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "minimize", label: "寻路优先最少非 Boss 战斗", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
      ],
    },
    {
      id: "resonance",
      name: "亚哈共鸣",
      description: "自动执行共鸣动作（无额外配置项，可直接加入首页队列）。",
      group: "镜牢与战斗",
      queueable: true,
      defaultEnabled: false,
      options: [],
    },
    {
      id: "infinite_battle",
      name: "自动战斗",
      description: "循环执行当前界面战斗，直至手动停止（对照 AALC 工具箱无限战斗）。",
      group: "镜牢与战斗",
      options: [
        { key: "useDamageP", label: "启用伤害 P", kind: "switch", defaultValue: "on", section: "战斗选项" },
        { key: "prioritizeSkill3", label: "优先三技能", kind: "switch", defaultValue: "off", section: "战斗选项" },
        { key: "avoidSkill3", label: "避免三技能", kind: "switch", defaultValue: "off", section: "战斗选项" },
      ],
    },
    {
      id: "daily_task",
      name: "日常任务",
      description: "自动串联经验采光、纺锤采光与可选连战，支持按属性/星期切换编队。",
      group: "日常与资源",
      pinned: true,
      queueable: true,
      defaultEnabled: true,
      options: [
        { key: "exp", label: "经验本", kind: "select", defaultValue: "1", section: "常规", summary: true, choices: COUNTS_0_4 },
        { key: "thread", label: "纽本", kind: "select", defaultValue: "3", section: "常规", summary: true, choices: COUNTS_0_4 },
        teamOpt("team", "默认日常编队", "1", "常规"),
        { key: "chain", label: "连战", kind: "switch", defaultValue: "off", section: "常规", summary: true },
        { key: "chainCount", label: "连战次数", kind: "select", defaultValue: "1", section: "常规", choices: COUNTS_1_10 },
        { key: "targetedExp", label: "经验本按属性配队", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "targetedThread", label: "纽本按星期配队", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        teamOpt("expSlash", "经验斩击（周一/二）", "1", "高级", true),
        teamOpt("expPierce", "经验突刺（周三/四）", "1", "高级", true),
        teamOpt("expBlunt", "经验打击（周五/六）", "1", "高级", true),
        teamOpt("expAll", "经验全属性（周日）", "1", "高级", true),
        teamOpt("threadMon", "纽本周一", "1", "高级", true),
        teamOpt("threadTue", "纽本周二", "1", "高级", true),
        teamOpt("threadWed", "纽本周三", "1", "高级", true),
        teamOpt("threadThu", "纽本周四", "1", "高级", true),
        teamOpt("threadFri", "纽本周五", "1", "高级", true),
        teamOpt("threadSat", "纽本周六", "1", "高级", true),
        teamOpt("threadSun", "纽本周日", "1", "高级", true),
      ],
    },
    {
      id: "claim_rewards",
      name: "领取奖励",
      description: "自动领取每日/每周任务、通行证奖励与邮箱邮件。",
      group: "日常与资源",
      pinned: true,
      queueable: true,
      defaultEnabled: true,
      options: [
        {
          key: "mode",
          label: "领取模式",
          kind: "select",
          defaultValue: "all",
          section: "常规",
          summary: true,
          choices: [
            { value: "all", label: "全部" },
            { value: "lunacy", label: "狂气与通行证奖励" },
            { value: "mail", label: "仅领取邮件奖励" },
          ],
        },
      ],
    },
    {
      id: "enkephalin",
      name: "狂气换体",
      description: "自动将狂气转换为体力并合成脑啡肽模块，避免体力溢出。",
      group: "日常与资源",
      queueable: true,
      defaultEnabled: true,
      options: [
        { key: "times", label: "换体次数", kind: "select", defaultValue: "2", section: "常规", summary: true, choices: COUNTS_0_10 },
        { key: "grandet", label: "葛朗台模式", kind: "switch", defaultValue: "off", section: "常规", summary: true },
        { key: "skip", label: "跳过模块合成", kind: "switch", defaultValue: "off", section: "常规" },
      ],
    },
    {
      id: "exp_luxcavation",
      name: "经验本",
      description: "单独运行经验采光（对应 games/limbus/exp_luxcavation）。",
      group: "日常与资源",
      options: [
        { key: "runs", label: "执行次数", kind: "select", defaultValue: "1", section: "常规", choices: COUNTS_1_5 },
        teamOpt("team", "使用编队", "2", "常规"),
      ],
    },
    {
      id: "thread_luxcavation",
      name: "纽本",
      description: "单独运行纺锤采光（对应 games/limbus/thread_luxcavation）。",
      group: "日常与资源",
      options: [
        { key: "runs", label: "执行次数", kind: "select", defaultValue: "3", section: "常规", choices: COUNTS_1_5 },
        teamOpt("team", "使用编队", "2", "常规"),
      ],
    },
    {
      id: "preview",
      name: "实时预览",
      description: "全幅监控子会话 1920×1080 WGC 画面，并快速操作远程窗口。",
      group: "工具与控制",
      isPreviewTask: true,
      options: [],
    },
    {
      id: "team_formation",
      name: "切换编队",
      description: "在游戏内切换到指定编号编队（对应 games/limbus/team_formation）。",
      group: "工具与控制",
      options: [teamOpt("team", "目标编队", "1", "常规")],
    },
    {
      id: "screenshot",
      name: "辅助截图",
      description: "截取当前子会话游戏画面并保存到本地目录。",
      group: "工具与控制",
      options: [],
    },
    {
      id: "back_init_menu",
      name: "回主菜单",
      description: "从任意子界面安全退回游戏主菜单（对应 games/limbus/back_init_menu）。",
      group: "工具与控制",
      options: [],
    },
    {
      id: "restart_game",
      name: "重启游戏",
      description: "关闭并重新启动子会话里的 Limbus Company（对应 games/limbus/restart_game）。",
      group: "工具与控制",
      options: [],
    },
    {
      id: "window_settings",
      name: "窗口与抓取",
      description: "对照 AALC 窗口设置 6 项，适配 PC 子会话 1920×1080 抓取与输入。",
      group: "工具与控制",
      options: [
        {
          key: "resolution",
          label: "分辨率",
          kind: "select",
          defaultValue: "1080",
          section: "显示与窗口",
          choices: [
            { value: "1080", label: "1920×1080（子会话固定）" },
            { value: "720", label: "1280×720（缩放预览）" },
          ],
        },
        {
          key: "position",
          label: "远程窗口位置",
          kind: "select",
          defaultValue: "free",
          section: "显示与窗口",
          choices: [
            { value: "free", label: "记住上次位置" },
            { value: "center", label: "主屏居中" },
            { value: "left_top", label: "左上角" },
            { value: "right_top", label: "右上角" },
          ],
        },
        { key: "reduceMiscontact", label: "减少误触", kind: "switch", defaultValue: "on", section: "抓取与输入" },
        {
          key: "screenshotInterval",
          label: "截图间隔（秒）",
          kind: "select",
          defaultValue: "0.5",
          section: "抓取与输入",
          choices: [
            { value: "0.3", label: "0.3s" },
            { value: "0.5", label: "0.5s" },
            { value: "1.0", label: "1.0s" },
            { value: "2.0", label: "2.0s" },
          ],
        },
        {
          key: "mouseInterval",
          label: "鼠标操作间隔（秒）",
          kind: "select",
          defaultValue: "0.3",
          section: "抓取与输入",
          choices: [
            { value: "0.1", label: "0.1s" },
            { value: "0.2", label: "0.2s" },
            { value: "0.3", label: "0.3s" },
            { value: "0.5", label: "0.5s" },
          ],
        },
        { key: "asyncInput", label: "异步 PostMessage 输入", kind: "switch", defaultValue: "off", section: "抓取与输入" },
      ],
    },
  ];
}

export function defaultDiscardSystems(): Record<SystemName, boolean> {
  return Object.fromEntries(SYSTEM_NAMES.map((s) => [s, false])) as Record<SystemName, boolean>;
}

export function defaultMirrorConfig(system: SystemName = "tremor"): TeamMirrorConfig {
  return {
    routeId: "default",
    shopStrategy: "balanced",
    rewardCardPriority: "system_first",
    customShopping: false,
    openingItems: false,
    openingItemsSystem: system,
    discardSystems: defaultDiscardSystems(),
    secondSystemEnabled: false,
    secondSystem: "poise",
    secondSystemStartFloor: 3,
    secondSystemFuseIV: false,
    secondSystemBuy: true,
    secondSystemReward: true,
    secondSystemUpgrade: false,
    avoidSkill3: false,
    prioritizeSkill3: false,
    useDamageP: true,
    reFormationEachFloor: false,
    defenseStrategy: "none",
    useStarlight: false,
    starlightLevels: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    openingGiftQuery: "",
  };
}

export function createBlankTeam(number: number): TeamRecord {
  return {
    id: `team-${number}`,
    number,
    name: `编队 ${number}`,
    purpose: "mirror",
    system: "tremor",
    source: "code",
    code: "",
    frontSinners: ["faust", "ryoshu", "don_quixote", "yi_sang", "hong_lu", "rodion"],
    backSinners: [],
    difficultyLimit: "all",
    enabledInRotation: false,
    queuePosition: 0,
    mirror: defaultMirrorConfig("tremor"),
    statsRuns: 0,
    statsAvgSec: 0,
  };
}

export const INITIAL_TEAMS: TeamRecord[] = [
  {
    id: "team-1",
    number: 1,
    name: "震颤速刷队",
    purpose: "mirror",
    system: "tremor",
    source: "code",
    code: "H4sIAAAAAAAAC32QMQ6DMAxF7+J5gB3...",
    frontSinners: ["faust", "ryoshu", "hong_lu", "rodion", "meursault", "outis", "yi_sang"],
    backSinners: ["sinclair", "gregor"],
    difficultyLimit: "normal",
    enabledInRotation: true,
    queuePosition: 1,
    mirror: {
      ...defaultMirrorConfig("tremor"),
      discardSystems: { ...defaultDiscardSystems(), sinking: true },
      useStarlight: true,
      starlightLevels: [1, 1, 0, 0, 0, 0, 0, 0, 0, 0],
    },
    statsRuns: 18,
    statsAvgSec: 342,
  },
  {
    id: "team-2",
    number: 2,
    name: "烧伤日常队",
    purpose: "luxcavation",
    system: "burn",
    source: "code",
    code: "H4sIAAAAAAAAC22PSwqAMBBFrzL2...",
    frontSinners: ["ishmael", "rodion", "sinclair", "faust", "outis", "ryoshu"],
    backSinners: [],
    difficultyLimit: "all",
    enabledInRotation: false,
    queuePosition: 0,
    mirror: defaultMirrorConfig("burn"),
    statsRuns: 9,
    statsAvgSec: 128,
  },
  {
    id: "team-3",
    number: 3,
    name: "破裂困牢队",
    purpose: "mirror",
    system: "rupture",
    source: "manual",
    code: "",
    frontSinners: ["yi_sang", "faust", "don_quixote", "hong_lu", "heathcliff", "outis", "gregor"],
    backSinners: ["meursault", "ryoshu"],
    difficultyLimit: "hard",
    enabledInRotation: true,
    queuePosition: 2,
    mirror: {
      ...defaultMirrorConfig("rupture"),
      shopStrategy: "aggressive_fuse",
      secondSystemEnabled: true,
      secondSystem: "poise",
      secondSystemStartFloor: 4,
      secondSystemFuseIV: true,
      prioritizeSkill3: true,
      useStarlight: true,
      starlightLevels: [2, 1, 1, 0, 0, 0, 0, 0, 0, 0],
    },
    statsRuns: 11,
    statsAvgSec: 478,
  },
];

export const TEAM_PRESETS: TeamPreset[] = [
  {
    id: "spiderweb_exp",
    name: "蜘蛛巢经验本（8人）",
    description: "适合经验采光全周速刷，优先群体与高爆发输出。",
    purpose: "luxcavation",
    system: "slash",
    difficultyLimit: "all",
    code: "PRESET-SPIDERWEB-EXP-8",
    frontSinners: ["ryoshu", "faust", "yi_sang", "don_quixote", "hong_lu", "rodion", "outis"],
    backSinners: ["sinclair"],
  },
  {
    id: "poise_normal_fast",
    name: "呼吸刀普牢速刷",
    description: "普牢 5 层约 5 分半，商店优先拿呼吸系四级合成件。",
    purpose: "mirror",
    system: "poise",
    difficultyLimit: "normal",
    code: "PRESET-POISE-NORMAL",
    frontSinners: ["yi_sang", "faust", "ryoshu", "meursault", "rodion", "outis"],
    backSinners: ["gregor"],
  },
  {
    id: "bleed_hard_15",
    name: "血魔流血困牢",
    description: "困牢 5/15 层通用，生存稳定、Boss 阶段容错高。",
    purpose: "mirror",
    system: "bleed",
    difficultyLimit: "hard",
    code: "PRESET-BLEED-HARD",
    frontSinners: ["don_quixote", "rodion", "outis", "gregor", "faust", "ryoshu", "meursault"],
    backSinners: ["hong_lu", "heathcliff"],
  },
  {
    id: "charge_general",
    name: "充能通用手操队",
    description: "主线与活动通用，不参与镜牢自动轮换。",
    purpose: "general",
    system: "charge",
    difficultyLimit: "all",
    code: "",
    frontSinners: ["faust", "don_quixote", "ryoshu", "outis", "hong_lu", "ishmael"],
    backSinners: [],
  },
];

export const INITIAL_THEME_PACKS: ThemePack[] = [
  { id: "pack-1", name: "沉沦之海", tier: "T3", enabled: true, weight: 7 },
  { id: "pack-2", name: "灼热炼狱", tier: "T3", enabled: true, weight: 8 },
  { id: "pack-3", name: "震荡回响", tier: "T4", enabled: true, weight: 9 },
  { id: "pack-4", name: "无休止的破裂", tier: "T4", enabled: true, weight: 8 },
  { id: "pack-5", name: "紫罗兰的正午", tier: "T2", enabled: true, weight: 4 },
  { id: "pack-6", name: "血宴狂欢", tier: "T3", enabled: true, weight: 6 },
  { id: "pack-7", name: "呼吸的尽头", tier: "T2", enabled: false, weight: 2 },
  { id: "pack-8", name: "时间杀手", tier: "T4", enabled: true, weight: 7 },
  { id: "pack-9", name: "魔弹射手", tier: "T3", enabled: false, weight: 0 },
  { id: "pack-10", name: "自动化工厂", tier: "T1", enabled: true, weight: 3 },
  { id: "pack-11", name: "Hatred and Despair", tier: "T4", enabled: true, weight: 10 },
  { id: "pack-12", name: "深渊的低语", tier: "T2", enabled: true, weight: 4 },
];

export const INITIAL_MIRROR_HISTORY: MirrorHistoryEntry[] = [
  { id: "r1", completedAt: "12-25 22:40", hardMode: false, failed: false, totalSeconds: 334, battleSeconds: 205, eventSeconds: 42, shopSeconds: 38, findRoadSeconds: 29, otherSeconds: 20, floorCount: 5, teamId: "team-1", teamName: "震颤速刷队", teamNumber: 1 },
  { id: "r2", completedAt: "12-25 21:15", hardMode: true, failed: false, totalSeconds: 486, battleSeconds: 304, eventSeconds: 56, shopSeconds: 54, findRoadSeconds: 42, otherSeconds: 30, floorCount: 5, teamId: "team-3", teamName: "破裂困牢队", teamNumber: 3 },
  { id: "r3", completedAt: "12-25 19:50", hardMode: false, failed: false, totalSeconds: 352, battleSeconds: 218, eventSeconds: 46, shopSeconds: 40, findRoadSeconds: 28, otherSeconds: 20, floorCount: 5, teamId: "team-1", teamName: "震颤速刷队", teamNumber: 1 },
  { id: "r4", completedAt: "12-24 23:10", hardMode: false, failed: false, totalSeconds: 329, battleSeconds: 201, eventSeconds: 41, shopSeconds: 37, findRoadSeconds: 30, otherSeconds: 20, floorCount: 5, teamId: "team-1", teamName: "震颤速刷队", teamNumber: 1 },
  { id: "r5", completedAt: "12-24 21:30", hardMode: true, failed: true, totalSeconds: 412, battleSeconds: 266, eventSeconds: 52, shopSeconds: 36, findRoadSeconds: 34, otherSeconds: 24, floorCount: 4, teamId: "team-3", teamName: "破裂困牢队", teamNumber: 3 },
  { id: "r6", completedAt: "12-24 18:20", hardMode: false, failed: false, totalSeconds: 365, battleSeconds: 224, eventSeconds: 48, shopSeconds: 42, findRoadSeconds: 31, otherSeconds: 20, floorCount: 5, teamId: "team-1", teamName: "震颤速刷队", teamNumber: 1 },
  { id: "r7", completedAt: "12-23 22:05", hardMode: true, failed: false, totalSeconds: 468, battleSeconds: 292, eventSeconds: 54, shopSeconds: 52, findRoadSeconds: 40, otherSeconds: 30, floorCount: 5, teamId: "team-3", teamName: "破裂困牢队", teamNumber: 3 },
  { id: "r8", completedAt: "12-23 20:10", hardMode: false, failed: false, totalSeconds: 348, battleSeconds: 215, eventSeconds: 44, shopSeconds: 39, findRoadSeconds: 30, otherSeconds: 20, floorCount: 5, teamId: "team-1", teamName: "震颤速刷队", teamNumber: 1 },
];

export const INITIAL_DAILY_STATS: DailyStatEntry[] = [
  { date: "12-25", exp: 1, thread: 3, mirror: 3 },
  { date: "12-24", exp: 1, thread: 3, mirror: 2 },
  { date: "12-23", exp: 1, thread: 3, mirror: 2 },
  { date: "12-22", exp: 1, thread: 3, mirror: 1 },
  { date: "12-21", exp: 1, thread: 2, mirror: 2 },
];
