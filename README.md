<div align="center">
  <img src="assets/icons/cursor-cat/xst-rounded.svg" width="96" height="96" alt="xst 幻彩光标猫">
  <h1>xst</h1>
  <p>Super Terminal · 共享 Rust 终端内核，原生 macOS 和 Windows 客户端。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15%2B-343A40?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="macOS 15 及以上">
    <img src="https://img.shields.io/badge/macOS-arm64_%2B_amd64-526476?style=for-the-badge" alt="Apple Silicon · arm64 和 Intel · amd64">
    <img src="https://img.shields.io/badge/Windows_10_1809%2B-amd64-426789?style=for-the-badge" alt="Windows 10 1809 及以上 amd64">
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

### 网络代理

在「设置 → 网络代理」选择模式，点击「保存代理」后新开本地标签或分屏。已有会话、系统全局设置和内置 SSH、SFTP 连接不受影响。

- **系统代理**　默认使用系统静态代理。未配置时沿用启动 xst 时的环境变量，不执行 PAC 脚本或自动发现。
- **直连**　清除新会话继承的 `http_proxy`、`https_proxy`、`all_proxy` 和 `no_proxy`。
- **自定义**　选择 HTTP、HTTPS 或 SOCKS5，填写地址和端口，例如 `127.0.0.1:7890`。账号和密码可同时留空。「测试连接」用当前输入尝试通过代理连接 `github.com:443`，显示建立隧道所需的时间，不会保存配置。

只有读取代理环境变量的命令会遵循这些设置。自定义模式保留原有的 `no_proxy` 例外，shell 启动脚本和工具自身的配置也可能改变连接方式。密码保存在 Windows 凭据管理器或 macOS 钥匙串。启用认证后，子进程可从代理环境变量读取凭据，请勿直接分享环境变量输出。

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

- **组织会话**　macOS 本地标签显示当前分屏的前台程序和工作目录，例如 `claude ~/w/aiap-backend`。退出程序后恢复为 shell 名和目录。Windows 本地标签沿用目录名，SSH 标签显示主机名。拖动标签可排序，双击可改名。macOS 上清空名称并回车可恢复自动标题。macOS 单标签窗口只在自定义名称或改名时显示标签栏。打开多个窗口后，按住标签名或标题栏右上角的双窗图标，拖到另一窗口预览合并顺序。拖到顶部可按位置插入，拖到正文则追加到末尾。移走最后一个标签后原窗口自动关闭。多标签窗口还可拖出标签到桌面独立成窗。按 Esc 或拖回原窗口正文松手可取消。右键当前面板可向四个方向分屏或关闭它。
- **分屏标题**　双击分屏顶部的三个圆点或已有标题即可原位编辑，也可右键选择「设置分屏标题」。回车保存，Esc 取消，清空后保存可恢复默认显示。标题和标签页名称相互独立，会随分屏移动并保存到布局中。
- **移动分屏**　按住分屏顶部的三个圆点或标题，拖到同一标签页内的另一个分屏。macOS 和 Windows 都在移动达到 4 个逻辑单位后开始拖动，双击时轻微抖动不会触发预览。macOS 用跟随鼠标的玻璃胶囊标明正在移动的会话，松手后分屏平滑移入新位置。Windows 拖动时显示缩小的分屏快照。无论当前是左右还是上下布局，拖到目标的左、右边缘都会左右排列，拖到上、下边缘都会上下排列。半块高亮时松开，分屏会放到高亮的一侧。拖到中央、整块高亮时松开可交换位置。按 Esc 或拖回原分屏松开可取消。只想调整大小时，直接拖动分隔线。
- **恢复布局**　保存当前标签的分屏结构、标题、工作目录和 shell。恢复时会新开标签，并选中原活动分屏。跨系统恢复时使用本机 shell 和主目录。布局引用的 SSH 主机需保留原 ID。
- **关闭提醒**　关闭分屏、标签、窗口或退出应用时，若检测到仍在运行的程序或 SSH 连接，xst 会汇总提醒一次。按回车或 Esc 取消，空闲时直接关闭。可在「设置 → 终端 → 关闭时提醒正在运行的程序」中关闭。检测依赖系统进程信息，纯 shell 内建任务和脱离会话的进程可能无法识别。
- **命令完成提醒**　前台命令运行至少 10 秒后结束，后台标签会显示圆点。切到其他应用时，macOS 可跳动程序坞图标，Windows 可闪动任务栏。提醒方式可在「设置 → 终端」调整。

