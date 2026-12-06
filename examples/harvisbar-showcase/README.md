# HarvisBar (`哈维 SPA`) — EdgeDeck 高阶工程展厅与个人迁移指南

> **边界声明**：`HarvisBar` 是开发者个人使用的重度 macOS 效率驾驶舱，属于 **Layer 3 个人定制展厅 / 扩展包**，**不是** EdgeDeck 的默认核心。EdgeDeck 仓库与二进制自身不包含任何个人服务器、账号或私有工作流硬编码。

---

## 为什么把 HarvisBar 定位为 Showcase？

在 EdgeDeck 独立立项之前，免编译扩展槽位协议、SHA-256 指纹信任与双态面板工作流已在个人应用 `HarvisBar.app`（v0.48.0）中经历了高强度日常实战验证：

- **19 个已落地的免编译扩展**（位于个人机 `~/Library/Application Support/HarvisBar/Extensions/`）：
  - **跨智能体与开发效率**：`agent-quotas`（Magpie 全量 + 原生 Kimi Code + WorkBuddy 额度总览）、`quick-access`（常用本地服务与一键登录）、`devspace-roots`（Allowed Roots 快速导入）。
  - **系统健康与运维**：`mac-health-doctor`（按需零后台本机健康体检与安全清理）、`cloud-dashboard`（云主机双通道监控）、`gpu-cluster-ssh`（GPU 服务器状态）、`mesh-port-hub`（异地组网与端口总控）。
  - **内容与工程素材工作台**：`wemediabot`（多平台发布队列与核验）、以及 11 个 `project-media-*` 项目成片与图片检索画廊。
- **HarvisBar 专属原生子系统**（保留在 HarvisBar 独立工程内，绝不迁入 EdgeDeck Core）：
  - 多账号 `CodexAgentManaged` / `GeminiHomes` 隔离调度；
  - `PerAppProxy` 按应用代理分流、`HarvisDshRuntimeCatalogWindow` 与独立 macOS Space 快捷方式绑定。

---

## 协议平滑兼容：个人扩展如何在 EdgeDeck 中零改动运行？

尽管 EdgeDeck 彻底剥离了所有个人硬编码，但保留了面向本地免编译扩展的**双向兼容协议**：

| 协议层 | EdgeDeck 标准命名 | HarvisBar 兼容别名 | 兼容性说明 |
| :--- | :--- | :--- | :--- |
| **清单与卡片快照** | `EdgeExtensionManifest` / `EdgeExtensionCardSnapshot` | `HarvisExtensionManifest` / `HarvisExtensionCardSnapshot` | JSON 字段完全一致（`badge`/`tone`/`summary`/`metrics`/`items`/`updatedAt`） |
| **脚本环境变量** | `EDGEDECK_EXT_ID` / `_DIR` / `_ACTION` / `_PARAMS_JSON` | `HARVIS_EXT_ID` / `_DIR` / `_ACTION` / `_PARAMS_JSON` | 执行器同时注入两套环境变量 |
| **工作台 JS 桥接** | `window.edgedeck.invoke(action, params)` | `window.harvis.invoke(action, params)` | 仅在扩展工作台 `WKWebView` 暴露，普通固定网页工作台严格零注入 |
| **安全边界** | 独立信任库 `~/Library/Application Support/EdgeDeck/extensions-trust.json` | 不共享 HarvisBar 信任状态 | 任何复制进 EdgeDeck 的扩展都须在原生 UI 中重新核验 SHA-256 指纹 |

---

## 一键个人同步脚本（不触碰原 HarvisBar，不绕过信任）

仓库提供了纯标准库脚本 [`scripts/sync-harvisbar-extensions.py`](../../scripts/sync-harvisbar-extensions.py)，可将官方通用扩展与本机已有的兼容 HarvisBar 扩展安全复制到 `~/Library/Application Support/EdgeDeck/Extensions/`：

```bash
# 1. 查看可导入的官方扩展与本机 HarvisBar 扩展清单
python3 scripts/sync-harvisbar-extensions.py --list

# 2. 先做只读预演（不写入磁盘）
python3 scripts/sync-harvisbar-extensions.py --sync-recommended --configure-local-gpu-servers --dry-run

# 3. 一键暂存推荐套件（含官方 colab-gpu-monitor / gpu-servers / taskline-bridge
#    与本机已有的 agent-quotas / mesh-port-hub / mac-health-doctor），
#    并基于你本机 ~/.ssh/config 自动生成私有 config/servers.json（仅写入 Application Support）
python3 scripts/sync-harvisbar-extensions.py --sync-recommended --configure-local-gpu-servers

# 4. 或仅按 ID 同步单个/多个指定扩展
python3 scripts/sync-harvisbar-extensions.py --sync mac-health-doctor agent-quotas
```

### 安全与边界守则

1. **绝不修改 HarvisBar**：脚本对 `~/Applications/HarvisBar.app` 与 `~/Library/Application Support/HarvisBar/` 全程只读。
2. **绝不伪造或绕过信任库**：脚本不会读写 `~/Library/Application Support/EdgeDeck/extensions-trust.json`。同步完成后，请打开 EdgeDeck 右侧甲板，逐一核对 SHA-256 指纹并点击**「信任并启用」**。
3. **自动阻断越界软链与运行缓存**：复制时自动跳过 `cache/`、`__pycache__/`、`.DS_Store` 与运行日志，并拒绝任何指向扩展根目录之外的符号链接。
4. **私有主机绝不入库**：`--configure-local-gpu-servers` 仅将生成的 `servers.json`（权限 `0600`）写入 `~/Library/Application Support/EdgeDeck/Extensions/gpu-servers/config/servers.json`，并主动拒绝向 git 仓库内写入任何个人主机清单。

---

## 给新用户的启发

HarvisBar 证明了：**把壳层（EdgeDeck）保持极简通用，把个性与重度能力全部下沉到免编译扩展层与左侧固定工作台**，才能同时兼得：
1. 新用户开箱即用的清爽、安全与克制；
2. 极客与 AI 用户无限扩展的天花板（而且完全无需维护自己的 Swift 分支）。
