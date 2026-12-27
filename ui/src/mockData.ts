import {
  SYSTEM_NAMES,
  type DailyStatEntry,
  type MirrorHistoryEntry,
  type OptionChoice,
  type SinnerLoadout,
  type SystemName,
  type TaskGroup,
  type TaskMeta,
  type TeamMirrorConfig,
  type TeamPreset,
  type TeamRecord,
  type ThemePack,
} from "./types";
import {
  GENERATED_TEAM_PRESETS,
  MIRROR_ROUTES,
  type GeneratedTeamPreset,
} from "./presets.generated";
import { defaultStrategyConfig } from "./strategies";
import { cloneLoadouts, createDefaultLoadouts, orderedSinnerKeys } from "./teamCode";

export const GROUP_ORDER: readonly TaskGroup[] = [
  "战斗",
  "日常",
  "工具",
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

export const ROUTE_CHOICES: readonly OptionChoice[] = MIRROR_ROUTES.map((r) => ({
  value: r.routeId,
  label: r.nameZh,
}));

export const SKILL_REPLACEMENT_MODE_CHOICES: readonly OptionChoice[] = [
  { value: "0", label: "1→3" },
  { value: "1", label: "2→3" },
  { value: "2", label: "1→2" },
  { value: "3", label: "全换3（先2→3）" },
  { value: "4", label: "全换3（先1→3）" },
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
      group: "战斗",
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
        {
          key: "trialStrategy",
          label: "苦难 / 逆境词条策略",
          kind: "select",
          defaultValue: "auto",
          section: "高级",
          advanced: true,
          choices: [
            { value: "auto", label: "自动（按队伍/难度）" },
            { value: "safe", label: "生存优先（避硬币/基础/最终）" },
            { value: "true_damage", label: "真伤队（无视血量/防御）" },
            { value: "evade_solo", label: "单通/闪避（严避攻等/拼点）" },
            { value: "speed", label: "普牢速刷（尽量避加厚）" },
            { value: "achievement_collect", label: "成就收集（优先未持有）" },
          ],
        },
        {
          key: "achievementMode",
          label: "镜牢成就模式",
          kind: "select",
          defaultValue: "none",
          section: "高级",
          advanced: true,
          choices: [
            { value: "none", label: "关闭" },
            { value: "no_shop_refresh", label: "无刷新无合成（10层+成就）" },
            { value: "collect_gifts", label: "收集未持有饰品" },
            { value: "cost_hoard_3000", label: "攒钱单店消费 3000+" },
          ],
        },
        { key: "allowCoinPowerTrial", label: "允许硬币威力苦难", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
      ],
    },
    {
      id: "schemacraft",
      name: "图式构筑",
      description: "自动游玩图式构筑（Schemacraft），击败第一层首领后结算通行证经验并重开，达到周上限后自动停止。",
      group: "战斗",
      queueable: true,
      defaultEnabled: false,
      options: [],
    },
    {
      id: "infinite_battle",
      name: "自动战斗",
      description: "循环执行当前界面战斗，直至手动停止（对照 AALC 工具箱无限战斗）。",
      group: "战斗",
      options: [
        { key: "useDamageP", label: "启用伤害 P", kind: "switch", defaultValue: "off", section: "战斗选项" },
        { key: "prioritizeSkill3", label: "优先三技能", kind: "switch", defaultValue: "off", section: "战斗选项" },
        { key: "avoidSkill3", label: "避免三技能", kind: "switch", defaultValue: "off", section: "战斗选项" },
        { key: "defense", label: "全程守备", kind: "switch", defaultValue: "off", section: "战斗选项" },
        { key: "defenseOnTurn1", label: "首回合守备", kind: "switch", defaultValue: "off", section: "战斗选项" },
        { key: "choiceEventHandling", label: "自动处理事件选项", kind: "switch", defaultValue: "on", section: "战斗选项" },
      ],
    },
    {
      id: "daily_task",
      name: "日常任务",
      description: "自动串联经验采光、纺锤采光与可选连战，支持按属性/星期切换编队。",
      group: "日常",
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
      group: "日常",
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
      group: "日常",
      queueable: true,
      defaultEnabled: true,
      options: [
        { key: "times", label: "换体次数", kind: "select", defaultValue: "2", section: "常规", summary: true, choices: COUNTS_0_10 },
        { key: "grandet", label: "葛朗台模式", kind: "switch", defaultValue: "off", section: "常规", summary: true },
        { key: "skip", label: "跳过模块合成", kind: "switch", defaultValue: "off", section: "常规" },
      ],
    },
    {
      id: "event_stages",
      name: "活动推图 (BokGak)",
      description: "自动推进当前复刻/间章活动关卡（支持难度切换、自动领 EX 奖励、剧情跳过、防狂气误耗与养成小游戏暂停）。",
      group: "日常",
      options: [
        {
          key: "difficulty",
          label: "难度",
          kind: "select",
          defaultValue: "hard",
          section: "常规",
          summary: true,
          choices: [
            { value: "hard", label: "HARD" },
            { value: "normal", label: "NORMAL" },
            { value: "auto", label: "保持当前" },
          ],
        },
        teamOpt("team_number", "出战编队", "1", "常规"),
        {
          key: "max_stages",
          label: "单轮上限",
          kind: "select",
          defaultValue: "15",
          section: "常规",
          summary: true,
          choices: [
            { value: "1", label: "1 关" },
            { value: "3", label: "3 关" },
            { value: "5", label: "5 关" },
            { value: "10", label: "10 关" },
            { value: "15", label: "15 关" },
            { value: "20", label: "20 关" },
          ],
        },
        { key: "skip_story", label: "跳过剧情", kind: "switch", defaultValue: "on", section: "常规", summary: true },
        { key: "claim_ex_rewards", label: "领 EX 奖励", kind: "switch", defaultValue: "on", section: "常规" },
        { key: "auto_exchange", label: "结束后换商店", kind: "switch", defaultValue: "off", section: "常规" },
        { key: "use_damage_p", label: "使用伤害 P", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "defense_first_round", label: "首回合守备", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "prioritize_skill_3", label: "优先三技能", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "avoid_skill_3", label: "避免三技能", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
      ],
    },
    {
      id: "event_exchange",
      name: "活动奖励兑换",
      description: "自动扫描活动商店并按优先级兑换奖励（默认攒币优先换福利人格，可开启仅预览计划）。",
      group: "日常",
      options: [
        {
          key: "priority_mode",
          label: "兑换优先级",
          kind: "select",
          defaultValue: "practical",
          section: "常规",
          summary: true,
          choices: [
            { value: "practical", label: "实用优先" },
            { value: "cosmetics_first", label: "收藏优先" },
            { value: "resources_only", label: "仅养成资源" },
            { value: "all_max", label: "尽量搬空" },
          ],
        },
        { key: "reserve_for_welfare", label: "攒币换福利人格", kind: "switch", defaultValue: "on", section: "常规", summary: true },
        { key: "skip_cosmetics", label: "跳过装饰品", kind: "switch", defaultValue: "on", section: "常规" },
        { key: "reserve_currency", label: "保底预留", kind: "number", defaultValue: "0", section: "高级", advanced: true },
        { key: "max_scroll_pages", label: "最大翻页数", kind: "number", defaultValue: "3", section: "高级", advanced: true },
        { key: "dry_run", label: "仅预览不兑换", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
      ],
    },
    {
      id: "spring_cultivation",
      name: "切磋琢春养成 (8.5-4)",
      description: "内置 19 组罪人课程连携攻略与状态休息阈值，自动推进 30 日养成与考核战斗。",
      group: "日常",
      options: [
        {
          key: "strategy_mode",
          label: "养成策略",
          kind: "select",
          defaultValue: "balanced_900",
          section: "常规",
          summary: true,
          choices: [
            { value: "balanced_900", label: "均衡冲刺 900+" },
            { value: "combo_collect", label: "连携成就优先" },
            { value: "fast_clear", label: "快速通关" },
          ],
        },
        teamOpt("team_number", "考核编队", "1", "常规"),
        { key: "skip_story", label: "跳过剧情", kind: "switch", defaultValue: "on", section: "常规", summary: true },
        { key: "use_damage_p", label: "使用伤害 P", kind: "switch", defaultValue: "off", section: "高级", advanced: true },
        { key: "max_minutes", label: "最长分钟数", kind: "number", defaultValue: "20", section: "高级", advanced: true },
      ],
    },
    {
      id: "enkephalin_assembly",
      name: "自动体力换饼",
      description: "循环监测脑啡肽并在达到 20 时自动合成模块，避免体力溢出（对照 AALC 工具箱）。",
      group: "日常",
      options: [
        { key: "killGame", label: "等待期间关闭游戏", kind: "switch", defaultValue: "off", section: "常规" },
      ],
    },
    {
      id: "exp_luxcavation",
      name: "经验本",
      description: "单独运行经验采光（对应 games/limbus/exp_luxcavation）。",
      group: "日常",
      options: [
        { key: "runs", label: "执行次数", kind: "select", defaultValue: "1", section: "常规", choices: COUNTS_1_5 },
        teamOpt("team", "使用编队", "2", "常规"),
      ],
    },
    {
      id: "thread_luxcavation",
      name: "纽本",
      description: "单独运行纺锤采光（对应 games/limbus/thread_luxcavation）。",
      group: "日常",
      options: [
        { key: "runs", label: "执行次数", kind: "select", defaultValue: "3", section: "常规", choices: COUNTS_1_5 },
        teamOpt("team", "使用编队", "2", "常规"),
      ],
    },
    {
      id: "preview",
      name: "实时预览",
      description: "全幅监控子会话 1920×1080 WGC 画面，并快速操作远程窗口。",
      group: "工具",
      isPreviewTask: true,
      options: [],
    },
    {
      id: "team_formation",
      name: "切换编队",
      description: "在游戏内切换到指定编号编队（对应 games/limbus/team_formation）。",
      group: "工具",
      options: [teamOpt("team", "目标编队", "1", "常规")],
    },
    {
      id: "collection_scan",
      name: "识别已获取",
      description: "扫描罪人「全人格 / 全 E.G.O」列表，识别已拥有的人格与 E.G.O 并保存到本地收藏。",
      group: "工具",
      options: [
        {
          key: "scope",
          label: "识别范围",
          kind: "select",
          defaultValue: "both",
          section: "常规",
          summary: true,
          choices: [
            { value: "both", label: "人格 + E.G.O" },
            { value: "identities", label: "仅人格" },
            { value: "egos", label: "仅 E.G.O" },
          ],
        },
      ],
    },
    {
      id: "screenshot",
      name: "辅助截图",
      description: "截取当前子会话游戏画面并保存到本地目录。",
      group: "工具",
      options: [],
    },
    {
      id: "back_init_menu",
      name: "回主菜单",
      description: "从任意子界面安全退回游戏主菜单（对应 games/limbus/back_init_menu）。",
      group: "工具",
      options: [],
    },
    {
      id: "restart_game",
      name: "重启游戏",
      description: "关闭并重新启动子会话里的 Limbus Company（对应 games/limbus/restart_game）。",
      group: "工具",
      options: [],
    },
    {
      id: "resonance",
      name: "亚哈共鸣",
      description: "随机播放一条亚哈共鸣语音彩蛋（AALC Resonate_with_Ahab）。",
      group: "工具",
      options: [],
    },
    {
      id: "window_settings",
      name: "窗口与抓取",
      description: "对照 AALC 窗口设置 6 项，适配 PC 子会话 1920×1080 抓取与输入。",
      group: "工具",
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
    floorCount: 5,
    shopStrategy: "balanced",
    rewardCardPriority: "system_first",
    customShopping: false,
    openingItems: false,
    openingItemsSystem: system,
    openingItemsSelect: 0,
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
    useDamageP: false,
    reFormationEachFloor: false,
    defenseStrategy: "none",
    useStarlight: false,
    starlightLevels: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    ignoreShop: [0, 0, 0, 0, 0],
    doNotBuy: false,
    doNotFuse: false,
    doNotEnhance: false,
    doNotSell: false,
    doNotHeal: false,
    onlySystemFuse: false,
    maxKeywordRefresh: 1,
    maxNormalRefresh: 1,
    skillReplacement: false,
    skillReplacementSelect: 0,
    skillReplacementMode: 0,
    observeGifts: [],
    openingGiftQuery: "",
    restartRuleHint: "",
  };
}

function clampSkillReplaceMode(mode: number): 0 | 1 | 2 | 3 | 4 {
  const n = Math.round(mode);
  return (n >= 0 && n <= 4 ? n : 0) as 0 | 1 | 2 | 3 | 4;
}

export function buildMirrorConfigFromPreset(preset: TeamPreset): TeamMirrorConfig {
  const base = defaultMirrorConfig(preset.system);
  const strat = defaultStrategyConfig(preset.strategyId);
  const pm = preset.mirror;
  const legacyDefense: "none" | "firstTurn" | "ryoshuSolo" =
    preset.strategyId === "ryoshu_pseudo_solo"
      ? "ryoshuSolo"
      : preset.strategyId === "first_turn_defense" ||
          preset.strategyId === "opening_defense_split" ||
          preset.strategyId === "all_defense"
        ? "firstTurn"
        : "none";

  const discard = defaultDiscardSystems();
  if (pm) {
    for (const sys of pm.discardSystems) {
      if (SYSTEM_NAMES.includes(sys)) discard[sys] = true;
    }
  }

  return {
    ...base,
    routeId: preset.routeId || "default",
    floorCount: preset.floorCount === 15 ? 15 : 5,
    shopStrategy: pm?.shopStrategy ?? base.shopStrategy,
    rewardCardPriority: pm?.rewardCardPriority ?? base.rewardCardPriority,
    customShopping: pm?.customShopping ?? base.customShopping,
    openingItems: pm?.openingItems ?? base.openingItems,
    openingItemsSystem: pm?.openingItemsSystem ?? preset.system,
    openingItemsSelect: pm?.openingItemsSelect ?? base.openingItemsSelect,
    discardSystems: discard,
    secondSystemEnabled: pm?.secondSystemEnabled ?? base.secondSystemEnabled,
    secondSystem: pm?.secondSystem ?? base.secondSystem,
    secondSystemStartFloor: pm?.secondSystemStartFloor ?? base.secondSystemStartFloor,
    secondSystemFuseIV: pm?.secondSystemFuseIV ?? base.secondSystemFuseIV,
    secondSystemBuy: pm?.secondSystemBuy ?? base.secondSystemBuy,
    secondSystemReward: pm?.secondSystemReward ?? base.secondSystemReward,
    secondSystemUpgrade: pm?.secondSystemUpgrade ?? base.secondSystemUpgrade,
    useDamageP: strat.autoPMode === "damage",
    prioritizeSkill3: strat.skillBias === "prioritize_s3",
    avoidSkill3: strat.skillBias === "avoid_s3",
    defenseStrategy: legacyDefense,
    useStarlight: pm?.useStarlight ?? base.useStarlight,
    starlightLevels:
      pm?.starlightLevels && pm.starlightLevels.length === 10
        ? [...pm.starlightLevels]
        : [...base.starlightLevels],
    ignoreShop:
      pm?.ignoreShop && pm.ignoreShop.length === 5
        ? [...pm.ignoreShop]
        : [...base.ignoreShop],
    doNotBuy: pm?.doNotBuy ?? base.doNotBuy,
    doNotFuse: pm?.doNotFuse ?? base.doNotFuse,
    doNotEnhance: pm?.doNotEnhance ?? base.doNotEnhance,
    doNotSell: pm?.doNotSell ?? base.doNotSell,
    doNotHeal: pm?.doNotHeal ?? base.doNotHeal,
    onlySystemFuse: pm?.onlySystemFuse ?? base.onlySystemFuse,
    maxKeywordRefresh: pm?.maxKeywordRefresh ?? base.maxKeywordRefresh,
    maxNormalRefresh: pm?.maxNormalRefresh ?? base.maxNormalRefresh,
    skillReplacement: pm?.skillReplacement ?? base.skillReplacement,
    skillReplacementSelect: pm?.skillReplacementSelect ?? base.skillReplacementSelect,
    skillReplacementMode: clampSkillReplaceMode(pm?.skillReplacementMode ?? base.skillReplacementMode),
    observeGifts: pm?.observeGifts ? [...pm.observeGifts] : [],
    openingGiftQuery: pm?.openingGiftQuery ?? "",
    restartRuleHint: pm?.restartRuleHint ?? "",
  };
}

function toTeamPreset(p: GeneratedTeamPreset): TeamPreset {
  const fb = orderedSinnerKeys(p.loadouts);
  return {
    id: p.id,
    tier: p.tier,
    name: p.name,
    description: p.description,
    requirements: p.requirements,
    timeHint: p.timeHint,
    purpose: p.purpose,
    system: p.system,
    difficultyLimit: p.difficultyLimit,
    floorCount: p.floorCount,
    routeId: p.routeId,
    code: p.teamCode,
    strategyId: p.strategyId,
    frontSinners: fb.front,
    backSinners: fb.back,
    loadouts: p.loadouts,
    mirror: p.mirror,
  };
}

export const TEAM_PRESETS: TeamPreset[] = GENERATED_TEAM_PRESETS.map(toTeamPreset);

export function createBlankTeam(number: number): TeamRecord {
  const loadouts = createDefaultLoadouts().map((s) => ({
    ...s,
    order: s.sinnerId <= 6 ? s.sinnerId : 0,
  }));
  const fb = orderedSinnerKeys(loadouts);
  return {
    id: `team-${number}`,
    number,
    name: `编队 ${number}`,
    purpose: "mirror",
    system: "poise",
    source: "code",
    code: "",
    loadouts,
    frontSinners: fb.front,
    backSinners: fb.back,
    difficultyLimit: "all",
    enabledInRotation: false,
    queuePosition: 0,
    strategy: defaultStrategyConfig("standard_winrate"),
    mirror: defaultMirrorConfig("poise"),
    statsRuns: 0,
    statsAvgSec: 0,
  };
}

function teamFromPreset(
  presetId: string,
  number: number,
  override?: Partial<TeamRecord>,
): TeamRecord {
  const preset = TEAM_PRESETS.find((p) => p.id === presetId);
  if (!preset) return createBlankTeam(number);
  const loadouts: SinnerLoadout[] = preset.loadouts
    ? cloneLoadouts(preset.loadouts)
    : createDefaultLoadouts();
  const fb = orderedSinnerKeys(loadouts);
  return {
    id: `team-${number}`,
    number,
    name: preset.name,
    purpose: preset.purpose,
    system: preset.system,
    source: preset.code ? "code" : "manual",
    code: preset.code,
    loadouts,
    frontSinners: fb.front,
    backSinners: fb.back,
    difficultyLimit: preset.difficultyLimit,
    enabledInRotation: false,
    queuePosition: 0,
    strategy: defaultStrategyConfig(preset.strategyId),
    mirror: buildMirrorConfigFromPreset(preset),
    presetId: preset.id,
    statsRuns: 0,
    statsAvgSec: 0,
    ...override,
  };
}

export const INITIAL_TEAMS: TeamRecord[] = [
  teamFromPreset("spiderweb_family_normal_farm", 1, {
    name: "蜘蛛巢全家桶（普牢）",
    enabledInRotation: true,
    queuePosition: 1,
    statsRuns: 18,
    statsAvgSec: 342,
  }),
  teamFromPreset("spiderweb_exp_lux", 2, {
    statsRuns: 9,
    statsAvgSec: 128,
  }),
  teamFromPreset("spiderweb_thread_lux", 3, {
    statsRuns: 11,
    statsAvgSec: 215,
  }),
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
