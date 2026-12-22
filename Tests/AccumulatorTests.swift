import Foundation
import Testing

struct AccumulatorTests {
    @Test func keyboardMetricsFromSyntheticTyping() throws {
        var acc = KeyboardAccumulator()
        var t = 0.0
        for i in 0..<40 {
            let category: KeyCategory = i % 10 == 9 ? .delete : .character
            acc.add(kind: .keyDown, category: category, time: t)
            acc.add(kind: .keyUp, category: category, time: t + 0.1)
            t += (i == 19) ? 3.0 : 0.2       // one long pause in the middle
        }
        let window = try #require(acc.makeWindow(
            start: Date(), duration: 900, device: .builtIn, appCategory: .writing, duringCall: false))
        #expect(window.keystrokes == 40)
        #expect(abs(window.holdMedianMs - 100) < 1)
        #expect(abs(window.pauseP50Ms - 200) < 1)
        #expect(abs(window.deleteRate - 0.1) < 1e-9)
        #expect(window.meanBurstLength == 20)
        #expect(window.longPauseShare > 0)
    }

    @Test func tooFewKeystrokesYieldNoWindow() {
        var acc = KeyboardAccumulator()
        acc.add(kind: .keyDown, category: .character, time: 0)
        #expect(acc.makeWindow(start: Date(), duration: 900, device: .builtIn,
                               appCategory: .other, duringCall: false) == nil)
    }

    @Test func pointerStraightLineIsEfficient() throws {
        var acc = PointerAccumulator()
        var x = 0.0
        for i in 0..<60 {
            x += 5
            acc.add(kind: .pointerMove, time: Double(i) * 0.016, dx: 5, dy: 0, x: x, y: 0)
        }
        acc.add(kind: .primaryDown, time: 1.0, dx: 0, dy: 0, x: x, y: 0)
        let window = try #require(acc.makeWindow(
            start: Date(), duration: 900, device: .builtIn, appCategory: .other, duringCall: false))
        #expect(window.pathEfficiency > 0.99)
        #expect(window.directionChangesPer1000Px == 0)
        #expect(window.clicks == 1)
    }

    @Test func cameraWindowCombinesSamples() throws {
        let sample = CameraSample(duration: 20, framesTotal: 200, framesWithFace: 180, framesLookAway: 18,
                                  lookAwayEpisodesSec: [0.5, 2.0], headUnrestDeg: 4, blinks: 5, faceSeconds: 18)
        let window = try #require(CameraWindowBuilder.make(samples: [sample, sample], start: Date(), duration: 900))
        #expect(abs(window.coverage - 40.0 / 900) < 1e-9)
        #expect(abs(window.lookAwayShare - 0.1) < 1e-9)
        #expect(window.lookAwayCount == 4)
        #expect(window.returnTimeMedianSec == 2.0)
        #expect(abs(window.blinkRatePerMin - 10 / 0.6) < 1e-6)
    }
}

