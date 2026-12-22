import Foundation

/// "Your week in three sentences": sent on Sunday evening instead of a live curve.
enum WeeklyReview {
    /// Three plain sentences about the last 7 days, compared with the 7 before.
    static func text(days: [DayRecord], normalUpper: Double, tracking: TrackingCheck,
                     now: Date = Date(), calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today)!
        let previousStart = calendar.date(byAdding: .day, value: -13, to: today)!
        let thisWeek = days.filter { $0.day >= weekStart && $0.day <= today && !$0.points.isEmpty }
        let lastWeek = days.filter { $0.day >= previousStart && $0.day < weekStart && !$0.points.isEmpty }

        // 1. Coverage.
        let started = thisWeek.filter(\.hasStarter).count
        let first = "Takt measured \(thisWeek.count) of 7 days, \(started) with a starter."

        // 2. Typical fade, against the week before.
        func medianFade(_ week: [DayRecord]) -> Double? {
            let fades = week.compactMap { DaySummary.sustainedRiseHours(day: $0, normalUpper: normalUpper) }
            return fades.count >= 2 ? RobustStats.median(fades) : nil
        }
        func h(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
        let second: String
        if !normalUpper.isFinite {
            second = "Your beat is not set yet."
        } else if let fade = medianFade(thisWeek) {
            if let before = medianFade(lastWeek) {
                let delta = Int(((fade - before) * 60).rounded())
                let change = abs(delta) <= 20 ? "about the same as the week before"
                    : "\(abs(delta)) min \(delta > 0 ? "later" : "earlier") than the week before"
                second = "Drift usually rose about \(h(fade)) h after the starter, \(change)."
            } else {
                second = "Drift usually rose about \(h(fade)) h after the starter."
            }
        } else {
            second = "No lasting drift after a starter this week."
        }

        // 3. Day types, or the tracking verdict while there is too little to count.
        let usual = medianFade(days)
        let types = thisWeek.map { DayType.classify($0, normalUpper: normalUpper, usualEndHours: usual) }
            .filter { $0 != .unknown }
        let third: String
        if types.isEmpty {
            third = tracking.verdict == .unclear ? "Too few windows to describe the days yet." : "\(tracking.title)."
        } else {
            let order: [DayType] = [.good, .typical, .earlyWaning, .scattered]
            let counts = order.compactMap { type -> String? in
                let n = types.filter { $0 == type }.count
                return n == 0 ? nil : "\(n) × \(type.label.lowercased())"
            }
            let joined = counts.joined(separator: ", ")
            third = joined.prefix(1).uppercased() + String(joined.dropFirst()) + "."
        }
        return [first, second, third].joined(separator: " ")
    }
}
