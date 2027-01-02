import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

const site = process.env.SITE_URL || 'https://skyland-zero.github.io';
const rawBase = process.env.SITE_BASE || '/neo-limbus';
const base = rawBase === '/' ? undefined : rawBase;

export default defineConfig({
  site,
  ...(base ? { base } : {}),
  integrations: [
    starlight({
      title: 'Neo Limbus',
      description: '基于 Windows 子会话的《边狱巴士》（Limbus Company）PC 端轻量化后台自动化工具',
      locales: {
        root: {
          label: '简体中文',
          lang: 'zh-CN',
        },
      },
      logo: {
        src: './src/assets/app_icon.png',
        alt: 'Neo Limbus',
      },
      favicon: '/favicon.ico',
      social: [
        {
          icon: 'github',
          label: 'GitHub',
          href: 'https://github.com/skyland-zero/neo-limbus',
        },
      ],
      customCss: ['./src/styles/custom.css'],
      components: {
        Hero: './src/components/Hero.astro',
      },
      editLink: {
        baseUrl: 'https://github.com/skyland-zero/neo-limbus/edit/main/website/',
      },
      lastUpdated: true,
      sidebar: [
        {
          label: '快速上手',
          items: [
            { label: '环境要求', slug: 'getting-started/requirements' },
            { label: '安装与首次启动', slug: 'getting-started/install' },
            { label: '首次运行建议', slug: 'getting-started/first-run' },
          ],
        },
        {
          label: '核心功能',
          items: [
            { label: '镜牢自动化', slug: 'features/mirror-dungeon' },
            { label: '队伍编成与轮换', slug: 'features/teams' },
            { label: '内置预设与路线', slug: 'features/presets' },
            { label: '日常与一条龙', slug: 'features/dailies' },
            { label: '子会话后台运行', slug: 'features/child-session' },
            { label: '拟人化手速与节流', slug: 'features/humanizer' },
            { label: '应用内更新', slug: 'features/updater' },
          ],
        },
        {
          label: '架构与性能',
          items: [
            { label: '三层架构与资源包', slug: 'architecture/overview' },
            { label: '打包体积与启动性能', slug: 'architecture/benchmark' },
          ],
        },
        {
          label: '进阶与开发',
          items: [
            { label: '从源码构建', slug: 'development/build' },
            { label: '常见问题 FAQ', slug: 'development/faq' },
            { label: '致谢、协议与免责声明', slug: 'development/license' },
          ],
        },
      ],
    }),
  ],
});
