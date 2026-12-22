import Foundation
import Testing

/// Corrections and touchpad movement: what a person would call "all over the place"
/// has to show up in the numbers, and what the hardware does by itself must not.
struct CorrectionTests {
    private struct Typist {
        var acc = KeyboardAccumulator()
        var t = 0.0
        mutating func key(_ category: KeyCategory, _ count: Int = 1, gap: Double = 0.15) {
            for _ in 0..<count { acc.add(kind: .keyDown, category: category, time: t); t += gap }
        }
        mutating func holdDelete(_ repeats: Int) {
            acc.add(kind: .keyDown, category: .delete, time: t); t += 0.4
            for _ in 0..<repeats { acc.add(kind: .deleteRepeat, category: .delete, time: t); t += 0.03 }
        }
        func window() throws -> KeyboardWindow {
            try #require(acc.makeWindow(start: Date(), duration: 900, device: .builtIn, appCategory: .writing,
                                        duringCall: false))
        }
    }

    @Test func holdingDeleteCountsAsALongCorrection() throws {
        var typist = Typist()
        for _ in 0..<6 { typist.key(.character, 20); typist.holdDelete(19); typist.key(.character, 20) }
        let window = try typist.window()
        #expect(window.keystrokes == 6 * 41)
        #expect(window.correctionDepth == 20)
        #expect(window.longCorrectionShare == 1)
        // 120 of 360 key activities took something back; single presses alone say 6 of 246.
        #expect(abs((window.correctionLoad ?? 0) - 120.0 / 360) < 1e-9)
        #expect(window.deleteRate < 0.03)
    }

    @Test func writeDeleteWriteDeleteIsARestartLoop() throws {
        var loop = Typist(), calm = Typist()
        for _ in 0..<10 { loop.key(.character, 4); loop.key(.delete, 3) }
        for _ in 0..<10 { calm.key(.character, 40); calm.key(.delete, 3) }
        #expect(try #require(try loop.window().restartRate) > 10)
        #expect(try calm.window().restartRate == 0)
    }

    @Test func undoCountsAndPauseAfterCorrectionIsMeasured() throws {
        var typist = Typist()
        for _ in 0..<10 {
            typist.key(.character, 10)
            typist.key(.delete, 1, gap: 0.6)
            typist.key(.character, 8)
            typist.key(.undo)
        }
        let window = try typist.window()
        #expect(window.undoRate == 5)
        #expect(abs((window.correctionPauseMs ?? 0) - 600) < 1)
        #expect(window.metrics == KeyboardWindow.currentMetrics)
    }
}

struct TouchpadMovementTests {
    private struct Hand {
        var acc = PointerAccumulator()
        var t = 0.0, x = 0.0
        /// 200 px in 20 steps at the given speed, optionally with a stop halfway.
        mutating func move(speed: Double = 1000, stop: Double? = nil) {
            for i in 0..<20 {
                x += 10
                acc.add(kind: .pointerMove, time: t, dx: 10, dy: 0, x: x, y: 0)
                t += 10 / speed
                if i == 10, let stop { t += stop }
            }
        }
        mutating func click() { acc.add(kind: .primaryDown, time: t, dx: 0, dy: 0, x: x, y: 0) }
        mutating func rest() { t += 2 }
        func window() throws -> PointerWindow {
            try #require(acc.makeWindow(start: Date(), duration: 900, device: .builtIn, appCategory: .other,
                                        duringCall: false))
        }
    }

    @Test func movementsWithoutAClickAreAimless() throws {
        var hand = Hand()
        for i in 0..<20 { hand.move(); if i % 4 != 0 { hand.click() }; hand.rest() }
        #expect(abs((try hand.window().aimlessShare ?? 0) - 0.25) < 1e-9)
    }

    @Test func stopsOnTheWayAreCounted() throws {
        var halting = Hand(), smooth = Hand()
        for _ in 0..<10 { halting.move(stop: 0.25); halting.click(); halting.rest() }
        for _ in 0..<10 { smooth.move(); smooth.click(); smooth.rest() }
        #expect(abs((try halting.window().hesitationsPer1000Px ?? 0) - 5) < 0.3)
        #expect(try smooth.window().hesitationsPer1000Px == 0)
    }

    @Test func unevenPaceShowsAsSpread() throws {
        var even = Hand(), uneven = Hand()
        for i in 0..<12 {
            even.move(); even.click(); even.rest()
            uneven.move(speed: i % 2 == 0 ? 400 : 2000); uneven.click(); uneven.rest()
        }
        #expect(try #require(try even.window().paceCV) < 0.05)
        #expect(try #require(try uneven.window().paceCV) > 0.4)
    }
}
