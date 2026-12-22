import Foundation

/// Everything known about one calendar day, for patterns, experiments and the report.
struct DayRecord: Sendable, Identifiable, Hashable {
    var day: Date                     // start of day
    var points: [IndexPoint]
    var starters: [Starter]
    var noStarter: Bool
    var sleepHours: Double?
    var caffeineMg: Double
    var afternoonCaffeine: Bool
    /// Hours after the first starter when “Feeling it fade” was logged.
    var waningFeltHours: Double?
    var cameraUsed: Bool
    var focusMean: Double?
    var pvtLapses: Double?
    var pvtMedianMs: Double?
    var weekday: Int
    /// Mac rest window: last input the evening before to first use this morning,
    /// from overnight gaps. An upper bound on sleep, never called "sleep".
    var macRestHours: Double? = nil
    /// Mean mood from check-ins (1...5), when rated.
    var moodMean: Double? = nil

    /// Logged sleep if there is one, otherwise the Mac rest window.
    var sleepOrRestHours: Double? { sleepHours ?? macRestHours }

    var id: Date { day }
    var firstStarter: Starter? { starters.first }
    var hasStarter: Bool { !starters.isEmpty }
    var meanIndex: Double { RobustStats.mean(points.map(\.value)) }

    /// Clock hour of the first starter, e.g. 8.5 for 08:30.
    func starterHour(calendar: Calendar = .current) -> Double? {
        guard let t = firstStarter?.time else { return nil }
        let c = calendar.dateComponents([.hour, .minute], from: t)
        return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
    }
}

enum DayBuilder {
    static let afternoonHour = 14

    static func build(points: [IndexPoint], events: [LogEvent], selfReports: [SelfReport],
                      reactionTests: [ReactionTestResult], cameraWindows: [CameraWindow],
                      gaps: [Gap] = [], calendar: Calendar = .current) -> [DayRecord] {
        let restByDay = MacRest.hoursByDay(gaps: gaps, calendar: calendar)
        func day(_ d: Date) -> Date { calendar.startOfDay(for: d) }

        let pointsByDay = Dictionary(grouping: points) { day($0.time) }
        let eventsByDay = Dictionary(grouping: events) { day($0.time) }
        let reportsByDay = Dictionary(grouping: selfReports) { day($0.time) }
        let testsByDay = Dictionary(grouping: reactionTests) { day($0.time) }
        let cameraDays = Set(cameraWindows.filter { $0.coverage > 0 }.map { day($0.start) })

        let allDays = Set(pointsByDay.keys).union(eventsByDay.keys).union(reportsByDay.keys).union(testsByDay.keys)
        return allDays.sorted().map { d in
            let events = (eventsByDay[d] ?? []).sorted { $0.time < $1.time }
            let starters = events.compactMap(\.asStarter)
            let reports = reportsByDay[d] ?? []
            let tests = (testsByDay[d] ?? []).filter(\.isPVT)
            let caffeine = events.filter { $0.kind == .caffeine }
            let sleep = events.last { $0.kind == .sleep }?.quantity
            let waning = events.first { $0.kind == .waningFelt }
            let waningHours: Double? = {
                guard let waning, let first = starters.first, waning.time > first.time else { return nil }
                return waning.time.timeIntervalSince(first.time) / 3600
            }()
            return DayRecord(
                day: d,
                points: (pointsByDay[d] ?? []).sorted { $0.time < $1.time },
                starters: starters,
                noStarter: events.contains { $0.kind == .noStarter },
                sleepHours: sleep,
                caffeineMg: caffeine.reduce(0) { $0 + ($1.quantity ?? 0) } + starters.reduce(0) { $0 + $1.caffeineMg },
                afternoonCaffeine: (caffeine.map(\.time) + starters.filter { $0.caffeineMg > 0 }.map(\.time))
                    .contains { calendar.component(.hour, from: $0) >= afternoonHour },
                waningFeltHours: waningHours,
                cameraUsed: cameraDays.contains(d),
                focusMean: reports.isEmpty ? nil : RobustStats.mean(reports.map { Double($0.focus) }),
                pvtLapses: tests.isEmpty ? nil : RobustStats.mean(tests.compactMap { $0.lapses.map(Double.init) }),
                pvtMedianMs: tests.isEmpty ? nil : RobustStats.median(tests.map(\.medianMs)),
                weekday: calendar.component(.weekday, from: d),
                macRestHours: restByDay[d],
                moodMean: reports.compactMap(\.mood).isEmpty
                    ? nil : RobustStats.mean(reports.compactMap(\.mood).map(Double.init)))
        }
    }
}

// MARK: - Day type

enum DayType: String, Sendable, CaseIterable {
    case good
    case earlyWaning
    case scattered
    case typical
    case unknown

    var label: String {
        switch self {
        case .good: "Steady day"
        case .earlyWaning: "Early fade"
        case .scattered: "Drifting day"
        case .typical: "Typical day"
        case .unknown: "Not enough data"
        }
    }

    static let minimumPoints = 8

