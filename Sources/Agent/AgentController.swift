import AppKit
import CoreGraphics

/// Lets aggregator callbacks reach the controller without a retain cycle.
private final class ControllerRelay: @unchecked Sendable {
    @MainActor weak var controller: AgentController?
}

/// Wires capture, context, aggregation, storage, camera and XPC together.
@MainActor
final class AgentController {
    let context = InputContext()
    let buffer = EventRingBuffer()
    let outbox: Outbox
    private let tap: EventTap
    private let aggregator: WindowAggregator
    private let contextMonitor: ContextMonitor
    private let deviceMonitor: DeviceMonitor
    private let media = MediaUsageMonitor()
    private let camera: CameraScheduler
    private var server: XPCServer?
    private var napActivity: NSObjectProtocol?

    private let defaults = UserDefaults.standard
    private var paused: Bool
    private var pausedUntil: Date?
    private var resumeTimer: Timer?
    private var sensors: SensorSettings
    private var locked = false
    private var asleep = false
    private var sessionInactive = false
    private var permission = false
    private var secureInputBlocked = false
    private var stateSince = Date()
    private var lastState: AgentState?

    init() throws {
        let sealer = Sealer(key: try KeyVault.symmetricKey(account: "agent-outbox"))
        let outbox = try Outbox(sealer: sealer)
        self.outbox = outbox
        tap = EventTap(buffer: buffer, context: context)
        contextMonitor = ContextMonitor(context: context)
        deviceMonitor = DeviceMonitor(context: context)
        camera = CameraScheduler(media: media)
        paused = defaults.bool(forKey: "paused")
        pausedUntil = defaults.object(forKey: "pausedUntil") as? Date
        sensors = defaults.data(forKey: "sensors").flatMap { XPCCoding.decode(SensorSettings.self, from: $0) } ?? .all

        let relay = ControllerRelay()
        aggregator = WindowAggregator(
            buffer: buffer,
            context: context,
            callbacks: .init(
                batchReady: { batch in
                    outbox.append(batch)
                },
                secureInputChanged: { blocked in
                    Task { @MainActor in relay.controller?.secureInputChanged(blocked) }
                }
            )
        )
        relay.controller = self
    }

    // MARK: Lifecycle

    func start() {
        if let restartGap = RunMarker.begin() {
            aggregator.record(restartGap)
        }

        applySensors()
        deviceMonitor.onDisplayChange = { [weak self] _ in self?.camera.conditionsChanged() }
        deviceMonitor.start()
        contextMonitor.onEvent = { [weak self] event in self?.handle(event) }
        contextMonitor.onAppSwitch = { [weak self] in
            guard let self, self.sensors.appSwitches, self.isCapturing else { return }
            self.aggregator.noteAppSwitch()
        }
        contextMonitor.start()

        media.onChange = { [weak self] inCall in
            self?.aggregator.setCallActive(inCall)
            self?.camera.conditionsChanged()
        }
        media.start()

        camera.conditionsAllowSampling = { [weak self] in
            guard let self else { return false }
            return self.isCapturing
        }
        camera.externalDisplay = { [weak self] in self?.deviceMonitor.externalDisplay ?? false }
        camera.onSample = { [weak self] sample in self?.aggregator.add(sample) }
        camera.config = loadCameraConfig()
        aggregator.setCameraCenter(yaw: camera.config.centerYawDeg, pitch: camera.config.centerPitchDeg)

        let server = XPCServer(controller: self)
        server.resume()
        self.server = server

        // Open question from the analysis: App Nap may delay event delivery to a
        // background agent. Opt-in switch to rule it out while measuring.
        if defaults.bool(forKey: "disableAppNap") {
            napActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Takt input timing")
        }

        if paused {
            aggregator.openGap(.paused)
            scheduleResume()
        }
        refreshPermission()
        aggregator.start()
        AgentLog.lifecycle.info("Agent started")
    }

    func shutdown() {
        context.capturing.store(false, ordering: .relaxed)
        camera.cancelSampling()
        aggregator.flushSync()
        tap.stop()
        RunMarker.end()
    }

    // MARK: Permission

    /// Called at start and after every wake.
    func refreshPermission() {
        permission = CGPreflightListenEventAccess()
        if permission {
            if tap.start() {
                aggregator.closeGap(.permissionMissing)
            } else {
                permission = false
            }
        }
        if !permission {
            tap.stop()
            aggregator.openGap(.permissionMissing)
        }
        updateCapturing()
    }

    func requestInputMonitoringAccess() -> Bool {
        let granted = CGRequestListenEventAccess()
        refreshPermission()
        return granted
    }

    // MARK: Commands from the app

