import Foundation

/// Running keyboard statistics for one (window, device, app category).
/// Input: time in seconds, event kind, key category, hold time. Never a key code.
struct KeyboardAccumulator {
    static let longPause: Double = 2.0         // s, also burst boundary
    static let sessionBreak: Double = 60.0     // pauses longer than this are not typing rhythm
    static let maxHold: Double = 2.0           // s, older unmatched key-downs are discarded
    static let minimumKeystrokes = 20
    static let minimumIntervals = 10
    static let longCorrection = 5
    /// A correction this few keys after the last one: started, deleted, started again.
    static let restartWithinKeys = 8
    static let minimumCorrections = 5
    static let maxCorrectionPause = 10.0       // s; longer is a break, not picking up again

    private(set) var keystrokes = 0
    private(set) var deletes = 0
    private var holdsMs: [Double] = []
    private var pausesMs: [Double] = []
    /// In-burst inter-key intervals (< 2 s).
    private var ikisMs: [Double] = []
    private var preWordMs: [Double] = []
    private var intraWordMs: [Double] = []
    private var deleteRuns: [Int] = []
    private var currentDeleteRun = 0
    private var repeatedDeletes = 0
    private var undos = 0
    private var restarts = 0
    private var correctionPausesMs: [Double] = []
    private var lastDelete: Double?
    /// Keys typed since the last correction; nil before the first one.
    private var keysSinceCorrection: Int?
    private var bursts: [Int] = []
    private var currentBurst = 0
    private var lastKeyDown: Double?
    private var lastCategory: KeyCategory?
    /// Fallback pairing when the tap could not measure the hold (FIFO per category).
    private var openDowns: [KeyCategory: [Double]] = [:]

    var isEmpty: Bool { keystrokes == 0 }

    mutating func add(kind: RawEventKind, category: KeyCategory, time t: Double, holdMs: Double = 0) {
        switch kind {
        case .keyDown:
            openDowns[category, default: []].append(t)
            guard category != .modifier else { return }
            keystrokes += 1
            trackCorrection(category, at: t)
            if let last = lastKeyDown {
                let gap = t - last
                if gap >= 0, gap < Self.sessionBreak { pausesMs.append(gap * 1000) }
                if gap >= 0, gap < Self.longPause {
                    ikisMs.append(gap * 1000)
                    if category == .character {
                        if lastCategory == .space { preWordMs.append(gap * 1000) }
                        if lastCategory == .character { intraWordMs.append(gap * 1000) }
                    }
                }
                if gap >= Self.longPause { closeBurst() }
            }
            currentBurst += 1
            lastKeyDown = t
            lastCategory = category

        case .deleteRepeat:
            repeatedDeletes += 1
            currentDeleteRun += 1
            lastDelete = t
            // The next pause starts when the key lets go, not when it went down.
            lastKeyDown = t
            lastCategory = .delete

        case .keyUp:
            var queue = openDowns[category] ?? []
            while let first = queue.first, t - first > Self.maxHold { queue.removeFirst() }
            let down = queue.isEmpty ? nil : queue.removeFirst()
            openDowns[category] = queue
            // Hold time only for letters: modifiers, space and delete have their own motor patterns.
            guard category == .character else { return }
            if holdMs > 0 {
                holdsMs.append(holdMs)
            } else if let down {
                holdsMs.append((t - down) * 1000)
            }

        default:
            break
        }
    }

    /// Called at every gap (pause, lock, secure input, tap disabled): the time across
    /// a gap is not typing rhythm.
    mutating func breakContinuity() {
        lastKeyDown = nil
        lastCategory = nil
        closeBurst()
        closeDeleteRun()
        lastDelete = nil
        keysSinceCorrection = nil
        openDowns.removeAll(keepingCapacity: true)
    }

