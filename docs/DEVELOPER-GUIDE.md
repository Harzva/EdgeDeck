# EdgeDeck 开发者文档

本文档面向 EdgeDeck 核心贡献者、免编译插件作者、声明式皮肤与图标包设计师以及 AI Coding Agent 集成开发者，提供从微壳架构红线、本地构建门禁、协议规范到独立分发的全链路工程契约。

---

## 1. 架构总览与硬性红线（`MicroShell-RS`）

EdgeDeck 是 **`MicroShell-RS`** 架构方法论的参考实现，由四层正交体系构成：

1. **Thin Native Shell（极薄原生微壳）**：基于 **Swift 6**（`AppKit` + `SwiftUI`，最低支持 **macOS 13+**）构建宿主窗口、40×280pt Venom 液态边缘、单调前缀锁存抽屉、左侧 AI 智能体扩展坞与安全沙箱调度。
2. **Rust L1 Performance Core（按需原生性能核）**：计算密集或高频文件系统索引任务下沉为无常驻守护进程的短生命周期 Rust Universal Binary（`arm64` + `x86_64`），执行完毕即释放全部内存。
3. **Zero-Compile Protocol Ecosystem（免编译纯数据与脚本生态）**：扩展（`extension-manifest.v2`）、皮肤（`skin.v1`）、图标包（`icon-pack.v1`）与插件注册表（`edgedeck-registry.v1`）全部采用声明式 JSON Schema 契约，支持 `FSEventStream` 免重启热发现。
4. **Agent-Native First-Class Interface（智能体一等公民接口）**：内建 `< 800 tokens` 极简任务包生成、DeckAI / AG Set 0.1 设置控制契约、零 Shell 拼接本机 CLI Agent 直派与 URL Scheme 自动化总线。

### 1.1 硬性性能与隐私红线（SLO & Invariants）

任何提交到主干或官方插件仓库的代码必须严守以下可度量基线：

| 维度 | 硬性指标 / 红线约束 | 架构保障机制 |
| :--- | :--- | :--- |
| **静止物理内存** | 实测 **`~17–18 MB`**（硬性门禁 `< 25 MB`） | 关闭面板与 Venom 开关即销毁漫游窗口与 `CoreAnimation` 图层，零显存残留 |
| **静止后台 CPU** | **`0.0%`** | 零后台轮询；扩展按需触发，注册表仅在用户显式点击刷新时拉取 |
| **常驻子进程 / WebKit** | **`0`** | 宿主无内嵌常驻浏览器；严格 CSP HTML Workbench 仅在打开面板期间实例化 |
| **隐私与权限（Zero TCC）** | **`0` TCC 弹窗** | 采用 Carbon `RegisterEventHotKey` 与无焦点 `NSTrackingArea`；严禁调用 `osascript` `System Events`、`CGEventTap`、私有 `CGS` API，严禁静默扫描 `~/Desktop`、`~/Documents`、`~/Downloads` |
| **静态安全校验耗时** | **`< 65ms`**（纯静态、零代码执行） | `edgedeck-kit validate` 仅解析 AST / JSON / 权限位与路径边界，绝不执行插件脚本 |
| **信任与进程安全** | **SHA-256 逐字节门禁 + 零 Shell 拼接** | 扩展目录任意 `1 byte` 改动即阻断为 `PendingReTrust`；外部调用一律走精确可执行路径 + `argv` 数组，严禁 `sh -c` 或 `shell=True` |

### 1.2 源码目录地图

```text
EdgeDeck/
├── Package.swift                      # Swift 6 / macOS 13+ SwiftPM 构建清单
├── Sources/
│   └── EdgeDeck/
│       ├── App/                       # 应用生命周期、主菜单、生命周期协调与全局热键
│       ├── Drawer/                    # 右侧/顶部悬停聚焦组件甲板（Monotonic Prefix Latch）
│       ├── Dock/                      # 左侧 AI 智能体扩展坞、一键 AI 收拢器、受管软链与常用 Prompt
│       ├── Island/                    # 顶部边缘/灵动交互区与状态摘要承载
│       ├── Venom/                     # 40×280pt 120Hz C2 连续液态磁吸边缘引擎
│       ├── ScreenshotShelf/           # 零 TCC 截图架（Staging/Pinned 双区、剪贴板抓取、网格/胶片视图）
│       ├── Recorder/                  # 轻量录制与快捷采集辅助模块
│       ├── Skins/                     # skin.v1 解析器、EdgeSkinSanitizer、WCAG 对比度修复与实时工坊
│       ├── Theme/                     # 双表面（cards / hairline）渲染令牌与色彩系统
│       ├── Marketplace/               # 免编译插件市场、Registry v1 客户端、外观市场与参数微调 UI
│       ├── Extensions/                # manifest.v2 加载器、SHA-256 指纹信任状态机、进程沙箱与 CSP WebKit 桥接
│       ├── Agent/                     # DeckAI / AG Set 0.1、~276 tokens 任务包生成器、CLI Agent 直派器
│       ├── Search/                    # 全局快搜（⌃⌥Space）索引与动作路由
│       ├── Permissions/               # 按需目录授权与 Zero-TCC 合规守卫
│       └── Updater/                   # 应用版本检查与更新引导
├── rust-core/                         # Rust L1 高性能原生核（含确定性 tree_hash 等共享核心库与二进制）
├── extensions-examples/               # 官方免编译扩展源码与 Python 单元测试（mac-task-manager 等）
├── bundled-skins/                     # 内置 12+ 声明式皮肤包（skin.json v1）
├── bundled-icon-packs/                # 内置声明式 Logo 图标包（pack.json v1）
├── docs/
│   ├── schemas/                       # 权威 JSON Schema（extension-manifest.v2 / skin.v1 / icon-pack.v1 / edgedeck-registry.v1）
│   └── registry/index.json            # 官方插件注册表 Protocol v1 索引
├── skills/                            # 面向本机 Agent 的受管技能规范（edgedeck / microshell-rs-arch）
└── scripts/                           # 构建、打包、静态校验（edgedeck-kit）、开源门禁与单插件发布工具链
```

