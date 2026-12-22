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

    static func evaluate(points: [IndexPoint], reactionTests: [ReactionTestResult], selfReports: [SelfReport],
                         resamples: Int = 500, seed: UInt64 = 23,
                         calendar: Calendar = .current) -> TrackingCheck {
        let references = WeightAdapter.standardized(reactionTests.map { ($0.time, $0.lapses.map(Double.init) ?? $0.spreadMs) })
            + WeightAdapter.standardized(selfReports.map { ($0.time, Double(5 - $0.focus)) })

        // One pair per reference: the Drift point closest in time (within the pairing window).
        struct Pair { var drift: Double; var reference: Double; var day: Date }
        var pairs: [Pair] = []
        for (time, reference) in references {
            guard let point = points
                .filter({ abs($0.time.timeIntervalSince(time)) <= WeightAdapter.pairingWindow })
                .min(by: { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) })
            else { continue }
            pairs.append(Pair(drift: point.value, reference: reference, day: calendar.startOfDay(for: time)))
        }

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
