import Foundation

/// Running pointer statistics (trackpad or mouse) for one (window, device, app category).
struct PointerAccumulator {
    static let continuousMoveGap = 0.1     // s; moves closer than this count as moving time
    static let segmentPause = 0.5          // s; a pause starts a new aiming segment
    static let minSegmentPath = 20.0       // px; shorter segments say nothing about accuracy
    static let minStepForDirection = 2.0   // px
    static let misclickWindow = 0.25...1.5 // s between click and corrective re-click
    static let misclickMaxCorrection = 2.0...40.0 // px moved between the two clicks
    static let minimumMoveEvents = 50
    static let overshootMargin = 5.0       // px past the target along the approach axis
    static let submovementReversal = 2.0   // px backwards along the axis = new sub-movement
    static let restWindow = 0.3            // s before a click
    static let restMaxDisplacement = 3.0   // px net movement for "at rest"
    static let maxSegmentPoints = 512
    static let hesitationGap = 0.1         // s; up to `segmentPause` = a short stop, longer = a new movement
    static let minMovementPath = 80.0      // px; shorter movements are nudges
    static let minimumMovements = 8

    private(set) var moveEvents = 0
    private var scrollEvents = 0
    private(set) var clicks = 0
    private var misclicks = 0
    private var distance = 0.0
    private var movingTime = 0.0
    private var directionChanges = 0
    private var lastMoveTime: Double?
    private var lastVector: (dx: Double, dy: Double)?
    private var segmentStart: (x: Double, y: Double)?
    private var segmentPath = 0.0
    private var efficiencies: [Double] = []
    private var lastClickTime: Double?
    private var pathSinceClick = 0.0

    // Movements, whether or not they end in a click.
    private var movementPath = 0.0
    private var movementTime = 0.0
    private var movementUsed = false       // a click or scroll came out of it
    private var movements = 0
    private var aimlessMovements = 0
    private var movementSpeeds: [Double] = []
    private var hesitations = 0

    // Target approach: positions of the current aiming segment.
    private var segmentPoints: [(t: Double, x: Double, y: Double, step: Double)] = []
    private var overshoots = 0
    private var aimedClicks = 0
    private var submovements: [Double] = []
    private var braking: [Double] = []
    private var restJitter: [Double] = []

    // Scrolling.
    private var lastScrollSign = 0
    private var scrollReversals = 0

    var isEmpty: Bool { moveEvents == 0 && clicks == 0 && scrollEvents == 0 }

    mutating func add(kind: RawEventKind, time t: Double, dx: Double, dy: Double, x: Double, y: Double) {
        switch kind {
        case .pointerMove:
            moveEvents += 1
            let step = (dx * dx + dy * dy).squareRoot()
            distance += step
            pathSinceClick += step
            if let last = lastMoveTime {
                let gap = t - last
                if gap >= 0, gap < Self.continuousMoveGap {
                    movingTime += gap
                    movementTime += gap
                }
                if gap > Self.segmentPause {
                    closeMovement()
                    startSegment(x: x - dx, y: y - dy, t: t)
                } else if gap >= Self.hesitationGap, movementPath >= Self.minSegmentPath {
                    hesitations += 1
                }
            }
            movementPath += step
            if segmentStart == nil { startSegment(x: x - dx, y: y - dy, t: t) }
            segmentPath += step
            if segmentPoints.count < Self.maxSegmentPoints { segmentPoints.append((t, x, y, step)) }
            if step >= Self.minStepForDirection {
                if let v = lastVector, v.dx * dx + v.dy * dy < 0 { directionChanges += 1 }
                lastVector = (dx, dy)
            }
            lastMoveTime = t

        case .primaryDown, .secondaryDown:
            clicks += 1
            movementUsed = true
            if let start = segmentStart, segmentPath >= Self.minSegmentPath {
                let straight = ((x - start.x) * (x - start.x) + (y - start.y) * (y - start.y)).squareRoot()
                efficiencies.append(min(1, straight / segmentPath))
                analyzeApproach(start: start, targetX: x, targetY: y, clickTime: t)
            }
            measureRest(clickTime: t)
            segmentStart = nil
            segmentPath = 0
            segmentPoints.removeAll(keepingCapacity: true)
            lastVector = nil
            // A quick re-click after a small corrective move = the first click missed.
            // Plain double-clicks (no movement, < 0.25 s) are excluded.
            if let last = lastClickTime,
               Self.misclickWindow.contains(t - last),
               Self.misclickMaxCorrection.contains(pathSinceClick) {
                misclicks += 1
            }
            lastClickTime = t
            pathSinceClick = 0

        case .scroll:
            scrollEvents += 1
            movementUsed = true
            // Vertical scroll direction; tiny momentum jitter is ignored.
            let sign = dy > 0.5 ? 1 : (dy < -0.5 ? -1 : 0)
            if sign != 0 {
                if lastScrollSign != 0, sign != lastScrollSign { scrollReversals += 1 }
                lastScrollSign = sign
            }

        case .primaryUp, .keyDown, .keyUp, .deleteRepeat:
            break
        }
    }

