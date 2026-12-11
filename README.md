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

- **会话管理**：多窗口、多标签、上下和左右分屏，每个分屏独立运行 shell。Windows 新窗口的首个 shell 默认从当前用户的主目录启动。新建标签或分屏会继承当前活动分屏的工作目录。可保存和恢复当前标签的分屏布局、各分屏的工作目录和 shell。
- **智能标题**：标签跟随工作目录或 SSH 主机名，支持拖动排序、双击改名。
- **远程主机**：保存 SSH 连接，在新标签页中登录，通过 SFTP 浏览目录、上传、下载、重命名和删除远程项目。
- **终端交互**：中文输入、双击选词、多行粘贴、滚动回看和搜索历史输出，支持高亮匹配项并逐项跳转。
- **全屏应用**支持备用屏幕切换、滚动区域和插删行，退出 Vim 或 less 后可回到原来的终端输出。
- **个性化**：自定义快捷键、字体、配色、光标、透明度和背景图。

## 快速开始

**安装**　适用于 macOS 15 及以上。Apple Silicon Mac 下载 `-arm64.dmg`，Intel Mac 下载 `-x86_64.dmg`。打开 DMG，将 xst 拖入「应用程序」。

**使用**　⌘T 新建标签，⌘D 左右分屏，⇧⌘D 上下分屏。按 ⌘, 打开设置，可切换 zsh、fish 或修改键位。

**拖入路径**　从 Finder 或资源管理器把文件、目录拖到目标终端面板，可在输入位置插入本地路径。普通路径直接显示。zsh、bash 和 fish 用反斜杠转义空格（如 `项目\ A`）和 shell 特殊字符；Windows 本地 PowerShell 和 cmd 使用引号。多选时用空格分隔，按回车执行。

**应用图标**　默认使用幻彩光标猫。在「设置 → 外观 → 应用图标」点击预览卡片，即可切换为经典 `>_`。选择会保存到本机，立即更新 macOS 程序坞和已启用的菜单栏图标，以及 Windows 的运行中窗口图标。Finder 和资源管理器中的应用文件使用打包时的默认图标。

**查找设置**　在设置左上角输入配置项名称，选择结果可直接跳到对应控件。macOS 按 ⌘F、Windows 按 Ctrl+F 聚焦搜索框。可用空格组合关键词，用上下键选择结果，回车定位或按 Esc 清空。Windows 也可搜索已保存的主机名和 SSH 地址。

**SSH 连接**　在「设置 → 远程主机」添加名称和主机地址，也可以填 OpenSSH 配置里的主机别名。用户名、端口和私钥路径可留空，由系统 OpenSSH 选择。保存后，点击主机名称即可新开 SSH 终端标签页。首次登录时在终端中核对主机指纹。Windows 支持选择「密码」或「私钥 / SSH 配置」。密码可以留空，或保存到当前用户的 Windows 凭据管理器。已保存的密码仅用于匹配目标的 OpenSSH 登录密码提示，直接认证；首次信任主机及其他交互提示仍需确认。主机列表与布局文件只记录凭据引用；私钥口令在登录时输入。

**当前面板**　在终端内容区点右键，可以向左、右、上、下分屏，或关闭鼠标所在面板。要在原位置连接 SSH，从右键菜单选择已保存的主机。退出这次 SSH 后会回到原会话。

**SFTP 文件管理**　在从已保存主机打开的 SSH 标签页，macOS 可点击标签栏的文件夹按钮或选择「文件 → SFTP 文件…」，Windows 可点击「远程文件」。双击目录进入；Windows 也可直接编辑路径并按回车跳转，或在工具栏选择「新建目录」。选择上传或下载可传输普通文件及整个目录；重命名和删除针对所选项目，删除非空目录会递归删除其内容并要求确认。传输遇到同名目标会报错，符号链接不会作为文件内容递归复制。

**SFTP 拖放**　把本地文件或文件夹拖入远程文件列表，可上传到当前远程目录。反向拖动列表中的文件或目录到 Finder 或资源管理器，可将副本下载到落点。Windows 会先在本机临时目录准备副本，大目录需要相应的本地空间。