---

## 2. 本地开发环境搭建、构建与质量门禁

### 2.1 环境依赖

- **操作系统**：macOS 13.0（Ventura）或更高版本
- **Swift 工具链**：Swift 6.0+（Xcode 16+ 或对应 Command Line Tools）
- **Python 环境**：系统自带 Python 3（官方扩展与工具链坚持零第三方 PyPI 依赖，纯标准库运行）
- **Rust 工具链（可选）**：仅在修改或编译 `rust-core/` 及含 L1 原生核的插件时需要 `rustup`（需安装 `aarch64-apple-darwin` 与 `x86_64-apple-darwin` target）
- **OpenSSL 3（可选）**：仅在本地生成或测试 Registry v1 Ed25519 签名时需要（`brew install openssl@3`）

### 2.2 构建与测试命令

```bash
# 1. 克隆仓库
git clone https://github.com/Harzva/EdgeDeck.git
cd EdgeDeck

# 2. 运行全部 Swift 单元测试（强制零警告，任何 warning 均视为编译失败）
swift test -Xswiftc -warnings-as-errors

# 3. 编译 Release 宿主二进制
swift build -c release --product EdgeDeck -Xswiftc -warnings-as-errors

# 4. 编译 Rust L1 性能核（生成 Universal Mach-O 二进制并分发至对应插件目录）
./scripts/build-rust-core.sh

# 5. 运行官方插件 Python 单元测试（强制禁止生成 .pyc 污染指纹）
for ext in mac-task-manager html-workbench-radar system-controls taskline-bridge colab-gpu-monitor gpu-servers; do
  PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest discover -s "extensions-examples/$ext/tests" -v
done

# 6. 组装完整 macOS .app 应用包（含内置皮肤、图标包、Schema 与受管技能资源）
./scripts/package-app.sh

# 7. 提交 PR 前执行一键开源质量与安全门禁（覆盖编译警告、单测、Schema 静态校验与隐私红线扫描）
./scripts/verify-oss-gate.sh
```

---

## 3. 5 分钟开发第一个免编译插件（Extension Manifest v2）

权威 Schema 定义见：`docs/schemas/extension-manifest.v2.schema.json`。

### 3.1 代码与用户配置物理隔离架构

EdgeDeck 所有用户态资产均位于 `~/Library/Application Support/EdgeDeck/` 下，**严格区分不可变代码目录与可变用户配置目录**：

```text
~/Library/Application Support/EdgeDeck/
├── Extensions/<ext-id>/             # 【不可变代码包】纳入确定性 SHA-256 信任指纹计算
│   ├── manifest.json                # 必须与父文件夹 <ext-id> 同名
│   ├── tool.py                      # 可执行脚本（必须 chmod +x），零 Shell 拼接调用
│   └── workbench/index.html         # 可选：严格 CSP 本地 HTML 工作台
├── ExtensionConfigs/<ext-id>.json   # 【可变用户配置】独立于代码目录之外！
└── Schemas/                         # 宿主自动同步的权威 Schema 与 AGENT-GUIDE.md
```

**为什么要做物理隔离？**
1. **调参永不破坏信任链**：用户在插件市场或面板中实时调整 `configSchema` 参数时，宿主仅写入 `ExtensionConfigs/<ext-id>.json`，绝不触碰 `Extensions/<ext-id>/` 内的任何字节，SHA-256 信任哈希保持有效，无需重复弹窗授权。
2. **无缝升级保留配置**：升级或重装 `Extensions/<ext-id>/` 时，用户的个人设置天然保留。
3. **打包分享零隐私泄漏**：导出 `.edgedeckext` 扩展包时仅打包 `Extensions/<ext-id>/`，彻底杜绝将含有个人路径、服务器别名或阈值的私有配置意外打包外泄。
4. **开发铁律**：插件脚本**严禁向 `Extensions/<ext-id>/` 目录内写入任何运行时状态、缓存或 `.pyc` 文件**。宿主执行 Python 时会强制注入 `PYTHONDONTWRITEBYTECODE=1` 与 `-B` 参数。

### 3.2 最小可运行插件三件套

#### 第一步：`manifest.json`（Schema v2）

