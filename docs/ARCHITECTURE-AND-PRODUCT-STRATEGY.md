# EdgeDeck 产品战略与架构设计

> 一款原生、极简、三边自由停靠、支持免编译与 AI 共创扩展的通用 macOS 边缘甲板（Edge Deck）。

---

## 1. 命名决策与产品定位

### 1.1 为什么不叫 `HarvisBar Sidebar`？

沿用 `HarvisBar Sidebar` 作为公开产品名存在两处结构性缺陷：

1. **个人品牌耦合**：`Harvis`（哈维）强绑定特定开发者的个人驾驶舱（含个人服务器、多账号 Codex/Gemini 额度、内部工作流），会直接将一款通用桌面壳层定性为“个人工具附属面板”，难以独立传播与建立开放扩展生态。
2. **形态语义锁死**：`Sidebar` 在中英文语境里均默认指代**左右侧边栏**，与本产品核心交互——**左侧、右侧、顶部三边拖拽抛掷停靠（竖向窄轨 ↔ 顶部水平甲板自适应变形）**——存在明显语义冲突。

### 1.2 候选命名横向评估

| 候选名称 | 语义准确度 | 左/右/顶三边覆盖 | 平台与扩展延展性 | 独立公开品牌感 | 综合结论 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`EdgeDeck`** | 极高（Edge 贴边 + Deck 组件甲板） | 完整覆盖三边与竖/横形态 | 极佳（Deck 天然承载多组件与扩展槽） | 现代、简洁、国际化 | **强烈推荐（正式名）** |
| `RimDock` | 中高（屏幕边框停靠） | 覆盖三边 | 偏“应用启动坞”，易与 macOS Dock 混淆 | 偏硬核工具感 | 备选 |
| `Ledge` | 中（窄搁板隐喻优雅） | 偏单边或顶/底搁板 | 承载多扩展工作台略显单薄 | 极简但搜索重名率高 | 备选 |
| `SideDeck` | 中（仍含 Side） | 排斥顶部停靠场景 | 较强 | 清晰但受限于左右 | 不推荐 |
| `HarvisBar Sidebar` | 低（个人前缀 + 仅限侧栏） | 排斥顶部 | 被个人驾驶舱心智绑架 | 无法作为独立公开产品 | **明确淘汰** |

**最终定位**：**`EdgeDeck`**（Bundle ID：`io.edgedeck.app`，URL Scheme：`edgedeck://`）是一个**通用、低打扰、三边自适应的 macOS 边缘甲板**——默认保持极简克制，通过免编译扩展槽承载从日常效率到 AI 智能体工作流的任意个人化能力。

---

## 2. Swivora (`swivora.app`) 深度拆解与 EdgeDeck 差异化

### 2.1 Swivora 做对了什么？

根据 `swivora.app` 的公开产品设计与 macOS 边缘交互实践，Swivora 之所以让人“第一眼就顺手”，核心来自四点产品克制：

1. **低阻力的双边空间分工**：左侧边缘滑出面向“当前进行中的桌面上下文”（运行中应用切换、窗口归组、浏览器标签页、工作区/固定项），右侧边缘滑出面向“高频轻量信息”（日历、音乐控制、AI 用量、活动统计等），让信息在屏幕外缘“呼之即来、用完即退”。
2. **克制的玻璃质感与边界清晰度**：通过通透毛玻璃背景、细腻的高光边线与柔和投影，让浮层在浅色/深色壁纸上都具备明确的空间层级，而不显厚重或脏乱。
3. **高密但冷静的卡片节奏**：每个小组件聚焦 1–3 个核心指标或单步操作，拒绝传统菜单栏工具动辄堆砌十几排开关的表单疲劳。
4. **键盘与指针双通道直达**：支持贴边悬停、自定义快捷键及 `⌥Tab` 快速切换，贴合键盘流用户肌肉记忆。

### 2.2 EdgeDeck 在哪些关键维度走得更远？