struct Phase1AccumulatorTests {
    @Test func inBurstIntervalsAndWordPauses() throws {
        var acc = KeyboardAccumulator()
        var t = 0.0
        // Words of 4 letters + space. Letters 100 ms apart, 400 ms before each new word.
        for _ in 0..<10 {
            for _ in 0..<4 {
                acc.add(kind: .keyDown, category: .character, time: t)
                acc.add(kind: .keyUp, category: .character, time: t + 0.08, holdMs: 80)
                t += 0.1
            }
            acc.add(kind: .keyDown, category: .space, time: t)
            t += 0.4
        }
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, device: .builtIn, appCategory: .writing, duringCall: false))
        #expect(w.holdMedianMs == 80)
        #expect(abs((w.preWordPauseMs ?? 0) - 400) < 1)
        #expect(abs((w.intraWordPauseMs ?? 0) - 100) < 1)
        #expect((w.ikiTailRatio ?? 0) > 1.5)
        #expect((w.ikiCV ?? 0) > 0)
    }

    @Test func correctionDepthCountsDeleteRuns() throws {
        var acc = KeyboardAccumulator()
        var t = 0.0
        func key(_ c: KeyCategory) { acc.add(kind: .keyDown, category: c, time: t); t += 0.15 }
        for _ in 0..<30 { key(.character) }
        for _ in 0..<6 { key(.delete) }       // one long run
        key(.character)
        key(.delete)                          // one short run
        key(.character)
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, device: .builtIn, appCategory: .writing, duringCall: false))
        #expect(w.correctionDepth == 3.5)
        #expect(w.longCorrectionShare == 0.5)
    }

    @Test func continuityBreakDropsIntervalAcrossGap() throws {
        var acc = KeyboardAccumulator()
        for i in 0..<15 { acc.add(kind: .keyDown, category: .character, time: Double(i) * 0.2) }
        acc.breakContinuity()
        for i in 0..<15 { acc.add(kind: .keyDown, category: .character, time: 10 + Double(i) * 0.2) }
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, device: .builtIn, appCategory: .writing, duringCall: false))
        #expect(w.longPauseShare == 0)        // the 7 s across the gap is not counted
        #expect(w.meanBurstLength == 15)
    }

    @Test func overshootIsDetected() throws {
        var acc = PointerAccumulator()
        var x = 0.0, t = 0.0
        func move(_ dx: Double) { x += dx; t += 0.016; acc.add(kind: .pointerMove, time: t, dx: dx, dy: 0, x: x, y: 0) }
        for _ in 0..<6 {
            for _ in 0..<22 { move(10) }      // to 220
            for _ in 0..<2 { move(-10) }      // back to 200 = target
            t += 0.05
            acc.add(kind: .primaryDown, time: t, dx: 0, dy: 0, x: x, y: 0)
            t += 1.0                          // pause: new segment
        }
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, device: .builtIn, appCategory: .other, duringCall: false))
        #expect(w.overshootShare == 1)
        #expect((w.submovementsMedian ?? 0) >= 1)
    }

    @Test func scrollReversals() throws {
        var acc = PointerAccumulator()
        for i in 0..<60 { acc.add(kind: .pointerMove, time: Double(i) * 0.016, dx: 1, dy: 0, x: Double(i), y: 0) }
        for i in 0..<40 { acc.add(kind: .scroll, time: 2 + Double(i) * 0.05, dx: 0, dy: i % 10 < 5 ? 3 : -3, x: 0, y: 0) }
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, device: .builtIn, appCategory: .other, duringCall: false))
        #expect(w.scrollReversalRate == 7.0 / 40 * 100)
    }

    @Test func contextCountsLapsesBreaksAndSessions() throws {
        var acc = ContextAccumulator()
        var t = 0.0
        for _ in 0..<300 { acc.input(at: t, isKeystroke: true); t += 0.5 }   // 150 s typing
        t += 30                                                              // lapse
        for _ in 0..<10 { acc.input(at: t, isKeystroke: false); t += 1 }
        t += 400                                                             // break
        for _ in 0..<30 { acc.input(at: t, isKeystroke: true); t += 0.5 }
        acc.appSwitch(at: 0)
        acc.appSwitch(at: 100)
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, now: t, duringCall: false))
        #expect(w.idleLapses == 1)
        #expect(w.typingSessions == 2)
        #expect(w.appSwitches == 2)
        #expect(w.dwellMedianSec == 100)
        #expect(w.minutesSinceBreak < 1)
    }

    @Test func resumeLatencyAfterAppSwitches() throws {
        var acc = ContextAccumulator()
        var t = 0.0
        acc.input(at: t, isKeystroke: true)
        // Six switches, each followed by a pointer move (ignored) and a key 0.8–3 s later.
        for latency in [0.8, 1.0, 1.2, 1.0, 0.9, 3.0] {
            t += 20
            acc.appSwitch(at: t)
            acc.input(at: t + 0.1, isKeystroke: false)
            acc.deliberateInput(at: t + latency)
            acc.input(at: t + latency, isKeystroke: true)
        }
        // An input from before the last switch must not close it.
        acc.appSwitch(at: t + 50)
        acc.deliberateInput(at: t + 40)
        // A reflex under 0.15 s and a long absence over 30 s are not counted.
        acc.deliberateInput(at: t + 50.05)
        acc.appSwitch(at: t + 60)
        acc.deliberateInput(at: t + 100)
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, now: t + 100, duringCall: false))
        let median = try #require(w.resumeLatencyMedianSec)
        #expect(abs(median - 1.0) < 0.001)
        let tail = try #require(w.resumeLatencyTailRatio)
        #expect(tail > 1.5)
    }

    @Test func switchByAProgramLeavesNoTrace() throws {
        var acc = ContextAccumulator()
        acc.appSwitch(at: 0)
        acc.appSwitch(at: 100)
        acc.programSwitch()
        acc.appSwitch(at: 500)                       // the 400 s are not a dwell time
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, now: 500, duringCall: false))
        #expect(w.appSwitches == 3)
        #expect(w.dwellMedianSec == 100)
    }

    @Test func resumeLatencyNeedsFiveSwitches() throws {
        var acc = ContextAccumulator()
        for i in 0..<4 {
            let t = Double(i) * 20
            acc.input(at: t, isKeystroke: true)
            acc.appSwitch(at: t + 1)
            acc.deliberateInput(at: t + 2)
        }
        let w = try #require(acc.makeWindow(start: Date(), duration: 900, now: 100, duringCall: false))
        #expect(w.resumeLatencyMedianSec == nil)
    }

    @Test func absenceIsSeparatedFromLookingAway() {
        var stats = FrameStats()
        var t = 0.0
        for _ in 0..<20 { stats.add(time: t, angles: (0, 0, 0), eyeOpenness: nil, faceSize: 0.3); t += 0.1 }
        for _ in 0..<80 { stats.add(time: t, angles: nil, eyeOpenness: nil); t += 0.1 }   // 8 s gone
        for _ in 0..<20 { stats.add(time: t, angles: (0, 0, 0), eyeOpenness: nil, faceSize: 0.3); t += 0.1 }
        let sample = stats.sample(duration: t, endTime: t)
        #expect((sample.absentSeconds ?? 0) >= 7.9)
        #expect(sample.lookAwayEpisodesSec.isEmpty)
        #expect(sample.faceSizeMedian == 0.3)
    }
}
