import Foundation

/// XPC client for the sensor agent. Verifies the agent's code signature.
@MainActor
final class AgentClient {
    /// The agent pushed a new status.
    var onStatus: ((AgentStatus) -> Void)?
    /// The agent quit or crashed while connected. launchd starts it again on the next call.
    var onInterruption: (() -> Void)?

    /// Long enough for launchd to start the agent on demand.
    static let timeout: TimeInterval = 5

    private var connection: NSXPCConnection?

    func status() async -> AgentStatus? {
        await call(default: nil) { proxy, done in
            proxy.fetchStatus { data in done(XPCCoding.decode(AgentStatus.self, from: data)) }
        }
    }

    /// The oldest batches; ask again after acknowledging until none are left.
    func pendingBatches() async -> [WindowBatch] {
        await call(default: [], timeout: 30) { proxy, done in
            proxy.fetchPendingBatches { data in done(XPCCoding.decode([WindowBatch].self, from: data) ?? []) }
        }
    }

    func acknowledge(_ ids: [UUID]) async {
        let payload = XPCCoding.encode(ids)
        await call(default: ()) { proxy, done in
            proxy.acknowledgeBatches(payload) { done(()) }
        }
    }

    func setPause(_ paused: Bool, until: Date?) async {
        let payload = XPCCoding.encode(PauseRequest(paused: paused, until: until))
        await call(default: ()) { proxy, done in proxy.setPause(payload) { done(()) } }
    }

    func setCameraConfig(_ config: CameraConfig) async {
        let payload = XPCCoding.encode(config)
        await call(default: ()) { proxy, done in proxy.setCameraConfig(payload) { done(()) } }
    }

    func setSensors(_ settings: SensorSettings) async {
        let payload = XPCCoding.encode(settings)
        await call(default: ()) { proxy, done in proxy.setSensors(payload) { done(()) } }
    }

    func cameraPreview(seconds: Double) async -> CameraPreview? {
        await call(default: nil, timeout: seconds + 12) { proxy, done in
            proxy.cameraPreview(seconds: seconds) { data in done(data.flatMap { XPCCoding.decode(CameraPreview.self, from: $0) }) }
        }
    }

    func setCameraEnabled(_ enabled: Bool) async {
        await call(default: ()) { proxy, done in proxy.setCameraEnabled(enabled) { done(()) } }
    }

    func requestInputMonitoringAccess() async -> Bool {
        await call(default: false) { proxy, done in proxy.requestInputMonitoringAccess { done($0) } }
    }

    /// False if the agent did not answer: its data is then still there.
    func discardPendingData() async -> Bool {
        await call(default: false) { proxy, done in proxy.discardPendingData { done(true) } }
    }

    // MARK: Plumbing

    /// Every call ends: with the reply, with an error, or with `fallback` after `timeout`.
    private func call<T: Sendable>(
        default fallback: T, timeout: TimeInterval = AgentClient.timeout,
        _ body: (SensorAgentXPC, @escaping @Sendable (T) -> Void) -> Void
    ) async -> T {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let proxy = connect().remoteObjectProxyWithErrorHandler { @Sendable _ in
                once.resume(fallback)
            } as? SensorAgentXPC
            guard let proxy else {
                once.resume(fallback)
                return
            }
            body(proxy) { once.resume($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(fallback) }
        }
    }

    private func connect() -> NSXPCConnection {
        if let connection { return connection }
        let c = NSXPCConnection(machServiceName: Config.agentMachServiceName, options: [])
        c.remoteObjectInterface = NSXPCInterface(with: SensorAgentXPC.self)
        c.setCodeSigningRequirement(Config.codeSigningRequirement(for: Config.agentBundleID))
        c.exportedInterface = NSXPCInterface(with: AgentObserverXPC.self)
        c.exportedObject = StatusReceiver { [weak self] status in
            Task { @MainActor in self?.onStatus?(status) }
        }
        let id = ObjectIdentifier(c)
        c.invalidationHandler = { @Sendable [weak self] in
            Task { @MainActor in
                if let current = self?.connection, ObjectIdentifier(current) == id { self?.connection = nil }
            }
        }
        c.interruptionHandler = { @Sendable [weak self] in
            Task { @MainActor in self?.onInterruption?() }
        }
        c.resume()
        connection = c
        return c
    }
}

private final class StatusReceiver: NSObject, AgentObserverXPC {
    private let handler: @Sendable (AgentStatus) -> Void

    init(handler: @escaping @Sendable (AgentStatus) -> Void) {
        self.handler = handler
    }

    func statusChanged(_ status: Data) {
        if let status = XPCCoding.decode(AgentStatus.self, from: status) { handler(status) }
    }
}

/// Guards a continuation against double resumption (reply and error handler).
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T) {
        let c: CheckedContinuation<T, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        c?.resume(returning: value)
    }
}
