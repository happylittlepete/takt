import CoreGraphics
import Foundation

/// Listen-only CGEvent tap on its own thread with its own run loop.
///
/// `.listenOnly` needs only "Input Monitoring" (not Accessibility), works in the
/// sandbox, and makes it technically impossible to alter or inject input.
final class EventTap: @unchecked Sendable {
    let buffer: EventRingBuffer
    let context: InputContext

    // Touched only on the tap thread after start.
    fileprivate var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    /// Key-down timestamps indexed by key code, tap thread only. Lets the callback pair
    /// down and up exactly; only the resulting duration leaves the callback.
    private let downTimes: UnsafeMutablePointer<UInt64> = {
        let p = UnsafeMutablePointer<UInt64>.allocate(capacity: 128)
        p.initialize(repeating: 0, count: 128)
        return p
    }()
    private var converter = EventTimestampConverter()

    init(buffer: EventRingBuffer, context: InputContext) {
        self.buffer = buffer
        self.context = context
    }

    var isRunning: Bool { thread != nil }

    /// Option-delete removes a word: counted as a run of this many deletes.
    private static let wordLength = 5

    /// Trackpad touch events (NSEvent type 29) are left out on purpose: they arrive by the
    /// hundred while a finger rests on the pad and say nothing that moves and scrolls do not.
    private static let eventMask: CGEventMask = {
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown,
            .scrollWheel,
        ]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }()

    /// Starts the tap thread. Returns false if the tap could not be created
    /// (typically: Input Monitoring not granted).
    func start() -> Bool {
        guard thread == nil else { return true }
        final class Result: @unchecked Sendable { var ok = false }
        let result = Result()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            result.ok = self.installOnCurrentThread()
            ready.signal()
            if result.ok { CFRunLoopRun() }
        }
        thread.name = "io.github.happylittlepete.takt.agent.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        if result.ok { self.thread = thread }
        return result.ok
    }

    func stop() {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
            if let port {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            port = nil
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(runLoop)
        self.runLoop = nil
        self.thread = nil
    }

    private func installOnCurrentThread() -> Bool {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: Self.eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.port = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        runLoop = loop
        return true
    }

    // MARK: Callback body — minimal: read fields, reduce, push. Nothing else.

    @inline(__always)
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            context.tapDisabledCount.add(1, ordering: .relaxed)
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        default:
            break
        }

        guard context.capturing.load(ordering: .relaxed) else { return }

        // Counted before the origin check: the secure-input watchdog compares this with what
        // the system saw, and the system sees input from programs too.
        if type == .keyDown { context.keyDownsSeen.add(1, ordering: .relaxed) }

        // An agent that types or moves the pointer has a rhythm, but not yours.
        guard InputOrigin.isPerson(event) else { return }
        context.lastPersonInputNanos.store(MonotonicClock.nanos(), ordering: .relaxed)

        let timestamp = event.timestamp
        let app = AppCategory(rawValue: context.appCategory.load(ordering: .relaxed)) ?? .other

        switch type {
        case .keyDown:
            guard context.keyboardEnabled.load(ordering: .relaxed) else { return }
            // Key code is read, reduced and used as an array index here; it is not stored anywhere else.
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let category = KeyClassifier.category(keyCode: code, flags: event.flags,
                                                  undoKeyCode: context.undoKeyCode.load(ordering: .relaxed))
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                // Holding delete wipes a sentence: that is a correction. Other held keys are not rhythm.
                if category == .delete { pushKey(timestamp, .deleteRepeat, category, app) }
                return
            }
            if code >= 0, code < 128 { downTimes[Int(code)] = timestamp }
            pushKey(timestamp, .keyDown, category, app)
            if category == .delete, event.flags.contains(.maskAlternate) {
                for _ in 1..<Self.wordLength { pushKey(timestamp, .deleteRepeat, category, app) }
            }

        case .keyUp:
            guard context.keyboardEnabled.load(ordering: .relaxed) else { return }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let category = KeyClassifier.category(keyCode: code, flags: event.flags,
                                                  undoKeyCode: context.undoKeyCode.load(ordering: .relaxed))
            var hold: Float = 0
            if code >= 0, code < 128 {
                let down = downTimes[Int(code)]
                downTimes[Int(code)] = 0
                if down > 0, timestamp > down {
                    let ms = Double(converter.nanos(timestamp) &- converter.nanos(down)) / 1e6
                    if ms < 2000 { hold = Float(ms) }
                }
            }
            pushKey(timestamp, .keyUp, category, app, holdMs: hold)

        case .flagsChanged:
            guard context.keyboardEnabled.load(ordering: .relaxed) else { return }
            let down = KeyClassifier.modifierIsDown(
                keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
            pushKey(timestamp, down ? .keyDown : .keyUp, .modifier, app)

        case _ where !context.pointerEnabled.load(ordering: .relaxed):
            return

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            pushPointer(timestamp, .pointerMove, event, app,
                        dx: Float(event.getDoubleValueField(.mouseEventDeltaX)),
                        dy: Float(event.getDoubleValueField(.mouseEventDeltaY)))

        case .leftMouseDown:
            pushPointer(timestamp, .primaryDown, event, app, dx: 0, dy: 0)

        case .leftMouseUp:
            pushPointer(timestamp, .primaryUp, event, app, dx: 0, dy: 0)

        case .rightMouseDown:
            pushPointer(timestamp, .secondaryDown, event, app, dx: 0, dy: 0)

        case .scrollWheel:
            // After a flick the page coasts on for a second or more. That is physics, not you.
            guard event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 else { return }
            pushPointer(timestamp, .scroll, event, app,
                        dx: Float(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)),
                        dy: Float(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)))

        default:
            break
        }
    }

    @inline(__always)
    private func pushKey(_ timestamp: UInt64, _ kind: RawEventKind, _ category: KeyCategory,
                         _ app: AppCategory, holdMs: Float = 0) {
        let device = DeviceClass(rawValue: context.keyboardDevice.load(ordering: .relaxed)) ?? .unknown
        buffer.push(RawInputEvent(
            timestamp: timestamp, kind: kind, keyCategory: category, device: device,
            appCategory: app, dx: 0, dy: 0, x: 0, y: 0, holdMs: holdMs))
    }

    @inline(__always)
    private func pushPointer(_ timestamp: UInt64, _ kind: RawEventKind, _ event: CGEvent,
                             _ app: AppCategory, dx: Float, dy: Float) {
        var device = DeviceClass(rawValue: context.pointerDevice.load(ordering: .relaxed)) ?? .unknown
        if context.perEventAttribution.load(ordering: .relaxed) {
            let last = context.lastExternalPointerNanos.load(ordering: .relaxed)
            device = last > 0 && MonotonicClock.nanos() &- last < InputContext.externalPointerWindowNanos ? .external : .builtIn
        }
        context.lastPointerClass.store(device.rawValue, ordering: .relaxed)
        let location = event.location
        buffer.push(RawInputEvent(
            timestamp: timestamp, kind: kind, keyCategory: .other, device: device,
            appCategory: app, dx: dx, dy: dy, x: Float(location.x), y: Float(location.y)))
    }
}

/// C callback. Listen-only: the return value is ignored by the system.
private func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
