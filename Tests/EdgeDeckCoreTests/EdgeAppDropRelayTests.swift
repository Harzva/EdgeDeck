import AppKit
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeAppDropRelayTests: XCTestCase {
    func testPasteboardExtractorSupportsImagesAndFilePromises() {
        let supported = Set(EdgePasteboardDropExtractor.supportedTypes.map(\.rawValue))
        XCTAssertTrue(supported.contains(NSPasteboard.PasteboardType.png.rawValue))
        XCTAssertTrue(supported.contains(NSPasteboard.PasteboardType.tiff.rawValue))
        XCTAssertTrue(supported.contains("public.jpeg"))
        XCTAssertTrue(supported.contains("public.heic"))
        XCTAssertTrue(supported.contains("org.webmproject.webp"))
        XCTAssertTrue(supported.contains("NSFilenamesPboardType"))
        for promised in NSFilePromiseReceiver.readableDraggedTypes {
            XCTAssertTrue(supported.contains(promised), "Missing promised type \(promised)")
        }
    }

    func testStrategyClassificationAndResolutionMatrix() {
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.classifyApp(
                appName: "Claude",
                bundleIdentifier: "com.anthropic.claudefordesktop"
            ),
            .chatOrAIAgent
        )
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.classifyApp(
                appName: "Cursor",
                bundleIdentifier: "com.todesktop.230313mzl4w4u92"
            ),
            .codeEditorIDE
        )
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.classifyApp(
                appName: "Preview",
                bundleIdentifier: "com.apple.Preview"
            ),
            .generalApp
        )

        let claudeTarget = EdgeAppDropTargetDescriptor(
            id: "claude",
            appName: "Claude",
            appPath: "/Applications/Claude.app",
            bundleIdentifier: "com.anthropic.claudefordesktop"
        )
        let cursorTarget = EdgeAppDropTargetDescriptor(
            id: "cursor",
            appName: "Cursor",
            appPath: "/Applications/Cursor.app",
            bundleIdentifier: "com.cursor.ide"
        )
        let previewTarget = EdgeAppDropTargetDescriptor(
            id: "preview",
            appName: "Preview",
            appPath: "/System/Applications/Preview.app",
            bundleIdentifier: "com.apple.Preview"
        )

        let singleImage = EdgeAppDropPayload(
            fileURLs: [URL(fileURLWithPath: "/tmp/shot.png")],
            normalizedPNGData: Data([0x89, 0x50, 0x4E, 0x47]),
            normalizedTIFFData: Data([0x49, 0x49, 0x2A, 0x00]),
            directoryFlags: [false]
        )
        XCTAssertTrue(singleImage.isSingleStaticImage)

        // Chat / AI Agent: image -> activateAndPaste when AX trusted, activateAndCopyOnly without AX
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: claudeTarget,
                payload: singleImage,
                isAccessibilityTrusted: true
            ),
            .activateAndPaste
        )
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: claudeTarget,
                payload: singleImage,
                isAccessibilityTrusted: false
            ),
            .activateAndCopyOnly
        )

        // Chat / AI Agent: folder -> nativeOpenFiles even when AX trusted
        let folderPayload = EdgeAppDropPayload(
            fileURLs: [URL(fileURLWithPath: "/tmp/my-project")],
            directoryFlags: [true]
        )
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: claudeTarget,
                payload: folderPayload,
                isAccessibilityTrusted: true
            ),
            .nativeOpenFiles
        )

        // IDE: single image -> activateAndPaste with AX, nativeOpenFiles without AX; code file -> nativeOpenFiles
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: cursorTarget,
                payload: singleImage,
                isAccessibilityTrusted: true
            ),
            .activateAndPaste
        )
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: cursorTarget,
                payload: singleImage,
                isAccessibilityTrusted: false
            ),
            .nativeOpenFiles
        )
        let swiftFilePayload = EdgeAppDropPayload(
            fileURLs: [URL(fileURLWithPath: "/tmp/main.swift")],
            directoryFlags: [false]
        )
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: cursorTarget,
                payload: swiftFilePayload,
                isAccessibilityTrusted: true
            ),
            .nativeOpenFiles
        )

        // General App (Preview): image -> nativeOpenFiles; pure text -> activateAndPaste / activateAndCopyOnly
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: previewTarget,
                payload: singleImage,
                isAccessibilityTrusted: true
            ),
            .nativeOpenFiles
        )
        let textOnlyPayload = EdgeAppDropPayload(strings: ["hello from edgedeck"])
        XCTAssertEqual(
            EdgeAppDropStrategyResolver.resolve(
                target: previewTarget,
                payload: textOnlyPayload,
                isAccessibilityTrusted: true
            ),
            .activateAndPaste
        )
    }

    func testSingleImagePasteboardWritesOnlyPNGAndTIFFNeverFileURL() throws {
        let img = NSImage(size: NSSize(width: 12, height: 12))
        img.lockFocus()
        NSColor.systemTeal.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 12, height: 12)).fill()
        img.unlockFocus()

        let rawTIFF = try XCTUnwrap(img.tiffRepresentation)
        let normalized = try XCTUnwrap(EdgeAppDropStaging.normalizeImageData(rawTIFF))
        XCTAssertFalse(normalized.isAnimatedGIF)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-single-\(UUID().uuidString).png")
        try normalized.png.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let singlePayload = EdgeAppDropPayload(
            fileURLs: [tempFile],
            normalizedPNGData: normalized.png,
            normalizedTIFFData: normalized.tiff,
            directoryFlags: [false]
        )
        XCTAssertTrue(singlePayload.isSingleStaticImage)

        let singlePlan = EdgeAppDropRelay.pasteboardPlan(for: singlePayload)
        XCTAssertEqual(
            singlePlan.declaredTypeRawValues,
            [NSPasteboard.PasteboardType.png.rawValue, NSPasteboard.PasteboardType.tiff.rawValue]
        )
        XCTAssertFalse(
            singlePlan.declaredTypeRawValues.contains(NSPasteboard.PasteboardType.fileURL.rawValue),
            "Single static image MUST NOT write .fileURL to prevent duplicate paste in Electron/Chromium apps"
        )

        let pboard = NSPasteboard(name: NSPasteboard.Name("io.edgedeck.test.single.\(UUID().uuidString)"))
        defer { pboard.releaseGlobally() }
        if EdgeAppDropRelay.writePayloadToPasteboard(singlePayload, into: pboard) {
            let itemTypes = Set((pboard.pasteboardItems?.first?.types ?? []).map(\.rawValue))
            XCTAssertTrue(itemTypes.contains(NSPasteboard.PasteboardType.png.rawValue))
            XCTAssertTrue(itemTypes.contains(NSPasteboard.PasteboardType.tiff.rawValue))
            XCTAssertFalse(
                itemTypes.contains(NSPasteboard.PasteboardType.fileURL.rawValue),
                "Single static image MUST NOT write .fileURL to prevent duplicate paste in Electron/Chromium apps"
            )
        }

        // Multi-file payload MUST write .fileURL objects
        let secondFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-second-\(UUID().uuidString).png")
        try normalized.png.write(to: secondFile)
        defer { try? FileManager.default.removeItem(at: secondFile) }

        let multiPayload = EdgeAppDropPayload(
            fileURLs: [tempFile, secondFile],
            directoryFlags: [false, false]
        )
        XCTAssertFalse(multiPayload.isSingleStaticImage)
        XCTAssertEqual(
            EdgeAppDropRelay.pasteboardPlan(for: multiPayload).declaredTypeRawValues,
            [NSPasteboard.PasteboardType.fileURL.rawValue]
        )
        if EdgeAppDropRelay.writePayloadToPasteboard(multiPayload, into: pboard) {
            let readURLs = pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] ?? []
            XCTAssertEqual(readURLs.count, 2)
        }
    }

    func testVolatileWeChatStagingAnd24HourLazyCleanup() throws {
        let fm = FileManager.default
        let sandboxRoot = fm.temporaryDirectory
            .appendingPathComponent("edgedeck-relay-test-\(UUID().uuidString)", isDirectory: true)
        let relayDir = sandboxRoot.appendingPathComponent("DropRelay", isDirectory: true)
        let fakeWeChatDir = sandboxRoot
            .appendingPathComponent("com.tencent.xinWeChat/Data/xwechat_files/msg/image", isDirectory: true)
        try fm.createDirectory(at: relayDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeWeChatDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandboxRoot) }

        let expiredFile = relayDir.appendingPathComponent("old-staged.png")
        try Data("expired".utf8).write(to: expiredFile)
        let twoDaysAgo = Date().addingTimeInterval(-48 * 3600)
        try fm.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: expiredFile.path)

        let freshFile = relayDir.appendingPathComponent("fresh-staged.png")
        try Data("fresh".utf8).write(to: freshFile)

        let sourceWeChatImage = fakeWeChatDir.appendingPathComponent("wx_camera_01.jpg")
        try Data("wechat-bytes".utf8).write(to: sourceWeChatImage)

        XCTAssertTrue(EdgeAppDropStaging.isVolatilePath(sourceWeChatImage.path))
        let stagedURL = EdgeAppDropStaging.stageIfVolatile(sourceWeChatImage, relayDirectory: relayDir)

        XCTAssertNotEqual(stagedURL.standardizedFileURL.path, sourceWeChatImage.standardizedFileURL.path)
        XCTAssertTrue(EdgeAppDropStaging.isManagedDropRelayFile(stagedURL, relayDirectory: relayDir))
        XCTAssertEqual(try Data(contentsOf: stagedURL), Data("wechat-bytes".utf8))
        XCTAssertFalse(fm.fileExists(atPath: expiredFile.path), "Expired >24h staged file should be pruned lazily")
        XCTAssertTrue(fm.fileExists(atPath: freshFile.path), "Fresh <24h staged file should remain intact")
    }

    @MainActor
    func testTargetCoordinatorViewportClippingAndSpringLoadLifecycle() async throws {
        var springLoadedTargets: [String] = []
        let coordinator = EdgeAppDropTargetCoordinator { target in
            springLoadedTargets.append(target.id)
        }
        coordinator.springLoadDelayNanoseconds = 35_000_000 // 35ms for fast deterministic unit test

        let visibleApp = EdgeAppDropTargetDescriptor(
            id: "visible-claude",
            appName: "Claude",
            appPath: "/Applications/Claude.app"
        )
        let scrolledOffApp = EdgeAppDropTargetDescriptor(
            id: "offscreen-chatgpt",
            appName: "ChatGPT",
            appPath: "/Applications/ChatGPT.app"
        )
        let compactRailApp = EdgeAppDropTargetDescriptor(
            id: "rail-cursor",
            appName: "Cursor",
            appPath: "/Applications/Cursor.app"
        )

        let viewport = CGRect(x: 0, y: 120, width: 328, height: 400)
        coordinator.syncTargets(
            [
                EdgeAppDropRegisteredFrame(
                    descriptor: visibleApp,
                    frame: CGRect(x: 10, y: 150, width: 300, height: 46),
                    clipsToScrollViewport: true
                ),
                EdgeAppDropRegisteredFrame(
                    descriptor: scrolledOffApp,
                    frame: CGRect(x: 10, y: 40, width: 300, height: 46),
                    clipsToScrollViewport: true
                ),
                EdgeAppDropRegisteredFrame(
                    descriptor: compactRailApp,
                    frame: CGRect(x: 4, y: 50, width: 48, height: 40),
                    clipsToScrollViewport: false
                ),
            ],
            scrollViewport: viewport
        )

        // Offscreen scrolled row inside header area must be clipped out
        XCTAssertNil(coordinator.target(at: CGPoint(x: 120, y: 60)))
        // Non-clipped compact switcher rail icon outside scroll viewport still hits
        XCTAssertEqual(coordinator.target(at: CGPoint(x: 24, y: 65))?.id, "rail-cursor")

        // Hover visible row -> before 35ms springLoadedTargetID is nil; after 55ms it fires
        XCTAssertEqual(coordinator.updateDragLocation(CGPoint(x: 80, y: 170))?.id, "visible-claude")
        XCTAssertEqual(coordinator.hoveredTarget?.id, "visible-claude")
        XCTAssertNil(coordinator.springLoadedTargetID)

        try await Task.sleep(nanoseconds: 65_000_000)
        XCTAssertEqual(coordinator.springLoadedTargetID, "visible-claude")
        XCTAssertEqual(springLoadedTargets, ["visible-claude"])

        // Leaving row cancels & clears state cleanly
        coordinator.endDragSession()
        XCTAssertNil(coordinator.hoveredTarget)
        XCTAssertNil(coordinator.springLoadedTargetID)
    }
}
