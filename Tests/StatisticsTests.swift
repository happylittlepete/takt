import Foundation
import Testing

struct StatisticsTests {
    @Test func olsRecoversCoefficients() throws {
        var rng = SeededGenerator(seed: 1)
        var x: [[Double]] = [], y: [Double] = []
        for _ in 0..<200 {
            let a = Double.random(in: 0...10, using: &rng), b = Double.random(in: -5...5, using: &rng)
            x.append([a, b])
            y.append(2 + 0.5 * a - 1.5 * b + Double.random(in: -0.1...0.1, using: &rng))
        }
        let fit = try #require(LinearModel.fit(x: x, y: y))
        #expect(abs(fit.coefficients[0] - 2) < 0.05)
        #expect(abs(fit.coefficients[1] - 0.5) < 0.01)
        #expect(abs(fit.coefficients[2] + 1.5) < 0.01)
        #expect(fit.rSquared > 0.99)
    }

    @Test func bootstrapDifferenceSeesRealShift() {
        let a = (0..<12).map { 1.0 + Double($0 % 3) * 0.1 }
        let b = (0..<12).map { 0.5 + Double($0 % 3) * 0.1 }
        let d = Bootstrap.difference(a, b)
        #expect(abs(d.estimate - 0.5) < 1e-9)
        #expect(d.excludesZero)
        let same = Bootstrap.difference(a, a)
        #expect(!same.excludesZero)
    }

    @Test func singularMatrixIsRejected() {
        #expect(LinearModel.invert([[1, 2], [2, 4]]) == nil)
    }

    @Test func pvtScoring() throws {
        let times: [Double] = Array(repeating: 250, count: 18) + [600, 700, 50]
        let r = try #require(PVTScoring.score(reactionTimesMs: times, falseStarts: 1, durationSec: 180))
        #expect(r.lapses == 2)
        #expect(r.falseStarts == 2)
        #expect(r.medianMs == 250)
        #expect(r.slowest10Ms == 650)
        #expect(r.isPVT)
    }
}

struct DayAnalysisTests {
    private let calendar = Calendar(identifier: .gregorian)

    /// Synthetic days: starter 08:00, index normal (0.5) until 6 h after starter, then 2.0.
    private func days(count: Int, endHours: Double = 6) -> [DayRecord] {
        let start = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        return (0..<count).map { d in
            let day = start.addingTimeInterval(Double(d) * 86_400)
            let starter = Starter(id: UUID(), time: day.addingTimeInterval(8 * 3600), name: "Caffeine", amount: 10)
            let points = stride(from: 0.25, through: 12, by: 0.25).map { h -> IndexPoint in
                IndexPoint(time: starter.time.addingTimeInterval(h * 3600), value: h < endHours ? 0.5 : 2.0, sources: 1)
            }
            return DayRecord(day: day, points: points, starters: [starter], noStarter: false, sleepHours: 7,
                             caffeineMg: 0, afternoonCaffeine: false,
                             waningFeltHours: endHours - 0.5, cameraUsed: false,
                             focusMean: nil, pvtLapses: nil, pvtMedianMs: nil, weekday: 2)
        }
    }

    @Test func effectWindowFindsOnsetAndEnd() throws {
        let estimate = PatternAnalysis.effectWindow(days: days(count: 6), normalUpper: 1.0)
        let end = try #require(estimate.end)
        #expect(abs(end.estimate - 6.0) < 0.01)
        #expect(estimate.onset?.estimate == 0.5)
    }

    @Test func curveOverClockTime() {
        let curve = PatternAnalysis.curve(days: days(count: 4), axis: .clockTime, resamples: 50)
        #expect(curve.days == 4)
        let at10 = curve.bins.first { abs($0.x - 10.25) < 0.01 }
        #expect(at10?.mean == 0.5)
    }

    @Test func waningComparisonIsLater() {
        let c = PatternAnalysis.waningComparison(days: days(count: 5), normalUpper: 1.0, measuredEnd: 6)
        #expect(c.differences.count == 5)
        #expect(c.sentence.contains("later"))
    }

    @Test func experimentsSplitDays() {
        var all = days(count: 16)
        for i in 0..<8 { all[i].sleepHours = 5; all[i].points = all[i].points.map { IndexPoint(time: $0.time, value: $0.value + 1, sources: 1) } }
        var setup = ExperimentSetup()
        setup.preset = .sleep
        let result = Experiments.run(setup, days: all, normalUpper: 1.0)
        #expect(result.valuesA.count == 8)
        #expect(result.sufficient)
        #expect(result.difference.excludesZero)
    }

    @Test func todaySentence() {
        let day = days(count: 1)[0]
        let s = DaySummary.sentence(points: day.points, gaps: [], normalUpper: 1.0, hasBaseline: true)
        #expect(s.hasPrefix("On beat until "))
        #expect(DayType.classify(day, normalUpper: 1.0, usualEndHours: 8) == .earlyWaning)
    }

    @Test func directedIndexIgnoresBetterThanUsual() {
        let stat = FeatureStat(median: 100, mad: 10, count: 10)
        #expect(DriftIndex.directedZ(feature: "kb.pauseP90", value: 50, stat: stat) == 0)
        #expect(DriftIndex.directedZ(feature: "pt.efficiency", value: 50, stat: stat) == DriftIndex.zCap)
        #expect(DriftIndex.directedZ(feature: "kb.ikiMedian", value: 500, stat: stat) == nil)  // tempo
    }
}
