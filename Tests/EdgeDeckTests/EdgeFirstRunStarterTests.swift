import EdgeDeckCore
import Foundation
import XCTest
@testable import EdgeDeck

final class EdgeFirstRunStarterTests: XCTestCase {
    @MainActor
    func testOfferDoesNotInstallAndSkipPersistsWithoutTouchingExistingComponents() throws {
        let suite = "EdgeDeck.FirstRunStarterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = EdgeDeckPreferences(defaults: defaults)
        let model = EdgeFirstRunStarterModel(offer: true, installedIDs: ["system-controls", "botstudio-bridge"])
        XCTAssertTrue(model.showsStarter)
        XCTAssertEqual(model.selectedIDs, Set(EdgeMarketplaceCatalog.recommendedStarterIDs).subtracting(["system-controls"]))
        model.toggle("botstudio-bridge")
        model.toggle("system-controls")
        XCTAssertFalse(model.selectedIDs.contains("botstudio-bridge"))
        XCTAssertFalse(model.selectedIDs.contains("system-controls"))
        model.toggle("clipboard-history")
        XCTAssertFalse(model.selectedIDs.contains("clipboard-history"))
        XCTAssertFalse(preferences.hasDismissedStarterBundlePrompt)
        model.skip(preferences: preferences)
        XCTAssertFalse(model.showsStarter)
        XCTAssertTrue(EdgeDeckPreferences(defaults: defaults).hasDismissedStarterBundlePrompt)
        XCTAssertFalse(EdgeFirstRunStarterModel(offer: false, installedIDs: []).showsStarter)
        XCTAssertFalse(EdgeFirstRunStarterModel(offer: true, installedIDs: Set(EdgeMarketplaceCatalog.recommendedStarterIDs)).showsStarter)
    }

    @MainActor
    func testExplicitSelectedInstallationAndFailureKeepsRetryAvailable() async throws {
        let suite = "EdgeDeck.FirstRunInstall.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let preferences = EdgeDeckPreferences(defaults: defaults)
        let manager = EdgeExtensionManager(
            catalog: EdgeExtensionCatalog(directoryURL: root.appendingPathComponent("Extensions")),
            trustStore: EdgeExtensionTrustStore(fileURL: root.appendingPathComponent("trust.json")),
            configStore: EdgeExtensionConfigStore(directoryURL: root.appendingPathComponent("Configs")),
            userDefaults: defaults
        )
        let model = EdgeFirstRunStarterModel(offer: true, installedIDs: [])
        for id in EdgeMarketplaceCatalog.recommendedStarterIDs where id != "system-controls" { model.toggle(id) }
        let missing = root.appendingPathComponent("missing")
        await model.install(preferences: preferences, manager: manager, templateRoot: missing)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.showsStarter)
        XCTAssertFalse(preferences.hasDismissedStarterBundlePrompt)
        XCTAssertTrue(manager.items.isEmpty)
        let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("extensions-examples")
        await model.install(preferences: preferences, manager: manager, templateRoot: examples)
        XCTAssertFalse(model.showsStarter)
        XCTAssertTrue(preferences.hasDismissedStarterBundlePrompt)
        XCTAssertEqual(model.installedCount, 1)
        XCTAssertEqual(manager.items.map(\.id), ["system-controls"])
        XCTAssertEqual(manager.items.first?.isTrusted, true)
    }
}
