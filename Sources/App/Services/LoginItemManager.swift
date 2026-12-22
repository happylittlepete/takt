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

    var isEnabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        status = service.status
    }

    func register() {
        do {
            try service.register()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    func unregister() async {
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