    mutating func breakContinuity() {
        closeMovement()
        lastMoveTime = nil
        lastVector = nil
        segmentStart = nil
        segmentPath = 0
        segmentPoints.removeAll(keepingCapacity: true)
        lastClickTime = nil
        pathSinceClick = 0
        lastScrollSign = 0
    }

    private mutating func closeMovement() {
        if movementPath >= Self.minMovementPath {
            movements += 1
            if !movementUsed { aimlessMovements += 1 }
            if movementTime > 0 { movementSpeeds.append(movementPath / movementTime) }
        }
        movementPath = 0
        movementTime = 0
        movementUsed = false
    }

    private mutating func startSegment(x: Double, y: Double, t: Double) {
        segmentStart = (x, y)
        segmentPath = 0
        lastVector = nil
        segmentPoints.removeAll(keepingCapacity: true)
    }

    /// Projects the path onto the start → target axis: overshoot = went past the
    /// target, sub-movements = backward corrections, braking = time share in the last 10 %.
    private mutating func analyzeApproach(start: (x: Double, y: Double), targetX: Double, targetY: Double, clickTime: Double) {
        let ax = targetX - start.x, ay = targetY - start.y
        let length = (ax * ax + ay * ay).squareRoot()
        guard length >= Self.minSegmentPath, segmentPoints.count >= 3,
              let first = segmentPoints.first else { return }
        let ux = ax / length, uy = ay / length
        aimedClicks += 1

        var maxProjection = 0.0
        var peak = 0.0
        var corrections = 0
        var goingBack = false
        var reachedNear: Double?
        for p in segmentPoints {
            let projection = (p.x - start.x) * ux + (p.y - start.y) * uy
            maxProjection = max(maxProjection, projection)
            if projection > peak {
                peak = projection
                goingBack = false
            } else if !goingBack, peak - projection >= Self.submovementReversal {
                corrections += 1
                goingBack = true
            }
            if reachedNear == nil, projection >= 0.9 * length { reachedNear = p.t }
        }
        if maxProjection > length + Self.overshootMargin { overshoots += 1 }
        submovements.append(Double(corrections))
        let total = clickTime - first.t
        if total > 0.05, let near = reachedNear {
            braking.append(min(1, max(0, (clickTime - near) / total)))
        }
    }

    private mutating func measureRest(clickTime: Double) {
        let recent = segmentPoints.filter { clickTime - $0.t <= Self.restWindow && $0.t <= clickTime }
        guard recent.count >= 2, let first = recent.first, let last = recent.last else { return }
        let net = ((last.x - first.x) * (last.x - first.x) + (last.y - first.y) * (last.y - first.y)).squareRoot()
        guard net <= Self.restMaxDisplacement else { return }
        restJitter.append(recent.dropFirst().reduce(0) { $0 + $1.step })
    }

    func makeWindow(start: Date, duration: TimeInterval, device: DeviceClass,
                    appCategory: AppCategory, duringCall: Bool) -> PointerWindow? {
        guard moveEvents >= Self.minimumMoveEvents else { return nil }
        // The movement still open at the end of the window counts like the others.
        var closed = self
        closed.closeMovement()
        let pointerEvents = moveEvents + scrollEvents
        var window = PointerWindow(
            id: UUID(),
            start: start,
            duration: duration,
            device: device,
            appCategory: appCategory,
            moveEvents: moveEvents,
            speedPxPerSec: movingTime > 0 ? distance / movingTime : .nan,
            pathEfficiency: efficiencies.isEmpty ? .nan : RobustStats.median(efficiencies),
            directionChangesPer1000Px: distance > 0 ? Double(directionChanges) / distance * 1000 : .nan,
            clicks: clicks,
            misclicks: misclicks,
            scrollShare: pointerEvents > 0 ? Double(scrollEvents) / Double(pointerEvents) : .nan,
            duringCall: duringCall
        )
        if scrollEvents >= 20 { window.scrollReversalRate = Double(scrollReversals) / Double(scrollEvents) * 100 }
        if aimedClicks >= 5 {
            window.overshootShare = Double(overshoots) / Double(aimedClicks)
            window.submovementsMedian = RobustStats.median(submovements)
        }
        if braking.count >= 5 { window.brakingShare = RobustStats.median(braking) }
        if restJitter.count >= 5 { window.restJitterPx = RobustStats.median(restJitter) }
        window.metrics = PointerWindow.currentMetrics
        if distance > 0 { window.hesitationsPer1000Px = Double(hesitations) / distance * 1000 }
        if closed.movements >= Self.minimumMovements {
            window.aimlessShare = Double(closed.aimlessMovements) / Double(closed.movements)
        }
        if closed.movementSpeeds.count >= Self.minimumMovements {
            let mean = RobustStats.mean(closed.movementSpeeds)
            window.paceCV = mean > 0 ? RobustStats.standardDeviation(closed.movementSpeeds) / mean : nil
        }
        return window
    }
}
