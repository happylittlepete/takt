import Foundation

/// "Does Takt track you?" Compares Drift with the two outside references Takt
/// has: reaction-check slow responses and your own focus check-ins (inverted).
/// If Drift does not move with them, Takt says so instead of pretending.
struct TrackingCheck: Sendable {
    enum Verdict: String, Sendable {
        case tracks
        case unclear
        case doesNotTrack
    }

    var verdict: Verdict
    /// Correlation of Drift with the references, with a 90 % interval over days.
    var correlation: Interval?
    var pairs: Int
    var days: Int
    /// Check-ins or reaction checks still needed before a verdict (0 = enough).
    var checkInsNeeded: Int
    var daysNeeded: Int

    var title: String {
        switch verdict {
        case .tracks: "Takt tracks you"
        case .unclear: "Unclear yet"
        case .doesNotTrack: "Takt does not track you"
        }
    }

    var sentence: String {
        func r(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) }
        switch verdict {
        case .tracks:
            guard let c = correlation else { return "" }
            return "When Drift is high, your reaction checks and check-ins agree (r = \(r(c.estimate)), range \(r(c.lower)) to \(r(c.upper)), \(days) days). Correlation, not cause."
        case .unclear:
            if checkInsNeeded > 0 || daysNeeded > 0 {
                var parts: [String] = []
                if checkInsNeeded > 0 { parts.append("about \(checkInsNeeded) more check-ins or reaction checks") }
                if daysNeeded > 0 { parts.append("\(daysNeeded) more days") }
                return "Needs \(parts.joined(separator: " over ")) before Takt can say whether Drift follows you."
            }
            guard let c = correlation else { return "Not enough paired data yet." }
            return "Drift and your check-ins move together only loosely so far (r = \(r(c.estimate)), range \(r(c.lower)) to \(r(c.upper))). Keep checking in."
        case .doesNotTrack:
            guard let c = correlation else { return "" }
            return "Over \(days) days, Drift did not move with your reaction checks or check-ins (r = \(r(c.estimate)), range \(r(c.lower)) to \(r(c.upper))). Typing rhythm may simply not reflect how you feel. You can switch passive capture off in Sensors & Privacy."
        }
    }
}

enum TrackingVerdict {
    static let minimumPairs = 30
    static let minimumDays = 10
    /// Correlations below this are too weak to call "tracks".
    static let meaningfulR = 0.15

    struct Pair { var drift: Double; var reference: Double; var day: Date; var time: Date }

    /// One pair per reference: the Drift point closest in time (within the pairing window).
    static func pairs(points: [IndexPoint], reactionTests: [ReactionTestResult], selfReports: [SelfReport],
                      calendar: Calendar) -> [Pair] {
        let references = WeightAdapter.standardized(reactionTests.map { ($0.time, $0.lapses.map(Double.init) ?? $0.spreadMs) })
            + WeightAdapter.standardized(selfReports.map { ($0.time, Double(5 - $0.focus)) })

        var pairs: [Pair] = []
        for (time, reference) in references {
            guard let point = points
                .filter({ abs($0.time.timeIntervalSince(time)) <= WeightAdapter.pairingWindow })
                .min(by: { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) })
            else { continue }
            pairs.append(Pair(drift: point.value, reference: reference, day: calendar.startOfDay(for: time), time: time))
        }
        return pairs
    }

    static func evaluate(points: [IndexPoint], reactionTests: [ReactionTestResult], selfReports: [SelfReport],
                         resamples: Int = 500, seed: UInt64 = 23,
                         calendar: Calendar = .current) -> TrackingCheck {
        let pairs = pairs(points: points, reactionTests: reactionTests, selfReports: selfReports, calendar: calendar)
        let byDay = Dictionary(grouping: pairs, by: \.day).values.map { Array($0) }
        let checkInsNeeded = max(0, minimumPairs - pairs.count)
        let daysNeeded = max(0, minimumDays - byDay.count)
        guard checkInsNeeded == 0, daysNeeded == 0 else {
            return TrackingCheck(verdict: .unclear, correlation: nil, pairs: pairs.count, days: byDay.count,
                                 checkInsNeeded: checkInsNeeded, daysNeeded: daysNeeded)
        }

        let interval = Bootstrap.interval(units: byDay, resamples: resamples, seed: seed) { days in
            let flat = days.flatMap { $0 }
            return RobustStats.pearson(flat.map(\.drift), flat.map(\.reference))
        }
        let verdict: TrackingCheck.Verdict
        if interval.isFinite, interval.lower > meaningfulR {
            verdict = .tracks
        } else if interval.isFinite, interval.upper < meaningfulR {
            verdict = .doesNotTrack
        } else {
            verdict = .unclear
        }
        return TrackingCheck(verdict: verdict, correlation: interval, pairs: pairs.count, days: byDay.count,
                             checkInsNeeded: 0, daysNeeded: 0)
    }
}