EdgeDeck 完整吸收 Swivora 级别的玻璃视觉工艺（双层高光描边：`0.5pt` 自适应外细线 + 随停靠方向变化的 `1pt` 内侧定向高光边，保证任意浅/深壁纸边缘锐利通透），并在架构层面实现三项跃迁：

| 对比维度 | Swivora (`swivora.app`) | **EdgeDeck** |
| :--- | :--- | :--- |
| **边缘停靠与形态** | 固定左侧 + 右侧双边滑出面板 | **左 + 右 + 顶三边拖拽抛掷停靠**：拖住握把以 `≥ 420 pt/s` 轻甩或拖近目标边缘，实时显示半透明吸附幽灵预览，并自动在**竖向窄轨（348pt）**与**顶部水平甲板（820×304pt）**之间重构排版 |
| **扩展与自定义能力** | 依赖官方内置与后续发版的固定组件集 | **免编译、AI 可直接编写的本地扩展生态**：在 `~/Library/Application Support/EdgeDeck/Extensions/<id>/` 放入 `manifest.json` + Python/Node/Shell 脚本 + 严格 CSP HTML 工作台，经 SHA-256 指纹确认即可热加载，30 秒让任意 AI 编程助手写出专属组件 |
| **权限与隐私边界** | 窗口/标签接管通常需要较高系统交互集成 | **零 TCC 隐私架构**：采用 Carbon `RegisterEventHotKey` + 边缘无焦点 `NSTrackingArea` + Mach/POSIX 系统指标采集——**无需辅助功能（`CGEventTap`）、无需录屏权限、零后台轮询定时器** |
| **全局检索与直达** | 以切换窗口/面板为主 | 内置玻璃态 **Quick Search（`⌃⌥Space`）**，统一索引停靠切换、内置动作与全部已安装扩展的声明动作，支持中英文多词模糊匹配与 `⌘1..⌘9` 直达 |

---

## 3. Tendedero 与 Taskline 生态协同策略

用户在实际工作流中同时使用 **Tendedero** 与 **Taskline**，核心问题是：**“它们是否应该被吸进 EdgeDeck，还是各自独立协同？”** 基于对本机真实安装程序、偏好配置与源码的核查，我们的架构判断如下：

### 3.1 Tendedero：空间共存 + 松耦合联动，不吞并进 Core

**实测事实依据**（核验自 `/Applications/Tendedero.app/Contents/Info.plist`、`zh-Hans.lproj/Localizable.strings` 及本机运行态）：
- **产品身份**：`app.tendedero.Tendedero`（v1.6.1，macOS 14.0+，`LSUIElement` 常驻运行）。
- **核心机制**：开启「接管截图（`inboxEnabled = 1`）」后，直接接管 macOS 截图与录屏目标目录至 `~/Library/Application Support/Tendedero/Screenshots/`（不经过桌面、不弹浮动缩略图，退出时自动还原系统截图设置）；可选挂上剪贴板图片与自定义监视文件夹。
- **空间与唤出**：固定占据**屏幕顶部菜单栏边缘**，支持指针停在菜单栏时下拉、有新内容挂上时自动垂下，以及自定义快捷键（如 `⌃⌥T`）；每张挂图支持拖入任意文件夹保留、快速查看、标记（Markup）、复制与丢弃。

**为什么绝不吞并进 EdgeDeck Core？**
1. **职责正交**：Tendedero 的杀手锏是对系统 `screencapture` 偏好与临时截图生命周期的极致专精；EdgeDeck 若在核心里接管系统截图设置，既会与 Tendedero 冲突，又违背零侵入壳层定位。
2. **顶部空间冲突可显式治理**：由于 Tendedero 已占用顶部菜单栏悬停走廊，EdgeDeck 通过 `NSRunningApplication.runningApplications(withBundleIdentifier: "app.tendedero.Tendedero")` 实时检测其运行态；当用户在 EdgeDeck 设置中选择停靠到**顶部**时，界面直接给出坦诚提示（建议改停左/右侧，或在顶部仅保留 `⌃⌥E` 快捷键唤出），零侵入且不打架。
3. **跨应用拖放零成本互通**：用户可直接将 Tendedero 晾衣绳上的截图拖入 EdgeDeck 的「随手记与暂存（Quick Capture）」卡片或 `Taskline` / `taskline-bridge`，形成“Tendedero 捕获 → EdgeDeck 暂存/分发”的无缝接力。

