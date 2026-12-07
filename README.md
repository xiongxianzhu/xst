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
    <a href="#默认快捷键">快捷键</a> ·
    <a href="#从源码构建">源码构建</a> ·
    <a href="docs/tech-stack.md">技术路线</a>
  </p>
</div>

## 界面预览

![fish 的 Starship 提示符与自定义窗口背景](assets/screenshots/wallpaper.png)

三张截图均使用 fish 和 Starship 提示符。首图使用自定义背景；点击下方截图可查看原图。

| Catppuccin 深色 · 多标签与左右分屏 | GitHub 深色 · 多标签 |
| --- | --- |
| [![左侧查看源码，右侧运行 Rust 测试](assets/screenshots/split.png)](assets/screenshots/split.png) | [![GitHub 深色主题下查看文档目录和 Git 分支状态](assets/screenshots/tabs.png)](assets/screenshots/tabs.png) |

## 开始使用

在运行 macOS 14 或更高版本的 Apple Silicon Mac 上，打开 ARM64 DMG，将 **xst** 拖入「应用程序」并启动。第一个窗口会打开账户的默认登录 shell。

按 <kbd>⌘,</kbd> 打开设置。在「终端」中可选择已登记在 `/etc/shells` 的 zsh、fish 等 shell，新建窗口时生效。在「关于」中可检查更新。

## 会话与外观

**标签与分屏**

每个分屏运行独立的 shell。拖动标签调整顺序，双击标题改名。自动标题显示当前目录；连接 SSH 后显示远端主机名，远端提示符包含主机名时也能跟随多跳切换。

**文本与历史**

双击路径或主机名即可整块选中，按 <kbd>⌘C</kbd> 拷贝。用触控板或滚轮翻阅输出，开始输入时回到提示符。粘贴多行命令前请留意，未启用括号粘贴的 shell 可能立即执行命令。

**字体与配色**

可调整字体、配色、光标、窗口透明度和背景图片。默认使用系统等宽字体；提示符含图标时，可从字体菜单下载推荐的 **MesloLGS Nerd Font Mono**。「设置 → 终端」可打开 `~/.config/xst/config.json` 或其所在目录。

## 默认快捷键

| 操作 | 按键 |
| --- | --- |
| 新建窗口 / 标签页 | <kbd>⌘N</kbd> / <kbd>⌘T</kbd> |
| 切换到第 1–8 个 / 最后一个标签 | <kbd>⌘1</kbd>–<kbd>⌘8</kbd> / <kbd>⌘9</kbd> |
| 左右 / 上下分屏 | <kbd>⌘D</kbd> / <kbd>⇧⌘D</kbd> |
| 上一个 / 下一个分屏 | <kbd>⌘[</kbd> / <kbd>⌘]</kbd> |
| 关闭当前分屏，仅剩一个分屏时关闭标签 | <kbd>⌘W</kbd> |
| 关闭整个标签及其中的会话 | <kbd>⇧⌘W</kbd> |
| 放大 / 缩小字号 | <kbd>⌘+</kbd> 或 <kbd>⌘=</kbd> / <kbd>⌘−</kbd> |

在「设置 → 快捷键」修改键位，在「帮助 → 快捷键说明」查看当前绑定。

## 从源码构建

在 Mac 上安装支持 Rust 2024 Edition 的工具链和 Xcode Command Line Tools，然后在仓库根目录运行：

```bash
./scripts/macos.sh
```

脚本会构建并打开 `build/xst.app`。

| 用途 | 命令 |
| --- | --- |
| 构建 DMG 到 `build/` | `./scripts/macos.sh dmg` |
| 运行 Rust 内核测试 | `cargo test --locked` |
| 运行 macOS 集成测试（需图形会话） | `./scripts/test-macos.sh` |

## 贡献与发布

PR 和推送到 `main` 的提交会触发三端 Rust 测试、Clippy、Linux 格式检查和 macOS DMG 打包校验。涉及界面、输入法或焦点的改动，请在本机图形会话运行集成测试，并将结果写进 PR。[检查工作流](.github/workflows/checks.yml)

<details>
<summary>维护者发布步骤</summary>

发布前，对齐 `crates/xst-core/Cargo.toml`、`Cargo.lock` 和 `apps/macos/Info.plist` 的版本，并递增 `CFBundleVersion`。在已合并的发布提交上运行：

```bash
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' apps/macos/Info.plist)
git tag -a "v$version" -m "xst $version"
git push origin "v$version"
```

[Release](.github/workflows/release.yml) 核对稳定版标签 `v主.次.修订`，复用上述检查，将 ARM64 DMG 和 SHA-256 校验文件附到草稿，再公开发布。上传中断可在 Actions 重跑失败任务。当前安装包使用本机临时签名，尚未进行 Developer ID 签名和公证。

</details>

[终端内核](crates/xst-core/) · [macOS 客户端](apps/macos/) · [内存基准与平台路线](docs/tech-stack.md) · [MIT 许可证](LICENSE)
