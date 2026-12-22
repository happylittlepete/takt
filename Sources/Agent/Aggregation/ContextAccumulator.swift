import Foundation

/// Work context across all devices and programs: activity, short lapses, breaks,
/// program switches, typing sessions. Times are monotonic seconds.
/// `workStart` and the open typing session survive window boundaries; the
/// per-window counters are reset by `resetWindow()`.
struct ContextAccumulator {
    static let activeGap = 10.0        // s; shorter gaps are continuous activity
    static let lapseRange = 10.0..<60.0
    static let breakLength = 300.0     // s without input = a real break
    static let sessionGap = 60.0       // s; ends a typing session
    static let sessionMinimumKeys = 20
    static let minimumActiveSeconds = 60.0
    /// Resume latency: time from an app switch to the first deliberate input
    /// (key, click, scroll). Shorter is a reflex, longer is not resuming.
    static let resumeRange = 0.15...30.0
    static let minimumResumes = 5

    // Across windows.
    private var lastInput: Double?
    private var workStart: Double?
    private var lastKey: Double?
    private var sessionKeys = 0
    private var lastSwitch: Double?
    private var pendingSwitch: Double?

    // Per window.
    private(set) var activeSeconds = 0.0
    private var lapses = 0
    private var lapseSeconds = 0.0
    private(set) var switches = 0
    private var dwells: [Double] = []
    private(set) var keystrokes = 0
    private var sessions = 0
    private var resumes: [Double] = []

    mutating func input(at t: Double, isKeystroke: Bool) {
        if let last = lastInput {
            let gap = t - last
            if gap >= 0 {
                if gap < Self.activeGap {
                    activeSeconds += gap
                } else if Self.lapseRange.contains(gap) {
                    lapses += 1
                    lapseSeconds += gap
                } else if gap >= Self.breakLength {
                    workStart = t
                }
            }
        }
        if workStart == nil { workStart = t }
        lastInput = t

        guard isKeystroke else { return }
        keystrokes += 1
        if let k = lastKey, t - k < Self.sessionGap {
            sessionKeys += 1
        } else {
            sessionKeys = 1
        }
        if sessionKeys == Self.sessionMinimumKeys { sessions += 1 }
        lastKey = t
    }

    mutating func appSwitch(at t: Double) {
        switches += 1
        if let last = lastSwitch, t > last { dwells.append(t - last) }
        lastSwitch = t
        pendingSwitch = t
    }

    /// A switch made by a program is not counted. The time in the app before it did not end
    /// by choice, so it is no dwell time either, and there is nothing to resume.
    mutating func programSwitch() {
        lastSwitch = nil
        pendingSwitch = nil
    }

    /// A key (not a modifier), click or scroll: closes a pending app switch.
    /// Inputs are drained in time order; switches arrive as they happen, so inputs
    /// from before the switch are ignored by the time check.
    mutating func deliberateInput(at t: Double) {
        guard let s = pendingSwitch, t >= s else { return }
        pendingSwitch = nil
        let latency = t - s
        if Self.resumeRange.contains(latency) { resumes.append(latency) }
    }

    /// Gaps: the time across a gap is neither activity nor a lapse. Sleep, lock and
    /// user switch also count as a break from work.
    mutating func breakContinuity(isBreak: Bool) {
        lastInput = nil
        lastKey = nil
        sessionKeys = 0
        pendingSwitch = nil
        if isBreak {
            workStart = nil
            lastSwitch = nil
        }
    }

    func makeWindow(start: Date, duration: TimeInterval, now: Double, duringCall: Bool) -> ContextWindow? {
        guard activeSeconds >= Self.minimumActiveSeconds || switches > 0 else { return nil }
        let reference = lastInput ?? now
        let resumeMedian = resumes.count >= Self.minimumResumes ? RobustStats.median(resumes) : nil
        let resumeTail: Double? = resumeMedian.flatMap { median in
            median > 0 ? RobustStats.quantile(resumes, 0.9) / median : nil
        }
        return ContextWindow(
            id: UUID(),
            start: start,
            duration: duration,
            activeSeconds: activeSeconds,
            appSwitches: switches,
            dwellMedianSec: dwells.isEmpty ? .nan : RobustStats.median(dwells),
            idleLapses: lapses,
            idleLapseSeconds: lapseSeconds,
            minutesSinceBreak: workStart.map { max(0, reference - $0) / 60 } ?? 0,
            keystrokes: keystrokes,
            typingSessions: sessions,
            duringCall: duringCall,
            resumeLatencyMedianSec: resumeMedian,
            resumeLatencyTailRatio: resumeTail)
    }

    mutating func resetWindow() {
        activeSeconds = 0
        lapses = 0
        lapseSeconds = 0
        switches = 0
        dwells.removeAll(keepingCapacity: true)
        keystrokes = 0
        sessions = 0
        resumes.removeAll(keepingCapacity: true)
    }
}