### 终端与路径

- **配置目录**　Windows 和 macOS 都在 `~/.config/xst/` 使用 UTF-8 JSON。`config.json` 保存设置，`ssh-hosts.json` 保存 SSH 主机列表，`layout.json` 保存分屏布局。在「设置 → 终端 → 配置文件」点击「打开所在目录」即可查看。
- **跨设备使用**　将主机列表和布局一起复制到目标设备。密码和私钥不会随 JSON 转移，请在目标设备上重新配置。macOS 暂不支持恢复包含 Windows 独立 SFTP 终端的布局。
- **文本操作**　支持中文输入、多行粘贴和双击选词。拖到分屏上缘或下缘可跨屏选取；搜索历史输出时可逐项跳转。普通终端输出随窗口和分屏宽度重新折行。每个会话最多保留 50,000 行或 4,194,304 个历史字符格，先到上限时淘汰最早内容。搜索和滚动共用这段历史。退出 Vim 或 less 后会恢复原终端画面。
- **拖入路径**　将文件或目录拖进目标分屏即可插入本地路径，支持多选。zsh、bash 和 fish 用反斜杠转义空格，如 `项目\ A`；Windows 本地 PowerShell 和 cmd 使用引号。按回车执行。
- **打开网址**　本地和 SSH 终端中，按住 ⌘（macOS）或 Ctrl（Windows）悬停在 HTTP、HTTPS 地址上，指针变为手形，单击用本机默认浏览器打开。普通拖动仍可选择文本。远端输出的 `localhost` 和 `127.0.0.1` 在浏览器中指向本机。
- **打开目录**　本地终端中，命令输入区中的有效目录持续显示下划线，输出中的目录仅在鼠标悬停并按住 ⌘（macOS）或 Ctrl（Windows）时显示下划线，提示符中的目录不参与跳转，相对路径按该行输出时的工作目录解析，切换目录后仍可打开原位置。macOS 用 ⌘ + 单击在 Finder 中打开，Windows 用 Ctrl + 单击在资源管理器中打开。

### SSH 与 SFTP

