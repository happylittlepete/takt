import Carbon
import CoreGraphics
import Foundation

struct WindowKey: Hashable {
    let device: DeviceClass
    let app: AppCategory
}

/// Moves events from the ring buffer into accumulators (once per drain interval)
/// and emits window metrics (once per window). Runs on one utility-QoS serial queue.
final class WindowAggregator: @unchecked Sendable {
    struct Callbacks: Sendable {
        var batchReady: @Sendable (WindowBatch) -> Void
        var secureInputChanged: @Sendable (Bool) -> Void
    }

    private let queue = DispatchQueue(label: "io.github.happylittlepete.takt.agent.aggregator", qos: .utility)
    private let buffer: EventRingBuffer
    private let context: InputContext
    private let callbacks: Callbacks
    private let windowLengthNanos = UInt64(Config.windowLength * 1e9)

    // Queue-confined state.
    private var timer: DispatchSourceTimer?
    private var converter = EventTimestampConverter()
    private var windowStart = MonotonicClock.nanos()
    private var keyboard: [WindowKey: KeyboardAccumulator] = [:]
    private var pointer: [WindowKey: PointerAccumulator] = [:]
    private var cameraSamples: [CameraSample] = []
    private var workContext = ContextAccumulator()
    private var cameraCenter: (yaw: Double, pitch: Double)?
    private var callDuringWindow = false
    private var callActive = false
    private var gaps = GapTracker()
    private var lastKeyDownsSeen = 0
    private var lastTapDisabledCount = 0
    private var lastDrainDate = Date()
    private var droppedTotal = 0
    private var lastCheckpoint = Date.distantPast

    /// While nothing happens, the crash checkpoint is written this often instead of every drain.
    static let idleCheckpoint: TimeInterval = 10 * 60

    init(buffer: EventRingBuffer, context: InputContext, callbacks: Callbacks) {
        self.buffer = buffer
        self.context = context
        self.callbacks = callbacks
    }

    // MARK: Public API (thread-safe, hops onto the queue)

