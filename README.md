<div align="center">
  <img src="assets/xst-white.svg" width="96" height="96" alt="xst 终端提示符">
  <h1>xst</h1>
  <p>Super Terminal · 共享 Rust 终端内核，原生 macOS 和 Windows 客户端。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-343A40?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="macOS 14 及以上">
    <img src="https://img.shields.io/badge/Apple_Silicon-arm64-526476?style=for-the-badge" alt="Apple Silicon · arm64">
    <img src="https://img.shields.io/badge/Windows_11-x64-426789?style=for-the-badge" alt="Windows 11 x64">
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

**Windows 11 x64**　安装 MSVC C++ 桌面开发工具、Windows 11 SDK、Rust MSVC 工具链和 [Windows App Runtime 2.7 x64](https://learn.microsoft.com/en-us/windows/apps/windows-app-sdk/downloads)。首次构建会从 NuGet 下载带校验和的编译依赖并生成 C++/WinRT 头文件，在 PowerShell 中执行 `./scripts/windows.ps1 run`。单独构建使用 `build`，产物为 `build/windows/xst.exe`。运行该程序需要 x64 Microsoft Visual C++ 运行库和 Windows App Runtime 2.7。

Windows 可用 Ctrl+, 或终端右键菜单打开设置。默认使用 Ctrl+Shift+T 新建标签、Ctrl+Shift+D 左右分屏、Ctrl+Shift+E 上下分屏，Ctrl+Shift+C/V 复制和粘贴。拖动分隔条调整空间，双击标签改名。Windows 将配置保存到 `%APPDATA%\xst\settings.ini`。

## 手动发布 macOS

推送稳定版标签后，通常由 Actions 自动发布。若 Windows 检查阻断发布，待该标签的两项 macOS 检查通过后，可在仓库根目录使用 Python 3 单独发布 DMG：

```bash
python3 scripts/publish-macos.py v0.1.30 --dry-run
python3 scripts/publish-macos.py v0.1.30
```

将示例标签替换为目标版本。脚本读取 `GH_TOKEN`、`GITHUB_TOKEN` 或 GitHub HTTPS 凭据，需要 Actions 读取和 Contents 写入权限。可用 `--notes-file notes.md` 指定新版本说明；上传中断后可用相同命令继续，已公开版本只做校验。

## 开发待办

- [ ] 支持搜索终端历史输出。
- [ ] 完善备用屏幕切换及全屏应用兼容性。
- [ ] 支持保存和恢复工作目录、shell 与分屏布局。

[技术路线与内存基准](docs/tech-stack.md) · [开发与测试](AGENTS.md) · [发布工作流](.github/workflows/release.yml) · [MIT 许可证](LICENSE)