### 3.2 Taskline：一等官方可选扩展（`taskline-bridge`），不硬编码进 Core

**实测事实依据**（核验自 `~/Applications/Taskline.app`、`Taskline.swift`、`TaskModel.swift` 及本机 `~/Library/Application Support/Taskline/tasks.json`）：
- **产品身份**：`local.taskline.mac`（v0.5.0，macOS 14.0+，`LSUIElement` 顶部双绳任务晾衣绳，展开宽 `1000~1240pt` × 高 `489pt`，顶部中央 0.3s 悬停展开，全局 `⌥⌘P` 挂剪贴板并遵循 `ConcealedType`/`TransientType` 密码管理器隐私过滤）。
- **独特双绳模型**：
  - **第一根绳（任务与文件引用）**：以金属夹 + 悬链线展示文字待办、本地文件绝对路径引用（不复制正文）与 `http(s)` 网址，支持 3 态手工流转（`待办`/`进行中`/`完成`）、应用标签（公共 / Codex / WorkBuddy / 任意 App Bundle ID）与 `codex://threads/<UUID>` 对话绑定。
  - **第二根绳（CLI Agent 注册表与两段式执行）**：读取 `agents.json`（缺失时默认内置只读沙箱 Codex 预设），将文件/文字卡拖到 Agent 名牌生成执行卡、Agent 拖到 Agent 生成协作卡；点击「执行」后必须经过显示完整可执行路径、无 shell 分词参数（`{prompt}`/`{file}`/`{dir}`）、工作目录与可滚动完整提示词的 `NSAlert` 确认门，才运行子进程并将尾部输出（≤4000 字）与退出码（含 600s 超时保护）回挂为完成卡。
- **真实数据契约**：`tasks.json` 使用 Swift `JSONEncoder` 默认浮点日期（Apple Reference Date，即 Unix 秒数减 `978307200.0`）、大写 UUID 字符串与严格损坏熔断（任一字段解码失败即置 `loadFailed = true` 拒绝覆盖原文件）。本机实测已有 46 条待办任务与 4 张附件引用卡。

**为什么作为官方可选扩展 `taskline-bridge` 而非硬编码进 EdgeDeck Core？**
1. **保护首屏通用性**：Taskline 是面向 AI 开发者与多 Agent 协作用户的强主张工作台；将其硬编码进 EdgeDeck Core 会让非 AI 用户（设计师、写作者、产品经理）首屏被迫面对 `Codex`、CLI 命令模板与线程 UUID。
2. **尊重空间分工**：多张宽卡片平铺拖拽与本地 CLI 执行确认弹窗天然适合 Taskline 自身的宽幅水平晾衣绳；而 EdgeDeck 更适合作为**随时贴边可见的轻量雷达、安全快速挂入入口与任务总览工作台**。
3. **安全共享同一份磁盘真相**：本仓已随附零依赖 Python 3 官方示例扩展 [`extensions-examples/taskline-bridge/`](../extensions-examples/taskline-bridge/)：
   - 严格复刻 Taskline 的损坏文件熔断护栏（`tasks.json`/`agents.json` 损坏时只报警告、绝不写覆盖）；
   - 不读取附件文件内容，对任务预览与命令摘要中的 API Key / Bearer Token 自动脱敏；
   - `add-task` 严格按 Swift `TaskCard` 契约写入 Apple Reference Date 浮点时间与大写 UUID，并经同目录临时文件 `os.replace` 原子落盘；
   - `open-taskline` 一键唤起本机 `Taskline.app` 完成拖拽与两段式 Agent 执行。

