import CoreGraphics
import Testing

/// Input from a program is not a person's rhythm.
struct InputOriginTests {
    private func event(from pid: Int64) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
        return event
    }

    @Test func onlyEventsWithoutASenderAreFromAPerson() throws {
        #expect(InputOrigin.isPerson(try event(from: 0)))
        #expect(!InputOrigin.isPerson(try event(from: 4711)))
    }

    @Test func personActiveNeedsARecentInput() {
        let context = InputContext()
        let second: UInt64 = 1_000_000_000
        #expect(!context.personActive(within: 60, now: 100 * second))    // none yet
        context.lastPersonInputNanos.store(100 * second, ordering: .relaxed)
        #expect(context.personActive(within: 60, now: 159 * second))
        #expect(!context.personActive(within: 60, now: 160 * second))
        #expect(context.personActive(within: 60, now: 99 * second))      // stamped just after `now`
    }
}
