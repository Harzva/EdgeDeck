import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeSkinBackgroundTests: XCTestCase {
    private func makeTempRoot(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-skin-bg-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedDefaults(_ label: String) throws -> (UserDefaults, String) {
        let suite = "io.edgedeck.skinbg.\(label).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func sampleSkinJSON(backgroundFragment: String? = nil, id: String = "ocean-theme") -> String {
        let bgField = backgroundFragment.map { ",\n  \"background\": \($0)" } ?? ""
        return """
        {
          "schemaVersion": 1,
          "id": "\(id)",
          "name": "Ocean Theme",
          "subtitle": "Deep sea glow",
          "author": "EdgeDeck",
          "isDark": true,
          "palette": {
            "baseHex": "#07142B",
            "surfaceHex": "#0E2040",
            "elevatedHex": "#162C54",
            "accentHex": "#4D6BFE",
            "accentSecondaryHex": "#7CC7FF",
            "primaryTextHex": "#F4F8FF",
            "secondaryTextHex": "#9EB6DA"
          },
          "material": {
            "style": "hudWindow",
            "baseTintOpacity": 0.90,
            "rimOpacity": 0.16,
            "hairlineOpacity": 0.10
          },
          "liquid": {
            "bulgeIntensity": 1.0,
            "bulgeSpread": 1.0,
            "glowOpacity": 0.35
          }\(bgField)
        }
        """
    }

    func testLegacySkinV1WithoutBackgroundDecodesWithNilBackground() throws {
        let legacyJSON = sampleSkinJSON(backgroundFragment: nil, id: "legacy-v1")
        let result = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(legacyJSON.utf8))
        XCTAssertEqual(result.skin.id, "legacy-v1")
        XCTAssertNil(result.skin.background)
        XCTAssertFalse(result.skin.hasBackgroundImage)
        XCTAssertTrue(result.adjustments.isEmpty)
    }

    func testBackgroundClampingAndUnknownEnumFallbacks() throws {
        let json = sampleSkinJSON(backgroundFragment: """
        {
          "imagePath": "assets/bg.webp",
          "opacity": 1.9,
          "blurRadius": 99.0,
          "scrimHex": "not-a-hex",
          "scrimOpacity": 0.01,
          "contentMode": "weirdMode",
          "alignment": "diagonalCenter"
        }
        """)
        let result = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(json.utf8))
        let bg = try XCTUnwrap(result.skin.background)
        XCTAssertEqual(bg.imagePath, "assets/bg.webp")
        XCTAssertEqual(bg.opacity, 0.95, accuracy: 1e-6)
        XCTAssertEqual(bg.blurRadius, 24.0, accuracy: 1e-6)
        XCTAssertNil(bg.scrimHex)
        XCTAssertEqual(bg.scrimOpacity, 0.15, accuracy: 1e-6)
        XCTAssertEqual(bg.contentMode, .fill)
        XCTAssertEqual(bg.alignment, .center)
        XCTAssertFalse(result.adjustments.isEmpty)

        // NaN / Infinity tokens and defaults
        let nanJSON = sampleSkinJSON(backgroundFragment: """
        {
          "imagePath": "bg.png",
          "opacity": NaN,
          "blurRadius": Infinity,
          "scrimHex": "#123",
          "scrimOpacity": -Infinity
        }
        """)
        let nanResult = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(nanJSON.utf8))
        let nanBG = try XCTUnwrap(nanResult.skin.background)
        XCTAssertEqual(nanBG.opacity, EdgeSkinBackground.defaultOpacity, accuracy: 1e-6)
        XCTAssertEqual(nanBG.blurRadius, EdgeSkinBackground.defaultBlurRadius, accuracy: 1e-6)
        XCTAssertEqual(nanBG.scrimHex, "#112233")
        XCTAssertEqual(nanBG.scrimOpacity, EdgeSkinBackground.defaultScrimOpacity, accuracy: 1e-6)

        // High vivid opacity up to 0.95 passes without clamping adjustments
        let vividJSON = sampleSkinJSON(backgroundFragment: """
        {
          "imagePath": "bg.webp",
          "opacity": 0.92,
          "scrimOpacity": 0.34
        }
        """)
        let vividResult = try EdgeSkinSanitizer.decodeSkinJSON(from: Data(vividJSON.utf8))
        let vividBG = try XCTUnwrap(vividResult.skin.background)
        XCTAssertEqual(vividBG.opacity, 0.92, accuracy: 1e-6)
        XCTAssertTrue(vividResult.adjustments.isEmpty)
    }

    @MainActor
    func testSkinBackgroundIntensityClampingAndPersistence() throws {
        let (defaults, suite) = try makeIsolatedDefaults("intensity")
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.skinBackgroundIntensity, 1.0, accuracy: 1e-6)
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinBackgroundIntensity"))
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinPanelOpacityOverride"))
        XCTAssertFalse(prefs.hasCustomOpacityOverrides)

        prefs.skinBackgroundIntensity = -0.25
        XCTAssertEqual(prefs.skinBackgroundIntensity, 0.0, accuracy: 1e-6)
        XCTAssertTrue(prefs.hasCustomOpacityOverrides)

        prefs.skinBackgroundIntensity = 2.0
        XCTAssertEqual(prefs.skinBackgroundIntensity, 1.20, accuracy: 1e-6)

        prefs.skinBackgroundIntensity = .nan
        XCTAssertEqual(prefs.skinBackgroundIntensity, 1.0, accuracy: 1e-6)

        prefs.skinBackgroundIntensity = 0.45
        XCTAssertEqual(prefs.skinBackgroundIntensity, 0.45, accuracy: 1e-6)

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.skinBackgroundIntensity, 0.45, accuracy: 1e-6)
    }

    @MainActor
    func testSkinPanelOpacityOverrideAndZeroWriteLivePreviews() throws {
        let (defaults, suite) = try makeIsolatedDefaults("panel-opacity")
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertNil(prefs.skinPanelOpacityOverride)
        XCTAssertEqual(prefs.effectiveSkinPanelOpacity(defaultOpacity: 0.86), 0.86, accuracy: 1e-6)
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinPanelOpacityOverride"))
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinBackgroundIntensity"))
        XCTAssertFalse(prefs.hasCustomOpacityOverrides)

        // Setting live-drag previews must update effective values WITHOUT writing to UserDefaults.
        prefs.liveSkinBackgroundIntensityPreview = 0.25
        prefs.liveSkinPanelOpacityPreview = 0.52
        XCTAssertEqual(prefs.effectiveSkinBackgroundIntensity, 0.25, accuracy: 1e-6)
        XCTAssertEqual(prefs.effectiveSkinPanelOpacity(defaultOpacity: 0.86), 0.52, accuracy: 1e-6)
        XCTAssertTrue(prefs.hasCustomOpacityOverrides)
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinBackgroundIntensity"))
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinPanelOpacityOverride"))

        // Clear live previews -> returns cleanly to defaults without writing to disk.
        prefs.liveSkinBackgroundIntensityPreview = nil
        prefs.liveSkinPanelOpacityPreview = nil
        XCTAssertEqual(prefs.effectiveSkinBackgroundIntensity, 1.0, accuracy: 1e-6)
        XCTAssertEqual(prefs.effectiveSkinPanelOpacity(defaultOpacity: 0.86), 0.86, accuracy: 1e-6)
        XCTAssertFalse(prefs.hasCustomOpacityOverrides)
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinBackgroundIntensity"))
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinPanelOpacityOverride"))

        // Clamping & persistence for skinPanelOpacityOverride
        prefs.skinPanelOpacityOverride = 0.15
        XCTAssertEqual(try XCTUnwrap(prefs.skinPanelOpacityOverride), 0.40, accuracy: 1e-6)

        prefs.skinPanelOpacityOverride = 1.50
        XCTAssertEqual(try XCTUnwrap(prefs.skinPanelOpacityOverride), 1.00, accuracy: 1e-6)

        prefs.skinPanelOpacityOverride = 0.64
        XCTAssertEqual(try XCTUnwrap(prefs.skinPanelOpacityOverride), 0.64, accuracy: 1e-6)
        XCTAssertEqual(prefs.effectiveSkinPanelOpacity(defaultOpacity: 0.86), 0.64, accuracy: 1e-6)
        XCTAssertTrue(prefs.hasCustomOpacityOverrides)

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(try XCTUnwrap(reloaded.skinPanelOpacityOverride), 0.64, accuracy: 1e-6)
        XCTAssertEqual(reloaded.effectiveSkinPanelOpacity(defaultOpacity: 0.86), 0.64, accuracy: 1e-6)

        // Reset restores defaults and removes override key
        reloaded.skinBackgroundIntensity = 0.30
        reloaded.liveSkinBackgroundIntensityPreview = 0.15
        reloaded.liveSkinPanelOpacityPreview = 0.48
        reloaded.resetOpacityOverrides()

        XCTAssertEqual(reloaded.skinBackgroundIntensity, 1.0, accuracy: 1e-6)
        XCTAssertNil(reloaded.skinPanelOpacityOverride)
        XCTAssertNil(reloaded.liveSkinBackgroundIntensityPreview)
        XCTAssertNil(reloaded.liveSkinPanelOpacityPreview)
        XCTAssertFalse(reloaded.hasCustomOpacityOverrides)
        XCTAssertNil(defaults.object(forKey: "EdgeDeck.skinPanelOpacityOverride"))
    }

    func testBackgroundPathSanitizerRejectsUnsafePathsAndDisallowedExtensions() throws {
        let disallowedPaths = [
            "../secret.png",
            "a/../../secret.png",
            "/etc/passwd.png",
            "\\windows\\bg.png",
            "https://evil.example/bg.png",
            "file:///tmp/bg.png",
            "bg.svg",
            "bg.sh",
            "bg.html",
            "bg\n.png",
            "./bg.png",
            "sub//bg.png",
            "._bg.png",
            "",
        ]
        for bad in disallowedPaths {
            XCTAssertNil(EdgeSkinBackground.sanitizeImagePath(bad), "Expected rejection for: \(bad)")
        }

        let allowedPaths = ["bg.png", "bg.WEBP", "walls/ocean.jpg", "a/b/c.jpeg", "photo.heic"]
        for good in allowedPaths {
            XCTAssertEqual(EdgeSkinBackground.sanitizeImagePath(good), good)
        }
    }

    func testResolveBackgroundImageURLRejectsSymlinksAndOversizedFiles() throws {
        let root = try makeTempRoot("resolve")
        defer { try? FileManager.default.removeItem(at: root) }

        let skinDir = root.appendingPathComponent("ocean-theme", isDirectory: true)
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)

        // Valid PNG
        let validImg = skinDir.appendingPathComponent("bg.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: validImg)

        let skin = try EdgeSkinSanitizer.decodeSkinJSON(
            from: Data(sampleSkinJSON(backgroundFragment: #"{"imagePath": "bg.png"}"#).utf8)
        ).skin
        let resolved = EdgeSkinSanitizer.resolveBackgroundImageURL(for: skin, in: skinDir)
        XCTAssertEqual(resolved?.lastPathComponent, "bg.png")

        // Symlink inside skin folder pointing outside
        let outsideImg = root.appendingPathComponent("outside.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: outsideImg)
        let symlinkImg = skinDir.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: symlinkImg, withDestinationURL: outsideImg)

        let symlinkSkin = try EdgeSkinSanitizer.decodeSkinJSON(
            from: Data(sampleSkinJSON(backgroundFragment: #"{"imagePath": "link.png"}"#).utf8)
        ).skin
        XCTAssertNil(EdgeSkinSanitizer.resolveBackgroundImageURL(for: symlinkSkin, in: skinDir))

        // Oversized (> 4 MB) image rejected
        let hugeImg = skinDir.appendingPathComponent("huge.png")
        try Data(repeating: 0xAA, count: EdgeSkinBackground.maxImageBytes + 1).write(to: hugeImg)
        let hugeSkin = try EdgeSkinSanitizer.decodeSkinJSON(
            from: Data(sampleSkinJSON(backgroundFragment: #"{"imagePath": "huge.png"}"#).utf8)
        ).skin
        XCTAssertNil(EdgeSkinSanitizer.resolveBackgroundImageURL(for: hugeSkin, in: skinDir))
    }

    @MainActor
    func testBundledRichSkinDiscoveryAndArchiveRoundtrip() throws {
        let root = try makeTempRoot("bundled")
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = try makeIsolatedDefaults("bundled")
        defer { defaults.removePersistentDomain(forName: suite) }

        let bundledRoot = root.appendingPathComponent("bundled-skins", isDirectory: true)
        let whaleDir = bundledRoot.appendingPathComponent("dsh-whale", isDirectory: true)
        try FileManager.default.createDirectory(at: whaleDir, withIntermediateDirectories: true)
        let whaleJSON = sampleSkinJSON(
            backgroundFragment: #"{"imagePath": "bg.png", "opacity": 0.44, "scrimOpacity": 0.56}"#,
            id: "dsh-whale"
        )
        try Data(whaleJSON.utf8).write(to: whaleDir.appendingPathComponent("skin.json"))
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: whaleDir.appendingPathComponent("bg.png"))

        let paths = EdgeAppPaths(baseURL: root.appendingPathComponent("AppSupport"), homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeSkinStore(paths: paths, preferences: prefs, bundledSearchRoots: [bundledRoot])

        XCTAssertEqual(store.bundledSkins.map(\.id), ["dsh-whale"])
        let whaleSkin = try XCTUnwrap(store.skin(for: "dsh-whale"))
        XCTAssertTrue(whaleSkin.isBuiltIn)
        XCTAssertEqual(store.backgroundImageURL(for: whaleSkin)?.lastPathComponent, "bg.png")

        // Bundled skin is read-only for deletion
        XCTAssertThrowsError(try store.deleteCustomSkin(id: "dsh-whale")) { err in
            XCTAssertEqual(err as? EdgeSkinError, .builtInSkinReadOnly("dsh-whale"))
        }

        // Export bundled skin as .edgedeckskin archive and re-import as custom skin copy
        let archiveURL = root.appendingPathComponent("dsh-whale.edgedeckskin")
        try store.exportSkinArchive(whaleSkin, to: archiveURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))

        let imported = try store.importSkinArchive(from: archiveURL)
        XCTAssertEqual(imported.id, "dsh-whale-custom")
        XCTAssertFalse(imported.isBuiltIn)
        XCTAssertNotNil(store.backgroundImageURL(for: imported))

        // Delete imported custom skin succeeds
        try store.deleteCustomSkin(id: imported.id)
        XCTAssertNil(store.skin(for: imported.id))
    }

    @MainActor
    func testSkinArchiveRejectsZipSlipSymlinkAndExecutable() throws {
        let root = try makeTempRoot("archive-sec")
        defer { try? FileManager.default.removeItem(at: root) }
        let (defaults, suite) = try makeIsolatedDefaults("archive-sec")
        defer { defaults.removePersistentDomain(forName: suite) }

        let paths = EdgeAppPaths(baseURL: root.appendingPathComponent("AppSupport"), homeDirectoryURL: root)
        let prefs = EdgeDeckPreferences(defaults: defaults)
        let store = EdgeSkinStore(paths: paths, preferences: prefs, bundledSearchRoots: [])

        // 1. Zip-Slip traversal entry
        let traversalZip = root.appendingPathComponent("traversal.edgedeckskin")
        try writeSyntheticZip(
            to: traversalZip,
            entries: [("../evil.png", Data([1, 2, 3]), 0o100644)]
        )
        XCTAssertThrowsError(try store.importSkinArchive(from: traversalZip)) { err in
            XCTAssertEqual(err as? EdgeSkinError, .archivePathTraversal("../evil.png"))
        }

        // 2. Symlink entry (S_IFLNK)
        let symlinkZip = root.appendingPathComponent("symlink.edgedeckskin")
        try writeSyntheticZip(
            to: symlinkZip,
            entries: [("bg.png", Data("/etc/passwd".utf8), 0o120777)]
        )
        XCTAssertThrowsError(try store.importSkinArchive(from: symlinkZip)) { err in
            XCTAssertEqual(err as? EdgeSkinError, .archiveSymlinkRejected("bg.png"))
        }

        // 3. Executable script entry
        let scriptZip = root.appendingPathComponent("script.edgedeckskin")
        try writeSyntheticZip(
            to: scriptZip,
            entries: [("payload.sh", Data("#!/bin/sh\necho hi\n".utf8), 0o100755)]
        )
        XCTAssertThrowsError(try store.importSkinArchive(from: scriptZip)) { err in
            XCTAssertEqual(err as? EdgeSkinError, .archiveExecutableRejected("payload.sh"))
        }

        // 4. Too many files (> 16)
        let manyZip = root.appendingPathComponent("many.edgedeckskin")
        let entries = (0..<17).map { ("img\($0).png", Data([1]), UInt32(0o100644)) }
        try writeSyntheticZip(to: manyZip, entries: entries)
        XCTAssertThrowsError(try store.importSkinArchive(from: manyZip)) { err in
            XCTAssertEqual(err as? EdgeSkinError, .archiveTooManyFiles(17))
        }
    }

    // Minimal store-only ZIP writer for deterministic Central Directory security tests.
    private func writeSyntheticZip(
        to url: URL,
        entries: [(name: String, content: Data, unixMode: UInt32)]
    ) throws {
        var data = Data()
        var centralDir = Data()

        func appendUInt16(_ buf: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            buf.append(Data(bytes: &le, count: 2))
        }
        func appendUInt32(_ buf: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            buf.append(Data(bytes: &le, count: 4))
        }

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let localOffset = UInt32(data.count)

            // Local file header
            appendUInt32(&data, 0x0403_4b50)
            appendUInt16(&data, 20)
            appendUInt16(&data, 0)
            appendUInt16(&data, 0)
            appendUInt16(&data, 0)
            appendUInt16(&data, 0)
            appendUInt32(&data, 0)
            appendUInt32(&data, UInt32(entry.content.count))
            appendUInt32(&data, UInt32(entry.content.count))
            appendUInt16(&data, UInt16(nameData.count))
            appendUInt16(&data, 0)
            data.append(nameData)
            data.append(entry.content)

            // Central directory header
            appendUInt32(&centralDir, 0x0201_4b50)
            appendUInt16(&centralDir, (3 << 8) | 20) // Unix creator
            appendUInt16(&centralDir, 20)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, 0)
            appendUInt32(&centralDir, UInt32(entry.content.count))
            appendUInt32(&centralDir, UInt32(entry.content.count))
            appendUInt16(&centralDir, UInt16(nameData.count))
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt16(&centralDir, 0)
            appendUInt32(&centralDir, entry.unixMode << 16)
            appendUInt32(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(data.count)
        let cdSize = UInt32(centralDir.count)
        data.append(centralDir)

        // End of central directory record
        appendUInt32(&data, 0x0605_4b50)
        appendUInt16(&data, 0)
        appendUInt16(&data, 0)
        appendUInt16(&data, UInt16(entries.count))
        appendUInt16(&data, UInt16(entries.count))
        appendUInt32(&data, cdSize)
        appendUInt32(&data, cdOffset)
        appendUInt16(&data, 0)

        try data.write(to: url, options: .atomic)
    }

    @MainActor
    func testTriEdgeSkinSetLoadingAndPerSideResolution() throws {
        let bundledRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("bundled-skins", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundledRoot.appendingPathComponent("tri-edge-sets.json").path))

        let (defaults, suite) = try makeIsolatedDefaults("triedge")
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempAppSupport = try makeTempRoot("triedge-appsupport")
        defer { try? FileManager.default.removeItem(at: tempAppSupport) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertTrue(prefs.triEdgeSkinLinkingEnabled)

        let paths = EdgeAppPaths(baseURL: tempAppSupport)
        let store = EdgeSkinStore(
            paths: paths,
            preferences: prefs,
            bundledSearchRoots: [bundledRoot]
        )

        XCTAssertGreaterThanOrEqual(store.triEdgeSets.count, 10)

        for selected in ["ninja-gale-spiral", "sasuke-susanoo-thunder", "kakashi-chidori-mist"] {
            store.selectSkin(id: selected)
            XCTAssertEqual(store.resolvedSkinID(for: .left), "ninja-gale-spiral")
            XCTAssertEqual(store.resolvedSkinID(for: .right), "sasuke-susanoo-thunder")
            XCTAssertEqual(store.resolvedSkinID(for: .top), "kakashi-chidori-mist")
        }

        prefs.triEdgeSkinLinkingEnabled = false
        store.selectSkin(id: "sasuke-susanoo-thunder")
        XCTAssertEqual(store.resolvedSkinID(for: .left), "sasuke-susanoo-thunder")
        XCTAssertEqual(store.resolvedSkinID(for: .right), "sasuke-susanoo-thunder")
        XCTAssertEqual(store.resolvedSkinID(for: .top), "sasuke-susanoo-thunder")
    }
}
