import Foundation

/// XPC client for the sensor agent. Verifies the agent's code signature.
@MainActor
final class AgentClient {
    private var connection: NSXPCConnection?

    func status() async -> AgentStatus? {
        await call(default: nil) { proxy, done in
            proxy.fetchStatus { data in done(XPCCoding.decode(AgentStatus.self, from: data)) }
        }
    }

    /// Like `status()`, but nil when the agent does not answer in time.
    func status(timeout: Duration) async -> AgentStatus? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { once.resume(await status()) }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }

    func pendingBatches() async -> [WindowBatch] {
        await call(default: []) { proxy, done in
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

    func cameraPreview() async -> CameraPreview? {
        await call(default: nil) { proxy, done in
            proxy.cameraPreview { data in done(data.flatMap { XPCCoding.decode(CameraPreview.self, from: $0) }) }
        }
    }

    func setCameraEnabled(_ enabled: Bool) async {
        await call(default: ()) { proxy, done in proxy.setCameraEnabled(enabled) { done(()) } }
    }

    func requestInputMonitoringAccess() async -> Bool {
        await call(default: false) { proxy, done in proxy.requestInputMonitoringAccess { done($0) } }
    }

    func discardPendingData() async {
        await call(default: ()) { proxy, done in proxy.discardPendingData { done(()) } }
    }

    // MARK: Plumbing

    private func call<T: Sendable>(
        default fallback: T,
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
        }
    }

    private func connect() -> NSXPCConnection {
        if let connection { return connection }
        let c = NSXPCConnection(machServiceName: Config.agentMachServiceName, options: [])
        c.remoteObjectInterface = NSXPCInterface(with: SensorAgentXPC.self)
        c.setCodeSigningRequirement(Config.codeSigningRequirement(for: Config.agentBundleID))
        c.invalidationHandler = { @Sendable [weak self] in
            Task { @MainActor in self?.connection = nil }
        }
        c.resume()
        connection = c
        return c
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