创建 `~/Library/Application Support/EdgeDeck/Extensions/demo-pulse/manifest.json`：

```json
{
  "schemaVersion": 2,
  "id": "demo-pulse",
  "name": "Demo Pulse",
  "subtitle": "5 分钟免编译示例组件",
  "version": "1.0.0",
  "icon": "waveform.path.ecg",
  "order": 30,
  "entry": "workbench/index.html",
  "pinTo": ["drawer", "quickSearch"],
  "statusAction": "status",
  "hasWorkbench": true,
  "quickActionIDs": ["ping"],
  "configSchema": [
    {
      "key": "warnLoad",
      "type": "number",
      "title": "负载告警阈值",
      "defaultValue": 4.0,
      "min": 0.5,
      "max": 32.0,
      "step": 0.5
    },
    {
      "key": "showHost",
      "type": "boolean",
      "title": "显示主机名",
      "defaultValue": true
    },
    {
      "key": "mode",
      "type": "enum",
      "title": "采样模式",
      "defaultValue": "fast",
      "options": [
        { "value": "fast", "label": "快速" },
        { "value": "detail", "label": "详细" }
      ]
    }
  ],
  "actions": [
    {
      "id": "status",
      "title": "刷新状态",
      "path": "tool.py",
      "args": ["status"],
      "readOnly": true,
      "timeoutSeconds": 6
    },
    {
      "id": "ping",
      "title": "采样一次",
      "path": "tool.py",
      "args": ["ping"],
      "allowURLTrigger": true,
      "timeoutSeconds": 10
    }
  ]
}
```

#### 第二步：可执行动作脚本 `tool.py`

创建 `~/Library/Application Support/EdgeDeck/Extensions/demo-pulse/tool.py` 并执行 `chmod +x tool.py`：

```python
#!/usr/bin/env python3
import json
import os
import socket
import sys
from datetime import datetime, timezone


def load_config() -> dict:
    raw = os.environ.get("EDGEDECK_EXT_CONFIG_JSON")
    if raw:
        return json.loads(raw)
    cfg_path = os.environ.get("EDGEDECK_EXT_CONFIG_PATH")
    if cfg_path and os.path.isfile(cfg_path):
        with open(cfg_path, "r", encoding="utf-8") as f:
            return json.load(f)
    return {}


def load_params() -> dict:
    raw = os.environ.get("EDGEDECK_EXT_PARAMS_JSON", "{}")
    return json.loads(raw) if raw else {}


def main() -> None:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "status"
    cfg = load_config()
    params = load_params()

    warn_load = float(cfg.get("warnLoad", 4.0))
    show_host = bool(cfg.get("showHost", True))
    mode = str(cfg.get("mode", "fast"))

    load1, load5, _ = os.getloadavg()
    tone = "warn" if load1 >= warn_load else "ok"
    host_prefix = f"{socket.gethostname()} · " if show_host else ""

    payload = {
        "badge": f"{load1:.2f}",
        "tone": tone,
        "summary": f"{host_prefix}1m 负载 {load1:.2f}（模式: {mode}）",
        "metrics": [
            {"label": "1m Load", "value": f"{load1:.2f}", "tone": tone},
            {"label": "5m Load", "value": f"{load5:.2f}", "tone": "neutral"}
        ],
        "items": [
            {
                "id": "trigger-ping",
                "label": "立即重采样",
                "detail": f"动作来源: {cmd} / note={params.get('note', 'default')}",
                "action": "ping",
                "params": {"note": "from-card"}
            }
        ],
        "updatedAt": datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")
    }
    sys.stdout.write(json.dumps(payload, ensure_ascii=False))


if __name__ == "__main__":
    main()
```

#### 第三步：严格 CSP 本地 HTML 工作台 `workbench/index.html`

创建 `~/Library/Application Support/EdgeDeck/Extensions/demo-pulse/workbench/index.html`。**注意必须声明严格的 `Content-Security-Policy` `<meta>` 标签**，禁止任何外联脚本、远程请求或表单跳转：

```html
<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'" />
  <title>Demo Pulse Workbench</title>
  <style>
    body { font: 13px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; margin: 16px; color: #e6e8ee; background: #12141a; }
    button { padding: 6px 12px; border-radius: 6px; border: 1px solid #3a4152; background: #1e2430; color: #fff; cursor: pointer; }
    pre { padding: 10px; border-radius: 8px; background: #181c24; overflow-x: auto; }
  </style>
</head>
<body>
  <h3>Demo Pulse 工作台</h3>
  <button id="runBtn">调用 ping 动作</button>
  <pre id="out">准备就绪...</pre>

  <script>
    const out = document.getElementById('out');
    const runBtn = document.getElementById('runBtn');

    async function refresh(actionId, params = {}) {
      const cfg = window.edgedeck.getConfig ? window.edgedeck.getConfig() : {};
      const invoke = window.edgedeck.runAction || window.edgedeck.invoke;
      const result = await invoke.call(window.edgedeck, actionId, params);
      out.textContent = JSON.stringify({ config: cfg, result }, null, 2);
    }

    runBtn.addEventListener('click', () => refresh('ping', { note: 'from-workbench' }));
    refresh('status');
  </script>
</body>
</html>
```

