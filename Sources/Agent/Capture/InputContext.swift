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
}