    /// Runs the drain timer only while something can arrive. Paused, locked or asleep,
    /// the agent does not wake up at all.
    func setActive(_ active: Bool) {
        queue.async { [self] in
            guard active != (timer != nil) else { return }
            guard active else {
                timer?.cancel()
                timer = nil
                drain()
                finalize()
                return
            }
            buffer.discardAll()
            reset(at: MonotonicClock.nanos())
            breakContinuity(isBreak: false)
            lastDrainDate = Date()
            lastKeyDownsSeen = context.keyDownsSeen.load(ordering: .relaxed)
            lastTapDisabledCount = context.tapDisabledCount.load(ordering: .relaxed)
            let t = DispatchSource.makeTimerSource(queue: queue)
            let interval = Config.drainInterval
            // Generous leeway so the system can coalesce wake-ups.
            t.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(Int(interval / 2)))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    /// Close the current window now (sleep, lock, pause, quit).
    func flush() {
        queue.async { [self] in drain(); finalize() }
    }

    func flushSync() {
        queue.sync { drain(); finalize() }
    }

    /// Start a fresh window without emitting (e.g. after wake; previous window was flushed).
    func resetWindow() {
        queue.async { [self] in
            buffer.discardAll()
            reset(at: MonotonicClock.nanos())
            breakContinuity(isBreak: false)
        }
    }

    /// Forget everything recorded since the last window, and gaps that have ended.
    func discard() {
        queue.sync {
            buffer.discardAll()
            _ = gaps.takeClosed()
            reset(at: MonotonicClock.nanos())
            breakContinuity(isBreak: false)
        }
    }

    func openGap(_ reason: GapReason, at date: Date = Date()) {
        queue.async { [self] in
            drain()
            if gaps.open(reason, at: date) { breakContinuity(isBreak: Self.isBreak(reason)) }
        }
    }

    func closeGap(_ reason: GapReason, at date: Date = Date()) {
        queue.async { [self] in
            // Events that arrived during the gap (if any) are not continuous with the time before it.
            if gaps.close(reason, at: date) { breakContinuity(isBreak: Self.isBreak(reason)) }
        }
    }

    func record(_ gap: Gap) {
        queue.async { [self] in
            gaps.append(gap)
            breakContinuity(isBreak: Self.isBreak(gap.reason))
        }
    }

    /// Program switch (frontmost app changed). Only counted, never named. Without a recent
    /// input from a person, a program brought the other one to the front.
    func noteAppSwitch() {
        let t = Double(MonotonicClock.nanos()) / 1e9
        let byPerson = context.personActive(within: ContextAccumulator.activeGap)
        queue.async { [self] in
            if byPerson { workContext.appSwitch(at: t) } else { workContext.programSwitch() }
        }
    }

    func setCallActive(_ active: Bool) {
        queue.async { [self] in
            callActive = active
            if active { callDuringWindow = true }
        }
    }

    func add(_ sample: CameraSample) {
        queue.async { [self] in cameraSamples.append(sample) }
    }

    func setCameraCenter(yaw: Double?, pitch: Double?) {
        queue.async { [self] in
            if let yaw, let pitch { cameraCenter = (yaw, pitch) } else { cameraCenter = nil }
        }
    }

    /// Counts for the status view, up to this moment; none while nothing is captured.
    func snapshot() -> (live: LiveWindow?, dropped: Int) {
        queue.sync {
            guard timer != nil else { return (nil, droppedTotal) }
            drain()
            let age = Double(MonotonicClock.nanos() &- windowStart) / 1e9
            let live = LiveWindow(
                start: Date().addingTimeInterval(-age),
                keystrokes: workContext.keystrokes,
                pointerMoves: pointer.values.reduce(0) { $0 + $1.moveEvents },
                clicks: pointer.values.reduce(0) { $0 + $1.clicks },
                appSwitches: workContext.switches,
                cameraSeconds: cameraSamples.reduce(0) { $0 + $1.duration })
            return (live, droppedTotal)
        }
    }

    // MARK: Queue-confined work

    private func tick() {
        let events = drain()
        checkSecureInput()
        checkTapDisabled()
        lastDrainDate = Date()
        // With activity, checkpoint every drain, so a crash overstates the restart gap by
        // at most one drain interval. Without, spare the disk.
        if events > 0 || lastDrainDate.timeIntervalSince(lastCheckpoint) >= Self.idleCheckpoint {
            RunMarker.checkpoint(lastDrainDate)
            lastCheckpoint = lastDrainDate
        }
        if MonotonicClock.nanos() &- windowStart >= windowLengthNanos {
            finalize()
        }
    }

    @discardableResult
    private func drain() -> Int {
        let events = buffer.drain { event in
            let t = Double(converter.nanos(event.timestamp)) / 1e9
            let key = WindowKey(device: event.device, app: event.appCategory)
            switch event.kind {
            case .keyDown, .keyUp:
                keyboard[key, default: KeyboardAccumulator()].add(
                    kind: event.kind, category: event.keyCategory, time: t, holdMs: Double(event.holdMs))
                if event.kind == .keyDown {
                    workContext.input(at: t, isKeystroke: event.keyCategory != .modifier)
                    if event.keyCategory != .modifier { workContext.deliberateInput(at: t) }
                }
            case .deleteRepeat:
                keyboard[key, default: KeyboardAccumulator()].add(kind: event.kind, category: event.keyCategory, time: t)
                workContext.input(at: t, isKeystroke: false)
            default:
                if event.kind != .primaryUp { workContext.input(at: t, isKeystroke: false) }
                if event.kind == .primaryDown || event.kind == .secondaryDown || event.kind == .scroll {
                    workContext.deliberateInput(at: t)
                }
                pointer[key, default: PointerAccumulator()].add(
                    kind: event.kind, time: t,
                    dx: Double(event.dx), dy: Double(event.dy),
                    x: Double(event.x), y: Double(event.y))
            }
        }
        droppedTotal += buffer.takeDropped()
        return events
    }

    /// Secure input (password fields, stuck password managers) blocks every event tap.
    /// Detect it directly, and indirectly: the system saw key-downs but the tap did not.
    private func checkSecureInput() {
        let seen = context.keyDownsSeen.load(ordering: .relaxed)
        let newKeyDowns = seen - lastKeyDownsSeen
        lastKeyDownsSeen = seen
        guard context.capturing.load(ordering: .relaxed) else { return }

        // Only key-downs since the last drain count. Otherwise the password typed to
        // unlock the Mac would open a gap after every unlock.
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        let typedButUnseen = newKeyDowns == 0 && idle < Date().timeIntervalSince(lastDrainDate) - 1
        let blocked = IsSecureEventInputEnabled() || typedButUnseen

        if blocked {
            if gaps.open(.secureInput, at: lastDrainDate) {
                breakContinuity(isBreak: false)
                callbacks.secureInputChanged(true)
            }
        } else if gaps.close(.secureInput, at: Date()) {
            breakContinuity(isBreak: false)
            callbacks.secureInputChanged(false)
        }
    }

    private func checkTapDisabled() {
        let count = context.tapDisabledCount.load(ordering: .relaxed)
        if count != lastTapDisabledCount {
            lastTapDisabledCount = count
            // The tap was re-enabled immediately; the exact outage is unknown, so mark
            // the whole interval since the last drain conservatively.
            gaps.append(Gap(id: UUID(), start: lastDrainDate, end: Date(), reason: .tapDisabled))
            breakContinuity(isBreak: false)
        }
    }

    /// No interval may span a gap: reset the "last event" state of every accumulator.
    private func breakContinuity(isBreak: Bool) {
        for key in keyboard.keys { keyboard[key]?.breakContinuity() }
        for key in pointer.keys { pointer[key]?.breakContinuity() }
        workContext.breakContinuity(isBreak: isBreak)
    }

    private static func isBreak(_ reason: GapReason) -> Bool {
        switch reason {
        case .paused, .screenLocked, .sleep, .userSwitched, .agentRestart: true
        case .secureInput, .tapDisabled, .permissionMissing: false
        }
    }

    private func finalize() {
        let now = MonotonicClock.nanos()
        let duration = Double(now &- windowStart) / 1e9
        // Window boundaries use the monotonic clock; wall-clock is assigned only here.
        let end = Date()
        let start = end.addingTimeInterval(-duration)
        defer { reset(at: now) }

        let keyboardWindows = keyboard.compactMap { key, acc in
            acc.makeWindow(start: start, duration: duration, device: key.device,
                           appCategory: key.app, duringCall: callDuringWindow)
        }
        let pointerWindows = pointer.compactMap { key, acc in
            acc.makeWindow(start: start, duration: duration, device: key.device,
                           appCategory: key.app, duringCall: callDuringWindow)
        }
        let cameraWindows = CameraWindowBuilder.make(samples: cameraSamples, start: start, duration: duration, center: cameraCenter)
            .map { [$0] } ?? []
        let contextWindows = workContext.makeWindow(
            start: start, duration: duration, now: Double(now) / 1e9, duringCall: callDuringWindow)
            .map { [$0] } ?? []
        let closedGaps = gaps.takeClosed()

        guard !keyboardWindows.isEmpty || !pointerWindows.isEmpty
                || !cameraWindows.isEmpty || !contextWindows.isEmpty || !closedGaps.isEmpty else { return }

        callbacks.batchReady(WindowBatch(
            id: UUID(), created: end,
            keyboard: keyboardWindows, pointer: pointerWindows,
            camera: cameraWindows, gaps: closedGaps, activity: contextWindows))
    }

    private func reset(at now: UInt64) {
        windowStart = now
        keyboard.removeAll(keepingCapacity: true)
        pointer.removeAll(keepingCapacity: true)
        cameraSamples.removeAll()
        workContext.resetWindow()
        callDuringWindow = callActive
    }
}
