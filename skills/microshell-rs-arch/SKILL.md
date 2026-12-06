---
name: microshell-rs-arch
description: MicroShell-RS（极核微壳架构）通用桌面与本地效率工具架构方法论与工程门禁指南。适用于构建或重构极轻高扩展桌面壳层、微内核/微壳架构（Thin Native Shell + Rust Performance Core）、免编译插件/小组件市场、声明式皮肤市场、Agent-Native CLI/协议工作台，以及制定 Rust 速度优先边界与 <25MB 内存 / 0.0% 静止 CPU 资源 SLO。Use when designing or auditing ultra-lightweight extensible desktop apps, zero-compile plugin/widget/skin ecosystems, Agent-Native tools, or Rust-first performance cores with thin OS-native shells.
---

# MicroShell-RS（极核微壳架构）

> **Thin Native Shell · Rust Performance Core · Protocol-Driven Ecosystem · Agent-Native**
>
> 一套经过实战验证的极轻桌面与本地工具架构范式：在不牺牲原生 120Hz 质感、隐私边界与 `< 25 MB` 内存预算的前提下，用**零编译协议生态**承载无限扩展的小组件、工作台与皮肤市场，并以 **Rust 速度优先**守住热路径性能与确定性安全底线。

---

## 1. 核心哲学（Core Philosophy）

传统桌面工具长期陷入两难：
- **重壳方案（Electron / WebView-as-Shell）**：开发快、生态活，但空壳即吞噬 `120–300 MB` 内存与持续后台唤醒，无法作为贴边/常驻效率基础设施。
- **单体原生方案（Monolithic Native App）**：轻量顺滑，但每新增一个小组件、主题或个人工作流都必须改源码、重编译、重新签名发版，难以形成社区与 AI 共创生态。

**`MicroShell-RS` 用四条原则打破这一僵局：**
1. **极薄原生壳（Thin Native Shell）**：宿主只负责窗口合成、毛玻璃材质、边缘动效、零 TCC 系统钩子与通用容器原语，**绝不硬编码个人工作流或重型业务**。
2. **速度优先 Rust 内核（Rust Performance Core）**：将所有确定性校验、内容寻址哈希、高频扫描/索引/解析、无头 CLI 控制面与跨平台逻辑下沉为静态编译 Rust，消除脚本解释器冷启动与内存膨胀。
3. **免编译协议生态（Protocol-Driven Zero-Compile Ecosystem）**：用户与 AI Agent 只需在用户态目录写入声明式 JSON + 任意可执行脚本/二进制 + 严格 CSP HTML，经指纹审批即可热加载，**无需 IDE、无需重新签名打包**。
4. **Agent-Native 一等公民**：面向人类的 UI 动作全部具备确定性 `--json` CLI / URL Scheme 对等契约，并向 AI 提供 `< 800 tokens` 结构化创作简报与纯静态零执行校验器。

### 核心目标指标（SLO Baseline）
| 指标 | 硬门禁目标 | 典型实战基准（参考 EdgeDeck） |
| :--- | :--- | :--- |
| 面板收起静止 RSS | `< 19 MB` | `~17.0–18.5 MB` |
| 高负载展开峰值 RSS | `< 25 MB` | `~20.0–22.5 MB` |
| 静止 CPU / 帧率 | `0.0% CPU` / `0 FPS` | `0.0%`（零轮询定时器） |
| 首启敏感 TCC 权限 | `0` 项（按需显式授权） | 零辅助功能 / 零录屏 / 零桌面静默扫描 |
| 静态校验响应时间 | `< 50 ms`（零代码执行） | `< 20 ms`（Rust / 原生静态校验） |

---

## 2. 四层架构蓝图（Four-Layer Architecture Blueprint）

