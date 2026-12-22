import Foundation
import Observation
import ServiceManagement

/// Registers the sensor agent with launchd (SMAppService). It then shows up under
/// System Settings › General › Login Items and can be switched off there.
@MainActor
@Observable
final class LoginItemManager {
    private let service = SMAppService.agent(plistName: Config.agentLaunchdPlistName)
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var lastError: String?

    /// You unregistered the agent. Takt then does not register it again on its own.
    private(set) var isSwitchedOff = UserDefaults.standard.bool(forKey: "agentSwitchedOff") {
        didSet { UserDefaults.standard.set(isSwitchedOff, forKey: "agentSwitchedOff") }
    }

    var isEnabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        status = service.status
    }

    func register() {
        isSwitchedOff = false
        do {
            try service.register()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    func unregister() async {
        isSwitchedOff = true
        await stop()
    }

    /// After an update the old agent keeps running until launchd starts it anew.
    func restart() async {
        await stop()
        register()
    }

    private func stop() async {
        do {
            try await service.unregister()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