macOS 文件窗口复用该标签已认证的 SSH 连接。Windows 需要安装系统 OpenSSH 客户端，文件窗口单独认证，也可打开「交互式 SFTP」。macOS 主机列表保存在 `~/.config/xst/config.json` 的 `remoteHosts` 项，Windows 保存在 `%APPDATA%\xst\ssh-hosts.txt`。

**检查更新**　在「设置 → 关于」点击「检查更新」，检查进度、最新版本或错误原因会直接显示在当前页。Windows 仅在新版提供 x64 安装包时显示「查看更新」。macOS 可继续下载或安装。

**命令完成提醒**　命令运行至少 10 秒，结束时如果你正在其他标签或窗口，原标签会出现圆点，回到该标签后清除。如果你切到了其他应用，xst 还会请求程序坞图标跳动一次。默认静音，可在「设置 → 终端 → 命令完成提醒」开启系统声音或关闭提醒。zsh 和 fish 新会话自动支持，其他 shell 需发送 OSC 133 的命令开始和结束标记。Windows 默认 PowerShell 使用前台命令历史记录计时，在后台标签显示圆点，窗口未激活时闪动任务栏。用 `&` 启动的后台作业有独立的生命周期，提醒跟随前台命令。

**终端类型**　找到 [xterm-xst 条目](assets/xterm-xst.terminfo) 时，新会话会优先使用它，缺少时回退到 `xterm-256color`。macOS 检查 `/usr/share/terminfo`，让 `top` 等系统程序也能读取该定义。Windows 启动时检查 `TERMINFO` 指定的绝对目录。SSH 远端收到 `TERM=xterm-xst` 时，可把定义文件复制到远端并运行 `tic -x -o "$HOME/.terminfo" xterm-xst.terminfo`。

**源码运行**　在 Mac 上安装支持 Rust 2024 Edition 的工具链和 Xcode Command Line Tools，在仓库根目录执行：

```bash
./scripts/macos.sh
```

在 Apple Silicon 上打包 Intel DMG 时，先运行 `rustup target add x86_64-apple-darwin`，再运行 `./scripts/macos.sh dmg x86_64`。

