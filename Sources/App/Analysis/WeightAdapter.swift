import Foundation

/// Adjusts feature weights by how well each feature's deviation tracks external
/// references: PVT / reaction-test spread and (inverted) self-reported focus.
/// Only adapts once there is enough evidence: at least 60 pairs from 10 days per feature.
enum WeightAdapter {
    static let minimumPairs = 60
    static let minimumDays = 10
    static let pairingWindow: TimeInterval = 45 * 60
    static let weightRange = 0.25...3.0
    static let historyLength = 60

    struct Result: Sendable {
        var weights: [String: Double]
        var snapshot: WeightSnapshot?
    }

    static func adapt(rows: [FeatureRow], baseline: Baseline,
                      reactionTests: [ReactionTestResult], selfReports: [SelfReport],
                      now: Date = Date()) -> Result {
        // PVT: lapses are the best-established measure; short tests fall back to spread.
        let references = standardized(reactionTests.map { ($0.time, $0.lapses.map(Double.init) ?? $0.spreadMs) })
            + standardized(selfReports.map { ($0.time, Double(5 - $0.focus)) })
        guard !references.isEmpty else { return Result(weights: baseline.weights, snapshot: nil) }

        var pairs: [String: (x: [Double], y: [Double], days: Set<Int>)] = [:]
        for row in rows {
            guard let groupStats = baseline.stats[row.group.key],
                  let reference = nearest(to: row.time, in: references) else { continue }
            let day = Int(row.time.timeIntervalSince1970 / 86_400)
            for (feature, value) in row.values {
                guard let stat = groupStats[feature],
                      let z = DriftIndex.directedZ(feature: feature, value: value, stat: stat) else { continue }
                pairs[feature, default: ([], [], [])].x.append(z)
                pairs[feature, default: ([], [], [])].y.append(reference)
                pairs[feature, default: ([], [], [])].days.insert(day)
            }
        }

        var weights = baseline.weights
        var usedPairs = 0
        var usedDays: Set<Int> = []
        for (feature, pair) in pairs where pair.x.count >= minimumPairs && pair.days.count >= minimumDays {
            let r = RobustStats.pearson(pair.x, pair.y)
            guard r.isFinite else { continue }
            // r = 0 keeps weight 1; positive correlation up-weights, negative down-weights.
            let weight = r >= 0 ? 1 + 2 * r : 1 + r * 0.75
            weights[feature] = min(max(weight, weightRange.lowerBound), weightRange.upperBound)
            usedPairs += pair.x.count
            usedDays.formUnion(pair.days)
        }
        guard usedPairs > 0 else { return Result(weights: baseline.weights, snapshot: nil) }
        return Result(weights: weights,
                      snapshot: WeightSnapshot(date: now, weights: weights, pairs: usedPairs, days: usedDays.count))
    }

    static func appendHistory(_ history: [WeightSnapshot]?, _ snapshot: WeightSnapshot?) -> [WeightSnapshot]? {
        guard let snapshot else { return history }
        return Array(((history ?? []) + [snapshot]).suffix(historyLength))
    }

    static func standardized(_ series: [(Date, Double)]) -> [(Date, Double)] {
        let values = series.map(\.1)
        guard values.count >= 3 else { return [] }
        let median = RobustStats.median(values)
        let mad = RobustStats.mad(values, median: median)
        guard mad > 0 else { return [] }
        return series.map { ($0.0, RobustStats.robustZ($0.1, median: median, mad: mad)) }
    }

    static func nearest(to time: Date, in references: [(Date, Double)]) -> Double? {
        references
            .filter { abs($0.0.timeIntervalSince(time)) <= pairingWindow }
            .min { abs($0.0.timeIntervalSince(time)) < abs($1.0.timeIntervalSince(time)) }?
            .1
    }
}