### 3.3 封闭 `configSchema` 五大纯数据原语

`manifest.json` v2 的 `configSchema` 仅允许以下 **5 种封闭纯数据原语**，宿主在持久化写入 `ExtensionConfigs/<id>.json` 前会自动完成边界截断（Clamp）、控制字符剥离与枚举白名单校验：

| `type` | `defaultValue` 类型 | 专用约束字段 | 宿主校验行为 |
| :--- | :--- | :--- | :--- |
| `boolean` | `boolean` | 无 | 严格布尔化 |
| `number` | `number` | `min`、`max`、`step`（`> 0`） | 自动 Clamp 到 `[min, max]` 并按 `step` 对齐，过滤 `NaN`/`Inf` |
| `enum` | `string` | `options`（必填，字符串或 `{"value","label"}` 数组） | 必须在 `options` 白名单内，否则回退 `defaultValue` |
| `multiSelect` | `string[]` | `options`（必填） | 过滤不在 `options` 白名单内的项并去重 |
| `string` | `string` | `maxLength`（`1..4096`，默认 `512`）、`pattern`（可选正则） | 剥离控制字符、截断长度并校验 `pattern` |

### 3.4 运行期环境变量与 `statusAction` 快照契约

宿主直接通过 `argv`（零 Shell 解析）启动动作脚本，并注入以下环境变量：

- `EDGEDECK_EXT_ID`：当前扩展 ID（与目录名一致）。
- `EDGEDECK_EXT_DIR`：扩展目录绝对路径（只读代码区）。
- `EDGEDECK_EXT_ACTION`：当前触发的 `action.id`。
- `EDGEDECK_EXT_PARAMS_JSON`：调用动作时传入的参数 JSON 字符串（来自卡片行点击或 `window.edgedeck.runAction(id, params)`）。
- `EDGEDECK_EXT_CONFIG_PATH`：当用户配置文件 `ExtensionConfigs/<id>.json` 存在时，指向其绝对路径。
- `EDGEDECK_EXT_CONFIG_JSON`：当序列化后的合并配置 `< 16 KB` 时直接注入 UTF-8 JSON 字符串（`>= 16 KB` 时请回退读取 `EDGEDECK_EXT_CONFIG_PATH`）。
- `EDGEDECK_HOST_PID`：EdgeDeck 宿主进程 PID。若扩展需拉起后台辅助进程（如 `system-controls` 中的 `caffeinate -w "$EDGEDECK_HOST_PID"`），**必须绑定宿主生命周期并将 `stdin`/`stdout`/`stderr` 重定向到 `DEVNULL`**，确保动作管道立即干净闭合。
- `PYTHONDONTWRITEBYTECODE=1`（同时 Python 解释器附带 `-B` 标志）：杜绝生成 `__pycache__` 与 `.pyc` 破坏扩展目录 SHA-256 指纹。

**`statusAction` 标准输出契约**：
- `stdout` 输出不得超过 **`256 KB`**，且必须是合法的 UTF-8 JSON 对象。
- 支持字段：`badge`（短状态徽标）、`tone`、`summary`（单行摘要，用于 36pt 收起态展示）、`metrics`（`[{label, value, tone}]`）、`items`（`[{id, label, detail, action, params}]`）、`updatedAt`（ISO-8601 时间戳）。
- `tone` 仅允许以下 5 个枚举值：`"ok"`、`"accent"`、`"warn"`、`"error"`、`"neutral"`。

### 3.5 CLI 工具链 `scripts/edgedeck-kit` 全部 6 个子命令实操

在请求用户信任或发布前，必须使用 `scripts/edgedeck-kit` 完成本地工程闭环：

```bash
# 1. scaffold：在用户扩展目录或指定位置快速生成符合 v2 规范的免编译扩展脚手架
./scripts/edgedeck-kit scaffold my-new-widget

# 2. validate [--strict]：< 65ms 纯静态零执行安全校验（支持扩展目录或 skin.json）
#    检查 manifest/skin schema、路径越界、软链、chmod +x、严格 CSP、Zero-TCC 违禁调用等；
#    附带 --strict 时将所有静态告警升级为非零退出码（CI / 发布门禁必选）
./scripts/edgedeck-kit validate ~/Library/Application\ Support/EdgeDeck/Extensions/my-new-widget
./scripts/edgedeck-kit validate --strict extensions-examples/system-controls

# 3. test-run <dir> [action] --allow-exec：显式动态沙箱试跑动作并校验 256 KB stdout JSON 快照
#    （注意：validate 永远不会执行脚本，只有显式传入 --allow-exec 的 test-run 才会执行）
./scripts/edgedeck-kit test-run ~/Library/Application\ Support/EdgeDeck/Extensions/my-new-widget status --allow-exec

# 4. pack：打包干净的 .edgedeckext 归档包（自动剔除 .DS_Store，严查无软链、<= 10 MB、<= 128 个文件，绝不包含 ExtensionConfigs）
./scripts/edgedeck-kit pack ~/Library/Application\ Support/EdgeDeck/Extensions/my-new-widget

# 5. reload：触发运行中的 EdgeDeck 宿主零重启热重载（宿主 FSEventStream 通常也会在 ~0.25s 内自动感知）
./scripts/edgedeck-kit reload

# 6. sync-schemas：将仓库最新的 docs/schemas/* 与 AGENT-GUIDE.md 同步到 ~/Library/Application Support/EdgeDeck/Schemas/
./scripts/edgedeck-kit sync-schemas
```

