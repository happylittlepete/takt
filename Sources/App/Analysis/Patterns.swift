import Foundation

enum PatternAxis: String, CaseIterable, Identifiable, Sendable {
    case hoursSinceStarter
    case clockTime

    var id: String { rawValue }
    var label: String {
        switch self {
        case .hoursSinceStarter: "Hours since starter"
        case .clockTime: "Time of day"
        }
    }
    var range: ClosedRange<Double> {
        switch self {
        case .hoursSinceStarter: 0...CurveBuilder.maxHours
        case .clockTime: 6...24
        }
    }
}

struct PatternBin: Sendable, Identifiable, Hashable {
    var x: Double          // bin center (hours since starter or clock hour)
    var mean: Double
    var lower: Double
    var upper: Double
    var days: Int
    var id: Double { x }
}

struct PatternCurve: Sendable {
    var axis: PatternAxis
    var bins: [PatternBin]
    var days: Int
    static func empty(_ axis: PatternAxis) -> PatternCurve { PatternCurve(axis: axis, bins: [], days: 0) }
}

/// What the daily fade lines up with: the starter, the clock, or neither clearly.
enum FadeAnchor: String, Sendable {
    /// The fade moves with the starter time: a steady window can be estimated.
    case starter
    /// The fade happens at about the same clock time whenever you had the starter.
    case clock
    /// Not enough days, or starter times vary too little to tell starter from clock.
    case unclear
}

struct EffectWindowEstimate: Sendable {
    /// Hours after the starter when Drift settles into the on-beat range.
    var onset: Interval?
    /// Hours after starter when it rises above the on-beat range for good.
    var end: Interval?
    var days: Int
    var anchor: FadeAnchor = .unclear

    var sentence: String {
        func h(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
        if anchor == .clock {
            return "The fade follows the time of day, not the starter. Takt shows no steady window."
        }
        guard let onset, onset.estimate.isFinite else { return "No steady window visible yet." }
        guard let end, end.estimate.isFinite else {
            return "On beat from about \(h(onset.estimate)) h, no lasting rise found."
        }
        var text = "About \(h(onset.estimate)) to \(h(end.estimate)) h"
        if end.lower.isFinite, end.upper.isFinite {
            text += ", likely ending between \(h(end.lower)) and \(h(end.upper)) h"
        }
        return text + "."
    }
}

struct WaningComparison: Sendable {
    /// Per day: measured rise minus felt waning (h). Positive = typing shows it later than you feel it.
    var differences: [Double]
    var feltMedianHours: Double?
    var measuredEndHours: Double?

    var sentence: String {
        guard let felt = feltMedianHours else { return "No “Feeling it fade” entries yet." }
        let feltText = "You feel it fade after a median of \(felt.formatted(.number.precision(.fractionLength(1)))) h."
        guard differences.count >= 3 else { return feltText + " A comparison needs at least 3 days with both values." }
        let d = RobustStats.median(differences)
        let minutes = Int((abs(d) * 60).rounded())
        if minutes <= 20 { return feltText + " The typing shows it at about the same time (± 20 min)." }
        return feltText + " The typing shows it about \(minutes) min \(d > 0 ? "later" : "earlier")."
    }
}

struct PatternFilter: Sendable, Hashable {
    enum Sleep: String, CaseIterable, Identifiable, Sendable { case any, under7, atLeast7; var id: String { rawValue } }
    enum Camera: String, CaseIterable, Identifiable, Sendable { case any, with, without; var id: String { rawValue } }

    /// Only days with this starter; nil = all.
    var starter: String?
    var weekdays: Set<Int>?
    var sleep: Sleep = .any
    var camera: Camera = .any

    func matches(_ day: DayRecord) -> Bool {
        if let starter, !day.starters.contains(where: { $0.name == starter }) { return false }
        if let weekdays, !weekdays.contains(day.weekday) { return false }
        switch sleep {
        case .any: break
        case .under7: guard let s = day.sleepHours, s < 7 else { return false }
        case .atLeast7: guard let s = day.sleepHours, s >= 7 else { return false }
        }
        switch camera {
        case .any: break
        case .with: if !day.cameraUsed { return false }
        case .without: if day.cameraUsed { return false }
        }
        return true
    }
}

/// Curves over many days. The uncertainty band comes from resampling *days*, not
/// windows: windows of one day are not independent.
enum PatternAnalysis {
    static let binHours = 0.5
    static let minimumDaysPerBin = 2
    static let effectResamples = 300

