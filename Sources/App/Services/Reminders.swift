import Foundation
import UserNotifications

/// Local notifications only: check-in questions at fixed times, the morning check
/// ("Log usual start" / "Not today" + sleep) and the midday question if no starter was logged.
enum Reminders {
    static let focusCategory = "takt.focus"
    static let morningCategory = "takt.morning"
    static let noonCategory = "takt.noon"
    static let checkCategory = "takt.check"
    static let healthCategory = "takt.health"

    static let focusPrefix = "focus."
    static let actionUsual = "starter.usual"
    static let actionSkipped = "starter.skipped"
    static let actionSleep = "morning.sleep"
    static let actionStartCheck = "check.start"
    static let actionSkipCheck = "check.skip"
    static let morningID = "takt.morning.daily"
    static let noonID = "takt.noon.today"
    static let weeklyID = "takt.weekly"
    static let checkID = "takt.check.offer"

    struct Settings: Sendable, Equatable {
        var focusHours: [Int]
        var morningEnabled: Bool
        var morningHour: Int
        var morningMinute: Int
        var noonEnabled: Bool
        var noonHour: Int
    }

    /// Whether notifications may be shown. Never prompts.
    static func allowed() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    static func configure(_ settings: Settings) async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return }

        let focusActions = (1...5).map { value in
            UNNotificationAction(identifier: "\(focusPrefix)\(value)", title: "\(value)", options: [])
        }
        let usual = UNNotificationAction(identifier: actionUsual, title: "Log usual start", options: [])
        let skipped = UNNotificationAction(identifier: actionSkipped, title: "Not today", options: [])
        let sleep = UNTextInputNotificationAction(
            identifier: actionSleep, title: "Log sleep …", options: [],
            textInputButtonTitle: "Save", textInputPlaceholder: "Hours, e.g. 7.5")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: focusCategory, actions: focusActions, intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: morningCategory, actions: [usual, skipped, sleep], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: noonCategory, actions: [usual, skipped], intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: checkCategory,
                actions: [
                    UNNotificationAction(identifier: actionStartCheck, title: "Start", options: [.foreground]),
                    UNNotificationAction(identifier: actionSkipCheck, title: "Skip", options: []),
                ],
                intentIdentifiers: [], options: []),
        ])

        center.removePendingNotificationRequests(withIdentifiers: (0...23).map(focusID) + [morningID])
        for hour in settings.focusHours {
            let content = UNMutableNotificationContent()
            content.title = "How focused are you right now?"
            content.body = "1 = not at all, 5 = fully there"
            content.categoryIdentifier = focusCategory
            let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour, minute: 0), repeats: true)
            try? await center.add(UNNotificationRequest(identifier: focusID(hour), content: content, trigger: trigger))
        }
        if settings.morningEnabled {
            let content = UNMutableNotificationContent()
            content.title = "Good morning"
            content.body = "How does today start? You can also log your sleep."
            content.categoryIdentifier = morningCategory
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: DateComponents(hour: settings.morningHour, minute: settings.morningMinute), repeats: true)
            try? await center.add(UNNotificationRequest(identifier: morningID, content: content, trigger: trigger))
        }
    }

    /// Gentle midday question, posted by the app only when no starter and no
    /// "Not today" was logged today.
    static func postNoonQuestion() async {
        let content = UNMutableNotificationContent()
        content.title = "How did today start?"
        content.body = "Nothing logged yet."
        content.categoryIdentifier = noonCategory
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: noonID, content: content, trigger: nil))
    }

    /// "Your week in three sentences", posted by the app on Sunday evening.
    static func postWeeklyReview(body: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Your week"
        content.body = body
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: weeklyID, content: content, trigger: nil))
    }

    /// Offers a 1-minute reaction check at an informative moment (right after a
    /// starter, or after "Feeling it fade"). One tap to start, one to skip.
    static func offerReactionCheck(reason: String) async {
        let content = UNMutableNotificationContent()
        content.title = "1-minute reaction check?"
        content.body = reason
        content.categoryIdentifier = checkCategory
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: checkID, content: content, trigger: nil))
    }

    /// Something Takt should measure is not being measured. A click opens Sensors & Privacy.
    static func postWarning(id: String, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = healthCategory
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: warningID(id), content: content, trigger: nil))
    }

    /// It works again: an old warning would only confuse.
    static func withdrawWarnings(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids.map(warningID))
    }

    private static func warningID(_ id: String) -> String { "\(healthCategory).\(id)" }

    static func clearStarterQuestions() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [noonID, morningID])
    }

    static func focusValue(for actionIdentifier: String) -> Int? {
        guard actionIdentifier.hasPrefix(focusPrefix),
              let value = Int(actionIdentifier.dropFirst(focusPrefix.count)),
              (1...5).contains(value) else { return nil }
        return value
    }

    /// "7,5" or "7.5" → 7.5
    static func parseHours(_ text: String) -> Double? {
        let cleaned = text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let v = Double(cleaned.split(separator: " ").first.map(String.init) ?? cleaned), (0...24).contains(v) else { return nil }
        return v
    }

    private static func focusID(_ hour: Int) -> String { "takt.focus.\(hour)" }
}
