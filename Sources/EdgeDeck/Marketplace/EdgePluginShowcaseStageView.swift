import AppKit
import EdgeDeckCore
import SwiftUI

/// Pure-SwiftUI, zero-video, `0.0%` idle CPU interactive Swivora-style showcase stage.
/// Renders a rounded gradient backdrop with a flush-bezel `EdgeArchitecturalCurveShape` dark edge panel
/// and supports clicking to toggle between 2 live demonstration states for all 16 official plugins
/// (with a graceful fallback stage for remote community extensions).
@MainActor
public struct EdgePluginShowcaseStageView: View {
    public let item: EdgeMarketplaceItem
    public var installedRootURL: URL?
    public var logoFileName: String?
    public var stageHeight: CGFloat = 224

    @State private var isAlternateState: Bool = false
    @State private var isHovered: Bool = false

    public init(
        item: EdgeMarketplaceItem,
        installedRootURL: URL? = nil,
        logoFileName: String? = nil,
        stageHeight: CGFloat = 224
    ) {
        self.item = item
        self.installedRootURL = installedRootURL
        self.logoFileName = logoFileName
        self.stageHeight = stageHeight
    }

    private var previewSide: EdgeDockSide {
        item.showcase?.previewSide.lowercased() == "left" ? .left : .right
    }

    private var gradientColors: [Color] {
        let hexes = item.showcase?.gradientHexes ?? [0x2D4BFF, 0x6942F5, 0x9B4DFF]
        if hexes.isEmpty {
            return [Self.color(hex: 0x2D4BFF), Self.color(hex: 0x6942F5)]
        }
        return hexes.map(Self.color(hex:))
    }

