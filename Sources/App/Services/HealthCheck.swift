import Foundation

/// "Is everything running?" in five lines, six with the camera on. Pure: facts in, answers out, so every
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
        case resume, openSensors, openNotifications, restartAgent, openCamera, calibrate

        var label: String {
            switch self {
            case .openWelcome: "Open the welcome window"
            case .registerAgent: "Register"
            case .openLoginItems: "Open Login Items"
            case .requestInputMonitoring: "Allow Input Monitoring"
            case .resume: "Resume"
            case .openSensors: "Open Sensors & Privacy"
            case .openNotifications: "Open Notifications"
            case .restartAgent: "Restart it"
            case .openCamera: "Open Camera settings"
            case .calibrate: "Calibrate (15 s)"
            }
        }
    }

    /// Worth a notification, because you would not notice otherwise.
    struct Alert: Sendable, Equatable {
        /// Stable while the cause stays the same.
        var id: String
        var title: String
        /// Has to last this long first. Zero where the agent has already waited.
        var after: TimeInterval = 10 * 60
    }

    struct Item: Sendable, Equatable, Identifiable {
        var title: String
        var state: State
        var detail: String
        var fix: Fix?
        var alert: Alert? = nil
        var id: String { title }
    }

    struct Facts: Sendable {
        var onboardingDone = true
        var agentRegistered = true
        /// You unregistered it yourself: nothing to warn about.
        var agentSwitchedOff = false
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
        HealthCheck(items: [agent(facts), permission(facts), capture(facts, now: now), camera(facts, now: now),
                            data(facts, now: now), reminders(facts)].compactMap { $0 })
    }

    // MARK: Lines

    private static func agent(_ f: Facts) -> Item {
        let title = "Sensor agent"
        if !f.onboardingDone {
            return Item(title: title, state: .attention, detail: "Setup is not finished.", fix: .openWelcome)
        }
        let alert = f.agentSwitchedOff ? nil : Alert(id: "agent", title: "Takt is not measuring")
        if !f.agentRegistered {
            return Item(title: title, state: .attention, detail: "Not allowed as a Login Item.", fix: .registerAgent,
                        alert: alert)
        }
        if !f.agentReachable {
            return Item(title: title, state: .attention, detail: "Does not answer. Switch TaktAgent off and on.",
                        fix: .openLoginItems, alert: alert)
        }
        if let status = f.status, (status.protocolVersion ?? 1) != Config.agentProtocolVersion {
            return Item(title: title, state: .attention, detail: "Still the version from before the update.",
                        fix: .restartAgent)
        }
        return Item(title: title, state: .ok, detail: "Answers.")
    }

    private static func permission(_ f: Facts) -> Item {
        let title = "Input Monitoring"
        guard f.agentReachable, let status = f.status else { return unknown(title) }
        return status.inputPermission
            ? Item(title: title, state: .ok, detail: "Allowed for TaktAgent.")
            : Item(title: title, state: .attention, detail: "Not allowed for TaktAgent.", fix: .requestInputMonitoring,
                   alert: Alert(id: "permission", title: "Takt is not measuring"))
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

    /// Only while the camera is switched on: off is a choice, not a state to report.
    private static func camera(_ f: Facts, now: Date) -> Item? {
        let title = "Camera"
        guard f.agentReachable, let status = f.status, status.camera?.isOn == true else { return nil }
        switch status.cameraProblem {
        case .notAllowed?:
            return Item(title: title, state: .attention, detail: "Not allowed for TaktAgent.", fix: .openCamera,
                        alert: Alert(id: "camera.access", title: "The camera cannot measure"))
        case .noCamera?:
            return Item(title: title, state: .attention, detail: "No built-in camera found.", fix: .openSensors,
                        alert: Alert(id: "camera.missing", title: "The camera cannot measure"))
        default: break
        }
        if let reason = status.cameraPauseReason, reason.isIntended {
            return Item(title: title, state: .waiting, detail: "Waiting: \(reason.label).")
        }
        if status.cameraPauseReason == .externalDisplay {
            return Item(title: title, state: .attention,
                        detail: "Paused: Takt does not know yet where your external display is.", fix: .calibrate,
                        alert: Alert(id: "camera.display", title: "The camera needs a calibration"))
        }
        if let trouble = status.cameraTrouble, trouble.isCurrent(now) {
            return item(title, trouble, now: now)
        }
        if let problem = status.cameraProblem {
            return Item(title: title, state: .waiting, detail: "Last try: \(problem.label).")
        }
        if status.cameraSampling { return Item(title: title, state: .ok, detail: "Measuring now.") }
        if let reason = status.cameraPauseReason {
            return Item(title: title, state: .waiting, detail: "Waiting: \(reason.label).")
        }
        if let last = status.lastCameraMeasurement {
            let how = switch last.withEyes {
            case true?: ", with head and eyes"
            case false?: ", with the angle of your head only"
            case nil: ""
            }
            return Item(title: title, state: .ok, detail: "Last measurement \(clock(last.time, now: now))\(how).")
        }
        return Item(title: title, state: .ok, detail: "On. The first measurement comes with your next input.")
    }

    private static func item(_ title: String, _ trouble: CameraTrouble, now: Date) -> Item {
        let since = clock(trouble.since, now: now)
        let (headline, detail, fix): (String, String, Fix) = switch trouble.kind {
        case .eyesUnreadable:
            ("Takt cannot read your eyes",
             "Eyes not readable since \(since), only the angle of your head counts. Light from the front helps. With glasses, calibrate again: Takt then settles for your head if it has to.",
             .calibrate)
        case .noFace:
            ("The camera does not see you", "No face in view since \(since). Check the lid and where the camera points.",
             .openSensors)
        case .tooDark:
            ("Too dark for the camera", "Too dark since \(since), or the camera is covered.", .openSensors)
        case .noPictures:
            ("The camera sends no pictures", "No pictures since \(since). Is the lid open?", .openSensors)
        case .noAnswer:
            ("The camera does not answer", "The camera service has not answered since \(since).", .restartAgent)
        }
        return Item(title: title, state: .attention, detail: detail, fix: fix,
                    alert: Alert(id: "camera.\(trouble.kind.rawValue)", title: headline, after: 0))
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