### 3.3 三款工具协同矩阵

| 工具 | 空间主权 | 负责场景 | 与 EdgeDeck 的关系 |
| :--- | :--- | :--- | :--- |
| **EdgeDeck** | 左 / 右 / 顶自由抛掷停靠 | 通用边缘甲板、系统状态环、随手暂存、全局快搜、免编译扩展运行壳 | **核心平台壳层** |
| **Tendedero** | 顶部菜单栏（可选独立运行） | 接管系统截图/录屏、瞬时图片挂绳、标记与拖放归档 | **空间共存 + 顶部冲突感知 + 拖放互通（不吞并）** |
| **Taskline** | 顶部宽幅双绳（独立运行） | 挂任务/文件引用、拖放给 CLI/GUI Agent、确认门执行与输出回挂 | **官方免编译扩展 `taskline-bridge` 双向桥接（不硬编码）** |

---

## 4. 三层架构分离：通用 Core vs 官方扩展 vs HarvisBar 个人展厅

为了杜绝“把个人工作流当成公开产品默认值”的历史包袱，EdgeDeck 严格实施三层解耦：

```text
+-------------------------------------------------------------------------+
| Layer 3: Personal Showcase / Profiles (例如 HarvisBar / 哈维 SPA)         |
|   - 个人服务器运维 (gpu-cluster-ssh, cloud-dashboard, mesh-port-hub)      |
|   - 多账号 Codex/Gemini 额度 & 内部发布流水线 (agent-quotas, wemediabot)    |
|   - 11× project-media-* 项目画廊、独立桌面 Space 绑定、代理路由              |
+-------------------------------------------------------------------------+
                                   │ 经兼容桥接按需迁入/复用
                                   ▼
+-------------------------------------------------------------------------+
| Layer 2: Official & Community Zero-Compile Extensions                   |
|   ~/Library/Application Support/EdgeDeck/Extensions/<id>/               |
|   - hello-widget       (40 行入门模板，展示卡片 + 快捷动作 + HTML 面板)      |
|   - taskline-bridge    (官方 Taskline 任务桥，含严格 CSP 面板与单测)        |
|   - 用户 / AI 自建扩展  (任意 Python / Node / Shell + HTML/CSS/JS)        |
+-------------------------------------------------------------------------+
                                   │ manifest.json + SHA-256 Trust + JS Bridge
                                   ▼
+-------------------------------------------------------------------------+
| Layer 1: EdgeDeck Universal Core (100% 通用，零个人硬编码)                 |
|   - EdgeDeckCore: 三边抛掷物理引擎、几何布局、零 TCC 热键/悬停、扩展引擎     |
|   - EdgeGlassChrome: Swivora 级双层高光玻璃材质与浅/深色自适应主题           |
|   - 3 个极简内置组件: 系统状态环 / 随手记与暂存 / 扩展工作台 + 引导卡        |
|   - EdgeQuickSearch: 玻璃态全局快搜 (⌃⌥Space) 与 edgedeck:// 路由           |
+-------------------------------------------------------------------------+
```

| 分层 | 归属仓库/目录 | 包含内容 | 是否默认随 EdgeDeck 发货 |
| :--- | :--- | :--- | :--- |
| **Layer 1 · 通用核心** | `Sources/EdgeDeckCore/` + `Sources/EdgeDeck/` | 三边停靠与抛掷、玻璃视觉、系统状态环、随手记与暂存、快搜、扩展信任与工作台 | **是（100% 干净默认体验）** |
| **Layer 2 · 官方/社区扩展** | `extensions-examples/` → 用户 `Extensions/` 目录 | `hello-widget`、`taskline-bridge` 及社区免编译组件 | **可选安装（零耦合热插拔）** |
| **Layer 3 · 个人定制展厅** | `examples/harvisbar-showcase/`（指向原 `HarvisBar.app`） | 19 个个人扩展与个人重型子系统（Codex/Gemini 多账号管理、DSH、代理等） | **否（作为生态上限案例展示）** |

