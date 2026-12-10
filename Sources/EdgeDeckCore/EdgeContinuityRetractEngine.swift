import CoreGraphics
import Foundation

/// Tunable physical and HCI thresholds for EdgeDeck's **SMKH**
/// (Safe-Manifold & Kinematic Hysteresis) zero-TCC auto-retraction engine.
public struct EdgeContinuityRetractConfig: Sendable, Equatable {
    public var bridgeOverlapRatioLimit: CGFloat
    public var bridgeFunnelPadding: CGFloat
    public var bridgeOverlapInsetPadding: CGFloat

    public var microOvershootRadius: CGFloat
    public var microOvershootRadiusWithAux: CGFloat
    public var hardDistance: CGFloat
    public var hardDistanceWithAux: CGFloat
    public var hardDistanceConfirmFrames: Int

    public var aimRadiusMax: CGFloat
    public var aimRadiusMin: CGFloat
    public var aimReferenceSpeed: CGFloat
    public var aimMinSpeed: CGFloat
    public var aimMaxDurationSec: TimeInterval

    public var velocityEMAAlpha: CGFloat
    public var minDeltaTimeSec: TimeInterval
    public var maxDeltaTimeSec: TimeInterval
    public var velocityCouplingDistance: CGFloat

    public var ballisticEscapeSpeed: CGFloat
    public var ballisticMinDurationSec: TimeInterval
    public var ballisticMinDisplacement: CGFloat

    public var returnApproachSpeed: CGFloat
    public var returnRechargeRatePerSec: Double
    public var microDecayDurationSec: TimeInterval
    public var normalDecayDurationSec: TimeInterval
    public var graceCapDurationSec: TimeInterval
    public var postUnlockGraceSec: TimeInterval

    public var copyRoundTripProvisionalTimeoutSec: TimeInterval
    public var copyRoundTripReturnTimeoutSec: TimeInterval
    public var copyRoundTripMaxClicks: Int
    public var copyRoundTripPostCopyMaxClicks: Int
    public var copyRoundTripMaxAppSwitches: Int
    public var pasteboardSettleDelayMs: Int
    public var approachBandDistance: CGFloat

    public init(
        bridgeOverlapRatioLimit: CGFloat = 0.15,
        bridgeFunnelPadding: CGFloat = 24,
        bridgeOverlapInsetPadding: CGFloat = 12,
        microOvershootRadius: CGFloat = 28,
        microOvershootRadiusWithAux: CGFloat = 40,
        hardDistance: CGFloat = 120,
        hardDistanceWithAux: CGFloat = 160,
        hardDistanceConfirmFrames: Int = 2,
        aimRadiusMax: CGFloat = 16,
        aimRadiusMin: CGFloat = 6,
        aimReferenceSpeed: CGFloat = 240,
        aimMinSpeed: CGFloat = 30,
        aimMaxDurationSec: TimeInterval = 0.45,
        velocityEMAAlpha: CGFloat = 0.45,
        minDeltaTimeSec: TimeInterval = 0.012,
        maxDeltaTimeSec: TimeInterval = 0.15,
        velocityCouplingDistance: CGFloat = 160,
        ballisticEscapeSpeed: CGFloat = 480,
        ballisticMinDurationSec: TimeInterval = 0.060,
        ballisticMinDisplacement: CGFloat = 85,
        returnApproachSpeed: CGFloat = -90,
        returnRechargeRatePerSec: Double = 2.5,
        microDecayDurationSec: TimeInterval = 0.48,
        normalDecayDurationSec: TimeInterval = 0.26,
        graceCapDurationSec: TimeInterval = 0.90,
        postUnlockGraceSec: TimeInterval = 0.15,
        copyRoundTripProvisionalTimeoutSec: TimeInterval = 4.5,
        copyRoundTripReturnTimeoutSec: TimeInterval = 6.0,
        copyRoundTripMaxClicks: Int = 5,
        copyRoundTripPostCopyMaxClicks: Int = 2,
        copyRoundTripMaxAppSwitches: Int = 2,
        pasteboardSettleDelayMs: Int = 120,
        approachBandDistance: CGFloat = 120
    ) {
        self.bridgeOverlapRatioLimit = bridgeOverlapRatioLimit
        self.bridgeFunnelPadding = bridgeFunnelPadding
        self.bridgeOverlapInsetPadding = bridgeOverlapInsetPadding
        self.microOvershootRadius = microOvershootRadius
        self.microOvershootRadiusWithAux = microOvershootRadiusWithAux
        self.hardDistance = hardDistance
        self.hardDistanceWithAux = hardDistanceWithAux
        self.hardDistanceConfirmFrames = hardDistanceConfirmFrames
        self.aimRadiusMax = aimRadiusMax
        self.aimRadiusMin = aimRadiusMin
        self.aimReferenceSpeed = aimReferenceSpeed
        self.aimMinSpeed = aimMinSpeed
        self.aimMaxDurationSec = aimMaxDurationSec
        self.velocityEMAAlpha = velocityEMAAlpha
        self.minDeltaTimeSec = minDeltaTimeSec
        self.maxDeltaTimeSec = maxDeltaTimeSec
        self.velocityCouplingDistance = velocityCouplingDistance
        self.ballisticEscapeSpeed = ballisticEscapeSpeed
        self.ballisticMinDurationSec = ballisticMinDurationSec
        self.ballisticMinDisplacement = ballisticMinDisplacement
        self.returnApproachSpeed = returnApproachSpeed
        self.returnRechargeRatePerSec = returnRechargeRatePerSec
        self.microDecayDurationSec = microDecayDurationSec
        self.normalDecayDurationSec = normalDecayDurationSec
        self.graceCapDurationSec = graceCapDurationSec
        self.postUnlockGraceSec = postUnlockGraceSec
        self.copyRoundTripProvisionalTimeoutSec = copyRoundTripProvisionalTimeoutSec
        self.copyRoundTripReturnTimeoutSec = copyRoundTripReturnTimeoutSec
        self.copyRoundTripMaxClicks = copyRoundTripMaxClicks
        self.copyRoundTripPostCopyMaxClicks = copyRoundTripPostCopyMaxClicks
        self.copyRoundTripMaxAppSwitches = copyRoundTripMaxAppSwitches
        self.pasteboardSettleDelayMs = pasteboardSettleDelayMs
        self.approachBandDistance = approachBandDistance
    }

