import Foundation
import Testing

struct MacRestTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func overnightLockThenSleepIsOneRestWindow() {
        let gaps = [
            Gap(id: UUID(), start: at(14, 23, 10), end: at(14, 23, 40), reason: .screenLocked),
            Gap(id: UUID(), start: at(14, 23, 42), end: at(15, 7, 10), reason: .sleep),
        ]
        let rest = MacRest.hoursByDay(gaps: gaps, calendar: calendar)
        let hours = try! #require(rest[calendar.startOfDay(for: at(15, 8))])
        #expect(abs(hours - 8.0) < 0.01)
    }

    @Test func daytimeGapsAreNotRest() {
        let gaps = [Gap(id: UUID(), start: at(15, 12), end: at(15, 16), reason: .sleep)]
        #expect(MacRest.hoursByDay(gaps: gaps, calendar: calendar).isEmpty)
    }

    @Test func secureInputIsNotRest() {
        let gaps = [Gap(id: UUID(), start: at(14, 23), end: at(15, 7), reason: .secureInput)]
        #expect(MacRest.hoursByDay(gaps: gaps, calendar: calendar).isEmpty)
    }
}