    private mutating func trackCorrection(_ category: KeyCategory, at t: Double) {
        switch category {
        case .delete:
            deletes += 1
            if currentDeleteRun == 0, let keys = keysSinceCorrection, (1...Self.restartWithinKeys).contains(keys) {
                restarts += 1
            }
            currentDeleteRun += 1
            lastDelete = t
        case .undo:
            undos += 1
        case .shortcut, .modifier:
            break
        case .character, .space, .enter, .navigation, .other:
            if currentDeleteRun > 0 {
                if category == .character, let last = lastDelete, t >= last, t - last < Self.maxCorrectionPause {
                    correctionPausesMs.append((t - last) * 1000)
                }
                closeDeleteRun()
                keysSinceCorrection = 0
            }
            keysSinceCorrection = keysSinceCorrection.map { $0 + 1 }
        }
    }

    private mutating func closeBurst() {
        if currentBurst > 0 { bursts.append(currentBurst) }
        currentBurst = 0
    }

    private mutating func closeDeleteRun() {
        if currentDeleteRun > 0 { deleteRuns.append(currentDeleteRun) }
        currentDeleteRun = 0
    }

    func makeWindow(start: Date, duration: TimeInterval, device: DeviceClass,
                    appCategory: AppCategory, duringCall: Bool) -> KeyboardWindow? {
        guard keystrokes >= Self.minimumKeystrokes else { return nil }
        let allBursts = currentBurst > 0 ? bursts + [currentBurst] : bursts
        let runs = currentDeleteRun > 0 ? deleteRuns + [currentDeleteRun] : deleteRuns
        let holds = RobustStats.sorted(holdsMs)
        let holdMedian = RobustStats.quantile(sorted: holds, 0.5)
        let pauses = RobustStats.sorted(pausesMs)
        let longPauses = pauses.reduce(0) { $0 + ($1 >= Self.longPause * 1000 ? 1 : 0) }

        var window = KeyboardWindow(
            id: UUID(),
            start: start,
            duration: duration,
            device: device,
            appCategory: appCategory,
            keystrokes: keystrokes,
            holdMedianMs: holdMedian,
            holdSpreadMs: RobustStats.mad(holds, median: holdMedian),
            pauseP25Ms: RobustStats.quantile(sorted: pauses, 0.25),
            pauseP50Ms: RobustStats.quantile(sorted: pauses, 0.50),
            pauseP75Ms: RobustStats.quantile(sorted: pauses, 0.75),
            pauseP90Ms: RobustStats.quantile(sorted: pauses, 0.90),
            longPauseShare: pauses.isEmpty ? .nan : Double(longPauses) / Double(pauses.count),
            deleteRate: Double(deletes) / Double(keystrokes),
            meanBurstLength: allBursts.isEmpty ? .nan
                : Double(allBursts.reduce(0, +)) / Double(allBursts.count),
            duringCall: duringCall
        )

        if ikisMs.count >= Self.minimumIntervals {
            let sorted = RobustStats.sorted(ikisMs)
            let median = RobustStats.quantile(sorted: sorted, 0.5)
            let mean = RobustStats.mean(ikisMs)
            window.ikiMedianMs = median
            window.ikiMadMs = RobustStats.mad(sorted, median: median)
            window.ikiCV = mean > 0 ? RobustStats.standardDeviation(ikisMs) / mean : nil
            window.ikiTailRatio = median > 0 ? RobustStats.quantile(sorted: sorted, 0.9) / median : nil
        }
        if preWordMs.count >= 5 { window.preWordPauseMs = RobustStats.median(preWordMs) }
        if intraWordMs.count >= Self.minimumIntervals { window.intraWordPauseMs = RobustStats.median(intraWordMs) }
        if !runs.isEmpty {
            window.correctionDepth = Double(runs.reduce(0, +)) / Double(runs.count)
            window.longCorrectionShare = Double(runs.filter { $0 >= Self.longCorrection }.count) / Double(runs.count)
        }
        let total = Double(keystrokes)
        window.metrics = KeyboardWindow.currentMetrics
        window.correctionLoad = Double(deletes + repeatedDeletes + undos) / (total + Double(repeatedDeletes))
        window.restartRate = Double(restarts) / total * 100
        window.undoRate = Double(undos) / total * 100
        if correctionPausesMs.count >= Self.minimumCorrections {
            window.correctionPauseMs = RobustStats.median(correctionPausesMs)
        }
        return window
    }
}
