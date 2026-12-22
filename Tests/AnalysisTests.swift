import Foundation
import Testing

struct AnalysisTests {
    @Test func robustStatsBasics() {
        #expect(RobustStats.median([3, 1, 2]) == 2)
        #expect(RobustStats.quantile([0, 10], 0.25) == 2.5)
        #expect(abs(RobustStats.mad([1, 2, 3, 4, 100]) - 1.4826) < 1e-9)
    }

    @Test func turningPointNeedsSustainedExceedance() {
        func bin(_ h: Double, _ m: Double) -> CurveBin { CurveBin(hours: h, mean: m, lower: m, upper: m, count: 5) }
        let bins = [bin(1.25, 1), bin(1.75, 3), bin(2.25, 1),           // single spike: ignored
                    bin(5.25, 3), bin(5.75, 3), bin(6.25, 3), bin(6.75, 3)]
        #expect(CurveBuilder.turningPoint(bins, threshold: 2) == 5.0)
    }

    @Test func turningPointBreaksOnMissingBins() {
        func bin(_ h: Double) -> CurveBin { CurveBin(hours: h, mean: 3, lower: 3, upper: 3, count: 5) }
        #expect(CurveBuilder.turningPoint([bin(2.25), bin(2.75), bin(4.25)], threshold: 2) == nil)
    }

    @Test func indexIsZeroAtBaselineMedian() {
        let group = FeatureGroup(source: .keyboard, device: .builtIn, app: .writing)
        let baseline = Baseline(
            computedAt: Date(),
            stats: [group.key: ["kb.pauseP90": FeatureStat(median: 200, mad: 20, count: 10)]],
            afterStarterGroups: [], indexMedian: 0, indexUpper: 1, weights: [:])
        let atMedian = FeatureRow(time: Date(), group: group, values: ["kb.pauseP90": 200])
        let far = FeatureRow(time: Date(), group: group, values: ["kb.pauseP90": 1000])
        #expect(DriftIndex.score(atMedian, baseline: baseline) == 0)
        #expect(DriftIndex.score(far, baseline: baseline) == DriftIndex.zCap)
    }

    @Test func baselinePrefersPostStarterWindows() {
        let now = Date()
        let starter = Starter(id: UUID(), time: now.addingTimeInterval(-10 * 3600), name: "X", amount: 10)
        let group = FeatureGroup(source: .keyboard, device: .builtIn, app: .coding)
        // 10 windows 2 h after starter around 100, 10 windows 9 h after starter around 300.
        func rows(hoursAfter: Double, base: Double) -> [FeatureRow] {
            (0..<10).map { (i: Int) -> FeatureRow in
                let time = starter.time.addingTimeInterval(hoursAfter * 3600 + Double(i) * 60)
                return FeatureRow(time: time, group: group, values: ["kb.pauseMedian": base + Double(i)])
            }
        }
        let rows: [FeatureRow] = rows(hoursAfter: 2, base: 100) + rows(hoursAfter: 9, base: 300)
        let baseline = BaselineBuilder.build(rows: rows, starters: [starter], now: now)
        let stat = baseline.stats[group.key]?["kb.pauseMedian"]
        #expect(baseline.afterStarterGroups.contains(group.key))
        #expect(stat.map { abs($0.median - 104.5) < 1e-9 } == true)
    }
}
