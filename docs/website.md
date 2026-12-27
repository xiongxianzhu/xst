# xst 官网源码管理规范

官网与终端共用 `xiongxianzhu/xst` 仓库。源码放在 `website/`，独立构建和发布，正式域名为 `https://xst.xxivo.com`。当前提供本地预览，未启用部署。

官网负责介绍产品、演示工作流程和引导下载。复用仓库内的图标、截图和发布信息，便于在同一次变更中核对产品与文案。只有维护权限需要隔离，或网站要独立服务多个产品时，再考虑拆仓。独立域名不要求独立仓库。

## 本地预览

使用 [Node.js 版本文件](../website/.node-version)和 [package.json](../website/package.json) 指定的工具链。在仓库根目录运行以下命令。

```sh
cd website
pnpm install --frozen-lockfile
pnpm dev
```

默认只监听本机。访问[中文首页](http://127.0.0.1:4321/)或[英文首页](http://127.0.0.1:4321/en/)，端口被占用时以终端输出为准。按 Ctrl+C 停止服务。

## 技术栈

2026-12-28 核验。建站和升级时优先采用相互兼容的最新稳定版。Node.js 查[官方发布列表](https://nodejs.org/dist/index.json)，其余包查 npm 官方仓库的 `latest` 标签，排除预发布版。下表是选型基线，实际版本由站点配置和锁文件固定。

| 用途 | 核验版本 | 约束 |
| --- | --- | --- |
| 静态页面 | [Astro](https://docs.astro.build/en/concepts/why-astro/) 7.5.3 | 产品介绍和下载链接直接写入 HTML，关闭 JavaScript 仍可阅读、下载 |
| 交互 | [TypeScript](https://registry.npmjs.org/typescript/latest) 7.1.2 | 开启严格模式。原生 CSS 和局部 SVG 负责表现，演示切换与[液态玻璃](../DESIGN.md#官网液态玻璃)按需加载脚本 |
| 类型检查 | [@astrojs/ts-content-mapper](https://registry.npmjs.org/@astrojs%2fts-content-mapper/0.2.1) 0.2.1 | 需要 TypeScript 7.1 及以上。用同一个 `tsc` 检查 `.ts` 文件、`.astro` 脚本和模板 |
| 运行环境 | [Node.js](https://nodejs.org/en/about/previous-releases) 26.15.1 LTS、`@types/node` 26.6.12 | 用站点目录的 `.node-version` 固定 Node.js 版本，CI 读取同一文件 |
| 依赖管理 | [pnpm](https://pnpm.io/installation) 12.31.0 | 在 `package.json` 的 `packageManager` 固定版本。启用 `saveExact` 和 `strictPeerDependencies` |

在 `tsconfig.json` 顶层通过 [contentMappers](https://www.typescriptlang.org/docs/handbook/content-mappers/introduction.html) 为 `.astro` 注册 `@astrojs/ts-content-mapper`。`--runExternalCode` 会执行映射器代码，升级时审查锁文件变化，用故意写错类型的模板确认检查会失败。

## 目录与提交

以下路径相对仓库根目录。保持 Rust 和原生客户端的构建流程独立，无需安装 Node.js 即可构建终端。

| 路径 | 放什么 |
| --- | --- |
| [website/src/pages/](../website/src/pages/) | 中英文静态路由共用 [Home.astro](../website/src/components/Home.astro) 与 [Details.astro](../website/src/components/Details.astro)，配色读取[客户端预设](../apps/common/colors.json) |
| [website/src/styles/](../website/src/styles/) | 全局样式与响应式布局。交互见 [interactions.ts](../website/src/interactions.ts)，玻璃折射见 [refraction.ts](../website/src/refraction.ts) |
| `website/src/assets/`、`website/public/` | 前者存放需要构建处理的官网专用素材，后者仅放原样发布的文件 |
| [assets/icons/](../assets/icons/)、[assets/screenshots/](../assets/screenshots/) | 构建时直接引用已有图标和脱敏截图，不在站点内另存副本。官网专用素材留在子项目，避免影响 [Windows 补发校验](../.github/workflows/windows-installer.yml) |
| `website/package.json`、`website/pnpm-lock.yaml` | 依赖和脚本由子项目管理，依赖变更连同锁文件提交。忽略 `node_modules/`、`.astro/`、`dist/` 和本地环境文件 |

沿用[仓库 Git 规范](../AGENTS.md#git-规范)。官网改动使用 `website` 作用域，例如 `feat(website): 增加分屏演示`。只改官网时不改客户端版本、不打 `v*` 标签、不发布桌面安装包。

## 版本与下载

主按钮根据[浏览器提供的系统与架构信息](../website/src/downloads.ts)匹配 Windows x64、macOS Apple Silicon 或 macOS Intel。无法可靠识别时打开平台选择菜单，右侧箭头始终可手动选择。平台要求见 [README](../README.md#快速开始)。

[客户端发布流程](../.github/workflows/release.yml)生成的 `latest.json` 只列 macOS 安装包。首次悬停、聚焦或点击下载区域时，官网从 GitHub 公开 API 读取最新稳定版。仅使用匹配该版本、平台和架构且有同名 `.sha256` 的官方附件直链。这里检查校验文件是否存在，不代替下载后的哈希校验。请求失败、附件缺失或禁用 JavaScript 时保留 [GitHub 最新发布页](https://github.com/xiongxianzhu/xst/releases/latest)入口。

## 构建与上线

现有[桌面检查](../.github/workflows/checks.yml)对所有 PR 和 `main` 推送运行。[官网检查](../.github/workflows/website.yml)监听官网源码、引用的图标、截图、配色和该工作流本身，仅检查与构建。

1. **检查**　在 `website/` 安装锁定依赖后，依次运行 `pnpm run check`、`pnpm run build`。可用 `pnpm preview` 查看静态产物。界面变更附上[浏览器验收](../DESIGN.md#官网验收)结果。
2. **部署**　启用发布后，仅将 `main` 通过检查的 `website/dist/` 部署到 [GitHub Pages](https://docs.astro.build/en/guides/deploy/github/)。不提交构建产物。需要回滚时，回退对应的官网改动并重新部署。
3. **域名**　Astro 的 `site` 使用 `https://xst.xxivo.com`，保留默认根路径 `/`。按 [GitHub 自定义域名指引](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/managing-a-custom-domain-for-your-github-pages-site)先在 Pages 绑定 `xst.xxivo.com`，再把 DNS 的 `xst` CNAME 指向 `xiongxianzhu.github.io`。证书就绪后强制 HTTPS，复查首页、静态资源和下载链接。
