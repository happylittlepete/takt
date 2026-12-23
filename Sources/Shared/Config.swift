import Foundation

/// Identifiers shared by all three processes.
enum Config {
    static let appBundleID = "io.github.happylittlepete.takt"
    static let agentBundleID = "io.github.happylittlepete.takt.agent"
    static let visionServiceBundleID = "io.github.happylittlepete.takt.agent.vision"
    static let agentLaunchdPlistName = "io.github.happylittlepete.takt.agent.plist"

    /// Injected at build time: Info.plist key `TaktTeamID = $(DEVELOPMENT_TEAM)`.
    static let teamID: String = (Bundle.main.object(forInfoDictionaryKey: "TaktTeamID") as? String) ?? ""

    /// For example "0.2 (41)".
    static let version: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }()

    /// Must match `$(TeamIdentifierPrefix)io.github.happylittlepete.takt` in the entitlements.
    static var appGroupID: String { "\(teamID).io.github.happylittlepete.takt" }

    /// Mach service published by launchd for the agent. Prefixed with the app group so
    /// the sandboxed main app may look it up. Must match the launchd plist.
    static var agentMachServiceName: String { "\(appGroupID).agent" }

    /// Raised whenever app and agent have to match. After an update the old agent keeps
    /// running; the app sees the lower number and restarts it.
    static let agentProtocolVersion = 5

    /// Length of one analysis window.
    static let windowLength: TimeInterval = 15 * 60
    /// How often the agent moves events from the ring buffer into accumulators.
    static let drainInterval: TimeInterval = 60
    /// Opened in the browser by "Check for updates". Takt itself never goes online.
    static let releasesURL = URL(string: "https://github.com/happylittlepete/takt/releases")!

    static let keychainService = "io.github.happylittlepete.takt"

    /// Code-signing requirement for the peer of an XPC connection:
    /// same team, exact bundle identifier, Apple-issued certificate chain.
    static func codeSigningRequirement(for identifier: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }
}
