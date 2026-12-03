# SwiftUI 运行内存与同步优化报告

- 日期：2026-12-03
- 分支：`joseph/exp-prototype`（采样与提交时原名 `joseph/swiftui-rewrite`）
- 版本与基线：`0.9.0-dev12`（基于 `7e6339cc`，本轮优化标记 `agy优化#1`）
- 实测机型：16 英寸 MacBook Pro（18 核 M5 Pro，64 GiB，macOS 27.2.1 `26B131`，2× Retina），构建档位 `arm64` 优化档（`-O -whole-module-optimization`，macOS 27.2 SDK `full` 档，部署目标 `macOS 14.0`）

## 一、问题现象与 218.3 MB 跨环境差额拆解

在相同提交 `7e6339cc` 下，16 英寸 M5 Pro 真机稳定 `phys_footprint` 为 `336～338.5 MB`，未安装 Codex 的 macOS 14 arm64 虚拟机为 `120.2 MB`，相差 `218.3 MB`（两者面板刷新率均为 `24 FPS`）。

对优化前正在运行的真机实例 `/Applications/白龙桌宠Swift.app`（`PID 5840`，运行约 15 分钟，`phys_footprint = 329 MB`，峰值 `457 MB`，单核 CPU 占 `46.6%`，累计 CPU 时间 `6:41.85`）抓取系统内存与调用栈画像：

| 工具 | 核心观测数据 |
| --- | --- |
| `footprint` | `Malloc Small` 脏页 `132 MB`（可回收 `182 MB`，`182` 区段）、归属进程未映射图形资源 `Owned physical footprint (unmapped) (graphics)` `100 MB`（`68` 区段）、`Malloc Large` `31 MB`、`CoreAnimation` `17 MB`、`Untagged` `13 MB`、`IOSurface` `8912 KB`、`IOAccelerator (graphics)` `6160 KB` |
| `vmmap -summary` | `DefaultMallocZone` 脏页 `192.7M`、实际已分配 `125.5M`，堆碎片 `67.2M`（碎片率 `35%`，`627` 区段）；`Malloc Small (empty)` 脏页 `22.8M`（`412` 区段） |
| `heap -s` | 4 块 `CPUFrameConverter.Workspace` 共 `18.71 MB`；`Malloc Small` 内驻留 `32 × 1024 KB` RGBA 帧缓冲（`32 MiB`）与 `31 × 320 KB` Alpha `Data` 副本（`9.92 MB`）；持有 `2,842` 个 `Turn` 与 `1,421` 个 `HistoryBodyReference` |
| `sample` | 渲染侧：`SpriteCanvas`（`TimelineView` + SwiftUI `Canvas.draw`）→ `RenderBox` `RBLayer display` → `RB::TextureCache::prepare_cgimage` → `vImageConvert_PermuteChannels_ARGB8888_CV_vec` → `AGXG17XFamilyRenderContext`（`AGX::Mempool`）；主线程：`76 / 82` 个样本落在 `DesktopSync.poll()`（`0.2s` = 5 Hz）→ `DesktopSync.accept(_:)` → `HistoryDatabase.body(_:)`（`sqlite3_step` + `JSONDecoder.decode(HistoryBody.self)`） |

218.3 MB 差额由三部分构成：

1. **AGX Metal / `RenderBox` 图形缓冲池（约 `97～100 MB`）**：真机使用 SwiftUI `Canvas` 绘制逐帧更新的 `CGImage` 时，Apple Silicon GPU 驱动（`AGX::Mempool`）为 `RenderBox` 纹理缓存维持约 `97～100 MB` 的未映射图形物理页；macOS 14 虚拟机的半虚拟化图形路径不分配该 Metal 池。
2. **2× 与 1× 自动画质像素差、Alpha 副本及 `xzone` 堆碎片（约 `65～80 MB`）**：真机 2× Retina 自动画质选取 `512×512`（单帧 RGBA `1 MiB` + 独立 Alpha `256 KiB` 副本），虚拟机 1× 显示对应 `256×256`（单帧像素体积为 `1/4`）。真机 `1 MiB` 像素块与 5 Hz JSON 解析产生的大量短生命周期小对象交错落入 `DefaultMallocZone`，导致 `67.2 MB` 脏页碎片滞留，叠加 `18.71 MB`（动作切换双流并发时最高 `37.4 MB`）工作区分配。
3. **外部 Codex 会话 5 Hz 轮询、隐藏面板刷新与离线公式引擎（同机对照 `+42.08 MiB`）**：虚拟机未安装 Codex 且无 `~/.codex` 会话库，`DesktopSync.poll()` 直接跳过；真机上 120 个外部已结束轮次在 5 Hz 轮询中反复击穿 16 条／`2 MiB` 的正文 LRU 缓存重读 SQLite，并在隐藏的 `ChatComposer` 触发预览正文解码、`ChatControlRows` 排版测量及含公式消息的 `JavaScriptCore`（`MathJax/tex-svg.js`）初始化。