```text
+=============================================================================+
| L3 · Zero-Compile Ecosystem (用户态热插拔生态 · 免编译免重签)                 |
|   - Plugins/Widgets : manifest.json (v2) + 可执行脚本/Rust二进制 + CSP HTML  |
|   - Skins           : skin.json (v1) 纯数据声明式主题（即时热重载，零审批）    |
|   - Marketplaces    : 离线精选索引 + 手动刷新 HTTPS 目录 + 洁净归档导入导出    |
+=============================================================================+
               ▲ FSEventStream 热监听 · 进程隔离 · 环境变量注入 · JS Bridge
+=============================================================================+
| L2 · Thin Native Shell (平台极薄原生壳 · 100% 通用零私货)                     |
|   - macOS  : Swift / AppKit (NSPanel, NSVisualEffectView, CoreAnimation)    |
|   - Windows: WinUI 3 / DirectComposition / Acrylic & Mica                   |
|   - Linux  : Wayland wlr-layer-shell / GTK4-layer-shell                     |
|   - Primitives: 统一容器原语 (cards / hairline 三线形态) + 零跳动聚焦状态机    |
+=============================================================================+
               ▲ 仅限粗粒度异步快照 / IPC / CLI 边界（严禁逐帧跨 FFI）
+=============================================================================+
| L1 · Performance Core (Rust-First `*-core` & Headless CLI)                  |
|   - Deterministic Tree SHA-256 Hasher & Re-Trust Verifier                   |
|   - Static Schema Linter (<50ms) & Safe Archive (Zip-Slip/Symlink) Checker  |
|   - High-Throughput Scanners / Indexers / HTML-Log-File Differs / Frecency  |
|   - Agent CLI Control Plane (`--json` parity, scaffold, pack, validate)     |
+=============================================================================+
               ▲ 严格版本化契约与向后兼容演化
+=============================================================================+
| L0 · Protocol & Storage Contracts (协议真相与物理三区隔离)                     |
|   - JSON Schemas (manifest v2 / skin v1 / card snapshot / error envelope)   |
|   - Physical Separation: Immutable Code ≠ Mutable Config ≠ Runtime Data     |
+=============================================================================+
```

### 物理三区存储隔离不变量（Mandatory Three-Zone Separation）

所有用户态数据统一收口于单一应用根目录（如 macOS `~/Library/Application Support/<App>/`），**强制将代码、配置、运行态数据物理分置**：

```text
<APP_SUPPORT_ROOT>/
├── Extensions/<ext-id>/             # [区 1 · 不可变代码区] 运行期只读，整目录纳入 SHA-256 指纹
│   ├── manifest.json                # 声明元数据、动作白名单与 configSchema（id == 目录名）
│   ├── <executable>                 # chmod +x 脚本或 Rust 独立二进制（零 shell 拼接）
│   └── workbench/index.html         # 可选：严格 CSP 本地 HTML 工作台
├── ExtensionConfigs/<ext-id>.json   # [区 2 · 可变用户配置区] 仅承载 configSchema 裁剪后的参数
├── Runtime/<ext-id>/{data,cache}/   # [区 3 · 运行态数据/缓存区] 通过环境变量注入，绝不污染代码区
├── Skins/<skin-id>/skin.json        # 纯数据声明式皮肤（<= 64 KB，免审批即时热重载）
└── Schemas/                         # 宿主自动同步的规范真相（JSON Schema + AGENT-GUIDE.md）
```

**为什么必须坚持三区物理隔离？**
1. **调参不破信任**：用户修改配置或插件写入缓存，绝不会触发 `Extensions/<id>/` 的 SHA-256 变更误报。
2. **升级不丢数据**：覆盖更新插件代码包时，用户配置与运行态数据天然保留。
3. **分享不泄隐私**：打包导出扩展归档（如 `.extpkg`）仅打包 `Extensions/<id>/`，杜绝把个人 API Key、主机清单或缓存误导出。
4. **声明式皮肤双形态零破坏**：皮肤协议扩展（如 `material.surfaceStyle: "cards" | "hairline"`）必须保持同版本可选字段 + 未知值安全回退默认值，客户端用户覆写层独立落盘，绝不反向篡改只读 `skin.json`。

---

## 3. 诚实“速度优先 Rust”边界决策矩阵

> **原则**：Rust 用于它真正碾压的领域（启动速度、零 GC 确定性、并发 I/O、内存安全解析、单文件分发）；OS 原生层保留给窗口系统、合成器与平台交互；**绝不为“纯 Rust 教条”引入 WebView 或跨 FFI 帧抖动**。

