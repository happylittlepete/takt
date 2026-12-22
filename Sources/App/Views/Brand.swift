import AppKit
import SwiftUI

// MARK: - Colour tokens
//
// Defined as colour sets in Resources/App/Assets.xcassets (light and dark).
// Rules (docs/brand/voice.md): no green/red pairs; red only for the
// network-entitlement warning and destructive delete; starter markers use the
// primary label colour with the `sunrise` symbol.

// Declared once on `ShapeStyle where Self == Color`, so both `Color.beat` and
// `.foregroundStyle(.beat)` resolve to the same token.
extension ShapeStyle where Self == Color {
    /// Drift line, on-beat band (at ~15 % opacity), steady window, accent.
    static var beat: Color { Color("Beat") }
    /// Drifting points, end of the steady window, slow responses.
    static var drift: Color { Color("Drift") }
    /// Everything the user reported: check-ins, "Feeling it fade", events.
    static var felt: Color { Color("Felt") }
    static var ink: Color { Color("Ink") }
    static var paper: Color { Color("Paper") }
}

// MARK: - Menu bar icon

/// The Takt mark as a live display. The four ticks on the beat are the sensors, in the
/// order keyboard, pointer, app switches, camera: full height = on, stub = off. The
/// fifth, late tick stands for Takt itself and is there while it records.
///
/// A dot above the camera tick: the camera is measuring. Two bars: paused. Faint
/// ticks: a gap (locked, password field). An exclamation mark: Takt needs you.
/// A template image, so no colour and no alarm (docs/brand/voice.md).
struct MenuBarIcon: Equatable {
    enum State { case recording, paused, gap, attention }

    var state: State
    var keyboard = true
    var pointer = true
    var appSwitches = true
    var camera = false
    var cameraSampling = false

    private static let size: CGFloat = 18
    private static let tickWidth: CGFloat = 1.8
    private static let tickHeight: CGFloat = 11
    private static let stubHeight: CGFloat = 3
    /// Tick centers; the fifth is late (on the beat it would be at 14).
    private static let sensorX: [CGFloat] = [1.8, 5, 8.2, 11.4]
    private static let lateX: CGFloat = 16.2
    private static let faint: CGFloat = 0.4

    private var sensors: [Bool] { [keyboard, pointer, appSwitches, camera] }

    /// What the icon says, for VoiceOver and as help text.
    var text: String {
        switch state {
        case .recording:
            let names = zip(["keyboard", "pointer", "app switches", "camera"], sensors).filter(\.1).map(\.0)
            let on = names.isEmpty ? "all sensors off" : names.joined(separator: ", ")
            return "Takt, recording: \(on)\(cameraSampling ? ", camera measuring now" : "")"
        case .paused: return "Takt, paused"
        case .gap: return "Takt, not recording right now"
        case .attention: return "Takt needs you"
        }
    }

    func image(size: CGFloat = MenuBarIcon.size) -> NSImage {
        let icon = self
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            NSGraphicsContext.current?.cgContext.scaleBy(x: size / Self.size, y: size / Self.size)
            icon.draw()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = text
        return image
    }

    private func draw() {
        switch state {
        case .paused:
            for x in [6.2, 11.8] { Self.tick(x: x, height: Self.tickHeight, width: 2.6) }
        case .recording, .gap:
            let alpha = state == .gap ? Self.faint : 1
            for (x, on) in zip(Self.sensorX, sensors) {
                Self.tick(x: x, height: on ? Self.tickHeight : Self.stubHeight, alpha: alpha)
            }
            if state == .recording { Self.tick(x: Self.lateX, height: Self.tickHeight) }
            if cameraSampling { Self.dot(x: Self.sensorX[3], y: 1.4) }
        case .attention:
            for x in Self.sensorX { Self.tick(x: x, height: Self.tickHeight, alpha: Self.faint) }
            Self.tick(x: Self.lateX, height: 7, top: 3.5, width: 2.2)
            Self.dot(x: Self.lateX, y: 13.4)
        }
    }

    private static func tick(x: CGFloat, height: CGFloat, top: CGFloat? = nil, width: CGFloat = tickWidth,
                             alpha: CGFloat = 1) {
        NSColor.black.withAlphaComponent(alpha).setFill()
        let rect = NSRect(x: x - width / 2, y: top ?? (size - height) / 2, width: width, height: height)
        NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
    }

    private static func dot(x: CGFloat, y: CGFloat) {
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 1.3, y: y - 1.3, width: 2.6, height: 2.6)).fill()
    }
}

struct MenuBarIconView: View {
    var icon: MenuBarIcon
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: icon.image(size: size))
            .accessibilityLabel(icon.text)
            .help(icon.text)
    }
}

// MARK: - Tick progress

/// Progress drawn as ticks filling in, e.g. "finding your beat: 5 of 8".
struct TickProgress: View {
    var value: Int
    var total: Int
    var tint: Color = .beat

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<max(total, 0), id: \.self) { i in
                Capsule()
                    .fill(i < value ? AnyShapeStyle(tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 3, height: 12)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(min(value, total)) of \(total)")
    }
}

// MARK: - Quiet run

/// Shown instead of a Drift curve during the quiet run: what is being collected,
/// and a way to see the curves anyway.
struct QuietRunNotice: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            HStack(spacing: 8) {
                TickProgress(value: model.quietRunDay, total: AppModel.quietRunDays)
                    .scaleEffect(compact ? 0.8 : 1, anchor: .leading)
            }
            Text("Quiet run, day \(model.quietRunDay) of \(AppModel.quietRunDays). \(model.capturedDayCount) days captured.")
                .font(compact ? .caption : .body)
            if !compact {
                Text("Takt collects and does not judge yet, so watching a curve cannot shape what you log. The quiet run ends early once Takt can say whether it tracks you.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Show curves now") { model.revealCurves = true }
                .controlSize(compact ? .small : .regular)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
