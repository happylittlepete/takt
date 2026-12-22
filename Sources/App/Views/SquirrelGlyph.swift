import AppKit

/// The health-check mark in the menu bar: a small sitting squirrel, drawn in code
/// as a template image so it stays crisp and follows the menu bar colour.
/// With `needsAttention` it carries a dot, bottom left. No colour, no alarm.
enum SquirrelGlyph {
    private static let size = NSSize(width: 18, height: 18)
    /// The shape is drawn on a 36 × 36 grid, y down, facing left.
    private static let grid: CGFloat = 36

    static let normal = draw(needsAttention: false)
    static let attention = draw(needsAttention: true)

    private static func draw(needsAttention: Bool) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: size.width / grid, y: size.height / grid)
            NSColor.black.set()

            tail.fill()
            // A clear outline keeps the body apart from the tail at 18 pt.
            context.setBlendMode(.clear)
            body.lineWidth = 3
            body.stroke()
            context.setBlendMode(.normal)
            body.fill()
            head.fill()
            ear.fill()
            arm.fill()

            context.setBlendMode(.clear)
            NSBezierPath(ovalIn: NSRect(x: 8.4, y: 10.6, width: 2.6, height: 2.6)).fill()
            if needsAttention {
                NSBezierPath(ovalIn: NSRect(x: -1.5, y: 23.5, width: 14, height: 14)).fill()
                context.setBlendMode(.normal)
                NSBezierPath(ovalIn: NSRect(x: 0.5, y: 25.5, width: 10, height: 10)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = needsAttention
            ? "Takt health check: something needs attention" : "Takt health check: running"
        return image
    }

    private static func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }

    /// Rises from the rump, over the back, and curls outwards at the tip.
    private static var tail: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: point(20, 34))
        p.curve(to: point(34.5, 22), controlPoint1: point(29, 34.5), controlPoint2: point(34.5, 29.5))
        p.curve(to: point(29.5, 11), controlPoint1: point(34.5, 17), controlPoint2: point(29.5, 15))
        p.curve(to: point(34, 6.5), controlPoint1: point(29.5, 8), controlPoint2: point(31.5, 6.5))
        p.curve(to: point(26, 1.5), controlPoint1: point(32.5, 3), controlPoint2: point(29.5, 1.5))
        p.curve(to: point(18.5, 10), controlPoint1: point(21.5, 1.5), controlPoint2: point(18.5, 5))
        p.curve(to: point(24, 22), controlPoint1: point(18.5, 15), controlPoint2: point(24, 17))
        p.curve(to: point(20, 34), controlPoint1: point(24, 27), controlPoint2: point(22, 31))
        p.close()
        return p
    }

    /// Back, haunch and foot.
    private static var body: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: point(13, 13))
        p.curve(to: point(22.5, 27), controlPoint1: point(18, 15), controlPoint2: point(22.5, 20))
        p.curve(to: point(17, 34.5), controlPoint1: point(22.5, 32), controlPoint2: point(20.5, 34.5))
        p.line(to: point(8, 34.5))
        p.curve(to: point(10.5, 31), controlPoint1: point(6.5, 32.5), controlPoint2: point(8, 31))
        p.curve(to: point(8.5, 17), controlPoint1: point(8.5, 27), controlPoint2: point(8, 21))
        p.close()
        return p
    }

    private static var head: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: point(3, 14.5))
        p.curve(to: point(11, 7), controlPoint1: point(4.5, 10), controlPoint2: point(7, 7))
        p.curve(to: point(16.5, 13), controlPoint1: point(14.5, 7), controlPoint2: point(16.5, 9.5))
        p.curve(to: point(10, 18.5), controlPoint1: point(16.5, 17), controlPoint2: point(13.5, 18.5))
        p.curve(to: point(3, 14.5), controlPoint1: point(6.5, 18.5), controlPoint2: point(2.5, 17.5))
        p.close()
        return p
    }

    private static var ear: NSBezierPath {
        let p = NSBezierPath()
        p.move(to: point(10.5, 8.5))
        p.line(to: point(12.5, 2))
        p.line(to: point(15.5, 9.5))
        p.close()
        return p
    }

    /// Front paw, reaching forward.
    private static var arm: NSBezierPath {
        let p = NSBezierPath(roundedRect: NSRect(x: 3.5, y: 20.5, width: 9, height: 3.6), xRadius: 1.8, yRadius: 1.8)
        return p
    }
}