## 二、五项源码优化方案

1. **动画图层直接呈现（[`SpriteView.swift`](../Sources/BailongPet/Pet/SpriteView.swift)）**  
   移除 `NSHostingView<SpriteCanvas>` 与 `TimelineView`，改由宿主 `NSView` 下的呈现子图层直接更新 `CALayer.contents = frame.image` 交由 WindowServer 合成；跨动作渐变改用受 `transitionGeneration` 约束的 `CATransition`（`.fade`）。透明区域命中、侧边与刘海吸附裁切（`masksToBounds`）、轮廓阴影失效刷新、`loadTiming.submittedAt` 统计以及鼠标与触控板重压事件全部保留。

2. **页对齐帧像素池与零拷贝 Alpha 命中（[`Resources.swift`](../Sources/BailongPet/Pet/Resources.swift)、[`Pet.swift`](../Sources/BailongPet/Pet/Pet.swift)）**  
   新增由 Mach `vm_allocate` / `vm_deallocate` 管理的页对齐 `FramePixelPool`（池上限 `24` 块，尺寸切换或超出上限立即归还内核；桌宠隐藏、切换画质或尺寸配置、清空开头缓存或关闭解码流时调用 `drain()`）以及由 `Frame` 与 `CGDataProvider` 共同持有的 `FramePixelBuffer`。移除每帧 `256 KiB`（`320 KB` 堆块）的独立 `alpha: Data` 副本，`Frame.alpha(x:y:)` 直接读取像素缓冲第 4 通道。

3. **色彩与缩放工作区单槽池化（[`CPUFrameConverter.swift`](../Sources/BailongPet/Pet/CPUFrameConverter.swift)、[`StreamingAnimation.swift`](../Sources/BailongPet/Pet/StreamingAnimation.swift)）**  
   将每条解码流 `18.71 MB` 的 4 块工作缓冲改为进程级锁保护的 `ConverterWorkspacePool`（`vm_allocate` 页对齐分配，最多保留 `1` 套空闲工作区），消除切换动作新旧流并存时的 `37.4 MB` 叠加峰值；预加载结束与桌宠隐藏时调用 `markIdle()` 归还物理页。传入非空 `bounds` 时跳过整图 Alpha 二次遍历。

4. **外部会话 5 Hz 轮询收敛与隐藏界面按需创建（[`DesktopSync.swift`](../Sources/BailongPet/Codex/DesktopSync.swift)、[`DesktopPermissionHook.swift`](../Sources/BailongPet/Codex/DesktopPermissionHook.swift)、[`HistoryBody.swift`](../Sources/BailongPet/Conversation/HistoryBody.swift)、[`History.swift`](../Sources/BailongPet/Conversation/History.swift)、[`ChatUI.swift`](../Sources/BailongPet/UI/Chat/ChatUI.swift)、[`ChatComposer.swift`](../Sources/BailongPet/UI/Chat/ChatComposer.swift)、[`main.swift`](../Sources/BailongPet/App/main.swift)、[`Pet.swift`](../Sources/BailongPet/Pet/Pet.swift)）**  
   - `DesktopSync` 维护 `settledFingerprints`（随 `clearLocalProjection()` 与 `forget(_:)` 清理并按 `retained` 修剪），已结束且指纹未变的轮次直接跳过 `turn.input`、`turn.messages` 与 `turn.fileEdits` 读取；修正 `hasDisplayChange(_:)` 消除空闲轮询每秒 5 次误判刷新。
   - `DesktopPermissionListener` 提供 `revision` 与 `hasClients`；非旧版 IPC 下无新历史读取、无待查标题且无权限 Hook 变更时跳过 `0.2s` 后台到主线程的空转投递。
   - `ChatComposer` 与 `Pet.progressBubble` 改为首次显示时创建，临时输入隐藏期间仅保存 `pendingRefresh` 而不读取或排版预览正文；历史窗口未打开时跳过列表、模型与详情刷新；`window.ignoresMouseEvents` 仅在状态变化时写入。