    public static let `default` = EdgeContinuityRetractConfig()
}

/// Pure value-type Safe-Manifold & Kinematic Hysteresis (**SMKH**) retraction engine.
/// Zero AppKit coupling, zero TCC permissions, deterministic under synthetic timestamp replay.
public struct EdgeContinuityRetractEngine: Sendable, Equatable {
    public struct Topology: Sendable, Equatable {
        public var dockSide: EdgeDockSide
        public var panelFrame: CGRect
        public var auxiliaryFrames: [CGRect]
        public var isInsideTrackedView: Bool
        public var hasAdjacentScreenAtDockEdge: Bool
        public var hasNewbornAuxiliarySurface: Bool
        public var hasModalSheet: Bool
        public var supportsCopyRoundTrip: Bool

        public init(
            dockSide: EdgeDockSide,
            panelFrame: CGRect,
            auxiliaryFrames: [CGRect] = [],
            isInsideTrackedView: Bool = true,
            hasAdjacentScreenAtDockEdge: Bool = false,
            hasNewbornAuxiliarySurface: Bool = false,
            hasModalSheet: Bool = false,
            supportsCopyRoundTrip: Bool = false
        ) {
            self.dockSide = dockSide
            self.panelFrame = panelFrame
            self.auxiliaryFrames = auxiliaryFrames
            self.isInsideTrackedView = isInsideTrackedView
            self.hasAdjacentScreenAtDockEdge = hasAdjacentScreenAtDockEdge
            self.hasNewbornAuxiliarySurface = hasNewbornAuxiliarySurface
            self.hasModalSheet = hasModalSheet
            self.supportsCopyRoundTrip = supportsCopyRoundTrip
        }
    }

    public enum Event: Sendable, Equatable {
        case surfaceEntered(CGPoint)
        case surfaceExited(CGPoint)
        case pointerSample(CGPoint)
        case externalMouseDown(CGPoint)
        case pasteboardSettleCheck
        case menuTrackingChanged(active: Bool, cursor: CGPoint)
        case externalAppActivated(bundleID: String?)
        case escapePressed
    }

    public struct Input: Sendable, Equatable {
        public var timestamp: TimeInterval
        public var event: Event
        public var topology: Topology
        public var pasteboardChangeCount: Int

        public init(
            timestamp: TimeInterval,
            event: Event,
            topology: Topology,
            pasteboardChangeCount: Int
        ) {
            self.timestamp = timestamp
            self.event = event
            self.topology = topology
            self.pasteboardChangeCount = pasteboardChangeCount
        }
    }

    public enum SamplingMode: Sendable, Equatable {
        case off
        case kinematic30Hz
        case roundTrip4Hz
    }

    public enum RetractReason: String, Sendable, Equatable {
        case budgetDepleted
        case hardDistance
        case ballisticEscape
        case graceCapExceeded
        case externalClick
        case roundTripTimeout
        case roundTripAppSwitched
        case roundTripClickBudgetExhausted
        case postCopyUsedElsewhere
        case escapeKey
    }

    public struct Decision: Sendable, Equatable {
        public enum Action: Sendable, Equatable {
            case stayOpen
            case retractNow(RetractReason)
        }

        public enum Phase: Sendable, Equatable {
            case insideSafeZone
            case hardLocked
            case bridgeOrAiming
            case overshootGrace
            case copyRoundTripPending
            case copyRoundTripArmedReturn
            case retracted
        }

        public var action: Action
        public var phase: Phase
        public var sampling: SamplingMode
        public var stabilityBudget: Double
        public var distanceToManifold: CGFloat
        public var schedulePasteboardCheckAfterMs: Int?

        public init(
            action: Action,
            phase: Phase,
            sampling: SamplingMode,
            stabilityBudget: Double,
            distanceToManifold: CGFloat,
            schedulePasteboardCheckAfterMs: Int? = nil
        ) {
            self.action = action
            self.phase = phase
            self.sampling = sampling
            self.stabilityBudget = stabilityBudget
            self.distanceToManifold = distanceToManifold
            self.schedulePasteboardCheckAfterMs = schedulePasteboardCheckAfterMs
        }
    }

