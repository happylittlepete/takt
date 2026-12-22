import Foundation

/// Mach service for the main app. Only the main app, signed by the same team,
/// may connect (code-signing requirement enforced by the system).
final class XPCServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let listener: NSXPCListener
    private let service: AgentService

    @MainActor
    init(controller: AgentController) {
        listener = NSXPCListener(machServiceName: Config.agentMachServiceName)
        service = AgentService(controller: controller)
        super.init()
        listener.setConnectionCodeSigningRequirement(Config.codeSigningRequirement(for: Config.appBundleID))
        listener.delegate = self
    }

    func resume() {
        listener.resume()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: SensorAgentXPC.self)
        connection.exportedObject = service
        connection.resume()
        return true
    }
}

/// Exported object. Every call hops to the main actor where the controller lives.
final class AgentService: NSObject, SensorAgentXPC, @unchecked Sendable {
    private let controller: AgentController

    init(controller: AgentController) {
        self.controller = controller
    }

    func fetchStatus(reply: @escaping @Sendable (Data) -> Void) {
        Task { @MainActor in reply(XPCCoding.encode(controller.status)) }
    }

    func fetchPendingBatches(reply: @escaping @Sendable (Data) -> Void) {
        Task { @MainActor in reply(XPCCoding.encode(controller.outbox.pending())) }
    }

    func acknowledgeBatches(_ ids: Data, reply: @escaping @Sendable () -> Void) {
        let decoded = XPCCoding.decode([UUID].self, from: ids) ?? []
        Task { @MainActor in
            controller.outbox.acknowledge(Set(decoded))
            reply()
        }
    }

    func setPause(_ request: Data, reply: @escaping @Sendable () -> Void) {
        let decoded = XPCCoding.decode(PauseRequest.self, from: request)
        Task { @MainActor in
            if let decoded { controller.setPaused(decoded.paused, until: decoded.until) }
            reply()
        }
    }

    func setCameraConfig(_ config: Data, reply: @escaping @Sendable () -> Void) {
        let decoded = XPCCoding.decode(CameraConfig.self, from: config)
        Task { @MainActor in
            if let decoded { controller.setCameraConfig(decoded) }
            reply()
        }
    }

    func setSensors(_ settings: Data, reply: @escaping @Sendable () -> Void) {
        let decoded = XPCCoding.decode(SensorSettings.self, from: settings)
        Task { @MainActor in
            if let decoded { controller.setSensors(decoded) }
            reply()
        }
    }

    func cameraPreview(reply: @escaping @Sendable (Data?) -> Void) {
        Task { @MainActor in
            controller.cameraPreview { preview in reply(preview.map { XPCCoding.encode($0) }) }
        }
    }

    func setCameraEnabled(_ enabled: Bool, reply: @escaping @Sendable () -> Void) {
        Task { @MainActor in
            controller.setCameraEnabled(enabled)
            reply()
        }
    }

    func requestInputMonitoringAccess(reply: @escaping @Sendable (Bool) -> Void) {
        Task { @MainActor in reply(controller.requestInputMonitoringAccess()) }
    }

    func discardPendingData(reply: @escaping @Sendable () -> Void) {
        Task { @MainActor in
            controller.outbox.removeAll()
            reply()
        }
    }
}
