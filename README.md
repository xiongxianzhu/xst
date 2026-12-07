<div align="center">
  <img src="assets/xst.svg" width="96" height="96" alt="xst 终端提示符">
  <h1>xst</h1>
  <p>Super Terminal · 自研 Rust 终端内核，原生 macOS 界面。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-343A40?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="macOS 14 及以上">
    <img src="https://img.shields.io/badge/Apple_Silicon-arm64-526476?style=for-the-badge" alt="Apple Silicon · arm64">
    <img src="https://img.shields.io/badge/Windows_10%2B-target-426789?style=for-the-badge" alt="目标平台：Windows 10 及以上">
    <img src="https://img.shields.io/badge/Linux-target-59644E?style=for-the-badge&amp;logo=linux&amp;logoColor=white" alt="目标平台 Linux">
    <img src="https://img.shields.io/badge/Rust-2024_Edition-995737?style=for-the-badge&amp;logo=rust&amp;logoColor=white" alt="Rust 2024 Edition">
  </p>
  <p>
    <a href="https://github.com/xiongxianzhu/xst/releases">查看发布版本</a> ·
    <a href="#界面预览">界面预览</a> ·
    <a href="#功能特性">功能特性</a> ·
    <a href="#快速开始">快速开始</a> ·
    <a href="#开发待办">开发待办</a>
  </p>
</div>

## 界面预览

![fish 的 Starship 提示符与自定义窗口背景](assets/screenshots/wallpaper.png)

| Catppuccin 深色 · 多标签与左右分屏 | GitHub 深色 · 多标签 |
| --- | --- |
| [![左侧查看源码，右侧运行 Rust 测试](assets/screenshots/split.png)](assets/screenshots/split.png) | [![GitHub 深色主题下查看文档目录和 Git 分支状态](assets/screenshots/tabs.png)](assets/screenshots/tabs.png) |

## 功能特性

- **会话管理**：多窗口、多标签、上下和左右分屏，每个分屏独立运行 shell。
- **智能标题**：标签跟随工作目录或 SSH 主机名，支持拖动排序、双击改名。
- **终端交互**：中文输入、双击选词、多行粘贴、滚动回看历史输出。
- **个性化**：自定义快捷键、字体、配色、光标、透明度和背景图。

## 快速开始

**安装**　打开 ARM64 DMG，将 xst 拖入「应用程序」。适用于 macOS 14 及以上的 Apple Silicon Mac。

**使用**　⌘T 新建标签，⌘D 左右分屏，⇧⌘D 上下分屏。按 ⌘, 打开设置，可切换 zsh、fish 或修改键位。

**源码运行**　在 Mac 上安装支持 Rust 2024 Edition 的工具链和 Xcode Command Line Tools，在仓库根目录执行：

```bash
./scripts/macos.sh
```

## 开发待办

- [ ] 开发 Windows 10+ 和 Linux 原生客户端。
- [ ] 支持搜索终端历史输出。
- [ ] 完善备用屏幕切换及全屏应用兼容性。
- [ ] 支持保存和恢复工作目录、shell 与分屏布局。

[技术路线与内存基准](docs/tech-stack.md) · [开发与测试](AGENTS.md) · [发布工作流](.github/workflows/release.yml) · [MIT 许可证](LICENSE)
