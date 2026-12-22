import Foundation

/// Vision XPC service, embedded in the agent. Own sandbox, camera entitlement,
/// no file access, no network. Returns only `CameraSample` metrics.
final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(Config.codeSigningRequirement(for: Config.agentBundleID))
        connection.exportedInterface = NSXPCInterface(with: VisionServiceXPC.self)
        connection.exportedObject = VisionService()
        connection.resume()
        return true
    }
}

final class VisionService: NSObject, VisionServiceXPC, @unchecked Sendable {
    private let analyzer = CameraAnalyzer()

    func captureSample(seconds: Double, config: Data, reply: @escaping @Sendable (Data?) -> Void) {
        let decoded = XPCCoding.decode(VisionConfig.self, from: config) ?? .neutral
        analyzer.capture(seconds: seconds, config: decoded) { sample in
            reply(sample.map { XPCCoding.encode($0) })
        }
    }

    func cancel() {
        analyzer.cancel()
    }
}

let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