5. **离线公式引擎空闲回收与设置窗口引用清理（[`MarkdownFormula.swift`](../Sources/BailongPet/UI/Shared/MarkdownFormula.swift)、[`Settings.swift`](../Sources/BailongPet/Settings/Settings.swift)）**  
   `FormulaTypesetter` 在 `NSCache`（上限 `96` 项／`4 MiB`）未命中时才创建 `JSContext`，空闲 `30` 秒后释放 `JSContext` 回收 JavaScriptCore 堆并继续保留已渲染的 SVG 字形缓存。`SettingsPanel` 在 `windowWillClose` 与 `deinit` 中移除通知观察并置空工具栏、窗口代理、搜索框代理与目标及搜索结果回调。

## 三、同条件隔离 A/B 基准与专项回归

测试环境：16 英寸 MacBook Pro（18 核 M5 Pro，64 GiB，macOS 27.2.1），`-O -whole-module-optimization`，`arm64-apple-macosx14.0`，macOS 27.2 SDK `full` 档，独立 `BAILONG_DATA_DIR` 与 `UserDefaults(suiteName:)`。

### 1. 固定条件稳态播放 A/B 对照

固定条件：待机动作 `catalog.idle`、缓冲 `12` 帧、`100%` 尺寸、满帧、`showDiagnostics = true`、连续 8 秒稳态区间。

| 对照场景 | 基线 `7e6339cc` | 优化后 | 变化 |
| --- | ---: | ---: | ---: |
| `512-pure`（`phys_footprint` 期末 / 稳态中位数） | `201.72 MiB` / `192.86 MiB` | `82.39 MiB` / `82.41 MiB` | **`-119.33 MiB`（`-59.2%`）** |
| `512-pure`（未映射图形 / `IOAccelerator` / `IOSurface`） | `97 MB` / `11 MB` / `2080 KB` | `0 B` / `16 KB` / `0 B` | 消除 AGX Metal 纹理池 |
| `512-pure`（`Malloc Small` / `Malloc Large` / 堆碎片） | `56 MB` / `18 MB` / `13.1M` | `23 MB` / `0 B` / `7632K` | 帧像素与工作区迁出 `DefaultMallocZone`（`Untagged 38 MB`） |
| `256-pure`（1× 虚拟机同等分辨率 `phys_footprint`） | `180.86 MiB` | `56.25 MiB`（稳态中位数 `54.65 MiB`） | **`-124.61 MiB`（`-68.9%`）** |
| `512-with-chat`（叠加 `ChatController` 与本机只读 `DesktopSync`） | `243.80 MiB`（较 `512-pure` `+42.08 MiB`） | `87.33 MiB`（较 `512-pure` `+4.94 MiB`） | **`-156.47 MiB`（`-64.2%`）** |

三组优化后实测帧率均保持 `23.87～23.99 FPS`，`underflows = 0`（`512-pure` 常驻 `19` 帧 / `19.00 MiB`，`256-pure` 常驻 `18` 帧 / `4.50 MiB`）。

### 2. 多动作、窗口循环与定向回归

| 验证项 | 验证范围与方法 | 实测结果 |
| --- | --- | --- |
| `MultiClipStressBench` | `512×512` 连续切换 8 段动作（含平滑过渡）→ 回待机 → 隐藏 | 切换峰值 `103.58 MiB`，回待机稳态 `99.80 MiB`，隐藏排空池后降至 `53.34 MiB` |
| `HistoryCycleBench` | 12 会话 × 20 轮（单轮约 5,558 字符，含代码与公式），开关 6 轮 | 冷基线 `41.66 → 23.63 MiB`（`-18.03 MiB`）；6 轮关窗稳态由 `115.99 → 182.61 MiB`（`+66.63 MiB`）收敛为 `101.36 → 104.13 MiB`（`+2.77 MiB`）；开窗峰值约 `201～204 MiB`，含已知约 `94.5 MiB` TextKit Metal 字形绘制短峰（约 `1.2s` 转为可回收） |
| `SettingsCycleBench` | 6 个分类、`"玻璃"`/`"帧"` 搜索与外观材质预览，`performClose`／`window.close()` 交替 4 轮 | 开窗前 `6.86 MiB`；主循环每轮 `autoreleasepool` 下 C1～C4 关窗稳态为 `130.52 → 117.17 → 118.22 → 118.80 MiB`（`C1→C4` `-11.72 MiB`；未包 `autoreleasepool` 裸循环对照 `131.13 → 285.17 MiB`）。CLI `RunLoop.main.run` 夹具内 `weakPanel` 未归零，GUI 主循环待实机复测 |
| `SyncUIRegression` | 120 个已结束轮次 × 25 次轮询 + 隐藏 `ChatComposer` + `FormulaTypesetter` | SQLite 正文读取 `~3,000 → 120` 次（后续 `0` 次），`idleDisplayChanged = 0`；隐藏刷新 `0` 次读取；公式引擎按需创建与 30 秒空闲释放通过 |
| `CPUFrameRegression` | 合成与真实 HEVC 在 `720/512/384/256` 四档分辨率 RGBA/Alpha 一致性 | 全部通过，单帧均耗时 `3.37 ms` |
| `AnimatorVerification` | `FramePixelBuffer` 双持有零篡改、冷解码、图层呈现、隐藏排空、切动作、吸边召回 | 全部通过，冷解码 `0.20s` |
| `./scripts/run-dev.sh --build-only` & `git diff --check` | 开发二进制完整编译与补丁格式校验 | 通过（产物 `.build/dev/BailongPetDev` `9.98 MiB`） |