**平滑兼容设计**：EdgeDeck 扩展执行器同时注入 `EDGEDECK_EXT_*` 与兼容别名 `HARVIS_EXT_*` 环境变量，工作台 `WKWebView` 同时暴露 `window.edgedeck.invoke(...)` 与 `window.harvis.invoke(...)`；因此原有 HarvisBar 生态下的健康体检（`mac-health-doctor`）、智能体额度（`agent-quotas`）等免编译扩展无需改代码即可直接复制到 EdgeDeck 目录经信任后运行。

---

## 5. 新用户渐进引导与 30 秒 AI 共创扩展路径

EdgeDeck 希望任何新用户打开应用的**前 30 秒感到安静、克制、立刻可用**，并在需要时能无缝进入“给自己造小组件”的爽感闭环：

1. **第一分钟 · 零噪音起步**：
   - 首屏仅展示 **3 个通用组件**（`系统状态环`、`随手记与暂存`、`扩展工作台`）以及一张可随时隐藏的「扩展引导卡（`StarterGuide`）」。
   - 拖拽顶部握把轻甩到屏幕左、右或顶部，立刻建立“边缘属于我”的空间掌控感；按 `⌃⌥Space` 打开玻璃态快搜一键切换停靠边或执行动作。
2. **一键落地模板 · 看到即会改**：
   - 在「扩展引导卡」或快搜中点击**「新建示例扩展」**，`EdgeExtensionScaffolder` 在 `~/Library/Application Support/EdgeDeck/Extensions/` 自动生成完整可运行的脚手架目录，目录监听（`DispatchSourceFileSystemObject`）立刻将其呈现在抽屉中。
3. **30 秒 AI 共创专属小组件**：
   - 点击**「复制 AI 生成扩展提示词」**（内置完整 `manifest.json`、卡片快照 JSON 契约、环境变量与严格 CSP 规范），粘贴到 **Codex / Claude / Gemini / Cursor / Kimi** 并追加一句需求（例如：“帮我做一个监控本机 Docker 容器状态并可一键重启的 EdgeDeck 扩展”）。
   - AI 直接在扩展目录生成脚本与面板 → EdgeDeck 自动热发现 → 用户核对 SHA-256 指纹摘要后点一次**「信任并启用」** → 无需打开 Xcode、无需重新签名打包，新组件即刻出现在边缘甲板、全局快搜与 HTML 工作台中。


---

## 6. v0.3.0 四轨平台化升级架构总览

基于多模型圆桌决议，EdgeDeck v0.3.0 在**严守闲置物理内存 `< 19 MB`、展开峰值 `< 25 MB`、静止 `0.0% CPU / 0 FPS` 与首启零 TCC 权限**四条铁律的前提下，完成面向通用桌面用户与 AI Agent 共创者的四轨平台跃迁：

### 6.1 统一物理目录与信任边界解耦

所有用户数据统一收口于 `~/Library/Application Support/EdgeDeck/`，并由单流 `CoreServices.FSEventStream`（`0.25s` 合并、`0.0%` 闲置 CPU）统一监听热重载：

- `Extensions/<ext-id>/`：不可变扩展代码包（`manifest.json` v2 + 脚本 + 严格 CSP HTML），整目录纳入确定性 SHA-256 指纹；任意 1 字节改动立即熔断为 `PendingReTrust`。
- `ExtensionConfigs/<ext-id>.json`：与代码包物理分离的可变用户参数文件；调参不破坏 SHA-256 信任、升级不丢失配置、导出 `.edgedeckext` 不泄露隐私。
- `Skins/<skin-id>/skin.json`：纯数据声明式皮肤协议 v1，免 SHA-256 审批即时热重载。
- `Screenshots/{Staging,Pinned}/`：非 TCC 受保护截图暂存与收藏固化目录（收藏使用跨卷安全的 `FileManager.copyItem`）。
- `Schemas/`：应用启动/升级自动同步本地规范真相（`extension-manifest.v2.schema.json`、`skin.v1.schema.json`、`AGENT-GUIDE.md`）。