/// "Is the camera worth it?" Over the slots measured with the camera, compares how well
/// Drift follows you with and without it. The camera costs the most trust and energy,
/// so it has to earn its place.
struct CameraCheck: Sendable, Equatable {
    enum Verdict: Sendable { case collecting, helps, noDifference, hurts }

    var verdict: Verdict
    var pairs: Int
    var days: Int

    static let collecting = CameraCheck(verdict: .collecting, pairs: 0, days: 0)

    var sentence: String {
        switch verdict {
        case .collecting:
            "Needs \(max(1, TrackingVerdict.minimumPairs - pairs)) more check-ins or reaction checks while the camera is on, over at least \(TrackingVerdict.minimumDays) days, before Takt can say whether it adds anything."
        case .helps: "With the camera, Drift follows you more closely than without it (\(days) days)."
        case .noDifference: "So far the camera makes no clear difference (\(days) days). Switching it off costs you nothing."
        case .hurts: "With the camera, Drift follows you less closely than without it (\(days) days). Better off."
        }
    }

    static func evaluate(rows: [FeatureRow], baseline: Baseline, reactionTests: [ReactionTestResult],
                         selfReports: [SelfReport], resamples: Int = 500, seed: UInt64 = 29,
                         calendar: Calendar = .current) -> CameraCheck {
        let with = DriftIndex.points(rows: rows, baseline: baseline).filter { $0.families?[.attention] != nil }
        guard !with.isEmpty else { return .collecting }
        let slots = Set(with.map(\.time))
        let without = DriftIndex.points(rows: rows.filter { $0.group.source != .camera }, baseline: baseline)
            .filter { slots.contains($0.time) }
        func pairs(_ points: [IndexPoint]) -> [Date: TrackingVerdict.Pair] {
            Dictionary(TrackingVerdict.pairs(points: points, reactionTests: reactionTests,
                                             selfReports: selfReports, calendar: calendar)
                .map { ($0.time, $0) }, uniquingKeysWith: { a, _ in a })
        }
        let a = pairs(with), b = pairs(without)
        struct Both { var with: Double; var without: Double; var reference: Double }
        var byDay: [Date: [Both]] = [:]
        for (time, pair) in a {
            guard let other = b[time] else { continue }
            byDay[pair.day, default: []].append(Both(with: pair.drift, without: other.drift, reference: pair.reference))
        }
        let count = byDay.values.reduce(0) { $0 + $1.count }
        guard count >= TrackingVerdict.minimumPairs, byDay.count >= TrackingVerdict.minimumDays else {
            return CameraCheck(verdict: .collecting, pairs: count, days: byDay.count)
        }
        let units = byDay.keys.sorted().map { byDay[$0]! }
        let gain = Bootstrap.interval(units: units, resamples: resamples, seed: seed) { days in
            let flat = days.flatMap { $0 }
            let reference = flat.map(\.reference)
            return RobustStats.pearson(flat.map(\.with), reference) - RobustStats.pearson(flat.map(\.without), reference)
        }
        let verdict: Verdict = !gain.isFinite ? .noDifference
            : gain.lower > 0 ? .helps : gain.upper < 0 ? .hurts : .noDifference
        return CameraCheck(verdict: verdict, pairs: count, days: byDay.count)
    }
}
