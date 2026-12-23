import Foundation
import Testing

/// Drives the real aggregator through its public API: events into the ring
/// buffer, gaps opened and closed, then a synchronous flush.
struct WindowAggregatorTests {
    final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [WindowBatch] = []
        func add(_ batch: WindowBatch) { lock.withLock { items.append(batch) } }
        var batches: [WindowBatch] { lock.withLock { items } }
    }

    private func make() -> (WindowAggregator, EventRingBuffer, Collected) {
        let buffer = EventRingBuffer(exponent: 10)
        let collected = Collected()
        let aggregator = WindowAggregator(
            buffer: buffer, context: InputContext(),
            callbacks: .init(batchReady: { collected.add($0) }, secureInputChanged: { _ in }))
        return (aggregator, buffer, collected)
    }

    /// Mach ticks for a span in seconds (event timestamps are in ticks on Apple Silicon).
    private func ticks(_ seconds: Double) -> UInt64 {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return UInt64(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }

    private func type(_ count: Int, into buffer: EventRingBuffer, app: AppCategory = .writing) {
        // Start in the recent past so the events sit inside the current window.
        let base = mach_absolute_time() &- ticks(Double(count) * 0.25 + 1)
        for i in 0..<count {
            let down = base &+ ticks(Double(i) * 0.25)
            buffer.push(RawInputEvent(timestamp: down, kind: .keyDown, keyCategory: i % 6 == 5 ? .space : .character,
                                      device: .builtIn, appCategory: app, dx: 0, dy: 0, x: 0, y: 0))
            buffer.push(RawInputEvent(timestamp: down &+ ticks(0.09), kind: .keyUp, keyCategory: .character,
                                      device: .builtIn, appCategory: app, dx: 0, dy: 0, x: 0, y: 0, holdMs: 90))
        }
    }

    @Test func pausingHandsOverTheWindowAndStopsCounting() throws {
        let (aggregator, buffer, collected) = make()
        aggregator.setActive(true)
        _ = aggregator.snapshot()                    // waits for the switch
        type(40, into: buffer)
        #expect(aggregator.snapshot().live?.keystrokes == 40)
        aggregator.setActive(false)
        #expect(aggregator.snapshot().live == nil)
        #expect(try #require(collected.batches.first).keyboard.first?.keystrokes == 40)
        aggregator.flushSync()
        #expect(collected.batches.count == 1)
    }

    @Test func discardingForgetsTheRunningWindow() throws {
        let (aggregator, buffer, collected) = make()
        aggregator.setActive(true)
        _ = aggregator.snapshot()
        type(40, into: buffer)
        #expect(aggregator.snapshot().live?.keystrokes == 40)
        type(40, into: buffer)                       // still in the ring buffer
        aggregator.record(Gap(id: UUID(), start: Date().addingTimeInterval(-60), end: Date(), reason: .paused))
        aggregator.discard()
        #expect(aggregator.snapshot().live?.keystrokes == 0)
        aggregator.flushSync()
        #expect(collected.batches.isEmpty)
    }

    @Test func idleWindowEmitsNothing() {
        let (aggregator, _, collected) = make()
        aggregator.flushSync()
        #expect(collected.batches.isEmpty)
    }

    @Test func typingEmitsOneKeyboardWindowPerContext() throws {
        let (aggregator, buffer, collected) = make()
        type(40, into: buffer, app: .writing)
        type(40, into: buffer, app: .coding)
        aggregator.flushSync()
        let batch = try #require(collected.batches.first)
        #expect(collected.batches.count == 1)
        #expect(Set(batch.keyboard.map(\.appCategory)) == [.writing, .coding])
        #expect(batch.keyboard.allSatisfy { $0.device == .builtIn })
    }

    @Test func tooFewKeystrokesEmitNoKeyboardWindow() {
        let (aggregator, buffer, collected) = make()
        type(5, into: buffer)
        aggregator.flushSync()
        #expect(collected.batches.flatMap(\.keyboard).isEmpty)
    }

    @Test func closedGapIsEmittedWithItsTimes() throws {
        let (aggregator, _, collected) = make()
        let start = Date().addingTimeInterval(-120)
        let end = Date().addingTimeInterval(-10)
        aggregator.openGap(.screenLocked, at: start)
        aggregator.closeGap(.screenLocked, at: end)
        aggregator.flushSync()
        let gap = try #require(collected.batches.first?.gaps.first)
        #expect(gap.reason == .screenLocked)
        #expect(gap.start == start)
        #expect(gap.end == end)
    }

    @Test func openGapIsNotEmittedUntilClosed() {
        let (aggregator, _, collected) = make()
        aggregator.openGap(.sleep, at: Date().addingTimeInterval(-60))
        aggregator.flushSync()
        #expect(collected.batches.flatMap(\.gaps).isEmpty)
    }

    @Test func appSwitchesCountOnlyAfterInputFromAPerson() throws {
        let context = InputContext()
        let aggregator = WindowAggregator(
            buffer: EventRingBuffer(exponent: 10), context: context,
            callbacks: .init(batchReady: { _ in }, secureInputChanged: { _ in }))
        aggregator.setActive(true)
        aggregator.noteAppSwitch()                   // nobody has touched anything yet
        #expect(try #require(aggregator.snapshot().live).appSwitches == 0)
        context.lastPersonInputNanos.store(MonotonicClock.nanos(), ordering: .relaxed)
        aggregator.noteAppSwitch()
        #expect(try #require(aggregator.snapshot().live).appSwitches == 1)
        context.lastPersonInputNanos.store(MonotonicClock.nanos() - 11_000_000_000, ordering: .relaxed)
        aggregator.noteAppSwitch()
        #expect(try #require(aggregator.snapshot().live).appSwitches == 1)
    }

    @Test func subSecondGapIsDropped() {
        let (aggregator, _, collected) = make()
        let start = Date()
        aggregator.openGap(.secureInput, at: start)
        aggregator.closeGap(.secureInput, at: start.addingTimeInterval(0.5))
        aggregator.flushSync()
        #expect(collected.batches.isEmpty)
    }
}
