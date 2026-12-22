import Foundation
import Testing

/// The estimators must recover the ground truth a synthetic person was built with,
/// and must refuse to draw a steady window when the fade follows the clock.
struct SimulatorRecoveryTests {
    private let calendar = Calendar(identifier: .gregorian)
    private let normalUpper = 1.0
    private let end = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 18))!

    private func person(_ configure: (inout SimulatedPerson) -> Void = { _ in }) -> SimulatedPerson {
        var p = SimulatedPerson()
        p.days = 21
        p.end = end
        configure(&p)
        return p
    }

    @Test func recoversSteadyWindowEnd() throws {
        let truth = person()
        let days = Simulator.indexDays(truth, calendar: calendar)
        let estimate = PatternAnalysis.effectWindow(days: days, normalUpper: normalUpper)
        let endHours = try #require(estimate.end?.estimate)
        // Bins are 0.5 h wide and the fade ramps over 0.5 h: allow 0.75 h.
        #expect(abs(endHours - truth.steadyEndHours) <= 0.75)
        let onset = try #require(estimate.onset?.estimate)
        #expect(onset <= truth.steadyOnsetHours + 0.5)
    }

    @Test func fadeFollowsTheStarter() {
        let days = Simulator.indexDays(person(), calendar: calendar)
        #expect(PatternAnalysis.fadeAnchor(days: days, normalUpper: normalUpper, calendar: calendar) == .starter)
    }

    @Test func clockOnlyFadeReportsNoWindow() {
        let days = Simulator.indexDays(person { $0.timeOfDayOnly = true; $0.starterJitterHours = 1.0 }, calendar: calendar)
        #expect(PatternAnalysis.fadeAnchor(days: days, normalUpper: normalUpper, calendar: calendar) == .clock)
        let estimate = PatternAnalysis.effectWindow(days: days, normalUpper: normalUpper)
        #expect(estimate.end == nil)
        #expect(estimate.anchor == .clock)
    }

    @Test func fixedStarterTimeCannotSeparateStarterFromClock() {
        let days = Simulator.indexDays(person { $0.starterJitterHours = 0 }, calendar: calendar)
        #expect(PatternAnalysis.fadeAnchor(days: days, normalUpper: normalUpper, calendar: calendar) == .unclear)
    }

    @Test func datasetFeedsTheFullPipeline() {
        let p = person { $0.days = 14 }
        let data = Simulator.dataset(p, calendar: calendar)
        #expect(!data.keyboard.isEmpty)
        #expect(data.events.contains { $0.kind == .starter })
        let rows = FeatureExtractor.rows(keyboard: data.keyboard, pointer: data.pointer, camera: [],
                                         context: data.context)
        let starters = data.events.compactMap(\.asStarter)
        let baseline = BaselineBuilder.build(rows: rows, starters: starters, now: end.addingTimeInterval(86_400))
        #expect(!baseline.afterStarterGroups.isEmpty)
        let points = DriftIndex.points(rows: rows, baseline: baseline)
        #expect(points.count > 100)
    }

    @Test func trackingCheckFindsASimulatedPersonWhoseCheckInsFollowDrift() {
        let p = person { $0.days = 28 }
        let data = Simulator.dataset(p, calendar: calendar)
        let rows = FeatureExtractor.rows(keyboard: data.keyboard, pointer: data.pointer, camera: [],
                                         context: data.context)
        let baseline = BaselineBuilder.build(rows: rows, starters: data.events.compactMap(\.asStarter),
                                             now: end.addingTimeInterval(86_400))
        let points = DriftIndex.points(rows: rows, baseline: baseline)
        let check = TrackingVerdict.evaluate(points: points, reactionTests: data.reactionTests,
                                             selfReports: data.selfReports, calendar: calendar)
        #expect(check.verdict == .tracks)
    }

    @Test func trackingCheckWaitsForEnoughCheckIns() {
        let days = Simulator.indexDays(person(), calendar: calendar)
        let points = days.flatMap(\.points)
        let reports = days.prefix(3).map {
            SelfReport(id: UUID(), time: $0.day.addingTimeInterval(11 * 3600), focus: 3, note: nil)
        }
        let check = TrackingVerdict.evaluate(points: points, reactionTests: [], selfReports: reports, calendar: calendar)
        #expect(check.verdict == .unclear)
        #expect(check.checkInsNeeded > 0)
    }

    @Test func simulationIsDeterministic() {
        let a = Simulator.indexDays(person(), calendar: calendar)
        let b = Simulator.indexDays(person(), calendar: calendar)
        #expect(a.flatMap(\.points).map(\.value) == b.flatMap(\.points).map(\.value))
    }
}
