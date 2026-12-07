import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import EdgeDeckCore

final class EdgeV3CoreTests: XCTestCase {
    // MARK: - Helpers

    private func makeTempRoot(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-v3-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePNGData(width: Int = 640, height: Int = 480) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "EdgeV3CoreTests", code: 1)
        }
        ctx.setFillColor(red: 0.2, green: 0.45, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = ctx.makeImage() else {
            throw NSError(domain: "EdgeV3CoreTests", code: 2)
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "EdgeV3CoreTests", code: 3)
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return mutableData as Data
    }

    private func buildSyntheticZip(
        at destinationURL: URL,
        entries: [(name: String, content: Data, externalAttr: UInt32)]
    ) throws {
        var fileData = Data()
        var centralDir = Data()

        func appendUInt16LE(_ target: inout Data, _ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { target.append(contentsOf: $0) }
        }
        func appendUInt32LE(_ target: inout Data, _ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { target.append(contentsOf: $0) }
        }

        for entry in entries {
            let localHeaderOffset = UInt32(fileData.count)
            let nameData = Data(entry.name.utf8)
            let size = UInt32(entry.content.count)

            // Local file header (stored / uncompressed method 0)
            appendUInt32LE(&fileData, 0x0403_4b50)
            appendUInt16LE(&fileData, 20)
            appendUInt16LE(&fileData, 0)
            appendUInt16LE(&fileData, 0)
            appendUInt16LE(&fileData, 0)
            appendUInt16LE(&fileData, 0)
            appendUInt32LE(&fileData, 0) // crc not checked by preflight
            appendUInt32LE(&fileData, size)
            appendUInt32LE(&fileData, size)
            appendUInt16LE(&fileData, UInt16(nameData.count))
            appendUInt16LE(&fileData, 0)
            fileData.append(nameData)
            fileData.append(entry.content)

            // Central directory header
            appendUInt32LE(&centralDir, 0x0201_4b50)
            appendUInt16LE(&centralDir, (3 << 8) | 20) // Unix made-by
            appendUInt16LE(&centralDir, 20)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt32LE(&centralDir, 0)
            appendUInt32LE(&centralDir, size)
            appendUInt32LE(&centralDir, size)
            appendUInt16LE(&centralDir, UInt16(nameData.count))
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt16LE(&centralDir, 0)
            appendUInt32LE(&centralDir, entry.externalAttr)
            appendUInt32LE(&centralDir, localHeaderOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(fileData.count)
        let cdSize = UInt32(centralDir.count)
        fileData.append(centralDir)

        // End of central directory
        appendUInt32LE(&fileData, 0x0605_4b50)
        appendUInt16LE(&fileData, 0)
        appendUInt16LE(&fileData, 0)
        appendUInt16LE(&fileData, UInt16(entries.count))
        appendUInt16LE(&fileData, UInt16(entries.count))
        appendUInt32LE(&fileData, cdSize)
        appendUInt32LE(&fileData, cdOffset)
        appendUInt16LE(&fileData, 0)

        try fileData.write(to: destinationURL, options: .atomic)
    }

    // MARK: - 1. EdgeAppPaths & TCC Protection

    func testAppPathsAndTCCProtectionDetection() throws {
        let tempRoot = try makeTempRoot("paths")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("Home", isDirectory: true)
        let appBase = fakeHome.appendingPathComponent("Library/Application Support/EdgeDeck", isDirectory: true)
        let paths = EdgeAppPaths(baseURL: appBase, homeDirectoryURL: fakeHome)
        try paths.ensureCoreDirectories()

        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.extensionsDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.extensionConfigsDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.skinsDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.screenshotsStagingDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.screenshotsPinnedDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.schemasDirectory.path))
        XCTAssertTrue(paths.tendederoScreenshotsDirectory.path.hasSuffix("Library/Application Support/Tendedero/Screenshots"))

        let desktop = fakeHome.appendingPathComponent("Desktop", isDirectory: true)
        let desktopChild = desktop.appendingPathComponent("Screenshots", isDirectory: true)
        let documents = fakeHome.appendingPathComponent("Documents/Work", isDirectory: true)
        let downloads = fakeHome.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)

        XCTAssertTrue(paths.isTCCProtectedDirectory(desktop))
        XCTAssertTrue(paths.isTCCProtectedDirectory(desktopChild))
        XCTAssertTrue(paths.isTCCProtectedDirectory(documents))
        XCTAssertTrue(paths.isTCCProtectedDirectory(downloads))
        XCTAssertFalse(paths.isTCCProtectedDirectory(paths.screenshotsStagingDirectory))
        XCTAssertFalse(paths.isTCCProtectedDirectory(paths.tendederoScreenshotsDirectory))

        let symlinkToDesktop = tempRoot.appendingPathComponent("sneaky-link")
        try FileManager.default.createSymbolicLink(at: symlinkToDesktop, withDestinationURL: desktop)
        XCTAssertTrue(paths.isTCCProtectedDirectory(symlinkToDesktop))
    }

    // MARK: - 2. Gate ① & ②: 1-Byte Tamper PendingReTrust + Isolated ConfigSchema Clamping

    func testOneByteCodeChangeTriggersPendingReTrustWhileConfigEditsPreserveTrust() throws {
        let tempRoot = try makeTempRoot("trust-config")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        try paths.ensureCoreDirectories()

        let extURL = try EdgeExtensionScaffolder.createStarterExtension(
            in: paths.extensionsDirectory,
            id: "config-demo",
            name: "Config Demo"
        )
        let catalog = EdgeExtensionCatalog(directoryURL: paths.extensionsDirectory)
        _ = try catalog.reload()
        let descriptor = try XCTUnwrap(catalog.descriptor(for: "config-demo"))
        let trustStore = EdgeExtensionTrustStore(fileURL: paths.extensionTrustFileURL)

        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .untrusted)
        try trustStore.trust(descriptor)
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)
        XCTAssertTrue(try trustStore.isTrusted(descriptor))

        // Define v2 configSchema covering all 5 closed primitives.
        let schema: [EdgeExtensionConfigField] = [
            EdgeExtensionConfigField(key: "enabled", type: .boolean, title: "启用", defaultValue: .bool(true)),
            EdgeExtensionConfigField(key: "interval", type: .number, title: "间隔", defaultValue: .number(60), min: 15, max: 480, step: 15),
            EdgeExtensionConfigField(
                key: "mode",
                type: .enumOption,
                title: "模式",
                defaultValue: .string("balanced"),
                options: [EdgeConfigOption(value: "fast", label: "极速"), EdgeConfigOption(value: "balanced", label: "均衡")]
            ),
            EdgeExtensionConfigField(
                key: "modules",
                type: .multiSelect,
                title: "模块",
                defaultValue: .stringArray(["caffeinate", "proxy"]),
                options: [
                    EdgeConfigOption(value: "caffeinate", label: "防休眠"),
                    EdgeConfigOption(value: "proxy", label: "代理"),
                    EdgeConfigOption(value: "finder", label: "隐藏文件"),
                ]
            ),
            EdgeExtensionConfigField(
                key: "label",
                type: .string,
                title: "标签",
                defaultValue: .string("Settings"),
                maxLength: 12,
                pattern: "^[A-Za-z0-9_-]+$"
            ),
        ]

        // Editing ExtensionConfigs/<id>.json clamps out-of-range values and keeps code trust 100% intact.
        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)
        let saved = try configStore.save([
            "enabled": .bool(false),
            "interval": .number(9999), // out of range -> 480
            "mode": .string("invalid-mode"), // fallback -> balanced
            "modules": .stringArray(["proxy", "evil_shell_inject", "proxy"]), // filtered & deduped
            "label": .string("bad spaces!@#"), // fails regex -> fallback "Settings"
        ], for: "config-demo", schema: schema)

        XCTAssertEqual(saved["enabled"], .bool(false))
        XCTAssertEqual(saved["interval"], .number(480))
        XCTAssertEqual(saved["mode"], .string("balanced"))
        XCTAssertEqual(saved["modules"], .stringArray(["proxy"]))
        XCTAssertEqual(saved["label"], .string("Settings"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.extensionConfigFileURL(for: "config-demo").path))
        XCTAssertEqual(try trustStore.trustStatus(for: descriptor), .trusted)

        let payload = try configStore.runtimeInjection(for: "config-demo", schema: schema)
        XCTAssertEqual(payload.environmentVariables["EDGEDECK_EXT_CONFIG_PATH"], paths.extensionConfigFileURL(for: "config-demo").path)
        XCTAssertNotNil(payload.jsonString)
        XCTAssertEqual(payload.environmentVariables["EDGEDECK_EXT_CONFIG_JSON"], payload.jsonString)

        // Modifying 1 byte inside panel/index.html immediately trips PendingReTrust and blocks URL authorization.
        let panelURL = extURL.appendingPathComponent("panel/index.html")
        var htmlData = try Data(contentsOf: panelURL)
        htmlData.append(UInt8(ascii: " "))
        try htmlData.write(to: panelURL, options: .atomic)

        let statusAfterEdit = try trustStore.trustStatus(for: descriptor)
        guard case let .pendingReTrust(prevHash, currHash) = statusAfterEdit else {
            return XCTFail("Expected pendingReTrust after 1-byte tamper, got \(statusAfterEdit)")
        }
        XCTAssertNotEqual(prevHash, currHash)
        XCTAssertFalse(try trustStore.isTrusted(descriptor))

        let runRoute = try EdgeExtensionURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://ext/run/config-demo/ping")))
        XCTAssertThrowsError(try EdgeExtensionURLRouter.authorize(runRoute, catalog: catalog, trustStore: trustStore)) { err in
            XCTAssertEqual(err as? EdgeExtensionError, .pendingReTrust("config-demo"))
        }
    }

    func testManifestV2ConfigSchemaDecodingAndLargeConfigInlineCutoff() throws {
        let json = """
        {
          "schemaVersion": 2,
          "id": "v2-widget",
          "name": "V2 Widget",
          "entry": "panel/index.html",
          "actions": [{ "id": "status", "path": "actions/run.py", "readOnly": true }],
          "configSchema": [
            { "key": "flag", "type": "boolean", "title": "Flag", "default": true },
            { "key": "count", "type": "number", "title": "Count", "defaultValue": 10, "min": 5, "max": 50, "step": 5 },
            { "key": "theme", "type": "enum", "title": "Theme", "defaultValue": "auto", "options": ["auto", "dark"] },
            { "key": "tags", "type": "multiSelect", "title": "Tags", "defaultValue": ["a"], "options": [{"value": "a", "label": "A"}, {"value": "b", "label": "B"}] },
            { "key": "note", "type": "string", "title": "Note", "defaultValue": "ok", "maxLength": 4096 }
          ]
        }
        """
        let manifest = try JSONDecoder().decode(EdgeExtensionManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.schemaVersion, 2)
        XCTAssertEqual(manifest.configSchema.count, 5)
        XCTAssertEqual(manifest.configSchema[1].defaultValue, .number(10))

        // Payload >= 16 KB must omit inline EDGEDECK_EXT_CONFIG_JSON while keeping EDGEDECK_EXT_CONFIG_PATH.
        let tempRoot = try makeTempRoot("big-cfg")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let store = EdgeExtensionConfigStore(directoryURL: tempRoot)
        let bigFields = (0..<6).map { idx in
            EdgeExtensionConfigField(
                key: "blob_\(idx)",
                type: .string,
                title: "Blob \(idx)",
                defaultValue: .string(""),
                maxLength: 4096
            )
        }
        var rawValues: [String: EdgeConfigValue] = [:]
        for idx in 0..<6 {
            rawValues["blob_\(idx)"] = .string(String(repeating: "x", count: 3200))
        }
        _ = try store.save(rawValues, for: "big-ext", schema: bigFields)
        let injection = try store.runtimeInjection(for: "big-ext", schema: bigFields)
        XCTAssertNil(injection.jsonString)
        XCTAssertNil(injection.environmentVariables["EDGEDECK_EXT_CONFIG_JSON"])
        XCTAssertNotNil(injection.environmentVariables["EDGEDECK_EXT_CONFIG_PATH"])
    }

    // MARK: - 3. Gate ③: Hardened Archive Preflight, Clean Export & HTTPS-Only Marketplace

    func testMarketplaceRejectsMaliciousArchivesAndExportsCleanly() throws {
        let tempRoot = try makeTempRoot("marketplace")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        try paths.ensureCoreDirectories()

        let regularAttr: UInt32 = (0o100644 << 16)
        let symlinkAttr: UInt32 = (0o120777 << 16)

        // 1) Zip-Slip traversal (../)
        let slipZip = tempRoot.appendingPathComponent("slip.edgedeckext")
        try buildSyntheticZip(at: slipZip, entries: [
            ("../evil.txt", Data("boom".utf8), regularAttr),
        ])
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.importExtensionArchive(from: slipZip, into: paths.extensionsDirectory)) { err in
            XCTAssertEqual(err as? EdgeMarketplaceError, .archivePathTraversal("../evil.txt"))
        }

        // 2) Absolute path (/etc/passwd)
        let absZip = tempRoot.appendingPathComponent("abs.edgedeckext")
        try buildSyntheticZip(at: absZip, entries: [
            ("/etc/evil.txt", Data("boom".utf8), regularAttr),
        ])
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.importExtensionArchive(from: absZip, into: paths.extensionsDirectory)) { err in
            XCTAssertEqual(err as? EdgeMarketplaceError, .archivePathTraversal("/etc/evil.txt"))
        }

        // 3) Symlink entry (S_IFLNK)
        let symZip = tempRoot.appendingPathComponent("sym.edgedeckext")
        try buildSyntheticZip(at: symZip, entries: [
            ("demo/secret-link", Data("/Users/nobody/.ssh/id_rsa".utf8), symlinkAttr),
        ])
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.importExtensionArchive(from: symZip, into: paths.extensionsDirectory)) { err in
            XCTAssertEqual(err as? EdgeMarketplaceError, .archiveSymlinkRejected("demo/secret-link"))
        }

        // 4) Too many files (> 128)
        let manyZip = tempRoot.appendingPathComponent("many.edgedeckext")
        let manyEntries = (0..<129).map { idx in
            ("demo/file-\(idx).txt", Data("a".utf8), regularAttr)
        }
        try buildSyntheticZip(at: manyZip, entries: manyEntries)
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.preflightArchive(at: manyZip)) { err in
            XCTAssertEqual(err as? EdgeMarketplaceError, .archiveTooManyFiles(129))
        }

        // 5) Oversized uncompressed archive (> 10 MB) using a 1-entry header declaring 11 MB
        let oversizedZip = tempRoot.appendingPathComponent("oversized.edgedeckext")
        try buildSyntheticZip(at: oversizedZip, entries: [
            ("demo/big.bin", Data(repeating: 0, count: 11 * 1024 * 1024), regularAttr),
        ])
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.preflightArchive(at: oversizedZip)) { err in
            if case .archiveTooLarge = err as? EdgeMarketplaceError {
                // expected
            } else {
                XCTFail("Expected archiveTooLarge, got \(err)")
            }
        }

        // 6) Clean export via /usr/bin/ditto never includes ExtensionConfigs/ and imports strictly UNTRUSTED
        let extURL = try EdgeExtensionScaffolder.createStarterExtension(
            in: paths.extensionsDirectory,
            id: "clean-pack",
            name: "Clean Pack"
        )
        let configStore = EdgeExtensionConfigStore(directoryURL: paths.extensionConfigsDirectory)
        _ = try configStore.save(["secret": .string("never-export")], for: "clean-pack", schema: [
            EdgeExtensionConfigField(key: "secret", type: .string, title: "Secret", defaultValue: .string("")),
        ])

        let archiveURL = tempRoot.appendingPathComponent("clean-pack.edgedeckext")
        _ = try EdgeMarketplaceCatalog.exportExtensionArchive(extensionDirectory: extURL, to: archiveURL)
        let preflight = try EdgeMarketplaceCatalog.preflightArchive(at: archiveURL)
        XCTAssertFalse(preflight.entryPaths.contains { $0.contains("ExtensionConfigs") || $0.contains("never-export") })

        let installRoot = tempRoot.appendingPathComponent("InstalledExtensions", isDirectory: true)
        let imported = try EdgeMarketplaceCatalog.importExtensionArchive(from: archiveURL, into: installRoot)
        XCTAssertEqual(imported.id, "clean-pack")

        let trustStore = EdgeExtensionTrustStore(fileURL: tempRoot.appendingPathComponent("imported-trust.json"))
        XCTAssertEqual(try trustStore.trustStatus(for: imported), .untrusted)
        XCTAssertFalse(try trustStore.isTrusted(imported))

        // Curated catalog includes all 5 official entries.
        let curatedIDs = Set(EdgeMarketplaceCatalog.curatedItems.map(\.id))
        XCTAssertTrue(curatedIDs.isSuperset(of: ["system-controls", "colab-gpu-monitor", "gpu-servers", "taskline-bridge", "hello-widget"]))
    }

    func testMarketplaceRemoteFeedRejectsHTTPAndOversizedPayload() async throws {
        let httpURL = try XCTUnwrap(URL(string: "http://example.com/index.json"))
        do {
            _ = try await EdgeMarketplaceCatalog.fetchRemoteIndex(from: httpURL)
            XCTFail("Expected HTTP feed URL to be rejected")
        } catch let error as EdgeMarketplaceError {
            XCTAssertEqual(error, .insecureFeedURL(httpURL.absoluteString))
        }

        let oversizedData = Data(repeating: UInt8(ascii: " "), count: EdgeMarketplaceCatalog.maxFeedBytes + 1)
        XCTAssertThrowsError(try EdgeMarketplaceCatalog.decodeFeedJSON(oversizedData)) { err in
            XCTAssertEqual(err as? EdgeMarketplaceError, .feedResponseTooLarge(oversizedData.count))
        }
    }

    // MARK: - 4. Gate ④: Declarative Skins, SkinSanitizer Chaos Repair & Preferences Migration

    @MainActor
    func testSkinSanitizerRepairsMalformedJSONAndStoreLifecycle() throws {
        // 12 built-in presets all satisfy contrast >= 3.0:1 and zero sanitizer repairs needed.
        XCTAssertEqual(EdgeSkinPresets.all.count, 12)
        for preset in EdgeSkinPresets.all {
            let result = EdgeSkinSanitizer.sanitizeWithDiagnostics(preset)
            XCTAssertTrue(result.adjustments.isEmpty, "Preset \(preset.id) had adjustments: \(result.adjustments)")
            XCTAssertGreaterThanOrEqual(
                EdgeSkinSanitizer.contrastRatio(hex1: preset.palette.primaryTextHex, hex2: preset.palette.baseHex),
                3.0
            )
            XCTAssertGreaterThanOrEqual(
                EdgeSkinSanitizer.contrastRatio(hex1: preset.palette.secondaryTextHex, hex2: preset.palette.baseHex),
                3.0
            )
        }

        // Chaos malformed skin JSON: NaN, Infinity, 0.0 opacity, black-on-black text, bad hex.
        let chaosJSON = """
        {
          "schemaVersion": 99,
          "id": "chaos-skin",
          "name": "Chaos Test",
          "isDark": true,
          "palette": {
            "baseHex": "#050505",
            "surfaceHex": "not-a-hex",
            "elevatedHex": "#101010",
            "accentHex": "#ZZZ",
            "accentSecondaryHex": "#123456",
            "primaryTextHex": "#060606",
            "secondaryTextHex": "#080808"
          },
          "material": {
            "style": "hudWindow",
            "baseTintOpacity": 0.0,
            "rimOpacity": NaN,
            "hairlineOpacity": Infinity
          },
          "liquid": {
            "bulgeIntensity": 99.0,
            "bulgeSpread": -2.0,
            "glowOpacity": "NaN"
          }
        }
        """
        let repaired = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(chaosJSON.utf8))
        let skin = repaired.skin
        XCTAssertFalse(repaired.adjustments.isEmpty)
        XCTAssertTrue(EdgeSkinSanitizer.baseTintOpacityRange.contains(skin.material.baseTintOpacity))
        XCTAssertTrue(EdgeSkinSanitizer.rimOpacityRange.contains(skin.material.rimOpacity))
        XCTAssertTrue(EdgeSkinSanitizer.hairlineOpacityRange.contains(skin.material.hairlineOpacity))
        XCTAssertTrue(EdgeSkinSanitizer.bulgeIntensityRange.contains(skin.liquid.bulgeIntensity))
        XCTAssertTrue(EdgeSkinSanitizer.bulgeSpreadRange.contains(skin.liquid.bulgeSpread))
        XCTAssertTrue(EdgeSkinSanitizer.glowOpacityRange.contains(skin.liquid.glowOpacity))
        XCTAssertNotNil(EdgeSkinSanitizer.parseHex(skin.palette.surfaceHex))
        XCTAssertNotNil(EdgeSkinSanitizer.parseHex(skin.palette.accentHex))
        XCTAssertGreaterThanOrEqual(
            EdgeSkinSanitizer.contrastRatio(hex1: skin.palette.primaryTextHex, hex2: skin.palette.baseHex),
            3.0
        )
        XCTAssertGreaterThanOrEqual(
            EdgeSkinSanitizer.contrastRatio(hex1: skin.palette.secondaryTextHex, hex2: skin.palette.baseHex),
            3.0
        )

        // EdgeSkinStore save / import / export / delete / >64KB rejection / preferences migration.
        let tempRoot = try makeTempRoot("skins")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        let suite = "io.edgedeck.v3.skin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(EdgeAppearanceMode.emerald.rawValue, forKey: "EdgeDeck.appearanceMode")
        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.activeSkinID, "emerald")
        XCTAssertTrue(prefs.venomEdgeEnabled)

        let store = EdgeSkinStore(paths: paths, preferences: prefs)
        XCTAssertEqual(store.activeSkin.id, "emerald")

        let imported = try store.importSkinJSON(data: Data(chaosJSON.utf8))
        XCTAssertEqual(imported.id, "chaos-skin")
        XCTAssertFalse(imported.isBuiltIn)
        store.selectSkin(id: "chaos-skin")
        XCTAssertEqual(store.activeSkin.id, "chaos-skin")
        XCTAssertEqual(prefs.activeSkinID, "chaos-skin")

        // Oversized skin JSON (> 64 KB) rejected.
        let hugeSkin = Data(repeating: UInt8(ascii: " "), count: EdgeSkinStore.maxSkinJSONBytes + 1)
        XCTAssertThrowsError(try store.importSkinJSON(data: hugeSkin)) { err in
            XCTAssertEqual(err as? EdgeSkinError, .fileTooLarge(hugeSkin.count))
        }

        // Built-in skin cannot be deleted or overwritten.
        XCTAssertThrowsError(try store.deleteCustomSkin(id: "obsidian")) { err in
            XCTAssertEqual(err as? EdgeSkinError, .builtInSkinReadOnly("obsidian"))
        }

        try store.deleteCustomSkin(id: "chaos-skin")
        XCTAssertEqual(store.activeSkin.id, EdgeSkinStore.defaultSkinID)
    }

    // MARK: - 5. Gate ⑤: Venom Physics Convergence & Profile Sampling

    func testVenomKernelAsymmetrySpringConvergenceAndProfileSampler() {
        // Canonical C² quintic kernel h(u) = A * max(0, 1 - u^2)^3
        XCTAssertEqual(EdgeVenomKernel.evaluate(u: 0, amplitude: 20), 20.0, accuracy: 1e-9)
        XCTAssertEqual(EdgeVenomKernel.evaluate(u: 0.5, amplitude: 20), 20.0 * pow(0.75, 3), accuracy: 1e-9)
        XCTAssertEqual(EdgeVenomKernel.evaluate(u: 1.0, amplitude: 20), 0.0, accuracy: 1e-9)
        XCTAssertEqual(EdgeVenomKernel.evaluate(u: -1.25, amplitude: 20), 0.0, accuracy: 1e-9)
        XCTAssertEqual(EdgeVenomKernel.evaluate(u: .nan, amplitude: 20), 0.0)

        // Velocity-asymmetric viscous tail: trailing side extends further than leading side.
        let trailingHeight = EdgeVenomKernel.evaluateAsymmetric(
            offset: -70,
            halfWidth: 84,
            amplitude: 24,
            stretchVelocity: 900
        )
        let leadingHeight = EdgeVenomKernel.evaluateAsymmetric(
            offset: 70,
            halfWidth: 84,
            amplitude: 24,
            stretchVelocity: 900
        )
        XCTAssertGreaterThan(trailingHeight, leadingHeight)

        // Critically-damped spring rises cleanly and settles to exact dormancy invariant.
        var spring = EdgeVenomSpringState()
        XCTAssertTrue(spring.isSettled)

        spring.engage(targetAmplitude: 24, targetCenter: 320)
        for _ in 0..<45 {
            spring.step(dt: 1.0 / 60.0)
        }
        XCTAssertFalse(spring.isSettled)
        XCTAssertGreaterThan(spring.amplitude, 20.0)
        XCTAssertEqual(spring.centerOffset, 320.0, accuracy: 2.0)

        spring.disengage()
        for _ in 0..<75 {
            spring.step(dt: 1.0 / 60.0)
        }
        XCTAssertTrue(spring.isSettled, "Spring should settle cleanly within 1.25s: \(spring)")

        // Profile sampler stays strictly inside roaming aperture for all 3 edges.
        var active = EdgeVenomSpringState(amplitude: 22, stretchVelocity: 400)
        active.targetAmplitude = 22
        for side in EdgeDockSide.allCases {
            let size = EdgeVenomProfileSampler.apertureSize(for: side)
            let rect = CGRect(origin: .zero, size: size)
            let points = EdgeVenomProfileSampler.samplePoints(side: side, in: rect, state: active)
            XCTAssertGreaterThan(points.count, 16)
            for point in points {
                XCTAssertTrue(rect.insetBy(dx: -0.001, dy: -0.001).contains(point), "Point \(point) escaped \(rect) on \(side)")
            }
            let cgPath = EdgeVenomProfileSampler.buildCGPath(side: side, in: rect, state: active)
            XCTAssertFalse(cgPath.isEmpty)
        }
    }

    // MARK: - 6. Screenshot Shelf 3 MB Cache Limit, Concealed Clipboard Guard & Non-TCC

    @MainActor
    func testScreenshotShelfCacheLimitCompletenessPinAndConcealedClipboardGuard() throws {
        let tempRoot = try makeTempRoot("screenshots")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("Home", isDirectory: true)
        let appBase = fakeHome.appendingPathComponent("Library/Application Support/EdgeDeck", isDirectory: true)
        let paths = EdgeAppPaths(baseURL: appBase, homeDirectoryURL: fakeHome)
        try paths.ensureCoreDirectories()

        let suite = "io.edgedeck.v3.shelf.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scSuite = "io.edgedeck.v3.screencap.\(UUID().uuidString)"
        let scDefaults = try XCTUnwrap(UserDefaults(suiteName: scSuite))
        defer { scDefaults.removePersistentDomain(forName: scSuite) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeScreenshotShelfStore(
            paths: paths,
            preferences: prefs,
            systemScreencaptureDefaults: scDefaults
        )

        // Exact Roundtable cache limits and cold-start TCC protection.
        XCTAssertEqual(store.thumbnailCacheTotalCostLimit, 3 * 1024 * 1024)
        XCTAssertEqual(store.thumbnailCacheMaxCount, 24)
        XCTAssertTrue(store.requiresSystemFolderAuthorization)
        XCTAssertFalse(store.activeSourceDirectories().contains { paths.isTCCProtectedDirectory($0.1) })

        // Write valid PNG, hidden dotfile PNG, and truncated/incomplete PNG into Staging.
        let validPNG = try makePNGData(width: 800, height: 600)
        let validURL = paths.screenshotsStagingDirectory.appendingPathComponent("shot-1.png")
        let dotfileURL = paths.screenshotsStagingDirectory.appendingPathComponent(".inprogress.png")
        let truncatedURL = paths.screenshotsStagingDirectory.appendingPathComponent("broken.png")
        try validPNG.write(to: validURL)
        try validPNG.write(to: dotfileURL)
        try validPNG.prefix(24).write(to: truncatedURL)

        store.refreshNow()
        XCTAssertEqual(store.items.count, 1)
        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.filename, "shot-1.png")
        XCTAssertEqual(item.pixelWidth, 800)
        XCTAssertEqual(item.pixelHeight, 600)

        // Downsampled thumbnail strictly <= 240px and cached with explicit byte cost.
        let decoded = try XCTUnwrap(EdgeScreenshotShelfStore.decodeDownsampledCGImage(from: validURL, maxPixelSize: 240))
        XCTAssertLessThanOrEqual(max(decoded.cgImage.width, decoded.cgImage.height), 240)
        XCTAssertEqual(decoded.byteCost, decoded.cgImage.bytesPerRow * decoded.cgImage.height)
        XCTAssertNotNil(store.loadThumbnail(for: item))
        store.purgeThumbnailCache()

        // Cross-volume safe pin via FileManager.copyItem into Screenshots/Pinned/.
        let pinned = try store.pinScreenshot(item)
        XCTAssertTrue(pinned.isPinned)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pinned.url.path))
        XCTAssertTrue(pinned.url.path.hasPrefix(paths.screenshotsPinnedDirectory.path))

        // Privacy-guarded clipboard capture rejects ConcealedType and TransientType.
        let pb = NSPasteboard(name: .init("io.edgedeck.v3.pb.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setData(validPNG, forType: .png)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        XCTAssertThrowsError(try store.captureFromPasteboard(pb)) { err in
            XCTAssertEqual(err as? EdgeScreenshotError, .clipboardConcealed)
        }

        pb.clearContents()
        pb.setData(validPNG, forType: .png)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        XCTAssertThrowsError(try store.captureFromPasteboard(pb)) { err in
            XCTAssertEqual(err as? EdgeScreenshotError, .clipboardConcealed)
        }

        // Normal non-concealed PNG clipboard succeeds.
        pb.clearContents()
        pb.setData(validPNG, forType: .png)
        let captured = try store.captureFromPasteboard(pb)
        XCTAssertEqual(captured.source, .staging)
        XCTAssertTrue(FileManager.default.fileExists(atPath: captured.url.path))
    }

    // MARK: - 7. FileWatchCoordinator Classification & TCC Guard

    @MainActor
    func testFileWatchClassificationAndTCCFiltering() throws {
        let tempRoot = try makeTempRoot("watch")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let fakeHome = tempRoot.appendingPathComponent("Home", isDirectory: true)
        let desktop = fakeHome.appendingPathComponent("Desktop", isDirectory: true)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)

        let paths = EdgeAppPaths(
            baseURL: fakeHome.appendingPathComponent("Library/Application Support/EdgeDeck", isDirectory: true),
            homeDirectoryURL: fakeHome
        )
        try paths.ensureCoreDirectories()

        let roots: [EdgeFileWatchCategory: [URL]] = [
            .extensions: [paths.extensionsDirectory],
            .skins: [paths.skinsDirectory],
            .screenshots: [paths.screenshotsStagingDirectory],
        ]

        let extFile = paths.extensionsDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("demo/actions/main.py").path
        let skinFile = paths.skinsDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("neon/skin.json").path
        let shotFile = paths.screenshotsStagingDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("cap.png").path

        XCTAssertEqual(EdgeFileWatchCoordinator.classify(changedPaths: [extFile], rootsByCategory: roots), [.extensions])
        XCTAssertEqual(EdgeFileWatchCoordinator.classify(changedPaths: [skinFile, shotFile], rootsByCategory: roots), [.skins, .screenshots])
        XCTAssertEqual(EdgeFileWatchCoordinator.classify(changedPaths: ["/tmp/unrelated.txt"], rootsByCategory: roots), [])

        let coordinator = EdgeFileWatchCoordinator(paths: paths)
        coordinator.start(screenshotDirectories: [desktop])
        defer { coordinator.stop() }
        let watchedShots = coordinator.watchedDirectories[.screenshots] ?? []
        XCTAssertFalse(watchedShots.contains { paths.isTCCProtectedDirectory($0) })
    }

    // MARK: - 8. Agent Bridge, Brief Budget (<800 Tokens), Static Validator & Reload Route

    func testAgentBridgeSchemasBriefBudgetStaticValidatorAndReloadRoute() throws {
        let tempRoot = try makeTempRoot("agent-bridge")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fakeHome = tempRoot.appendingPathComponent("Home", isDirectory: true)
        let paths = EdgeAppPaths(
            baseURL: fakeHome.appendingPathComponent("Library/Application Support/EdgeDeck", isDirectory: true),
            homeDirectoryURL: fakeHome
        )
        try paths.ensureCoreDirectories()

        // 1) Sync canonical schemas and confirm valid JSON.
        let synced = try EdgeAgentBridge.syncSchemas(to: paths.schemasDirectory)
        XCTAssertEqual(synced.count, 4)
        let extSchemaData = try Data(contentsOf: paths.schemasDirectory.appendingPathComponent(EdgeAgentBridge.extensionSchemaFilename))
        let skinSchemaData = try Data(contentsOf: paths.schemasDirectory.appendingPathComponent(EdgeAgentBridge.skinSchemaFilename))
        let registrySchemaData = try Data(contentsOf: paths.schemasDirectory.appendingPathComponent(EdgeAgentBridge.registrySchemaFilename))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: extSchemaData) as? [String: Any])
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: skinSchemaData) as? [String: Any])
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: registrySchemaData) as? [String: Any])

        // 2) Brief token budget strictly < 800 tokens for all 3 modes (both default and inline).
        for mode in EdgeAgentTaskMode.allCases {
            let brief = EdgeAgentTaskBriefGenerator.generateBrief(
                mode: mode,
                userGoal: "Build a focused pomodoro timer widget",
                targetID: "pomodoro-focus",
                paths: paths,
                includeInlineSpec: false
            )
            let tokens = EdgeAgentTaskBriefGenerator.estimatedTokenCount(brief)
            XCTAssertLessThan(tokens, EdgeAgentTaskBriefGenerator.defaultMaxTokenBudget, "Brief for \(mode) exceeded 800 tokens: \(tokens)")
            XCTAssertTrue(brief.contains("edgedeck-kit validate"))

            let inlineBrief = EdgeAgentTaskBriefGenerator.generateBrief(
                mode: mode,
                userGoal: "Build a focused pomodoro timer widget",
                targetID: "pomodoro-focus",
                paths: paths,
                includeInlineSpec: true
            )
            XCTAssertLessThan(EdgeAgentTaskBriefGenerator.estimatedTokenCount(inlineBrief), 800)
        }

        // 3) Local CLI agent detection without shell interpolation.
        let fakeBin = fakeHome.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        let fakeAgy = fakeBin.appendingPathComponent("agy")
        try "#!/bin/sh\necho ok\n".write(to: fakeAgy, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)
        let detected = EdgeAgentTaskBriefGenerator.detectInstalledAgents(
            homeDirectoryURL: fakeHome,
            pathEnvironment: ""
        )
        XCTAssertTrue(detected.contains { $0.id == "agy" && $0.executableURL == fakeAgy.standardizedFileURL })

        // 4) Static-first validate MUST NOT execute extension scripts!
        let canaryDir = paths.extensionsDirectory.appendingPathComponent("canary-ext", isDirectory: true)
        let canaryActions = canaryDir.appendingPathComponent("actions", isDirectory: true)
        let canaryPanel = canaryDir.appendingPathComponent("panel", isDirectory: true)
        try FileManager.default.createDirectory(at: canaryActions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: canaryPanel, withIntermediateDirectories: true)

        let markerFile = tempRoot.appendingPathComponent("CANARY_EXECUTED")
        let canaryScript = canaryActions.appendingPathComponent("run.sh")
        try "#!/bin/sh\necho ran > \"\(markerFile.path)\"\necho '{\"badge\":\"ok\"}'\n"
            .write(to: canaryScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: canaryScript.path)
        try "<html></html>".write(to: canaryPanel.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let canaryManifest = EdgeExtensionManifest(
            id: "canary-ext",
            name: "Canary",
            entry: "panel/index.html",
            statusAction: "status",
            actions: [EdgeExtensionAction(id: "status", title: "Status", executablePath: "actions/run.sh", readOnly: true)],
            schemaVersion: 2
        )
        try JSONEncoder().encode(canaryManifest).write(to: canaryDir.appendingPathComponent("manifest.json"))

        let validateResult = EdgeHeadlessCLIEngine.run(arguments: ["validate", canaryDir.path], paths: paths)
        XCTAssertEqual(validateResult.exitCode, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerFile.path), "validate MUST NOT execute extension scripts")

        // test-run without --allow-exec must refuse and not execute.
        let refusedRun = EdgeHeadlessCLIEngine.run(arguments: ["test-run", canaryDir.path], paths: paths)
        XCTAssertEqual(refusedRun.exitCode, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerFile.path))

        // test-run WITH --allow-exec executes explicitly.
        let allowedRun = EdgeHeadlessCLIEngine.run(arguments: ["test-run", canaryDir.path, "--allow-exec"], paths: paths)
        XCTAssertEqual(allowedRun.exitCode, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerFile.path))
        XCTAssertTrue(allowedRun.stdout.contains("\"badge\":\"ok\""))

        // 5) edgedeck://reload URL router + CLI reload dispatch.
        XCTAssertEqual(
            try EdgeExtensionURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://reload"))),
            .reload
        )
        XCTAssertEqual(
            try EdgeExtensionURLRouter.parse(try XCTUnwrap(URL(string: "edgedeck://ext/reload"))),
            .reload
        )
        var dispatchedURL: URL?
        let reloadResult = EdgeHeadlessCLIEngine.run(arguments: ["reload"], paths: paths) { url in
            dispatchedURL = url
            return true
        }
        XCTAssertEqual(reloadResult.exitCode, 0)
        XCTAssertEqual(dispatchedURL?.absoluteString, "edgedeck://reload")
    }

    func testOfficialBundledTemplatesPassStaticValidation() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let examplesDir = packageRoot.appendingPathComponent("extensions-examples", isDirectory: true)
        guard FileManager.default.fileExists(atPath: examplesDir.path) else { return }

        for item in EdgeMarketplaceCatalog.curatedItems {
            guard let templateName = item.bundledTemplateName else { continue }
            let templateDir = examplesDir.appendingPathComponent(templateName, isDirectory: true)
            let report = EdgeHeadlessCLIEngine.validateExtension(at: templateDir)
            XCTAssertTrue(report.isValid, "Bundled template \(templateName) failed validation: \(report.errors)")
            XCTAssertNotNil(report.sha256)
        }

        let sysControlsManifestURL = examplesDir.appendingPathComponent("system-controls/manifest.json")
        let sysManifest = try JSONDecoder().decode(
            EdgeExtensionManifest.self,
            from: try Data(contentsOf: sysControlsManifestURL)
        )
        XCTAssertEqual(sysManifest.schemaVersion, 2)
        let types = Set(sysManifest.configSchema.map(\.type))
        XCTAssertEqual(types, Set(EdgeConfigFieldType.allCases))
    }
}
