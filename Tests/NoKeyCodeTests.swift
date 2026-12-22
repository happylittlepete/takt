import CoreGraphics
import Foundation
import Testing

/// "No key code leaves the callback": the types that leave the callback and
/// the agent must not be able to carry a key code or character.
struct NoKeyCodeTests {
    @Test func rawEventHasOnlyAllowedFields() {
        let labels = Set(Mirror(reflecting: RawInputEvent.zero).children.compactMap(\.label))
        #expect(labels == ["timestamp", "kind", "keyCategory", "device", "appCategory", "dx", "dy", "x", "y", "holdMs"])
    }

    @Test func keyCategoryIsAClosedSmallEnum() {
        #expect(KeyCategory.allCases.count == 9)
        #expect(MemoryLayout<KeyCategory>.size == 1)
    }

    @Test func persistedTypesHaveNoKeyFields() throws {
        let window = KeyboardWindow(
            id: UUID(), start: Date(), duration: 900, device: .builtIn, appCategory: .writing,
            keystrokes: 100, holdMedianMs: 90, holdSpreadMs: 20,
            pauseP25Ms: 120, pauseP50Ms: 180, pauseP75Ms: 300, pauseP90Ms: 800,
            longPauseShare: 0.05, deleteRate: 0.08, meanBurstLength: 25, duringCall: false)
        var full = window
        full.ikiMedianMs = 150; full.ikiMadMs = 30; full.ikiCV = 0.4; full.ikiTailRatio = 2
        full.preWordPauseMs = 300; full.intraWordPauseMs = 140; full.correctionDepth = 1.5; full.longCorrectionShare = 0.1
        full.metrics = 2; full.correctionLoad = 0.1; full.restartRate = 1; full.undoRate = 0.5; full.correctionPauseMs = 400
        let context = ContextWindow(
            id: UUID(), start: Date(), duration: 900, activeSeconds: 600, appSwitches: 4, dwellMedianSec: 120,
            idleLapses: 2, idleLapseSeconds: 40, minutesSinceBreak: 50, keystrokes: 900, typingSessions: 3, duringCall: false)
        var fullContext = context
        fullContext.resumeLatencyMedianSec = 1.2
        fullContext.resumeLatencyTailRatio = 2.5
        let batch = WindowBatch(id: UUID(), created: Date(), keyboard: [full], pointer: [], camera: [], gaps: [], activity: [fullContext])
        let json = String(decoding: XPCCoding.encode(batch), as: UTF8.self).lowercased()
        for forbidden in ["keycode", "character", "chars", "text", "string"] {
            #expect(!json.contains(forbidden), "found \(forbidden)")
        }
    }

    @Test func classifierMapsKeysToCategories() {
        #expect(KeyClassifier.category(keyCode: 0, flags: []) == .character)        // a
        #expect(KeyClassifier.category(keyCode: 49, flags: []) == .space)
        #expect(KeyClassifier.category(keyCode: 51, flags: []) == .delete)
        #expect(KeyClassifier.category(keyCode: 36, flags: []) == .enter)
        #expect(KeyClassifier.category(keyCode: 123, flags: []) == .navigation)
        #expect(KeyClassifier.category(keyCode: 56, flags: []) == .modifier)
        #expect(KeyClassifier.category(keyCode: 8, flags: .maskCommand) == .shortcut) // cmd-c
        #expect(KeyClassifier.category(keyCode: 0, flags: .maskShift) == .character)
        #expect(KeyClassifier.category(keyCode: 53, flags: []) == .other)            // escape
    }

    @Test func undoFollowsTheKeyboardLayout() {
        let ansi: Int64 = 6, german: Int64 = 16      // the key labelled Z
        #expect(KeyClassifier.category(keyCode: ansi, flags: .maskCommand) == .undo)
        #expect(KeyClassifier.category(keyCode: german, flags: .maskCommand, undoKeyCode: german) == .undo)
        #expect(KeyClassifier.category(keyCode: ansi, flags: .maskCommand, undoKeyCode: german) == .shortcut)
        // Redo brings something back, and a plain z is a letter.
        #expect(KeyClassifier.category(keyCode: ansi, flags: [.maskCommand, .maskShift]) == .shortcut)
        #expect(KeyClassifier.category(keyCode: ansi, flags: []) == .character)
    }

    @Test func modifierDirectionFromFlags() {
        #expect(KeyClassifier.modifierIsDown(keyCode: 55, flags: .maskCommand))
        #expect(!KeyClassifier.modifierIsDown(keyCode: 55, flags: []))
    }
}
