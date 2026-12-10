import AppKit
import XCTest
@testable import EdgeDeckCore

final class EdgeDisplayTopologyTests: XCTestCase {
    private func display(_ id: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                         main: Bool = false, visible: CGRect? = nil) -> EdgeDisplayDescriptor {
        EdgeDisplayDescriptor(id: id, name: id, frame: CGRect(x: x, y: y, width: w, height: h),
                              visibleFrame: visible, isPrimary: main)
    }

    func testHorizontalDualDisplaysUseOuterEdgesAndPrimaryTop() throws {
        let l = display("L", -1920, 0, 1920, 1080)
        let r = display("R", 0, 0, 2560, 1440, main: true)
        let t = EdgeDisplayTopology(displays: [r, l])
        XCTAssertEqual(t.placement(for: .left)?.display.id, "L")
        XCTAssertEqual(t.placement(for: .right)?.display.id, "R")
        XCTAssertEqual(t.placement(for: .top)?.display.id, "R")
        let left = try XCTUnwrap(t.placement(for: .left))
        XCTAssertEqual(left.sensorFrame(thickness: 4)?.minX, -1920)
        let right = try XCTUnwrap(t.placement(for: .right))
        XCTAssertEqual(right.sensorFrame(thickness: 4)?.maxX, 2560)
        XCTAssertFalse(left.hasSharedBoundary)
        XCTAssertEqual(t, EdgeDisplayTopology(displays: [l, r]))
    }

    func testFullSharedSeamDisablesHoverButRetainsManualBinding() throws {
        let l = display("L", -1920, 0, 1920, 1080)
        let r = display("R", 0, 0, 1920, 1080, main: true)
        let t = EdgeDisplayTopology(displays: [l, r])
        let p = try XCTUnwrap(t.placement(for: .left, displayID: "R"))
        XCTAssertEqual(p.display.id, "R")
        XCTAssertTrue(p.hasSharedBoundary)
        XCTAssertNil(p.sensorFrame(thickness: 4))
        XCTAssertFalse(p.isUsingFallback)
        XCTAssertNil(t.placement(for: .right, displayID: "L")?.sensorFrame(thickness: 4))
    }

    func testPartialOverlapOnlyUsesExposedSegmentAndNotDockInsets() throws {
        let l = display("L", -1200, 300, 1200, 600)
        let r = display("R", 0, 0, 1600, 1200, main: true,
                        visible: CGRect(x: 0, y: 35, width: 1600, height: 1135))
        let t = EdgeDisplayTopology(displays: [l, r])
        let p = try XCTUnwrap(t.placement(for: .left, displayID: "R"))
        XCTAssertEqual(p.exposedIntervals, [0...300, 900...1200])
        let sensor = try XCTUnwrap(p.sensorFrame(thickness: 5))
        XCTAssertGreaterThanOrEqual(sensor.minY, 900)
        XCTAssertLessThanOrEqual(sensor.maxY, 1170)
        XCTAssertFalse(sensor.intersects(CGRect(x: 0, y: 300, width: 5, height: 600)))
    }

    func testUpperDisplayBlocksLowerTopAndAutomaticTopFallsBack() throws {
        let lower = display("lower", 0, 0, 1600, 900, main: true)
        let upper = display("upper", 0, 900, 1600, 900)
        let t = EdgeDisplayTopology(displays: [lower, upper])
        XCTAssertEqual(t.placement(for: .top)?.display.id, "upper")
        let manual = try XCTUnwrap(t.placement(for: .top, displayID: "lower"))
        XCTAssertNil(manual.triggerVisibleFrame)
        XCTAssertFalse(manual.permitsTopStrip(CGRect(x: 600, y: 860, width: 400, height: 40)))
    }

