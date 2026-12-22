import Foundation

enum SignalStatus: Sendable, Hashable {
    case noBaseline
    case learning(windows: Int)
    case ready(windows: Int)

    var label: String {
        switch self {
        case .noBaseline: "No beat yet"
        case .learning(let n): "Finding your beat (\(n) windows, none after a starter yet)"
        case .ready(let n): "Your beat (\(n) windows)"
        }
    }
}

struct SignalDay: Sendable, Identifiable, Hashable {
    var day: Date
    /// Median signed robust z of the day (positive = higher than usual).
    var z: Double
    /// Median raw value of the day.
    var value: Double
    var windows: Int
    var id: Date { day }
}

struct SignalSeries: Sendable, Identifiable {
    var info: FeatureInfo
    var status: SignalStatus
    var days: [SignalDay]
    var weight: Double
    var id: String { info.key }

    /// Last 7 days vs. the days before, in z units, oriented so positive = more drifting.
    var recentShift: Double? {
        guard days.count >= 10 else { return nil }
        let recent = days.suffix(7).map(\.z)
        let before = days.dropLast(7).map(\.z)
        let shift = RobustStats.median(recent) - RobustStats.median(before)
        switch info.direction {
        case .higherIsWorse, .either: return shift
        case .lowerIsWorse: return -shift
        }
    }
}

enum SignalBuilder {
    static func build(rows: [FeatureRow], baseline: Baseline, calendar: Calendar = .current) -> [SignalSeries] {
        var perFeature: [String: [Date: (z: [Double], v: [Double])]] = [:]
        for row in rows {
            let stats = baseline.stats[row.group.key]
            let day = calendar.startOfDay(for: row.time)
            for (feature, value) in row.values {
                let z = stats?[feature].map { RobustStats.robustZ(value, median: $0.median, mad: $0.mad) } ?? .nan
                perFeature[feature, default: [:]][day, default: ([], [])].z.append(z)
                perFeature[feature, default: [:]][day, default: ([], [])].v.append(value)
            }
        }

        return FeatureCatalog.all.compactMap { info in
            guard let byDay = perFeature[info.key] else { return nil }
            let days = byDay.keys.sorted().map { d -> SignalDay in
                let entry = byDay[d]!
                let zs = entry.z.filter(\.isFinite)
                return SignalDay(day: d, z: zs.isEmpty ? .nan : RobustStats.median(zs),
                                 value: RobustStats.median(entry.v), windows: entry.v.count)
            }
            return SignalSeries(info: info, status: status(info.key, baseline: baseline),
                                days: days, weight: baseline.weights[info.key] ?? 1)
        }
    }

    static func status(_ feature: String, baseline: Baseline) -> SignalStatus {
        let groups = baseline.stats.filter { $0.value[feature] != nil }
        guard !groups.isEmpty else { return .noBaseline }
        let windows = groups.values.reduce(0) { $0 + ($1[feature]?.count ?? 0) }
        let anyPostStarter = groups.keys.contains { baseline.afterStarterGroups.contains($0) }
        return anyPostStarter ? .ready(windows: windows) : .learning(windows: windows)
    }

    /// Signed z of each row for one feature (for the explanation model).
    static func observations(feature: String, rows: [FeatureRow], baseline: Baseline) -> [ExplanationModel.Observation] {
        rows.compactMap { row in
            guard let value = row.values[feature], let stat = baseline.stats[row.group.key]?[feature] else { return nil }
            return .init(time: row.time, value: RobustStats.robustZ(value, median: stat.median, mad: stat.mad))
        }
    }
}
