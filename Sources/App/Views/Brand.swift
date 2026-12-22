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

// MARK: - Menu bar glyph

/// The Takt mark reduced to a template image for the menu bar: five ticks,
/// four on the beat, one late. Drawn in code so it stays crisp at every scale.
enum MenuBarGlyph: Equatable {
    case recording
    case cameraSampling
    case paused
    case gap
    case attention

    private static let size = NSSize(width: 18, height: 18)
    private static let tickWidth: CGFloat = 1.6
    private static let tickTop: CGFloat = 4
    private static let tickHeight: CGFloat = 10
    /// On-beat tick centers; the fifth is late (expected at 14.0).
    private static let onBeat: [CGFloat] = [2, 5, 8, 11]
    private static let late: CGFloat = 16.2

    /// nil for `.attention`, which uses an SF Symbol.
    var image: NSImage? {
        switch self {
        case .attention: return nil
        case .recording: return Self.draw(ticks: Self.onBeat + [Self.late])
        case .cameraSampling: return Self.draw(ticks: Self.onBeat + [Self.late], dot: true)
        case .paused: return Self.draw(ticks: [6, 12], width: 2.2)
        case .gap: return Self.draw(ticks: [2, 5, 11, 14])
        }
    }

    private static func draw(ticks: [CGFloat], width: CGFloat = tickWidth, dot: Bool = false) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            for x in ticks {
                let rect = NSRect(x: x - width / 2, y: tickTop, width: width, height: tickHeight)
                NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
            }
            if dot {
                NSBezierPath(ovalIn: NSRect(x: late - 1.4, y: 0.4, width: 2.8, height: 2.8)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Takt"
        return image
    }
}

struct MenuBarGlyphView: View {
    var glyph: MenuBarGlyph

    var body: some View {
        if let image = glyph.image {
            Image(nsImage: image)
        } else {
            Image(systemName: "exclamationmark.triangle")
        }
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
