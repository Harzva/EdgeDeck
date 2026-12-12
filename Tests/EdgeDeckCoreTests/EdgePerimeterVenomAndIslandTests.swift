import CoreGraphics
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgePerimeterVenomAndIslandTests: XCTestCase {

    func testIslandWaitsForTheTopEdgeAndUsesSideDwell() {
        let frame = CGRect(x: -1080, y: 1175, width: 300, height: 25)
        var gate = EdgeIslandDwell()
        for point in [CGPoint(x: -900, y: 1185), CGPoint(x: -900, y: 1197),
                      CGPoint(x: -1100, y: 1199), CGPoint(x: -900, y: 1201)] {
            XCTAssertEqual(gate.move(to: point, in: frame, delayMs: 240), .none)
        }
        let top = CGPoint(x: -900, y: 1199)
        guard case let .scheduleDwell(generation, ms) = gate.move(to: top, in: frame, delayMs: 240) else {
            return XCTFail("Moving from the menu bar to the bezel should arm the preview")
        }
        XCTAssertEqual(ms, 240)
        XCTAssertEqual(gate.move(to: CGPoint(x: -895, y: 1200), in: frame, delayMs: 240), .none)
        XCTAssertTrue(gate.complete(generation: generation))
        XCTAssertFalse(gate.complete(generation: generation))
    }

    func testIslandCancelsHorizontalPassUntilTheNextContact() {
        let frame = CGRect(x: 50, y: 875, width: 300, height: 25)
        var gate = EdgeIslandDwell()
        let top = CGPoint(x: 65, y: 899)
        guard case let .scheduleDwell(old, _) = gate.move(to: top, in: frame, delayMs: 180) else {
            return XCTFail("Expected first contact")
        }
        XCTAssertEqual(gate.move(to: CGPoint(x: 90, y: 900), in: frame, delayMs: 180), .cancelDwell)
        XCTAssertEqual(gate.move(to: CGPoint(x: 180, y: 899), in: frame, delayMs: 180), .none)
        XCTAssertFalse(gate.complete(generation: old))
        XCTAssertEqual(gate.move(to: CGPoint(x: 180, y: 890), in: frame, delayMs: 180), .none)
        guard case let .scheduleDwell(new, _) = gate.move(to: top, in: frame, delayMs: 180) else {
            return XCTFail("Expected re-entry to rearm the preview")
        }
        XCTAssertFalse(gate.complete(generation: old))
        XCTAssertEqual(gate.move(to: CGPoint(x: 65, y: 895), in: frame, delayMs: 180), .cancelDwell)
        XCTAssertFalse(gate.complete(generation: new))
    }

    func testCompactIslandFitsMenuBarAcrossDisplaysAndHiddenMenu() {
        let frame = CGRect(x: -1600, y: 40, width: 1600, height: 900)
        for height: CGFloat in [0, 22, 24, 25, 32, 38] {
            let visible = CGRect(x: frame.minX, y: frame.minY + 70, width: frame.width,
                                 height: frame.height - height - 70)
            let screen = EdgeNotchSpec(screenFrame: frame, visibleFrame: visible)
            let layout = EdgeDynamicIslandGeometry.resolveLayout(state: .compact, notch: screen, horizontalOffset: -80)
            XCTAssertEqual(layout.frame.maxY, frame.maxY)
            XCTAssertEqual(layout.frame.height, height == 0 ? 2 : height)
            XCTAssertEqual(layout.isMinimizedBreathingStrip, height == 0)
            XCTAssertLessThanOrEqual(layout.flareHeight + layout.cornerRadius, layout.frame.height)
        }
    }

    func testPerimeterContourTableNormalsAndBezelTaperAcrossLeftRightTop() {
        let panelRect = CGRect(x: 38, y: 38, width: 280, height: 540)

        // 1. Left panel: exposed edges are Top (+Y), Right (+X), Bottom (-Y); flush bezel is minX
        let leftTable = EdgePerimeterContourTable(side: .left, panelRect: panelRect, sampleCount: 160)
        XCTAssertTrue(leftTable.samples.count >= 160)
        XCTAssertTrue(leftTable.totalArcLength > Double(panelRect.height + panelRect.width))
        XCTAssertEqual(leftTable.samples.first?.bezelTaper, 0.0)
        XCTAssertEqual(leftTable.samples.last?.bezelTaper, 0.0)

        for sample in leftTable.samples {
            let nLen = hypot(Double(sample.normal.dx), Double(sample.normal.dy))
            XCTAssertTrue(abs(nLen - 1.0) < 1e-3, "Normal must be unit length, got \(nLen)")
        }

        let leftTopSamples = leftTable.samples.filter {
            $0.point.x > panelRect.minX + 60 && $0.point.x < panelRect.maxX - 45 && $0.point.y > panelRect.midY
        }
        XCTAssertFalse(leftTopSamples.isEmpty)
        for s in leftTopSamples {
            XCTAssertTrue(s.normal.dy > 0.92, "Left-panel top edge normal must point +Y, got \(s.normal)")
        }

        let leftOuterSamples = leftTable.samples.filter {
            abs($0.point.x - panelRect.maxX) < 1.0 && abs($0.point.y - panelRect.midY) < 140
        }
        XCTAssertFalse(leftOuterSamples.isEmpty)
        for s in leftOuterSamples {
            XCTAssertTrue(s.normal.dx > 0.96, "Left-panel outer right edge normal must point +X, got \(s.normal)")
            XCTAssertEqual(s.bezelTaper, 1.0)
        }

        let leftBottomSamples = leftTable.samples.filter {
            $0.point.x > panelRect.minX + 60 && $0.point.x < panelRect.maxX - 45 && $0.point.y < panelRect.midY
        }
        XCTAssertFalse(leftBottomSamples.isEmpty)
        for s in leftBottomSamples {
            XCTAssertTrue(s.normal.dy < -0.92, "Left-panel bottom edge normal must point -Y, got \(s.normal)")
        }

        // 2. Right panel: exposed edges are Top (+Y), Left (-X), Bottom (-Y)
        let rightTable = EdgePerimeterContourTable(side: .right, panelRect: panelRect, sampleCount: 160)
        let rightOuterSamples = rightTable.samples.filter {
            abs($0.point.x - panelRect.minX) < 1.0 && abs($0.point.y - panelRect.midY) < 140
        }
        XCTAssertFalse(rightOuterSamples.isEmpty)
        for s in rightOuterSamples {
            XCTAssertTrue(s.normal.dx < -0.96, "Right-panel outer left edge normal must point -X, got \(s.normal)")
        }

        // 3. Top panel / Dynamic Island: exposed edges are Left (-X), Bottom (-Y), Right (+X)
        let topIslandRect = CGRect(x: 38, y: 38, width: 452, height: 36)
        let topTable = EdgePerimeterContourTable(
            side: .top,
            panelRect: topIslandRect,
            flareHeight: 18,
            flareReach: 13,
            outerCornerRadius: 16,
            sampleCount: 144
        )
        XCTAssertEqual(topTable.samples.first?.bezelTaper, 0.0)
        XCTAssertEqual(topTable.samples.last?.bezelTaper, 0.0)
        let topBottomEdgeSamples = topTable.samples.filter {
            abs($0.point.y - topIslandRect.minY) < 1.0 && abs($0.point.x - topIslandRect.midX) < 120
        }
        XCTAssertFalse(topBottomEdgeSamples.isEmpty)
        for s in topBottomEdgeSamples {
            XCTAssertTrue(s.normal.dy < -0.96, "Top island bottom edge normal must point -Y, got \(s.normal)")
        }
    }

    func testPerimeterHaloFramesPointerProjectionDragBoostAndSpringDormancy() throws {
        let hostFrame = CGRect(x: 0, y: 120, width: 300, height: 620)
        let outset: CGFloat = 38

        // Zero bezel overhang on all 3 dock sides
        let leftHalo = EdgePerimeterVenomSampler.haloFrames(forPanelFrame: hostFrame, side: .left, outset: outset)
        XCTAssertEqual(leftHalo.haloFrame.minX, hostFrame.minX)
        XCTAssertEqual(leftHalo.haloFrame.maxX, hostFrame.maxX + outset)
        XCTAssertEqual(leftHalo.haloFrame.minY, hostFrame.minY - outset)
        XCTAssertEqual(leftHalo.haloFrame.maxY, hostFrame.maxY + outset)

        let rightHost = CGRect(x: 1140, y: 120, width: 300, height: 620)
        let rightHalo = EdgePerimeterVenomSampler.haloFrames(forPanelFrame: rightHost, side: .right, outset: outset)
        XCTAssertEqual(rightHalo.haloFrame.maxX, rightHost.maxX)
        XCTAssertEqual(rightHalo.haloFrame.minX, rightHost.minX - outset)

        let topHost = CGRect(x: 500, y: 864, width: 440, height: 36)
        let topHalo = EdgePerimeterVenomSampler.haloFrames(forPanelFrame: topHost, side: .top, outset: outset)
        XCTAssertEqual(topHalo.haloFrame.maxY, topHost.maxY)
        XCTAssertEqual(topHalo.haloFrame.minY, topHost.minY - outset)

        // Pointer projection onto Top, Right, and Bottom outer edges of a Left panel
        let table = EdgePerimeterContourTable(side: .left, panelRect: leftHalo.localPanelRect, sampleCount: 160)

        // 6pt outside outer Right vertical edge -> engaged
        let outsideRight = try XCTUnwrap(
            EdgePerimeterVenomSampler.projectPointer(
                CGPoint(x: leftHalo.localPanelRect.maxX + 6, y: leftHalo.localPanelRect.midY),
                onto: table
            )
        )
        XCTAssertTrue(outsideRight.isEngaged)
        XCTAssertTrue(outsideRight.signedNormalDistance > 4.0)
        XCTAssertTrue(outsideRight.proximityFactor > 0.85)

        // 5pt outside Top shoulder edge -> engaged
        let topShoulderY = leftHalo.localPanelRect.maxY - EdgeArchitecturalMetrics.flareHeight
        let outsideTop = try XCTUnwrap(
            EdgePerimeterVenomSampler.projectPointer(
                CGPoint(x: leftHalo.localPanelRect.midX + 20, y: topShoulderY + 5),
                onto: table
            )
        )
        XCTAssertTrue(outsideTop.isEngaged)
        XCTAssertTrue(outsideTop.proximityFactor > 0.75)

        // 5pt outside Bottom shoulder edge -> engaged
        let botShoulderY = leftHalo.localPanelRect.minY + EdgeArchitecturalMetrics.flareHeight
        let outsideBottom = try XCTUnwrap(
            EdgePerimeterVenomSampler.projectPointer(
                CGPoint(x: leftHalo.localPanelRect.midX + 20, y: botShoulderY - 5),
                onto: table
            )
        )
        XCTAssertTrue(outsideBottom.isEngaged)
        XCTAssertTrue(outsideBottom.proximityFactor > 0.75)

        // Deep inside panel interior -> completely disengaged (0 redraw interference while clicking cards)
        let deepInside = try XCTUnwrap(
            EdgePerimeterVenomSampler.projectPointer(
                CGPoint(x: leftHalo.localPanelRect.midX, y: leftHalo.localPanelRect.midY),
                onto: table
            )
        )
        XCTAssertFalse(deepInside.isEngaged)
        XCTAssertEqual(deepInside.proximityFactor, 0.0)

        // Far outside on desktop -> completely disengaged
        let farDesktop = try XCTUnwrap(
            EdgePerimeterVenomSampler.projectPointer(
                CGPoint(x: leftHalo.localPanelRect.maxX + 90, y: leftHalo.localPanelRect.midY),
                onto: table
            )
        )
        XCTAssertFalse(farDesktop.isEngaged)
        XCTAssertEqual(farDesktop.proximityFactor, 0.0)

        // Drag boost 1.25x amplification & geometry generation
        var spring = EdgeVenomSpringState()
        spring.engage(targetAmplitude: 20.0, targetCenter: outsideRight.arcLength)
        for _ in 0..<24 {
            spring.step(dt: 1.0 / 120.0)
        }
        XCTAssertFalse(spring.isSettled)

        let normalEval = EdgePerimeterVenomSampler.sampleDisplacedPoints(
            table: table,
            state: spring,
            isDragBoosted: false
        )
        let boostedEval = EdgePerimeterVenomSampler.sampleDisplacedPoints(
            table: table,
            state: spring,
            isDragBoosted: true
        )
        let maxNormal = normalEval.map(\.protrusion).max() ?? 0
        let maxBoosted = boostedEval.map(\.protrusion).max() ?? 0
        XCTAssertTrue(maxNormal > 10.0)
        XCTAssertTrue(maxBoosted > maxNormal * 1.20)

        let geom = EdgePerimeterVenomSampler.buildGeometry(
            table: table,
            haloBounds: CGRect(origin: .zero, size: leftHalo.haloFrame.size),
            state: spring,
            isDragBoosted: true
        )
        XCTAssertFalse(geom.meniscusFillPath.isEmpty)
        XCTAssertNotNil(geom.outerRimPath)
        XCTAssertNotNil(geom.innerSheenPath)
        XCTAssertFalse(geom.exteriorEvenOddClipPath.isEmpty)

        // Dormancy settle invariant -> 0 FPS / 0.0% idle CPU
        spring.disengage()
        for _ in 0..<120 {
            spring.step(dt: 1.0 / 120.0)
        }
        XCTAssertTrue(spring.isSettled)
    }

    func testTieredDynamicIslandHeightsStrictlyIncreasingAndNotchAdaptation() {
        // 1. MacBook Pro 14" Notch Screen (1512x982, 32pt physical camera notch, 192pt wide)
        let notchScreen = EdgeNotchSpec(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTopInset: 32,
            auxiliaryLeftWidth: 660,
            auxiliaryRightWidth: 660
        )
        XCTAssertTrue(notchScreen.hasHardwareNotch)
        XCTAssertEqual(notchScreen.physicalNotchWidth, 192)
        XCTAssertEqual(notchScreen.notchCenterX, 756)

        let notchCompact = EdgeDynamicIslandGeometry.resolveLayout(state: .compact, notch: notchScreen)
        XCTAssertEqual(notchCompact.frame.minY, notchScreen.visibleFrame.maxY)
        let notchPeek = EdgeDynamicIslandGeometry.resolveLayout(state: .peek, notch: notchScreen)
        let notchExpanded = EdgeDynamicIslandGeometry.resolveLayout(state: .expanded, notch: notchScreen)

        for layout in [notchCompact, notchPeek, notchExpanded] {
            // Always flush 0pt against the top screen bezel with hardware notch avoidance preserved
            XCTAssertEqual(layout.frame.maxY, notchScreen.screenFrame.maxY)
            XCTAssertEqual(layout.notchCutoutWidth, 192)
            XCTAssertEqual(layout.notchCutoutHeight, notchScreen.razorCompactHeight)
            XCTAssertTrue(layout.singleSideWingWidth >= 50)
        }
        // Strictly increasing tiered heights within target bands (menu bar < 88–100pt < 128–144pt)
        XCTAssertTrue(EdgeDynamicIslandGeometry.compactHeightRange.contains(notchCompact.frame.height))
        XCTAssertTrue(EdgeDynamicIslandGeometry.peekHeightRange.contains(notchPeek.frame.height))
        XCTAssertTrue(EdgeDynamicIslandGeometry.expandedHeightRange.contains(notchExpanded.frame.height))
        XCTAssertTrue(notchCompact.frame.height < notchPeek.frame.height)
        XCTAssertTrue(notchPeek.frame.height < notchExpanded.frame.height)
        // Peek & Expanded extend cleanly below the physical notch cutout height for unobstructed lower bands
        XCTAssertGreaterThan(notchPeek.frame.height - notchPeek.notchCutoutHeight, 50)
        XCTAssertGreaterThan(notchExpanded.frame.height - notchExpanded.notchCutoutHeight, 90)
        // Widths also strictly increase across states
        XCTAssertTrue(notchCompact.frame.width < notchPeek.frame.width)
        XCTAssertTrue(notchPeek.frame.width < notchExpanded.frame.width)

        // Polite Tendedero narrow ear mode when idle
        let tendederoIdle = EdgeDynamicIslandGeometry.resolveLayout(
            state: .compact,
            notch: notchScreen,
            telemetry: EdgeDynamicIslandTelemetrySnapshot(isTendederoRunning: true)
        )
        XCTAssertTrue(tendederoIdle.frame.width < notchCompact.frame.width)

        // 2. External Non-Notch Monitor (2560x1440, safeAreaTopInset = 0)
        let externalMonitor = EdgeNotchSpec(
            screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            safeAreaTopInset: 0
        )
        XCTAssertFalse(externalMonitor.hasHardwareNotch)
        XCTAssertEqual(externalMonitor.physicalNotchWidth, 0)

        let extCompact = EdgeDynamicIslandGeometry.resolveLayout(state: .compact, notch: externalMonitor)
        let extPeek = EdgeDynamicIslandGeometry.resolveLayout(state: .peek, notch: externalMonitor)
        let extExpanded = EdgeDynamicIslandGeometry.resolveLayout(state: .expanded, notch: externalMonitor)

        XCTAssertTrue(EdgeDynamicIslandGeometry.compactHeightRange.contains(extCompact.frame.height))
        XCTAssertTrue(EdgeDynamicIslandGeometry.peekHeightRange.contains(extPeek.frame.height))
        XCTAssertTrue(EdgeDynamicIslandGeometry.expandedHeightRange.contains(extExpanded.frame.height))
        XCTAssertEqual(extCompact.frame.height, 25)
        XCTAssertEqual(extPeek.frame.height, 94)
        XCTAssertEqual(extExpanded.frame.height, 138)
        XCTAssertLessThan(extCompact.frame.height, extPeek.frame.height)
        XCTAssertLessThan(extPeek.frame.height, extExpanded.frame.height)
        XCTAssertLessThan(extCompact.frame.width, extPeek.frame.width)
        XCTAssertLessThan(extPeek.frame.width, extExpanded.frame.width)
        XCTAssertEqual(extCompact.frame.maxY, externalMonitor.screenFrame.maxY)
        XCTAssertEqual(extPeek.frame.maxY, externalMonitor.screenFrame.maxY)
        XCTAssertEqual(extExpanded.frame.maxY, externalMonitor.screenFrame.maxY)
        XCTAssertEqual(extExpanded.notchCutoutWidth, 0)

        // Auto-hide 8pt breathing strip on non-notch when idle, and automatic wake when stashed drops exist
        let minimized = EdgeDynamicIslandGeometry.resolveLayout(
            state: .compact,
            notch: externalMonitor,
            telemetry: EdgeDynamicIslandTelemetrySnapshot(stashedDropCount: 0),
            autoHideOnNonNotch: true
        )
        XCTAssertTrue(minimized.isMinimizedBreathingStrip)
        XCTAssertEqual(minimized.frame.height, 8)

        let wokenByStash = EdgeDynamicIslandGeometry.resolveLayout(
            state: .compact,
            notch: externalMonitor,
            telemetry: EdgeDynamicIslandTelemetrySnapshot(stashedDropCount: 2),
            autoHideOnNonNotch: true
        )
        XCTAssertFalse(wokenByStash.isMinimizedBreathingStrip)
        XCTAssertEqual(wokenByStash.frame.height, 25)
    }

    func testDynamicIslandHorizontalOffsetClampingMagneticSnapAndNotchDetachment() {
        let externalMonitor = EdgeNotchSpec(
            screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            safeAreaTopInset: 0
        )

        for state in EdgeDynamicIslandExpansionState.allCases {
            let shifted = EdgeDynamicIslandGeometry.resolveLayout(
                state: state,
                notch: externalMonitor,
                horizontalOffset: -400
            )
            XCTAssertEqual(shifted.frame.midX, 880, accuracy: 1.0)
            XCTAssertEqual(shifted.frame.maxY, 1440)
            XCTAssertLessThanOrEqual(shifted.frame.height, EdgeDynamicIslandGeometry.maxExpandedHeight)

            let clampLeft = EdgeDynamicIslandGeometry.resolveLayout(
                state: state,
                notch: externalMonitor,
                horizontalOffset: -5000
            )
            XCTAssertEqual(clampLeft.frame.minX, 16)

            let clampRight = EdgeDynamicIslandGeometry.resolveLayout(
                state: state,
                notch: externalMonitor,
                horizontalOffset: 5000
            )
            XCTAssertEqual(clampRight.frame.maxX, 2560 - 16)
        }

        // Magnetic center snap within ±12pt across all states
        XCTAssertEqual(
            EdgeDynamicIslandGeometry.clampHorizontalOffset(8, state: .compact, notch: externalMonitor, snapToCenter: true),
            0
        )
        XCTAssertEqual(
            EdgeDynamicIslandGeometry.clampHorizontalOffset(-12, state: .peek, notch: externalMonitor, snapToCenter: true),
            0
        )
        XCTAssertEqual(
            EdgeDynamicIslandGeometry.clampHorizontalOffset(25, state: .expanded, notch: externalMonitor, snapToCenter: true),
            25
        )

        // MacBook Pro 14" notch screen: centered keeps 192pt cutout; shifted detaches cutout cleanly
        let notchScreen = EdgeNotchSpec(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaTopInset: 32,
            auxiliaryLeftWidth: 660,
            auxiliaryRightWidth: 660
        )
        let notchCentered = EdgeDynamicIslandGeometry.resolveLayout(
            state: .expanded,
            notch: notchScreen,
            horizontalOffset: 0
        )
        XCTAssertEqual(notchCentered.notchCutoutWidth, 192)
        XCTAssertTrue(EdgeDynamicIslandGeometry.expandedHeightRange.contains(notchCentered.frame.height))

        let notchDetached = EdgeDynamicIslandGeometry.resolveLayout(
            state: .expanded,
            notch: notchScreen,
            horizontalOffset: -360
        )
        XCTAssertEqual(notchDetached.notchCutoutWidth, 0)
        XCTAssertLessThan(notchDetached.frame.midX, notchScreen.notchCenterX - 200)
        XCTAssertTrue(EdgeDynamicIslandGeometry.expandedHeightRange.contains(notchDetached.frame.height))
    }

    @MainActor
    func testPreferencesPersistenceAndIslandDropItemCodable() throws {
        let suiteName = "io.edgedeck.tests.venom-island.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertTrue(prefs.perimeterVenomEnabled)
        XCTAssertTrue(prefs.dynamicIslandEnabled)
        XCTAssertFalse(prefs.dynamicIslandAutoHideOnNonNotch)
        XCTAssertEqual(prefs.dynamicIslandHorizontalOffset, 0)

        prefs.perimeterVenomEnabled = false
        prefs.dynamicIslandEnabled = false
        prefs.dynamicIslandAutoHideOnNonNotch = true
        prefs.dynamicIslandHorizontalOffset = -240

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertFalse(reloaded.perimeterVenomEnabled)
        XCTAssertFalse(reloaded.dynamicIslandEnabled)
        XCTAssertTrue(reloaded.dynamicIslandAutoHideOnNonNotch)
        XCTAssertEqual(reloaded.dynamicIslandHorizontalOffset, -240)

        reloaded.dynamicIslandHorizontalOffset = .nan
        XCTAssertEqual(reloaded.dynamicIslandHorizontalOffset, 0)

        let sampleDrop = EdgeIslandDropItem(
            kind: .image,
            title: "Architecture.png",
            target: "/tmp/Architecture.png"
        )
        let encoded = try JSONEncoder().encode(sampleDrop)
        let decoded = try JSONDecoder().decode(EdgeIslandDropItem.self, from: encoded)
        XCTAssertEqual(decoded, sampleDrop)
        XCTAssertEqual(decoded.symbolName, "photo")
    }

    @MainActor
    func testPerimeterVenomPresetsThreeAxisSlidersAndDampingRegimes() throws {
        // 1. Generalized analytical 2nd-order spring regimes: underdamped (< 1), critically damped (== 1), overdamped (> 1)
        let underConfig = EdgePerimeterVenomPreset.symbiote.defaultTuning.resolvedPhysicsConfig()
        let criticalConfig = EdgePerimeterVenomPreset.balanced.defaultTuning.resolvedPhysicsConfig()
        let overConfig = EdgePerimeterVenomPreset.subtle.defaultTuning.resolvedPhysicsConfig()

        XCTAssertTrue(underConfig.dampingRatio < 0.75)
        XCTAssertTrue(abs(criticalConfig.dampingRatio - 1.00) < 1e-4)
        XCTAssertTrue(overConfig.dampingRatio > 1.10)

        var underSpring = EdgeVenomSpringState()
        var criticalSpring = EdgeVenomSpringState()
        var overSpring = EdgeVenomSpringState()
        underSpring.engage(targetAmplitude: 20.0, targetCenter: 100)
        criticalSpring.engage(targetAmplitude: 20.0, targetCenter: 100)
        overSpring.engage(targetAmplitude: 20.0, targetCenter: 100)

        var maxUnderPeak = 0.0
        var maxCriticalPeak = 0.0
        var overMidValue = 0.0
        var criticalMidValue = 0.0

        for frame in 0..<90 {
            underSpring.step(dt: 1.0 / 120.0, config: underConfig)
            criticalSpring.step(dt: 1.0 / 120.0, config: criticalConfig)
            overSpring.step(dt: 1.0 / 120.0, config: overConfig)
            maxUnderPeak = max(maxUnderPeak, underSpring.amplitude)
            maxCriticalPeak = max(maxCriticalPeak, criticalSpring.amplitude)
            if frame == 6 {
                overMidValue = overSpring.amplitude
                criticalMidValue = criticalSpring.amplitude
            }
        }

        // Underdamped (symbiote Q-bounce) overshoots 20.0pt slightly, whereas critically damped never overshoots
        XCTAssertTrue(maxUnderPeak > 20.4)
        XCTAssertTrue(maxCriticalPeak <= 20.001)
        // Overdamped rises more gently than critically damped
        XCTAssertTrue(overMidValue < criticalMidValue)

        // All 3 damping regimes converge cleanly to `isSettled == true` (0 FPS / 0.0% idle CPU)
        underSpring.disengage()
        criticalSpring.disengage()
        overSpring.disengage()
        for _ in 0..<180 {
            underSpring.step(dt: 1.0 / 120.0, config: underConfig)
            criticalSpring.step(dt: 1.0 / 120.0, config: criticalConfig)
            overSpring.step(dt: 1.0 / 120.0, config: overConfig)
        }
        XCTAssertTrue(underSpring.isSettled)
        XCTAssertTrue(criticalSpring.isSettled)
        XCTAssertTrue(overSpring.isSettled)

        // 2. Preset switching, custom slider deviation & UserDefaults persistence
        let suiteName = "io.edgedeck.tests.venom-tuning.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(prefs.perimeterVenomPreset, .balanced)
        XCTAssertTrue(abs(prefs.perimeterVenomMaxProtrusion - 21.0) < 1e-4)
        XCTAssertTrue(abs(prefs.perimeterVenomDampingRatio - 1.00) < 1e-4)
        XCTAssertTrue(abs(prefs.perimeterVenomGlowIntensity - 1.00) < 1e-4)

        prefs.applyPerimeterVenomPreset(.symbiote)
        XCTAssertEqual(prefs.perimeterVenomPreset, .symbiote)
        XCTAssertTrue(abs(prefs.perimeterVenomMaxProtrusion - 33.0) < 1e-4)
        XCTAssertTrue(abs(prefs.perimeterVenomDampingRatio - 0.64) < 1e-4)
        XCTAssertTrue(abs(prefs.perimeterVenomGlowIntensity - 1.75) < 1e-4)

        // Moving any slider away from preset automatically switches preset badge to `.custom` and clamps safely
        prefs.perimeterVenomMaxProtrusion = 48.0
        XCTAssertTrue(abs(prefs.perimeterVenomMaxProtrusion - 34.0) < 1e-4)
        XCTAssertEqual(prefs.perimeterVenomPreset, .custom)

        prefs.perimeterVenomGlowIntensity = 1.88
        prefs.perimeterVenomDampingRatio = 0.78

        let reloaded = EdgeDeckPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.perimeterVenomPreset, .custom)
        XCTAssertTrue(abs(reloaded.perimeterVenomMaxProtrusion - 34.0) < 1e-4)
        XCTAssertTrue(abs(reloaded.perimeterVenomDampingRatio - 0.78) < 1e-4)
        XCTAssertTrue(abs(reloaded.perimeterVenomGlowIntensity - 1.88) < 1e-4)
    }
}
