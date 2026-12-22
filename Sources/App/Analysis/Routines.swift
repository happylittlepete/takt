import Foundation

/// A stretch of days that start the same way. Answers "did changing how I start
/// the day change anything?": "Caffeine 80 mg since 3 Nov against
/// Caffeine 80 mg + L-theanine 200 mg since 1 Dec".
///
/// Routines are derived from the logged starters, so there is nothing extra to
/// maintain: a change counts once it holds for `minimumDays` logged days.
struct Routine: Sendable, Hashable, Identifiable {
    /// What the day starts with, e.g. "Caffeine 80 mg + L-theanine 200 mg".
    var name: String
    /// Start of the first day of this routine.
    var start: Date
    /// Start of the first day of the next routine; nil for the current one.
    var end: Date?
    var loggedDays: Int

    var id: Date { start }

    var label: String {
        "\(name) since \(start.formatted(.dateTime.day().month(.abbreviated)))"
    }

    func contains(_ day: Date) -> Bool {
        day >= start && (end.map { day < $0 } ?? true)
    }
}

enum RoutineBuilder {
    /// Logged days a new starter or amount must hold before it counts as a routine.
    static let minimumDays = 3

    /// Routines in time order. The first starters of each day decide that day.
    static func build(starters: [Starter], calendar: Calendar = .current) -> [Routine] {
        let byDay = Dictionary(grouping: starters) { calendar.startOfDay(for: $0.time) }
        let firstPerDay = byDay
            .compactMapValues { StarterGroup.build($0).first.map(name) }
            .sorted { $0.key < $1.key }

        // Runs of consecutive logged days with the same start.
        var runs: [Routine] = []
        for (day, name) in firstPerDay {
            if runs.last?.name == name {
                runs[runs.count - 1].loggedDays += 1
            } else {
                runs.append(Routine(name: name, start: day, end: nil, loggedDays: 1))
            }
        }

        // Short runs (one-off deviations) are absorbed into the routine before them.
        var routines: [Routine] = []
        for run in runs {
            if let last = routines.last {
                if last.name == run.name || run.loggedDays < minimumDays {
                    routines[routines.count - 1].loggedDays += run.loggedDays
                    continue
                }
                routines[routines.count - 1].end = run.start
            }
            routines.append(run)
        }
        return routines
    }

    /// Independent of the order in which the starters were logged.
    private static func name(_ group: StarterGroup) -> String {
        group.starters.map(\.label).sorted().joined(separator: " + ")
    }

    /// Start of the current routine, when it began recently enough to matter for
    /// the baseline (otherwise nil: the normal 14-day lookback applies).
    static func currentStart(starters: [Starter], now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let routines = build(starters: starters, calendar: calendar)
        guard routines.count > 1, let current = routines.last else { return nil }
        return current.start > now.addingTimeInterval(-BaselineBuilder.lookbackDays * 86_400) ? current.start : nil
    }
}