| 模块 / 场景 | 选型裁决 | 工程理由与编译/实现约束 |
| :--- | :--- | :--- |
| **Agent CLI 与无头控制面** (`validate` / `pack` / `scaffold` / `status --json`) | **必须首选 Rust** | 零解释器冷启动（`<15ms`），无 macOS CLT / Python 版本漂移；Release 配置强制 `lto = true`, `strip = true`, `panic = "abort"`。 |
| **内容寻址树哈希 & 信任校验引擎** | **必须首选 Rust** | 确定性路径排序、跨卷一致性校验、大目录零 GC 峰值、安全处理符号链接与非法字节序列。 |
| **归档预检与安全解包器** | **必须首选 Rust** | 内存安全防范 Zip-Slip（`..`）、绝对路径、符号链接逃逸、解压炸弹（大小/文件数上限硬截断）。 |
| **高吞吐扫描/索引/解析/Diff**（文件雷达、HTML 解析、日志扫描、剪贴板频次索引、进程采样） | **必须首选 Rust** | 并行遍历与低内存占用显著优于 Python/Node，可把百毫秒级扫描压至数毫秒。 |
| **中高频（`<10s`）或常驻流处理插件** | **必须首选 Rust** | 独立预编译小二进制直接放入 `Extensions/<id>/`，避免高频拉起 Python/Node 解释器的 CPU 尖峰。 |
| **跨平台共享业务内核 (`*-core`)** | **必须首选 Rust** | 一套类型安全逻辑服务 macOS / Windows / Linux，通过 C ABI / UniFFI / JSON IPC 暴露粗粒度接口。 |
| **窗口合成、毛玻璃、边缘 120Hz 动效、零 TCC 系统钩子** | **必须保留 OS 原生薄壳** | macOS 须用 Swift/AppKit（`NSPanel` 非抢占焦点、`NSVisualEffectView`、CoreAnimation、Carbon HotKey、`FSEventStream`、`QLPreviewPanel`）；Windows 用 WinUI/DirectComposition；Linux 用 Wayland layer-shell。 |
| **低频胶水插件（一次性脚本、原型、AI 30 秒生成小组件）** | **允许零依赖脚本（Python 3 stdlib / POSIX sh）** | 降低社区与 AI 共创门槛；强制无外部依赖、`-B` 禁写字节码、只读代码目录契约。 |

### 明确禁止的 3 大反模式（Explicit Anti-Patterns）
1. **禁止 WebView / Electron 作为主壳层**：仅绘制侧边栏、悬浮面板或托盘菜单就拉起 Chromium/WKWebView 会直接增加 `+120 MB` 起步内存。本地 HTML 仅允许用于**用户主动点开的独立工作台窗口**，且面板隐藏后必须自动休眠/释放。
2. **禁止在 `60/120fps` UI 帧路径跨 FFI 搬运状态**：严禁将鼠标 `hover` 坐标、弹簧动画插值、滚动偏移逐帧跨 Swift↔Rust FFI 传递。Native 与 Rust 之间**只允许粗粒度异步快照、IPC 消息或 CLI 调用**。
3. **禁止用轮询定时器掩盖事件架构缺陷**：严禁常驻 `Timer` 轮询窗口位置、文件改动或悬停展开；必须使用系统事件流（`FSEventStream`、`NSTrackingArea`）与可取消协程延迟（如 `Task.sleep` 驱动的单向下闩锁零跳动聚焦），折叠态必须向子组件透传 `isExpanded: false` 挂起刷新。

---

## 4. 五项强制工程与安全硬门禁（5 Mandatory Hard Gates）

任何采用 `MicroShell-RS` 架构的项目，在架构评审与发版前必须全部通过以下 5 道阻断式门禁：

### Gate 1 · 资源 SLO 与零越权 TCC 隐私预算
- **内存与 CPU 红线**：收起静止态物理内存 `< 19 MB`（展开高负载峰值 `< 25 MB`），收起静置 60 秒后 CPU 严格 **`0.0%`**、`0 FPS`。
- **零首启 TCC**：绝不申请辅助功能（`CGEventTap`）、录屏权限、AppleScript `System Events` 或私有 `CGS` API；绝不静默扫描 `~/Desktop`、`~/Documents`、`~/Downloads`（受保护目录必须由用户点击 `NSOpenPanel` 显式授权）。
- **受控缓存**：图片/缩略图缓存必须使用硬件降采样并硬顶容量（如 `NSCache <= 3.0 MB / 24 项`），隐藏后 `10–15s` 主动回收。