### 3.6 何时以及如何引入 Rust L1 性能核

对于单次耗时 `< 20ms` 的系统状态查询或 SSH/HTTP 编排，纯标准库 Python 3 脚本是最佳选择（分发体积最小、`platform: "any"`）。当扩展面临以下场景时，应引入 **Rust L1 Performance Core**（参考 `html-workbench-radar`、`project-discovery`、`context-press`）：

- 需要高频递归扫描深层工程目录树并做 `.gitignore` 过滤或全文/AST 特征提取（如 `html-workbench-radar` 与 `project-discovery`）；
- 需要高吞吐文本清洗、Token 预算压缩或确定性目录树哈希计算（如 `context-press`）。

**Universal Binary 集成规范**：
1. 在 `rust-core/` 中实现无状态 CLI 子命令或独立 binary target，输入通过命令行参数/环境变量传入，输出严格打印 UTF-8 JSON 到 `stdout`。
2. 在 `scripts/build-rust-core.sh` 中注册编译目标：同时编译 `aarch64-apple-darwin` 与 `x86_64-apple-darwin`，使用 `lipo -create` 合并为 `darwin-universal` Fat Mach-O 二进制，输出到插件目录的 `bin/<tool-name>` 并设置 `chmod +x`。
3. 在插件 `manifest.json` 的 `actions[].path` 中直接指向 `bin/<tool-name>`（或由轻量包装脚本直接 `exec` 调用），注册表分发时将制品标记为 `darwin-universal`。

---

## 4. 声明式皮肤开发（`skin.json` v1）与图标包开发（`icon-pack.v1`）

### 4.1 声明式皮肤（`skin.json` v1）

权威 Schema 定义见：`docs/schemas/skin.v1.schema.json`，官方内置参考见 `bundled-skins/`。

- **存放路径**：`~/Library/Application Support/EdgeDeck/Skins/<skin-id>/skin.json`（`id` 字段必须与文件夹名 `<skin-id>` 完全一致）。
- **纯数据安全约束**：`skin.json` UTF-8 字节大小必须 **`<= 64 KB`（65,536 bytes）**；严禁包含任何可执行代码、自定义字体或远程 URL（`://`）。可选本地静态背景图必须位于该皮肤目录内部、**无软链（symlink-free）**、大小 **`<= 4 MB`**，仅允许 `png`/`webp`/`jpg`/`jpeg`/`heic` 格式。
- **双表面引擎（`material.surfaceStyle`）**：
  - `"cards"`（默认，100% 向后兼容缺省或未知值）：同心圆毛玻璃分层卡片容器模式。
  - `"hairline"`：极简三线框模式（物理 `1px` 水平分隔线 + `2pt` 左侧聚焦强调色锚条），彻底消除内外双层圆角嵌套感。
- **`EdgeSkinSanitizer` 运行时硬边界与 WCAG 自动对比度修复**：
  - 所有非有限浮点数（`NaN` / `Inf`）自动剥离并回退安全默认值。
  - `material.style`：`hudWindow` | `sidebar` | `popover` | `underWindowBackground` | `headerView`。
  - `material.baseTintOpacity` 钳制在 **`[0.35, 0.98]`**（防止面板全透明隐形或完全过曝）；`rimOpacity ∈ [0.0, 1.0]`；`hairlineOpacity ∈ [0.0, 0.8]`。
  - `liquid.bulgeIntensity ∈ [0.0, 1.5]`；`bulgeSpread ∈ [0.5, 1.5]`；`liquid.glowOpacity ∈ [0.0, 1.0]`。
  - `background.opacity ∈ [0.05, 0.95]`；`blurRadius ∈ [0.0, 24.0]`；`scrimOpacity ∈ [0.15, 0.92]`。
  - **WCAG 对比度自愈**：若 `palette.primaryTextHex` 或 `palette.secondaryTextHex` 相对于 `palette.baseHex` 的 WCAG 相对亮度对比度 **`< 3.0:1`**，`EdgeSkinSanitizer` 会根据 `isDark` 自动修复文本颜色，确保任何第三方皮肤都不会导致文字不可读。
- **免授权即时热重载**：皮肤是纯声明式数据，无 SHA-256 信任弹窗。保存 `skin.json` 后，宿主通过 `FSEventStream` 即时热重载生效，也可运行 `./scripts/edgedeck-kit validate ~/Library/Application\ Support/EdgeDeck/Skins/<skin-id>/skin.json` 静态预检。

#### 示例 `skin.json`

