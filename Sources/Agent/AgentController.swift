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
    private let keyboardLayout: KeyboardLayout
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
        keyboardLayout = KeyboardLayout(context: context)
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
        deviceMonitor.onDisplayChange = { [weak self] _ in
            self?.camera.displaysChanged()
            self?.applyCameraCenter()
            self?.publish()
        }
        deviceMonitor.start()
        keyboardLayout.start()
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
        camera.personActive = { [context] seconds in context.personActive(within: seconds) }
        camera.externalDisplay = { [weak self] in self?.deviceMonitor.externalDisplay ?? false }
        camera.onSample = { [weak self] sample in self?.aggregator.add(sample) }
        camera.onChange = { [weak self] in self?.publish() }
        setCameraConfig(loadCameraConfig())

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

    /// Whenever the app asks for the status: Input Monitoring can be switched on or off in
    /// System Settings at any time, and nothing tells the agent.
    func recheckPermission() {
        if CGPreflightListenEventAccess() != permission { refreshPermission() }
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

    /// "Delete all data": the window being recorded goes first, so that it cannot end up in
    /// the outbox afterwards.
    func discardAll() {
        camera.cancelSampling()
        aggregator.discard()
        outbox.removeAll()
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

    /// The one switch. Switching on again brings back the mode used last.
    func setCameraEnabled(_ value: Bool) {
        var config = camera.config
        guard value != config.isOn else { return }
        config.mode = value
            ? defaults.string(forKey: "lastCameraMode").flatMap(CameraMode.init) ?? .sampling
            : .off
        setCameraConfig(config)
    }

    func setCameraConfig(_ config: CameraConfig) {
        if config.isOn { defaults.set(config.mode.rawValue, forKey: "lastCameraMode") }
        defaults.set(XPCCoding.encode(config), forKey: "cameraConfig")
        camera.config = config
        applyCameraCenter()
    }

    /// Your usual head position, for the displays connected now.
    private func applyCameraCenter() {
        let calibration = camera.config.calibration(external: deviceMonitor.externalDisplay)
        aggregator.setCameraCenter(yaw: calibration?.headYaw, pitch: calibration?.headPitch)
    }

    func cameraPreview(seconds: Double, completion: @escaping @MainActor (CameraPreview) -> Void) {
        camera.preview(seconds: seconds, completion: completion)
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
        publish()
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
        aggregator.setActive(isCapturing)
        let state = currentState
        if state != lastState {
            lastState = state
            stateSince = Date()
            publish()
        }
    }

    // MARK: Status

    private var publishPending = false

    /// Tells the app that something it shows has changed. Several changes in one go
    /// (lock: gap, camera, state) become one message.
    private func publish() {
        guard !publishPending else { return }
        publishPending = true
        Task { @MainActor in
            publishPending = false
            server?.broadcast(status)
        }
    }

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
        let (live, dropped) = aggregator.snapshot()
        return AgentStatus(
            state: currentState,
            gapReason: currentGapReason,
            since: stateSince,
            pendingBatches: outbox.count,
            inputPermission: permission,
            cameraEnabled: camera.enabled,
            cameraSampling: camera.isSampling && !camera.isPreviewing,
            droppedEvents: dropped,
            pausedUntil: paused ? pausedUntil : nil,
            camera: camera.config,
            cameraPauseReason: camera.isSampling ? nil : camera.pauseReason(),
            lastCameraMeasurement: camera.lastMeasurement,
            sensors: sensors,
            devices: deviceMonitor.info,
            cameraProblem: camera.problem,
            cameraTrouble: camera.trouble,
            live: live,
            protocolVersion: Config.agentProtocolVersion
        )
    }
}
