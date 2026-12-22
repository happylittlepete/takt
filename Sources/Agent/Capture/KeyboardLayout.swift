import Carbon
import Foundation

/// Finds the key that means "undo" (Cmd-Z) on the current keyboard layout, because
/// Z moves between layouts (QWERTZ, AZERTY). Only this one position is looked up;
/// the tap compares with it and keeps the category.
@MainActor
final class KeyboardLayout {
    private let context: InputContext
    private var token: NSObjectProtocol?

    init(context: InputContext) {
        self.context = context
    }

    func start() {
        refresh()
        token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh() {
        context.undoKeyCode.store(Self.keyCode(producing: "z") ?? KeyClassifier.ansiZ, ordering: .relaxed)
    }

    static func keyCode(producing letter: String) -> Int64? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        // With Cmd held: some layouts switch to QWERTY for shortcuts.
        let modifiers = UInt32(cmdKey >> 8) & 0xFF
        return data.withUnsafeBytes { bytes -> Int64? in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in UInt16(0)..<51 {
                var dead: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
                if status == noErr, length == 1,
                   String(utf16CodeUnits: characters, count: 1).lowercased() == letter { return Int64(code) }
            }
            return nil
        }
    }
}
