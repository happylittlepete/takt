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

/// For a Focus mode or a keyboard shortcut: camera on for deep work, off for the rest.
struct SwitchCameraIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Camera"
    static let description = IntentDescription("Switches Takt's camera measurements on or off.")
    static let openAppWhenRun = false

    @Parameter(title: "On", default: true)
    var on: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        await model.setCameraEnabled(on)
        guard model.agentReachable else { return .result(dialog: "The sensor agent does not answer") }
        return .result(dialog: model.cameraConfig.isOn ? "Camera on" : "Camera off")
    }
}

struct PauseCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Capture"
    static let description = IntentDescription("Pauses or resumes all of Takt's sensors.")
    static let openAppWhenRun = false

    @Parameter(title: "Pause", default: true)
    var pause: Bool

    @Parameter(title: "Minutes", description: "Leave empty to pause until you resume.")
    var minutes: Int?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        let until = pause ? minutes.map { Date().addingTimeInterval(Double(max(1, $0)) * 60) } : nil
        await model.setPaused(pause, until: until)
        return .result(dialog: "\(model.statusText)")
    }
}

struct TaktShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogStarterIntent(), phrases: ["Log a starter in \(.applicationName)"],
                    shortTitle: "Log Starter", systemImageName: "sunrise")
        AppShortcut(intent: LogEventIntent(), phrases: ["Log an event in \(.applicationName)"],
                    shortTitle: "Log Event", systemImageName: "plus.circle")
        AppShortcut(intent: SwitchCameraIntent(), phrases: ["Switch the camera in \(.applicationName)"],
                    shortTitle: "Switch Camera", systemImageName: "camera")
        AppShortcut(intent: PauseCaptureIntent(), phrases: ["Pause \(.applicationName)"],
                    shortTitle: "Pause Capture", systemImageName: "pause.circle")
    }
}
