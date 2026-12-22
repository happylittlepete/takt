import CoreAudio
import CoreMediaIO
import Foundation

/// Detects video calls: another program uses the camera, or the microphone runs
/// for at least `microphoneCallSeconds` (so dictation, a voice memo or a short
/// Siri request is not a call). Property listeners only, no polling.
@MainActor
final class MediaUsageMonitor {
    private(set) var cameraInUse = false
    private(set) var microphoneInUse = false
    /// The camera keeps reporting "running" briefly after our own sample stops.
    /// During this grace period camera use is still attributed to us, not to a call.
    static let ownCameraGrace: TimeInterval = 10
    /// Microphone use shorter than this is not a call.
    static let microphoneCallSeconds: TimeInterval = 60
    private var microphoneSince: Date?

    /// True while our own Vision service samples, so our camera use is not a "call".
    var ownCameraSampling = false {
        didSet {
            if oldValue, !ownCameraSampling {
                ownCameraGraceUntil = Date().addingTimeInterval(Self.ownCameraGrace)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.ownCameraGrace + 0.5) { [weak self] in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
            notify()
        }
    }
    var onChange: ((Bool) -> Void)?

    private var ownCameraGraceUntil = Date.distantPast
    private var cameraIsOurs: Bool { ownCameraSampling || Date() < ownCameraGraceUntil }

    private var microphoneLongEnough: Bool {
        guard microphoneInUse, let since = microphoneSince else { return false }
        return Date().timeIntervalSince(since) >= Self.microphoneCallSeconds
    }

    var inCall: Bool { microphoneLongEnough || (cameraInUse && !cameraIsOurs) }
    var isCameraBusyElsewhere: Bool { cameraInUse && !cameraIsOurs }

    private var lastReported: Bool?
    private var watchedCameras: Set<CMIOObjectID> = []
    private var watchedInput: AudioObjectID?
    private var inputListener: AudioObjectPropertyListenerBlock?

    func start() {
        refresh()
        watchCameras()
        var devicesAddress = Self.cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &devicesAddress, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.watchCameras()
                self?.refresh()
            }
        }

        watchDefaultInput()
        // Headset plugged in, AirPods connected: the default input changes and the
        // listener has to move to the new device.
        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddress, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.watchDefaultInput()
                self?.refresh()
            }
        }
    }

    private func watchCameras() {
        for device in Self.cameraDevices() where !watchedCameras.contains(device) {
            var address = Self.cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            let status = CMIOObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            if status == noErr { watchedCameras.insert(device) }
        }
    }

    private func watchDefaultInput() {
        let current = Self.defaultInputDevice()
        guard current != watchedInput else { return }
        var address = Self.runningAddress
        if let old = watchedInput, let listener = inputListener {
            AudioObjectRemovePropertyListenerBlock(old, &address, DispatchQueue.main, listener)
        }
        watchedInput = nil
        inputListener = nil
        guard let current else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        if AudioObjectAddPropertyListenerBlock(current, &address, DispatchQueue.main, listener) == noErr {
            watchedInput = current
            inputListener = listener
        }
    }

    private static var runningAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    private func refresh() {
        cameraInUse = Self.cameraDevices().contains(where: Self.cameraIsRunning)
        let micNow = Self.defaultInputDevice().map(Self.audioIsRunning) ?? false
        if micNow, !microphoneInUse {
            microphoneSince = Date()
            // Re-check once the microphone has run long enough to count as a call.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.microphoneCallSeconds + 0.5) { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            }
        } else if !micNow {
            microphoneSince = nil
        }
        microphoneInUse = micNow
        notify()
    }

    private func notify() {
        let value = inCall
        guard value != lastReported else { return }
        lastReported = value
        onChange?(value)
    }

    // MARK: CoreMediaIO

    private static func cmioAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: selector,
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        var address = cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else { return [] }
        return devices
    }

    private static func cameraIsRunning(_ device: CMIOObjectID) -> Bool {
        var address = cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        var running: UInt32 = 0
        var used: UInt32 = 0
        let status = CMIOObjectGetPropertyData(device, &address, 0, nil,
                                               UInt32(MemoryLayout<UInt32>.size), &used, &running)
        return status == noErr && running != 0
    }

    // MARK: CoreAudio

    private static func defaultInputDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    private static func audioIsRunning(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running)
        return status == noErr && running != 0
    }
}
