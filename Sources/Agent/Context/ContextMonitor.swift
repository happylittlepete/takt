import AppKit

/// Event-driven context: frontmost app category, sleep, lock, user switch. No polling.
@MainActor
final class ContextMonitor {
    enum Event {
        case willSleep, didWake
        case screenLocked, screenUnlocked
        case sessionResigned, sessionActivated
    }

    var onEvent: ((Event) -> Void)?
    /// Frontmost program changed. Which program is never passed on.
    var onAppSwitch: (() -> Void)?
    private var lastFrontmostPID: pid_t?
    private let context: InputContext
    private var tokens: [NSObjectProtocol] = []

    init(context: InputContext) {
        self.context = context
    }

    func start() {
        updateFrontmost(NSWorkspace.shared.frontmostApplication)

        let center = NSWorkspace.shared.notificationCenter
        observe(center, NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.updateFrontmost(app)
            if let pid = app?.processIdentifier, pid != self?.lastFrontmostPID {
                self?.lastFrontmostPID = pid
                self?.onAppSwitch?()
            }
        }
        observe(center, NSWorkspace.willSleepNotification) { [weak self] _ in self?.onEvent?(.willSleep) }
        observe(center, NSWorkspace.didWakeNotification) { [weak self] _ in self?.onEvent?(.didWake) }
        observe(center, NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in self?.onEvent?(.sessionResigned) }
        observe(center, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in self?.onEvent?(.sessionActivated) }

        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { [weak self] _ in self?.onEvent?(.screenLocked) }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { [weak self] _ in self?.onEvent?(.screenUnlocked) }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ handler: @escaping @MainActor (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { note in
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { handler(note) }
        }
        tokens.append(token)
    }

    private func updateFrontmost(_ app: NSRunningApplication?) {
        let category = AppCategoryClassifier.category(for: app?.bundleIdentifier)
        context.appCategory.store(category.rawValue, ordering: .relaxed)
    }
}