    public var config: EdgeContinuityRetractConfig

    public private(set) var phase: Decision.Phase = .insideSafeZone
    public private(set) var stabilityBudget: Double = 1.0
    public private(set) var menuTrackingCount: Int = 0

    private var lastPoint: CGPoint?
    private var lastTimestamp: TimeInterval?
    private var lastDistanceToManifold: CGFloat?
    private var velocityEMA: CGVector = .zero

    private var exitStartTimestamp: TimeInterval?
    private var aimElapsedSec: TimeInterval = 0
    private var hardDistanceStreak: Int = 0
    private var ballisticDurationSec: TimeInterval = 0
    private var ballisticDisplacement: CGFloat = 0
    private var unlockFloorUntil: TimeInterval = -.infinity

    private var baselinePasteboardChangeCount: Int = 0
    private var lastObservedPasteboardChangeCount: Int = 0
    private var roundTripStartTimestamp: TimeInterval?
    private var armedReturnStartTimestamp: TimeInterval?
    private var roundTripClickCount: Int = 0
    private var postCopyExternalClickCount: Int = 0
    private var externalAppSwitchCount: Int = 0
    private var lastExternalBundleID: String?
    private var pendingSettleDeadline: TimeInterval?

    public init(config: EdgeContinuityRetractConfig = .default) {
        self.config = config
    }

    public mutating func resetForPresentation() {
        phase = .insideSafeZone
        stabilityBudget = 1.0
        menuTrackingCount = 0
        clearTransientKinematics()
        clearRoundTripState()
        unlockFloorUntil = -.infinity
    }