    /// Per-day mean per bin.
    static func dayBins(_ day: DayRecord, axis: PatternAxis, calendar: Calendar = .current) -> [Int: Double] {
        var values: [Int: [Double]] = [:]
        for p in day.points {
            let x: Double
            switch axis {
            case .hoursSinceStarter:
                guard let starter = day.starters.last(where: { $0.time <= p.time }) else { continue }
                x = p.time.timeIntervalSince(starter.time) / 3600
            case .clockTime:
                x = p.time.timeIntervalSince(calendar.startOfDay(for: p.time)) / 3600
            }
            guard axis.range.contains(x) else { continue }
            values[Int(x / binHours), default: []].append(p.value)
        }
        return values.mapValues { RobustStats.mean($0) }
    }

    static func curve(days: [DayRecord], axis: PatternAxis, resamples: Int = 400) -> PatternCurve {
        let perDay = days.map { dayBins($0, axis: axis) }.filter { !$0.isEmpty }
        guard !perDay.isEmpty else { return .empty(axis) }
        let allBins = Set(perDay.flatMap(\.keys)).sorted()
        let bins: [PatternBin] = allBins.compactMap { bin in
            let values = perDay.compactMap { $0[bin] }
            guard values.count >= minimumDaysPerBin else { return nil }
            let interval = Bootstrap.interval(units: values, resamples: resamples, seed: UInt64(bin + 1)) {
                RobustStats.mean($0)
            }
            return PatternBin(x: (Double(bin) + 0.5) * binHours, mean: interval.estimate,
                              lower: interval.lower.isFinite ? interval.lower : interval.estimate,
                              upper: interval.upper.isFinite ? interval.upper : interval.estimate,
                              days: values.count)
        }
        return PatternCurve(axis: axis, bins: bins, days: perDay.count)
    }

    // MARK: Effect window

    /// Onset: first time ≥ 0.5 h after starter with two consecutive bins inside the
    /// on-beat range. End: first sustained rise after the onset (`CurveBuilder.turningPoint`).
    static func onsetAndEnd(meanByBin: [Int: Double], normalUpper: Double) -> (onset: Double?, end: Double?) {
        let sorted = meanByBin.keys.sorted()
        var onset: Double?
        for (i, bin) in sorted.enumerated() where i + 1 < sorted.count {
            let x = Double(bin) * binHours
            guard x >= 0.5, sorted[i + 1] == bin + 1 else { continue }
            if meanByBin[bin]! <= normalUpper, meanByBin[bin + 1]! <= normalUpper {
                onset = x
                break
            }
        }
        let curveBins = sorted.map { bin in
            CurveBin(hours: (Double(bin) + 0.5) * binHours, mean: meanByBin[bin]!, lower: 0, upper: 0, count: 1)
        }
        let end = CurveBuilder.turningPoint(curveBins, threshold: normalUpper, after: max(1, onset ?? 1))
        return (onset, end)
    }

