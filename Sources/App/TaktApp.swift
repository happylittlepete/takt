import SwiftUI
import UserNotifications

@main
struct TaktApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environment(model)
        } label: {
            MenuBarIconView(icon: model.menuBarIcon)
                .background(WindowOpener())
        }
        .menuBarExtraStyle(.window)

        // The squirrel: one click answers "is everything running?". Can be hidden in
        // Settings; what needs you also shows up behind the Takt icon.
        MenuBarExtra(isInserted: Bindable(model).showSquirrel) {
            HealthView()
                .environment(model)
        } label: {
            Image(nsImage: model.health.state == .attention ? SquirrelGlyph.attention : SquirrelGlyph.normal)
        }
        .menuBarExtraStyle(.window)

        Window("Takt", id: WindowID.companion) {
            CompanionView()
                .environment(model)
        }
        .defaultSize(width: 1000, height: 720)

        Window("Welcome to Takt", id: WindowID.onboarding) {
            OnboardingView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Window("Reaction check", id: WindowID.reactionTest) {
            ReactionTestView()
                .environment(model)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum WindowID {
    static let companion = "companion"
    static let reactionTest = "reaction-test"
    static let onboarding = "onboarding"
}

extension Notification.Name {
    static let taktOpen = Notification.Name("takt.open")
}

/// Lives in the always-present menu bar label, so windows can be opened from
/// outside SwiftUI (deep links, quick entry panel).
private struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onReceive(NotificationCenter.default.publisher(for: .taktOpen)) { note in
                guard let target = note.object as? String else { return }
                NSApp.activate()
                if target == "reaction-check" {
                    openWindow(id: WindowID.reactionTest)
                } else if target == "welcome" {
                    openWindow(id: WindowID.onboarding)
                } else {
                    if let section = CompanionSection.from(path: target) {
                        UserDefaults.standard.set(section.rawValue, forKey: "requestedSection")
                    }
                    openWindow(id: WindowID.companion)
                    NotificationCenter.default.post(name: .taktSection, object: target)
                }
            }
    }
}

extension Notification.Name {
    static let taktSection = Notification.Name("takt.section")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard isOnlyInstance else {
            let alert = NSAlert()
            alert.messageText = "Takt is already running"
            alert.informativeText = "Look for it in the menu bar. After an update, quit it there first, then open the new version."
            NSApp.activate()
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        UNUserNotificationCenter.current().delegate = self
        AppModel.shared.start()
    }

    /// The demo has its own database and may run next to the real app.
    private var isOnlyInstance: Bool {
        guard !AppModel.shared.isDemo, let directory = try? Database.defaultDirectory() else { return true }
        return InstanceLock.acquire(in: directory)
    }

    /// A click on the app icon while Takt runs. The menu bar icon can be out of sight (the
    /// notch, a menu bar manager), so this has to lead somewhere too.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NotificationCenter.default.post(name: .taktOpen, object: AppModel.shared.onboardingDone ? "today" : "welcome")
        return false
    }

    /// takt://today, takt://patterns, … takt://add, takt://reaction-check
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "takt" {
            let target = (url.host() ?? "today").lowercased()
            if target == "add" {
                QuickEntryPanel.shared.show()
            } else {
                NotificationCenter.default.post(name: .taktOpen, object: target)
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        let category = response.notification.request.content.categoryIdentifier
        await MainActor.run {
            let model = AppModel.shared
            if let focus = Reminders.focusValue(for: action) {
                model.logSelfReport(focus: focus)
                return
            }
            switch action {
            case Reminders.actionUsual:
                model.logUsualStarters()
            case Reminders.actionSkipped:
                model.logEvent(.noStarter)
            case Reminders.actionStartCheck,
                 UNNotificationDefaultActionIdentifier where category == Reminders.checkCategory:
                NotificationCenter.default.post(name: .taktOpen, object: "reaction-check")
            case UNNotificationDefaultActionIdentifier where category == Reminders.healthCategory:
                NotificationCenter.default.post(name: .taktOpen, object: "sensors")
            case Reminders.actionSleep:
                if let hours = text.flatMap(Reminders.parseHours) {
                    // Sleep of last night, logged at wake-up time.
                    model.logEvent(.sleep, quantity: hours)
                }
            default:
                break
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner]
    }
}