```json
{
  "schemaVersion": 1,
  "id": "obsidian-hairline-custom",
  "name": "曜石三线 · 定制",
  "subtitle": "物理 1px 极简分隔与高对比青色锚条",
  "author": "EdgeDeck Studio",
  "isDark": true,
  "palette": {
    "baseHex": "#0B0D10",
    "surfaceHex": "#12161C",
    "elevatedHex": "#1A2029",
    "accentHex": "#22C58B",
    "accentSecondaryHex": "#4F6BFF",
    "primaryTextHex": "#F3F5F8",
    "secondaryTextHex": "#9BA3B0"
  },
  "material": {
    "style": "hudWindow",
    "surfaceStyle": "hairline",
    "baseTintOpacity": 0.92,
    "rimOpacity": 0.14,
    "hairlineOpacity": 0.16
  },
  "liquid": {
    "bulgeIntensity": 1.0,
    "bulgeSpread": 1.0,
    "glowOpacity": 0.35
  }
}
```

### 4.2 声明式图标包（`icon-pack.v1.schema.json`）

权威 Schema 定义见：`docs/schemas/icon-pack.v1.schema.json`，官方内置参考见 `bundled-icon-packs/`。

- **存放路径**：用户安装路径为 `~/Library/Application Support/EdgeDeck/IconPacks/<pack-id>/pack.json`（内置路径为 `bundled-icon-packs/<pack-id>/pack.json`）。
- **安全与资源边界**：`pack.json` 必须为纯数据 UTF-8 JSON 且 **`<= 256 KB`**，`entries` 最多 **`256`** 项；每个 `iconFile` 必须为包目录内的无软链相对路径、文件大小 **`<= 512 KB`**，支持 `png`/`webp`/`jpg`/`jpeg`/`icns`/`svg`。`badgeStyle.paddingRatio` 自动钳制在 `[0.0, 0.35]`，`cornerStyle` 支持 `"rounded"` 或 `"fullBleed"`。
- **零磁盘 I/O、零正则的五级确定性匹配引擎（`match`）**：左侧扩展坞与工作台在为网页、本地 `.html` 或 CLI 工具匹配高清图标时，按以下分值梯队在内存中完成确定性打分（可叠加 `priorityBoost ∈ [-50, 50]`）：
  1. **Tier 5（`hostPorts`，基础分 `500`）**：精确 `host:port` 匹配，自动归一化本地回环地址（`127.0.0.1` == `localhost` == `[::1]` == `0.0.0.0`）。
  2. **Tier 4（`domains`，基础分 `400 + min(len, 80)`）**：精确域名或子域名后缀匹配（自动剥离前导 `www.`）。
  3. **Tier 3（`urlPatterns` / `ports`，基础分 `300`）**：全 URL 大小写不敏感 `*` 通配符匹配（加分 `min(nonWildcardChars, 80)`），或本地回环/私有局域网主机端口匹配。
  4. **Tier 2（`pathKeywords`，基础分 `200 + min(len, 80)`）**：URL 路径或本地 HTML/目标文件路径大小写不敏感子串匹配。
  5. **Tier 1（`titleKeywords`，基础分 `100 + min(len, 80)`）**：固定项标题（及 CLI 可执行文件名/副标题）大小写不敏感子串匹配。

---

## 5. Agent-Native 集成协议

EdgeDeck 不在微壳内堆砌臃肿的聊天窗口，而是将自身打造为本机与云端 Coding Agent（Antigravity、Codex、Claude Code、Cursor、Kimi、Gemini 等）的原生执行甲板。

### 5.1 DeckAI 与 AG Set 0.1 设置控制协议

- 本机 Agent 可通过受管技能（参见 `skills/edgedeck/SKILL.md`）发现、读取和修改 EdgeDeck 已开放的宿主设置项（如主题皮肤、`cards`/`hairline` 表面模式、抽屉驻留行为等），并查询结构化的**生效回执（Receipt）**。
- Bot Studio 可直接作为对话式控制入口；用户一次启用后，EdgeDeck 会在每次 App 升级时自动同步更新受管技能文件与 `~/Library/Application Support/EdgeDeck/Schemas/` 下的权威 Schema。

### 5.2 `< 800 tokens` 极简任务包与零 Shell 拼接 CLI Agent 直派

- **极简任务简报（实测 `~276 tokens`，硬上限 `< 800 tokens`）**：在「让 Agent 创造 / 微调」工坊中输入一句话需求，宿主不会把冗长文档塞入 Prompt，而是生成直接指向本地权威契约路径（`~/Library/Application Support/EdgeDeck/Schemas/AGENT-GUIDE.md`、`extension-manifest.v2.schema.json`、`skin.v1.schema.json`）的高信噪比任务包。
- **零 Shell 拼接直派本机 CLI Agent**：宿主自动探测本机已安装的 `agy`、`codex`、`claude`、`kimi` 等 CLI Agent，通过**精确可执行文件绝对路径 + `argv` 参数数组**直接派发任务，严禁任何 Shell 字符串拼接注入。Agent 将扩展或皮肤写入磁盘后，宿主通过 `FSEventStream` 在 `~0.25s` 内自动热发现。

### 5.3 URL Scheme 自动化总线

外部工具、快捷指令与 Agent 可直接通过 `edgedeck://` URL Scheme 驱动宿主：

