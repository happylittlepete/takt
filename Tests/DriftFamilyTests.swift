import Foundation
import Testing

struct DriftFamilyTests {
    private let group = FeatureGroup(source: .keyboard, device: .builtIn, app: .writing)
    private let pointer = FeatureGroup(source: .pointer, device: .builtIn, app: .writing)
    private let time = Date(timeIntervalSince1970: 1_790_000_100)

    private func baseline(_ features: [String], group: FeatureGroup) -> [String: [String: FeatureStat]] {
        [group.key: Dictionary(uniqueKeysWithValues: features.map { ($0, FeatureStat(median: 0, mad: 1, count: 50)) })]
    }

    private func make(_ stats: [String: [String: FeatureStat]]) -> Baseline {
        var b = Baseline.empty
        b.stats = stats
        return b
    }

    @Test func everyIndexFeatureBelongsToAFamily() {
        for info in FeatureCatalog.all {
            #expect((FeatureCatalog.family(info.key) != nil) == (info.role == .index), "\(info.key)")
        }
    }

    @Test func correctionsWeighAsMuchAsFiveRhythmFeatures() throws {
        let rhythm = ["kb.ikiCV", "kb.ikiTail", "kb.ikiMAD", "kb.preWordPause", "kb.holdSpread"]
        let b = make(baseline(rhythm + ["kb.correctionLoad"], group: group))
        var values = Dictionary(uniqueKeysWithValues: rhythm.map { ($0, 0.0) })
        values["kb.correctionLoad"] = 4
        let row = FeatureRow(time: time, group: group, values: values)
        #expect(abs(try #require(DriftIndex.score(row, baseline: b)) - 2) < 1e-9)
    }

    @Test func touchpadUnrestAloneRaisesDrift() throws {
        let b = make(baseline(["kb.ikiCV"], group: group)
            .merging(baseline(["pt.aimless", "pt.hesitations"], group: pointer)) { a, _ in a })
        let rows = [FeatureRow(time: time, group: group, values: ["kb.ikiCV": 0]),
                    FeatureRow(time: time, group: pointer, values: ["pt.aimless": 3, "pt.hesitations": 3])]
        let point = try #require(DriftIndex.points(rows: rows, baseline: b).first)
        #expect(point.value == 1.5)
        #expect(point.families?[.unrest] == 3)
        #expect(point.families?[.rhythm] == 0)
    }

    @Test func rowsWithMoreInputCountMore() throws {
        let b = make(baseline(["kb.ikiCV"], group: group))
        let rows = [FeatureRow(time: time, group: group, values: ["kb.ikiCV": 4], evidence: 30),
                    FeatureRow(time: time, group: group, values: ["kb.ikiCV": 0], evidence: 90)]
        #expect(DriftIndex.points(rows: rows, baseline: b).first?.value == 1)
    }

    @Test func rareEventsKeepASpread() {
        // Undo: zero in most windows. The MAD is 0, the feature used to vanish.
        let values = [0, 0, 0, 0, 0, 0, 0, 1, 2, 0.0]
        #expect(RobustStats.mad(values) == 0)
        #expect(RobustStats.spread(values, median: 0) > 0.3)
    }

    @Test func olderWindowsLeaveOutWhatChangedItsMeaning() throws {
        let old = PointerWindow(id: UUID(), start: time, duration: 900, device: .builtIn, appCategory: .other,
                                moveEvents: 100, speedPxPerSec: 500, pathEfficiency: 0.8, directionChangesPer1000Px: 5,
                                clicks: 10, misclicks: 0, scrollShare: 0.7, duringCall: false)
        var new = old
        new.metrics = PointerWindow.currentMetrics
        new.aimlessShare = 0.3
        let rows = FeatureExtractor.rows(keyboard: [], pointer: [old, new], camera: [])
        #expect(rows.filter { $0.values["pt.scrollShare"] != nil }.count == 1)
        #expect(rows.compactMap { $0.values["pt.aimless"] } == [0.3])
    }

    @Test func baselineFromOlderFeaturesIsRebuilt() {
        var b = make(baseline(["kb.ikiCV"], group: group))
        b.computedAt = time
        #expect(b.needsRebuild(now: time))
        b.catalogVersion = FeatureCatalog.version
        #expect(!b.needsRebuild(now: time))
    }

    @Test func cameraHasToEarnItsPlace() {
        // Two weeks, three check-ins a day. Typing follows the check-ins only roughly;
        // the camera either follows them closely or is noise.
        let camera = FeatureGroup(source: .camera, device: nil, app: nil)
        let b = make(baseline(["kb.ikiCV"], group: group)
            .merging(baseline(["cam.lookAwayShare"], group: camera)) { a, _ in a })
        func check(cameraIsUseful: Bool) -> CameraCheck {
            var rng = SeededGenerator(seed: 7)
            var rows: [FeatureRow] = [], reports: [SelfReport] = []
            for day in 0..<14 {
                for slot in 0..<4 {
                    let t = time.addingTimeInterval(Double(day) * 86_400 + Double(slot) * 7200)
                    let latent = Double(Int(Simulator.uniform(&rng) * 5))
                    reports.append(SelfReport(id: UUID(), time: t, focus: 5 - Int(latent), note: nil))
                    rows.append(FeatureRow(time: t, group: group,
                                           values: ["kb.ikiCV": latent * 0.5 + 2 * Simulator.uniform(&rng)]))
                    rows.append(FeatureRow(time: t, group: camera, values: [
                        "cam.lookAwayShare": cameraIsUseful ? latent : 5 * Simulator.uniform(&rng)]))
                }
            }
            return CameraCheck.evaluate(rows: rows, baseline: b, reactionTests: [], selfReports: reports)
        }
        #expect(check(cameraIsUseful: true).verdict == .helps)
        #expect(check(cameraIsUseful: false).verdict != .helps)
        #expect(CameraCheck.evaluate(rows: [], baseline: b, reactionTests: [], selfReports: []) == .collecting)
    }
}
