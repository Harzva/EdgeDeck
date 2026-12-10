import AppKit
import EdgeDeckCore
import SwiftUI
import XCTest
@testable import EdgeDeck

@MainActor
final class EdgePinnedIconResolutionTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var isolatedDefaults: UserDefaults!
    private var preferences: EdgeDeckPreferences!
    private var paths: EdgeAppPaths!

    override func setUp() async throws {
        // XCTestCase has no custom asynchronous setup; keep fixture creation on the main actor.
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-icon-resolution-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "io.edgedeck.tests.iconresolution.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: suiteName)!
        preferences = EdgeDeckPreferences(defaults: isolatedDefaults)
        paths = EdgeAppPaths(baseURL: tempRoot, homeDirectoryURL: tempRoot)
        try paths.ensureCoreDirectories()
    }

    override func tearDown() async throws {
        if let suiteName {
            isolatedDefaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Helpers

    private func writePNG(
        to url: URL,
        width: Int,
        height: Int,
        color: NSColor
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        ) else {
            XCTFail("Failed to allocate NSBitmapImageRep")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG data")
            return
        }
        try pngData.write(to: url, options: .atomic)
    }

    private func pixelDimensions(of image: NSImage) -> (width: Int, height: Int) {
        var rect = NSRect(origin: .zero, size: image.size)
        if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            return (cg.width, cg.height)
        }
        return (Int(image.size.width), Int(image.size.height))
    }

    private func sampleCenterRGB(of image: NSImage) -> (r: UInt8, g: UInt8, b: UInt8)? {
        var rect = NSRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let color = rep.colorAt(x: cg.width / 2, y: cg.height / 2)?.usingColorSpace(.deviceRGB) else {
            return nil
        }
        return (
            UInt8((color.redComponent * 255).rounded()),
            UInt8((color.greenComponent * 255).rounded()),
            UInt8((color.blueComponent * 255).rounded())
        )
    }

    private func installTestPack(
        id: String,
        name: String,
        entries: [EdgeLogoPackEntry],
        iconColor: NSColor
    ) throws {
        let packDir = paths.iconPackDirectory(for: id)
        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        for entry in entries {
            let iconURL = packDir.appendingPathComponent(entry.iconFile)
            try writePNG(to: iconURL, width: 256, height: 256, color: iconColor)
        }
        let definition = EdgeLogoPackDefinition(
            id: id,
            name: name,
            subtitle: "Test pack",
            version: "1.0.0",
            author: "Tests",
            category: "test",
            enabledByDefault: true,
            entries: entries,
            isBundled: false
        )
        let data = try JSONEncoder().encode(definition)
        try data.write(to: packDir.appendingPathComponent("pack.json"), options: .atomic)
    }

    // MARK: - Skin Background Cache Tests

    func testSkinBackgroundCacheDownsamplesAndInvalidatesOnFileEdit() throws {
        let skinID = "test-bg-skin"
        let skinDir = paths.skinDirectory(for: skinID)
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let bgURL = skinDir.appendingPathComponent("bg.png")
        try writePNG(to: bgURL, width: 1200, height: 2000, color: NSColor(deviceRed: 0.1, green: 0.2, blue: 0.9, alpha: 1))

        let skin = EdgeSkinDefinition(
            id: skinID,
            name: "Test BG Skin",
            isDark: true,
            palette: EdgeSkinPresets.obsidian.palette,
            background: EdgeSkinBackground(imagePath: "bg.png", opacity: 0.45, scrimHex: "#081126", scrimOpacity: 0.44)
        )
        let skinStore = EdgeSkinStore(paths: paths, preferences: preferences, bundledSearchRoots: [])
        _ = try skinStore.saveCustomSkin(skin)

        let memoryRegistry = EdgeMemoryRegistry()
        let cache = EdgeSkinBackgroundCache(memoryRegistry: memoryRegistry)

        // 1. Hardware downsampling respects maxPixelSize caps (640px background / 180px thumbnail).
        let bgImage = try XCTUnwrap(cache.backgroundImage(for: skin, skinStore: skinStore))
        let bgDims = pixelDimensions(of: bgImage)
        XCTAssertLessThanOrEqual(max(bgDims.width, bgDims.height), EdgeSkinBackgroundCache.backgroundMaxPixelSize)
        XCTAssertGreaterThan(bgDims.height, bgDims.width)
        let firstSample = try XCTUnwrap(sampleCenterRGB(of: bgImage))
        XCTAssertGreaterThan(firstSample.b, 180)
        XCTAssertLessThan(firstSample.r, 60)

        let thumbImage = try XCTUnwrap(cache.thumbnailImage(for: skin, skinStore: skinStore))
        let thumbDims = pixelDimensions(of: thumbImage)
        XCTAssertLessThanOrEqual(max(thumbDims.width, thumbDims.height), EdgeSkinBackgroundCache.thumbnailMaxPixelSize)

        // 2. Updating the image on disk (different size/mtime) invalidates cache automatically.
        try writePNG(to: bgURL, width: 1280, height: 1920, color: NSColor(deviceRed: 0.95, green: 0.15, blue: 0.15, alpha: 1))
        let futureDate = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: bgURL.path)

        let updatedImage = try XCTUnwrap(cache.backgroundImage(for: skin, skinStore: skinStore))
        let updatedSample = try XCTUnwrap(sampleCenterRGB(of: updatedImage))
        XCTAssertGreaterThan(updatedSample.r, 180)
        XCTAssertLessThan(updatedSample.b, 80)

        // 3. Skins without background return nil.
        XCTAssertNil(cache.backgroundImage(for: EdgeSkinPresets.obsidian, skinStore: skinStore))

        // 4. Memory reclaim purges cache cleanly without crashing.
        _ = memoryRegistry.reclaimIdleMemory()
        XCTAssertNotNil(cache.backgroundImage(for: skin, skinStore: skinStore))
    }

    // MARK: - Icon Cache Tests

    func testPinnedIconCacheDownsamplesLogoPackAndCustomIconsAndReclaims() throws {
        let iconURL = tempRoot.appendingPathComponent("sample-logo.png")
        try writePNG(to: iconURL, width: 512, height: 512, color: NSColor(deviceRed: 0.2, green: 0.8, blue: 0.4, alpha: 1))

        let memoryRegistry = EdgeMemoryRegistry()
        let iconCache = EdgePinnedIconCache(memoryRegistry: memoryRegistry)

        let packIcon = try XCTUnwrap(iconCache.logoPackIcon(at: iconURL))
        let packDims = pixelDimensions(of: packIcon)
        XCTAssertLessThanOrEqual(max(packDims.width, packDims.height), EdgePinnedIconCache.targetPixelDimension)

        let customIcon = try XCTUnwrap(iconCache.customIcon(at: iconURL.path))
        let customDims = pixelDimensions(of: customIcon)
        XCTAssertLessThanOrEqual(max(customDims.width, customDims.height), EdgePinnedIconCache.targetPixelDimension)

        // Missing path & directory return nil safely.
        XCTAssertNil(iconCache.customIcon(at: tempRoot.appendingPathComponent("does-not-exist.png").path))
        XCTAssertNil(iconCache.customIcon(at: tempRoot.path))

        // File update invalidates cache key automatically.
        try writePNG(to: iconURL, width: 400, height: 400, color: NSColor(deviceRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(4)],
            ofItemAtPath: iconURL.path
        )
        let refreshed = try XCTUnwrap(iconCache.logoPackIcon(at: iconURL))
        let refreshedSample = try XCTUnwrap(sampleCenterRGB(of: refreshed))
        XCTAssertGreaterThan(refreshedSample.r, 180)

        // Explicit purge & memory reclaim succeed cleanly.
        iconCache.purgeLogoPackIcons()
        _ = memoryRegistry.reclaimIdleMemory()
        XCTAssertNotNil(iconCache.logoPackIcon(at: iconURL))
    }

    // MARK: - Icon Resolution Cascade Tests

    func testResolutionCascadeCustomIconBeatsLogoPackAndSkipsFavicon() throws {
        let customIconURL = tempRoot.appendingPathComponent("my-custom-icon.png")
        try writePNG(to: customIconURL, width: 128, height: 128, color: .systemPurple)

        try installTestPack(
            id: "test-web-pack",
            name: "Test Web Pack",
            entries: [
                EdgeLogoPackEntry(
                    id: "bilibili",
                    name: "Bilibili",
                    iconFile: "icons/bilibili.png",
                    badgeStyle: EdgeLogoBadgeStyle(backgroundHex: "#0E222E", paddingRatio: 0.12, cornerStyle: "rounded"),
                    match: EdgeLogoMatchRule(domains: ["bilibili.com"], titleKeywords: ["bilibili"])
                ),
                EdgeLogoPackEntry(
                    id: "local-workbench",
                    name: "Local Workbench",
                    iconFile: "icons/local.png",
                    badgeStyle: EdgeLogoBadgeStyle(paddingRatio: 0.0, cornerStyle: "fullBleed"),
                    match: EdgeLogoMatchRule(pathKeywords: ["media-workbench"], titleKeywords: ["素材工作台"])
                ),
                EdgeLogoPackEntry(
                    id: "codex-cli",
                    name: "Codex CLI",
                    iconFile: "icons/codex.png",
                    match: EdgeLogoMatchRule(titleKeywords: ["codex"])
                ),
            ],
            iconColor: .systemBlue
        )

        let logoPackStore = EdgeLogoPackStore(
            paths: paths,
            preferences: preferences,
            bundledSearchRoots: []
        )
        let iconCache = EdgePinnedIconCache(memoryRegistry: EdgeMemoryRegistry())

        // 1. Web item matching Logo Pack -> resolves to .logoPack and skips network favicon fetch.
        let biliItem = EdgePinnedItem(
            kind: .webURL,
            title: "Bilibili 首页",
            target: "https://www.bilibili.com/",
            faviconURLString: "https://www.bilibili.com/favicon.ico"
        )
        let biliResolved = EdgePinnedIconResolution.resolve(
            item: biliItem,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        )
        if case let .logoPack(match) = biliResolved.resolution {
            XCTAssertEqual(match.packID, "test-web-pack")
            XCTAssertEqual(match.entry.id, "bilibili")
            XCTAssertNotNil(biliResolved.image)
        } else {
            XCTFail("Expected .logoPack resolution, got \(biliResolved.resolution)")
        }
        XCTAssertFalse(
            EdgePinnedIconResolution.shouldFetchNetworkFavicon(
                for: biliItem,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            )
        )

        // 2. Explicit customIconPath overrides Logo Pack and also skips network favicon fetch.
        let customBiliItem = EdgePinnedItem(
            kind: .webURL,
            title: "Bilibili 首页",
            target: "https://www.bilibili.com/",
            faviconURLString: "https://www.bilibili.com/favicon.ico",
            customIconPath: customIconURL.path
        )
        let customResolved = EdgePinnedIconResolution.resolve(
            item: customBiliItem,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        )
        XCTAssertEqual(customResolved.resolution, .customIcon(path: customIconURL.path))
        XCTAssertNotNil(customResolved.image)
        XCTAssertFalse(
            EdgePinnedIconResolution.shouldFetchNetworkFavicon(
                for: customBiliItem,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            )
        )

        // 3. Unmatched webURL falls through to .webFaviconOrMonogram and allows network favicon fetch.
        let unmatchedWeb = EdgePinnedItem(
            kind: .webURL,
            title: "Example Site",
            target: "https://example.org/docs",
            faviconURLString: "https://example.org/favicon.ico"
        )
        let unmatchedResolved = EdgePinnedIconResolution.resolve(
            item: unmatchedWeb,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        )
        XCTAssertEqual(unmatchedResolved.resolution, .webFaviconOrMonogram)
        XCTAssertTrue(
            EdgePinnedIconResolution.shouldFetchNetworkFavicon(
                for: unmatchedWeb,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            )
        )

        // 4. Local HTML & CLI Agent resolve via Logo Pack.
        let htmlItem = EdgePinnedItem(
            kind: .localHTML,
            title: "素材工作台",
            target: "/tmp/project/media-workbench/index.html"
        )
        if case let .logoPack(match) = EdgePinnedIconResolution.resolve(
            item: htmlItem,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        ).resolution {
            XCTAssertEqual(match.entry.id, "local-workbench")
        } else {
            XCTFail("Expected .localHTML to match Logo Pack")
        }

        let cliItem = EdgePinnedItem(
            kind: .cliAgent,
            title: "Codex",
            target: "/usr/local/bin/codex"
        )
        if case let .logoPack(match) = EdgePinnedIconResolution.resolve(
            item: cliItem,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        ).resolution {
            XCTAssertEqual(match.entry.id, "codex-cli")
        } else {
            XCTFail("Expected .cliAgent to match Logo Pack")
        }

        // 5. .application and .fileLink preserve native icons unless customIconPath is explicitly set.
        let appItem = EdgePinnedItem(
            kind: .application,
            title: "Bilibili",
            target: "/Applications/Bilibili.app"
        )
        XCTAssertEqual(
            EdgePinnedIconResolution.resolve(
                item: appItem,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            ).resolution,
            .nativeFileOrApp
        )

        let customAppItem = EdgePinnedItem(
            kind: .application,
            title: "Bilibili",
            target: "/Applications/Bilibili.app",
            customIconPath: customIconURL.path
        )
        XCTAssertEqual(
            EdgePinnedIconResolution.resolve(
                item: customAppItem,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            ).resolution,
            .customIcon(path: customIconURL.path)
        )

        let fileItem = EdgePinnedItem(
            kind: .fileLink,
            title: "素材工作台.md",
            target: "/tmp/media-workbench/notes.md"
        )
        XCTAssertEqual(
            EdgePinnedIconResolution.resolve(
                item: fileItem,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            ).resolution,
            .nativeFileOrApp
        )
    }

    func testReactiveToggleAndPackReorderUpdateResolutionImmediately() throws {
        try installTestPack(
            id: "pack-alpha",
            name: "Pack Alpha",
            entries: [
                EdgeLogoPackEntry(
                    id: "dsh-alpha",
                    name: "DSH Alpha",
                    iconFile: "icons/dsh.png",
                    match: EdgeLogoMatchRule(hostPorts: ["127.0.0.1:3080"])
                ),
            ],
            iconColor: .systemGreen
        )
        try installTestPack(
            id: "pack-beta",
            name: "Pack Beta",
            entries: [
                EdgeLogoPackEntry(
                    id: "dsh-beta",
                    name: "DSH Beta",
                    iconFile: "icons/dsh.png",
                    match: EdgeLogoMatchRule(hostPorts: ["localhost:3080"])
                ),
            ],
            iconColor: .systemOrange
        )

        let logoPackStore = EdgeLogoPackStore(
            paths: paths,
            preferences: preferences,
            bundledSearchRoots: []
        )
        let iconCache = EdgePinnedIconCache(memoryRegistry: EdgeMemoryRegistry())
        let item = EdgePinnedItem(
            kind: .webURL,
            title: "DeepSeek Harness",
            target: "http://127.0.0.1:3080/dashboard",
            faviconURLString: "http://127.0.0.1:3080/favicon.ico"
        )

        let initialRev = logoPackStore.revision
        if case let .logoPack(match) = EdgePinnedIconResolution.resolve(
            item: item,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        ).resolution {
            XCTAssertEqual(match.packID, "pack-alpha")
        } else {
            XCTFail("Expected pack-alpha initially")
        }

        // Move pack-beta above pack-alpha -> bumps revision and switches winning pack immediately.
        logoPackStore.movePack(id: "pack-beta", direction: -1)
        XCTAssertGreaterThan(logoPackStore.revision, initialRev)
        if case let .logoPack(match) = EdgePinnedIconResolution.resolve(
            item: item,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        ).resolution {
            XCTAssertEqual(match.packID, "pack-beta")
        } else {
            XCTFail("Expected pack-beta after priority reorder")
        }

        // Disable both packs -> falls back cleanly to .webFaviconOrMonogram and re-enables favicon fetch.
        logoPackStore.setPackEnabled("pack-alpha", enabled: false)
        logoPackStore.setPackEnabled("pack-beta", enabled: false)
        XCTAssertEqual(
            EdgePinnedIconResolution.resolve(
                item: item,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            ).resolution,
            .webFaviconOrMonogram
        )
        XCTAssertTrue(
            EdgePinnedIconResolution.shouldFetchNetworkFavicon(
                for: item,
                logoPackStore: logoPackStore,
                iconCache: iconCache
            )
        )

        // Re-enable pack-alpha -> immediately matches again without touching the pinned item.
        logoPackStore.setPackEnabled("pack-alpha", enabled: true)
        if case let .logoPack(match) = EdgePinnedIconResolution.resolve(
            item: item,
            logoPackStore: logoPackStore,
            iconCache: iconCache
        ).resolution {
            XCTAssertEqual(match.packID, "pack-alpha")
        } else {
            XCTFail("Expected pack-alpha after re-enable")
        }
    }

    // MARK: - Palette & Launch Argument Helpers

    func testSkinTokensAndLaunchArgumentsSupportBackgroundAndSkinMarketTab() {
        let skinWithBG = EdgeSkinDefinition(
            id: "custom-wallpaper",
            name: "Wallpaper",
            isDark: true,
            palette: EdgeSkinPresets.obsidian.palette,
            background: EdgeSkinBackground(
                imagePath: "bg.webp",
                opacity: 0.48,
                blurRadius: 0.0,
                scrimHex: "#081126",
                scrimOpacity: 0.44,
                contentMode: .fill,
                alignment: .bottom
            )
        )
        let tokens = EdgeChromePalette.tokens(for: skinWithBG)
        XCTAssertTrue(tokens.hasBackgroundImage)
        XCTAssertFalse(EdgeChromePalette.tokens(for: EdgeSkinPresets.obsidian).hasBackgroundImage)

        for alignment in EdgeSkinBackgroundAlignment.allCases {
            _ = EdgeChromePalette.swiftUIAlignment(for: alignment)
        }

        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedSkinMarketTab(["--snapshot-skins", "--skin-market-tab=logoPacks"]),
            .logoPacks
        )
        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedSkinMarketTab(["--snapshot-skins", "--skin-market-tab=skins"]),
            .skins
        )
        XCTAssertEqual(
            EdgeDeckLaunchArguments.requestedSkinMarketTab(["--skin-market-tab=logo-packs"]),
            .logoPacks
        )
        XCTAssertNil(EdgeDeckLaunchArguments.requestedSkinMarketTab(["--snapshot-skins"]))
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedDockTabRaw(["--dock-tab=web"]), "web")
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedDockTabRaw(["--dock-tab=workbench"]), "web")
        XCTAssertEqual(EdgeDeckLaunchArguments.requestedDockTabRaw(["--dock-tab=apps"]), "apps")
        XCTAssertNil(EdgeDeckLaunchArguments.requestedDockTabRaw(["--dock-tab=invalid"]))
    }
}
