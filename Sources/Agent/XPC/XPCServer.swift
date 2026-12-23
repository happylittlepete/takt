import Foundation

/// Mach service for the main app. Only the main app, signed by the same team,
/// may connect (code-signing requirement enforced by the system).
final class XPCServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let listener: NSXPCListener
    private let service: AgentService
    private let lock = NSLock()
    private var connections: [ObjectIdentifier: NSXPCConnection] = [:]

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
        connection.remoteObjectInterface = NSXPCInterface(with: AgentObserverXPC.self)
        let id = ObjectIdentifier(connection)
        connection.invalidationHandler = { [weak self] in
            self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
        }
        lock.withLock { connections[id] = connection }
        connection.resume()
        return true
    }

    /// Pushes the status to the app, if it is connected.
    func broadcast(_ status: AgentStatus) {
        let open = lock.withLock { Array(connections.values) }
        guard !open.isEmpty else { return }
        let data = XPCCoding.encode(status)
        for connection in open {
            (connection.remoteObjectProxyWithErrorHandler { @Sendable _ in } as? AgentObserverXPC)?.statusChanged(data)
        }
    }
}

/// Exported object. Every call hops to the main actor where the controller lives.
final class AgentService: NSObject, SensorAgentXPC, @unchecked Sendable {
    private let controller: AgentController

    init(controller: AgentController) {
        self.controller = controller
    }

    func fetchStatus(reply: @escaping @Sendable (Data) -> Void) {
        Task { @MainActor in
            controller.recheckPermission()
            reply(XPCCoding.encode(controller.status))
        }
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

    func cameraPreview(seconds: Double, reply: @escaping @Sendable (Data?) -> Void) {
        Task { @MainActor in
            controller.cameraPreview(seconds: seconds) { reply(XPCCoding.encode($0)) }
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
            controller.discardAll()
            reply()
        }
    }
}
