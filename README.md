# Codex 桌宠

`joseph/codex-pet-core` 是 Codex 专用桌宠的实验分支。Rust 管会话和请求归属，平台前端显示气泡、收集输入、播放用户自己的动画。新程序从 [codex-pet](codex-pet/) 构建，可在没有白龙素材的干净检出中使用。白龙 Swift 的开发历史保存在 `joseph/dev`，正式版在 `main`。

## 从气泡回到哪个会话

| 操作 | 已打开的本地 Desktop、CLI、IDE 会话 | 桌宠新建的独立会话 |
| --- | --- | --- |
| 接收消息 | 项目 Hook 提供用户输入、最后一条助手消息和中断事件 | app-server 提供助手消息和轮次状态 |
| 回复 | 空闲时进原会话队列。执行中点「补一句」，工具结束或本轮收尾时，Hook 把补充交回同一轮 | 空闲时 `turn/start`，执行中 `turn/steer`，停止用 `turn/interrupt` |
| 命令审批 | `PermissionRequest` 的 Bash 请求可允许一次、拒绝或交回 Codex | 在原连接回答命令、文件变更和权限请求 |
| 问卷 | 模型调用本项目 MCP 工具 `ask_user` 时在气泡作答。外部原生 `request_user_input` 在出题宿主作答 | 原生 `item/tool/requestUserInput` 在气泡作答，保留原请求 ID 的数字或字符串类型 |

外部会话按目录和线程 ID 显示。Hook 公共输入提供会话身份，未标明发起窗口属于哪款客户端。队列回执只表示入队；执行和完成要等原宿主。Hook 的 `Stop` 携带最后一条助手消息；sidecar 的 `turn/completed` 携带实际终态。[Codex Hooks](https://developers.openai.com/codex/hooks/) · [Codex App Server](https://developers.openai.com/codex/app-server/)

## 在 Mac 上运行

需要 Rust 1.89 或更新版本、Xcode 命令行工具和已配置的 Codex CLI。此分支的 macOS 前端面向 Apple Silicon、macOS 14 及以上。在仓库根目录运行：

```sh
./build.command
./launch.command
```

「新建会话…」选择工作目录后创建独立 sidecar。气泡顶部切换会话，● 表示有待处理请求。菜单栏可重新显示气泡、关闭空闲的独立会话，或退出桌宠。运行时从 `PATH` 查找 `codex`；设置 `CODEX_PET_CLI` 可指定 CLI 可执行文件的绝对路径。

要换角色，在菜单栏选择「选择动画目录…」。目录中放入 `idle.gif`，可增加 `working.gif` 和 `waiting.gif`，分别对应处理中、等待答复。缺少某个动作时显示空闲动画。首次启动使用系统会话图标。

## 连接外部宿主

打开气泡的「项目 Hook」菜单，选择「登记项目 Hook…」并选中项目目录。气泡会调用 Codex 检查该项目实际发现、启用和信任的七项 Hook。提示「待信任」时，在该项目的 Codex CLI 中打开 `/hooks` 核对桌宠命令，再点「重新检查」。选择「选择项目并检查…」可只读查看其他项目；下次启动会检查上次选择的项目。

从仓库根目录运行登记脚本，指定要接入桌宠的 Codex 项目。目标就是当前项目时可使用 `.`。

```sh
python3 codex-pet/install-hooks.py /目标项目目录
```

脚本调用已构建核心的 `hooks-config`，合并缺少的事件，并更新该核心命令的超时。Git 关联工作树共用主检出的 `.codex/hooks.json`。脚本为现有工作树补建用于发现这份配置的 `.codex` 目录；新建工作树后可再次登记。重复登记会保留已有配置。加 `--check` 只查询所选项目的状态，加 `--binary /程序路径` 指定核心程序。[Hook 配置与信任](https://developers.openai.com/codex/hooks/) · [Codex 项目配置加载实现](https://github.com/openai/codex/blob/rust-v0.170.0/codex-rs/config/src/loader/mod.rs)

macOS 和 Linux 的 Hook 使用核心程序的绝对路径，Windows 的 Hook 从宿主的 `PATH` 查找 `codex-pet-core.exe`。原宿主、Hook 与气泡须在同一台机器、同一用户账户中。审批连接等候 110 秒，超时或桌宠退出后由原生审批接续。

需要从外部会话发桌宠问卷时，在该项目的 `.codex/config.toml` 加入以下配置，将程序路径改成本机绝对路径。重载项目后可在会话中要求 Codex「用桌宠的 ask_user 问我」。原工具调用保持等待，答案作为其 MCP 结果返回。工具接受一个问题、可选选项与自由填写的答案。[Codex MCP 配置](https://developers.openai.com/codex/mcp/)

```toml
[mcp_servers.codex_pet]
command = "/absolute/path/to/codex-pet-core"
args = ["mcp"]
tool_timeout_sec = 310
```

## 平台与开发入口

核心源码在 [src](codex-pet/src/)，macOS 前端在 [main.swift](codex-pet/macos/main.swift)。其他平台前端可启动相同核心，通过标准输入输出逐行收发 JSON。架构与接口见[核心协议](codex-pet/README.md)。

```sh
cd codex-pet
cargo build --locked
```

macOS 自动化覆盖原生 Hook 面板、并发审批、MCP 答复与撤回、sidecar 问卷和队列回执。单装 CLI 0.170.0 和桌面随附 CLI 0.171.0-alpha.13.2 均可向临时会话入队。

Desktop 26.1120.50957 的一次真机测试中，Rust 核心向指定的已有空闲会话发出 Queue 消息。该会话新增一轮，返回了测试消息指定的唯一标记，轮次状态为 `completed`。测试直接调用核心的回复入口，气泡点击和 Hook 自动发现会话仍待联测。

使用桌面随附 CLI 和本地响应桩，桌宠 sidecar 和共享同一个 app-server 的两个客户端各通过十次同轮插话测试。默认 Desktop 在本机没有可供桌宠连接的活动轮次控制端点。CLI 和 IDE 原窗口的端到端交互仍待验收。Windows 已通过 GNU 目标编译检查。

Desktop 已有会话的「补一句」通过工具结束和本轮收尾两种真机测试。首次测试时，审核 Hook 前就打开的对话没有出现在气泡里。恢复同一对话后，两次均在原轮次收到补充。[Desktop 会话插话实验](codex-pet/Desktop会话插话实验.md)