    public mutating func step(_ input: Input) -> Decision {
        if case .escapePressed = input.event {
            return retract(reason: .escapeKey, distance: lastDistanceToManifold ?? 0)
        }

        if case .retracted = phase {
            if case .surfaceEntered = input.event {
                resetForPresentation()
            } else {
                return Decision(
                    action: .retractNow(.escapeKey),
                    phase: .retracted,
                    sampling: .off,
                    stabilityBudget: 0,
                    distanceToManifold: lastDistanceToManifold ?? 0
                )
            }
        }

        // 1. Update menu lock reference counter
        if case .menuTrackingChanged(let active, _) = input.event {
            if active {
                menuTrackingCount += 1
            } else {
                menuTrackingCount = max(0, menuTrackingCount - 1)
            }
        }

        // Determine current spatial cursor & dt kinematics when event carries a point
        let eventPoint = extractPoint(from: input.event)
        var dt: TimeInterval = 0
        var dM: CGFloat = lastDistanceToManifold ?? 0
        var dDot: CGFloat = 0
        var isAimingAtAux = false

        if let point = eventPoint {
            dM = Self.distanceToManifold(point: point, topology: input.topology, config: config)
            if let prevP = lastPoint, let prevT = lastTimestamp, let prevD = lastDistanceToManifold {
                let rawDt = input.timestamp - prevT
                if rawDt > 0 {
                    dt = min(max(rawDt, config.minDeltaTimeSec), config.maxDeltaTimeSec)
                    let instVx = (point.x - prevP.x) / dt
                    let instVy = (point.y - prevP.y) / dt
                    let a = config.velocityEMAAlpha
                    velocityEMA = CGVector(
                        dx: a * instVx + (1 - a) * velocityEMA.dx,
                        dy: a * instVy + (1 - a) * velocityEMA.dy
                    )
                    dDot = (dM - prevD) / dt
                }
            }
            isAimingAtAux = Self.computeIsAimingAtAuxiliary(
                point: point,
                prevPoint: lastPoint,
                velocity: velocityEMA,
                distanceToManifold: dM,
                topology: input.topology,
                config: config
            )
            lastPoint = point
            lastTimestamp = input.timestamp
            lastDistanceToManifold = dM
        } else if let prevT = lastTimestamp {
            let rawDt = input.timestamp - prevT
            if rawDt > 0 {
                dt = min(max(rawDt, config.minDeltaTimeSec), config.maxDeltaTimeSec)
            }
        }

        // 2. Hard modal / menu / newborn child construction locks
        let isHardLockedNow = menuTrackingCount > 0 || input.topology.hasModalSheet || input.topology.hasNewbornAuxiliarySurface
        if isHardLockedNow {
            phase = .hardLocked
            stabilityBudget = 1.0
            exitStartTimestamp = nil
            aimElapsedSec = 0
            hardDistanceStreak = 0
            ballisticDurationSec = 0
            ballisticDisplacement = 0
            let lockSampling: SamplingMode = (input.topology.hasNewbornAuxiliarySurface && !input.topology.isInsideTrackedView)
                ? .kinematic30Hz
                : .off
            return Decision(
                action: .stayOpen,
                phase: .hardLocked,
                sampling: lockSampling,
                stabilityBudget: stabilityBudget,
                distanceToManifold: dM
            )
        }

        // Transition out of hardLocked (e.g. menu closed or newborn lock matured)
        if phase == .hardLocked {
            let syncPoint = eventPoint ?? lastPoint
            let syncD = syncPoint.map { Self.distanceToManifold(point: $0, topology: input.topology, config: config) } ?? dM
            dM = syncD
            lastDistanceToManifold = syncD
            if syncD == 0 {
                return enterSafeZone(topology: input.topology)
            }
            if input.topology.supportsCopyRoundTrip {
                return enterCopyRoundTripPending(
                    timestamp: input.timestamp,
                    pasteboardChangeCount: input.pasteboardChangeCount,
                    distance: syncD,
                    countedExternalClick: false
                )
            }
            phase = .overshootGrace
            stabilityBudget = 1.0
            exitStartTimestamp = input.timestamp
            unlockFloorUntil = input.timestamp + config.postUnlockGraceSec
            aimElapsedSec = 0
            hardDistanceStreak = 0
            ballisticDurationSec = 0
            ballisticDisplacement = 0
            return Decision(
                action: .stayOpen,
                phase: .overshootGrace,
                sampling: .kinematic30Hz,
                stabilityBudget: stabilityBudget,
                distanceToManifold: syncD
            )
        }

        // 3. Re-entering safe manifold (dM == 0) immediately restores insideSafeZone
        if eventPoint != nil && dM == 0 {
            return enterSafeZone(topology: input.topology)
        }

        // 4. Copy-paste round-trip phases (only when supportsCopyRoundTrip == true or already active)
        if phase == .copyRoundTripPending || phase == .copyRoundTripArmedReturn {
            return stepRoundTrip(input: input, distance: dM)
        }

        // 5. External mouseDown handling outside safe manifold
        if case .externalMouseDown = input.event {
            if dM == 0 {
                return enterSafeZone(topology: input.topology)
            }
            if input.topology.supportsCopyRoundTrip {
                return enterCopyRoundTripPending(
                    timestamp: input.timestamp,
                    pasteboardChangeCount: input.pasteboardChangeCount,
                    distance: dM,
                    countedExternalClick: true
                )
            }
            return retract(reason: .externalClick, distance: dM)
        }

        // Non-spatial external events when not in round-trip stay where they are
        if case .pasteboardSettleCheck = input.event {
            return Decision(
                action: .stayOpen,
                phase: phase,
                sampling: currentSamplingMode(phase: phase, distance: dM, topology: input.topology),
                stabilityBudget: stabilityBudget,
                distanceToManifold: dM
            )
        }
        if case .externalAppActivated = input.event {
            if input.topology.supportsCopyRoundTrip && phase != .insideSafeZone {
                return enterCopyRoundTripPending(
                    timestamp: input.timestamp,
                    pasteboardChangeCount: input.pasteboardChangeCount,
                    distance: dM,
                    countedExternalClick: false
                )
            }
            return Decision(
                action: .stayOpen,
                phase: phase,
                sampling: currentSamplingMode(phase: phase, distance: dM, topology: input.topology),
                stabilityBudget: stabilityBudget,
                distanceToManifold: dM
            )
        }

        // If cursor is still safely inside manifold (or first synthetic sample has dM == 0)
        if dM == 0 {
            return enterSafeZone(topology: input.topology)
        }

        // Pointer is outside safe manifold (dM > 0)
        if input.topology.supportsCopyRoundTrip {
            return enterCopyRoundTripPending(
                timestamp: input.timestamp,
                pasteboardChangeCount: input.pasteboardChangeCount,
                distance: dM,
                countedExternalClick: false
            )
        }

        // 6. Standard Kinematic Overshoot / Aiming Cone / Ballistic Escape (Layer 2)
        if exitStartTimestamp == nil {
            exitStartTimestamp = input.timestamp
        }
        let elapsedSinceExit = input.timestamp - (exitStartTimestamp ?? input.timestamp)
        let pastUnlockFloor = input.timestamp >= unlockFloorUntil

        if elapsedSinceExit > config.graceCapDurationSec && pastUnlockFloor {
            return retract(reason: .graceCapExceeded, distance: dM)
        }

        if isAimingAtAux && aimElapsedSec + dt <= config.aimMaxDurationSec {
            phase = .bridgeOrAiming
            aimElapsedSec += dt
            hardDistanceStreak = 0
            return Decision(
                action: .stayOpen,
                phase: .bridgeOrAiming,
                sampling: .kinematic30Hz,
                stabilityBudget: stabilityBudget,
                distanceToManifold: dM
            )
        }

        phase = .overshootGrace
        let hasAux = !input.topology.auxiliaryFrames.isEmpty
        let rMicro = hasAux ? config.microOvershootRadiusWithAux : config.microOvershootRadius
        let dHard = hasAux ? config.hardDistanceWithAux : config.hardDistance

        // Return-trajectory recharge
        if dDot < config.returnApproachSpeed {
            stabilityBudget = min(1.0, stabilityBudget + config.returnRechargeRatePerSec * dt)
            hardDistanceStreak = 0
            ballisticDurationSec = 0
            ballisticDisplacement = 0
        } else {
            // Hard distance confirmation streak
            if dM > dHard {
                hardDistanceStreak += 1
                if hardDistanceStreak >= config.hardDistanceConfirmFrames && pastUnlockFloor {
                    return retract(reason: .hardDistance, distance: dM)
                }
            } else {
                hardDistanceStreak = 0
            }

            // Ballistic escape triple gate (integrate radial escape impulse since leaving manifold)
            if dM > 0 && dDot > config.ballisticEscapeSpeed {
                ballisticDurationSec += dt
                ballisticDisplacement += dDot * dt
                if dM > rMicro
                    && ballisticDurationSec >= config.ballisticMinDurationSec
                    && ballisticDisplacement > config.ballisticMinDisplacement
                    && pastUnlockFloor {
                    return retract(reason: .ballisticEscape, distance: dM)
                }
            } else {
                ballisticDurationSec = 0
                if dDot <= 0 {
                    ballisticDisplacement = 0
                }
            }
        }

        // Normalized stability budget decay
        if dt > 0 && dDot >= config.returnApproachSpeed {
            if dM <= rMicro {
                stabilityBudget -= dt / max(0.05, config.microDecayDurationSec)
            } else {
                let speedTerm = Double(max(0, dDot)) / Double(max(1, config.velocityCouplingDistance))
                let decayRate = 1.0 / max(0.05, config.normalDecayDurationSec) + speedTerm
                stabilityBudget -= dt * decayRate
            }
            stabilityBudget = max(0, stabilityBudget)
        }

        if stabilityBudget <= 0 && pastUnlockFloor {
            return retract(reason: .budgetDepleted, distance: dM)
        }

        return Decision(
            action: .stayOpen,
            phase: .overshootGrace,
            sampling: .kinematic30Hz,
            stabilityBudget: stabilityBudget,
            distanceToManifold: dM
        )
    }

