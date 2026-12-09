<div align="center">

<img src="docs/assets/edgedeck-logo.svg" width="88" height="88" alt="EdgeDeck Logo" />

# EdgeDeck

**贴于屏幕三边的极轻原生 macOS 边缘甲板、AI 智能体扩展坞与免编译组件生态**  
*Ultra-light native macOS edge platform with Venom liquid bezel interaction, 12+ dual-surface skins (Cards & Hairline), focus-mode widgets, AI agent dock, and a zero-compile plugin ecosystem.*

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://github.com/Harzva/EdgeDeck/releases/latest)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![RAM ~18 MB](https://img.shields.io/badge/Idle%20RAM-~17--18%20MB-22C58B?style=flat-square)](#microshell-rs-%E6%9E%81%E6%A0%B8%E5%BE%AE%E5%A3%B3%E6%9E%B6%E6%9E%84)
[![Idle CPU 0.0%](https://img.shields.io/badge/Idle%20CPU-0.0%25-22C58B?style=flat-square)](#microshell-rs-%E6%9E%81%E6%A0%B8%E5%BE%AE%E5%A3%B3%E6%9E%B6%E6%9E%84)
[![Zero TCC](https://img.shields.io/badge/Privacy-Zero%20TCC-4F6BFF?style=flat-square)](#%E6%A0%B8%E5%BF%83%E7%89%B9%E6%80%A7)
[![Zero-Compile Extensions](https://img.shields.io/badge/Extensions-Zero--Compile-9B5CFF?style=flat-square)](#%E5%85%8D%E7%BC%96%E8%AF%91%E6%8F%92%E4%BB%B6%E5%B8%82%E5%9C%BA7-%E6%AC%BE%E5%AE%98%E6%96%B9%E5%B0%8F%E7%BB%84%E4%BB%B6)
[![MIT License](https://img.shields.io/badge/License-MIT-F58840?style=flat-square)](LICENSE)

[**✨ 在线交互主页 (Live Demo)**](https://harzva.github.io/EdgeDeck/) · [**📚 在线文档中心**](https://harzva.github.io/EdgeDeck/docs.html) · [**📖 使用者文档**](docs/USER-GUIDE.md) · [**🛠️ 开发者文档**](docs/DEVELOPER-GUIDE.md) · [**📦 下载最新 v0.4.0 Release**](https://github.com/Harzva/EdgeDeck/releases/latest) · [**🧩 Agent 扩展指南**](docs/AGENT-GUIDE.md) · [**🏗️ MicroShell-RS 架构技能**](skills/microshell-rs-arch/SKILL.md)

</div>

---

## 实机视觉总览（v0.4.0 Retina Captures）

### 1. Venom 液态边缘 & 双表面形态（卡片容器 vs 极简三线框）

<table>
  <tr>
    <td align="center" width="34%">
      <img src="docs/assets/showcase-venom-edge.png" alt="Venom 液态边缘磁吸" />
      <br /><sub><b>Venom 液态边缘</b> · 40×280pt 局部孔径 · 静止 0.0% CPU</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/showcase-right-cards.png" alt="右侧甲板 · 卡片容器模式" />
      <br /><sub><b>卡片容器模式（Cards）</b> · 同心圆玻璃分层 + 悬停聚焦</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/assets/showcase-right-hairline.png" alt="右侧甲板 · 极简三线框模式" />
      <br /><sub><b>极简三线框（Hairline）</b> · 物理 1px 分隔 + 2pt 聚焦锚条</sub>
    </td>
  </tr>
</table>

### 2. 左侧 AI 智能体扩展坞 · 一键收拢 · 零权限截图架

<table>
  <tr>
    <td align="center" width="33.3%">
      <img src="docs/assets/showcase-left-ai-dock.png" alt="左侧 AI 智能体扩展坞" />
      <br /><sub><b>AI 智能体与工作台扩展坞</b> · 实时绿点 · 频率复制排序 · 零复制软链</sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/assets/showcase-left-ai-collector.png" alt="一键收拢 AI 应用" />
      <br /><sub><b>一键 AI 收拢器</b> · 批量收纳本机 AI 软件，释放底部 Dock</sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/assets/showcase-left-screenshots.png" alt="左侧零权限截图架" />
      <br /><sub><b>零 TCC 截图架</b> · 首启零弹窗 · 网格/胶片双视图与收藏</sub>
    </td>
  </tr>
</table>

### 3. 免编译插件市场 · 12+ 实时皮肤工坊 · Agent-First 创造工坊

<table>
  <tr>
    <td align="center" width="33.3%">
      <img src="docs/assets/showcase-widget-market.png" alt="免编译插件市场" />
      <br /><sub><b>插件市场与参数微调</b> · 7 款官方组件一键装卸与 configSchema 调参</sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/assets/showcase-skin-studio.png" alt="12+ 声明式皮肤工坊" />
      <br /><sub><b>12+ 皮肤与实时工坊</b> · WCAG 18.9:1 校验 · 卡片/三线全局切换</sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/assets/showcase-agent-studio.png" alt="Agent-First 创造工坊" />
      <br /><sub><b>Agent 创造工坊</b> · ~276 tokens 极简任务包 · 直发本地 CLI Agent</sub>
    </td>
  </tr>
</table>

---

## 核心特性

### ⚡ 极轻原生内核（`~17–18 MB` RAM · `0.0%` Idle CPU · Zero TCC）
- 纯原生 Swift 6 / AppKit + SwiftUI 构建，面板收起静止实测仅 **`17 MB` 物理内存**（峰值 `18 MB`，远低于 `< 25 MB` SLO），**`0.0%` 静止后台 CPU**，**0 常驻 WebKit/子进程**。
- **零 TCC 隐私架构**：采用 Carbon `RegisterEventHotKey` 全局快捷键（抽屉 `⌃⌥E`、全局快搜 `⌃⌥Space`）与无焦点 `NSTrackingArea`；**绝不索要辅助功能权限、绝不索要录屏权限、绝不静默扫描桌面/文稿目录**。

### 🫧 Venom 液态边缘 & 12+ 声明式皮肤（`cards` / `hairline` 极简三线框）
- **Venom Liquid Edge**：仅 `40×280pt` 局部孔径按需响应 120Hz 液态磁吸凸起；关闭开关即刻销毁漫游窗口与 CoreAnimation 图层，彻底零显存残留。
- **双表面引擎**：全局或按皮肤一键在 **卡片容器（`cards`）** 与 **极简三线框（`hairline`，物理 `1px` 分隔线 + `2pt` 左侧聚焦强调色锚条）** 间切换，彻底消除冗余的「外圆套内圆」双层边框。
- **12+ 内置皮肤与实时工坊**：内置曜石纯黑、曜石三线、午夜深蓝、钛金石墨、幽谷墨绿、暮夜紫晶、素瓷浅色、赛博霓虹、森林苔藓、日落铜金、纸墨终端等主题；支持实时调参、WCAG 对比度校验与 JSON 皮肤包导入导出。

### 🎯 悬停聚焦右侧组件甲板（Focus-Mode Widget Deck）
- **零跳动单调前缀锁存（Monotonic Prefix Latch）**：未固定组件自动收起为 `36pt` 单行摘要，鼠标悬停平滑展开（`125ms` 初始驻留 / `80ms` 跨行切换 / `200ms` 离开宽限），全程无小三角折叠、无列表跳动。
- **精细控制**：悬停标题栏浮现极简 `[固定/悬停]` 与 `[Pin 置顶]` 按钮，展开态支持分区内 `[↑]/[↓]` 排序与右键上下文菜单。

### 🧠 左侧 AI 智能体扩展坞（Left AI & Agent Dock）
- **一键 AI 收拢器**：自动发现本机已安装的 AI / 智能体应用并批量归入左缘，图标实时显示**运行中绿点**，释放 macOS 底部 Dock 空间。
- **网页工作台 + 常用 Prompt + 零复制软链 + 截图架**：拖放网址、`.html`、`.app` 或文件到左缘即可固定；常用文本按复制频次智能置顶；本地文件采用受管软链（绝不复制原文件）；截图架按需授权或直接抓取剪贴板。

---

## 免编译插件市场（7 款官方小组件）

EdgeDeck 采用**代码与用户配置物理分离**的免编译架构：扩展代码放入 `~/Library/Application Support/EdgeDeck/Extensions/<id>/`，核对 **SHA-256 指纹**并信任后即刻生效；运行期配置写入独立配置层，UI 内实时调节 `configSchema` 参数绝不破坏指纹；Python 执行强制注入 `PYTHONDONTWRITEBYTECODE=1` + `-B`，彻底杜绝 `.pyc` 字节码污染。

| 官方扩展 ID | 名称 | 核心能力 |
| :--- | :--- | :--- |
| [`mac-task-manager`](extensions-examples/mac-task-manager/) | **任务管理器** | 零 TCC 应用内存聚合、异常高耗红线预警与后台进程透视，支持 `configSchema` 阈值微调 |
| [`html-workbench-radar`](extensions-examples/html-workbench-radar/) | **HTML 工作台雷达** | 按自定义关键字索引本地 `index.html` / `main.html` 与工程工作台，一键打开或钉入左侧 |
| [`system-controls`](extensions-examples/system-controls/) | **系统快捷控制** | 零权限防休眠（`caffeinate`）、Finder 隐藏文件切换、网络与代理探测 |
| [`colab-gpu-monitor`](extensions-examples/colab-gpu-monitor/) | **Colab GPU 监控** | 零残留会话守护、实时配额与 `nvidia-smi` 探测、二次确认一键停机 |
| [`gpu-servers`](extensions-examples/gpu-servers/) | **SSH 算力服务器** | 基于 `~/.ssh/config` 别名的并行 `BatchMode=yes` GPU/CPU 监控与一键终端直连 |
| [`taskline-bridge`](extensions-examples/taskline-bridge/) | **Taskline 任务桥** | 安全读取 Taskline 待办与 Agent 注册表，自动脱敏令牌、原子挂入任务 |
| [`hello-widget`](extensions-examples/hello-widget/) | **Hello Widget** | 约 40 行零依赖 Python 3 入门模板，演示摘要卡片、快捷动作与严格 CSP HTML 面板 |

> 支持在内置插件市场一键安装 / 卸载、实时调参或导入 `.edgedeckext` 扩展包，也可运行 `./scripts/edgedeck-kit validate <ext_dir>` 进行 `< 65ms` 纯静态零执行安全校验。

---

## Agent-Native 一等公民接口

EdgeDeck 不在壳内塞入臃肿的聊天框，而是直接面向本机与云端 Coding Agent 提供标准契约：

- **DeckAI 与 AG Set**：本机 Agent 可发现、读取和修改已开放的 EdgeDeck 设置，并查询生效回执。Bot Studio 可作为对话入口。一次启用后，EdgeDeck 随 App 升级同步受管技能。[技能与 Bot 接入](skills/edgedeck/SKILL.md)

- **极简任务包（`< 800 tokens`）**：在「让 Agent 创造 / 微调」工坊中输入一句话需求，自动生成约 `276 tokens` 的精准任务简报（指向本地 `Schemas/AGENT-GUIDE.md` 与 `extension-manifest.v2.schema.json`）。
- **直发本机 CLI Agent + 自动热重载**：支持一键派发给本机已安装的 `agy`、`codex`、`claude`、`kimi` 等 CLI Agent（精确可执行路径 + `argv` 数组，零 Shell 拼接）；扩展目录落盘后由 `FSEventStream` 自动热发现。
- **URL Scheme & 全局快搜**：支持 `edgedeck://drawer/toggle|open|close?side=left|right|top`、`edgedeck://workbench/pin?url=...`、`edgedeck://dock/pin?path=...`、`edgedeck://search/toggle` 与 `edgedeck://ext/<id>/<action>`。

---

## `MicroShell-RS` 极核微壳架构

EdgeDeck 是 **`MicroShell-RS`（Thin Native Shell + Performance Core + Zero-Compile Protocol Ecosystem + Agent-Native）** 架构方法论的旗舰参考实现：

- 实测资源基线：**`17 MB` 静止物理内存**（峰值 `18 MB`）、**`0.0%` 静止 CPU**、**0 常驻 WebKit**、**0 TCC 弹窗**、**`< 65ms` 纯静态校验**。
- 完整架构规范、门禁红线与复用技能文档详见：👉 **[`skills/microshell-rs-arch/SKILL.md`](skills/microshell-rs-arch/SKILL.md)**

---

## 快速开始（Quick Start）

### 1. 直接下载正式版（推荐）
前往 [**GitHub Releases**](https://github.com/Harzva/EdgeDeck/releases/latest) 下载 `EdgeDeck-v0.4.0-macOS-arm64.zip`，解压后将 `EdgeDeck.app` 拖入 `/Applications` 即可运行（支持 macOS 13+）。

> 首次打开若 macOS 提示未公证开源应用，可在右键菜单选择「打开」，或在终端执行 `xattr -dr com.apple.quarantine /Applications/EdgeDeck.app`。

### 2. 从源码构建与测试（Swift 6 / macOS 13+）

```bash
git clone https://github.com/Harzva/EdgeDeck.git
cd EdgeDeck

# 运行全部 104 项 Swift 单元测试（0 warnings）
swift test -Xswiftc -warnings-as-errors

# 构建 Release 二进制
swift build -c release --product EdgeDeck -Xswiftc -warnings-as-errors

# 运行全部官方扩展 Python 单元测试（56 项）
for ext in mac-task-manager html-workbench-radar system-controls taskline-bridge colab-gpu-monitor gpu-servers; do
  PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest discover -s "extensions-examples/$ext/tests" -v
done
```

### 3. 使用 `edgedeck-kit` 静态校验扩展

```bash
# 纯静态零执行校验单个或全部官方扩展（< 65ms）
for ext in extensions-examples/*; do
  ./scripts/edgedeck-kit validate "$ext"
done
```

### 4. 30 秒编写一个免编译本地扩展

在 `~/Library/Application Support/EdgeDeck/Extensions/<my-widget>/` 下放置三个文件即可自动出现在 EdgeDeck 中：

```text
my-widget/
├── manifest.json       # 元数据、configSchema、statusAction 与动作白名单
├── actions/
│   └── run.py          # chmod +x，零依赖脚本，stdout 输出 JSON 卡片快照
└── panel/
    └── index.html      # 严格 CSP 本地 HTML 工作台，调用 window.edgedeck.invoke()
```

详细协议与 Schema 见 [`docs/AGENT-GUIDE.md`](docs/AGENT-GUIDE.md) 与 [`docs/schemas/`](docs/schemas/)。

---

## 更多文档与开源协议

- **在线交互主页**：[https://harzva.github.io/EdgeDeck/](https://harzva.github.io/EdgeDeck/)
- **产品架构与生态协同**：[`docs/ARCHITECTURE-AND-PRODUCT-STRATEGY.md`](docs/ARCHITECTURE-AND-PRODUCT-STRATEGY.md)
- **Agent 扩展开发指南**：[`docs/AGENT-GUIDE.md`](docs/AGENT-GUIDE.md)
- **`MicroShell-RS` 架构技能**：[`skills/microshell-rs-arch/SKILL.md`](skills/microshell-rs-arch/SKILL.md)
- **License**：本项目基于 [MIT License](LICENSE) 开源。
