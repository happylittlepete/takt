import Foundation

struct IndexPoint: Identifiable, Sendable, Codable, Hashable {
    var time: Date
    var value: Double
    var sources: Int
    /// Score per family, to show what Drift is made of at that moment.
    var families: [FeatureFamily: Double]? = nil
    var id: Date { time }
}

/// Drift = mean over feature families of the *directed* robust deviations from your
/// beat (baseline): only deviations in the "drifting" direction count (a steadier
/// rhythm than usual does not raise Drift). Tempo and covariate features are not part
/// of it. Equal weights at first; `WeightAdapter` adjusts them later, and a family is
/// as heavy as its features are on average.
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
        var tally = Tally()
        tally.add(row, baseline: baseline)
        return tally.score
    }

    /// One point per window slot, from all sources and groups present in that slot.
    static func points(rows: [FeatureRow], baseline: Baseline) -> [IndexPoint] {
        var slots: [Int: Tally] = [:]
        for row in rows {
            let slot = Int((row.time.timeIntervalSince1970 / slotSeconds).rounded(.down))
            slots[slot, default: Tally()].add(row, baseline: baseline)
        }
        return slots.keys.sorted().compactMap { slot in
            guard let tally = slots[slot], let value = tally.score else { return nil }
            return IndexPoint(
                time: Date(timeIntervalSince1970: (Double(slot) + 0.5) * slotSeconds),
                value: value, sources: tally.rows, families: tally.families.compactMapValues(\.score))
        }
    }

    private struct Tally {
        struct Family {
            var weighted = 0.0        // Σ evidence × weight × z
            var total = 0.0           // Σ evidence × weight
            var count = 0.0           // Σ evidence, to turn `total` into a mean weight
            var score: Double? { total > 0 ? weighted / total : nil }
            var weight: Double { count > 0 ? total / count : 0 }
        }

        var families: [FeatureFamily: Family] = [:]
        var rows = 0

        mutating func add(_ row: FeatureRow, baseline: Baseline) {
            guard let stats = baseline.stats[row.group.key] else { return }
            var used = false
            for (feature, value) in row.values {
                guard let family = FeatureCatalog.family(feature), let stat = stats[feature],
                      let z = directedZ(feature: feature, value: value, stat: stat) else { continue }
                let weight = baseline.weights[feature] ?? 1
                families[family, default: Family()].weighted += row.evidence * weight * z
                families[family, default: Family()].total += row.evidence * weight
                families[family, default: Family()].count += row.evidence
                used = true
            }
            if used { rows += 1 }
        }

        var score: Double? {
            var weighted = 0.0, total = 0.0
            for family in families.values {
                guard let score = family.score else { continue }
                weighted += family.weight * score
                total += family.weight
            }
            return total > 0 ? weighted / total : nil
        }
    }
}