### 6.2 四轨核心能力矩阵

| 升级轨道 | 核心交付能力 | 关键安全与性能不变量 |
| :--- | :--- | :--- |
| **Track A · 声明式皮肤市场 + Venom 液态边缘交互** | `skin.json` v1（`palette` / `material` / `liquid`）+ 11 款内置皮肤 + 实时调色器；`4–6pt` 传感条 + `280×40pt` 透传漫游 `CAShapeLayer`（$C^2$ 五次核 + 速度粘滞拖尾）与一键关闭开关。 | `EdgeSkinSanitizer` 清洗 `NaN/Inf`、钳制透明度与参数并兜底 `≥ 3.0:1` 文本对比度；静止后立即 `displayLink.invalidate()` + `orderOut(nil)`（`0 FPS / 0.0% CPU`）；Tendedero 顶部停靠自动避让。 |
| **Track B · 左侧「截图暂存架」** | 左侧甲板独立截图分栏，支持拖拽暂存、隐私过滤剪贴板抓取、`QLPreviewPanel` 原生预览与 `NSItemProvider(contentsOf:)` 零拷贝拖出至任意应用/AI 对话框。 | 首启零 TCC（绝不静默读 `~/Desktop` / `~/Documents` / `~/Downloads`，受保护目录须用户点击经 `NSOpenPanel` 授权）；忽略 `.` 临时文件并验 `statusComplete`；`CGImageSource` 降采样 `NSCache` 硬顶 **`3.0 MB / 24 张`**，收起 `10s` 主动清空。 |
| **Track C · 插件市场 + `configSchema` + `system-controls`** | `manifest.json` v2 引入 5 种闭合纯数据配置原语（`boolean` / `number` / `enum` / `multiSelect` / `string`）；离线精选市场 + 手动刷新 `https://` 远程索引；`/usr/bin/ditto` 洁净导出与防 Zip-Slip/Symlink 安全导入；首批零 TCC 官方插件 `extensions-examples/system-controls/`。 | `ExtensionConfigs/` 强校验裁剪注入环境变量与 `window.edgedeck.getConfig()`；导入预检拒绝 `..`、绝对路径、符号链接、超 `10 MB` 或超 `128` 文件；`system-controls` 严禁 `System Events` 与私有 `CGS` API（防休眠绑定 `-w <EDGEDECK_HOST_PID>`）。 |
| **Track D · Agent-First 原生接口与 `edgedeck-kit`** | 应用内极简「让 Agent 创造」面板（`< 800 tokens` 结构化任务包 + 可选内联规范）；同源无头 CLI（`EdgeDeck --cli` + 极薄 POSIX `/bin/sh` 包装器 `scripts/edgedeck-kit`）与 `edgedeck://reload` 免重启热刷新。 | `edgedeck-kit validate` 默认 100% 纯静态零执行（`< 50ms`），动态试跑显式隔离为 `test-run --allow-exec`；不依赖可能触发 CLT 弹窗的外部 Python 运行时，不内嵌重型 LLM Chat UI。 |

### 6.3 `< 25 MB` 刚性内存预算

以 v0.2.2 实测 `17.0 MB` 闲置基线为起点：收起静止态预估 `~17.4 MB`（`< 19.0 MB` 门禁），高负载展开态（截图暂存架 `3.0 MB` 缩略图缓存 + 皮肤/市场面板 + Venom 活跃 `~0.6 MB` 单缓冲图层）峰值控制在 `~21.4 MB`（严守 `< 25.0 MB` 红线），收起 `15s` 内回落至 `< 20.0 MB` 并归零动画回调与后台 CPU。
