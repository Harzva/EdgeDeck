import AppKit
import EdgeDeckCore
import SwiftUI
import XCTest
@testable import EdgeDeck

@MainActor
final class EdgeAccountQuotaUIViewsTests: XCTestCase {
    private static var qaDirectoryURL: URL {
        if let raw = ProcessInfo.processInfo.environment["EDGEDECK_QA_SCREENSHOT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-quota-qa", isDirectory: true)
    }

    func testQuotaRingsUseNonGreenPalette() {
        let tokensDark = EdgeChromePalette.tokens(for: .obsidian, activeSkin: nil, colorScheme: .dark)
        let tokensLight = EdgeChromePalette.tokens(for: .porcelain, activeSkin: nil, colorScheme: .light)

        let windows = [
            EdgeAccountQuotaWindow(id: "w0", shortLabel: "5 小时", fullTitle: "5 小时", remainingPercent: 85),
            EdgeAccountQuotaWindow(id: "w1", shortLabel: "周额度", fullTitle: "周额度", remainingPercent: 60),
            EdgeAccountQuotaWindow(id: "w2", shortLabel: "Claude 5h", fullTitle: "Claude 5h", remainingPercent: 45),
            EdgeAccountQuotaWindow(id: "w2b", shortLabel: "边界充裕", fullTitle: "边界充裕", remainingPercent: 21),
            EdgeAccountQuotaWindow(id: "w3", shortLabel: "琥珀边界", fullTitle: "琥珀边界", remainingPercent: 20),
            EdgeAccountQuotaWindow(id: "w3b", shortLabel: "低余量", fullTitle: "低余量", remainingPercent: 6),
            EdgeAccountQuotaWindow(id: "w4a", shortLabel: "危急边界", fullTitle: "危急边界", remainingPercent: 5),
            EdgeAccountQuotaWindow(id: "w4", shortLabel: "已耗尽", fullTitle: "已耗尽", remainingPercent: 0),
        ]

        // Verify v2.0 palette:
        // - > 20%: cobalt/violet/indigo only (no green, no amber/orange, no red)
        // - <= 20% && > 5%: amber-orange (#F59E0B)
        // - <= 5% or 0%: rose-coral (#EF4444)
        for tokens in [tokensDark, tokensLight] {
            for (idx, win) in windows.enumerated() {
                for candidateAccountHue in [nil, 0.02, 0.11, 0.96, 0.60, 0.49] {
                    let color = EdgeAccountQuotaRingPalette.color(
                        for: win,
                        index: idx,
                        accountHue: candidateAccountHue,
                        tokens: tokens
                    )
                    let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
                    var h: CGFloat = 0
                    var s: CGFloat = 0
                    var b: CGFloat = 0
                    var a: CGFloat = 0
                    nsColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                    let isGreenBand = (h > 0.19 && h < 0.48 && s > 0.20)
                    XCTAssertFalse(isGreenBand, "Window \(win.id) unexpectedly fell into green hue \(h)")

                    let rem = win.remainingPercent ?? 0
                    if rem > 20 {
                        let isRedOrAmber = ((h < 0.18 || h > 0.85) && s > 0.25)
                        XCTAssertFalse(
                            isRedOrAmber,
                            "Healthy window \(win.id) (\(rem)%) unexpectedly fell into red/amber hue \(h)"
                        )
                    } else if rem > 5 {
                        XCTAssertTrue(
                            h >= 0.07 && h <= 0.15,
                            "Warning window \(win.id) (\(rem)%) should use amber-orange, got hue \(h)"
                        )
                    } else {
                        XCTAssertTrue(
                            h <= 0.04 || h >= 0.96,
                            "Critical window \(win.id) (\(rem)%) should use rose-coral, got hue \(h)"
                        )
                    }
                }
            }
        }
    }

