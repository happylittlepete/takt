import Foundation

struct FeatureStat: Codable, Sendable, Hashable {
    var median: Double
    var mad: Double
    var count: Int
}

/// Your beat (baseline): your personal on-beat range, recomputed nightly.
struct Baseline: Codable, Sendable {
    static let storageID = UUID(uuidString: "00000000-0000-0000-0000-00000000BA5E")!

    var computedAt: Date
    /// group key -> feature -> stat
    var stats: [String: [String: FeatureStat]]
    /// Groups whose stats came from the 1–4 h after-starter windows (vs. all recent windows).
    var afterStarterGroups: Set<String>
    /// Drift distribution of the baseline windows themselves.
    var indexMedian: Double
    /// Upper edge of the on-beat range (90th percentile of baseline Drift values).
    var indexUpper: Double
    var weights: [String: Double]
    /// Past weight sets, newest last (nightly adaptation history).
    var weightHistory: [WeightSnapshot]? = nil
    /// `FeatureCatalog.version` it was built with; nil = before versions existed.
    var catalogVersion: Int? = nil

    /// Missing, two days old (nightly job missed), or built from features that have
    /// changed their meaning since.
    func needsRebuild(now: Date = Date()) -> Bool {
        stats.isEmpty || catalogVersion != FeatureCatalog.version || now.timeIntervalSince(computedAt) > 2 * 86_400
    }

    private enum CodingKeys: String, CodingKey {
        case computedAt, stats, indexMedian, indexUpper, weights, weightHistory, catalogVersion
        case afterStarterGroups = "postIntakeGroups"   // name in stored baselines
    }

    static let empty = Baseline(
        computedAt: .distantPast, stats: [:], afterStarterGroups: [],
        indexMedian: .nan, indexUpper: .nan, weights: [:])

    /// Groups whose on-beat range does not yet come from after-starter windows:
    /// still finding your beat.
    var learningGroups: Set<String> { Set(stats.keys).subtracting(afterStarterGroups) }

    func isLearning(_ group: FeatureGroup) -> Bool { !afterStarterGroups.contains(group.key) }

    /// Total number of baseline windows behind a feature across all groups.
    func windowCount(feature: String) -> Int {
        stats.values.reduce(0) { $0 + ($1[feature]?.count ?? 0) }
    }
}

struct WeightSnapshot: Codable, Sendable, Hashable {
    var date: Date
    var weights: [String: Double]
    var pairs: Int
    var days: Int
}

enum BaselineBuilder {
    static let lookbackDays = 14.0
    static let afterStarterRange = 1.0...4.0
    static let minimumWindows = 8

    /// `routineStart`: after a change of routine, only after-starter windows
    /// from the new routine count. Until there are enough, the group is "finding
    /// its beat" again.
    static func build(rows: [FeatureRow], starters: [Starter], now: Date = Date(),
                      weights: [String: Double] = [:], weightHistory: [WeightSnapshot]? = nil,
                      routineStart: Date? = nil) -> Baseline {
        let cutoff = now.addingTimeInterval(-lookbackDays * 86_400)
        let sortedStarters = starters.sorted { $0.time < $1.time }
        let recent = rows.filter { $0.time >= cutoff && $0.time <= now }

        var stats: [String: [String: FeatureStat]] = [:]
        var afterStarterGroups: Set<String> = []
        var baselineRows: [FeatureRow] = []

        for (groupKey, groupRows) in Dictionary(grouping: recent, by: { $0.group.key }) {
            let afterStarter = groupRows.filter { row in
                if let routineStart, row.time < routineStart { return false }
                guard let h = StarterTiming.hoursSinceStarter(at: row.time, starters: sortedStarters) else { return false }
                return afterStarterRange.contains(h)
            }
            // Prefer the hours after a starter; fall back to everything recent while data is sparse.
            let chosen = afterStarter.count >= minimumWindows ? afterStarter : groupRows
            if chosen.count >= minimumWindows, afterStarter.count >= minimumWindows {
                afterStarterGroups.insert(groupKey)
            }
            baselineRows += chosen

            var featureValues: [String: [Double]] = [:]
            for row in chosen {
                for (feature, value) in row.values { featureValues[feature, default: []].append(value) }
            }
            var groupStats: [String: FeatureStat] = [:]
            for (feature, values) in featureValues where values.count >= minimumWindows {
                let median = RobustStats.median(values)
                let spread = RobustStats.spread(values, median: median)
                guard spread.isFinite, spread > 0 else { continue }
                groupStats[feature] = FeatureStat(median: median, mad: spread, count: values.count)
            }
            if !groupStats.isEmpty { stats[groupKey] = groupStats }
        }

        var baseline = Baseline(
            computedAt: now, stats: stats, afterStarterGroups: afterStarterGroups,
            indexMedian: .nan, indexUpper: .nan, weights: weights, weightHistory: weightHistory,
            catalogVersion: FeatureCatalog.version)

        // The same points the curve shows. Single rows scatter more, which would put the
        // edge of the on-beat range too high.
        let indices = DriftIndex.points(rows: baselineRows, baseline: baseline).map(\.value)
        if !indices.isEmpty {
            let sorted = RobustStats.sorted(indices)
            baseline.indexMedian = RobustStats.quantile(sorted: sorted, 0.5)
            baseline.indexUpper = RobustStats.quantile(sorted: sorted, 0.9)
        }
        return baseline
    }
}
