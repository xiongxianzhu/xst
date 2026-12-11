<div align="center">
  <img src="assets/icons/cursor-cat/xst-white.svg" width="96" height="96" alt="xst 幻彩光标猫">
  <h1>xst</h1>
  <p>Super Terminal · 共享 Rust 终端内核，原生 macOS 和 Windows 客户端。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15%2B-343A40?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="macOS 15 及以上">
    <img src="https://img.shields.io/badge/macOS-arm64_%2B_x86__64-526476?style=for-the-badge" alt="Apple Silicon · arm64 和 Intel · x86_64">
    <img src="https://img.shields.io/badge/Windows_10_1809%2B-x64-426789?style=for-the-badge" alt="Windows 10 1809 及以上 x64">
    <img src="https://img.shields.io/badge/Rust-2024_Edition-995737?style=for-the-badge&amp;logo=rust&amp;logoColor=white" alt="Rust 2024 Edition">
  </p>
  <p>
    <a href="https://github.com/xiongxianzhu/xst/releases">查看发布版本</a> ·
    <a href="#界面预览">界面预览</a> ·
    <a href="#功能特性">功能特性</a> ·
    <a href="#快速开始">快速开始</a>
  </p>
</div>

## 界面预览

![fish 的 Starship 提示符与自定义窗口背景](assets/screenshots/wallpaper.png)

| Catppuccin 深色 · 多标签与左右分屏 | GitHub 深色 · 多标签 |
| --- | --- |
| [![左侧查看源码，右侧运行 Rust 测试](assets/screenshots/split.png)](assets/screenshots/split.png) | [![GitHub 深色主题下查看文档目录和 Git 分支状态](assets/screenshots/tabs.png)](assets/screenshots/tabs.png) |

## 功能特性

### 标签与分屏

- **组织会话**　标签标题跟随工作目录或 SSH 主机名。拖动标签可排序，双击可改名；右键当前面板可向四个方向分屏或关闭它。
- **恢复布局**　保存当前标签的分屏结构、工作目录和 shell。恢复时会新开标签，并选中原活动分屏。
- **命令完成提醒**　前台命令运行至少 10 秒后结束，后台标签会显示圆点。切到其他应用时，macOS 可跳动程序坞图标，Windows 可闪动任务栏。提醒方式可在「设置 → 终端」调整。

### 终端与路径

- **文本操作**　支持中文输入、多行粘贴和双击选词。拖到分屏上缘或下缘可跨屏选取；搜索历史输出时可逐项跳转。普通终端输出随窗口和分屏宽度重新折行。每个会话最多保留 50,000 行或 4,194,304 个历史字符格，先到上限时淘汰最早内容。搜索和滚动共用这段历史。退出 Vim 或 less 后会恢复原终端画面。
- **拖入路径**　将文件或目录拖进目标分屏即可插入本地路径，支持多选。zsh、bash 和 fish 用反斜杠转义空格，如 `项目\ A`；Windows 本地 PowerShell 和 cmd 使用引号。按回车执行。
- **打开目录**　本地终端中，命令输入区中的有效目录持续显示下划线，输出中的目录仅在鼠标悬停并按住 ⌘（macOS）或 Ctrl（Windows）时显示下划线，提示符中的目录不参与跳转，相对路径按该行输出时的工作目录解析，切换目录后仍可打开原位置。macOS 用 ⌘ + 单击在 Finder 中打开，Windows 用 Ctrl + 单击在资源管理器中打开。

### SSH 与 SFTP

- **连接主机**　在「设置 → 远程主机」保存地址或 OpenSSH 别名。点击主机名会新开标签；从面板右键菜单连接，则在原位置登录，退出 SSH 后回到原会话。
- **管理文件**　在 SSH 标签页打开远程文件列表，可浏览、重命名、删除和传输整个目录。拖入本地项目即可上传，拖出到 Finder 或资源管理器即可下载。同名传输会提示冲突，递归删除目录前需要确认。

<details>
<summary>认证与平台差异</summary>

用户名、端口和私钥路径可留空，沿用系统 OpenSSH 配置。首次登录时需核对主机指纹。Windows 可把登录密码保存到当前用户的凭据管理器，主机列表和布局文件只保存凭据引用。

