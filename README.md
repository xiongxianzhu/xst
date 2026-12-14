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

macOS · **Catppuccin Mocha** · fish + Starship · MesloLGS NF

终端背景不透明度为 90%，仅首图启用背景图，强度为 12%。玻璃透出的光色来自后方的模拟窗口。项目、主机和命令输出均为示例。点击截图可查看原图。

[![带自定义背景图的 xst 终端，显示 fish 欢迎语和 Starship 提示符](assets/screenshots/terminal-wallpaper.webp)](assets/screenshots/terminal-wallpaper.webp)

| 单窗口 · 系统信息 | 多标签 · Git 历史 |
| --- | --- |
| [![无背景图的 Catppuccin 终端显示 fastfetch 示例输出](assets/screenshots/terminal.webp)](assets/screenshots/terminal.webp) | [![四个标签页中选中 atlas，查看分支合并记录](assets/screenshots/terminal-tabs.webp)](assets/screenshots/terminal-tabs.webp) |

### 三分屏工作区

左侧浏览 Rust 源码，右上运行单元测试，右下查看 Git 工作区状态。

[![在同一个标签页内嵌套左右和上下分屏，分别显示代码、测试和版本管理](assets/screenshots/terminal-panes.webp)](assets/screenshots/terminal-panes.webp)

### SSH 与 SFTP

| SSH · 预发布环境 | SFTP · 远程文件 |
| --- | --- |
| [![在模拟 SSH 会话中查看预发布环境的容器状态](assets/screenshots/ssh.webp)](assets/screenshots/ssh.webp) | [![在远程文件窗口浏览 /srv/atlas 并选中 releases 目录](assets/screenshots/sftp.webp)](assets/screenshots/sftp.webp) |

| 远程主机 | 编辑连接 |
| --- | --- |
| [![设置中保存的四台示例主机](assets/screenshots/settings-hosts.webp)](assets/screenshots/settings-hosts.webp) | [![玻璃弹窗内的主机地址、端口和认证方式](assets/screenshots/settings-edit.webp)](assets/screenshots/settings-edit.webp) |

### 设置

| 应用图标与字体 | Catppuccin 配色 |
| --- | --- |
| [![在外观设置中选择幻彩光标猫和 MesloLGS NF 字体](assets/screenshots/settings-appearance.webp)](assets/screenshots/settings-appearance.webp) | [![Catppuccin 主题的界面颜色和 ANSI 调色板](assets/screenshots/settings-colors.webp)](assets/screenshots/settings-colors.webp) |

<details>
<summary>查看快捷键设置</summary>

[![在快捷键设置中查看窗口与应用的按键绑定](assets/screenshots/settings-shortcuts.webp)](assets/screenshots/settings-shortcuts.webp)

</details>

## 功能特性

### 标签与分屏

- **组织会话**　标签标题跟随工作目录或 SSH 主机名。拖动标签可排序，双击可改名。macOS 拖动时会显示标签名胶囊，松手后移到高亮位置，按 Esc 或在标签栏外松手可取消。右键当前面板可向四个方向分屏或关闭它。
- **分屏标题**　双击分屏顶部的三个圆点或已有标题即可原位编辑，也可右键选择「设置分屏标题」。回车保存，Esc 取消，清空后保存可恢复默认显示。标题和标签页名称相互独立，会随分屏移动并保存到布局中。
- **移动分屏**　按住分屏顶部的三个圆点或标题，拖到同一标签页内的另一个分屏。macOS 和 Windows 都在移动达到 4 个逻辑单位后开始拖动，双击时轻微抖动不会触发预览。macOS 用跟随鼠标的玻璃胶囊标明正在移动的会话，松手后分屏平滑移入新位置。Windows 拖动时显示缩小的分屏快照。无论当前是左右还是上下布局，拖到目标的左、右边缘都会左右排列，拖到上、下边缘都会上下排列。半块高亮时松开，分屏会放到高亮的一侧。拖到中央、整块高亮时松开可交换位置。按 Esc 或拖回原分屏松开可取消。只想调整大小时，直接拖动分隔线。
- **恢复布局**　保存当前标签的分屏结构、工作目录和 shell。恢复时会新开标签，并选中原活动分屏。
- **命令完成提醒**　前台命令运行至少 10 秒后结束，后台标签会显示圆点。切到其他应用时，macOS 可跳动程序坞图标，Windows 可闪动任务栏。提醒方式可在「设置 → 终端」调整。

