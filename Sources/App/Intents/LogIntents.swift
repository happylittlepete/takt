import AppIntents
import Foundation

/// Shortcuts actions. They run locally inside Takt; nothing leaves the Mac.
struct LogStarterIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Starter"
    static let description = IntentDescription("Logs your usual start, or one starter you name.")
    static let openAppWhenRun = false

    @Parameter(title: "Name", description: "Leave empty to log your usual start.")
    var name: String?

    @Parameter(title: "Amount", description: "Used together with a name.")
    var amount: Double?

    @Parameter(title: "Unit", default: "mg")
    var unit: String

    @Parameter(title: "Minutes ago", default: 0)
    var minutesAgo: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        let time = Date().addingTimeInterval(-Double(max(0, minutesAgo)) * 60)
        guard let name, !name.isEmpty else {
            model.logUsualStarters(time: time)
            return .result(dialog: "Usual start logged")
        }
        let starter = StarterPreset(name: name, amount: amount ?? 0, unit: unit)
        model.logStarters([starter], time: time)
        return .result(dialog: "Logged: \(starter.label)")
    }
}

enum EventKindEntity: String, AppEnum {
    case waningFelt, noStarter, caffeine, sleep, exercise, alcohol, meal, meeting, stress, illness

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Event"
    static let caseDisplayRepresentations: [EventKindEntity: DisplayRepresentation] = [
        .waningFelt: "Feeling it fade",
        .noStarter: "No starter today",
        .caffeine: "Caffeine",
        .sleep: "Sleep",
        .exercise: "Exercise",
        .alcohol: "Alcohol (night before)",
        .meal: "Meal",
        .meeting: "Meetings",
        .stress: "Stress",
        .illness: "Illness",
    ]

    var kind: EventKind { EventKind(rawValue: rawValue) ?? .custom }
}

struct LogEventIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Event"
    static let description = IntentDescription("Logs an event such as coffee, sleep or “Feeling it fade”.")
    static let openAppWhenRun = false

    @Parameter(title: "Event")
    var kind: EventKindEntity

    @Parameter(title: "Amount")
    var quantity: Double?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let k = kind.kind
        AppModel.shared.logEvent(k, quantity: quantity ?? k.defaultQuantity)
        return .result(dialog: "\(k.label) logged")
    }
}

struct TaktShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogStarterIntent(), phrases: ["Log a starter in \(.applicationName)"],
                    shortTitle: "Log Starter", systemImageName: "sunrise")
        AppShortcut(intent: LogEventIntent(), phrases: ["Log an event in \(.applicationName)"],
                    shortTitle: "Log Event", systemImageName: "plus.circle")
    }
}
