import Foundation

/// Compare two groups of days on one outcome.
enum ExperimentOutcome: String, CaseIterable, Identifiable, Sendable {
    case index
    case elevatedShare
    case focus
    case mood
    case pvtLapses

    var id: String { rawValue }
    var label: String {
        switch self {
        case .index: "Drift (daily mean)"
        case .elevatedShare: "Share of drifting windows"
        case .focus: "Focus (check-ins)"
        case .mood: "Mood (check-ins)"
        case .pvtLapses: "Slow responses (reaction check)"
        }
    }
    /// For the wording: does a higher value mean more drifting?
    var higherIsWorse: Bool { self != .focus && self != .mood }

    func value(_ day: DayRecord, normalUpper: Double) -> Double? {
        switch self {
        case .index:
            return day.points.count >= DayType.minimumPoints ? day.meanIndex : nil
        case .elevatedShare:
            guard day.points.count >= DayType.minimumPoints, normalUpper.isFinite else { return nil }
            return Double(day.points.filter { $0.value > normalUpper }.count) / Double(day.points.count)
        case .focus:
            return day.focusMean
        case .mood:
            return day.moodMean
        case .pvtLapses:
            return day.pvtLapses.flatMap { $0.isFinite ? $0 : nil }
        }
    }
}

enum ExperimentPreset: String, CaseIterable, Identifiable, Sendable {
    case routines
    case starterTime
    case sleep
    case afternoonCaffeine
    case starter
    case weekend
    case camera
    case dateRanges

    var id: String { rawValue }
    var label: String {
        switch self {
        case .routines: "Previous vs. current routine"
        case .starterTime: "Early vs. late starter"
        case .sleep: "Short nights (< 6 h) vs. the rest"
        case .afternoonCaffeine: "Afternoon coffee vs. none"
        case .starter: "Starter vs. no starter"
        case .weekend: "Weekdays vs. weekend"
        case .camera: "With vs. without camera"
        case .dateRanges: "Two date ranges"
        }
    }
}

struct ExperimentSetup: Sendable, Hashable {
    var preset: ExperimentPreset = .starterTime
    var outcome: ExperimentOutcome = .index
    /// Starter before this clock hour = "early" (e.g. 8.5 = 08:30).
    var starterSplitHour: Double = 8.75
    var rangeA: ClosedRange<Date> = Date().addingTimeInterval(-28 * 86_400)...Date().addingTimeInterval(-14 * 86_400)
    var rangeB: ClosedRange<Date> = Date().addingTimeInterval(-14 * 86_400)...Date()
    /// Filled by the view from the logged starters (see `RoutineBuilder`).
    var routines: [Routine] = []

    private var lastTwoRoutines: (Routine, Routine)? {
        guard routines.count >= 2 else { return nil }
        return (routines[routines.count - 2], routines[routines.count - 1])
    }

    func labels() -> (String, String) {
        switch preset {
        case .routines:
            guard let pair = lastTwoRoutines else { return ("Previous routine", "Current routine") }
            return (pair.0.label, pair.1.label)
        case .starterTime:
            let h = Int(starterSplitHour), m = Int((starterSplitHour - Double(h)) * 60)
            let t = String(format: "%d:%02d", h, m)
            return ("Starter before \(t)", "Starter at \(t) or later")
        case .sleep: return ("Sleep under 6 h", "Sleep 6 h or more")
        case .afternoonCaffeine: return ("Coffee after 14:00", "No coffee after 14:00")
        case .starter: return ("With starter", "Without starter")
        case .weekend: return ("Weekdays", "Weekend")
        case .camera: return ("With camera", "Without camera")
        case .dateRanges: return ("Range A", "Range B")
        }
    }

    /// true = group A, false = group B, nil = day not part of the comparison.
    func assign(_ day: DayRecord) -> Bool? {
        switch preset {
        case .routines:
            guard day.hasStarter, let pair = lastTwoRoutines else { return nil }
            if pair.0.contains(day.day) { return true }
            if pair.1.contains(day.day) { return false }
            return nil
        case .starterTime:
            guard let h = day.starterHour() else { return nil }
            return h < starterSplitHour
        case .sleep:
            guard let s = day.sleepHours else { return nil }
            return s < 6
        case .afternoonCaffeine:
            return day.afternoonCaffeine
        case .starter:
            if day.hasStarter { return true }
            return day.noStarter ? false : nil
        case .weekend:
            return !(day.weekday == 1 || day.weekday == 7)
        case .camera:
            return day.cameraUsed
        case .dateRanges:
            if rangeA.contains(day.day) { return true }
            if rangeB.contains(day.day) { return false }
            return nil
        }
    }
}

struct ExperimentResult: Sendable {
    var labelA: String
    var labelB: String
    var valuesA: [Double]
    var valuesB: [Double]
    var difference: Interval

    static let minimumDaysPerGroup = 7

