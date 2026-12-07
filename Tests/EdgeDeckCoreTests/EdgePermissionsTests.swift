import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgePermissionsTests: XCTestCase {
    private var fakeHomeURL: URL!

    override func setUpWithError() throws {
        fakeHomeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-permissions-tests-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
    }

    override func tearDownWithError() throws {
        fakeHomeURL = nil
    }

    // MARK: - Deep-Link URLs & Drag Fallback Metadata

    func testPermissionKindDeepLinksAndDragFallbackContract() {
        XCTAssertEqual(
            EdgePermissionKind.accessibility.deepLinkURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        XCTAssertEqual(
            EdgePermissionKind.accessibility.deepLinkURL?.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        XCTAssertTrue(EdgePermissionKind.accessibility.requiresDragFallback)
        XCTAssertTrue(EdgePermissionKind.accessibility.isOptionalPermission)

        XCTAssertEqual(
            EdgePermissionKind.screenRecording.deepLinkURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
        XCTAssertEqual(
            EdgePermissionKind.screenRecording.deepLinkURL?.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
        XCTAssertTrue(EdgePermissionKind.screenRecording.requiresDragFallback)
        XCTAssertTrue(EdgePermissionKind.screenRecording.isOptionalPermission)

        XCTAssertNil(EdgePermissionKind.screenshotFolder.deepLinkURL)
        XCTAssertFalse(EdgePermissionKind.screenshotFolder.requiresDragFallback)
        XCTAssertTrue(EdgePermissionKind.screenshotFolder.isOptionalPermission)

        XCTAssertNil(EdgePermissionKind.zeroTCCCore.deepLinkURL)
        XCTAssertFalse(EdgePermissionKind.zeroTCCCore.requiresDragFallback)
        XCTAssertFalse(EdgePermissionKind.zeroTCCCore.isOptionalPermission)

        XCTAssertEqual(
            EdgePermissionCatalog.resolvedSettingsURL(for: .accessibility).absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        XCTAssertEqual(
            EdgePermissionCatalog.resolvedSettingsURL(for: .screenRecording).absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
        XCTAssertEqual(
            EdgePermissionCatalog.resolvedSettingsURL(for: .screenshotFolder),
            EdgePermissionCatalog.systemSettingsSecurityURL
        )
        XCTAssertEqual(
            EdgePermissionCatalog.resolvedSettingsURL(for: .zeroTCCCore),
            EdgePermissionCatalog.systemSettingsSecurityURL
        )
    }

    // MARK: - Status & Login Item Mapping

    func testPermissionStatusAndLoginItemStatusMappings() {
        XCTAssertEqual(EdgePermissionStatus.granted.displayLabel, "已授权")
        XCTAssertEqual(EdgePermissionStatus.notGranted.displayLabel, "未授权")
        XCTAssertEqual(EdgePermissionStatus.notRequired.displayLabel, "免权限")

        XCTAssertTrue(EdgePermissionStatus.granted.isReady)
        XCTAssertTrue(EdgePermissionStatus.notRequired.isReady)
        XCTAssertFalse(EdgePermissionStatus.notGranted.isReady)

        XCTAssertEqual(EdgePermissionStatus.granted.tone, "ok")
        XCTAssertEqual(EdgePermissionStatus.notGranted.tone, "warn")
        XCTAssertEqual(EdgePermissionStatus.notRequired.tone, "info")

        XCTAssertTrue(EdgeLoginItemStatus.enabled.isEnabled)
        XCTAssertTrue(EdgeLoginItemStatus.enabled.canToggle)
        XCTAssertFalse(EdgeLoginItemStatus.disabled.isEnabled)
        XCTAssertTrue(EdgeLoginItemStatus.disabled.canToggle)
        XCTAssertFalse(EdgeLoginItemStatus.requiresApproval.isEnabled)
        XCTAssertTrue(EdgeLoginItemStatus.requiresApproval.canToggle)
        XCTAssertEqual(EdgeLoginItemStatus.requiresApproval.tone, "warn")
        XCTAssertFalse(EdgeLoginItemStatus.unavailable.isEnabled)
        XCTAssertFalse(EdgeLoginItemStatus.unavailable.canToggle)
    }

    // MARK: - Non-TCC vs TCC Screenshot Folder State

    func testScreenshotFolderStateRespectsTCCProtectedVsNonTCCDirectories() {
        let desktopURL = fakeHomeURL.appendingPathComponent("Desktop", isDirectory: true)
        let documentsSubURL = fakeHomeURL.appendingPathComponent("Documents/Captures", isDirectory: true)
        let downloadsURL = fakeHomeURL.appendingPathComponent("Downloads", isDirectory: true)
        let nonTCCURL = fakeHomeURL.appendingPathComponent("Screenshots", isDirectory: true)

        // TCC-protected system folders without bookmark -> .notGranted
        for protectedURL in [desktopURL, documentsSubURL, downloadsURL] {
            let state = EdgePermissionCatalog.evaluateScreenshotFolderState(
                authorizedFolderPath: nil,
                systemScreencaptureURL: protectedURL,
                homeDirectoryURL: fakeHomeURL
            )
            XCTAssertEqual(state.status, .notGranted, "Expected .notGranted for \(protectedURL.path)")
        }

        // Non-TCC custom system screencapture directory without bookmark -> .notRequired
        let nonTCCState = EdgePermissionCatalog.evaluateScreenshotFolderState(
            authorizedFolderPath: nil,
            systemScreencaptureURL: nonTCCURL,
            homeDirectoryURL: fakeHomeURL
        )
        XCTAssertEqual(nonTCCState.status, .notRequired)
        XCTAssertTrue(nonTCCState.status.isReady)

        // Explicit user-authorized folder bookmark overrides TCC default -> .granted
        let authorizedState = EdgePermissionCatalog.evaluateScreenshotFolderState(
            authorizedFolderPath: desktopURL.path,
            systemScreencaptureURL: desktopURL,
            homeDirectoryURL: fakeHomeURL
        )
        XCTAssertEqual(authorizedState.status, .granted)
        XCTAssertTrue(authorizedState.detailText.contains("Desktop"))

        // Blank whitespace path is treated as unauthorized
        let blankAuthorizedState = EdgePermissionCatalog.evaluateScreenshotFolderState(
            authorizedFolderPath: "   \n  ",
            systemScreencaptureURL: desktopURL,
            homeDirectoryURL: fakeHomeURL
        )
        XCTAssertEqual(blankAuthorizedState.status, .notGranted)
    }

    // MARK: - Catalog & Summary Counts

    func testCatalogZeroTCCCoreInvariantAndSummaryCounts() {
        let desktopURL = fakeHomeURL.appendingPathComponent("Desktop", isDirectory: true)
        let nonTCCURL = fakeHomeURL.appendingPathComponent("Captures", isDirectory: true)

        // Case 1: Nothing granted, TCC Desktop default
        let noneGranted = EdgePermissionCatalog.makeItems(
            accessibilityGranted: false,
            screenRecordingGranted: false,
            authorizedScreenshotFolderPath: nil,
            systemScreencaptureURL: desktopURL,
            homeDirectoryURL: fakeHomeURL
        )
        XCTAssertEqual(noneGranted.count, 4)
        XCTAssertEqual(noneGranted.last?.kind, .zeroTCCCore)
        XCTAssertEqual(noneGranted.last?.status, .notRequired)
        XCTAssertNil(noneGranted.last?.primaryActionTitle)

        let summaryNone = EdgePermissionSummary.from(items: noneGranted)
        XCTAssertEqual(summaryNone.totalOptionalCount, 3)
        XCTAssertEqual(summaryNone.grantedCount, 0)
        XCTAssertEqual(summaryNone.notRequiredCount, 0)
        XCTAssertEqual(summaryNone.readyOptionalCount, 0)
        XCTAssertEqual(summaryNone.missingCount, 3)
        XCTAssertFalse(summaryNone.allOptionalReady)
        XCTAssertEqual(summaryNone.badgeText, "0/3 已就绪")
        XCTAssertEqual(summaryNone.compactBadgeText, "0/3")
        XCTAssertEqual(summaryNone.tone, "warn")

        // Case 2: Mixed — Accessibility granted, Screen Recording missing, Non-TCC screenshots (.notRequired)
        let mixed = EdgePermissionCatalog.makeItems(
            accessibilityGranted: true,
            screenRecordingGranted: false,
            authorizedScreenshotFolderPath: nil,
            systemScreencaptureURL: nonTCCURL,
            homeDirectoryURL: fakeHomeURL
        )
        let summaryMixed = EdgePermissionSummary.from(items: mixed)
        XCTAssertEqual(summaryMixed.totalOptionalCount, 3)
        XCTAssertEqual(summaryMixed.grantedCount, 1)
        XCTAssertEqual(summaryMixed.notRequiredCount, 1)
        XCTAssertEqual(summaryMixed.readyOptionalCount, 2)
        XCTAssertEqual(summaryMixed.missingCount, 1)
        XCTAssertFalse(summaryMixed.allOptionalReady)
        XCTAssertEqual(summaryMixed.compactBadgeText, "2/3")

        // Action titles reflect current states accurately
        let axItem = mixed.first(where: { $0.kind == .accessibility })
        let srItem = mixed.first(where: { $0.kind == .screenRecording })
        let folderItem = mixed.first(where: { $0.kind == .screenshotFolder })
        XCTAssertNil(axItem?.primaryActionTitle)
        XCTAssertEqual(srItem?.primaryActionTitle, "去授权")
        XCTAssertEqual(folderItem?.primaryActionTitle, "自定义目录")
        XCTAssertNil(folderItem?.compactActionTitle)

        // Case 3: All optional ready (2 granted + 1 notRequired)
        let allReady = EdgePermissionCatalog.makeItems(
            accessibilityGranted: true,
            screenRecordingGranted: true,
            authorizedScreenshotFolderPath: nil,
            systemScreencaptureURL: nonTCCURL,
            homeDirectoryURL: fakeHomeURL
        )
        let summaryReady = EdgePermissionSummary.from(items: allReady)
        XCTAssertEqual(summaryReady.totalOptionalCount, 3)
        XCTAssertEqual(summaryReady.grantedCount, 2)
        XCTAssertEqual(summaryReady.notRequiredCount, 1)
        XCTAssertEqual(summaryReady.readyOptionalCount, 3)
        XCTAssertEqual(summaryReady.missingCount, 0)
        XCTAssertTrue(summaryReady.allOptionalReady)
        XCTAssertEqual(summaryReady.badgeText, "全部就绪 (3/3)")
        XCTAssertEqual(summaryReady.compactBadgeText, "已就绪")
        XCTAssertEqual(summaryReady.tone, "ok")
    }

    // MARK: - Zero Cold-Start & Onboarding Launch Gating Policy

    func testOnboardingLaunchPolicyBlocksSnapshotCLIAndUnitTests() {
        let cleanArgs = ["/Applications/EdgeDeck.app/Contents/MacOS/EdgeDeck"]
        let cleanEnv: [String: String] = ["HOME": fakeHomeURL.path]

        // Fresh normal launch presents onboarding once
        XCTAssertTrue(
            EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
                hasCompletedOnboarding: false,
                arguments: cleanArgs,
                environment: cleanEnv
            )
        )

        // Already completed onboarding -> never re-present
        XCTAssertFalse(
            EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
                hasCompletedOnboarding: true,
                arguments: cleanArgs,
                environment: cleanEnv
            )
        )

        // Snapshot flags -> strictly blocked
        for snapshotFlag in ["--snapshot-drawer", "--snapshot-market", "--snapshot-workspace", "--snapshot-output=/tmp/out.png"] {
            XCTAssertFalse(
                EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
                    hasCompletedOnboarding: false,
                    arguments: cleanArgs + [snapshotFlag],
                    environment: cleanEnv
                ),
                "Expected onboarding blocked for \(snapshotFlag)"
            )
        }

        // CLI mode -> strictly blocked
        XCTAssertFalse(
            EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
                hasCompletedOnboarding: false,
                arguments: cleanArgs + ["--cli", "status"],
                environment: cleanEnv
            )
        )

        // XCTest environments -> strictly blocked
        XCTAssertFalse(
            EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
                hasCompletedOnboarding: false,
                arguments: cleanArgs,
                environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]
            )
        )
        XCTAssertFalse(
            EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
                hasCompletedOnboarding: false,
                arguments: cleanArgs,
                environment: ["XCTestBundlePath": "/tmp/Tests.xctest"]
            )
        )
        XCTAssertFalse(
            EdgePermissionOnboardingPolicy.shouldPresentOnLaunch(
                hasCompletedOnboarding: false,
                arguments: cleanArgs,
                environment: [EdgePermissionOnboardingPolicy.disableOnboardingEnvKey: "1"]
            )
        )

        // All dismissal actions persist completion
        XCTAssertTrue(EdgePermissionOnboardingPolicy.shouldPersistCompletion(for: .deferForLater))
        XCTAssertTrue(EdgePermissionOnboardingPolicy.shouldPersistCompletion(for: .completeAndEnter))
        XCTAssertTrue(EdgePermissionOnboardingPolicy.shouldPersistCompletion(for: .windowClosed))
    }
}