    func testLShapeAndPartialTopStripSafety() throws {
        let primary = display("main", 0, 0, 2000, 1200, main: true)
        let upperRight = display("upper-right", 1100, 1200, 900, 900)
        let t = EdgeDisplayTopology(displays: [primary, upperRight])
        XCTAssertEqual(t.placement(for: .top)?.display.id, "main")
        let p = try XCTUnwrap(t.placement(for: .top))
        XCTAssertEqual(p.exposedIntervals, [0...1100])
        XCTAssertTrue(p.permitsTopStrip(CGRect(x: 500, y: 1160, width: 400, height: 40)))
        XCTAssertFalse(p.permitsTopStrip(CGRect(x: 950, y: 1160, width: 400, height: 40)))
        XCTAssertLessThanOrEqual(try XCTUnwrap(p.sensorFrame(thickness: 4)).maxX, 1100)
    }

    func testDisconnectedBindingFallsBackThenRestoresOnReconnect() {
        let main = display("main", 0, 0, 1920, 1080, main: true)
        let extra = display("extra", 1920, 0, 1920, 1080)
        let offline = EdgeDisplayTopology(displays: [main])
        XCTAssertEqual(offline.placement(for: .left, displayID: "extra")?.display.id, "main")
        XCTAssertEqual(offline.placement(for: .left, displayID: "extra")?.requestedDisplayID, "extra")
        XCTAssertEqual(offline.placement(for: .left, displayID: "extra")?.isUsingFallback, true)
        let online = EdgeDisplayTopology(displays: [main, extra])
        XCTAssertEqual(online.placement(for: .left, displayID: "extra")?.display.id, "extra")
        XCTAssertEqual(online.placement(for: .left, displayID: "extra")?.isUsingFallback, false)
    }

    func testMirrorsAndNoDisplays() {
        let main = display("main", 0, 0, 1440, 900, main: true)
        let mirror = display("mirror", 0, 0, 1440, 900)
        let t = EdgeDisplayTopology(displays: [mirror, main])
        XCTAssertEqual(t.displays.map(\.id), ["main"])
        XCTAssertNotNil(t.placement(for: .left)?.sensorFrame(thickness: 3))
        XCTAssertNil(EdgeDisplayTopology(displays: []).placement(for: .left))
    }

    func testNoCrossMonitorSlideEvenAcrossAGap() {
        let l = display("L", 0, 0, 1200, 900)
        let r = display("R", 1250, 0, 1200, 900)
        let t = EdgeDisplayTopology(displays: [l, r])
        XCTAssertFalse(t.placement(for: .right, displayID: "L")?.hasSharedBoundary ?? true)
        XCTAssertTrue(t.intersectsOtherDisplay(CGRect(x: 870, y: 0, width: 650, height: 800), excluding: "L"))
        XCTAssertFalse(t.intersectsOtherDisplay(CGRect(x: 0, y: 0, width: 500, height: 800), excluding: "L"))
    }

    @MainActor
    func testBindingPersistenceDoesNotEnableOrModifyOtherSides() throws {
        let suite = "EdgeDisplayTopologyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = EdgeDeckPreferences(defaults: defaults)
        p.setSideEnabled(.left, enabled: false)
        let before = p.sideConfigs
        p.setDisplayBinding(for: .left, displayID: "offline-display")
        p.setDisplayBinding(for: .top, displayID: "main")
        XCTAssertEqual(p.sideConfigs, before)
        let restored = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(restored.displayBinding(for: .left), "offline-display")
        XCTAssertEqual(restored.displayBinding(for: .top), "main")
        XCTAssertFalse(restored.config(for: .left).enabled)
        restored.setDisplayBinding(for: .left, displayID: nil)
        XCTAssertNil(EdgeDeckPreferences(defaults: defaults).displayBinding(for: .left))
    }

    @MainActor
    func testManagerUsesPhysicalScreenAndDoesNotFollowMouse() throws {
        let manager = EdgeDisplayTopologyManager.shared
        manager.refresh()
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("No window server") }
        let p = try XCTUnwrap(manager.placement(for: .left, preferences: nil))
        let screen = try XCTUnwrap(manager.screen(for: .left, preferences: nil))
        XCTAssertEqual(p.display.frame, screen.frame)
        XCTAssertEqual(p.display.visibleFrame, screen.visibleFrame)
        XCTAssertEqual(manager.placement(for: .left, preferences: nil), p)
    }
}