    public var body: some View {
        let side = previewSide
        let curveShape = EdgeArchitecturalCurveShape(
            side: side,
            flareHeight: 17,
            flareReach: 13,
            outerCornerRadius: 16
        )
        let rimPath = EdgeArchitecturalRimPath(
            side: side,
            flareHeight: 17,
            flareReach: 13,
            outerCornerRadius: 16,
            insetAmount: 0.7
        )

        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                isAlternateState.toggle()
            }
        } label: {
            ZStack {
                LinearGradient(
                    colors: gradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RadialGradient(
                    colors: [
                        Color.white.opacity(isHovered ? 0.24 : 0.16),
                        Color.clear,
                    ],
                    center: side == .left ? .topLeading : .topTrailing,
                    startRadius: 10,
                    endRadius: 210
                )

                // Ambient desktop window silhouette on the opposite side of the docked wing
                HStack(spacing: 0) {
                    if side == .right {
                        ambientDesktopHintCard
                            .padding(.leading, 14)
                        Spacer(minLength: 8)
                    } else {
                        Spacer(minLength: 8)
                        ambientDesktopHintCard
                            .padding(.trailing, 14)
                    }
                }

                // Flush-to-bezel architectural obsidian edge panel
                HStack(spacing: 0) {
                    if side == .right {
                        Spacer(minLength: 28)
                    }

                    ZStack {
                        curveShape
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.035, green: 0.038, blue: 0.058).opacity(0.96),
                                        Color(red: 0.062, green: 0.066, blue: 0.098).opacity(0.97),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .shadow(
                                color: Color.black.opacity(0.38),
                                radius: 14,
                                x: side == .right ? -5 : 5,
                                y: 6
                            )

                        rimPath
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.32),
                                        Color.white.opacity(0.11),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )

                        wingPreviewBody
                            .padding(.top, 19)
                            .padding(.bottom, 19)
                            .padding(.leading, side == .left ? 11 : 13)
                            .padding(.trailing, side == .right ? 11 : 13)
                    }
                    .frame(width: 236)
                    .padding(.vertical, 8)

                    if side == .left {
                        Spacer(minLength: 28)
                    }
                }

                // Interactive state pill in the opposite bottom corner
                VStack {
                    Spacer()
                    HStack {
                        if side == .left {
                            Spacer()
                        }
                        HStack(spacing: 4.5) {
                            Image(systemName: "hand.tap.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text(isAlternateState ? "演示态 2/2 · 点击还原" : "点击体验交互 · 1/2")
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color.white.opacity(0.95))
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.black.opacity(0.36))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                        )
                        if side == .right {
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: stageHeight)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("点击卡片体验「\(item.name)」交互状态切换")
        .accessibilityIdentifier("edgedeck.marketplace.stage.\(item.id)")
    }

    private var ambientDesktopHintCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Circle().fill(Color.white.opacity(0.45)).frame(width: 5.5, height: 5.5)
                Circle().fill(Color.white.opacity(0.30)).frame(width: 5.5, height: 5.5)
                Circle().fill(Color.white.opacity(0.20)).frame(width: 5.5, height: 5.5)
                Spacer()
                Text(previewSide == .left ? "屏幕左缘" : "屏幕右缘")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.76))
            }
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.white.opacity(0.24))
                .frame(width: 72, height: 6)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.white.opacity(0.15))
                .frame(width: 96, height: 6)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.white.opacity(0.12))
                .frame(width: 58, height: 6)
        }
        .padding(10)
        .frame(width: 118)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.white.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
        .offset(y: -14)
    }

    // MARK: - Inside Curved Edge Panel Content

    private var wingPreviewBody: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                EdgeExtensionLogoView(
                    extensionID: item.id,
                    bundledTemplateName: item.bundledTemplateName,
                    rootURL: installedRootURL,
                    logoFileName: logoFileName,
                    fallbackSymbol: item.icon,
                    accentColor: Color(red: 0.45, green: 0.65, blue: 1.0),
                    size: 18,
                    framed: false
                )

                Text(item.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.96))
                    .lineLimit(1)

                Spacer(minLength: 2)

                Text(statusChipText)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(statusChipColor)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(statusChipColor.opacity(0.18))
                    )
            }

            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.75)

            pluginSpecificDemoCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var statusChipText: String {
        switch item.id {
        case "system-controls":
            return isAlternateState ? "常亮 60m" : "就绪"
        case "clipboard-history":
            return isAlternateState ? "已置顶 2" : "12 条记录"
        case "mac-task-manager":
            return isAlternateState ? "已释放" : "1 项预警"
        case "mac-spaces-windows":
            return isAlternateState ? "已聚焦" : "桌面 2"
        case "mac-activity-heatmap":
            return isAlternateState ? "周四明细" : "连续 6 天"
        case "agent-sessions-radar":
            return isAlternateState ? "剩余口径" : "4 会话活跃"
        default:
            return isAlternateState ? "已响应" : "实时"
        }
    }

    private var statusChipColor: Color {
        if item.id == "mac-task-manager" && !isAlternateState {
            return Color(red: 0.98, green: 0.72, blue: 0.24)
        }
        return Color(red: 0.24, green: 0.86, blue: 0.58)
    }

    @ViewBuilder
    private var pluginSpecificDemoCanvas: some View {
        switch item.id {
        case "system-controls":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "cup.and.saucer.fill",
                    title: "防休眠守护",
                    trailing: isAlternateState ? "已开启 · 60m" : "未开启",
                    accent: isAlternateState ? Color(red: 0.24, green: 0.86, blue: 0.58) : Color.white.opacity(0.55)
                )
                stageRow(
                    icon: "eye.fill",
                    title: "访达隐藏文件",
                    trailing: isAlternateState ? "显示中" : "默认隐藏",
                    accent: isAlternateState ? Color(red: 0.38, green: 0.68, blue: 1.0) : Color.white.opacity(0.55)
                )
                stageRow(
                    icon: "network",
                    title: "系统网络代理",
                    trailing: "127.0.0.1:7890",
                    accent: Color(red: 0.38, green: 0.68, blue: 1.0)
                )
            }

        case "clipboard-history":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: isAlternateState ? "pin.fill" : "link",
                    title: "https://swivora.app",
                    trailing: isAlternateState ? "已置顶 · 已复制" : "刚刚",
                    accent: isAlternateState ? Color(red: 0.24, green: 0.86, blue: 0.58) : Color(red: 0.65, green: 0.55, blue: 1.0)
                )
                stageRow(
                    icon: "terminal",
                    title: "cargo test --release",
                    trailing: "置顶",
                    accent: Color(red: 0.65, green: 0.55, blue: 1.0)
                )
                stageRow(
                    icon: "lock.shield",
                    title: "密码管理器口令",
                    trailing: "已自动跳过",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
            }

        case "mac-task-manager":
            VStack(alignment: .leading, spacing: 5) {
                stageMetricStrip(
                    leftLabel: "应用聚合",
                    leftValue: isAlternateState ? "6.1 GB" : "8.4 GB",
                    rightLabel: "EdgeDeck",
                    rightValue: "18 MB"
                )
                stageRow(
                    icon: "exclamationmark.triangle.fill",
                    title: isAlternateState ? "浏览器渲染组（已回收）" : "浏览器渲染组",
                    trailing: isAlternateState ? "1.1 GB" : "3.4 GB · 超红线",
                    accent: isAlternateState ? Color(red: 0.24, green: 0.86, blue: 0.58) : Color(red: 0.98, green: 0.45, blue: 0.45)
                )
                stageRow(
                    icon: "hammer.fill",
                    title: "Xcode / Swift 语言服务",
                    trailing: "1.6 GB",
                    accent: Color.white.opacity(0.68)
                )
            }

        case "mac-spaces-windows":
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    miniPill("空间 1 · 编码", active: !isAlternateState)
                    miniPill("空间 2 · 文档", active: isAlternateState)
                    miniPill("调度中心", active: false)
                }
                stageRow(
                    icon: "macwindow",
                    title: isAlternateState ? "Claude · 架构评审" : "Cursor · EdgeDeck",
                    trailing: "当前置前",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
                stageRow(
                    icon: "rectangle.on.rectangle",
                    title: isAlternateState ? "Safari · 设计文档" : "Terminal · 测试输出",
                    trailing: "单击切换",
                    accent: Color(red: 0.45, green: 0.68, blue: 1.0)
                )
            }

        case "mac-activity-heatmap":
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 3.5) {
                    ForEach(0..<8, id: \.self) { col in
                        VStack(spacing: 3.5) {
                            ForEach(0..<3, id: \.self) { row in
                                let level = (col * 3 + row + (isAlternateState ? 2 : 0)) % 4
                                let selected = isAlternateState && col == 6 && row == 1
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(heatmapCellColor(level: level))
                                    .frame(width: 14, height: 11)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                            .strokeBorder(selected ? Color.white : Color.clear, lineWidth: 1)
                                    )
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                if isAlternateState {
                    stageRow(
                        icon: "clock.fill",
                        title: "周四 6h 42m · Cursor 3h 50m",
                        trailing: "Claude 1h 45m",
                        accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                    )
                } else {
                    stageRow(
                        icon: "flame.fill",
                        title: "今日专注 5h 18m",
                        trailing: "点方块看明细",
                        accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                    )
                }
            }

        case "botstudio-bridge":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "sparkles",
                    title: "产品需求评审官 Bot",
                    trailing: isAlternateState ? "已钉入左栏" : "在线 · 唤起",
                    accent: Color(red: 0.68, green: 0.52, blue: 1.0)
                )
                stageRow(
                    icon: "doc.text.fill",
                    title: "双语周报整理助手",
                    trailing: "一键对话",
                    accent: Color(red: 0.38, green: 0.72, blue: 1.0)
                )
                stageRow(
                    icon: "shield.checkered",
                    title: "零权限只读发现",
                    trailing: "防递归保护",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
            }

        case "github-repo-radar":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "checkmark.circle.fill",
                    title: "Harzva/EdgeDeck",
                    trailing: isAlternateState ? "2 PR 待审" : "main · 已桥接",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
                stageRow(
                    icon: "arrow.triangle.branch",
                    title: "Harzva/bot-studio",
                    trailing: isAlternateState ? "领先 1 提交" : "3 未提交",
                    accent: Color(red: 0.98, green: 0.72, blue: 0.24)
                )
                stageRow(
                    icon: "icloud.and.arrow.down",
                    title: "team/design-tokens",
                    trailing: "仅线上 · 可克隆",
                    accent: Color(red: 0.45, green: 0.68, blue: 1.0)
                )
            }

        case "project-discovery":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "folder.fill",
                    title: "EdgeDeck · 3 智能体协作",
                    trailing: isAlternateState ? "打开工作台" : "Git · main",
                    accent: Color(red: 0.22, green: 0.82, blue: 0.92)
                )
                HStack(spacing: 4) {
                    miniPill("Claude", active: true)
                    miniPill("Codex", active: true)
                    miniPill("AGY", active: false)
                    miniPill("工作台 HTML", active: isAlternateState)
                }
                stageRow(
                    icon: "terminal.fill",
                    title: "WatchPaw · 2 智能体协作",
                    trailing: "访达 / 终端",
                    accent: Color.white.opacity(0.72)
                )
            }

        case "html-workbench-radar":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "globe",
                    title: "评测总览 · index.html",
                    trailing: isAlternateState ? "已在左侧展开" : "一键钉入",
                    accent: Color(red: 0.22, green: 0.84, blue: 0.78)
                )
                stageRow(
                    icon: "chart.bar.doc.horizontal",
                    title: "模型延迟对比看板.html",
                    trailing: "docs/",
                    accent: Color(red: 0.45, green: 0.68, blue: 1.0)
                )
                stageRow(
                    icon: "magnifyingglass",
                    title: "关键字：workbench, report",
                    trailing: "毫秒级索引",
                    accent: Color.white.opacity(0.65)
                )
            }

        case "colab-gpu-monitor":
            VStack(alignment: .leading, spacing: 5) {
                stageMetricStrip(
                    leftLabel: "活跃运行时",
                    leftValue: isAlternateState ? "0 台（已关）" : "1 台 · A100",
                    rightLabel: "累计时长",
                    rightValue: "2h 14m"
                )
                stageRow(
                    icon: isAlternateState ? "checkmark.seal.fill" : "bolt.fill",
                    title: isAlternateState ? "全部云端会话已安全断开" : "finetune-qwen-v4.ipynb",
                    trailing: isAlternateState ? "零残留" : "一键停止",
                    accent: isAlternateState ? Color(red: 0.24, green: 0.86, blue: 0.58) : Color(red: 0.98, green: 0.65, blue: 0.22)
                )
            }

        case "gpu-servers":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "server.rack",
                    title: "gpu-node-01 · 4×4090",
                    trailing: isAlternateState ? "SSH 已就绪" : "显存 18/96G · 52℃",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
                stageRow(
                    icon: "flame.fill",
                    title: "train-box-02 · 8×A100",
                    trailing: "显存 612/640G · 76℃",
                    accent: Color(red: 0.98, green: 0.65, blue: 0.22)
                )
                stageRow(
                    icon: "terminal",
                    title: "单击空闲节点直开 SSH",
                    trailing: "并行探测",
                    accent: Color(red: 0.55, green: 0.68, blue: 1.0)
                )
            }

        case "taskline-bridge":
            VStack(alignment: .leading, spacing: 5) {
                stageMetricStrip(
                    leftLabel: "待处理",
                    leftValue: isAlternateState ? "6 项（+1）" : "5 项",
                    rightLabel: "进行中",
                    rightValue: "2 项"
                )
                stageRow(
                    icon: "checkmark.circle",
                    title: isAlternateState ? "新增：核对发布清单（已脱敏）" : "整理本周版本更新日志",
                    trailing: isAlternateState ? "刚刚挂入" : "执行中",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
                stageRow(
                    icon: "arrow.up.right.square",
                    title: "打开 Taskline 完整编排台",
                    trailing: "一键接力",
                    accent: Color(red: 0.45, green: 0.68, blue: 1.0)
                )
            }

        case "agent-sessions-radar":
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    miniQuotaRing(name: "Claude", pct: isAlternateState ? "62%" : "38%", color: Color(red: 0.95, green: 0.55, blue: 0.28))
                    miniQuotaRing(name: "Codex", pct: isAlternateState ? "79%" : "21%", color: Color(red: 0.24, green: 0.86, blue: 0.58))
                    miniQuotaRing(name: "AGY", pct: isAlternateState ? "86%" : "14%", color: Color(red: 0.45, green: 0.68, blue: 1.0))
                }
                stageRow(
                    icon: "app.badge.fill",
                    title: isAlternateState ? "5h 窗口 2h 15m 后重置" : "已向左侧图标推送 4 枚活跃角标",
                    trailing: isAlternateState ? "剩余口径" : "已用口径",
                    accent: Color(red: 0.78, green: 0.52, blue: 1.0)
                )
            }

        case "proxy-rules-radar":
            VStack(alignment: .leading, spacing: 5) {
                stageMetricStrip(
                    leftLabel: "Mihomo 内核",
                    leftValue: "在线 · 规则",
                    rightLabel: "活跃连接",
                    rightValue: isAlternateState ? "24 条" : "18 条"
                )
                stageRow(
                    icon: "arrow.triangle.swap",
                    title: "api.anthropic.com → AI 专线",
                    trailing: "0ms 命中",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
                stageRow(
                    icon: "shield.lefthalf.filled",
                    title: "内网与本地服务 → DIRECT",
                    trailing: isAlternateState ? "打开客户端" : "142 条规则",
                    accent: Color(red: 0.38, green: 0.78, blue: 0.96)
                )
            }

        case "context-press":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "wand.and.stars",
                    title: "实战复盘：边缘拖拽防重粘贴",
                    trailing: "素材分 92",
                    accent: Color(red: 0.98, green: 0.52, blue: 0.66)
                )
                stageRow(
                    icon: "doc.richtext",
                    title: isAlternateState ? "已生成公众号 + 小红书双草稿" : "StoryPack 路径与凭据已脱敏",
                    trailing: isAlternateState ? "可复制" : "零泄漏",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
            }

        case "hello-widget":
            VStack(alignment: .leading, spacing: 5) {
                stageRow(
                    icon: "hand.wave.fill",
                    title: isAlternateState ? "你好！动作响应耗时 9ms" : "40 行 Python 免编译模板",
                    trailing: isAlternateState ? "已刷新" : "点击打招呼",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
                stageRow(
                    icon: "sparkles",
                    title: "保存脚本即刻热加载上屏",
                    trailing: "Agent 可续写",
                    accent: Color(red: 0.68, green: 0.55, blue: 1.0)
                )
            }

        default:
            VStack(alignment: .leading, spacing: 5) {
                Text(item.subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineLimit(2)
                stageRow(
                    icon: "checkmark.shield",
                    title: "SHA-256 目录树完整性保护",
                    trailing: isAlternateState ? "参数已隔离" : "免编译热载",
                    accent: Color(red: 0.24, green: 0.86, blue: 0.58)
                )
            }
        }
    }

    private func stageRow(
        icon: String,
        title: String,
        trailing: String,
        accent: Color
    ) -> some View {
        HStack(spacing: 5.5) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 12)

            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.90))
                .lineLimit(1)

            Spacer(minLength: 3)

            Text(trailing)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(0.065))
        )
    }

    private func stageMetricStrip(
        leftLabel: String,
        leftValue: String,
        rightLabel: String,
        rightValue: String
    ) -> some View {
        HStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 1) {
                Text(leftLabel)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(leftValue)
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.95))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))

            VStack(alignment: .leading, spacing: 1) {
                Text(rightLabel)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(rightValue)
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.24, green: 0.86, blue: 0.58))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))
        }
    }

    private func miniPill(_ text: String, active: Bool) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(active ? Color.black : Color.white.opacity(0.82))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                Capsule(style: .continuous)
                    .fill(active ? Color.white.opacity(0.94) : Color.white.opacity(0.10))
            )
            .lineLimit(1)
    }

    private func miniQuotaRing(name: String, pct: String, color: Color) -> some View {
        VStack(spacing: 2.5) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.12), lineWidth: 3)
                    .frame(width: 34, height: 34)
                Circle()
                    .trim(from: 0, to: isAlternateState ? 0.74 : 0.36)
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 34, height: 34)
                Text(pct)
                    .font(.system(size: 8, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.95))
            }
            Text(name)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.72))
        }
        .frame(maxWidth: .infinity)
    }

    private func heatmapCellColor(level: Int) -> Color {
        switch level {
        case 0: return Color.white.opacity(0.10)
        case 1: return Color(red: 0.16, green: 0.52, blue: 0.38)
        case 2: return Color(red: 0.18, green: 0.72, blue: 0.50)
        default: return Color(red: 0.30, green: 0.92, blue: 0.64)
        }
    }

    private static func color(hex: UInt32) -> Color {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
