# 白龙桌宠Swift · 试验分支（SwiftUI + AppKit 与 Rust 核心）

本分支（`joseph/exp-prototype`，原 `joseph/swiftui-rewrite`）是白龙桌宠Swift 的试验分支：界面采用 SwiftUI + AppKit（角色动画由 AppKit `CALayer` 直接呈现），后端集成 `codex-pet/` 的 Rust 核心（`codex-pet-core`）连接 Codex 项目会话，积累的原型与设计经验亦供姊妹项目 Geminya 桌宠参考。开发版本见 [VERSION](VERSION)。

普通用户请跳转 [main 主分支](https://github.com/Joseph-Blue/bailong-desktop-pet-mac-swift/tree/main) 以下载最新的正式版应用。

本项目基于 [jingh12312-rgb（風-隐）的 GPT白龙娘动态桌宠](https://github.com/jingh12312-rgb/bailong-desktop-pet)（参考基线 `v0.5.1 / b102e73`），使用 Swift 原生重写并独立维护。界面由 SwiftUI、AppKit 非激活面板与 TextKit 正文／输入组成；角色动画采用透明 HEVC（HEVC with Alpha）与 AVFoundation 解码，经 CPU／vImage 与页对齐 Mach VM 缓冲池完成线性光缩放及色彩转换后，由 AppKit `CALayer` 直接呈现；构建时随包编译 `codex-pet-core` Rust 核心。

本项目作者：**Joseph Blue（约瑟Blue）**。

## 连接 Codex

打开「设置 → 通用 → Codex 项目对话」，选择「Rust 核心」。「项目 Hook」菜单可以检查或登记所选仓库的七项 Hook。同一仓库的工作树共享登记。首次登记后，在该项目的 Codex 中打开 `/hooks` 信任命令，再回桌宠点「重新检查」。设置会分别显示核心是否在监听、Codex 发现几项、已有几项就绪。

| 你要做什么 | 从桌宠操作 |
| --- | --- |
| 继续已有的空闲对话 | 在临时输入或历史里选择原对话并发送，消息进入该对话的队列。 |
| 给正在执行的外部会话补一句 | 在同一个输入框发送。原会话的 Hook 会在工具结束或本轮收尾时取走补话，桌宠收到回执后清除对应草稿。 |
| 在气泡中审批或答题 | 项目 Bash 命令审批和通过桌宠 MCP 发起的问卷可在气泡内处理。外部 Codex 的原生问卷仍在原窗口回答。 |
| 让桌宠自己开一条项目会话 | 右键桌宠，选「新建 Codex 独立会话…」和工作目录。运行中可以直接插话、停止、审批和答原生问卷。关闭应用后，可在历史里继续该会话。 |

项目 Hook 通过原宿主工作，适用于加载了这份配置的 Desktop、CLI 和 IDE。桌面队列、旧版 IPC 和 macOS 辅助功能也可在设置里手动选择。原窗口实测见[会话插话记录](codex-pet/Desktop会话插话实验.md)，MCP 入口见[核心协议](codex-pet/README.md)。

构建应用需安装 Rust 1.89 或更高版本（含 Cargo），在仓库根目录运行 `./build.command`。脚本将核心、项目 Hook 安装脚本和 SwiftUI 主程序一起打进应用。

## 模块概览

| 方向 | 核心实现 | 详细规范 |
| --- | --- | --- |
| 动画与吸边 | AppKit `CALayer` 直接呈现透明 HEVC 帧，帧像素与转换工作区使用页对齐 Mach VM 池化与零拷贝 Alpha 命中；默认 512×512、满帧、12 帧缓冲与 24 MiB 开头缓存，支持平滑过渡、杂点清理、拖拽物理、左右边缘与刘海吸边，隐藏时释放空闲缓冲页。 | [动画与吸边](docs/来源与架构.md#current-animation) |
| 会话与进展 | 内置人设对话（`codex app-server`）、独立项目会话（`codex-pet-core sidecar`）与外部项目会话（Rust 核心、项目 Hook 与只读历史）通道隔离；外部已结束轮次按指纹跳过正文重读，2 秒短进展气泡按需创建并与任务概览共用进展标题和图标。 | [会话与任务](docs/来源与架构.md#current-tasks) |
| 气泡与窗口 | SwiftUI 内容配合 `NSGlassEffectView.contentView` 非激活面板呈现，保留细微亮边与焦点不抢占，支持卡片翻阅、审批问卷、输入窗四向避让、Markdown 表格与离线 LaTeX 公式（按需创建并在空闲 30 秒后回收 `JSContext`）；临时输入窗首次显示时按需创建，隐藏期间跳过预览排版。 | [气泡与显示](docs/来源与架构.md#current-bubble)、[输入与窗口](docs/来源与架构.md#current-windows) |
| 历史与数据 | SQLite（schema 3）按需加载正文，历史页首次打开时创建并按视口复用轮次操作栏；提供每页 20 轮分页、全文搜索与关闭记录时的快照冻结，关闭窗口即释放正文与排版缓存，各入口独立保留输入草稿。 | [历史与数据](docs/来源与架构.md#current-history) |
| 额度与用量 | 按订阅档位展示 30 天额度或 5 小时／周额度、重置倒计时与重置卡，支持 Rust `quota` 后台定时查询、龙角旁常驻额度环与第三方 API 供应商识别；共用 `DisclosureControl`／`TokenUsageView` 展开本轮及本机今日 Token 明细，支持可选运行内存 (RAM) 缓存与立即刷新。 | [额度与用量](docs/来源与架构.md#current-usage) |
| 文件与工作区 | `FSEvents` 监听当前仓库变更，支持多仓与子模块状态、独立推送目标、Hugging Face Space 状态、Git 操作进展与统一／并排文件 Diff 浮窗；气泡内置任务信息栏（默认开启）与独立常驻「工作区状态条」（默认关闭）各自独立控制。 | [文件与产物](docs/来源与架构.md#current-files) |
| 设置与外观 | SwiftUI `NavigationSplitView` 九页设置按需创建，关闭即卸载宿主视图、搜索索引与预览并清理观察引用；支持自定义称呼变量、台词试播、字号比例、强调色及基于实际背景的前景对比度适配，配备无副作用的静态搜索索引与 JSON 导入导出。 | [设置与个性](docs/来源与架构.md#current-settings) |
| 系统集成 | 支持指定显示器或随拖动跨屏、登录自启、随 Codex 桌面端启动、默认工作区管理与 GitHub 正式版更新检查。 | [构建与集成](docs/来源与架构.md#current-build) |

默认构建 Apple Silicon（`arm64`），最低支持 macOS 14 Sonoma。界面布局和动画性能以 13 英寸 M1 MacBook Air 为最低工程标准。

## 分支与发布规则

- `main` 仅存放正式版代码与面向普通用户的说明；`joseph/dev` 为开发主线，维护开发代码、完整变更记录、架构规范与待办清单；`joseph/exp-prototype` 为试验分支，`joseph/codex-pet-core` 保留独立 Rust 核心开发线。各分支跨分支同步按需挑选提交，不自动合并或直接覆盖文档。
- Codex 桌面端 IPC 恢复前，白龙暂停发布应用 Release（维护者可提前调整）。开发与试验分支不打应用版本标签，开发期素材通过独立的 `dev-assets-*` Pre-release（标记为非 Latest）分发。
- 应用内更新检查请求 GitHub `releases/latest` 正式接口，自动过滤草稿、预发布及带 `-dev`／`-rc` 后缀的版本，仅提示正式版更新并打开下载页面，不自动下载或替换应用。

详见 [开发分支维护](docs/开发分支.md)。

## 获取素材与构建

首次构建需准备 Apple Command Line Tools（或 Xcode）、Rust 1.89 或更高版本（含 Cargo），以及开发素材包 **[bailong-dev-assets-2026-11-10.zip](https://github.com/Joseph-Blue/bailong-desktop-pet-mac-swift/releases/tag/dev-assets-2026-11-10)**。目录结构与制作工具见 [开发资源获取](docs/开发资源获取.md)。

双击 `build.command` 可在终端交互完成环境检查、素材下载与打包；也可通过命令行直接执行：

```sh
./build.command                   # 构建 Apple Silicon 正式结构 App
./build.command --dmg              # 构建 App 并在同一目录输出 DMG
./build.command x86_64            # 构建 Intel App
./build.command --resources-zip /绝对路径/bailong-dev-assets-2026-11-10.zip
                                  # 导入指定路径的素材包并构建
./build.command --check           # 仅检查编译环境与运行素材
./run-dev.command                 # 启动开发程序，默认显示协议、会话和逐段动画
./run-dev.command --build-only     # 仅编译开发可执行文件（无需运行素材）
./launch.command                  # 打开本机架构的已构建 App
```

三个入口均支持 `--help`、`-h`、`help` 和 `'?'`。参数有误时会显示原因和对应帮助。

用 `./build.command --dmg-background '头图.png'` 可以为 DMG 指定 PNG 或 TIFF 头图。支持相对路径和绝对路径。[DMG 打包说明](docs/开发资源获取.md#dmg-打包)

**终端监视**默认开启，也可显式传入 `--monitor`。用 `--no-monitor` 从暂停状态启动，或用 `--no-monitor-animation` 收起逐段动画明细。交互终端按 `M` 暂停或恢复监视，按 `A` 切换逐段动画，无需回车。[终端监视说明](docs/开发资源获取.md#终端监视)

- **素材导入**：默认仅补齐缺失文件；追加 `--replace-resources` 会先备份同名旧文件至 `.build/resource-import/` 再替换，追加 `--download-resources` 则直接拉取清单指定版本的素材包。
- **SDK 档位**：构建脚本自动检测当前 SDK 并选择最高可用档位（可通过 `BAILONG_BUILD_PROFILE=auto|full|glass|plain` 或 `SDKROOT` 显式指定）。三档编译产物的最低运行系统均为 macOS 14：
  - `full`（SDK 27+）：启用液态玻璃（macOS 26+ 生效）与菜单图标强制显示（macOS 27+ 生效）；
  - `glass`（SDK 26+）：启用液态玻璃，菜单图标遵循系统默认策略；
  - `plain`（SDK 14+）：固定使用普通窗口材质。
- **构建产物**：`build.command` 输出至 `dist/<VERSION>/<架构>/白龙桌宠Swift.app`（显式指定档位时追加 `<档位>/` 子目录），配套 `launch.command` 可直接打开对应架构产物。`run-dev.command` 输出至 `.build/dev/`（或 `.build/dev-x86_64/`），复用本机设置与历史数据；终端按 `^C` 会先请求应用优雅退出并显示 5 秒倒计时，超时仅终止本次启动的 PID。

## 源码结构与文档导航

- **协作与架构**：[AGENTS.md](AGENTS.md)（开发协作规则） · [来源与架构](docs/来源与架构.md)（源码入口、现行行为与历史演进） · [核心协议](codex-pet/README.md) · [维护 Skill](skills/bailong-macos-port/SKILL.md)
- **进度与记录**：[TODO](todo.md)（待办与验收清单） · [CHANGELOG](CHANGELOG.md)（完整开发变更） · [开发变更索引](docs/开发变更索引.md) · [SwiftUI 运行内存与同步优化报告](docs/SwiftUI运行内存与同步优化报告.md)

## 致谢与问题反馈

- 感谢原作者 jingh12312-rgb（風-隐）提供角色动画与主要交互设计。
- 感谢 [ruyeli/bailong-desktop-pet-english](https://github.com/ruyeli/bailong-desktop-pet-english) 分享的 macOS SDK 兼容处理方案。
- 感谢 [moon135246/bailong-desktop-pet-optimization](https://github.com/moon135246/bailong-desktop-pet-optimization) 在动作开头缓存与内存预算上的优化参考。
- 图标许可原文见[第三方许可](THIRD-PARTY-NOTICES.md)，也可在「设置 → 关于 → 第三方许可」阅读。
- 提交 [GitHub Issue](https://github.com/Joseph-Blue/bailong-desktop-pet-mac-swift/issues) 时，请附上应用版本号、macOS 版本与复现步骤；涉及会话同步或发送问题时，请一并说明 Codex 桌面端版本及会话类型（桌宠内置对话／Codex 项目会话）。
- 欢迎 fork 本仓库，也欢迎提出建议或建设性批评。
