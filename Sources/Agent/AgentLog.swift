import os

/// Operational logging only. Never log metrics, categories or anything input-derived.
/// Nothing is logged from the event tap callback.
enum AgentLog {
    static let lifecycle = Logger(subsystem: Config.agentBundleID, category: "lifecycle")
    static let storage = Logger(subsystem: Config.agentBundleID, category: "storage")
    static let camera = Logger(subsystem: Config.agentBundleID, category: "camera")
    static let xpc = Logger(subsystem: Config.agentBundleID, category: "xpc")
}