| URL Scheme 模式 | 用途说明 |
| :--- | :--- |
| `edgedeck://drawer/toggle?side=left\|right\|top` | 切换指定边缘抽屉展开/收起（亦支持 `open` 与 `close` 动作） |
| `edgedeck://workbench/pin?url=<encoded_url>` | 将指定 Web 工作台或本地 URL 钉入左侧扩展坞 |
| `edgedeck://dock/pin?path=<encoded_path>` | 将本机应用或文件（受管零复制软链）钉入左侧扩展坞 |
| `edgedeck://search/toggle` | 唤起或收起全局快搜面板（等效默认热键 `⌃⌥Space`） |
| `edgedeck://ext/<id>/<action>` | 触发已信任扩展中声明了 `"allowURLTrigger": true` 的动作（兼容 `edgedeck://ext/run/<id>/<action>`） |
| `edgedeck://reload` | 通知宿主立即重扫扩展、配置、皮肤与图标包目录（零重启热重载） |

---

## 6. 插件独立发布与统一注册表协议 v1（Registry Protocol v1）

权威 Schema 与完整协议规范见：`docs/schemas/edgedeck-registry.v1.schema.json` 与 `docs/PLUGIN-REGISTRY-PROTOCOL.md`。

### 6.1 单插件独立发布工作流（无需发版宿主 App）

`extensions-examples/<plugin-id>/` 下的任意官方插件均可独立发版，由 `.github/workflows/release-plugin.yml` 自动化驱动：

#### 方式 A：推送 Git 标签触发（推荐）

同时支持 `ext/<plugin-id>@<semver>` 与 `ext/<plugin-id>/v<semver>` 标签格式。**快速失败契约（Fail-Fast）**：标签中的版本号必须与插件 `manifest.json` 中的 `"version"` 完全一致，否则 CI 立即终止。

```bash
# 1. 更新 extensions-examples/system-controls/manifest.json 中的 "version"（如 "1.1.0"）并推送主干
git add extensions-examples/system-controls/manifest.json
git commit -m "feat(system-controls): bump version to 1.1.0"
git push origin main

# 2. 打独立插件标签并推送，自动触发构建、验签、GitHub Release 与 docs/registry/index.json 串行增量更新
git tag ext/system-controls@1.1.0
git push origin ext/system-controls@1.1.0
```

- **纯脚本零 Rust 快速通道**：不包含 `bin/` 且未在 `scripts/build-rust-core.sh` 注册的纯 Python/Shell 插件自动标记为 `platform=any`，完全跳过 Rust 编译。
- **Rust L1 自动 Universal 构建**：依赖 `rust-core` 的插件自动在 `macos-14` Runner 上编译 `arm64` + `x86_64` 并通过 `lipo` 合并为 `darwin-universal` 二进制。

#### 方式 B：GitHub Actions 手动 `workflow_dispatch`

在 GitHub 仓库 **Actions → Release Single Plugin (Registry v1) → Run workflow** 中指定 `plugin_id`、`platform`（`auto` / `any` / `darwin-universal` / `darwin-arm64` / `darwin-x86_64`）、`channel`（`stable` / `beta` / `canary`）、`min_host_version`、`release_notes` 与可选 CDN 镜像前缀 `mirror_base_url`。

### 6.2 确定性打包、`treeSha256` 与 Ed25519 签名规范

工具链入口为 `scripts/release-plugin-pack.py`，在宿主机解压前后提供三层纵深校验：

1. **解压前归档校验与 ZIP Central Directory 安全预检**：
   - 下载的 `.edgedeckext` 压缩包必须在解压前通过 `sha256` 校验。
   - 宿主严格扫描 ZIP Central Directory：禁止 `..` 路径穿越、禁止前导 `/` 或 `\`、禁止符号链接（`S_IFLNK`）及 FIFO/设备/Socket 节点、未压缩总大小 **`<= 10 MB`**、文件总数 **`<= 128`**。
2. **解压后确定性目录树哈希（`treeSha256`）**：
   - Rust（`rust-core/src/tree_hash.rs`）、Swift 与 Python（`scripts/release-plugin-pack.py`）三端算法逐字节一致：递归遍历插件根目录下所有普通文件，归一化为 POSIX `/` 相对路径并按原始 UTF-8 字节字典序排序；**仅跳过** `.DS_Store` 与 AppleDouble `._*` 文件（**严禁跳过** `.pyc`、`.pyo`、`__pycache__`、`.dylib` 或原生二进制，防止隐藏载荷绕过校验），依次送入单个 SHA-256 哈希器：
     ```text
     SHA256_Update( UTF8(relPath) || 0x00 || fileBytes || 0x00 )
     ```
3. **可选 Ed25519 官方验签**：
   - 配置仓库 Secret `EDGEDECK_REGISTRY_ED25519_KEY_PEM`（OpenSSL 3 生成的 PKCS#8 PEM 私钥）后，CI 自动对以下 **5 行无尾随换行符**的规范 UTF-8 载荷签名：
     ```text
     edgedeck-ext-v1\n<id>\n<version>\n<archive_sha256_lower>\n<tree_sha256_lower_or_empty>
     ```
   - 索引顶层公钥格式为 `ed25519:<base64-32B>`，条目签名格式为 `ed25519:<base64-64B>`。宿主校验证书通过后展示「官方已验签」标识；**所有新安装或原子升级（同卷暂存替换 + 失败自动回滚，保留 `ExtensionConfigs/<id>.json`）的插件一律撤销旧信任，进入 `Untrusted` / `PendingReTrust` 等待用户显式确认**。

### 6.3 自建第三方或企业内网 HTTPS 插件源

任何团队均可使用 `scripts/release-plugin-pack.py` 在 GitHub Pages、Cloudflare R2、S3 或企业内网 HTTPS 服务上托管完全兼容的 Registry Protocol v1 插件源：

```bash
# 1. 确定性打包 .edgedeckext 并输出元数据 meta.json（含 sha256 与 treeSha256）
python3 -B scripts/release-plugin-pack.py pack \
  --plugin-dir ./my-team-plugin \
  --output ./dist/my-team-plugin-1.0.0.edgedeckext \
  --platform any \
  --meta-out ./dist/meta.json