    var sufficient: Bool { valuesA.count >= Self.minimumDaysPerGroup && valuesB.count >= Self.minimumDaysPerGroup }
    var meanA: Double { RobustStats.mean(valuesA) }
    var meanB: Double { RobustStats.mean(valuesB) }

    func sentence(outcome: ExperimentOutcome) -> String {
        guard !valuesA.isEmpty, !valuesB.isEmpty else { return "At least one group has no days yet." }
        var text: String
        if difference.isFinite, difference.excludesZero {
            let higher = difference.estimate > 0 ? labelA : labelB
            text = "“\(higher)” is higher (difference \(fmt(difference.estimate)), range \(fmt(difference.lower)) to \(fmt(difference.upper)))."
        } else if difference.isFinite {
            text = "No clear difference: the range \(fmt(difference.lower)) to \(fmt(difference.upper)) includes 0."
        } else {
            text = "Not enough days for a range."
        }
        if !sufficient {
            text += " Not reliable before about \(Self.minimumDaysPerGroup) days per group (now \(valuesA.count) and \(valuesB.count))."
        }
        return text
    }

    private func fmt(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) }
}

enum Experiments {
    static func run(_ setup: ExperimentSetup, days: [DayRecord], normalUpper: Double) -> ExperimentResult {
        var a: [Double] = [], b: [Double] = []
        for day in days {
            guard let group = setup.assign(day), let v = setup.outcome.value(day, normalUpper: normalUpper), v.isFinite else { continue }
            if group { a.append(v) } else { b.append(v) }
        }
        let (la, lb) = setup.labels()
        return ExperimentResult(labelA: la, labelB: lb, valuesA: a, valuesB: b,
                                difference: Bootstrap.difference(a, b))
    }
}

// MARK: - Explanation model

/// Linear model per feature: how much each factor goes along with the deviation,
/// all other factors held fixed. Association, not cause.
enum ExplanationFactor: String, CaseIterable, Sendable, Identifiable {
    case hoursSinceStarter, clockHour, minutesSinceBreak, sleepHours, caffeine

    var id: String { rawValue }
    var label: String {
        switch self {
        case .hoursSinceStarter: "Hours since starter"
        case .clockHour: "Time of day"
        case .minutesSinceBreak: "Work time since break"
        case .sleepHours: "Sleep (or Mac rest window)"
        case .caffeine: "Caffeine"
        }
    }
    var unit: String {
        switch self {
        case .hoursSinceStarter: "per hour"
        case .clockHour: "per hour later"
        case .minutesSinceBreak: "per 30 min"
        case .sleepHours: "per extra hour of sleep"
        case .caffeine: "per 100 mg"
        }
    }
}

struct ExplanationTerm: Sendable, Identifiable {
    var factor: ExplanationFactor
    var effect: Interval
    var id: String { factor.rawValue }
}

struct ExplanationFit: Sendable {
    var target: String          // "index" (Drift) or feature key
    var terms: [ExplanationTerm]
    var n: Int
    var rSquared: Double
}

enum ExplanationModel {
    static let minimumRows = 40
    static let z90 = 1.645

    struct Observation: Sendable {
        var time: Date
        var value: Double
    }

    /// - Parameters:
    ///   - observations: Drift points, or signed robust z of one feature.
    ///   - context: context windows, for minutes since break.
    static func fit(target: String, observations: [Observation], days: [DayRecord],
                    context: [ContextWindow], calendar: Calendar = .current) -> ExplanationFit? {
        let dayByStart = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        let sortedContext = context.sorted { $0.start < $1.start }

        var x: [[Double]] = []
        var y: [Double] = []
        for obs in observations {
            guard let day = dayByStart[calendar.startOfDay(for: obs.time)],
                  let starter = day.starters.last(where: { $0.time <= obs.time }) else { continue }
            let hours = obs.time.timeIntervalSince(starter.time) / 3600
            guard hours <= 16 else { continue }
            let clock = obs.time.timeIntervalSince(day.day) / 3600
            let work = nearestContext(obs.time, sortedContext)?.minutesSinceBreak ?? .nan
            let sleep = day.sleepOrRestHours ?? .nan
            let caffeine = day.caffeineMg / 100
            let row = [hours, clock, work / 30, sleep, caffeine]
            guard row.allSatisfy(\.isFinite) else { continue }
            x.append(row)
            y.append(obs.value)
        }
        guard y.count >= minimumRows, let fit = LinearModel.fit(x: x, y: y) else { return nil }
        let terms = ExplanationFactor.allCases.enumerated().map { i, factor in
            let b = fit.coefficients[i + 1], se = fit.standardErrors[i + 1]
            return ExplanationTerm(factor: factor, effect: Interval(estimate: b, lower: b - z90 * se, upper: b + z90 * se))
        }
        return ExplanationFit(target: target, terms: terms, n: fit.n, rSquared: fit.rSquared)
    }

    private static func nearestContext(_ time: Date, _ windows: [ContextWindow]) -> ContextWindow? {
        windows.last { $0.start <= time && time <= $0.start.addingTimeInterval($0.duration + 60) }
    }
}