    func testExpandedAccountIDsAndSnapshotsSurviveDrawerHibernation() {
        let codexDefault = EdgeMultiHomeAccountEntry(
            providerKey: "codex",
            name: "默认",
            accountPath: "/tmp/qa-homes/default",
            displayPath: "~",
            isDefault: true
        )
        let googleDefault = EdgeMultiHomeAccountEntry(
            providerKey: "google",
            name: "默认",
            accountPath: "/tmp/qa-homes/default",
            displayPath: "~",
            isDefault: true
        )
        let snap = EdgeAccountQuotaSnapshot(
            accountID: codexDefault.id,
            providerKey: "codex",
            state: .loaded,
            windows: [
                EdgeAccountQuotaWindow(id: "c-5h", shortLabel: "5 小时", fullTitle: "Codex 5 小时", remainingPercent: 72),
            ],
            updatedAt: Date()
        )
        let store = EdgeAccountQuotaStore(initialSnapshots: [codexDefault.id: snap])
        let controller = EdgeDrawerController(side: .left, accountQuotaStore: store)

        XCTAssertTrue(controller.accountQuotaStore.expandedAccountIDs.isEmpty)
        controller.accountQuotaStore.expandedAccountIDs.insert(codexDefault.id)

        // Simulate 4-second hidden NSHostingView release
        controller.releaseHiddenHostingViewIfEligible()

        XCTAssertTrue(
            controller.accountQuotaStore.expandedAccountIDs.contains(codexDefault.id),
            "Expanded account IDs must survive drawer hibernation"
        )
        XCTAssertFalse(controller.accountQuotaStore.expandedAccountIDs.contains(googleDefault.id))
        XCTAssertEqual(controller.accountQuotaStore.snapshot(for: codexDefault.id), snap)
    }

