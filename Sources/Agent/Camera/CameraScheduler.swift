import CoreGraphics
import Foundation

/// Sampled camera measurement via the Vision XPC service.
///
/// Modes: off, sampling (e.g. 2 min every 10 min) or only inside work blocks the
/// user starts. Optional schedule (e.g. weekdays 9–18). Never during calls, screen
/// lock, in Low Power Mode, on low battery, or with an external display that was never
/// calibrated; the reason is reported to the app. The green camera LED stays on
/// while sampling. Off means off: the running sample is dropped, the connection to
/// the camera service closed, and every request refused.
@MainActor
final class CameraScheduler {
    static let minimumBattery = 0.2
    static let maxIdleBeforeSampling = 60.0
    static let replyTimeoutSlack = 10.0
    static let tickInterval = 30.0
    /// Between two preview samples the camera stays on this long, then stops by itself.
    static let previewHold = 2.0
    static let previewRange = 0.3...3.0

    /// Extra conditions owned by the controller (not paused, not locked, permission OK).
    var conditionsAllowSampling: () -> Bool = { false }
    var externalDisplay: () -> Bool = { false }
    var onSample: ((CameraSample) -> Void)?
    /// Something the app shows has changed.
    var onChange: (() -> Void)?
    private(set) var isSampling = false
    private(set) var isPreviewing = false
    private(set) var lastMeasurement: CameraMeasurement?
    /// Why the last attempt gave no measurement; nil after a good one.
    private(set) var problem: CameraProblem?
    /// Set when this has been going on for a while.
    var trouble: CameraTrouble? { watch.trouble }

    var config = CameraConfig.default {
        didSet {
            guard config != oldValue else { return }
            if config.isOn, timer == nil {
                startTimer()
                prepare()
            }
            if !config.isOn { stopAll() }
            // A new calibration or a fresh start deserves a new verdict.
            if config.isOn != oldValue.isOn || calibrationChanged(since: oldValue) { watch = CameraWatch() }
            conditionsChanged()
            onChange?()
        }
    }

    var enabled: Bool { config.isOn }