### 终端与路径

- **文本操作**　支持中文输入、多行粘贴和双击选词。拖到分屏上缘或下缘可跨屏选取；搜索历史输出时可逐项跳转。普通终端输出随窗口和分屏宽度重新折行。每个会话最多保留 50,000 行或 4,194,304 个历史字符格，先到上限时淘汰最早内容。搜索和滚动共用这段历史。退出 Vim 或 less 后会恢复原终端画面。
- **拖入路径**　将文件或目录拖进目标分屏即可插入本地路径，支持多选。zsh、bash 和 fish 用反斜杠转义空格，如 `项目\ A`；Windows 本地 PowerShell 和 cmd 使用引号。按回车执行。
- **打开目录**　本地终端中，命令输入区中的有效目录持续显示下划线，输出中的目录仅在鼠标悬停并按住 ⌘（macOS）或 Ctrl（Windows）时显示下划线，提示符中的目录不参与跳转，相对路径按该行输出时的工作目录解析，切换目录后仍可打开原位置。macOS 用 ⌘ + 单击在 Finder 中打开，Windows 用 Ctrl + 单击在资源管理器中打开。

### SSH 与 SFTP

- **连接主机**　在「设置 → 远程主机」保存地址或 OpenSSH 别名。点击主机信息区会新开标签，右侧「…」菜单可编辑或删除配置。从面板右键菜单连接，则在原位置登录，退出 SSH 后回到原会话。
- **管理文件**　在 SSH 标签页打开远程文件列表，可浏览、重命名、删除和传输整个目录。拖入本地项目即可上传，拖出到 Finder 或资源管理器即可下载。同名传输会提示冲突，递归删除目录前需要确认。
- **断点续传**　在远程文件窗口上传或下载单个文件时，如果传输中断，重新连接同一主机，再次选择相同的源文件和目标路径。xst 会检查文件大小、修改时间，并抽查已传部分的开头、中间和末尾。检查通过就从断点继续，发现变化则从头传输。完成前不会占用正式文件名，也不会覆盖已有目标。

<details>
<summary>认证与平台差异</summary>

「认证方式」可选「私钥 / SSH 配置」或「密码」。首次登录时需核对主机指纹。

- **私钥 / SSH 配置**　原有主机默认沿用此方式。用户名、端口和私钥路径可留空，使用系统 OpenSSH 配置。
- **密码**　新建时留空会在连接时询问。填写后保存在 macOS 钥匙串或 Windows 凭据管理器中，配置与布局均不保存明文密码。编辑同一连接时留空保留原密码，修改地址、用户名或端口后需重新填写，留空则改为连接时输入。
- 通过设置切回私钥认证或删除主机会移除对应的已存密码。

macOS 通过标签栏文件夹按钮或「文件 → SFTP 文件…」打开文件列表，复用已认证的 SSH 连接。Windows 需要系统 OpenSSH 客户端，通过「远程文件」单独认证，也支持交互式 SFTP。

两端都可以在顶部输入绝对或相对路径，按回车跳转，按 Esc 恢复当前路径。列表按名称、类型、字节展示。底部可新建目录、上传文件或目录、下载、重命名和删除。macOS 远程文件窗口跟随应用配色，macOS 26 及以上使用液态玻璃。

在同一远程文件窗口中，把文件或文件夹拖到目录行即可移动，Windows 也可拖到左上角的「上层」按钮。移动直接在服务器上完成，同名时保留原文件。拖到本地则下载副本。上传和下载时，底部显示当前文件或目录名。百分比按当前文件计算，悬停可查看完整源路径。

续传要求保留目标目录中的 `.xst-upload-*` 或 `.xst-download-*` 临时目录及本机断点记录。下载时服务器需要提供文件大小和修改时间。目录传输、交互式 SFTP 和每次使用不同临时路径的拖出操作不适用。抽查不能代替完整校验，重要文件建议另行核对 SHA-256。

</details>

### 外观与设置