macOS 通过标签栏文件夹按钮或「文件 → SFTP 文件…」打开文件列表，复用已认证的 SSH 连接。Windows 需要系统 OpenSSH 客户端，通过「远程文件」单独认证，也支持交互式 SFTP、输入路径跳转和新建目录。Windows 拖出下载会先准备本地临时副本。

</details>

### 外观与设置

- **外观**　可调整字体、配色、光标、背景图和透明度。默认图标为幻彩光标猫，可在「设置 → 外观」切换为经典 `>_`。macOS 的透明度作用于背景，Windows 的透明度作用于整个窗口。
- **设置与更新**　侧栏搜索支持按名称定位配置项；快捷键页可录入自定义组合键。「设置 → 关于」显示更新检查结果。
- **Windows 集成**　可选择 PowerShell、CMD、已检测到的 Git Bash 或 WSL 作为启动命令。选择「最小化到托盘」时，关闭多个窗口只会保留最后一个终端，点击托盘图标可恢复该窗口和会话。

## 快速开始

从 [GitHub Releases](https://github.com/xiongxianzhu/xst/releases/latest) 下载对应安装包。

| 系统 | 安装方式 |
| --- | --- |
| macOS 15+ · Apple Silicon | 下载 `-arm64.dmg`，打开后将 xst 拖入「应用程序」。 |
| macOS 15+ · Intel | 下载 `-x86_64.dmg`，安装方式同上。 |
| Windows 10 1809+ · x64 | 运行 `-windows-x64-setup.exe`，按向导安装。安装包内含所需运行库。 |

启动 xst，出现 shell 提示符后即可输入命令。常用默认快捷键如下。

| 操作 | macOS | Windows |
| --- | --- | --- |
| 打开设置 | ⌘, | Ctrl+, |
| 新建标签 | ⌘T | Ctrl+Shift+T |
| 左右 / 上下分屏 | ⌘D / ⇧⌘D | Ctrl+Shift+D / Ctrl+Shift+E |
| 搜索历史输出 | ⌘F | Ctrl+Shift+F |
| 放大 / 缩小字号 | ⌘+ / ⌘− | Ctrl++ / Ctrl+- |

Windows 也可按 Ctrl+= 放大。在内置 SSH 会话中，拖选文字或双击选词会直接复制，按 Ctrl+V 粘贴。

## 从源码运行

**macOS** 需要支持 Rust 2024 Edition 的工具链和 Xcode Command Line Tools。在仓库根目录运行：

```bash
./scripts/macos.sh run
```

**Windows** 需要 Rust MSVC 工具链、MSVC C++ 桌面开发工具、Windows 11 SDK 和 [Windows App Runtime 2.7 x64](https://learn.microsoft.com/en-us/windows/apps/windows-app-sdk/downloads)。首次构建会从 NuGet 下载依赖并生成 C++/WinRT 头文件。

```powershell
./scripts/windows.ps1 run
```

<details>
<summary>打包与终端类型</summary>

在 Apple Silicon 上构建 Intel 安装包：

```bash
rustup target add x86_64-apple-darwin
./scripts/macos.sh dmg x86_64
```

Windows 使用 Inno Setup 6 打包：

```powershell
./scripts/package-windows.ps1
```

本地会话优先使用已安装的 `xterm-xst`，缺少时回退到 `xterm-256color`。如远端需要此定义，可复制 [terminfo 文件](assets/xterm-xst.terminfo)，在远端运行：

```bash
tic -x -o "$HOME/.terminfo" xterm-xst.terminfo
```

</details>

## 手动发布 macOS

推送稳定版标签后，Actions 会发布两种架构的 DMG。若 Windows 检查阻断发布，待该标签的 macOS 检查通过后，可在仓库根目录使用 Python 3 单独发布 macOS 安装包：

```bash
python3 scripts/publish-macos.py v0.1.30 --dry-run
python3 scripts/publish-macos.py v0.1.30
```

将示例标签替换为目标版本。脚本读取 `GH_TOKEN`、`GITHUB_TOKEN` 或 GitHub HTTPS 凭据，需要 Actions 读取和 Contents 写入权限。可用 `--notes-file notes.md` 指定新版本说明；上传中断后可用相同命令继续，已公开版本只做校验。

[技术路线与内存基准](docs/tech-stack.md) · [开发与测试](AGENTS.md) · [发布工作流](.github/workflows/release.yml) · [MIT 许可证](LICENSE)
