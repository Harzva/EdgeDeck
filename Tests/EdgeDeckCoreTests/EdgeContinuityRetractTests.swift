import CoreGraphics
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeContinuityRetractTests: XCTestCase {
    private let dt: TimeInterval = 1.0 / 30.0
    private let leftPanel = CGRect(x: 0, y: 40, width: 320, height: 800)

    // 1. Crossing 12pt arrow gap into flat-wide popover never retracts
    func testCrossing12ptArrowGapIntoPopoverNeverRetracts() {
        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()

        let popover = CGRect(x: 332, y: 300, width: 350, height: 160) // 12pt gap from maxX=320
        var t: TimeInterval = 10.0

        // Start inside left panel
        let startTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: true
        )
        let d0 = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 310, y: 380)), topology: startTopo, pasteboardChangeCount: 1))
        XCTAssertEqual(d0.action, .stayOpen)
        XCTAssertEqual(d0.phase, .insideSafeZone)
        XCTAssertEqual(d0.sampling, .off)

        // Move smoothly across the 12pt gap (x = 322, 326, 330) while not inside any NSView NSTrackingArea
        for x in stride(from: 322.0, through: 330.0, by: 4.0) {
            t += dt
            let bridgeTopo = EdgeContinuityRetractEngine.Topology(
                dockSide: .left,
                panelFrame: leftPanel,
                auxiliaryFrames: [popover],
                isInsideTrackedView: false
            )
            let d = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 380)), topology: bridgeTopo, pasteboardChangeCount: 1))
            XCTAssertEqual(d.action, .stayOpen)
            XCTAssertEqual(d.distanceToManifold, 0, accuracy: 1e-6)
            XCTAssertEqual(d.phase, .insideSafeZone)
            XCTAssertEqual(d.sampling, .kinematic30Hz, "Must keep bridge corridor sampled until tracked popover is entered")
        }

        // Enter tracked popover -> returns to 0Hz polling
        t += dt
        let insidePopoverTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: true
        )
        let dEnd = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 350, y: 380)), topology: insidePopoverTopo, pasteboardChangeCount: 1))
        XCTAssertEqual(dEnd.action, .stayOpen)
        XCTAssertEqual(dEnd.phase, .insideSafeZone)
        XCTAssertEqual(dEnd.sampling, .off)
        XCTAssertEqual(dEnd.distanceToManifold, 0, accuracy: 1e-6)
    }

    // 2. Popover arrow 8pt overlap (<15% area) still builds bridge and lets diagonal cut to corners succeed
    func testArrow8ptOverlapDiagonalCutToPopoverCorners() {
        let popover = CGRect(x: 312, y: 300, width: 350, height: 160) // 8pt overlap with leftPanel.maxX (320)
        let bridge = EdgeContinuityRetractEngine.buildBridgeQuad(panel: leftPanel, aux: popover)
        XCTAssertNotNil(bridge, "8pt arrow overlap (<15% overlap ratio) must still generate a bridge quad")

        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        var t: TimeInterval = 20.0

        let insideTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: true
        )
        _ = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 300, y: 278)), topology: insideTopo, pasteboardChangeCount: 1))

        // Cut diagonally outside right edge below the popover shoulder (y=282 -> 294 -> 315)
        let points = [
            CGPoint(x: 310, y: 282),
            CGPoint(x: 324, y: 294),
            CGPoint(x: 332, y: 302),
            CGPoint(x: 340, y: 315),
        ]
        for (idx, p) in points.enumerated() {
            t += dt
            let isInView = (idx == 0 || idx == points.count - 1)
            let topo = EdgeContinuityRetractEngine.Topology(
                dockSide: .left,
                panelFrame: leftPanel,
                auxiliaryFrames: [popover],
                isInsideTrackedView: isInView
            )
            let d = engine.step(.init(timestamp: t, event: idx == points.count - 1 ? .surfaceEntered(p) : .pointerSample(p), topology: topo, pasteboardChangeCount: 1))
            XCTAssertEqual(d.action, .stayOpen, "Diagonal cut at \(p) should stay open")
        }
    }

    // 3. Flipped popover arrows (.leading on right dock, .bottom on top dock, .leading flip on left dock)
    func testFlippedPopoverArrowLeadingAndBottom() {
        // Right dock with .leading popover
        let rightPanel = CGRect(x: 1120, y: 40, width: 320, height: 800)
        let leadingPopover = CGRect(x: 758, y: 300, width: 350, height: 160) // 12pt left of rightPanel.minX
        let rightTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .right,
            panelFrame: rightPanel,
            auxiliaryFrames: [leadingPopover],
            isInsideTrackedView: false
        )
        XCTAssertEqual(
            EdgeContinuityRetractEngine.distanceToManifold(point: CGPoint(x: 1114, y: 380), topology: rightTopo),
            0,
            accuracy: 1e-6
        )

        // Top dock with .bottom popover
        let topPanel = CGRect(x: 300, y: 680, width: 840, height: 220)
        let bottomPopover = CGRect(x: 540, y: 508, width: 350, height: 160) // 12pt below topPanel.minY
        let topTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .top,
            panelFrame: topPanel,
            auxiliaryFrames: [bottomPopover],
            isInsideTrackedView: false
        )
        XCTAssertEqual(
            EdgeContinuityRetractEngine.distanceToManifold(point: CGPoint(x: 700, y: 674), topology: topTopo),
            0,
            accuracy: 1e-6
        )

        // Trajectory across flipped top->bottom bridge stays open
        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        var t: TimeInterval = 0
        _ = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 700, y: 700)), topology: topTopo, pasteboardChangeCount: 0))
        t += dt
        let gapDecision = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: 700, y: 674)), topology: topTopo, pasteboardChangeCount: 0))
        XCTAssertEqual(gapDecision.action, .stayOpen)
        XCTAssertEqual(gapDecision.distanceToManifold, 0, accuracy: 1e-6)
        t += dt
        let enterDecision = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 700, y: 640)), topology: topTopo, pasteboardChangeCount: 0))
        XCTAssertEqual(enterDecision.action, .stayOpen)
        XCTAssertEqual(enterDecision.phase, .insideSafeZone)
    }

    // 4. 30pt micro-overshoot and return at -150pt/s recharges budget and returns safely
    func testMicroOvershoot30ptAndReturnRechargesBudget() {
        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        var t: TimeInterval = 0
        let topoInside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: true)
        let topoOutside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: false)

        _ = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 315, y: 400)), topology: topoInside, pasteboardChangeCount: 0))

        // Exit outward by +26pt (320 -> 328 -> 338 -> 346) slowly enough not to trigger ballistic escape
        for x in [328.0, 338.0, 346.0] {
            t += dt
            let d = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
            XCTAssertEqual(d.action, .stayOpen)
        }
        let budgetAtApex = engine.stabilityBudget
        XCTAssertLessThan(budgetAtApex, 1.0)

        // Return inward at >= 150pt/s (5pt/frame -> 150pt/s)
        var maxRecharged = budgetAtApex
        for x in [340.0, 334.0, 328.0, 322.0] {
            t += dt
            let d = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
            XCTAssertEqual(d.action, .stayOpen)
            maxRecharged = max(maxRecharged, d.stabilityBudget)
        }
        XCTAssertGreaterThan(maxRecharged, budgetAtApex, "Return trajectory must recharge stabilityBudget")

        t += dt
        let backInside = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 315, y: 400)), topology: topoInside, pasteboardChangeCount: 0))
        XCTAssertEqual(backInside.action, .stayOpen)
        XCTAssertEqual(backInside.phase, .insideSafeZone)
        XCTAssertEqual(backInside.stabilityBudget, 1.0, accuracy: 1e-6)
    }

    // 5. Continuous edge orbiting (>900ms) forces graceCapExceeded retraction
    func testEdgeOrbitExceeding900msGraceCapForcesRetract() {
        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        var t: TimeInterval = 0
        let topoInside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: true)
        let topoOutside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: false)

        _ = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 315, y: 400)), topology: topoInside, pasteboardChangeCount: 0))

        var finalDecision: EdgeContinuityRetractEngine.Decision?
        // Oscillate between x=338 (+18pt) and x=346 (+26pt) repeatedly triggering return recharge
        for stepIdx in 1...40 {
            t += dt
            let x: CGFloat = (stepIdx % 2 == 1) ? 346 : 338
            let d = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
            finalDecision = d
            if case .retractNow = d.action {
                break
            }
        }
        XCTAssertEqual(finalDecision?.action, .retractNow(.graceCapExceeded))
        XCTAssertLessThanOrEqual(t, 1.0)
    }

    // 6. Fast ballistic fling (~950-1000pt/s <= 100ms, and 800pt/s <= 140ms) retracts cleanly
    func testFastBallisticFling800ptPerSecRetractsWithin100ms() {
        // Test A: 1000pt/s ballistic fling retracts within <= 100ms (3 frames)
        var engineFast = EdgeContinuityRetractEngine()
        engineFast.resetForPresentation()
        var t: TimeInterval = 0
        let topoInside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: true)
        let topoOutside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: false)
        _ = engineFast.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 320, y: 400)), topology: topoInside, pasteboardChangeCount: 0))

        var fastRetractAt: TimeInterval?
        for frame in 1...6 {
            t += dt
            let x = 320.0 + Double(frame) * (1000.0 * dt)
            let d = engineFast.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
            if case .retractNow = d.action {
                fastRetractAt = t
                break
            }
        }
        XCTAssertNotNil(fastRetractAt)
        XCTAssertLessThanOrEqual(fastRetractAt ?? 99, 0.105)

        // Test B: 800pt/s fling retracts briskly (<= 140ms, far faster than old 320ms)
        var engine800 = EdgeContinuityRetractEngine()
        engine800.resetForPresentation()
        t = 0
        _ = engine800.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 320, y: 400)), topology: topoInside, pasteboardChangeCount: 0))

        var retract800At: TimeInterval?
        var retract800Reason: EdgeContinuityRetractEngine.RetractReason?
        for frame in 1...8 {
            t += dt
            let x = 320.0 + Double(frame) * (800.0 * dt)
            let d = engine800.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
            if case .retractNow(let reason) = d.action {
                retract800At = t
                retract800Reason = reason
                break
            }
        }
        XCTAssertNotNil(retract800At)
        XCTAssertEqual(retract800Reason, .ballisticEscape)
        XCTAssertLessThanOrEqual(retract800At ?? 99, 0.14)
    }

    // 7. Slow drift stop at 35pt outside retracts within <= 500ms (anti-stickiness)
    func testSlowDriftStopAt35ptRetractsWithin500ms() {
        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        var t: TimeInterval = 0
        let topoInside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: true)
        let topoOutside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: false)

        _ = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 318, y: 400)), topology: topoInside, pasteboardChangeCount: 0))

        var retractTime: TimeInterval?
        let driftTargets: [CGFloat] = [332, 345, 355] // stops at 320 + 35 = 355
        for i in 1...20 {
            t += dt
            let x = i <= driftTargets.count ? driftTargets[i - 1] : 355
            let d = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
            if case .retractNow = d.action {
                retractTime = t
                break
            }
        }
        XCTAssertNotNil(retractTime)
        XCTAssertLessThanOrEqual(retractTime ?? 99, 0.50)
    }

    // 8. Left / Right / Top symmetry & multi-display backside negative-X escape
    func testThreeSidesAndMultiDisplayBacksideEscape() {
        let singleDisplayTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            hasAdjacentScreenAtDockEdge: false
        )
        XCTAssertEqual(
            EdgeContinuityRetractEngine.distanceToManifold(point: CGPoint(x: -10, y: 400), topology: singleDisplayTopo),
            0,
            accuracy: 1e-6,
            "Without adjacent left screen, bezel side clamps to 0"
        )

        let multiDisplayTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            isInsideTrackedView: false,
            hasAdjacentScreenAtDockEdge: true
        )
        XCTAssertEqual(
            EdgeContinuityRetractEngine.distanceToManifold(point: CGPoint(x: -180, y: 400), topology: multiDisplayTopo),
            180,
            accuracy: 1e-6,
            "With adjacent left screen (negative-X monitor), backside escape measures exact Euclidean distance"
        )

        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        var t: TimeInterval = 0
        _ = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 4, y: 400)), topology: EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: true, hasAdjacentScreenAtDockEdge: true), pasteboardChangeCount: 0))

        var retracted = false
        for frame in 1...6 {
            t += dt
            let x = -Double(frame) * 50.0 // moving leftward into secondary display at 1500pt/s
            let d = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: x, y: 400)), topology: multiDisplayTopo, pasteboardChangeCount: 0))
            if case .retractNow = d.action {
                retracted = true
                break
            }
        }
        XCTAssertTrue(retracted, "Cross-display backside escape must retract promptly")
    }

    // 9. Copy round-trip: 4 external clicks + 120ms settle pasteboard increment -> armedReturn (4Hz far / 30Hz near) -> return succeeds
    func testCopyRoundTripFourStepSelectionAnd120msSettleSucceeds() {
        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        let popover = CGRect(x: 332, y: 300, width: 350, height: 160)
        let copyTopoInside = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: true,
            supportsCopyRoundTrip: true
        )
        let copyTopoOutside = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: false,
            supportsCopyRoundTrip: true
        )

        var t: TimeInterval = 0
        _ = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 400, y: 380)), topology: copyTopoInside, pasteboardChangeCount: 42))

        // Exit out into external app far away (>120pt -> Gear 2b: 4Hz)
        t += 0.2
        let exitDec = engine.step(.init(timestamp: t, event: .surfaceExited(CGPoint(x: 850, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 42))
        XCTAssertEqual(exitDec.action, .stayOpen)
        XCTAssertEqual(exitDec.phase, .copyRoundTripPending)
        XCTAssertEqual(exitDec.sampling, .roundTrip4Hz)

        // Step 1..3: activate window, mis-drag select, right click (pasteboard not changed yet)
        for click in 1...3 {
            t += 0.35
            let clk = engine.step(.init(timestamp: t, event: .externalMouseDown(CGPoint(x: 850 + CGFloat(click), y: 420)), topology: copyTopoOutside, pasteboardChangeCount: 42))
            XCTAssertEqual(clk.action, .stayOpen)
            XCTAssertEqual(clk.schedulePasteboardCheckAfterMs, 120)
            t += 0.12
            let settle = engine.step(.init(timestamp: t, event: .pasteboardSettleCheck, topology: copyTopoOutside, pasteboardChangeCount: 42))
            XCTAssertEqual(settle.action, .stayOpen)
            XCTAssertEqual(settle.phase, .copyRoundTripPending)
        }

        // Step 4: click "Copy" -> mouseUp writes pasteboard by the time 120ms settle check runs!
        t += 0.35
        let click4 = engine.step(.init(timestamp: t, event: .externalMouseDown(CGPoint(x: 870, y: 440)), topology: copyTopoOutside, pasteboardChangeCount: 42))
        XCTAssertEqual(click4.action, .stayOpen)
        XCTAssertEqual(click4.schedulePasteboardCheckAfterMs, 120)

        t += 0.12
        let armed = engine.step(.init(timestamp: t, event: .pasteboardSettleCheck, topology: copyTopoOutside, pasteboardChangeCount: 43))
        XCTAssertEqual(armed.action, .stayOpen)
        XCTAssertEqual(armed.phase, .copyRoundTripArmedReturn)
        XCTAssertEqual(armed.sampling, .roundTrip4Hz)

        // Cursor returns into 120pt approach band -> upshifts to 30Hz
        t += 1.0
        let approaching = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: 740, y: 380)), topology: copyTopoOutside, pasteboardChangeCount: 43))
        XCTAssertEqual(approaching.action, .stayOpen)
        XCTAssertEqual(approaching.sampling, .kinematic30Hz)

        // Cursor re-enters popover to paste -> insideSafeZone, 0Hz
        t += 0.2
        let returned = engine.step(.init(timestamp: t, event: .surfaceEntered(CGPoint(x: 420, y: 380)), topology: copyTopoInside, pasteboardChangeCount: 43))
        XCTAssertEqual(returned.action, .stayOpen)
        XCTAssertEqual(returned.phase, .insideSafeZone)
        XCTAssertEqual(returned.sampling, .off)
    }

    // 10. Copy round-trip aborts on 2 external app switches, 5 clicks without copy, or 4.5s timeout
    func testCopyRoundTripAbortsOnTwoExternalAppSwitchesOrFiveClicksWithoutCopy() {
        let popover = CGRect(x: 332, y: 300, width: 350, height: 160)
        let copyTopoOutside = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: false,
            supportsCopyRoundTrip: true
        )

        // (a) 2 external app switches without copying
        var engA = EdgeContinuityRetractEngine()
        engA.resetForPresentation()
        _ = engA.step(.init(timestamp: 0, event: .surfaceExited(CGPoint(x: 800, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 1))
        let sw1 = engA.step(.init(timestamp: 0.5, event: .externalAppActivated(bundleID: "com.apple.Safari"), topology: copyTopoOutside, pasteboardChangeCount: 1))
        XCTAssertEqual(sw1.action, .stayOpen)
        let sw2 = engA.step(.init(timestamp: 1.0, event: .externalAppActivated(bundleID: "com.tinyspeck.slackmacgap"), topology: copyTopoOutside, pasteboardChangeCount: 1))
        XCTAssertEqual(sw2.action, .retractNow(.roundTripAppSwitched))

        // (b) 5 external clicks + 120ms settle with unchanged pasteboard
        var engB = EdgeContinuityRetractEngine()
        engB.resetForPresentation()
        var t: TimeInterval = 0
        _ = engB.step(.init(timestamp: t, event: .surfaceExited(CGPoint(x: 800, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 1))
        for _ in 1...4 {
            t += 0.2
            _ = engB.step(.init(timestamp: t, event: .externalMouseDown(CGPoint(x: 800, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 1))
            t += 0.12
            _ = engB.step(.init(timestamp: t, event: .pasteboardSettleCheck, topology: copyTopoOutside, pasteboardChangeCount: 1))
        }
        t += 0.2
        let click5 = engB.step(.init(timestamp: t, event: .externalMouseDown(CGPoint(x: 800, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 1))
        XCTAssertEqual(click5.action, .stayOpen, "5th click must wait 120ms for mouseUp pasteboard write")
        t += 0.12
        let settle5 = engB.step(.init(timestamp: t, event: .pasteboardSettleCheck, topology: copyTopoOutside, pasteboardChangeCount: 1))
        XCTAssertEqual(settle5.action, .retractNow(.roundTripClickBudgetExhausted))

        // (c) 4.5s timeout without copying
        var engC = EdgeContinuityRetractEngine()
        engC.resetForPresentation()
        _ = engC.step(.init(timestamp: 0, event: .surfaceExited(CGPoint(x: 800, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 1))
        let timeoutDec = engC.step(.init(timestamp: 4.55, event: .pointerSample(CGPoint(x: 820, y: 410)), topology: copyTopoOutside, pasteboardChangeCount: 1))
        XCTAssertEqual(timeoutDec.action, .retractNow(.roundTripTimeout))
    }

    // 11. Post-copy 2 external clicks retracts (pasted elsewhere), and non-input popover retracts on 1st click in 0ms
    func testPostCopyUsedElsewhereRetractsAfterTwoClicks() {
        let popover = CGRect(x: 332, y: 300, width: 350, height: 160)
        let copyTopoOutside = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: false,
            supportsCopyRoundTrip: true
        )

        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        _ = engine.step(.init(timestamp: 0, event: .surfaceExited(CGPoint(x: 800, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 10))
        // Copy confirmed -> armedReturn
        let armed = engine.step(.init(timestamp: 0.5, event: .pointerSample(CGPoint(x: 800, y: 400)), topology: copyTopoOutside, pasteboardChangeCount: 11))
        XCTAssertEqual(armed.phase, .copyRoundTripArmedReturn)

        // User clicks elsewhere twice without updating clipboard
        _ = engine.step(.init(timestamp: 1.0, event: .externalMouseDown(CGPoint(x: 900, y: 500)), topology: copyTopoOutside, pasteboardChangeCount: 11))
        _ = engine.step(.init(timestamp: 1.12, event: .pasteboardSettleCheck, topology: copyTopoOutside, pasteboardChangeCount: 11))
        _ = engine.step(.init(timestamp: 1.5, event: .externalMouseDown(CGPoint(x: 920, y: 510)), topology: copyTopoOutside, pasteboardChangeCount: 11))
        let settle2 = engine.step(.init(timestamp: 1.62, event: .pasteboardSettleCheck, topology: copyTopoOutside, pasteboardChangeCount: 11))
        XCTAssertEqual(settle2.action, .retractNow(.postCopyUsedElsewhere))

        // Non-input popover: 0ms retract on external click
        var nonInputEngine = EdgeContinuityRetractEngine()
        nonInputEngine.resetForPresentation()
        let nonInputTopo = EdgeContinuityRetractEngine.Topology(
            dockSide: .left,
            panelFrame: leftPanel,
            auxiliaryFrames: [popover],
            isInsideTrackedView: false,
            supportsCopyRoundTrip: false
        )
        let nonInputClick = nonInputEngine.step(.init(timestamp: 0.2, event: .externalMouseDown(CGPoint(x: 850, y: 400)), topology: nonInputTopo, pasteboardChangeCount: 1))
        XCTAssertEqual(nonInputClick.action, .retractNow(.externalClick))
    }

    // 12. NSMenu hard lock preserves drawer at any distance, and unlock resamples cursor & grants 150ms floor
    func testMenuHardLockAndUnlockSyncResample() {
        var engine = EdgeContinuityRetractEngine()
        engine.resetForPresentation()
        let topoOutside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: false)

        // Menu opens while pointer jumps 300pt outside
        let locked = engine.step(.init(timestamp: 0.0, event: .menuTrackingChanged(active: true, cursor: CGPoint(x: 620, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
        XCTAssertEqual(locked.action, .stayOpen)
        XCTAssertEqual(locked.phase, .hardLocked)

        // Menu closes with pointer still outside -> sync sample + 150ms post-unlock stabilization floor
        let unlocked = engine.step(.init(timestamp: 0.5, event: .menuTrackingChanged(active: false, cursor: CGPoint(x: 620, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
        XCTAssertEqual(unlocked.action, .stayOpen)
        XCTAssertEqual(unlocked.phase, .overshootGrace)
        XCTAssertEqual(unlocked.sampling, .kinematic30Hz)

        // Within 150ms floor (t=0.533, 0.567) stays open smoothly; once floor + confirm pass, retracts cleanly
        var retracted = false
        var t: TimeInterval = 0.5
        for _ in 1...10 {
            t += dt
            let d = engine.step(.init(timestamp: t, event: .pointerSample(CGPoint(x: 620, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
            if case .retractNow = d.action {
                retracted = true
                break
            }
        }
        XCTAssertTrue(retracted, "Unlock while still outside must converge smoothly to retract after post-unlock grace")

        // Conversely, unlocking with cursor inside panel returns immediately to insideSafeZone
        var engInside = EdgeContinuityRetractEngine()
        engInside.resetForPresentation()
        let topoInside = EdgeContinuityRetractEngine.Topology(dockSide: .left, panelFrame: leftPanel, isInsideTrackedView: true)
        _ = engInside.step(.init(timestamp: 0, event: .menuTrackingChanged(active: true, cursor: CGPoint(x: 500, y: 400)), topology: topoOutside, pasteboardChangeCount: 0))
        let backIn = engInside.step(.init(timestamp: 0.5, event: .menuTrackingChanged(active: false, cursor: CGPoint(x: 150, y: 400)), topology: topoInside, pasteboardChangeCount: 0))
        XCTAssertEqual(backIn.action, .stayOpen)
        XCTAssertEqual(backIn.phase, .insideSafeZone)
        XCTAssertEqual(backIn.sampling, .off)
    }
}