    // MARK: - Layer 3: Copy-Paste Round-Trip

    private mutating func enterCopyRoundTripPending(
        timestamp: TimeInterval,
        pasteboardChangeCount: Int,
        distance: CGFloat,
        countedExternalClick: Bool
    ) -> Decision {
        phase = .copyRoundTripPending
        stabilityBudget = 1.0
        baselinePasteboardChangeCount = pasteboardChangeCount
        lastObservedPasteboardChangeCount = pasteboardChangeCount
        roundTripStartTimestamp = timestamp
        armedReturnStartTimestamp = nil
        roundTripClickCount = countedExternalClick ? 1 : 0
        postCopyExternalClickCount = 0
        externalAppSwitchCount = 0
        lastExternalBundleID = nil
        if countedExternalClick {
            pendingSettleDeadline = timestamp + Double(config.pasteboardSettleDelayMs) / 1000.0
        } else {
            pendingSettleDeadline = nil
        }

        return Decision(
            action: .stayOpen,
            phase: .copyRoundTripPending,
            sampling: distance <= config.approachBandDistance ? .kinematic30Hz : .roundTrip4Hz,
            stabilityBudget: stabilityBudget,
            distanceToManifold: distance,
            schedulePasteboardCheckAfterMs: countedExternalClick ? config.pasteboardSettleDelayMs : nil
        )
    }

    private mutating func promoteToArmedReturn(
        timestamp: TimeInterval,
        pasteboardChangeCount: Int,
        distance: CGFloat
    ) -> Decision {
        phase = .copyRoundTripArmedReturn
        lastObservedPasteboardChangeCount = pasteboardChangeCount
        armedReturnStartTimestamp = timestamp
        postCopyExternalClickCount = 0
        pendingSettleDeadline = nil
        return Decision(
            action: .stayOpen,
            phase: .copyRoundTripArmedReturn,
            sampling: distance <= config.approachBandDistance ? .kinematic30Hz : .roundTrip4Hz,
            stabilityBudget: 1.0,
            distanceToManifold: distance,
            schedulePasteboardCheckAfterMs: nil
        )
    }

