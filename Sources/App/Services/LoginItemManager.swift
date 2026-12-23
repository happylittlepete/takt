import Foundation
import Observation
import ServiceManagement

/// Registers the sensor agent with launchd (SMAppService), and Takt itself if you want it
/// to open at login. Both show up under System Settings › General › Login Items and can be
/// switched off there.
@MainActor
@Observable
final class LoginItemManager {
    private let service = SMAppService.agent(plistName: Config.agentLaunchdPlistName)
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var lastError: String?
    /// Takt itself, not the agent: without it there are no windows fetched, no questions
    /// and no warnings after a restart, although the agent goes on recording.
    private(set) var opensAtLogin = false

    /// You unregistered the agent. Takt then does not register it again on its own.
    private(set) var isSwitchedOff = UserDefaults.standard.bool(forKey: "agentSwitchedOff") {
        didSet { UserDefaults.standard.set(isSwitchedOff, forKey: "agentSwitchedOff") }
    }

    var isEnabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        status = service.status
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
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
