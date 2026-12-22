import CoreGraphics
import Synchronization

/// State the event tap callback reads lock-free. Written by monitors on the main thread.
final class InputContext: Sendable {
    let appCategory = Atomic<UInt8>(AppCategory.other.rawValue)
    let keyboardDevice = Atomic<UInt8>(DeviceClass.unknown.rawValue)
    let pointerDevice = Atomic<UInt8>(DeviceClass.unknown.rawValue)
    /// False while paused, locked, asleep or without permission: callback drops everything.
    let capturing = Atomic<Bool>(false)
    /// Incremented by the callback when the system disabled the tap.
    let tapDisabledCount = Atomic<Int>(0)
    /// Key-downs seen by the tap, for the secure-input watchdog.
    let keyDownsSeen = Atomic<Int>(0)

    /// Monotonic nanos of the last input from a person, never from a program. 0 = none yet.
    let lastPersonInputNanos = Atomic<UInt64>(0)

    /// Position of the undo key on the current layout (see `KeyboardLayout`).
    let undoKeyCode = Atomic<Int64>(KeyClassifier.ansiZ)

    /// Sensor switches from the app. Off = the callback drops that kind of event.
    let keyboardEnabled = Atomic<Bool>(true)
    let pointerEnabled = Atomic<Bool>(true)

    /// True when IOHID input values tell which device produced the last event.
    let perEventAttribution = Atomic<Bool>(false)
    /// Monotonic nanos of the last value from an external pointing device.
    let lastExternalPointerNanos = Atomic<UInt64>(0)
    /// Class the tap gave the most recent pointer event. The status view shows
    /// this, so it can never disagree with what is recorded.
    let lastPointerClass = Atomic<UInt8>(DeviceClass.unknown.rawValue)

    /// Pointer events within this time after an external pointer HID value are
    /// attributed to it. The one rule for "external pointer", used by the tap.
    static let externalPointerWindowNanos: UInt64 = 300_000_000

    /// Whether a person used the keyboard or pointer in the last `seconds`. The system's own
    /// idle time cannot answer this: input sent by a program resets it as well.
    func personActive(within seconds: Double, now: UInt64 = MonotonicClock.nanos()) -> Bool {
        let last = lastPersonInputNanos.load(ordering: .relaxed)
        guard last > 0 else { return false }
        return now <= last || Double(now - last) / 1e9 < seconds
    }
}

/// Tells a person's input from input sent by a program: an AI agent that controls the
/// desktop, a mouse jiggler, a text expander.
enum InputOrigin {
    /// macOS stamps an event a program posts with the process ID of that program.
    /// Events from a keyboard, mouse or trackpad carry 0. Only "0 or not" is looked at.
    @inline(__always)
    static func isPerson(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUnixProcessID) == 0
    }
}
