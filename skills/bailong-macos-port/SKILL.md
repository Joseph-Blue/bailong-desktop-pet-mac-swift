---
name: bailong-macos-port
description: 维护白龙桌宠Swift 的 macOS 工程：开发主线为 Swift + AppKit，试验分支 joseph/exp-prototype 采用 SwiftUI + AppKit 与 codex-pet/ Rust 核心（CALayer 呈现透明 HEVC 动画），覆盖气泡、会话、Codex 桌面端同步、设置、构建及开发文档。历史 Python/PySide6 移植工程另行维护。
---

# 白龙桌宠Swift 维护

## 工作入口

1. 核对目标工作区、分支、未提交改动和 [VERSION](../../VERSION)。按 [AGENTS.md](../../AGENTS.md) 执行本次授权范围内的操作。
2. 按任务阅读[现行架构](../../docs/来源与架构.md#现行行为约束)，从[源码入口](../../docs/来源与架构.md#source-map)定位状态持有者、显示组件及调用方。界面改动按项目规则使用 `macos-golden-gate-design`。
3. 需要对照原作行为时，仅查阅相邻 Python 工程 `../bailong-desktop-pet` 在 `v0.5.1 / b102e73` 的对应实现。

## 修改与核对

- 气泡和历史优先共用显示组件，界面由 SwiftUI + AppKit 非激活玻璃面板、TextKit 正文／输入与 `CALayer` 动画视图协同呈现。涉及回复、插话或审批时，先定位内置、独立 `sidecar` 或外部会话的发送入口，再核对会话、轮次、请求和窗口身份。[会话与任务](../../docs/来源与架构.md#current-tasks)
- 项目问卷按通信方式核对入口。新版气泡跳转到出题的原会话，旧版普通问卷在气泡内答题。人设问卷由独立 app-server 处理，桌宠 MCP 问卷与 `sidecar` 原生问卷由 Rust 核心收发。排查原窗口缺少消息时，先核对发送入口选中的会话及轮次归属。[会话与任务](../../docs/来源与架构.md#current-tasks)
- 排查项目会话发送时，先查通信设置（默认 Rust 核心）与桌面端版本。新版主动发送先打开目标原会话，空闲经桌面队列，活动轮次经项目 Hook（`PostToolUse`／`Stop`）或排队；旧版回复与同轮插话走 IPC；另有手动辅助功能路径。用目标线程的回执结束提交，用观察器的轮次状态判断执行和结束。回归检查覆盖下一条草稿、非当前会话跳转、执行中插话入口和结束后解锁；仅入队结果不明时要求手动核对。[会话与任务](../../docs/来源与架构.md#current-tasks)
- 新版项目命令审批用受信任项目的 `PermissionRequest`（`Bash`）与 Rust 核心同步回执复验允许、拒绝、转到 Codex。在临时项目核对会话、轮次与原请求连接。旧版沿用 owner 快照和 IPC 审批，人设与 `sidecar` 审批分别归各自 `app-server`。[会话与任务](../../docs/来源与架构.md#current-tasks)
- 设置项变更同时核对静态搜索、默认值、导入导出、关窗释放生命周期和恢复范围。修改表单公用回调时，检查设置首页、搜索打开的管理页及主题页调用方。[设置与个性](../../docs/来源与架构.md#current-settings)
- 动画改动按解码、Mach VM 帧池／转换工作区池、`CALayer` 图层呈现和几何位移定位。性能记录注明画质、帧率、帧缓冲配置和所用机型。[动画与吸边](../../docs/来源与架构.md#current-animation)

## 文档与交付

- 行为或参数变动更新所属[现行架构](../../docs/来源与架构.md#现行行为约束)。开发变更与提交索引分别记入 [CHANGELOG](../../CHANGELOG.md) 和[开发变更索引](../../docs/开发变更索引.md)，待办、验收及归档状态见 [TODO](../../todo.md)。
- 分支同步、开发素材及正式发布的职责见[开发分支维护](../../docs/开发分支.md)（Codex 桌面端 IPC 恢复前暂停发布应用 Release，纯文档整理沿用当前 VERSION）。
- 正式 Release 的 Git 标签采用 `白龙桌宠Swiftv<版本号>`，例如 `白龙桌宠Swiftv0.8.0`。应用内显示为 `白龙桌宠Swift v<版本号>`。
- 经授权构建时，按[开发资源获取](../../docs/开发资源获取.md)确认 Apple Command Line Tools 与 Rust 1.89+ 环境并选择命令与档位。实施过程和本机验证记录写入本机 `docs/实施记录.md`。汇报区分源码变更、静态或编译检查与真机验收。
