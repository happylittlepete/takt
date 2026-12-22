import Foundation
import Testing

/// From "three bad samples" to "one notification a day".
struct CameraWarningTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func reply(faces: Int = 200, eyes: Int = 200, frames: Int = 200) -> CaptureReply {
        CaptureReply(sample: CameraSample(
            duration: 20, framesTotal: frames, framesWithFace: faces, framesLookAway: 0, lookAwayEpisodesSec: [],
            headUnrestDeg: 1, blinks: 4, faceSeconds: 20, framesWithEyes: eyes))
    }

    // MARK: Judging one sample

    @Test func outcomes() {
        #expect(CameraWatch.outcome(of: reply(), expectsEyes: true) == .good)
        #expect(CameraWatch.outcome(of: reply(eyes: 0), expectsEyes: true) == .bad(.eyesUnreadable))
        // The calibration settled for the head: that is known, not a surprise.
        #expect(CameraWatch.outcome(of: reply(eyes: 0), expectsEyes: false) == .good)
        #expect(CameraWatch.outcome(of: reply(faces: 0, eyes: 0), expectsEyes: true) == .bad(.noFace))
        #expect(CameraWatch.outcome(of: CaptureReply(problem: .tooDark), expectsEyes: true) == .bad(.tooDark))
        #expect(CameraWatch.outcome(of: CaptureReply(problem: .serviceFailed), expectsEyes: true) == .bad(.noAnswer))
        #expect(CameraWatch.outcome(of: CaptureReply(problem: .otherPerson), expectsEyes: true) == .neutral)
    }

    // MARK: A run of samples

    @Test func onlyALastingRunIsTrouble() {
        var watch = CameraWatch()
        for minute in [0.0, 1, 2, 3] { watch.record(.bad(.tooDark), at: at(minute)) }
        #expect(watch.trouble == nil)                        // many tries, but only 3 min
        watch.record(.neutral, at: at(9))
        watch.record(.bad(.eyesUnreadable), at: at(10))
        #expect(watch.trouble == CameraTrouble(kind: .eyesUnreadable, since: at(0), last: at(10), tries: 5))
        watch.record(.good, at: at(11))
        #expect(watch.trouble == nil)
    }

    @Test func twoTriesAreNotEnoughHoweverFarApart() {
        var watch = CameraWatch()
        watch.record(.bad(.noFace), at: at(0))
        watch.record(.bad(.noFace), at: at(15))
        #expect(watch.trouble == nil)
        watch.record(.bad(.noFace), at: at(30))
        #expect(watch.trouble != nil)
    }

    @Test func aLongBreakStartsANewRun() {
        var watch = CameraWatch()
        for minute in [0.0, 10, 20] { watch.record(.bad(.tooDark), at: at(minute)) }
        watch.record(.bad(.tooDark), at: at(12 * 60))
        #expect(watch.trouble == nil)
    }

    // MARK: Health line

    private func camera(_ change: (inout AgentStatus) -> Void, minute: Double = 21) throws -> HealthCheck.Item {
        var config = CameraConfig.default
        config.mode = .sampling
        var status = AgentStatus(state: .recording, since: start, pendingBatches: 0, inputPermission: true,
                                 cameraEnabled: true, cameraSampling: false, droppedEvents: 0, camera: config,
                                 protocolVersion: Config.agentProtocolVersion)
        change(&status)
        let check = HealthCheck.evaluate(.init(status: status), now: at(minute))
        return try #require(check.items.first { $0.title == "Camera" })
    }

    private func trouble(_ kind: CameraTrouble.Kind) -> CameraTrouble {
        CameraTrouble(kind: kind, since: at(0), last: at(20), tries: 3)
    }

    @Test func everyKindOfTroubleNeedsYouAndHasAFix() throws {
        for kind in CameraTrouble.Kind.allCases {
            // Shown while Takt waits for input too: that is most of the time.
            let item = try camera { $0.cameraTrouble = trouble(kind); $0.cameraPauseReason = .idle }
            #expect(item.state == .attention)
            #expect(item.fix != nil)
            #expect(item.alert?.after == 0)
        }
    }

    @Test func oldOrIntendedIsNoTrouble() throws {
        #expect(try camera({ $0.cameraTrouble = trouble(.noFace) }, minute: 200).alert == nil)
        #expect(try camera { $0.cameraTrouble = trouble(.noFace); $0.cameraPauseReason = .notCapturing }.state == .waiting)
        #expect(try camera { $0.cameraPauseReason = .call }.alert == nil)
    }

    @Test func unknownExternalDisplayAsksForACalibration() throws {
        let item = try camera { $0.cameraPauseReason = .externalDisplay }
        #expect(item.fix == .calibrate)
        #expect(item.alert?.id == "camera.display")
    }

    @Test func aSilentAgentIsAnnouncedUnlessYouSwitchedItOff() {
        func alert(switchedOff: Bool) -> HealthCheck.Alert? {
            HealthCheck.evaluate(.init(agentRegistered: false, agentSwitchedOff: switchedOff, agentReachable: false),
                                 now: start).items.compactMap(\.alert).first
        }
        #expect(alert(switchedOff: false)?.id == "agent")
        #expect(alert(switchedOff: true) == nil)
    }

    // MARK: Notifications

    private func item(_ id: String, after: TimeInterval) -> HealthCheck.Item {
        .init(title: "Camera", state: .attention, detail: "", alert: .init(id: id, title: "", after: after))
    }

    @Test func oncePerCauseAndDay() {
        var warnings = HealthWarnings()
        let eyes = item("camera.eyes", after: 0)
        #expect(warnings.update([eyes], now: at(0)).post == [eyes])
        #expect(warnings.update([eyes], now: at(5)).post.isEmpty)
        #expect(warnings.update([], now: at(10)).withdraw == ["camera.eyes"])
        #expect(warnings.update([eyes], now: at(15)).post.isEmpty)
        #expect(warnings.update([eyes], now: at(24 * 60 + 1)).post == [eyes])
    }

    @Test func shortTroubleStaysSilent() {
        var warnings = HealthWarnings()
        let agent = item("agent", after: 600)
        #expect(warnings.update([agent], now: at(0)).post.isEmpty)
        #expect(warnings.update([], now: at(5)).post.isEmpty)
        #expect(warnings.update([agent], now: at(11)).post.isEmpty)     // starts again
        #expect(warnings.update([agent], now: at(21)).post == [agent])
    }

    @Test func aRestartDoesNotRepeatAWarning() throws {
        var warnings = HealthWarnings()
        let eyes = item("camera.eyes", after: 0)
        _ = warnings.update([eyes], now: at(0))
        var restored = try JSONDecoder().decode(HealthWarnings.self, from: JSONEncoder().encode(warnings))
        #expect(restored.update([eyes], now: at(30)).post.isEmpty)
    }

    // MARK: One calibration per display setup

    private func calibration(_ yaw: Double, external: Bool) -> GazeCalibration {
        GazeCalibration(date: start, headYaw: yaw, headPitch: 10, centerX: 0, centerY: 0,
                        extents: GazeGeometry.defaultExtents, externalDisplay: external)
    }

    @Test func dockingKeepsBothCalibrations() {
        var config = CameraConfig.default
        config.setCalibration(calibration(1, external: false))
        #expect(config.calibration(external: true) == nil)
        config.setCalibration(calibration(2, external: true))
        #expect(config.calibration(external: false)?.headYaw == 1)
        #expect(config.calibration(external: true)?.headYaw == 2)
        config.setCalibration(calibration(3, external: true))
        #expect(config.calibration(external: false)?.headYaw == 1)
        #expect(config.calibration(external: true)?.headYaw == 3)
        config.removeCalibration(external: true)
        #expect(config.calibration(external: true) == nil)
        #expect(config.calibration(external: false)?.headYaw == 1)
    }

    @Test func settingsFromBeforeStillLoad() throws {
        var old = CameraConfig.default
        old.calibration = calibration(1, external: true)
        var json = try #require(JSONSerialization.jsonObject(with: XPCCoding.encode(old)) as? [String: Any])
        json["otherCalibration"] = nil
        let data = try JSONSerialization.data(withJSONObject: json)
        #expect(try #require(XPCCoding.decode(CameraConfig.self, from: data)).calibration(external: true)?.headYaw == 1)
    }
}
