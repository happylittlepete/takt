import Foundation

/// Detects unclean exits (crash, kill) so launchd restarts are recorded as gaps.
enum RunMarker {
    private static let runningKey = "runMarker.running"
    private static let checkpointKey = "runMarker.checkpoint"

    /// Returns the gap caused by a previous unclean exit, if any, and marks this run as started.
    static func begin(now: Date = Date()) -> Gap? {
        let defaults = UserDefaults.standard
        var gap: Gap?
        if defaults.bool(forKey: runningKey),
           let checkpoint = defaults.object(forKey: checkpointKey) as? Date,
           now.timeIntervalSince(checkpoint) > 1 {
            gap = Gap(id: UUID(), start: checkpoint, end: now, reason: .agentRestart)
        }
        defaults.set(true, forKey: runningKey)
        defaults.set(now, forKey: checkpointKey)
        return gap
    }

    static func checkpoint(_ date: Date = Date()) {
        UserDefaults.standard.set(date, forKey: checkpointKey)
    }

    static func end() {
        UserDefaults.standard.set(false, forKey: runningKey)
    }
}