    private mutating func stepRoundTrip(input: Input, distance dM: CGFloat) -> Decision {
        var requestSettleMs: Int?

        if phase == .copyRoundTripPending {
            if input.pasteboardChangeCount != baselinePasteboardChangeCount {
                return promoteToArmedReturn(
                    timestamp: input.timestamp,
                    pasteboardChangeCount: input.pasteboardChangeCount,
                    distance: dM
                )
            }

            switch input.event {
            case .externalAppActivated(let bundleID):
                if bundleID != lastExternalBundleID {
                    lastExternalBundleID = bundleID
                    externalAppSwitchCount += 1
                    if externalAppSwitchCount >= config.copyRoundTripMaxAppSwitches {
                        return retract(reason: .roundTripAppSwitched, distance: dM)
                    }
                }

            case .externalMouseDown:
                roundTripClickCount += 1
                pendingSettleDeadline = input.timestamp + Double(config.pasteboardSettleDelayMs) / 1000.0
                requestSettleMs = config.pasteboardSettleDelayMs

            case .pasteboardSettleCheck:
                pendingSettleDeadline = nil
                if input.pasteboardChangeCount != baselinePasteboardChangeCount {
                    return promoteToArmedReturn(
                        timestamp: input.timestamp,
                        pasteboardChangeCount: input.pasteboardChangeCount,
                        distance: dM
                    )
                }
                if roundTripClickCount >= config.copyRoundTripMaxClicks {
                    return retract(reason: .roundTripClickBudgetExhausted, distance: dM)
                }

            default:
                if let deadline = pendingSettleDeadline, input.timestamp >= deadline {
                    pendingSettleDeadline = nil
                    if roundTripClickCount >= config.copyRoundTripMaxClicks {
                        return retract(reason: .roundTripClickBudgetExhausted, distance: dM)
                    }
                }
            }

            let start = roundTripStartTimestamp ?? input.timestamp
            let settleCleared = pendingSettleDeadline == nil || input.timestamp >= (pendingSettleDeadline ?? -.infinity)
            if input.timestamp - start >= config.copyRoundTripProvisionalTimeoutSec && settleCleared {
                return retract(reason: .roundTripTimeout, distance: dM)
            }

            return Decision(
                action: .stayOpen,
                phase: .copyRoundTripPending,
                sampling: dM <= config.approachBandDistance ? .kinematic30Hz : .roundTrip4Hz,
                stabilityBudget: 1.0,
                distanceToManifold: dM,
                schedulePasteboardCheckAfterMs: requestSettleMs
            )
        }

        // phase == .copyRoundTripArmedReturn
        if input.pasteboardChangeCount != lastObservedPasteboardChangeCount {
            // User copied something newer: refresh return window & reset post-copy clicks
            return promoteToArmedReturn(
                timestamp: input.timestamp,
                pasteboardChangeCount: input.pasteboardChangeCount,
                distance: dM
            )
        }

        switch input.event {
        case .externalMouseDown:
            postCopyExternalClickCount += 1
            pendingSettleDeadline = input.timestamp + Double(config.pasteboardSettleDelayMs) / 1000.0
            requestSettleMs = config.pasteboardSettleDelayMs

        case .pasteboardSettleCheck:
            pendingSettleDeadline = nil
            if input.pasteboardChangeCount != lastObservedPasteboardChangeCount {
                return promoteToArmedReturn(
                    timestamp: input.timestamp,
                    pasteboardChangeCount: input.pasteboardChangeCount,
                    distance: dM
                )
            }
            if postCopyExternalClickCount >= config.copyRoundTripPostCopyMaxClicks {
                return retract(reason: .postCopyUsedElsewhere, distance: dM)
            }

        default:
            if let deadline = pendingSettleDeadline, input.timestamp >= deadline {
                pendingSettleDeadline = nil
                if postCopyExternalClickCount >= config.copyRoundTripPostCopyMaxClicks {
                    return retract(reason: .postCopyUsedElsewhere, distance: dM)
                }
            }
        }

        let start = armedReturnStartTimestamp ?? input.timestamp
        let settleCleared = pendingSettleDeadline == nil || input.timestamp >= (pendingSettleDeadline ?? -.infinity)
        if input.timestamp - start >= config.copyRoundTripReturnTimeoutSec && settleCleared {
            return retract(reason: .roundTripTimeout, distance: dM)
        }

        return Decision(
            action: .stayOpen,
            phase: .copyRoundTripArmedReturn,
            sampling: dM <= config.approachBandDistance ? .kinematic30Hz : .roundTrip4Hz,
            stabilityBudget: 1.0,
            distanceToManifold: dM,
            schedulePasteboardCheckAfterMs: requestSettleMs
        )
    }

    // MARK: - State Helpers

    private mutating func enterSafeZone(topology: Topology) -> Decision {
        phase = .insideSafeZone
        stabilityBudget = 1.0
        exitStartTimestamp = nil
        aimElapsedSec = 0
        hardDistanceStreak = 0
        ballisticDurationSec = 0
        ballisticDisplacement = 0
        clearRoundTripState()
        let sampling: SamplingMode = topology.isInsideTrackedView ? .off : .kinematic30Hz
        return Decision(
            action: .stayOpen,
            phase: .insideSafeZone,
            sampling: sampling,
            stabilityBudget: stabilityBudget,
            distanceToManifold: 0
        )
    }

    private mutating func retract(reason: RetractReason, distance: CGFloat) -> Decision {
        phase = .retracted
        stabilityBudget = 0
        return Decision(
            action: .retractNow(reason),
            phase: .retracted,
            sampling: .off,
            stabilityBudget: 0,
            distanceToManifold: distance
        )
    }

    private mutating func clearTransientKinematics() {
        lastPoint = nil
        lastTimestamp = nil
        lastDistanceToManifold = nil
        velocityEMA = .zero
        exitStartTimestamp = nil
        aimElapsedSec = 0
        hardDistanceStreak = 0
        ballisticDurationSec = 0
        ballisticDisplacement = 0
    }

    private mutating func clearRoundTripState() {
        roundTripStartTimestamp = nil
        armedReturnStartTimestamp = nil
        roundTripClickCount = 0
        postCopyExternalClickCount = 0
        externalAppSwitchCount = 0
        lastExternalBundleID = nil
        pendingSettleDeadline = nil
    }

    private func currentSamplingMode(phase: Decision.Phase, distance: CGFloat, topology: Topology) -> SamplingMode {
        switch phase {
        case .retracted:
            return .off
        case .hardLocked:
            return (topology.hasNewbornAuxiliarySurface && !topology.isInsideTrackedView) ? .kinematic30Hz : .off
        case .insideSafeZone:
            return topology.isInsideTrackedView ? .off : .kinematic30Hz
        case .bridgeOrAiming, .overshootGrace:
            return .kinematic30Hz
        case .copyRoundTripPending, .copyRoundTripArmedReturn:
            return distance <= config.approachBandDistance ? .kinematic30Hz : .roundTrip4Hz
        }
    }

