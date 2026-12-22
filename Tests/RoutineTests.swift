import Foundation
import Testing

struct RoutineTests {
    private let calendar = Calendar(identifier: .gregorian)
    private let start = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 2))!

    /// `count` days in a row, each starting at 8:00 with all `presets`.
    private func starters(_ plan: [(count: Int, presets: [StarterPreset])]) -> [Starter] {
        var result: [Starter] = []
        var day = 0
        for (count, presets) in plan {
            for _ in 0..<count {
                let time = calendar.date(byAdding: .day, value: day, to: start)!.addingTimeInterval(8 * 3600)
                result += presets.map {
                    Starter(id: UUID(), time: time, name: $0.name, amount: $0.amount, unit: $0.unit)
                }
                day += 1
            }
        }
        return result
    }

    private let coffee = StarterPreset(name: "Caffeine", amount: 80)
    private let theanine = StarterPreset(name: "L-theanine", amount: 200)

    @Test func changedAmountStartsANewRoutine() {
        let more = StarterPreset(name: "Caffeine", amount: 120)
        let routines = RoutineBuilder.build(starters: starters([(10, [coffee]), (8, [more])]), calendar: calendar)
        #expect(routines.map(\.name) == ["Caffeine 80 mg", "Caffeine 120 mg"])
        #expect(routines[0].end == routines[1].start)
        #expect(routines[1].loggedDays == 8)
    }

    @Test func addingASecondStarterStartsANewRoutine() {
        let routines = RoutineBuilder.build(starters: starters([(5, [coffee]), (5, [theanine, coffee])]), calendar: calendar)
        #expect(routines.map(\.name) == ["Caffeine 80 mg", "Caffeine 80 mg + L-theanine 200 mg"])
    }

    @Test func oneOffDeviationIsAbsorbed() {
        let routines = RoutineBuilder.build(starters: starters([(5, [coffee]), (1, [theanine]), (5, [coffee])]),
                                            calendar: calendar)
        #expect(routines.count == 1)
        #expect(routines[0].loggedDays == 11)
    }

    @Test func experimentComparesTheLastTwoRoutines() {
        var setup = ExperimentSetup()
        setup.preset = .routines
        setup.routines = RoutineBuilder.build(starters: starters([(10, [coffee]), (8, [theanine])]), calendar: calendar)
        let early = DayRecord(day: start, points: [], starters: starters([(1, [coffee])]), noStarter: false, sleepHours: nil,
                              caffeineMg: 0, afternoonCaffeine: false, waningFeltHours: nil, cameraUsed: false,
                              focusMean: nil, pvtLapses: nil, pvtMedianMs: nil, weekday: 2)
        var late = early
        late.day = calendar.date(byAdding: .day, value: 12, to: start)!
        #expect(setup.assign(early) == true)
        #expect(setup.assign(late) == false)
    }
}

struct StarterTests {
    private let morning = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func startersCloseTogetherFormOneGroup() {
        func at(_ minutes: Double, _ name: String) -> Starter {
            Starter(id: UUID(), time: morning.addingTimeInterval(minutes * 60), name: name, amount: 0)
        }
        let groups = StarterGroup.build([at(300, "Tea"), at(20, "Walk"), at(0, "Coffee")])
        #expect(groups.map(\.label) == ["Coffee + Walk", "Tea"])
    }

    @Test func labelsWorkForAnything() {
        #expect(StarterPreset(name: "Morning walk", amount: 20, unit: "min").label == "Morning walk 20 min")
        #expect(StarterPreset(name: "Cold shower", amount: 0).label == "Cold shower")
        #expect(StarterPreset(name: " ", amount: 0).label == "Starter")
    }

    @Test func caffeineAsAStarterCountsTowardsTheDay() throws {
        let events = [
            LogEvent(time: morning, kind: .starter, quantity: 80, name: "Caffeine"),
            LogEvent(time: morning, kind: .starter, quantity: 200, name: "L-theanine"),
            LogEvent(time: morning.addingTimeInterval(60), kind: .caffeine, quantity: 40),
        ]
        let day = try #require(DayBuilder.build(points: [], events: events, selfReports: [], reactionTests: [],
                                                cameraWindows: []).first)
        #expect(day.caffeineMg == 120)
    }

    @Test func entriesRoundTrip() throws {
        let event = LogEvent(time: morning, kind: .starter, quantity: 1, name: "Green tea", amountUnit: "cup")
        let decoded = try JSONDecoder().decode(LogEvent.self, from: JSONEncoder().encode(event))
        #expect(decoded == event)
    }

    /// Entries written by early versions must stay readable.
    @Test func readsEntriesFromEarlyVersions() throws {
        let id = UUID().uuidString
        let old = #"[{"id":"\#(id)","time":0,"kind":"intake","quantity":80,"preparation":"Caffeine"},"#
            + #"{"id":"\#(id)","time":0,"kind":"noMedication"}]"#
        let events = try JSONDecoder().decode([LogEvent].self, from: Data(old.utf8))
        #expect(events[0].title == "Caffeine 80 mg")
        #expect(events[1].kind == .noStarter)
    }
}
