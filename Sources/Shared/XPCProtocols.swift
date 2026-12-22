import Foundation

/// App -> agent. Fixed message set: status, finished window metrics, pause/resume.
/// There is deliberately no method that could carry raw events.
/// Payloads are JSON of the fixed `Codable` types in Models.swift.
@objc protocol SensorAgentXPC {
    func fetchStatus(reply: @escaping @Sendable (Data) -> Void)
    /// JSON `[WindowBatch]`, oldest first, at most `Outbox.pageSize`. Acknowledge them
    /// and ask again until the answer is empty.
    func fetchPendingBatches(reply: @escaping @Sendable (Data) -> Void)
    /// JSON `[UUID]` of batches the app has stored.
    func acknowledgeBatches(_ ids: Data, reply: @escaping @Sendable () -> Void)
    /// JSON `PauseRequest`: pause with an optional automatic end.
    func setPause(_ request: Data, reply: @escaping @Sendable () -> Void)
    func setCameraEnabled(_ enabled: Bool, reply: @escaping @Sendable () -> Void)
    /// JSON `CameraConfig`.
    func setCameraConfig(_ config: Data, reply: @escaping @Sendable () -> Void)
    /// JSON `SensorSettings`.
    func setSensors(_ settings: Data, reply: @escaping @Sendable () -> Void)
    /// Short camera measurement for setup and calibration. JSON `CameraPreview`. Only derived values.
    func cameraPreview(seconds: Double, reply: @escaping @Sendable (Data?) -> Void)
    func requestInputMonitoringAccess(reply: @escaping @Sendable (Bool) -> Void)
    func discardPendingData(reply: @escaping @Sendable () -> Void)
}

/// Agent -> app, over the connection the app opened: the status changed (paused,
/// locked, camera measuring …). Keeps the menu bar icon true without polling.
@objc protocol AgentObserverXPC {
    /// JSON `AgentStatus`.
    func statusChanged(_ status: Data)
}

struct PauseRequest: Codable, Sendable {
    var paused: Bool
    /// Resume automatically at this time; nil = until resumed by hand.
    var until: Date?
}

/// Agent -> Vision XPC service.
@objc protocol VisionServiceXPC {
    /// Asks macOS for camera access if it has not been asked yet. JSON `CaptureReply`
    /// without a sample; no problem = ready. Does not switch the camera on.
    func prepare(reply: @escaping @Sendable (Data) -> Void)
    /// JSON `CaptureReply`. `config` is JSON `VisionConfig`.
    func captureSample(seconds: Double, config: Data, reply: @escaping @Sendable (Data) -> Void)
    func cancel()
}

enum XPCCoding {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return d
    }

    static func encode<T: Encodable>(_ value: T) -> Data {
        (try? encoder().encode(value)) ?? Data()
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? decoder().decode(type, from: data)
    }
}