    /// Simple rules, not a diagnosis:
    /// - early fade: sustained rise above the on-beat range ≥ 1 h earlier than usual
    /// - scattered: otherwise more than half of the windows above the on-beat range
    /// - steady: at most 15 % of windows above the on-beat range
    static func classify(_ day: DayRecord, normalUpper: Double, usualEndHours: Double?) -> DayType {
        guard normalUpper.isFinite, day.points.count >= minimumPoints else { return .unknown }
        let elevated = Double(day.points.filter { $0.value > normalUpper }.count) / Double(day.points.count)
        // A clear normal stretch followed by an early, sustained rise.
        if let usual = usualEndHours, let end = DaySummary.sustainedRiseHours(day: day, normalUpper: normalUpper),
           end < usual - 1 {
            return .earlyWaning
        }
        if elevated > 0.5 { return .scattered }
        if elevated <= 0.15 { return .good }
        return .typical
    }
}

// MARK: - Today in words

enum DaySummary {
    /// "On beat until 14:40, drifting after. 2 gaps (Mac asleep, password field)."
    static func sentence(points: [IndexPoint], gaps: [Gap], normalUpper: Double, hasBaseline: Bool) -> String {
        var parts: [String] = []
        if !hasBaseline || !normalUpper.isFinite {
            parts.append(points.isEmpty
                ? "No windows yet today."
                : "Your beat is not set yet, so values are provisional.")
        } else if points.isEmpty {
            parts.append("No windows yet today.")
        } else {
            parts.append(trendSentence(points: points, normalUpper: normalUpper))
        }
        let relevant = gaps.filter { $0.end.timeIntervalSince($0.start) >= 5 * 60 }
        if !relevant.isEmpty {
            var seen: [String] = []
            for gap in relevant where !seen.contains(gap.reason.shortLabel) { seen.append(gap.reason.shortLabel) }
            let noun = relevant.count == 1 ? "gap" : "gaps"
            parts.append("\(relevant.count) \(noun) (\(seen.joined(separator: ", "))).")
        }
        return parts.joined(separator: " ")
    }

    static func trendSentence(points: [IndexPoint], normalUpper: Double) -> String {
        let sorted = points.sorted { $0.time < $1.time }
        let elevated = sorted.map { $0.value > normalUpper }
        let format = Date.FormatStyle(date: .omitted, time: .shortened)
        if !elevated.contains(true) { return "On beat all day so far." }
        if !elevated.contains(false) { return "Drifting all day so far." }
        // First sustained rise (two consecutive windows) after a normal stretch.
        for i in 1..<max(1, sorted.count - 1) where !elevated[i - 1] && elevated[i] && elevated[i + 1] {
            let since = sorted[i].time.addingTimeInterval(-DriftIndex.slotSeconds / 2)
            let back = elevated[(i + 1)...].contains(false) && elevated.last == false
            return "On beat until \(since.formatted(format)), drifting after"
                + (back ? ", back on beat at the end." : ".")
        }
        let share = Double(elevated.filter { $0 }.count) / Double(elevated.count)
        return share < 0.25 ? "Mostly on beat, drifting now and then." : "Switching between on beat and drifting."
    }

    /// Hours after the first starter at which Drift rises above the on-beat range for good (≥ 3 windows).
    static func sustainedRiseHours(day: DayRecord, normalUpper: Double) -> Double? {
        guard let starter = day.firstStarter else { return nil }
        let after = day.points.filter { $0.time.timeIntervalSince(starter.time) >= 3600 }
        var run = 0
        var start: Date?
        for p in after {
            if p.value > normalUpper {
                if run == 0 { start = p.time }
                run += 1
                if run >= 3, let start { return start.timeIntervalSince(starter.time) / 3600 }
            } else {
                run = 0
                start = nil
            }
        }
        return nil
    }
}

extension GapReason {
    /// Everyday wording for summaries.
    var shortLabel: String {
        switch self {
        case .paused: "Paused"
        case .screenLocked: "Screen locked"
        case .sleep: "Mac asleep"
        case .userSwitched: "Other user signed in"
        case .secureInput: "Password field"
        case .tapDisabled: "Capture interrupted"
        case .permissionMissing: "Permission missing"
        case .agentRestart: "Sensor restarted"
        }
    }
}

// MARK: - Mac rest window

enum MacRest {
    /// Gap reasons that mean the Mac was not in use.
    static let restReasons: Set<GapReason> = [.sleep, .screenLocked, .userSwitched]
    /// Plausible range for a night away from the Mac.
    static let plausibleHours = 3.0...16.0

    /// Per day (start of day): the longest rest gap that covers 03:00 that night and
    /// ends that morning before noon. Adjacent rest gaps (< 10 min apart) are joined.
    static func hoursByDay(gaps: [Gap], calendar: Calendar = .current) -> [Date: Double] {
        let rest = gaps.filter { restReasons.contains($0.reason) }.sorted { $0.start < $1.start }
        var merged: [(start: Date, end: Date)] = []
        for gap in rest {
            if let last = merged.last, gap.start.timeIntervalSince(last.end) < 600 {
                merged[merged.count - 1].end = max(last.end, gap.end)
            } else {
                merged.append((gap.start, gap.end))
            }
        }
        var result: [Date: Double] = [:]
        for span in merged {
            let day = calendar.startOfDay(for: span.end)
            guard let threeAM = calendar.date(byAdding: .hour, value: 3, to: day),
                  let noon = calendar.date(byAdding: .hour, value: 12, to: day),
                  span.start <= threeAM, span.end >= threeAM, span.end <= noon else { continue }
            let hours = span.end.timeIntervalSince(span.start) / 3600
            guard plausibleHours.contains(hours) else { continue }
            result[day] = max(result[day] ?? 0, hours)
        }
        return result
    }
}
