import Foundation

enum RawEventKind: UInt8, Sendable {
    case keyDown
    case keyUp
    /// A held delete key, or one more letter of a word-wise delete. No other key repeats.
    case deleteRepeat
    case pointerMove
    case primaryDown
    case primaryUp
    case secondaryDown
    case scroll
}

/// One reduced input event as it sits in the ring buffer.
///
/// Privacy by construction: there is no field for a key code or character.
/// `Tests/NoKeyCodeTests.swift` enforces the exact field list.
struct RawInputEvent: Sendable {
    /// Raw CGEvent timestamp (monotonic, boot-relative). Not wall-clock time.
    var timestamp: UInt64
    var kind: RawEventKind
    var keyCategory: KeyCategory
    var device: DeviceClass
    var appCategory: AppCategory
    /// Pointer delta (moves) or scroll delta (scroll).
    var dx: Float
    var dy: Float
    /// Pointer location in global display coordinates.
    var x: Float
    var y: Float
    /// Key-up only: hold time of this key in ms, matched in the tap callback by key
    /// code (the code itself is used transiently and never stored). 0 if unknown.
    var holdMs: Float = 0

    static let zero = RawInputEvent(
        timestamp: 0, kind: .pointerMove, keyCategory: .other, device: .unknown,
        appCategory: .other, dx: 0, dy: 0, x: 0, y: 0, holdMs: 0
    )
}

enum MonotonicClock {
    /// Nanoseconds since boot, excluding sleep.
    static func nanos() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }
}

/// CGEvent timestamps are documented as nanoseconds, but on Apple Silicon they
/// match `mach_absolute_time` ticks. Calibrate once against both clocks.
struct EventTimestampConverter {
    private var scale: Double?

    mutating func nanos(_ timestamp: UInt64) -> UInt64 {
        if scale == nil { calibrate(timestamp) }
        return UInt64(Double(timestamp) * (scale ?? 1))
    }

    private mutating func calibrate(_ timestamp: UInt64) {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let tickScale = Double(timebase.numer) / Double(timebase.denom)
        let nowNanos = Double(MonotonicClock.nanos())
        let nowTicks = Double(mach_absolute_time())
        let distanceIfNanos = abs(nowNanos - Double(timestamp))
        let distanceIfTicks = abs(nowTicks - Double(timestamp)) * tickScale
        scale = distanceIfTicks < distanceIfNanos ? tickScale : 1.0
    }
}