    static func effectWindow(days: [DayRecord], normalUpper: Double, seed: UInt64 = 11) -> EffectWindowEstimate {
        let perDay = days.filter(\.hasStarter).map { dayBins($0, axis: .hoursSinceStarter) }.filter { !$0.isEmpty }
        guard normalUpper.isFinite, perDay.count >= 3 else { return EffectWindowEstimate(onset: nil, end: nil, days: perDay.count) }

        func means(_ sample: [[Int: Double]]) -> [Int: Double] {
            var sums: [Int: (Double, Int)] = [:]
            for day in sample { for (bin, v) in day { sums[bin, default: (0, 0)].0 += v; sums[bin, default: (0, 0)].1 += 1 } }
            return sums.filter { $0.value.1 >= minimumDaysPerBin }.mapValues { $0.0 / Double($0.1) }
        }

        let point = onsetAndEnd(meanByBin: means(perDay), normalUpper: normalUpper)
        var rng = SeededGenerator(seed: seed)
        var onsets: [Double] = []
        var ends: [Double] = []
        for _ in 0..<effectResamples {
            let sample = (0..<perDay.count).map { _ in perDay[Int.random(in: 0..<perDay.count, using: &rng)] }
            let r = onsetAndEnd(meanByBin: means(sample), normalUpper: normalUpper)
            if let o = r.onset { onsets.append(o) }
            if let e = r.end { ends.append(e) }
        }
        func interval(_ estimate: Double?, _ values: [Double]) -> Interval? {
            guard let estimate else { return nil }
            guard values.count >= effectResamples / 4 else { return Interval(estimate: estimate, lower: .nan, upper: .nan) }
            let s = RobustStats.sorted(values)
            return Interval(estimate: estimate, lower: RobustStats.quantile(sorted: s, 0.1), upper: RobustStats.quantile(sorted: s, 0.9))
        }
        let anchor = fadeAnchor(days: days, normalUpper: normalUpper)
        // A fade that follows the clock is not a steady window after the starter: say so
        // instead of drawing one.
        if anchor == .clock {
            return EffectWindowEstimate(onset: nil, end: nil, days: perDay.count, anchor: .clock)
        }
        return EffectWindowEstimate(onset: interval(point.onset, onsets), end: interval(point.end, ends),
                                    days: perDay.count, anchor: anchor)
    }

    // MARK: Starter or clock?

    /// Days with a starter and a sustained rise needed before deciding.
    static let minimumAnchorDays = 5
    /// Starter times must spread at least this much (robust SD, hours) to tell starter from clock.
    static let minimumStarterSpreadHours = 0.5
    /// The fade "follows the clock" when its clock-time spread is below this share of
    /// its hours-since-starter spread (and vice versa for "follows the starter").
    static let anchorRatio = 0.6

    /// Compares, across days, how tightly the sustained rise clusters in hours since
    /// the starter versus in clock time. If you always start at 8:00, the two cannot be
    /// told apart and the answer is `.unclear`.
    static func fadeAnchor(days: [DayRecord], normalUpper: Double, calendar: Calendar = .current) -> FadeAnchor {
        guard normalUpper.isFinite else { return .unclear }
        var starterHours: [Double] = []
        var sinceStarter: [Double] = []
        var clock: [Double] = []
        for day in days {
            guard let starter = day.starterHour(calendar: calendar),
                  let rise = DaySummary.sustainedRiseHours(day: day, normalUpper: normalUpper) else { continue }
            starterHours.append(starter)
            sinceStarter.append(rise)
            clock.append(starter + rise)
        }
        guard sinceStarter.count >= minimumAnchorDays else { return .unclear }
        guard RobustStats.mad(starterHours) >= minimumStarterSpreadHours else { return .unclear }
        let spreadStarter = RobustStats.mad(sinceStarter)
        let spreadClock = RobustStats.mad(clock)
        if spreadClock < spreadStarter * anchorRatio { return .clock }
        if spreadStarter < spreadClock * anchorRatio { return .starter }
        return .unclear
    }

    /// Robust spread of starter clock times, hours. Small values mean Takt cannot yet
    /// separate the starter from the time of day.
    static func starterTimeSpread(days: [DayRecord], calendar: Calendar = .current) -> Double? {
        let hours = days.compactMap { $0.starterHour(calendar: calendar) }
        guard hours.count >= minimumAnchorDays else { return nil }
        return RobustStats.mad(hours)
    }

    // MARK: Felt vs measured

    static func waningComparison(days: [DayRecord], normalUpper: Double, measuredEnd: Double?) -> WaningComparison {
        let felt = days.compactMap(\.waningFeltHours)
        var differences: [Double] = []
        for day in days {
            guard let f = day.waningFeltHours,
                  let m = DaySummary.sustainedRiseHours(day: day, normalUpper: normalUpper) else { continue }
            differences.append(m - f)
        }
        return WaningComparison(differences: differences,
                                feltMedianHours: felt.isEmpty ? nil : RobustStats.median(felt),
                                measuredEndHours: measuredEnd)
    }
}
