import Foundation
import Testing

/// Signs follow what Vision reports on a real picture: positive yaw = turned to the
/// right edge of the image = your left; positive pitch = down.
struct GazeTests {
    private func reading(_ x: Double, _ y: Double, eyes: Bool = true) -> CalibrationReading {
        CalibrationReading(yaw: 0, pitch: 10, eyeX: eyes ? sin(x * .pi / 180) / GazeGeometry.eyeRatio : nil,
                           eyeY: eyes ? GazeGeometry.levelEyeY - sin(y * .pi / 180) / GazeGeometry.eyeRatio : nil)
    }

    private var calibration: GazeCalibration {
        GazeCalibrator.make([.center: reading(0, 0), .left: reading(14, 0), .right: reading(-14, 0),
                             .top: reading(0, -8), .bottom: reading(0, 9)], externalDisplay: false)!
    }

    @Test func eyesTurnedBackCancelTheHead() {
        // Head 30° to one side, eyes back at the camera.
        let offset = -sin(30.0 * .pi / 180) / GazeGeometry.eyeRatio
        let gaze = GazeGeometry.combined(yaw: 30, pitch: 0, eyeX: offset, eyeY: GazeGeometry.levelEyeY)
        #expect(abs(gaze.x) < 0.01)
    }

    @Test func directionsNameTheSideYouLookTo() {
        let e = GazeGeometry.defaultExtents
        #expect(GazeGeometry.direction(dx: 5, dy: 3, extents: e) == .screen)
        #expect(GazeGeometry.direction(dx: 30, dy: 0, extents: e) == .left)
        #expect(GazeGeometry.direction(dx: -30, dy: 0, extents: e) == .right)
        #expect(GazeGeometry.direction(dx: 0, dy: 30, extents: e) == .down)
        #expect(GazeGeometry.direction(dx: 0, dy: -30, extents: e) == .up)
    }

    @Test func calibrationFindsTheEdges() {
        let c = calibration
        #expect(c.usesEyes)
        #expect(abs(c.extents.left - 14) < 0.1)
        #expect(abs(c.extents.right - 14) < 0.1)
        #expect(abs(c.extents.up - 8) < 0.1)
        #expect(abs(c.extents.down - 9) < 0.1)
    }

    @Test func eyesThatDoNotMoveFallBackToTheHead() throws {
        // Glare: the pupil seems to stay put whichever edge you look at.
        let stuck = Dictionary(uniqueKeysWithValues: CalibrationTarget.allCases.map { ($0, reading(1, 0)) })
        #expect(try #require(GazeCalibrator.make(stuck, externalDisplay: false)).usesEyes == false)
        let noEyes = [CalibrationTarget.center: reading(0, 0, eyes: false)]
        #expect(try #require(GazeCalibrator.make(noEyes, externalDisplay: true)).externalDisplay)
        #expect(GazeCalibrator.make([.left: reading(14, 0)], externalDisplay: false) == nil)
    }

    // MARK: A whole sample

    private struct Film {
        var stats: FrameStats
        var t = 0.0
        var openness = 0.3
        mutating func look(_ x: Double, _ y: Double = 0, for seconds: Double, openness: Double = 0.3) {
            for _ in 0..<Int((seconds * 10).rounded()) {
                stats.add(time: t, angles: (0, 10 * .pi / 180, 0), eyeOpenness: openness, faceSize: 0.25,
                          eyes: (sin(x * .pi / 180) / GazeGeometry.eyeRatio,
                                 GazeGeometry.levelEyeY - sin(y * .pi / 180) / GazeGeometry.eyeRatio))
                t += 0.1
            }
        }
        func sample() -> CameraSample { stats.sample(duration: t, endTime: t) }
    }

    @Test func looksAwayWithTheEyesAloneAreSeen() {
        var film = Film(stats: FrameStats(calibration: calibration))
        film.look(3, for: 10)
        film.look(35, for: 2)          // eyes to the side, head still
        film.look(-5, for: 10)
        let sample = film.sample()
        #expect(sample.lookAwayEpisodesSec.count == 1)
        #expect(abs((sample.lookAwayEpisodesSec.first ?? 0) - 2) < 0.15)
        #expect(sample.framesWithEyes == sample.framesWithFace)
        #expect(sample.direction == .screen)
    }

    @Test func aGlanceAtTheKeysIsNotLookingAwayButAPhoneIs() {
        var keys = Film(stats: FrameStats(calibration: calibration))
        keys.look(0, for: 8); keys.look(0, 28, for: 0.8); keys.look(0, for: 8)
        #expect(keys.sample().lookAwayEpisodesSec.isEmpty)
        #expect(keys.sample().framesLookDown == 0)
        var phone = Film(stats: FrameStats(calibration: calibration))
        phone.look(0, for: 8); phone.look(0, 28, for: 5); phone.look(0, for: 8)
        #expect(phone.sample().lookAwayEpisodesSec.count == 1)
        #expect((phone.sample().framesLookDown ?? 0) > 40)
    }

    @Test func aMovedLaptopLidDoesNotReadAsLookingAway() {
        var film = Film(stats: FrameStats(calibration: calibration))
        film.look(6, 7, for: 20)       // everything shifted a little since the calibration
        #expect(film.sample().framesLookAway == 0)
    }

    @Test func blinksAndClosedEyesAreToldApart() {
        var film = Film(stats: FrameStats(calibration: calibration))
        for _ in 0..<3 { film.look(0, for: 3); film.look(0, 25, for: 0.2, openness: 0.05) }
        film.look(0, for: 3)
        film.look(0, 25, for: 2, openness: 0.05)
        film.look(0, for: 3)
        let sample = film.sample()
        #expect(sample.blinks == 3)
        #expect(abs((sample.eyesClosedSeconds ?? 0) - 2) < 0.2)
        #expect(sample.lookAwayEpisodesSec.isEmpty)
    }

    @Test func headAloneStillWorks() {
        var stats = FrameStats()
        var t = 0.0
        func add(_ yaw: Double, _ n: Int) {
            for _ in 0..<n { stats.add(time: t, angles: (yaw * .pi / 180, 0.17, 0), eyeOpenness: nil); t += 0.1 }
        }
        add(0, 100); add(35, 20); add(0, 100)
        let sample = stats.sample(duration: t, endTime: t)
        #expect(sample.lookAwayEpisodesSec.count == 1)
        #expect(sample.framesWithEyes == 0)
        #expect(sample.eyeXMedian == nil)
    }

    @Test func darkFramesAndCompanyGiveNoMeasurement() {
        var dark = FrameStats()
        for i in 0..<20 { dark.addUnusable(time: Double(i) / 10, .tooDark) }
        #expect(dark.problem == .tooDark)
        #expect(FrameStats().problem == .noFrames)
        var film = Film(stats: FrameStats())
        film.look(0, for: 8)
        for _ in 0..<20 { film.stats.addUnusable(time: film.t, .otherPerson); film.t += 0.1 }
        #expect(film.stats.problem == nil)
        #expect(abs(film.sample().duration - 8) < 0.01)      // only judged time counts
    }
}