    func setPaused(_ value: Bool, until: Date? = nil) {
        pausedUntil = value ? until : nil
        defaults.set(pausedUntil, forKey: "pausedUntil")
        scheduleResume()
        guard value != paused else { return }
        paused = value
        defaults.set(value, forKey: "paused")
        if value {
            aggregator.flush()
            aggregator.openGap(.paused)
            camera.conditionsChanged()
        } else {
            aggregator.closeGap(.paused)
            aggregator.resetWindow()
        }
        updateCapturing()
    }

    /// Automatic end of a timed pause ("30 min", "1 h", "until tomorrow").
    private func scheduleResume() {
        resumeTimer?.invalidate()
        resumeTimer = nil
        guard paused, let until = pausedUntil else { return }
        if until <= Date() {
            setPaused(false)
            return
        }
        let timer = Timer(fire: until, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { [weak self] in self?.setPaused(false) }
        }
        RunLoop.main.add(timer, forMode: .common)
        resumeTimer = timer
    }

    func setCameraEnabled(_ value: Bool) {
        var config = camera.config
        config.mode = value ? (config.mode == .off ? .sampling : config.mode) : .off
        setCameraConfig(config)
    }

    func setCameraConfig(_ config: CameraConfig) {
        camera.config = config
        defaults.set(XPCCoding.encode(config), forKey: "cameraConfig")
        aggregator.setCameraCenter(yaw: config.centerYawDeg, pitch: config.centerPitchDeg)
    }

    func cameraPreview(completion: @escaping @MainActor (CameraPreview?) -> Void) {
        guard isCapturing else { completion(nil); return }
        camera.preview(completion: completion)
    }

    private func loadCameraConfig() -> CameraConfig {
        if let data = defaults.data(forKey: "cameraConfig"), let config = XPCCoding.decode(CameraConfig.self, from: data) {
            return config
        }
        return CameraConfig.default
    }

    func setSensors(_ settings: SensorSettings) {
        sensors = settings
        defaults.set(XPCCoding.encode(settings), forKey: "sensors")
        applySensors()
    }

    private func applySensors() {
        context.keyboardEnabled.store(sensors.keyboard, ordering: .relaxed)
        context.pointerEnabled.store(sensors.pointer, ordering: .relaxed)
    }

    // MARK: Context

    private func handle(_ event: ContextMonitor.Event) {
        switch event {
        case .willSleep:
            asleep = true
            aggregator.flush()
            aggregator.openGap(.sleep)
        case .didWake:
            asleep = false
            aggregator.closeGap(.sleep)
            aggregator.resetWindow()
            refreshPermission()
        case .screenLocked:
            locked = true
            aggregator.flush()
            aggregator.openGap(.screenLocked)
        case .screenUnlocked:
            locked = false
            aggregator.closeGap(.screenLocked)
            aggregator.resetWindow()
        case .sessionResigned:
            sessionInactive = true
            aggregator.flush()
            aggregator.openGap(.userSwitched)
        case .sessionActivated:
            sessionInactive = false
            aggregator.closeGap(.userSwitched)
            aggregator.resetWindow()
        }
        updateCapturing()
        camera.conditionsChanged()
    }

    private func secureInputChanged(_ blocked: Bool) {
        secureInputBlocked = blocked
        updateCapturing()
    }

    private var isCapturing: Bool {
        permission && !paused && !locked && !asleep && !sessionInactive
    }

    private func updateCapturing() {
        context.capturing.store(isCapturing, ordering: .relaxed)
        let state = currentState
        if state != lastState {
            lastState = state
            stateSince = Date()
        }
    }

    // MARK: Status

    private var currentState: AgentState {
        if !permission { return .permissionMissing }
        if paused { return .paused }
        if locked || asleep || sessionInactive || secureInputBlocked { return .gap }
        return .recording
    }

    private var currentGapReason: GapReason? {
        if !permission { return .permissionMissing }
        if paused { return .paused }
        if asleep { return .sleep }
        if locked { return .screenLocked }
        if sessionInactive { return .userSwitched }
        if secureInputBlocked { return .secureInput }
        return nil
    }

    var status: AgentStatus {
        AgentStatus(
            state: currentState,
            gapReason: currentGapReason,
            since: stateSince,
            pendingBatches: outbox.count,
            inputPermission: permission,
            cameraEnabled: camera.enabled,
            cameraSampling: camera.isSampling && !camera.isPreviewing,
            droppedEvents: aggregator.droppedEvents(),
            pausedUntil: paused ? pausedUntil : nil,
            camera: camera.config,
            cameraPauseReason: camera.isSampling ? nil : camera.pauseReason(),
            lastCameraMeasurement: camera.lastMeasurement,
            sensors: sensors,
            devices: deviceMonitor.info
        )
    }
}