    private func extractPoint(from event: Event) -> CGPoint? {
        switch event {
        case .surfaceEntered(let p),
             .surfaceExited(let p),
             .pointerSample(let p),
             .externalMouseDown(let p):
            return p
        case .menuTrackingChanged(_, let cursor):
            return cursor
        case .pasteboardSettleCheck, .externalAppActivated, .escapePressed:
            return nil
        }
    }

    // MARK: - Layer 1: Pure Manifold Geometry (Bridge + Omnidirectional Euclidean SDF)

    /// Builds an axis-agnostic trapezoid bridge quad connecting `panel` and `aux` when their overlap
    /// is below `bridgeOverlapRatioLimit` (so `4-12pt` popover arrow overlaps still bridge seamlessly).
    public static func buildBridgeQuad(
        panel: CGRect,
        aux: CGRect,
        config: EdgeContinuityRetractConfig = .default
    ) -> [CGPoint]? {
        guard !panel.isEmpty, !aux.isEmpty else { return nil }
        let panelArea = panel.width * panel.height
        let auxArea = aux.width * aux.height
        let minArea = min(panelArea, auxArea)
        guard minArea > 0 else { return nil }

        let inter = panel.intersection(aux)
        let overlapArea: CGFloat = inter.isNull ? 0 : (inter.width * inter.height)
        if overlapArea / minArea >= config.bridgeOverlapRatioLimit {
            return nil
        }

        let dxRight = aux.minX - panel.maxX
        let dxLeft = panel.minX - aux.maxX
        let dyUp = aux.minY - panel.maxY
        let dyDown = panel.minY - aux.maxY
        let maxSep = max(max(dxRight, dxLeft), max(dyUp, dyDown))

        let funnel = config.bridgeFunnelPadding
        let insetPad = config.bridgeOverlapInsetPadding

        if dxRight == maxSep {
            let inset = dxRight < 0 ? min(aux.width * 0.25, -dxRight + insetPad) : 0
            let x0 = panel.maxX
            let x1 = max(x0 + 1, aux.minX + inset)
            let y0Min = clamp(aux.minY - funnel, min: panel.minY, max: panel.maxY)
            let y0Max = clamp(aux.maxY + funnel, min: panel.minY, max: panel.maxY)
            return [
                CGPoint(x: x0, y: y0Min),
                CGPoint(x: x1, y: aux.minY),
                CGPoint(x: x1, y: aux.maxY),
                CGPoint(x: x0, y: y0Max),
            ]
        } else if dxLeft == maxSep {
            let inset = dxLeft < 0 ? min(aux.width * 0.25, -dxLeft + insetPad) : 0
            let x0 = panel.minX
            let x1 = min(x0 - 1, aux.maxX - inset)
            let y0Min = clamp(aux.minY - funnel, min: panel.minY, max: panel.maxY)
            let y0Max = clamp(aux.maxY + funnel, min: panel.minY, max: panel.maxY)
            return [
                CGPoint(x: x1, y: aux.minY),
                CGPoint(x: x0, y: y0Min),
                CGPoint(x: x0, y: y0Max),
                CGPoint(x: x1, y: aux.maxY),
            ]
        } else if dyUp == maxSep {
            let inset = dyUp < 0 ? min(aux.height * 0.25, -dyUp + insetPad) : 0
            let y0 = panel.maxY
            let y1 = max(y0 + 1, aux.minY + inset)
            let x0Min = clamp(aux.minX - funnel, min: panel.minX, max: panel.maxX)
            let x0Max = clamp(aux.maxX + funnel, min: panel.minX, max: panel.maxX)
            return [
                CGPoint(x: x0Min, y: y0),
                CGPoint(x: x0Max, y: y0),
                CGPoint(x: aux.maxX, y: y1),
                CGPoint(x: aux.minX, y: y1),
            ]
        } else {
            let inset = dyDown < 0 ? min(aux.height * 0.25, -dyDown + insetPad) : 0
            let y0 = panel.minY
            let y1 = min(y0 - 1, aux.maxY - inset)
            let x0Min = clamp(aux.minX - funnel, min: panel.minX, max: panel.maxX)
            let x0Max = clamp(aux.maxX + funnel, min: panel.minX, max: panel.maxX)
            return [
                CGPoint(x: aux.minX, y: y1),
                CGPoint(x: aux.maxX, y: y1),
                CGPoint(x: x0Max, y: y0),
                CGPoint(x: x0Min, y: y0),
            ]
        }
    }

    /// Omnidirectional Euclidean distance from `point` to the safe manifold union
    /// `panelFrame ∪ auxiliaryFrames ∪ bridges`, with physical-bezel dead-zone clamping
    /// when `!hasAdjacentScreenAtDockEdge`.
    public static func distanceToManifold(
        point: CGPoint,
        topology: Topology,
        config: EdgeContinuityRetractConfig = .default
    ) -> CGFloat {
        let panel = topology.panelFrame
        guard !panel.isEmpty else { return 0 }

        var effectivePoint = point
        if !topology.hasAdjacentScreenAtDockEdge {
            switch topology.dockSide {
            case .left:
                if effectivePoint.y >= panel.minY && effectivePoint.y <= panel.maxY && effectivePoint.x < panel.minX {
                    effectivePoint.x = panel.minX
                }
            case .right:
                if effectivePoint.y >= panel.minY && effectivePoint.y <= panel.maxY && effectivePoint.x > panel.maxX {
                    effectivePoint.x = panel.maxX
                }
            case .top:
                if effectivePoint.x >= panel.minX && effectivePoint.x <= panel.maxX && effectivePoint.y > panel.maxY {
                    effectivePoint.y = panel.maxY
                }
            }
        }

        var best = distanceToRect(effectivePoint, rect: panel)
        if best == 0 { return 0 }

        for aux in topology.auxiliaryFrames where !aux.isEmpty {
            let dAux = distanceToRect(effectivePoint, rect: aux)
            if dAux < best { best = dAux }
            if best == 0 { return 0 }

            if let quad = buildBridgeQuad(panel: panel, aux: aux, config: config) {
                let dBridge = distanceToConvexPolygon(effectivePoint, vertices: quad)
                if dBridge < best { best = dBridge }
                if best == 0 { return 0 }
            }
        }
        return best
    }

