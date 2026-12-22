import CoreGraphics

/// Reduces a key code to a category. The key code enters this function and does
/// not leave it: callers pass it straight from the event and keep only the result.
enum KeyClassifier {
    /// Position of Z on a US keyboard. On a German one Z sits elsewhere, so the agent
    /// passes the position for the current layout (`KeyboardLayout`).
    static let ansiZ: Int64 = 6

    @inline(__always)
    static func category(keyCode: Int64, flags: CGEventFlags, undoKeyCode: Int64 = ansiZ) -> KeyCategory {
        switch keyCode {
        case 49:
            return .space
        case 51, 117:
            return .delete
        case 36, 76:
            return .enter
        case 123, 124, 125, 126, 115, 116, 119, 121:
            return .navigation
        case 54...63:
            return .modifier
        case 48, 53, 114,
             96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113, 118, 120, 122,
             64, 79, 80, 90:
            return .other
        default:
            if keyCode == undoKeyCode, flags.contains(.maskCommand),
               flags.isDisjoint(with: [.maskShift, .maskControl, .maskAlternate]) {
                return .undo
            }
            if flags.contains(.maskCommand) || flags.contains(.maskControl) {
                return .shortcut
            }
            return .character
        }
    }

    /// `flagsChanged` events carry no direction; derive it from the flag mask.
    @inline(__always)
    static func modifierIsDown(keyCode: Int64, flags: CGEventFlags) -> Bool {
        switch keyCode {
        case 54, 55: return flags.contains(.maskCommand)
        case 56, 60: return flags.contains(.maskShift)
        case 58, 61: return flags.contains(.maskAlternate)
        case 59, 62: return flags.contains(.maskControl)
        case 57: return flags.contains(.maskAlphaShift)
        case 63: return flags.contains(.maskSecondaryFn)
        default: return false
        }
    }
}
