import Foundation

/// Vision XPC service, embedded in the agent. Own sandbox, camera entitlement,
/// no file access, no network. Returns only `CaptureReply` numbers.
final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(Config.codeSigningRequirement(for: Config.agentBundleID))
        connection.exportedInterface = NSXPCInterface(with: VisionServiceXPC.self)
        let service = VisionService()
        connection.exportedObject = service
        // Agent switched the camera off, quit or crashed: the camera must not run on.
        connection.invalidationHandler = { service.cancel() }
        connection.interruptionHandler = { service.cancel() }
        connection.resume()
        return true
    }
}

final class VisionService: NSObject, VisionServiceXPC, @unchecked Sendable {
    private let analyzer = CameraAnalyzer()

    func prepare(reply: @escaping @Sendable (Data) -> Void) {
        analyzer.prepare { reply(XPCCoding.encode(CaptureReply(problem: $0))) }
    }

    func captureSample(seconds: Double, config: Data, reply: @escaping @Sendable (Data) -> Void) {
        let decoded = XPCCoding.decode(VisionConfig.self, from: config) ?? .neutral
        analyzer.capture(seconds: seconds, config: decoded) { reply(XPCCoding.encode($0)) }
    }

    func cancel() {
        analyzer.cancel()
    }
}

let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
