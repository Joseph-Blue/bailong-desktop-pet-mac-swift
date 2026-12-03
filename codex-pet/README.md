# 核心协议

`codex-pet-core hub` 服务本机 Hook 和 MCP 请求。每个独立会话启动一个 `codex-pet-core sidecar <工作目录>`，由该子进程持有一条 Codex app-server 标准流连接。关闭前端的输入管道会退出核心，sidecar 同时回收自己的 Codex 子进程。外部会话的所有者仍是原宿主。

前端按「核心进程、thread」区分会话。JSON 行中的 `turn` 在新会话首轮开始前是 `null`，此后沿用最新会话事件返回的值。每张待处理卡有独立的 `card` 标识，显示、提交和撤回都使用这一个标识。

| 核心事件 | 前端行为 |
| --- | --- |
| `ready` | 外部监听器就绪 |
| `session` | 按 `source/thread/cwd/turn/phase` 更新会话。外部消息在 `text`，`reply` 标明该来源可否投递 |
| `message` | 在原 sidecar 轮次显示 `text` |
| `session` / `sessionModel` 的模型字段 | `model`、`reasoningEffort` 和 `serviceTier` 记录宿主提供的值。缺项为 null。同轮模型变更会清除旧模型的强度和速度 |
| `fileChange` | 独立会话已完成的文件修改，含 `thread`、`turn`、工具项 `item` 与 `changes`。前端按工具项替换重复事件，再按文件汇总 |
| `card` | 根据 `kind` 显示 Bash Hook 审批、sidecar 审批或问卷。审批附完整命令或待批内容。原生问卷按 `questions[].id` 填写 |
| `answered` | 核心把决定写回请求方后，按原卡片和 `clientRequest` 确认 |
| `remove` / `closed` | 按卡片 ID 撤下请求，或按线程移除已结束的外部会话 |
| `queued` / `submitted` | 外部队列返回 `receipt`，或 sidecar 确认发送。前端仅清除发出的那一版草稿 |
| `hookWaiting` / `hookWritten` | 活动的外部会话接收 `supplement` 后等待匹配的 Hook。Hook 写出给 Codex 的结果并回执后，气泡按 `clientRequest` 和 `turn` 清理草稿，`hook` 表示在哪个时机交回。中断或轮次切换会撤销未领取的补充并保留草稿 |
| `notice` / `error` | 呈现具体消息；子进程标准流结束时撤销该进程所属的会话与卡片 |

外部项目可手动将打包核心的 `mcp` 子命令注册为 stdio MCP 服务，工具名称为 `ask_user`。项目 Hook 的登记只包含七项事件。

每次发送可附唯一的 `clientRequest`，用于将入队回执、sidecar 提交结果或错误关联到具体草稿。

前端操作示例（会话与卡片标识来自上行事件）：

```json
{"action":"reply","clientRequest":"本次发送的 UUID","thread":"…","turn":"…","text":"继续"}
{"action":"supplement","clientRequest":"本次补充的 UUID","thread":"…","turn":"…","text":"先看失败的测试"}
{"action":"stop","thread":"…","turn":"…"}
{"action":"answer","thread":"…","turn":"…","card":"…","decision":"deny"}
{"action":"answer","thread":"…","turn":"…","card":"…","answers":{"target":"选项 A"}}
```

Hook 审批支持 `allow`、`deny`、`host`。Sidecar 审批以卡片的 `allowed` 为准；允许权限仅传回本次请求列出的权限和 turn 作用域。问卷可通过 `decision: "cancel"` 跳过，原生敏感题跳过整张问卷。MCP 问卷按发起工具调用的连接及 JSON-RPC ID 回答，缺少宿主线程元数据时为这一笔调用单独建卡。

本机进程通过回环 TCP 连接，随机端口及每次启动生成的双向凭据放在当前用户的桌宠目录。Unix 使用 `~/.codex-pet` 的 0700 权限，Windows 使用 `%LOCALAPPDATA%\.codex-pet`。设置 `CODEX_PET_RUNTIME` 可让一组进程共用独立的用户私有目录。GUI 的决定经私有 stdin 送入核心，Hook 只接收自己的决定。请求内容与答案只保存在进程内。队列和 sidecar 会话的数据由 Codex 自己管理。

## 额度监控

每个前端按需启动一个 `codex-pet-core quota` 子进程。前端通过已有 Codex 连接取数，监控进程只保留当前范围的运行内存快照。前端更换工作区、账号或连接时递增 `scope`，丢弃旧范围回执。

| 输入 | 行为 |
| --- | --- |
| `configure` | 传 `scope`、`intervalSeconds`（0 关闭定时，启用范围 60～3600）和 `refresh`。新范围清空旧快照，要求取数时输出 `refresh` 事件 |
| `snapshot` | 传 `scope`、`fetchedAt`（Unix 秒）、`value`（额度 RPC 结果）和可选 `plan`、前端格式化的 `heading`、`creditSummary`。无额度接口的供应商传空结果与 `provider` 名称 |
| `failure` | 传 `scope` 和 `message`，保留该范围上次成功读数及时间 |

`quota` 事件含 `scope`、`windows`、`observedAt`、`stale`、`error`、`provider` 和本次快照的 `heading`、`creditSummary`。窗口按额度池 ID 和角色区分，提供百分数、周期分钟数、预计重置时刻、等待确认状态和低额度等级。定时刷新与预计重置同时到期只输出一次 `refresh`；关闭标准输入结束监控。

## 定向回归

macOS / Linux 下，准备调试版核心后执行：

```sh
cargo build --locked
python3 tests/routes.py -v
```

设置 `CODEX_PET_TEST_CLI` 为 Codex CLI 绝对路径会额外运行真实队列用例。它创建临时 `CODEX_HOME`，写入测试会话、关闭原连接，再向这条会话投递一条消息。其他用例用本机进程和协议样本复验串线、取消与晚到操作。

同轮插话可用 Python 3.14 和 `websockets` 16 运行 `python3 tests/steer_delivery.py --cli /路径/codex --trials 10`。每次试验新建临时环境，分别走桌宠 sidecar 和同一个 app-server 的两个客户端；本地 Responses 测试服务核对下一次请求中的用户文本，原连接验证同轮中断。

在 `joseph/exp-prototype` 试验分支的 Mac 上运行 `tests/run-swiftui.command` 可验证实际桌宠临时输入、历史入队、跨会话草稿、气泡问卷、独立会话恢复和停止。运行这个测试需要准备主应用的本地资源。

在 Mac 上运行 `tests/run-hook-ui.command` 可测试气泡所用的原生 Hook 面板。测试项目使用临时目录，覆盖未登记、待信任、缺项、停用、就绪和查询出错。

使用与 Steer 测试相同的 Python 环境执行 `python3 tests/hook_delivery.py --cli /路径/codex`，复验外部 Hook 的两种补话路径。它在临时目录运行真实核心与 Codex，用本地模拟模型核对标记以及最终轮次。
