import CoreGraphics
import Foundation

/// Sampled camera measurement via the Vision XPC service.
///
/// Modes: off, sampling (e.g. 2 min every 10 min) or only inside work blocks the
/// user starts. Optional schedule (e.g. weekdays 9–18). Never during calls, screen
/// lock, with an external display, in Low Power Mode or on low battery; the reason
/// is reported to the app. The green camera LED stays on while sampling.
@MainActor
final class CameraScheduler {
    static let minimumBattery = 0.2
    static let maxIdleBeforeSampling = 60.0
    static let replyTimeoutSlack = 10.0
    static let tickInterval = 30.0
    static let previewSeconds = 1.5

    /// Extra conditions owned by the controller (not paused, not locked, permission OK).
    var conditionsAllowSampling: () -> Bool = { false }
    var externalDisplay: () -> Bool = { false }
    var onSample: ((CameraSample) -> Void)?
    private(set) var isSampling = false
    private(set) var isPreviewing = false
    private(set) var lastMeasurement: CameraMeasurement?

    var config = CameraConfig.default {
        didSet {
            guard config != oldValue else { return }
            if config.isOn, timer == nil { startTimer() }
            if !config.isOn { stopAll() }
            conditionsChanged()
        }
    }

    var enabled: Bool { config.isOn }

    private let media: MediaUsageMonitor
    private var timer: DispatchSourceTimer?
    private var connection: NSXPCConnection?
    private var token = 0
    private var lastSampleStart = Date.distantPast
    private var sampleStart = Date()

    init(media: MediaUsageMonitor) {
        self.media = media
    }

    /// Why the camera is not measuring right now; nil = it may measure.
    func pauseReason(now: Date = Date()) -> CameraPauseReason? {
        if isPreviewing { return .preview }
        switch config.mode {
        case .off: return .off
        case .workBlocks:
            guard let until = config.workBlockUntil, until > now else { return .noWorkBlock }
        case .sampling: break
        }
        if !config.schedule.allows(now) { return .outsideSchedule }
        if !conditionsAllowSampling() { return .notCapturing }
        if media.inCall { return .call }
        if media.isCameraBusyElsewhere { return .cameraBusy }
        if externalDisplay() { return .externalDisplay }
        if PowerState.lowPowerMode { return .lowPower }
        if (PowerState.batteryFraction() ?? 1) < Self.minimumBattery { return .lowBattery }
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        if idle >= Self.maxIdleBeforeSampling { return .idle }
        return nil
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 5, repeating: Self.tickInterval, leeway: .seconds(5))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.resume()
        timer = t
    }

    private func stopAll() {
        timer?.cancel()
        timer = nil
        cancelSampling()
    }

    func cancelSampling() {
        guard isSampling else { return }
        (connection?.remoteObjectProxy as? VisionServiceXPC)?.cancel()
        finish(token: token, data: nil)
    }

    /// Re-check conditions now (display change, call started): stop a running sample if needed.
    func conditionsChanged() {
        guard isSampling, !isPreviewing else { return }
        if let reason = pauseReason(), reason != .idle { cancelSampling() }
    }

    private func tick() {
        guard config.isOn, !isSampling, pauseReason() == nil,
              Date().timeIntervalSince(lastSampleStart) >= config.periodSeconds - Self.tickInterval / 2
        else { return }
        lastSampleStart = Date()
        sampleStart = Date()
        let seconds = config.sampleSeconds
        start(seconds: seconds) { [weak self] sample in
            guard let self, let sample else { return }
            let faceShare = sample.framesTotal > 0 ? Double(sample.framesWithFace) / Double(sample.framesTotal) : 0
            self.lastMeasurement = CameraMeasurement(time: self.sampleStart, duration: sample.duration, faceShare: faceShare)
            self.onSample?(sample)
        }
    }

    /// Short measurement for setup; the sample is not stored.
    func preview(completion: @escaping @MainActor (CameraPreview?) -> Void) {
        guard !isSampling else { completion(nil); return }
        isPreviewing = true
        start(seconds: Self.previewSeconds) { [weak self] sample in
            self?.isPreviewing = false
            guard let self, let sample else { completion(nil); return }
            let yaw = sample.yawMedianDeg, pitch = sample.pitchMedianDeg
            let relYaw = yaw.map { $0 - (self.config.centerYawDeg ?? 0) }
            let relPitch = pitch.map { $0 - (self.config.centerPitchDeg ?? 0) }
            let onScreen = sample.framesWithFace > 0
                && Double(sample.framesLookAway) / Double(max(sample.framesWithFace, 1)) < 0.5
            completion(CameraPreview(
                faceFound: sample.framesWithFace > 0, yawDeg: yaw, pitchDeg: pitch,
                relativeYawDeg: relYaw, relativePitchDeg: relPitch,
                onScreen: onScreen, faceSize: sample.faceSizeMedian))
        }
    }

    // MARK: Vision service

    private var pendingCompletion: (@MainActor (CameraSample?) -> Void)?

    private func start(seconds: Double, completion: @escaping @MainActor (CameraSample?) -> Void) {
        token += 1
        let current = token
        isSampling = true
        pendingCompletion = completion
        media.ownCameraSampling = true

        let visionConfig = VisionConfig(centerYawDeg: config.centerYawDeg ?? 0, centerPitchDeg: config.centerPitchDeg ?? 0)
        let service = visionConnection()
        let proxy = service.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
            Task { @MainActor in self?.finish(token: current, data: nil) }
        } as? VisionServiceXPC

        proxy?.captureSample(seconds: seconds, config: XPCCoding.encode(visionConfig)) { [weak self] data in
            Task { @MainActor in self?.finish(token: current, data: data) }
        }

        // Watchdog: a hung or bloated Vision service is killed and recreated.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + Self.replyTimeoutSlack) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isSampling, self.token == current else { return }
                AgentLog.camera.error("Vision service timed out; restarting it")
                self.connection?.invalidate()
                self.connection = nil
                self.finish(token: current, data: nil)
            }
        }
    }

    private func finish(token finished: Int, data: Data?) {
        guard isSampling, finished == token else { return }
        isSampling = false
        media.ownCameraSampling = false
        let completion = pendingCompletion
        pendingCompletion = nil
        let sample = data.flatMap { XPCCoding.decode(CameraSample.self, from: $0) }
        completion?(sample)
    }

    private func visionConnection() -> NSXPCConnection {
        if let connection { return connection }
        let c = NSXPCConnection(serviceName: Config.visionServiceBundleID)
        c.remoteObjectInterface = NSXPCInterface(with: VisionServiceXPC.self)
        c.setCodeSigningRequirement(Config.codeSigningRequirement(for: Config.visionServiceBundleID))
        c.invalidationHandler = { @Sendable [weak self] in
            Task { @MainActor in self?.connection = nil }
        }
        c.resume()
        connection = c
        return c
    }
}
