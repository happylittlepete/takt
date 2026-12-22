import CoreGraphics
import Foundation
import IOKit.hid

/// Attributes input to built-in or external devices.
///
/// Per event: IOHID input-value callbacks say which device produced the last key or
/// pointer value. Only the *device* of a value is looked at, never its usage or
/// value, so no key code is read here. The tap reads the result lock-free.
///
/// Devices that claim to be a keyboard but never send key values (YubiKey, some
/// receivers) therefore no longer switch the class to "external".
///
/// Fallback when IOHIDManager cannot be opened in the sandbox: class "unknown".
@MainActor
final class DeviceMonitor {
    private let context: InputContext
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private(set) var attributionAvailable = false
    private(set) var externalDisplay = false
    var onDisplayChange: ((Bool) -> Void)?
    /// Built-in or not, per device: a value arrives for every pointer movement, so the
    /// device properties are read once and not each time.
    private var externalDevices: [IOHIDDevice: Bool] = [:]

    init(context: InputContext) {
        self.context = context
    }

    var info: DeviceInfo {
        DeviceInfo(
            keyboard: DeviceClass(rawValue: context.keyboardDevice.load(ordering: .relaxed)) ?? .unknown,
            pointer: currentPointerClass,
            externalDisplay: externalDisplay,
            perEventAttribution: attributionAvailable)
    }

    private var currentPointerClass: DeviceClass {
        guard attributionAvailable else { return .unknown }
        // Same attribution as the recorded events (InputContext.externalPointerWindowNanos).
        return DeviceClass(rawValue: context.lastPointerClass.load(ordering: .relaxed)) ?? .unknown
    }

    func start() {
        startDisplayObservation()

        let matching: [[String: Int]] = [
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse],
            [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Pointer],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)

        // Only key presses and pointer buttons/motion; values are not inspected.
        let valueMatching: [[String: Int]] = [
            [kIOHIDElementUsagePageKey: kHIDPage_KeyboardOrKeypad],
            [kIOHIDElementUsagePageKey: kHIDPage_Button],
            [kIOHIDElementUsagePageKey: kHIDPage_GenericDesktop, kIOHIDElementUsageKey: kHIDUsage_GD_X],
        ]
        IOHIDManagerSetInputValueMatchingMultiple(manager, valueMatching as CFArray)

        let opaqueSelf = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { ctx, _, _, value in
            guard let ctx else { return }
            let monitor = Unmanaged<DeviceMonitor>.fromOpaque(ctx).takeUnretainedValue()
            let element = IOHIDValueGetElement(value)
            let device = IOHIDElementGetDevice(element)
            let isKey = IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad)
            MainActor.assumeIsolated { monitor.noteValue(from: device, isKey: isKey) }
        }, opaqueSelf)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let monitor = Unmanaged<DeviceMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { _ = monitor.externalDevices.removeValue(forKey: device) }
        }, opaqueSelf)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess {
            AgentLog.lifecycle.error("IOHIDManagerOpen failed: \(result, privacy: .public); device class stays unknown")
            attributionAvailable = false
            context.perEventAttribution.store(false, ordering: .relaxed)
            store(keyboard: .unknown, pointer: .unknown)
            return
        }
        AgentLog.lifecycle.info("IOHIDManagerOpen ok: per-event device attribution active")
        attributionAvailable = true
        context.perEventAttribution.store(true, ordering: .relaxed)
        // Until the first key arrives, assume the built-in keyboard.
        store(keyboard: .builtIn, pointer: .builtIn)
    }

    private func noteValue(from device: IOHIDDevice, isKey: Bool) {
        let external = externalDevices[device] ?? {
            let value = !Self.isBuiltIn(device)
            externalDevices[device] = value
            return value
        }()
        if isKey {
            let cls: DeviceClass = external ? .external : .builtIn
            context.keyboardDevice.store(cls.rawValue, ordering: .relaxed)
        } else if external {
            context.lastExternalPointerNanos.store(MonotonicClock.nanos(), ordering: .relaxed)
        }
    }

    private func store(keyboard: DeviceClass, pointer: DeviceClass) {
        context.keyboardDevice.store(keyboard.rawValue, ordering: .relaxed)
        context.pointerDevice.store(pointer.rawValue, ordering: .relaxed)
    }

    private static func isBuiltIn(_ device: IOHIDDevice) -> Bool {
        if let builtIn = IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? Bool {
            return builtIn
        }
        let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String
        return transport == "SPI" || transport == "FIFO"
    }

    // MARK: Displays

    private func startDisplayObservation() {
        refreshDisplays()
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("NSApplicationDidChangeScreenParametersNotification"),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisplays() }
        }
    }

    func refreshDisplays() {
        let value = Self.hasExternalDisplay()
        if value != externalDisplay {
            externalDisplay = value
            onDisplayChange?(value)
        }
    }

    static func hasExternalDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }
}
