import Carbon
import Foundation

/// Global shortcut ⌃⌥E for quick entry. Carbon `RegisterEventHotKey` works in the
/// sandbox and needs no Accessibility or Input Monitoring permission: the system
/// only reports this one combination, never other keys.
@MainActor
final class HotKey {
    static let shared = HotKey()
    static let displayString = "⌃⌥E"

    var onPress: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    func setEnabled(_ enabled: Bool) {
        enabled ? register() : unregister()
    }

    private func register() {
        guard hotKeyRef == nil else { return }
        if handlerRef == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { HotKey.shared.onPress?() }
                }
                return noErr
            }, 1, &spec, nil, &handlerRef)
        }
        let id = EventHotKeyID(signature: OSType(0x5441_4B54), id: 1)   // "TAKT"
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(controlKey | optionKey), id,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }
}
