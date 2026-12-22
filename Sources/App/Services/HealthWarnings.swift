import Foundation

/// Decides which health lines become a notification: only what lasts, and each at most
/// once a day. Pure; `AppModel` posts and withdraws.
struct HealthWarnings: Codable, Sendable, Equatable {
    static let repeatAfter: TimeInterval = 24 * 3600

    /// Since when a line has been needing you, by alert id. Not kept across launches.
    private var firstSeen: [String: Date] = [:]
    private var warned: [String: Date] = [:]

    private enum CodingKeys: String, CodingKey { case warned }

    /// - Returns: lines to announce now, and alert ids whose notification is out of date.
    mutating func update(_ items: [HealthCheck.Item], now: Date) -> (post: [HealthCheck.Item], withdraw: [String]) {
        let current = items.filter { $0.alert != nil }
        let ids = Set(current.compactMap(\.alert?.id))
        firstSeen = firstSeen.filter { ids.contains($0.key) }
        let withdraw = warned.keys.filter { !ids.contains($0) }.sorted()
        warned = warned.filter { now.timeIntervalSince($0.value) < Self.repeatAfter }

        var post: [HealthCheck.Item] = []
        for item in current {
            guard let alert = item.alert else { continue }
            let since = firstSeen[alert.id] ?? now
            firstSeen[alert.id] = since
            guard warned[alert.id] == nil, now.timeIntervalSince(since) >= alert.after else { continue }
            warned[alert.id] = now
            post.append(item)
        }
        return (post, withdraw)
    }
}
