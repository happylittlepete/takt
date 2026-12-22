import Foundation

/// Whatever starts your day: coffee, tea, L-theanine, a walk, a cold shower,
/// anything you want to compare your rhythm against. Takt does not know or care
/// what it is. It only uses the time, and tells routines apart by name and amount.
///
/// `Starter` is the analysis view of a `.starter` event (see `LogEvent.asStarter`).
struct Starter: Codable, Sendable, Identifiable, Hashable {
    var id: UUID
    var time: Date
    var name: String
    /// 0 = logged without an amount.
    var amount: Double
    var unit: String = StarterUnit.standard

    var label: String { StarterText.label(name: name, amount: amount, unit: unit) }

    /// Caffeine from a starter counts towards the day's caffeine.
    var caffeineMg: Double {
        guard unit == StarterUnit.standard, name.lowercased().contains("caffeine") else { return 0 }
        return amount
    }
}

/// One line of "your usual start", logged with a single click.
struct StarterPreset: Codable, Sendable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var amount: Double
    var unit: String = StarterUnit.standard

    var label: String { StarterText.label(name: name, amount: amount, unit: unit) }
    var isNamed: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Offered in the "Add" menu. Examples only: any name works.
    static let suggestions: [StarterPreset] = [
        .init(name: "Caffeine", amount: 80),
        .init(name: "L-theanine", amount: 200),
        .init(name: "Green tea", amount: 1, unit: "cup"),
        .init(name: "Morning walk", amount: 20, unit: "min"),
    ]
}

enum StarterUnit {
    static let standard = "mg"
    static let all = ["mg", "g", "ml", "cup", "min", "×"]
}

enum StarterText {
    static let unnamed = "Starter"

    static func label(name: String, amount: Double, unit: String) -> String {
        let shown = name.trimmingCharacters(in: .whitespaces).isEmpty ? unnamed : name
        return amount > 0 ? "\(shown) \(amount.formatted()) \(unit)" : shown
    }
}

/// Starters logged close together belong to one start of the day
/// ("Caffeine 80 mg + L-theanine 200 mg").
struct StarterGroup: Sendable, Identifiable, Hashable {
    static let window: TimeInterval = 30 * 60

    var starters: [Starter]

    var id: UUID { starters[0].id }
    var time: Date { starters[0].time }
    var label: String { starters.map(\.label).joined(separator: " + ") }

    static func build(_ starters: [Starter]) -> [StarterGroup] {
        var groups: [StarterGroup] = []
        for starter in starters.sorted(by: { ($0.time, $0.name) < ($1.time, $1.name) }) {
            if let first = groups.last?.time, starter.time.timeIntervalSince(first) <= window {
                groups[groups.count - 1].starters.append(starter)
            } else {
                groups.append(StarterGroup(starters: [starter]))
            }
        }
        return groups
    }
}
