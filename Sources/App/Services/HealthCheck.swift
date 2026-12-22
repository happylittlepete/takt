import Foundation

/// "Is everything running?" in five lines. Pure: facts in, answers out, so every
/// case can be tested without an agent.
struct HealthCheck: Sendable, Equatable {
    enum State: Sendable, Equatable {
        case ok
        /// Not measuring right now, for a normal reason (paused, locked, away).
        case waiting
        /// Will not fix itself.
        case attention
    }

    /// The one button offered next to a line.
    enum Fix: Sendable, Equatable {
        case openWelcome, registerAgent, openLoginItems, requestInputMonitoring
        case resume, openSensors, openNotifications

        var label: String {
            switch self {
            case .openWelcome: "Open the welcome window"
            case .registerAgent: "Register"
            case .openLoginItems: "Open Login Items"
            case .requestInputMonitoring: "Allow Input Monitoring"
            case .resume: "Resume"
            case .openSensors: "Open Sensors & Privacy"
            case .openNotifications: "Open Notifications"
            }
        }
    }

    struct Item: Sendable, Equatable, Identifiable {
        var title: String
        var state: State
        var detail: String
        var fix: Fix?
        var id: String { title }
    }

    struct Facts: Sendable {
        var onboardingDone = true
        var agentRegistered = true
        var agentReachable = true
        var status: AgentStatus?
        var databaseOpen = true
        /// Windows still at the agent right after a sync: saving them did not work.
        var unsavedWindows = 0
        /// Start of the newest stored window.
        var lastWindow: Date?
        /// nil = not known yet.
        var notificationsAllowed: Bool?
    }

    var items: [Item]

    /// The worst line decides.
    var state: State {
        if items.contains(where: { $0.state == .attention }) { return .attention }
        return items.contains { $0.state == .waiting } ? .waiting : .ok
    }

    var title: String {
        switch state {
        case .ok: "Everything is running"
        case .waiting: "Running, with a note"
        case .attention:
            items.filter { $0.state == .attention }.count == 1
                ? "One thing needs you" : "Some things need you"
        }
    }

    /// No stored window for this long is worth a line.
    static let quietAfter: TimeInterval = 60 * 60
    /// A password field is short; blocked for longer means another app holds on to it.
    static let stuckSecureInput: TimeInterval = 30 * 60

    static func evaluate(_ facts: Facts, now: Date = Date()) -> HealthCheck {
        HealthCheck(items: [agent(facts), permission(facts), capture(facts, now: now),
                            data(facts, now: now), reminders(facts)])
    }

    // MARK: Lines

    private static func agent(_ f: Facts) -> Item {
        let title = "Sensor agent"
        if !f.onboardingDone {
            return Item(title: title, state: .attention, detail: "Setup is not finished.", fix: .openWelcome)
        }
        if !f.agentRegistered {
            return Item(title: title, state: .attention, detail: "Not allowed as a Login Item.", fix: .registerAgent)
        }
        if !f.agentReachable {
            return Item(title: title, state: .attention, detail: "Does not answer. Switch TaktAgent off and on.",
                        fix: .openLoginItems)
        }
        return Item(title: title, state: .ok, detail: "Answers.")
    }

    private static func permission(_ f: Facts) -> Item {
        let title = "Input Monitoring"
        guard f.agentReachable, let status = f.status else { return unknown(title) }
        return status.inputPermission
            ? Item(title: title, state: .ok, detail: "Allowed for TaktAgent.")
            : Item(title: title, state: .attention, detail: "Not allowed for TaktAgent.", fix: .requestInputMonitoring)
    }

    private static func capture(_ f: Facts, now: Date) -> Item {
        let title = "Capture"
        guard f.agentReachable, let status = f.status else { return unknown(title) }
        switch status.state {
        case .permissionMissing:
            return Item(title: title, state: .waiting, detail: "Starts once Input Monitoring is allowed.")
        case .paused:
            let until = status.pausedUntil.map { " until \(clock($0, now: now))" } ?? ""
            return Item(title: title, state: .waiting, detail: "Paused\(until).", fix: .resume)
        case .gap:
            if status.gapReason == .secureInput, now.timeIntervalSince(status.since) >= stuckSecureInput {
                return Item(title: title, state: .attention,
                            detail: "Another app has blocked typing capture since \(clock(status.since, now: now)). Password managers are the usual cause: quit and reopen it.")
            }
            return Item(title: title, state: .waiting, detail: "Gap: \(status.gapReason?.label ?? "unknown").")
        case .recording:
            if let sensors = status.sensors, !sensors.keyboard {
                return Item(title: title, state: .waiting, detail: "Recording, but the keyboard sensor is off.",
                            fix: .openSensors)
            }
            return Item(title: title, state: .ok, detail: "Recording since \(clock(status.since, now: now)).")
        }
    }

    private static func data(_ f: Facts, now: Date) -> Item {
        let title = "Data"
        guard f.databaseOpen else {
            return Item(title: title, state: .attention, detail: "The database did not open.", fix: .openSensors)
        }
        if f.unsavedWindows > 0 {
            return Item(title: title, state: .attention, detail: "\(f.unsavedWindows) windows could not be saved.",
                        fix: .openSensors)
        }
        guard let last = f.lastWindow else {
            return Item(title: title, state: .waiting, detail: "The first window arrives after about 15 min of use.")
        }
        let end = last.addingTimeInterval(Config.windowLength)
        if now.timeIntervalSince(end) > quietAfter {
            return Item(title: title, state: .waiting,
                        detail: "Last window from \(clock(last, now: now)). Normal if you were away.")
        }
        return Item(title: title, state: .ok, detail: "Last window from \(clock(last, now: now)), saved.")
    }

    private static func reminders(_ f: Facts) -> Item {
        let title = "Check-in reminders"
        // The welcome window asks for notifications: one first step, not two problems.
        guard f.onboardingDone else { return Item(title: title, state: .waiting, detail: "Part of the setup.") }
        switch f.notificationsAllowed {
        case true?: return Item(title: title, state: .ok, detail: "Notifications are allowed.")
        case false?:
            return Item(title: title, state: .attention,
                        detail: "Notifications are off, so Takt cannot ask you.", fix: .openNotifications)
        case nil: return unknown(title)
        }
    }

    private static func unknown(_ title: String) -> Item {
        Item(title: title, state: .waiting, detail: "Not known yet.")
    }

    private static func clock(_ date: Date, now: Date) -> String {
        date.formatted(date: Calendar.current.isDate(date, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened)
    }
}