**Windows 10 1809 及以上 x64**　安装 MSVC C++ 桌面开发工具、Windows 11 SDK、Rust MSVC 工具链和 [Windows App Runtime 2.7 x64](https://learn.microsoft.com/en-us/windows/apps/windows-app-sdk/downloads)。首次构建会从 NuGet 下载带校验和的编译依赖并生成 C++/WinRT 头文件，在 PowerShell 中执行 `./scripts/windows.ps1 run`。单独构建使用 `build`，产物为 `build/windows/xst.exe`。运行该程序需要 x64 Microsoft Visual C++ 运行库和 Windows App Runtime 2.7。

Windows 安装包面向 Windows 10 1809 及以上 x64，内含 Microsoft VC++ 和 Windows App Runtime。使用 Inno Setup 6 打包时，在仓库根目录执行 `./scripts/package-windows.ps1`。

Windows 可在「设置 → 外观 → 等宽字体」选择本机等宽字体。已安装的 MesloLGM Nerd Font Mono 会排在推荐位置。Windows 默认配色为 Catppuccin。正文和提示符文字默认随所选字体实时更新；主题图标和分隔符保留独立的符号字体。关闭「提示符文字跟随字体」可让带 OSC 133 标记的提示符和常见 Powerline 分段使用固定字体。字号支持 6–72 pt，可输入整数或用箭头微调。「设置 → 配色 → 配色方案」使用与 macOS 相同的深色和浅色预设，背景、正文、强调色和 ANSI 色可单独调整。

Windows 可在「设置 → 终端 → 启动命令」选择 Windows PowerShell 或 CMD，也可输入自定义命令。检测到的 PowerShell 7、Git Bash 和已配置的 WSL 会出现在同一下拉列表中。修改后新标签和新分屏使用所选 shell。

Windows 版默认使用深色，在「设置 → 外观 → 主题」可切换浅色或深色，选择独立于系统主题。「外观 → 窗口 → 关闭终端窗口时」可选择直接关闭或最小化到托盘。多次启动的终端共用一个托盘图标；点击可恢复所有隐藏的窗口和会话，右键菜单可打开设置、新建标签页、新建窗口或退出 xst。

Windows 终端顶部的「文件、编辑、视图、窗口、帮助」菜单提供会话、分屏、搜索和布局命令。「帮助 → 关于 xst」和「帮助 → 检查更新」分别打开独立弹窗。「帮助 → 快捷键说明」可查看绑定；点击快捷键后按新组合录入，Esc 取消。外观、配色、终端和快捷键页可单独恢复该页默认值。设置窗口支持拖动边缘调整大小和最大化；拖动不透明度滑块时会实时预览所有终端窗口。

Windows 可用 Alt+1 至 Alt+8 直达标签，Alt+9 切到最后一个，Ctrl+Shift+Tab 切回上一个。Windows 可用 Ctrl+, 或终端右键菜单打开设置。默认使用 Ctrl+Shift+T 新建标签、Ctrl+Shift+D 左右分屏、Ctrl+Shift+E 上下分屏，Ctrl+Shift+C/V 复制和粘贴。Ctrl+Shift+[ 和 Ctrl+Shift+] 在分屏间切换焦点。拖动分隔条时终端内容实时调整。标签均分可用宽度；双击标题可在原位改名，回车保存，Esc 取消。Windows 将配置保存到 `%APPDATA%\xst\settings.ini`。

**跨屏选取文本**　按住鼠标左键拖到当前分屏的上缘或下缘，停留即可向对应方向滚动并继续选取。将鼠标移回分屏中间可暂停滚动，松开后可以复制整个选区。

**搜索历史输出**　macOS 按 ⌘F，Windows 按 Ctrl+Shift+F，在窗口右上角搜索当前分屏。所有匹配项都会高亮，当前项以另一种颜色标出。计数按「当前序号/总数」显示。点击上下按钮，或在搜索框内按 ↑、↓ 循环切换。按回车或点击终端即可继续输入命令，搜索栏保持打开。在搜索框内按 Esc 关闭。

**窗口透明度**　macOS 在「设置 → 外观 → 窗口」调整「背景不透明度」，范围为 0% 到 100%，背景图随底色一起变化，文字和光标保持清晰。Windows 在设置中调整「窗口不透明度」，默认为 95%，范围为 20% 到 100%，作用于整个窗口。背景图片覆盖标题栏、标签栏与终端内容，图片强度默认 10%，拖动时实时预览。

**保存与恢复布局**　在 macOS「文件」菜单或 Windows 终端右键菜单选择「保存当前布局」，再次保存会更新这份布局。「恢复已存布局」会新建标签，按保存的分屏方向、比例、工作目录和 shell 启动新会话，并选中原活动分屏。Windows 默认 PowerShell 会报告当前目录，其他 shell 可通过 OSC 9;9 报告目录。没有目录信息时使用启动目录。

## 手动发布 macOS

推送稳定版标签后，Actions 会发布两种架构的 DMG。若 Windows 检查阻断发布，待该标签的 macOS 检查通过后，可在仓库根目录使用 Python 3 单独发布 macOS 安装包：

```bash
python3 scripts/publish-macos.py v0.1.30 --dry-run
python3 scripts/publish-macos.py v0.1.30
```

将示例标签替换为目标版本。脚本读取 `GH_TOKEN`、`GITHUB_TOKEN` 或 GitHub HTTPS 凭据，需要 Actions 读取和 Contents 写入权限。可用 `--notes-file notes.md` 指定新版本说明；上传中断后可用相同命令继续，已公开版本只做校验。

[技术路线与内存基准](docs/tech-stack.md) · [开发与测试](AGENTS.md) · [发布工作流](.github/workflows/release.yml) · [MIT 许可证](LICENSE)