### Gate 2 · 纯事件驱动与休眠生命周期（Zero Polling）
- **零后台轮询**：禁用常驻高频 `Timer`；文件变更统一走单流合并监听（如 `FSEventStream` `0.25s` 合并）。
- **隐藏即冻结**：面板收起瞬间必须停止所有动效回调（`displayLink.invalidate()` + `orderOut(nil)`）、同步复位瞬态聚焦状态、休眠隐藏态 WebView，并向折叠态小组件透传 `isExpanded: false`。
- **子进程同生共死**：凡由插件派生的辅助后台进程（如防休眠 `caffeinate`），必须绑定宿主生命周期参数（`-w <HOST_PID>`）并重定向 `stdin/stdout/stderr` 至 `DEVNULL`，防止孤儿进程残留或管道悬挂。

### Gate 3 · 插件源码目录运行期只读 + 闭合 `configSchema` 5 原语
- **代码区运行期只读**：插件严禁向自身代码目录 `Extensions/<id>/` 写入配置、状态或缓存；宿主启动子进程时强制注入 `<APP>_WIDGET_DATA_DIR` 与 `<APP>_WIDGET_CACHE_DIR` 环境变量。
- **闭合 5 原语配置协议**：`configSchema` 仅允许 **`boolean`、`number`（含 `min`/`max`/`step`）、`enum`（`options`）、`multiSelect`（`options`）、`string`（`maxLength`/`pattern`）** 五种纯数据原语，宿主强校验裁剪后落盘至 `ExtensionConfigs/<id>.json`。
- **无挂载回写写盘**：所有设置控件（特别是滑块 `Slider`）必须刻度精准对齐默认值、绑定局部草稿态，仅在用户显式交互结束且值确实变化时才落盘，严禁 `init`/`onAppear` 触发回写。

### Gate 4 · 确定性内容寻址信任链与反绕过纵深防御
- **防字节码绕过铁律**：`computeTreeSHA256` 仅允许白名单忽略非可执行系统元数据（`.DS_Store`、`._*` AppleDouble），**严禁忽略 `*.pyc`、`*.pyo`、`.so`、`.dylib`、`.venv`、`node_modules`**。
  - Python 子进程必须强制注入 `PYTHONDONTWRITEBYTECODE=1`、`PYTHONNOUSERSITE=1`（直调解释器追加 `-B`），**但请铭记：`PYTHONDONTWRITEBYTECODE=1` 仅禁写不禁读**，因此任何外部放入的 `.pyc` 必须被树哈希捕获并立即阻断为 `PendingReTrust`。
  - 仅在安装、显式重信任审批或版本首次迁移时，主动清理历史残留 `__pycache__/` 与 `*.pyc/*.pyo`。
- **归档安全导入门禁**：导入前必须拒绝 `..` 路径穿越、绝对路径、任意符号链接（`S_IFLNK`）、解压超限（如 `> 10 MB` 或 `> 128` 文件）。
- **子进程隔离与严格 CSP**：严禁 `sh -c` 或 `shell=True` 拼接参数；超时必须按进程组强杀（`kill(-pgid, SIGKILL)`）；`stdout` 硬限 `<= 256 KB`；HTML 工作台强制 `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">`；普通固定网页严格零宿主 JS 桥接注入。

### Gate 5 · Agent-Native 一等契约
- **低 Token 结构化创作包**：应用内提供 `< 800 tokens` 的结构化任务简报 + 自动同步的本地 `Schemas/` 目录，让任意 AI 编程助手在 1 轮对话内写出合规插件或皮肤。
- **静态/动态严格分离**：CLI `validate` 必须 `100%` 纯静态零执行（`< 50ms`），动态试跑须显式加锁隔离（`test-run --allow-exec`）。
- **全动作 `--json` CLI 对等**：核心查询、校验、打包、热重载（`<app>://reload`）与脚手架能力全部支持确定性 `--json` 输出，禁止需要“截屏点按钮”才能操控核心流程。

---

## 5. 开箱即用项目引导提示词模板（Bootstrap Prompt Template）

在新项目立项或重构既有桌面/本地效率工具时，可直接复用以下提示词启动 `MicroShell-RS` 架构设计：