- **连接主机**　在「设置 → 远程主机」保存地址或 OpenSSH 别名。点击主机信息区会新开标签，右侧「…」菜单可编辑或删除配置。从面板右键菜单连接，则在原位置登录，退出 SSH 后回到原会话。
- **分组**　在添加或编辑主机时填写分组名称。填写相同组名的主机会归在一起，清空组名可移回「未分组」。设置中可按组名搜索，终端右键菜单按组展开。
- **代理**　每台主机可选择 HTTP、HTTPS 或 SOCKS5，地址填写 `127.0.0.1:1080`、`proxy.example.com:443` 或 `[::1]:1080`。HTTP 和 HTTPS 代理须允许 CONNECT 到目标端口，HTTPS 还会校验代理证书。SSH 和 SFTP 使用相同代理，失败时不会改为直连。选「默认」沿用系统 OpenSSH 配置。
- **代理认证**　需要认证时填写代理账号和密码，免认证时两项留空。HTTP 和 HTTPS 支持 [Basic](https://www.rfc-editor.org/rfc/rfc7617.html)，SOCKS5 支持[用户名密码认证](https://www.rfc-editor.org/rfc/rfc1929.html)。HTTP 和 SOCKS5 本身不加密代理凭据，跨不可信网络请使用 HTTPS 代理。密码单独保存在 macOS 钥匙串或 Windows 凭据管理器。编辑时留空密码可保留原凭据，变更协议、地址或账号须重新输入，清空账号和密码可移除认证。
- **管理文件**　在 SSH 标签页打开远程文件列表，可浏览、重命名、删除和传输整个目录。拖入本地项目即可上传，拖出到 Finder 或资源管理器即可下载。同名传输会提示冲突，递归删除目录前需要确认。
- **断点续传**　在远程文件窗口上传或下载单个文件时，如果传输中断，重新连接同一主机，再次选择相同的源文件和目标路径。xst 会检查文件大小、修改时间，并抽查已传部分的开头、中间和末尾。检查通过就从断点继续，发现变化则从头传输。完成前不会占用正式文件名，也不会覆盖已有目标。

<details>
<summary>认证与平台差异</summary>

「认证方式」可选「私钥 / SSH 配置」或「密码」。首次登录时需核对主机指纹。

- **私钥 / SSH 配置**　原有主机默认沿用此方式。用户名、端口和私钥路径可留空，使用系统 OpenSSH 配置。
- **密码**　新建时留空会在连接时询问。填写后保存在 macOS 钥匙串或 Windows 凭据管理器中，配置与布局均不保存明文密码。编辑同一连接时留空保留原密码，修改地址、用户名或端口后需重新填写，留空则改为连接时输入。
- 通过设置切回私钥认证或删除主机会移除对应的已存密码。

macOS 通过右上角文件夹按钮或「文件 → SFTP 文件…」打开当前分屏的文件列表。从设置或右键连接的主机会复用已认证的 SSH 连接。直接输入 `ssh user@host`、`ssh -p 2222 user@host` 或 `ssh 别名` 也会显示入口。若 OpenSSH 没有可复用的连接，打开文件列表时可能需要再次认证。纯转发、单次远程命令和命令行显式指定 `ProxyCommand` 的连接不显示入口。

Windows 需要系统 OpenSSH 客户端，通过「远程文件」单独认证，也支持交互式 SFTP。

两端都可以在顶部输入绝对或相对路径，按回车跳转，按 Esc 恢复当前路径。列表按名称、类型、字节展示。底部可新建目录、上传文件或目录、下载、重命名和删除。macOS 远程文件窗口跟随应用配色，macOS 26 及以上使用液态玻璃。

在同一远程文件窗口中，把文件或文件夹拖到目录行即可移动，Windows 也可拖到左上角的「上层」按钮。移动直接在服务器上完成，同名时保留原文件。拖到本地则下载副本。上传和下载时，底部显示当前文件或目录名。百分比按当前文件计算，悬停可查看完整源路径。

续传要求保留目标目录中的 `.xst-upload-*` 或 `.xst-download-*` 临时目录及本机断点记录。下载时服务器需要提供文件大小和修改时间。目录传输、交互式 SFTP 和每次使用不同临时路径的拖出操作不适用。抽查不能代替完整校验，重要文件建议另行核对 SHA-256。

</details>

### 资源监控与动态口令

在「视图」或终端右键菜单勾选需要的工具。只勾选一项时仅显示该工具。两项都勾选并停靠在同一边时，点左上角波形与钥匙标签切换，勾选状态不变。取消勾选即可关闭该工具，包括当前未选中的标签。

拖动标题靠近终端左边或右边，看到「松开吸附到左侧」或「松开吸附到右侧」后松手。拖出其中一块后，另一块不再显示它的标签。分别停在两边即可同时查看。macOS 还可以把一个浮层拖到另一个浮层上合并。

点重叠窗口按钮独立浮动，点侧栏按钮返回原停靠边。浮动时拖边或角调整宽高，停靠时拖靠近终端正文的一侧调宽，高度跟随终端。窗口太窄时会将其中一块转为浮层。面板尺寸在当前窗口内切换时保留。

- **资源监控**　默认跟随当前分屏。点主机名称可以选择本机或本窗口内已连接的 SSH 主机，点图钉固定或恢复跟随。显示系统版本、架构、运行时长、CPU 使用率和最高温度、内存使用率及容量、Swap、磁盘、网络和可用的系统负载。内存使用率为（总量 − 可用量）÷ 总量。曲线最多保留 60 秒，隐藏面板停止采样。CPU 曲线按近期峰值自动调整量程，当前范围标在图旁。低于 0.1% 的非零使用率显示为 `<0.1%`，首次采样或缺少数据时显示「—」。
- **温度**　显示本次采样中可识别的 CPU 传感器最高值。macOS 本机读取系统传感器，Windows 读取已运行的 LibreHardwareMonitor 或 OpenHardwareMonitor 提供的 CPU 温度。Linux 远程主机读取可访问的 hwmon 或 CPU 热区，远程 macOS 可使用主机已有的 `osx-cpu-temp`。无有效读数时显示「—」，不会请求管理员权限。
- **远程采集**　支持有 POSIX shell 和常用系统工具的 Linux、macOS 主机，无须安装常驻程序。macOS 从设置或右键连接时复用 SSH 会话。直接输入 `ssh user@host`、`ssh -p 2222 user@host` 或 `ssh 别名` 也能跟随和固定，支持范围与 SFTP 相同。自动跟随时静默连接，若需要再次认证，点面板顶部的主机名并重新选择该主机。退出 SSH 后解除对应的固定并恢复跟随。Windows 对已配置主机使用单独的 OpenSSH 连接采集，可能需要再次认证。
- **动态口令**　点「+」导入包含单个 OTP 的二维码图片、从剪贴板粘贴 `otpauth://` 链接，或手动填写名称和 Base32 密钥。确认账号、算法和位数后保存。点击口令只复制数字。有多个账号时，按住卡片上下拖动即可排序，松手后自动保存。拖到列表边缘可以滚动，按 Esc 或在列表外松手取消。右上角「…」可编辑或删除账号。
- **口令类型**　[TOTP](https://www.rfc-editor.org/rfc/rfc6238.html) 按时间更新，默认 30 秒，可调整为 1–86400 秒。[HOTP](https://www.rfc-editor.org/rfc/rfc4226.html) 按计数器生成，通过「… → 下一码」推进，重复复制不改变计数。可选 SHA‑1、SHA‑256、SHA‑512 和 6–8 位，请与服务端设置保持一致。
- **凭据**　二维码在本机解析，密钥保存在 macOS 钥匙串或 Windows 凭据管理器，布局和配置文件不保存密钥。复制结果会进入系统剪贴板。删除前请确认有其他登录或恢复方式。

### 外观与设置

- **关闭动效（macOS）**　在「设置 → 外观 → 窗口」中切换「关闭时粒子消散」。默认开启，点击标签、资源监控面板、动态口令面板或应用内玻璃弹窗的关闭按钮时生效。系统开启减少动效、高对比度或低电量模式时自动跳过。
- **外观**　可调整字体、配色、光标、背景图和透明度。默认图标为幻彩光标猫，可从终端右键菜单打开「设置」，在「外观」切换为经典 `>_`。macOS 的透明度只作用于背景。深浅主题下，半透明终端使用液态玻璃（macOS 26 起）或磨砂，0% 完全透明，100% 使用实色。Windows 11 开启系统透明效果后，1%–99% 使用实时玻璃，透出环境色并柔化后方文字，终端文字与光标保持清晰。0% 清除背景，100% 不透底。Windows 10 或合成不可用时使用半透明底色，关闭透明效果或开启高对比度时使用实色。
- **界面字体**　菜单、设置和分屏标题优先使用本机的 PingFang SC（苹方简体）。未安装时，Windows 优先回退到微软雅黑 UI，macOS 回退到系统字体。更改终端等宽字体不会改变界面字体。
- **设置与更新**　侧栏搜索支持按名称定位配置项，快捷键页可录入自定义组合键。通过「帮助 → 检查更新」或「设置 → 关于」检查新版本。
- **macOS 后台下载**　点击「后台下载」后，标题栏圆环显示下载进度。点击圆环可查看详细进度，关闭详情后下载继续。校验通过后可选择稍后重启。
- **Windows 检查更新**　通过 [GitHub 公开发布页](https://github.com/xiongxianzhu/xst/releases/latest) 确认最新稳定版，无需 GitHub API 或令牌。发现新版后，读取对应版本的 Windows 安装包大小和同名 `.sha256` 文件。检查失败时可重试或直接打开发布页。
- **Windows 应用内下载**　点击「后台下载」后，更新弹窗或设置窗口自动收起。点击标题栏左侧的进度环可查看下载和校验状态。下载期间可取消，也可以关闭设置窗口继续使用终端。安装包大小和 SHA-256 均校验通过后才会出现「退出并安装」。请先保存工作，确认后 xst 会启动安装向导并关闭本次运行的终端会话。下载不会自动安装。
- **Windows 集成**　可选择 PowerShell、CMD、已检测到的 Git Bash 或 WSL 作为启动命令。终端主窗口最小尺寸为 540 × 320 DIP，按系统缩放比例换算。
- **Windows 托盘**　启动时默认同时显示任务栏和托盘图标。按 Ctrl+, 打开「设置 → 外观 → 窗口」，可以关闭「显示托盘图标」。选择「最小化到托盘」会自动开启并锁定此开关，切回「直接关闭」后可手动关闭。关闭最后一个窗口时，前者保留会话，点击托盘图标即可恢复，后者直接退出。只开启托盘图标不会改变关闭行为。

## 快速开始

从 [GitHub Releases](https://github.com/xiongxianzhu/xst/releases/latest) 下载对应安装包。文件名中的 `<版本>` 为不带 `v` 的版本号。`amd64` 适用于 Intel 和 AMD 的 64 位 x86 处理器。

| 系统 | 安装方式 |
| --- | --- |
| macOS 15+ · Apple Silicon | 下载 `xst-<版本>-macos-arm64.dmg`，打开后将 xst 拖入「应用程序」。 |
| macOS 15+ · Intel | 下载 `xst-<版本>-macos-amd64.dmg`，安装方式同上。 |
| Windows 10 1809+ · amd64 | 运行 `xst-<版本>-windows-amd64.exe`，按向导安装。安装包内含所需运行库。 |

Windows 安装程序会把安装目录加入当前用户的 `PATH`。在文件资源管理器中打开文件夹，在地址栏输入 `xst` 或 `xst .` 并回车，终端就会从该文件夹启动。从开始菜单或桌面快捷方式启动时，默认进入用户主目录。

v0.1.61 及更早版本的安装包沿用旧文件名。从旧版升级时，若应用内无法下载，请从发布页手动下载安装一次。

启动 xst，出现 shell 提示符后即可输入命令。常用默认快捷键如下。

| 操作 | macOS | Windows |
| --- | --- | --- |
| 打开设置 | ⌘, | Ctrl+, |
| 新建窗口 / 标签页 | ⌘N / ⌘T | Ctrl+N / Ctrl+T |
| 显示 / 隐藏资源监控 | ⇧⌘M | Ctrl+Shift+M |
| 显示 / 隐藏动态口令 | ⇧⌘K | Ctrl+Shift+K |
| 左右 / 上下分屏 | ⌘D / ⇧⌘D | Ctrl+D / Ctrl+Shift+D |
| 关闭当前分屏 / 整个标签页 | ⌘W / ⇧⌘W | Ctrl+W / Ctrl+Shift+W |
| 上一个 / 下一个分屏 | ⌘[ / ⌘] | Ctrl+[ / Ctrl+] |
| 上一个 / 下一个标签页 | ⌥⌘[ / ⌥⌘] | Ctrl+Alt+[ / Ctrl+Alt+] |
| 第 1–8 个 / 最后一个标签页 | ⌘1–8 / ⌘9 | Ctrl+1–8 / Ctrl+9 |
| 重命名标签页 | ⇧⌘R | Ctrl+Shift+R |
| 复制 / 粘贴 | ⌘C / ⌘V | Ctrl+C / Ctrl+V |
| 全选当前分屏（含滚动历史） | ⌘A | Ctrl+A |
| 搜索历史输出 | ⌘F | Ctrl+F |
| 下一个 / 上一个匹配项 | ⌘G / ⇧⌘G | Ctrl+G / Ctrl+Shift+G |
| 放大 / 缩小字号 | ⌘+ / ⌘− | Ctrl++ / Ctrl+- |
| 保存 / 恢复布局 | ⇧⌘S / ⇧⌘O | Ctrl+Shift+S / Ctrl+Shift+O |
| 最小化 / 退出 xst | ⌘M / ⌘Q | Ctrl+M / Ctrl+Q |

终端背景不透明度默认为 50%，已有配置保留原值。拖动滑块可实时预览。调到 0% 时背景和壁纸完全透明，文字与光标保持可见。

Windows 有选区时 Ctrl+C 复制，无选区时仍向前台程序发送中断。内置 SSH 会话中拖选文字或双击选词会直接复制。默认也可按 Ctrl+Shift+V 粘贴、Ctrl+= 放大。

**Windows 旧版用户注意**　Ctrl+Shift+D 现在是上下分屏，Ctrl+Shift+W 会关闭整个标签页。原有自定义组合优先保留。需要把 Ctrl+A、Ctrl+D、Ctrl+W 等交还 shell 时，在「设置 → 快捷键」点击对应操作的快捷键，按 Delete 清除或录入新组合。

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

macOS 打包需要 Python 3 和 venv。首次运行时，脚本在 `build/dmg-tools` 隔离环境中下载 dmgbuild 及其依赖，写入 Finder 拖拽安装布局。

在 Apple Silicon 上构建 Intel 安装包：

```bash
rustup target add x86_64-apple-darwin
./scripts/macos.sh dmg x86_64
```

Windows 使用 Inno Setup 6 打包：

```powershell
./scripts/package-windows.ps1
```

运行 `pwsh -File ./scripts/test-windows-path.ps1` 可在临时注册表子键中验证首次安装、重复安装、更换目录和卸载，不会修改当前用户的 `PATH`。

本地会话优先使用已安装的 `xterm-xst`，缺少时回退到 `xterm-256color`。如远端需要此定义，可复制 [terminfo 文件](assets/xterm-xst.terminfo)，在远端运行：

```bash
tic -x -o "$HOME/.terminfo" xterm-xst.terminfo
```

</details>

## 发布说明

推送版本标签前，在 `releases/<标签>.md` 编写中文更新说明，参考 [v0.1.63](releases/v0.1.63.md)。首段概括变化，依次使用「新增功能」「使用体验」「问题修复」「升级提示」二级标题，无内容的分类可省略。每条说明写明用户能看到的变化，单平台改动注明平台。末行附上前一版到本版的完整变更链接。发布流程检查格式，并生成不超过 1200 字的应用内纯文本说明。

## 手动发布 macOS

推送稳定版标签后，Actions 会发布两种架构的 DMG。若 Windows 检查阻断发布，待该标签的 macOS 检查通过后，可在仓库根目录使用 Python 3 单独发布 macOS 安装包：

```bash
python3 scripts/publish-macos.py v0.1.30 --dry-run
python3 scripts/publish-macos.py v0.1.30
```

将示例标签替换为目标版本。脚本读取 `GH_TOKEN`、`GITHUB_TOKEN` 或 GitHub HTTPS 凭据，需要 Actions 读取和 Contents 写入权限。可用 `--notes-file notes.md` 指定新版本说明；上传中断后可用相同命令继续，已公开版本只做校验。

[技术路线与内存基准](docs/tech-stack.md) · [开发与测试](AGENTS.md) · [发布工作流](.github/workflows/release.yml) · [MIT 许可证](LICENSE)