    // MARK: - Layer 2: Aiming Safe Cone

    private static func computeIsAimingAtAuxiliary(
        point: CGPoint,
        prevPoint: CGPoint?,
        velocity: CGVector,
        distanceToManifold: CGFloat,
        topology: Topology,
        config: EdgeContinuityRetractConfig
    ) -> Bool {
        guard distanceToManifold > 0, !topology.auxiliaryFrames.isEmpty else {
            return false
        }
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed >= config.aimMinSpeed else {
            return false
        }
        let dir = CGVector(dx: velocity.dx / speed, dy: velocity.dy / speed)
        let rawRadius = config.aimRadiusMax * (config.aimReferenceSpeed / max(config.aimReferenceSpeed, speed))
        let rAim = clamp(rawRadius, min: config.aimRadiusMin, max: config.aimRadiusMax)

        for aux in topology.auxiliaryFrames where !aux.isEmpty {
            let inflated = aux.insetBy(dx: -rAim, dy: -rAim)
            guard rayIntersectsRect(origin: point, dir: dir, rect: inflated) else {
                continue
            }
            if let prev = prevPoint {
                if distanceToRect(point, rect: aux) < distanceToRect(prev, rect: aux) {
                    return true
                }
            } else {
                let cx = clamp(point.x, min: aux.minX, max: aux.maxX)
                let cy = clamp(point.y, min: aux.minY, max: aux.maxY)
                let dot = (cx - point.x) * dir.dx + (cy - point.y) * dir.dy
                if dot > 0 {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Geometric Primitives

    private static func clamp(_ value: CGFloat, min minVal: CGFloat, max maxVal: CGFloat) -> CGFloat {
        if maxVal < minVal { return minVal }
        return Swift.min(Swift.max(value, minVal), maxVal)
    }

    private static func distanceToRect(_ p: CGPoint, rect: CGRect) -> CGFloat {
        let dx: CGFloat = p.x < rect.minX ? (rect.minX - p.x) : (p.x > rect.maxX ? (p.x - rect.maxX) : 0)
        let dy: CGFloat = p.y < rect.minY ? (rect.minY - p.y) : (p.y > rect.maxY ? (p.y - rect.maxY) : 0)
        return hypot(dx, dy)
    }

    private static func distanceToConvexPolygon(_ p: CGPoint, vertices: [CGPoint]) -> CGFloat {
        guard vertices.count >= 3 else { return .infinity }
        var hasPos = false
        var hasNeg = false
        var minDist = CGFloat.infinity

        for i in 0..<vertices.count {
            let a = vertices[i]
            let b = vertices[(i + 1) % vertices.count]
            let cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
            if cross > 1e-6 { hasPos = true }
            else if cross < -1e-6 { hasNeg = true }

            let dSeg = distanceToSegment(p, a: a, b: b)
            if dSeg < minDist { minDist = dSeg }
        }
        if !(hasPos && hasNeg) {
            return 0
        }
        return minDist
    }

    private static func distanceToSegment(_ p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        if lenSq <= 1e-9 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = clamp(((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq, min: 0, max: 1)
        let projX = a.x + t * abx
        let projY = a.y + t * aby
        return hypot(p.x - projX, p.y - projY)
    }

    private static func rayIntersectsRect(origin: CGPoint, dir: CGVector, rect: CGRect) -> Bool {
        var tMin: CGFloat = 0
        var tMax: CGFloat = .infinity

        if abs(dir.dx) < 1e-9 {
            if origin.x < rect.minX || origin.x > rect.maxX { return false }
        } else {
            let invD = 1.0 / dir.dx
            var t1 = (rect.minX - origin.x) * invD
            var t2 = (rect.maxX - origin.x) * invD
            if t1 > t2 { swap(&t1, &t2) }
            tMin = max(tMin, t1)
            tMax = min(tMax, t2)
            if tMin > tMax { return false }
        }

        if abs(dir.dy) < 1e-9 {
            if origin.y < rect.minY || origin.y > rect.maxY { return false }
        } else {
            let invD = 1.0 / dir.dy
            var t1 = (rect.minY - origin.y) * invD
            var t2 = (rect.maxY - origin.y) * invD
            if t1 > t2 { swap(&t1, &t2) }
            tMin = max(tMin, t1)
            tMax = min(tMax, t2)
            if tMin > tMax { return false }
        }

        return tMax >= 0
    }
}
