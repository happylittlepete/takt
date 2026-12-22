import Foundation

struct IndexPoint: Identifiable, Sendable, Codable, Hashable {
    var time: Date
    var value: Double
    var sources: Int
    var id: Date { time }
}

/// Drift = weighted mean of *directed* robust deviations from your beat
/// (baseline): only deviations in the "drifting" direction count (a steadier
/// rhythm than usual does not raise Drift). Tempo and covariate features are
/// not part of it. Equal weights at first; `WeightAdapter` adjusts them later.
enum DriftIndex {
    static let zCap = 5.0
    static let slotSeconds = Config.windowLength

    /// Deviation of one value in the "drifting" direction, capped. Nil if the feature
    /// is not part of Drift.
    static func directedZ(feature: String, value: Double, stat: FeatureStat) -> Double? {
        let info = FeatureCatalog.info(feature)
        guard (info?.role ?? .index) == .index else { return nil }
        let z = RobustStats.robustZ(value, median: stat.median, mad: stat.mad)
        let directed: Double
        switch info?.direction ?? .either {
        case .higherIsWorse: directed = max(z, 0)
        case .lowerIsWorse: directed = max(-z, 0)
        case .either: directed = abs(z)
        }
        return min(directed, zCap)
    }

    static func score(_ row: FeatureRow, baseline: Baseline) -> Double? {
        guard let groupStats = baseline.stats[row.group.key] else { return nil }
        var weightedSum = 0.0
        var weightSum = 0.0
        for (feature, value) in row.values {
            guard let stat = groupStats[feature],
                  let z = directedZ(feature: feature, value: value, stat: stat) else { continue }
            let weight = baseline.weights[feature] ?? 1
            weightedSum += weight * z
            weightSum += weight
        }
        return weightSum > 0 ? weightedSum / weightSum : nil
    }

    /// One point per window slot, averaging all sources/groups present in that slot.
    static func points(rows: [FeatureRow], baseline: Baseline) -> [IndexPoint] {
        var slots: [Int: [Double]] = [:]
        for row in rows {
            guard let value = score(row, baseline: baseline) else { continue }
            let slot = Int((row.time.timeIntervalSince1970 / slotSeconds).rounded(.down))
            slots[slot, default: []].append(value)
        }
        return slots.keys.sorted().map { slot in
            let values = slots[slot]!
            return IndexPoint(
                time: Date(timeIntervalSince1970: (Double(slot) + 0.5) * slotSeconds),
                value: values.reduce(0, +) / Double(values.count),
                sources: values.count)
        }
    }
}