```markdown
请严格遵循 `MicroShell-RS（极核微壳架构）` 方法论为我设计并落地 `<项目名>`（目标平台：`<macOS / Cross-Platform>`）：

1. **四层边界**：
   - L0 协议层：定义版本化 JSON Schema（`manifest.json` v2 含闭合 5 原语 `configSchema`、`skin.json` v1 纯数据主题支持 `material.surfaceStyle: cards | hairline`、卡片快照 JSON），强制物理三区隔离（只读 `Extensions/<id>/` ≠ `ExtensionConfigs/<id>.json` ≠ 环境变量注入的 `DATA_DIR`/`CACHE_DIR`）。
   - L1 Rust 核心层（`*-core` + 无头 CLI，`lto = true, strip = true, panic = "abort"`）：负责确定性树 SHA-256 哈希、纯静态零执行 `validate`（`<50ms`）、防 Zip-Slip/Symlink 归档检包、高频扫描/索引/解析与 `--json` 控制面 CLI。
   - L2 极薄原生壳：保留 OS 原生窗口/材质/120Hz 动效与零 TCC 钩子，仅与 Rust 层做粗粒度异步快照/IPC/CLI 交互（严禁 WebView 充当主壳，严禁逐帧跨 FFI）。
   - L3 免编译生态：提供 2 个官方零依赖示例插件、声明式皮肤与严格 CSP 本地工作台。

2. **强制验收门禁**：
   - 资源 SLO：收起静止 `< 19 MB`、展开峰值 `< 25 MB`、静止 `0.0% CPU / 0 FPS`、首启 0 项敏感 TCC 权限。
   - 信任链安全：`computeTreeSHA256` 仅白名单忽略 `.DS_Store` 与 `._*`，绝不忽略 `.pyc`/`.pyo`/动态库；Python 运行时强制 `-B` + `PYTHONDONTWRITEBYTECODE=1` + `PYTHONNOUSERSITE=1`；超时按进程组强杀且 stdout 硬限 `256 KB`。
   - Agent-Native：产出 `< 800 tokens` 创作简报、本地同步 `Schemas/`、`--json` CLI 契约与静态/动态隔离命令。
   - 开源卫生：零个人路径/内网 IP/密钥硬编码，交付自动化开源安全门禁脚本。
```

---

## 6. 架构审阅与发布自检清单（Quick Verification Checklist）

- [ ] **资源 SLO 实测**：收起静置 60s 后实测 RSS `< 19 MB`（展开 `< 25 MB`），CPU `== 0.0%`，零常驻轮询定时器。
- [ ] **Rust / Native 边界清洁**：无 Electron/WebView 主壳；无 `60/120fps` 跨 FFI 调用；Rust Release 启用 `lto = true`、`strip = true`、`panic = "abort"`。
- [ ] **物理三区隔离落地**：`Extensions/<id>/` 运行期 0 字节写入；参数走 `ExtensionConfigs/<id>.json`；运行态数据走 `*_WIDGET_DATA_DIR` / `*_WIDGET_CACHE_DIR`。
- [ ] **安全对抗验证**：
  - [ ] 运行插件 5 次后目录内无 `__pycache__` / `*.pyc` 且零误报 `PendingReTrust`；
  - [ ] 手工植入伪造 `.pyc` 后**立即触发 `PendingReTrust` 阻断执行**；
  - [ ] 导入含 `..` / 绝对路径 / 符号链接 / 超限体积的归档被静态预检拦截；
  - [ ] 子进程死循环触发超时后整个进程组被彻底清理，无孤儿进程。
- [ ] **交互与视觉韧性**：无左侧小三角折叠跳动（使用单向下闩锁或显式分区）；双容器形态（`cards` / `hairline`）全皮肤对比度达标且对缺失/未知字段 100% 向后兼容。
- [ ] **Agent-Native 闭环**：`validate` `< 50ms` 纯静态零执行；`test-run --allow-exec` 显式隔离；核心能力均支持 `--json` 与零重启热刷新。
- [ ] **开源发布门禁**：清理外置卷 `._*` AppleDouble 与本地签名配置，全 Git 历史（含提交记录）敏感信息/个人路径/私有 IP 扫描命中数为 `0`。