# 2. 增量更新注册表 index.json（按 item.id 升序确定性排列，支持最多 5 个 HTTPS 故障转移镜像）
python3 -B scripts/release-plugin-pack.py update-index \
  --index ./dist/index.json \
  --meta ./dist/meta.json \
  --download-url "https://plugins.example.com/releases/my-team-plugin-1.0.0.edgedeckext" \
  --mirror "https://cdn-backup.example.com/releases/my-team-plugin-1.0.0.edgedeckext" \
  --channel stable \
  --min-host-version "0.3.0" \
  --release-notes "Initial internal release" \
  --registry-id "com.example.internal" \
  --registry-name "Example Internal Registry"

# 3. 静态校验 index.json 完整性与协议安全约束
python3 -B scripts/release-plugin-pack.py validate-index ./dist/index.json
```

**第三方源硬性合规要求**：
- 所有索引 URL、`downloadURL`、`mirrors`、`artifacts[].url`、`homepage`、`repository` **必须强制使用 `https://`**（且远程源不得仅依赖宿主的离线内置字段 `bundledTemplateName`）。
- `index.json` 文件体积必须 **`<= 512 KB`（524,288 bytes）**，条目数 `<= 512`，响应 `Content-Type: application/json`。宿主设有 10 秒超时且**仅在用户手动操作时拉取（零后台轮询）**。

---

## 7. 开源贡献指南与延伸索引

### 7.1 Pull Request 门禁清单

在向 EdgeDeck 提交 Pull Request 前，请逐项核对以下门禁清单：

- [ ] **零编译警告与全量单测通过**：本地执行 `swift test -Xswiftc -warnings-as-errors` 全部通过，零新增警告。
- [ ] **开源门禁脚本全绿**：执行 `./scripts/verify-oss-gate.sh` 通过所有架构、安全与格式检查。
- [ ] **插件与皮肤静态严格校验**：新增或修改的插件、皮肤均通过 `./scripts/edgedeck-kit validate --strict <target>`（耗时 `< 65ms`），且 Python 插件测试在 `PYTHONDONTWRITEBYTECODE=1 python3 -B -m unittest` 下全部通过，目录内无 `__pycache__` 或 `.pyc` 残留。
- [ ] **严守 `MicroShell-RS` 资源与隐私红线**：未引入任何 TCC 权限请求（无辅助功能、无录屏、无静默扫描桌面/文稿/下载目录），未引入常驻后台轮询或常驻 WebKit 实例，关闭面板后静止内存保持在 `< 25 MB` SLO 内。
- [ ] **零 Shell 注入与严格 CSP**：所有子进程调用均采用精确可执行路径 + `argv` 数组；所有 Workbench HTML 均包含强制 `default-src 'none'` 严格 CSP 头；用户可变配置严格读写于 `ExtensionConfigs/<id>.json`。
- [ ] **Schema 与受管文档同步**：若修改了协议字段，已同步更新 `docs/schemas/*.schema.json` 并运行 `./scripts/edgedeck-kit sync-schemas` 验证兼容性。

### 7.2 延伸权威文档索引

- [AGENT-GUIDE.md](AGENT-GUIDE.md)：面向 AI Coding Agent 的免编译扩展、配置隔离与声明式皮肤极速契约指南。
- [PLUGIN-REGISTRY-PROTOCOL.md](PLUGIN-REGISTRY-PROTOCOL.md)：统一插件注册表协议 v1、单插件独立发布、`treeSha256` 与 Ed25519 验签规范。
- [ARCHITECTURE-AND-PRODUCT-STRATEGY.md](ARCHITECTURE-AND-PRODUCT-STRATEGY.md)：EdgeDeck 产品设计哲学、`MicroShell-RS` 架构演进与生态协同策略。
- [RELEASE-SIGNING-SETUP.md](RELEASE-SIGNING-SETUP.md)：macOS 应用发布打包、公证签名与插件注册表密钥配置指南。
- [USER-GUIDE.md](USER-GUIDE.md)：终端用户功能手册、快捷键说明、皮肤切换与安全信任审批使用指南。
