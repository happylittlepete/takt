import Foundation

/// App -> agent. Fixed message set: status, finished window metrics, pause/resume.
/// There is deliberately no method that could carry raw events.
/// Payloads are JSON of the fixed `Codable` types in Models.swift.
@objc protocol SensorAgentXPC {
    func fetchStatus(reply: @escaping @Sendable (Data) -> Void)
    /// JSON `[WindowBatch]`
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
    /// Short camera measurement for setup. JSON `CameraPreview`, or nil. Only derived values.
    func cameraPreview(reply: @escaping @Sendable (Data?) -> Void)
    func requestInputMonitoringAccess(reply: @escaping @Sendable (Bool) -> Void)
    func discardPendingData(reply: @escaping @Sendable () -> Void)
}

struct PauseRequest: Codable, Sendable {
    var paused: Bool
    /// Resume automatically at this time; nil = until resumed by hand.
    var until: Date?
}

/// Agent -> Vision XPC service.
@objc protocol VisionServiceXPC {
    /// JSON `CameraSample`, or nil if the camera was unavailable. `config` is JSON
    /// `VisionConfig` (sitting position used as center for look-away).
    func captureSample(seconds: Double, config: Data, reply: @escaping @Sendable (Data?) -> Void)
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
