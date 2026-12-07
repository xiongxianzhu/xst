<div align="center">
  <img src="assets/xst.svg" width="96" height="96" alt="xst 终端提示符">
  <h1>xst</h1>
  <p>为 Windows、Linux 和 macOS 设计的超级终端。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-343A40?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="macOS 14 及以上">
    <img src="https://img.shields.io/badge/Apple_Silicon-arm64-526476?style=for-the-badge" alt="Apple Silicon · arm64">
    <img src="https://img.shields.io/badge/Rust-2024_Edition-995737?style=for-the-badge&amp;logo=rust&amp;logoColor=white" alt="Rust 2024 Edition">
  </p>
</div>

xst（Super Terminal）使用自研 Rust 终端内核。当前可运行的客户端面向 Apple Silicon Mac，支持中文输入、多标签和分屏，每个分屏都有独立的 shell 会话。

## 快速开始

在 macOS 14 或更高版本上打开 ARM64 DMG，将 **xst** 拖入「应用程序」后启动。首次打开会进入账户的默认登录 shell。按 **⌘,** 打开设置，在「终端」中可选择已登记在 `/etc/shells` 的 zsh、fish 等 shell，新建窗口时生效。

已有源码可直接按下方步骤构建。已安装的用户可在「设置 → 关于」检查 GitHub 上的最新稳定版。

## 日常使用

- **标签与分屏**　拖动标签可排序，双击标题可改名。自动标题显示当前目录；连接 SSH 后显示远端主机，远端提示符包含主机名时也能跟随多跳切换。
- **文本与历史**　双击选中路径、主机名等连续文本，按 ⌘C 拷贝。用滚轮或触控板翻阅历史，输入时回到提示符。粘贴多行文本时，未启用括号粘贴的 shell 可能立即执行命令。
- **外观与配置**　可调整字体、配色、光标、透明度和背景图片。默认使用系统等宽字体，带图标的提示符推荐 MesloLGS Nerd Font Mono，字体菜单提供官方下载入口。在「设置 → 终端」可打开 `~/.config/xst/config.json` 或其所在目录。

### 默认快捷键

| 操作 | 快捷键 |
| --- | --- |
| 新建窗口 / 标签页 | ⌘N / ⌘T |
| 切换到第 1–8 个标签 / 最后一个标签 | ⌘1–⌘8 / ⌘9 |
| 左右分屏 / 上下分屏 | ⌘D / ⇧⌘D |
| 切换到上一个 / 下一个分屏 | ⌘[ / ⌘] |
| 关闭当前分屏，单分屏时关闭标签页 | ⌘W |
| 关闭整个标签页及其中的会话 | ⇧⌘W |
| 放大 / 缩小字号 | ⌘+（或 ⌘=）/ ⌘− |

在「设置 → 快捷键」可修改键位，「帮助 → 快捷键说明」可查看当前绑定。

## 从源码构建

在 Mac 上安装支持 Rust 2024 Edition 的工具链和 Xcode Command Line Tools，然后在仓库根目录运行：

```bash
./scripts/macos.sh
```

脚本会构建并打开 `build/xst.app`。其他常用命令如下。

| 用途 | 命令 |
| --- | --- |
| 构建 DMG 到 `build/` | `./scripts/macos.sh dmg` |
| 运行 Rust 内核测试 | `cargo test --locked` |
| 运行 macOS 集成测试（需图形会话） | `./scripts/test-macos.sh` |

## PR 与发布

PR 和推送到 `main` 的提交会触发 [Checks](.github/workflows/checks.yml)。Linux、Windows 和 macOS 运行 Rust 内核测试和 Clippy，Linux 额外检查格式；Apple Silicon runner 构建并校验 DMG。涉及界面、输入法或焦点的改动，请在本机图形会话运行 `./scripts/test-macos.sh`，将结果写进 PR。

发布前，对齐 `crates/xst-core/Cargo.toml`、`Cargo.lock` 和 `apps/macos/Info.plist` 的版本，并递增 `CFBundleVersion`。在已合并的发布提交上运行：

```bash
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' apps/macos/Info.plist)
git tag -a "v$version" -m "xst $version"
git push origin "v$version"
```

[Release](.github/workflows/release.yml) 核对稳定版标签 `v主.次.修订`，复用上述检查，将 ARM64 DMG 和 SHA-256 校验文件附到草稿，再公开发布。上传中断可在 Actions 重跑失败任务。当前安装包使用本机临时签名，尚未进行 Developer ID 签名和公证。

[终端内核](crates/xst-core/) · [macOS 客户端](apps/macos/) · [技术栈、平台路线与内存基准](docs/tech-stack.md)