- **外观**　可调整字体、配色、光标、背景图和透明度。默认图标为幻彩光标猫，可从终端右键菜单打开「设置」，在「外观」切换为经典 `>_`。macOS 的透明度只作用于背景。深浅主题下，半透明终端使用液态玻璃（macOS 26 起）或磨砂，0% 完全透明，100% 使用实色。Windows 的透明度作用于整个窗口。
- **界面字体**　菜单、设置和分屏标题优先使用本机的 PingFang SC（苹方简体）。未安装时，Windows 优先回退到微软雅黑 UI，macOS 回退到系统字体。更改终端等宽字体不会改变界面字体。
- **设置与更新**　侧栏搜索支持按名称定位配置项，快捷键页可录入自定义组合键。通过「帮助 → 检查更新」或「设置 → 关于」检查新版本。
- **macOS 后台下载**　点击「后台下载」后，标题栏圆环显示下载进度。点击圆环可查看详细进度，关闭详情后下载继续。校验通过后可选择稍后重启。
- **Windows 应用内下载**　发现新版后点击「下载更新」。下载期间可取消，也可以关闭设置窗口继续使用终端，重新打开任一更新入口即可查看进度。安装包大小和 SHA-256 均校验通过后才会出现「退出并安装」。请先保存工作，确认后 xst 会启动安装向导并关闭本次运行的终端会话。下载不会自动安装。
- **Windows 集成**　可选择 PowerShell、CMD、已检测到的 Git Bash 或 WSL 作为启动命令。终端主窗口最小尺寸为 540 × 320 DIP，按系统缩放比例换算。
- **Windows 托盘**　启动时默认同时显示任务栏和托盘图标。按 Ctrl+, 打开「设置 → 外观 → 窗口」，可以关闭「显示托盘图标」。选择「最小化到托盘」会自动开启并锁定此开关，切回「直接关闭」后可手动关闭。关闭最后一个窗口时，前者保留会话，点击托盘图标即可恢复，后者直接退出。只开启托盘图标不会改变关闭行为。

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
| 新建窗口 / 标签页 | ⌘N / ⌘T | Ctrl+N / Ctrl+T |
| 左右 / 上下分屏 | ⌘D / ⇧⌘D | Ctrl+D / Ctrl+Shift+D |
| 关闭当前分屏 / 整个标签页 | ⌘W / ⇧⌘W | Ctrl+W / Ctrl+Shift+W |
| 上一个 / 下一个分屏 | ⌘[ / ⌘] | Ctrl+[ / Ctrl+] |
| 上一个 / 下一个标签页 | ⌥⌘[ / ⌥⌘] | Ctrl+Alt+[ / Ctrl+Alt+] |
| 第 1–8 个 / 最后一个标签页 | ⌘1–8 / ⌘9 | Ctrl+1–8 / Ctrl+9 |
| 重命名标签页 | ⇧⌘R | Ctrl+Shift+R |
| 复制 / 粘贴 | ⌘C / ⌘V | Ctrl+C / Ctrl+V |
| 搜索历史输出 | ⌘F | Ctrl+F |
| 下一个 / 上一个匹配项 | ⌘G / ⇧⌘G | Ctrl+G / Ctrl+Shift+G |
| 放大 / 缩小字号 | ⌘+ / ⌘− | Ctrl++ / Ctrl+- |
| 保存 / 恢复布局 | ⇧⌘S / ⇧⌘O | Ctrl+Shift+S / Ctrl+Shift+O |
| 最小化 / 退出 xst | ⌘M / ⌘Q | Ctrl+M / Ctrl+Q |

Windows 有选区时 Ctrl+C 复制，无选区时仍向前台程序发送中断。内置 SSH 会话中拖选文字或双击选词会直接复制。默认也可按 Ctrl+Shift+V 粘贴、Ctrl+= 放大。

**Windows 旧版用户注意**　Ctrl+Shift+D 现在是上下分屏，Ctrl+Shift+W 会关闭整个标签页。原有自定义组合优先保留。需要把 Ctrl+D、Ctrl+W 等交还 shell 时，在「设置 → 快捷键」点击对应操作的快捷键，按 Delete 清除或录入新组合。

## 从源码运行

**macOS** 需要支持 Rust 2024 Edition 的工具链和包含 Swift 6.2 或更高版本的 Xcode Command Line Tools。在仓库根目录运行：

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
