# xst 开发指南

## 沟通

- 默认使用简体中文回复和编写文档，先说明结果，再补充必要的操作与限制。
- 表达简洁，避免重复说明和无关扩展。
- 目标明确、信息充分时直接执行；仅在缺少会影响结果的关键信息时澄清。
- 需要澄清时，先简述默认假设、信息缺口及其影响，以及一个常见错误，再提出一个最关键的问题，等待用户回答后继续相关工作。

## Git 规范

- 提交信息遵循 [Conventional Commits](https://www.conventionalcommits.org/)，描述使用简体中文。
- 分支遵循当前工具或项目约定；无明确约定时，按变更类型使用 `feat/`、`fix/`、`docs/`、`refactor/`、`chore/`、`test/`、`ci/` 或 `build/` 前缀。
- 未经用户明确要求，不执行提交或推送。用户明确调用 `git-commit` Skill 时，提交当前任务相关改动后推送当前分支。
- 只暂存和提交当前任务相关文件，保留用户其他未提交修改；不得暂存 `.gitignore` 忽略的文件或目录，也不得强制添加以绕过忽略规则。
- 推送时若当前分支没有上游，将上游设置为 `origin` 的同名分支。
- 已获提交与推送授权，但没有可提交改动、仅有未推送提交时，只推送，不创建空提交。
- 提交失败则停止推送；推送失败则保留本地提交，并报告原因和当前状态。
- 禁止强制推送、覆盖远端历史，或通过暂存无关文件规避失败。

## UI/UX

- 所有 UI/UX 设计与实现都必须遵循项目根目录的 [DESIGN.md](DESIGN.md)。凡涉及 UI/UX 的改动，必须在同一次变更中同步更新 `DESIGN.md` 的相关规范和验收要求，确保文档与实际界面一致。
- xst 全应用只允许终端分屏分隔线使用可见边框。输入框、按钮、菜单项、卡片和不同区域均用背景色、填充色或明暗差区分边界。默认、悬停、按下、选中和键盘聚焦状态都遵循此规则，键盘焦点用清晰的颜色变化提示。
- 避免不必要的辅助标签与说明，让布局本身发挥解释作用。
- macOS 菜单栏使用透明底的单色模板图标，由系统适配菜单栏背景和选中状态。参见 [Apple 菜单栏设计指南](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar#Menu-bar-extras)。
- 所有桌面 UI 设计与修改均使用 design-taste-frontend 的应用界面流程和 ui-ux-pro-max 的交互指导，并在实际渲染中检查深浅主题、键盘焦点及小窗口布局。

## 先找改动入口

xst 是采用自研 Rust 内核的终端。共享内核位于 Cargo workspace，原生客户端位于 `apps/macos/` 和 `apps/windows/`。用户操作见 [README](README.md)，平台选型与性能记录见[技术栈与开发路线](docs/tech-stack.md)。

| 改动 | 入口与边界 |
| --- | --- |
| ANSI 解析、字符宽度、折行、历史与选区 | [Rust 内核](crates/xst-core/src/lib.rs)。修改导出的 `xst_*` 接口时，同步更新 [C 头文件](crates/xst-core/include/xst_core.h) 和 Objective-C 调用方。回调中的字节只在同步调用期间有效。 |
| shell、输入与显示 | `Session.m` 管理 Unix PTY 和子进程；`Terminal.m` 处理 AppKit 输入法、网格尺寸、Core Text 绘制与 Core Animation 行图层显示。网格由 UI 线程串行访问。 |
| 标签、分屏、菜单和快捷键 | `Workspace.m` 管理会话布局和输入焦点；`App.m` 管理窗口与主菜单。键位定义在 `Shortcuts.m`，设置与帮助使用同一份定义。 |
| 设置与外观 | `Config.m` 管理默认值、校验和配置文件。设置界面在 `Settings.m`，由独立的 `xst-settings.app` 按需加载。主进程与设置助手通过 `SettingsProcess.m` 通信。 |

表中的 Objective-C 文件均位于 `apps/macos/`。界面文案沿用 `XText(中文, 英文)`。新增实现文件时，检查构建脚本与集成测试脚本中的显式编译列表，将文件加入使用它的目标。

## 环境与构建

在仓库根目录运行命令。内核使用支持 Edition 2024 的 Rust 工具链。构建和运行 macOS 客户端还需 Xcode Command Line Tools 和 macOS SDK；应用的最低系统版本为 macOS 15。

| 用途 | 命令 | 产物或行为 |
| --- | --- | --- |
| 构建客户端 | `./scripts/macos.sh build` | 编译 Rust 静态库、主程序和设置助手，生成 `build/xst.app` |
| 开发运行 | `./scripts/macos.sh run` | 构建并打开应用 |
| 交付安装包 | `./scripts/macos.sh dmg` | 生成并校验 `build/xst-<版本>-<架构>.dmg` |

图标从 `assets/` 中的 SVG 生成。发布新版本时，对齐 crate 版本、`Cargo.lock` 与 `apps/macos/Info.plist` 中的应用版本及构建号。脚本使用本机临时签名。默认更新源为 `xiongxianzhu/xst` 的 GitHub Releases，可在构建时用 `XST_RELEASE_REPOSITORY=owner/repo` 覆盖。

## 按改动验证

- **Windows**：运行 `./scripts/test-windows.ps1` 构建并验证 ConPTY、设置、标签和嵌套分屏，使用临时配置目录。

- **Rust 内核**：运行 `cargo fmt --all -- --check`、`cargo test --locked` 和 `cargo clippy --all-targets --locked -- -D warnings`。单元测试与内核实现同文件；用 `cargo test --locked <测试名>` 聚焦单个行为。
- **macOS 客户端或 C ABI**：在 macOS 图形会话中运行 `./scripts/test-macos.sh`。脚本先构建应用，再运行 [AppKit/PTY 集成测试](apps/macos/tests/macos.m)。测试使用临时配置目录，启动真实 zsh，会在指定路径存在时测试 fish；可用 `XST_TEST_FISH` 指定 fish 路径。
- **焦点与渲染**：复现标签切换或分屏关闭问题时，同时检查剩余终端的可见内容、光标以及键盘输入能否到达 shell。测试配置使用临时目录，保留用户正在运行的会话。
- **内存**：使用 [macOS 内存基准脚本](scripts/bench-macos-memory.py) 时，记录窗口尺寸、会话数、输出量及采样状态，分别报告物理占用和 RSS。设置助手是独立进程，核对设置关闭后的内存时也要确认助手已经退出。