## 四、真实环境实机面板与 `top` 采样记录

以下数据于本轮开发包实机运行期间由用户采集并经 Codex 核对整理（同一台 18 核 M5 Pro、同一 `BailongPetDev` 进程 `PID 15126`，版本 `0.9.0-dev12`，基于 `7e6339cc` 叠加本轮全部源码改动，macOS 27.2.1 `26B131`）：

| 面板指标 | 待机动作 `01`（默认） | 用户观察到监听中，播放「翻阅工作资料」 |
| --- | ---: | ---: |
| 只读同步时间 / 活跃数（共 75 条） | `23:11:08` / `0` | `23:12:01` / `1` |
| 主进程运行内存 (RAM) | `188.7 MB` | `195.2 MB` |
| 帧像素合计 / 帧数 | `37 MB` / `37` | `38 MB` / `38` |
| 开头缓存 / 流式缓冲 | `24 MB` / `12` 满帧（共 `12` 帧） | `24 MB` / `12` 满帧（共 `12` 帧） |
| 更新 FPS / 最长图像更新间隔 | `24.0` / `321.9 ms` | `23.6` / `336.5 ms` |
| 最长回调延后 / 延后 ≥ 一帧次数（本次统计） | `282.7 ms` / `4` | `297.5 ms` / `7` |
| 本段请求至图层 / 等帧次数 | `0.7 ms` / `0` | `41.9 ms` / `0` |
| CPU 总体 / GPU（应用组） | `2.4%` / `24.53%` | `2.4%` / `39.87%` |

- 两次均为 `512×512`、满帧、`1.00×` 流式播放，内置任务空闲，本进程压缩和系统 Swap 均为 `0 KB`。帧像素包含已预热的 `24 MB` 常用动作开头缓存及 `12` 帧当前流缓冲（对比优化前同机 `336～338.5 MB` 稳态下降约 `143～150 MB`）；监听样本较待机高 `6.5 MB`，同期动作发生切换，两组读数不单独拆分监听、Rust 核心或 SwiftUI 各自占用。
- 用户提示「比如现在」后，对同一 `PID 15126` 使用系统 `top` 每 2 秒补采一次：`23:12:59`、`23:13:01`、`23:13:03` 的 `MEM` 列依次为 **`295M`、`204M`、`202M`**，4 秒内出现回落。三次 `top` 采样未同步记录当前动作、活动会话数或分配栈，该短时峰值来源留待后续定位。

## 五、待实机验收与后续定位项

与 [TODO](../todo.md) 对齐，保留以下待测项：

1. **短峰定位与核心分账**：针对 `PID 15126` 观察到的 `295M → 204M → 202M` 4 秒回落峰值，同步采集动作切换、活跃会话事件、气泡刷新与分配栈定位触发源，并分别统计 Rust Core 与 SwiftUI 主进程在不同工况下的 CPU 与运行内存 (RAM)。
2. **macOS 14 arm64 虚拟机对照复验**：在未安装 Codex 的虚拟机上按固定顺序开关设置分类、搜索与材质预览（红灯、`⌘W`、`⌘Q`），记录首次打开前与每轮关窗稳态，核实设置可重开性与 `weakPanel` 在真实 GUI 主循环下的释放行为。
3. **13 英寸 M1 MacBook Air 实机验收**：在最低目标机型上验证长时间运行的动画流畅度与运行内存 (RAM) 表现。