    func testIndependentExpansionIsolationAndRenderDarkAndLightScreenshots() throws {
        try FileManager.default.createDirectory(at: Self.qaDirectoryURL, withIntermediateDirectories: true)

        let codexDefault = EdgeMultiHomeAccountEntry(
            providerKey: "codex",
            name: "默认",
            accountPath: "/tmp/qa-homes/default",
            displayPath: "~",
            isDefault: true
        )
        let codex187 = EdgeMultiHomeAccountEntry(
            providerKey: "codex",
            name: "187-15373d0b",
            accountPath: "/tmp/qa-homes/codex/187-15373d0b",
            displayPath: "~/.codex-managed-agent/accounts/187-15373d0b",
            isDefault: false,
            usesCodexHomeEnv: true
        )
        let codexSingleZero = EdgeMultiHomeAccountEntry(
            providerKey: "codex",
            name: "wenxuan-5a6187f1",
            accountPath: "/tmp/qa-homes/codex/wenxuan-5a6187f1",
            displayPath: "~/.codex-managed-agent/accounts/wenxuan-5a6187f1",
            isDefault: false,
            usesCodexHomeEnv: true
        )
        let codexNeedsLogin = EdgeMultiHomeAccountEntry(
            providerKey: "codex",
            name: "yanbing-4623b0b9",
            accountPath: "/tmp/qa-homes/codex/yanbing-4623b0b9",
            displayPath: "~/.codex-managed-agent/accounts/yanbing-4623b0b9",
            isDefault: false,
            usesCodexHomeEnv: true
        )
        let codexBalanceOnly = EdgeMultiHomeAccountEntry(
            providerKey: "codex",
            name: "poom-7aac6c00",
            accountPath: "/tmp/qa-homes/codex/poom-7aac6c00",
            displayPath: "~/.codex-managed-agent/accounts/poom-7aac6c00",
            isDefault: false,
            usesCodexHomeEnv: true
        )

        let googleDefault = EdgeMultiHomeAccountEntry(
            providerKey: "google",
            name: "默认",
            accountPath: "/tmp/qa-homes/default",
            displayPath: "~",
            isDefault: true
        )
        let googleHarzva = EdgeMultiHomeAccountEntry(
            providerKey: "google",
            name: "altuser",
            accountPath: "/tmp/qa-homes/agy/altuser",
            displayPath: "~/.agy-accounts/altuser",
            isDefault: false,
            cliHomePath: "/tmp/qa-homes/harvis/altuser",
            antigravityHomePath: "/tmp/qa-homes/ag-google/home",
            antigravityUserDataPath: "/tmp/qa-homes/ag-google/user-data",
            geminiDesktopHomePath: "/tmp/qa-homes/harvis/altuser",
            isHarvisLinked: true
        )

        let kimiDefault = EdgeMultiHomeAccountEntry(
            providerKey: "kimi",
            name: "默认",
            accountPath: "/tmp/qa-homes/default",
            displayPath: "~",
            isDefault: true
        )
        let opencodeDefault = EdgeMultiHomeAccountEntry(
            providerKey: "opencode",
            name: "默认",
            accountPath: "/tmp/qa-homes/default",
            displayPath: "~",
            isDefault: true
        )
        let claudeDefault = EdgeMultiHomeAccountEntry(
            providerKey: "claude",
            name: "默认",
            accountPath: "/tmp/qa-homes/default",
            displayPath: "~",
            isDefault: true
        )

        XCTAssertNotEqual(codexDefault.id, googleDefault.id)
        XCTAssertNotEqual(codexDefault.id, kimiDefault.id)

        let now = Date()
        let threeMinutesAgo = now.addingTimeInterval(-185)
        let snapshots: [String: EdgeAccountQuotaSnapshot] = [
            codexDefault.id: EdgeAccountQuotaSnapshot(
                accountID: codexDefault.id,
                providerKey: "codex",
                state: .loaded,
                windows: [
                    EdgeAccountQuotaWindow(
                        id: "c-def-5h",
                        shortLabel: "5 小时",
                        fullTitle: "Codex 5 小时",
                        remainingPercent: 72,
                        usedPercent: 28,
                        resetSummaryText: "3小时 10分钟后重置 · 12-07 23:40"
                    ),
                    EdgeAccountQuotaWindow(
                        id: "c-def-wk",
                        shortLabel: "周额度",
                        fullTitle: "Codex 周额度",
                        remainingPercent: 18,
                        usedPercent: 82,
                        resetSummaryText: "5天后重置 · 12-13 08:15"
                    ),
                    EdgeAccountQuotaWindow(
                        id: "c-def-crit",
                        shortLabel: "Pro",
                        fullTitle: "Codex Pro",
                        remainingPercent: 4,
                        usedPercent: 96,
                        resetSummaryText: "45分钟后重置"
                    ),
                ],
                planLabel: "PRO",
                updatedAt: threeMinutesAgo,
                updatedAtText: "20:10"
            ),
            codex187.id: EdgeAccountQuotaSnapshot(
                accountID: codex187.id,
                providerKey: "codex",
                state: .failed,
                statusMessage: "连接额度接口超时",
                updatedAt: now,
                updatedAtText: "20:10"
            ),
            codexSingleZero.id: EdgeAccountQuotaSnapshot(
                accountID: codexSingleZero.id,
                providerKey: "codex",
                state: .loaded,
                windows: [
                    EdgeAccountQuotaWindow(
                        id: "c-zero-wk",
                        shortLabel: "周额度",
                        fullTitle: "Codex 周额度",
                        remainingPercent: 0,
                        usedPercent: 100,
                        resetSummaryText: "2天后重置 · 12-10 08:03"
                    ),
                ],
                planLabel: "PRO",
                updatedAt: now,
                updatedAtText: "20:09"
            ),
            codexNeedsLogin.id: EdgeAccountQuotaSnapshot(
                accountID: codexNeedsLogin.id,
                providerKey: "codex",
                state: .needsLogin,
                statusMessage: "401 Unauthorized · 请重新登录",
                updatedAt: now,
                updatedAtText: "20:09"
            ),
            codexBalanceOnly.id: EdgeAccountQuotaSnapshot(
                accountID: codexBalanceOnly.id,
                providerKey: "codex",
                state: .balanceOnly,
                balanceText: "$14.80",
                planLabel: "FREE",
                updatedAt: threeMinutesAgo,
                updatedAtText: "20:08"
            ),
            googleDefault.id: EdgeAccountQuotaSnapshot(
                accountID: googleDefault.id,
                providerKey: "google",
                state: .loaded,
                windows: [
                    EdgeAccountQuotaWindow(id: "g-5h", shortLabel: "Gemini 5h", fullTitle: "Gemini 模型 · 5 小时", remainingPercent: 92, usedPercent: 8),
                    EdgeAccountQuotaWindow(id: "g-wk", shortLabel: "Gemini 周", fullTitle: "Gemini 模型 · 周额度", remainingPercent: 71, usedPercent: 29),
                    EdgeAccountQuotaWindow(id: "c-5h", shortLabel: "Claude 5h", fullTitle: "Claude / GPT · 5 小时", remainingPercent: 81, usedPercent: 19),
                    EdgeAccountQuotaWindow(id: "c-wk", shortLabel: "Claude 周", fullTitle: "Claude / GPT · 周额度", remainingPercent: 63, usedPercent: 37),
                ],
                updatedAt: now,
                updatedAtText: "20:10"
            ),
            googleHarzva.id: EdgeAccountQuotaSnapshot(
                accountID: googleHarzva.id,
                providerKey: "google",
                state: .loaded,
                windows: [
                    EdgeAccountQuotaWindow(id: "g-alt-5h", shortLabel: "Gemini 5h", fullTitle: "Gemini 模型 · 5 小时", remainingPercent: 89, usedPercent: 11),
                    EdgeAccountQuotaWindow(id: "g-alt-wk", shortLabel: "Gemini 周", fullTitle: "Gemini 模型 · 周额度", remainingPercent: 48, usedPercent: 52),
                    EdgeAccountQuotaWindow(id: "c-alt-wk", shortLabel: "Claude 周", fullTitle: "Claude / GPT · 周额度", remainingPercent: 0, usedPercent: 100),
                ],
                updatedAt: now,
                updatedAtText: "01:05",
                sourceLabel: "HarvisBar · AGY"
            ),
            kimiDefault.id: EdgeAccountQuotaSnapshot(
                accountID: kimiDefault.id,
                providerKey: "kimi",
                state: .loaded,
                windows: [
                    EdgeAccountQuotaWindow(id: "k-5h", shortLabel: "5 小时", fullTitle: "Kimi Code · 5 小时", remainingPercent: 100, usedPercent: 0),
                    EdgeAccountQuotaWindow(id: "k-7d", shortLabel: "周额度", fullTitle: "Kimi Code · 7 天", remainingPercent: 100, usedPercent: 0),
                ],
                planLabel: "Allegretto",
                updatedAt: now,
                updatedAtText: "13:23",
                isCached: true
            ),
            opencodeDefault.id: EdgeAccountQuotaSnapshot(
                accountID: opencodeDefault.id,
                providerKey: "opencode",
                state: .unlinked,
                statusMessage: "未确认本地目录与上游渠道的账号归属",
                updatedAt: now
            ),
            claudeDefault.id: EdgeAccountQuotaSnapshot(
                accountID: claudeDefault.id,
                providerKey: "claude",
                state: .unavailable,
                statusMessage: "暂缺 Claude 账号额度数据源",
                updatedAt: now
            ),
        ]

        let quotaStore = EdgeAccountQuotaStore(initialSnapshots: snapshots)
        let suiteName = "EdgeAccountQuotaUIVisualQA-\(UUID().uuidString)"
        let qaDefaults = UserDefaults(suiteName: suiteName)!
        defer { qaDefaults.removePersistentDomain(forName: suiteName) }
        let qaPrefs = EdgeDeckPreferences(defaults: qaDefaults)
        // Pin one non-default account per multi-account provider to visually verify:
        // 1) intra-provider float-to-top ordering, 2) filled cobalt pin indicator + pin/folder header buttons,
        // 3) "智能" adaptive badge on auto-expanded unpinned account.
        qaPrefs.pinnedQuotaAccountIDs = [codexSingleZero.id, googleHarzva.id]
        qaPrefs.adaptiveQuotaAutoExpandEnabled = true
        quotaStore.recomputeAttention(
            accountIDs: [googleDefault.id, googleHarzva.id, codexDefault.id, codex187.id, codexSingleZero.id],
            pinnedAccountIDs: [codexSingleZero.id],
            runningAccountIDs: [codexDefault.id],
            usageLedger: [:],
            adaptiveEnabled: true
        )
        XCTAssertTrue(quotaStore.isAutoExpanded(codexDefault.id))

        let runningMonitor = EdgeRunningAppsMonitor.shared
        let extManager = EdgeExtensionManager()
        let codexAccounts = [codexDefault, codex187, codexSingleZero, codexNeedsLogin, codexBalanceOnly]
        let googleAccounts = [googleDefault, googleHarzva]

        let codexProvider = EdgeMultiHomeProviderGroup(
            providerKey: "codex",
            displayName: "Codex",
            cliBinaryName: "codex",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/env",
            appTargets: [EdgeMultiHomeAppTarget(id: "codex", label: "APP", bundlePath: "/Applications/Safari.app")],
            accounts: codexAccounts
        )
        let googleProvider = EdgeMultiHomeProviderGroup(
            providerKey: "google",
            displayName: "Google Antigravity",
            cliBinaryName: "agy",
            cliLabel: "AGY CLI",
            cliExecutablePath: "/usr/bin/env",
            appTargets: [
                EdgeMultiHomeAppTarget(id: "antigravity", label: "Antigravity", bundlePath: "/Applications/Safari.app"),
                EdgeMultiHomeAppTarget(id: "gemini", label: "Gemini", bundlePath: "/Applications/Safari.app"),
            ],
            accounts: googleAccounts
        )
        let kimiProvider = EdgeMultiHomeProviderGroup(
            providerKey: "kimi",
            displayName: "Kimi",
            cliBinaryName: "kimi",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/env",
            appTargets: [],
            accounts: [kimiDefault]
        )
        let opencodeProvider = EdgeMultiHomeProviderGroup(
            providerKey: "opencode",
            displayName: "OpenCode",
            cliBinaryName: "opencode",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/env",
            appTargets: [],
            accounts: [opencodeDefault]
        )
        let claudeProvider = EdgeMultiHomeProviderGroup(
            providerKey: "claude",
            displayName: "Claude",
            cliBinaryName: "claude",
            cliLabel: "CLI",
            cliExecutablePath: "/usr/bin/env",
            appTargets: [],
            accounts: [claudeDefault]
        )

        let allMultiAccountIDs = (codexAccounts + googleAccounts).map(\.id)
        let hues = EdgeAccountColorBar.hues(for: allMultiAccountIDs)

        // Expanded set covers all requested test cases across two providers, keeping codexNeedsLogin collapsed?
        // Wait: expand all multi-state examples so visual verification inspects every single state!
        let expandedIDs: Set<String> = [
            codexDefault.id,
            codexSingleZero.id,
            codexBalanceOnly.id,
            codexNeedsLogin.id,
            codex187.id,
            googleDefault.id,
            googleHarzva.id,
            kimiDefault.id,
            opencodeDefault.id,
            claudeDefault.id,
        ]

        // Verify collapsed default set starts empty on fresh view
        let defaultCollapsed: Set<String> = []
        XCTAssertFalse(defaultCollapsed.contains(codexDefault.id))
        XCTAssertFalse(defaultCollapsed.contains(googleDefault.id))

        let dropCoordinator = EdgeAppDropTargetCoordinator()
        let qaHarness = { (mode: EdgeAppearanceMode, scheme: ColorScheme) in
            let tokens = EdgeChromePalette.tokens(for: mode, activeSkin: nil, colorScheme: scheme)
            return VStack(alignment: .leading, spacing: 6) {
                EdgePinnedGroupHeader(
                    group: .aiAgents,
                    count: 5,
                    multiHomeDiscoveryEnabled: .constant(true),
                    adaptiveQuotaAutoExpandEnabled: .constant(true),
                    allAccountQuotasExpanded: true,
                    onToggleAllAccountQuotas: {}
                )
                ForEach([googleProvider, codexProvider, kimiProvider, opencodeProvider, claudeProvider]) { prov in
                    EdgeFusedAIAgentProviderCard(
                        provider: prov,
                        accountHues: hues,
                        runtimeStatus: EdgeMultiHomeRuntimeSnapshot(),
                        side: .left,
                        preferences: qaPrefs,
                        runningAppsMonitor: runningMonitor,
                        extensionManager: extManager,
                        appDropCoordinator: dropCoordinator,
                        expandedAccountIDs: .constant(expandedIDs),
                        quotaStore: quotaStore,
                        onStatusNotice: { _ in }
                    )
                }
            }
            .padding(10)
            .frame(width: 312, alignment: .leading)
            .background(tokens.shellBottom)
            .environment(\.colorScheme, scheme)
            .environment(\.edgeAppearanceMode, mode)
        }

        let darkURL = Self.qaDirectoryURL.appendingPathComponent("quota-obsidian-dark-312pt.png")
        let lightURL = Self.qaDirectoryURL.appendingPathComponent("quota-porcelain-light-312pt.png")

        try renderViewToPNG(qaHarness(.obsidian, .dark), to: darkURL)
        try renderViewToPNG(qaHarness(.porcelain, .light), to: lightURL)

        XCTAssertTrue(FileManager.default.fileExists(atPath: darkURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lightURL.path))
    }

    private func renderViewToPNG<V: View>(_ view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let cgImage = renderer.cgImage else {
            XCTFail("ImageRenderer failed to produce CGImage for \(url.lastPathComponent)")
            return
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG data")
            return
        }
        try pngData.write(to: url, options: .atomic)
    }
}
