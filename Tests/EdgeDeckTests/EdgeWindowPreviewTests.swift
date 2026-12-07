import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import XCTest
@testable import EdgeDeck

final class EdgeWindowPreviewTests: XCTestCase {
    func testWindowMustOverlapAnAttachedDisplay() {
        let displays = [
            CGRect(x: 0, y: 0, width: 1200, height: 800),
            CGRect(x: -800, y: 100, width: 800, height: 600)
        ]
        func included(_ frame: CGRect) -> Bool {
            EdgeScreenRecorderEngine.isOnCurrentDesktop(frame: frame, displayFrames: displays)
        }

        XCTAssertTrue(included(CGRect(x: -780, y: 200, width: 220, height: 200)))
        XCTAssertTrue(included(CGRect(x: -100, y: 300, width: 200, height: 200)))
        XCTAssertTrue(included(CGRect(x: 1199, y: 40, width: 200, height: 120)))
        XCTAssertFalse(included(CGRect(x: 1200, y: 40, width: 200, height: 120)))
        XCTAssertFalse(included(CGRect(x: 1400, y: 40, width: 200, height: 120)))
    }

    @MainActor
    func testPreviewsIdentifyTwoSameTitledWindowsByIDAndOwner() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw XCTSkip("The test runner has no screen capture grant.")
        }
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.accessory)
        defer { app.setActivationPolicy(previousPolicy) }
        let screen = try XCTUnwrap(NSScreen.main)
        func makeWindow(color: NSColor) -> NSWindow {
            let rect = NSRect(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20,
                              width: 180, height: 120)
            let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            window.title = "Preview fixture"
            window.backgroundColor = color
            window.orderFrontRegardless()
            window.displayIfNeeded()
            return window
        }
        let red = makeWindow(color: .red)
        let blue = makeWindow(color: .blue)
        defer {
            red.close()
            blue.close()
        }
        let redID = CGWindowID(red.windowNumber)
        let blueID = CGWindowID(blue.windowNumber)
        let pid = ProcessInfo.processInfo.processIdentifier
        // Wait for WindowServer to publish both fixture windows. Only their IDs are captured.
        var fixtures: [SCWindow] = []
        let deadline = ContinuousClock.now + .seconds(4)
        while fixtures.count != 2 && ContinuousClock.now < deadline {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            fixtures = content.windows.filter {
                $0.owningApplication?.processID == pid && ($0.windowID == redID || $0.windowID == blueID)
            }
            if fixtures.count != 2 { try await Task.sleep(for: .milliseconds(100)) }
        }
        XCTAssertEqual(Set(fixtures.map(\.windowID)), [redID, blueID])
        let source = EdgeWindowPreviewSource(windows: Dictionary(uniqueKeysWithValues: fixtures.map { ($0.windowID, $0) }))

        func row(_ id: CGWindowID, owner: pid_t) -> EdgeRecordableWindow {
            EdgeRecordableWindow(windowID: id, pid: owner, appName: "Fixture",
                                 windowTitle: "Preview fixture", frame: red.frame)
        }
        func sample(_ id: CGWindowID) async throws -> NSColor {
            let preview = await source.image(for: row(id, owner: pid))
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(preview))
            return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }
        let redPixel = try await sample(redID)
        let bluePixel = try await sample(blueID)
        XCTAssertGreaterThan(redPixel.redComponent - redPixel.blueComponent, 0.5)
        XCTAssertGreaterThan(bluePixel.blueComponent - bluePixel.redComponent, 0.5)
        let wrongOwner = await source.image(for: row(redID, owner: -1))
        XCTAssertNil(wrongOwner)
    }
}