    private let media: MediaUsageMonitor
    private var timer: DispatchSourceTimer?
    private var connection: NSXPCConnection?
    private var watch = CameraWatch()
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
        // Without one, a laptop in front of you is a safe guess and a second display is not.
        if externalDisplay(), calibration == nil { return .externalDisplay }
        if PowerState.lowPowerMode { return .lowPower }
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return .hot }
        if (PowerState.batteryFraction() ?? 1) < Self.minimumBattery { return .lowBattery }
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        if idle >= Self.maxIdleBeforeSampling { return .idle }
        return nil
    }

    /// The one made with the displays connected now.
    private var calibration: GazeCalibration? { config.calibration(external: externalDisplay()) }

    private func calibrationChanged(since old: CameraConfig) -> Bool {
        config.calibration != old.calibration || config.otherCalibration != old.otherCalibration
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
        problem = nil
        lastSampleStart = .distantPast
        cancelSampling()
        // The service stops the camera when the connection goes, whatever state it is in.
        connection?.invalidate()
        connection = nil
    }

    func cancelSampling() {
        guard isSampling else { return }
        (connection?.remoteObjectProxy as? VisionServiceXPC)?.cancel()
        finish(token: token, reply: nil)
    }

    /// Right after switching on: lets macOS ask for access while you are looking.
    private func prepare() {
        let proxy = visionConnection().remoteObjectProxyWithErrorHandler { @Sendable _ in } as? VisionServiceXPC
        proxy?.prepare { [weak self] data in
            guard let answer = XPCCoding.decode(CaptureReply.self, from: data) else { return }
            Task { @MainActor in
                guard let self, self.config.isOn else { return }
                guard self.problem != answer.problem else { return }
                self.problem = answer.problem
                self.onChange?()
            }
        }
    }

    /// The running sample was judged for the other displays.
    func displaysChanged() {
        if isSampling, !isPreviewing { cancelSampling() }
    }

    /// Re-check conditions now (call started, screen locked): stop a running sample if needed.
    func conditionsChanged() {
        guard isSampling, !isPreviewing else { return }
        if let reason = pauseReason(), reason != .idle { cancelSampling() }
    }

    private func tick() {
        // Nothing to measure with. Ask again (that does not start the camera), so it
        // goes on soon after access is granted.
        if problem == .notAllowed || problem == .noCamera { prepare(); return }
        guard config.isOn, !isSampling, pauseReason() == nil,
              Date().timeIntervalSince(lastSampleStart) >= config.periodSeconds - Self.tickInterval / 2
        else { return }
        lastSampleStart = Date()
        sampleStart = Date()
        start(seconds: config.sampleSeconds, hold: 0) { [weak self] reply in
            // nil: cancelled (call, lock, switched off), which is not a problem to report.
            guard let self, let reply, reply.sample != nil || reply.problem != nil else { return }
            self.problem = reply.problem
            self.watch.record(CameraWatch.outcome(of: reply, expectsEyes: self.calibration?.usesEyes != false),
                              at: Date())
            guard let sample = reply.sample else { return }
            let faceShare = sample.framesTotal > 0 ? Double(sample.framesWithFace) / Double(sample.framesTotal) : 0
            self.lastMeasurement = CameraMeasurement(time: self.sampleStart, duration: sample.duration, faceShare: faceShare,
                                                     withEyes: (sample.framesWithEyes ?? 0) > 0)
            self.onSample?(sample)
        }
    }

    /// Short measurement for setup and calibration; the sample is not stored.
    func preview(seconds: Double, completion: @escaping @MainActor (CameraPreview) -> Void) {
        // Setup may run with an external display and outside the schedule, never while the
        // camera is off, capture is paused or a call is on.
        let reason: CameraPauseReason? = if !config.isOn { .off }
            else if !conditionsAllowSampling() { .notCapturing }
            else if media.inCall { .call }
            else { nil }
        if let reason { completion(CameraPreview(pauseReason: reason)); return }
        // You are waiting for the setup; the background sample is not that urgent.
        if isSampling, !isPreviewing { cancelSampling() }
        guard !isSampling else { completion(CameraPreview(problem: .busy)); return }
        isPreviewing = true
        let seconds = min(max(seconds, Self.previewRange.lowerBound), Self.previewRange.upperBound)
        start(seconds: seconds, hold: Self.previewHold) { [weak self] reply in
            self?.isPreviewing = false
            guard let sample = reply?.sample else {
                completion(CameraPreview(problem: reply?.problem))
                return
            }
            let found = sample.framesWithFace > 0
            completion(CameraPreview(
                faceFound: found, yawDeg: sample.yawMedianDeg, pitchDeg: sample.pitchMedianDeg,
                eyeX: sample.eyeXMedian, eyeY: sample.eyeYMedian,
                direction: sample.direction, faceSize: sample.faceSizeMedian))
        }
    }

    // MARK: Vision service

    private var pendingCompletion: (@MainActor (CaptureReply?) -> Void)?

    private func start(seconds: Double, hold: Double, completion: @escaping @MainActor (CaptureReply?) -> Void) {
        token += 1
        let current = token
        isSampling = true
        pendingCompletion = completion
        media.ownCameraSampling = true
        if !isPreviewing { onChange?() }

        let visionConfig = VisionConfig(calibration: calibration, holdSeconds: hold)
        let service = visionConnection()
        let proxy = service.remoteObjectProxyWithErrorHandler { @Sendable [weak self] _ in
            // Cancelling ends the sample first, so this is a service that crashed or was refused.
            Task { @MainActor in self?.finish(token: current, reply: CaptureReply(problem: .serviceFailed)) }
        } as? VisionServiceXPC

        proxy?.captureSample(seconds: seconds, config: XPCCoding.encode(visionConfig)) { [weak self] data in
            let reply = XPCCoding.decode(CaptureReply.self, from: data) ?? CaptureReply(problem: .serviceFailed)
            Task { @MainActor in self?.finish(token: current, reply: reply) }
        }

        // Watchdog: a hung or bloated Vision service is killed and recreated.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + Self.replyTimeoutSlack) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isSampling, self.token == current else { return }
                AgentLog.camera.error("Vision service timed out; restarting it")
                self.connection?.invalidate()
                self.connection = nil
                self.finish(token: current, reply: CaptureReply(problem: .serviceFailed))
            }
        }
    }

    /// - Parameter reply: nil = cancelled on purpose.
    private func finish(token finished: Int, reply: CaptureReply?) {
        guard isSampling, finished == token else { return }
        isSampling = false
        media.ownCameraSampling = false
        let completion = pendingCompletion
        pendingCompletion = nil
        let wasPreview = isPreviewing
        completion?(reply)
        if !wasPreview { onChange?() }
    }

    private func visionConnection() -> NSXPCConnection {
        if let connection { return connection }
        let c = NSXPCConnection(serviceName: Config.visionServiceBundleID)
        c.remoteObjectInterface = NSXPCInterface(with: VisionServiceXPC.self)
        c.setCodeSigningRequirement(Config.codeSigningRequirement(for: Config.visionServiceBundleID))
        // Only this connection: after off and on again there may already be a new one.
        let id = ObjectIdentifier(c)
        c.invalidationHandler = { @Sendable [weak self] in
            Task { @MainActor in
                if let current = self?.connection, ObjectIdentifier(current) == id { self?.connection = nil }
            }
        }
        c.resume()
        connection = c
        return c
    }
}
