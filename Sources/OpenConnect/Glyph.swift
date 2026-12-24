import AppKit

/// The mark: an O with network cables wound around it.
enum Glyph {
    enum Status { case off, busy, on }

    /// The letter: an upright oval ring.
    private struct Ring {
        let centre: NSPoint, a: CGFloat, b: CGFloat, width: CGFloat

        var path: NSBezierPath {
            let path = NSBezierPath(ovalIn: NSRect(x: centre.x - a, y: centre.y - b, width: 2 * a, height: 2 * b))
            path.lineWidth = width
            return path
        }

        /// A cable wound around the ring. Phase 0 is the middle of the first turn's front, and a full
        /// turn is 2π. The cable is outside the ring at π/2, behind it, and in the hole at 3π/2.
        func coil(from: CGFloat, to: CGFloat, at angle: CGFloat, pitch: CGFloat, reach: CGFloat) -> [NSPoint] {
            (0...80).map { step in
                let phase = from + (to - from) * CGFloat(step) / 80
                let t = (angle + pitch * phase / (2 * .pi)) * .pi / 180
                let nx = cos(t) / a, ny = sin(t) / b, length = hypot(nx, ny), r = reach * sin(phase)
                return NSPoint(x: centre.x + a * cos(t) + r * nx / length, y: centre.y + b * sin(t) + r * ny / length)
            }
        }
    }

    private static func line(_ points: [NSPoint], _ width: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: points[0])
        points.dropFirst().forEach { path.line(to: $0) }
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    /// Menu bar: the cable has its plug only when connected. When off, the menu bar also dims the mark.
    static func menuBar(_ status: Status, description: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: bounds.minX, y: bounds.minY)
            context.scaleBy(x: bounds.width / 18, y: bounds.height / 18)
            // A layer of its own, so that the gaps are cut out of the mark and not out of the menu bar.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { context.endTransparencyLayer() }

            NSColor.black.set()
            let ring = Ring(centre: NSPoint(x: 11.4, y: 9), a: 4.7, b: 6.4, width: 2.3)
            ring.path.stroke()
            let turn = ring.coil(from: -.pi / 2, to: .pi / 2, at: 142, pitch: 26, reach: 1.5), end = turn.last!
            context.setBlendMode(.clear)
            line(turn, 3.3).stroke()
            context.setBlendMode(.normal)
            let cable = line(turn, 1.6)
            cable.curve(to: NSPoint(x: 2.2, y: 7), controlPoint1: NSPoint(x: end.x - 1.8, y: end.y + 0.3), controlPoint2: NSPoint(x: 2.2, y: 10.2))
            cable.stroke()
            if status == .on { NSBezierPath(roundedRect: NSRect(x: 0.5, y: 2.6, width: 3.4, height: 4.8), xRadius: 0.8, yRadius: 0.8).fill() }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    /// The app icon on Apple's 1024 grid: an 824 point rounded tile.
    static func appIcon(in bounds: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let scale = NSAffineTransform()
        scale.translateX(by: bounds.minX, yBy: bounds.minY)
        scale.scale(by: bounds.width / 1024)
        scale.concat()

        let tile = NSColor(srgbRed: 0.10, green: 0.14, blue: 0.27, alpha: 1)
        let letter = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)
        let green = NSColor(srgbRed: 0.05, green: 0.70, blue: 0.56, alpha: 1)
        let blue = NSColor(srgbRed: 0.14, green: 0.45, blue: 1.0, alpha: 1)
        tile.set()
        NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()

        let ring = Ring(centre: NSPoint(x: 520, y: 520), a: 200, b: 238, width: 128), cable: CGFloat = 28
        func coil(_ from: CGFloat, _ to: CGFloat, _ angle: CGFloat) -> [NSPoint] {
            ring.coil(from: from * .pi, to: to * .pi, at: angle, pitch: 14, reach: 80)
        }
        /// Three turns: behind the letter or in front of it.
        func turns(_ color: NSColor, at angle: CGFloat, front: Bool, last: CGFloat) {
            color.set()
            for turn in 0..<3 {
                let middle = CGFloat(turn) * 2
                if front { line(coil(middle - 0.5, middle + 0.5, angle), cable).stroke() }
                else { line(coil(middle + 0.5, turn == 2 ? last : middle + 1.5, angle), cable).stroke() }
            }
        }
        /// A plug at the end of a cable that arrives in the direction `angle` (degrees).
        func plug(_ color: NSColor, at point: NSPoint, angle: CGFloat) {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let turn = NSAffineTransform()
            turn.translateX(by: point.x, yBy: point.y)
            turn.rotate(byDegrees: angle)
            turn.concat()
            letter.set()
            NSBezierPath(roundedRect: NSRect(x: 60, y: -35, width: 72, height: 70), xRadius: 8, yRadius: 8).fill()
            tile.set()
            for y in [-21, 7] as [CGFloat] { NSBezierPath(rect: NSRect(x: 92, y: y, width: 20, height: 14)).fill() }
            color.set()
            NSBezierPath(roundedRect: NSRect(x: -8, y: -44, width: 84, height: 88), xRadius: 18, yRadius: 18).fill()
        }

        turns(green, at: 122, front: false, last: 4.5)
        turns(blue, at: 214, front: false, last: 5.5)
        letter.set()
        ring.path.stroke()
        turns(green, at: 122, front: true, last: 0)
        turns(blue, at: 214, front: true, last: 0)

        // The green cable leaves on the outside, the blue one through the hole and over the letter.
        let greenEnd = coil(4.4, 4.5, 122).last!, greenTail = line([greenEnd], cable)
        greenTail.curve(to: NSPoint(x: 196, y: 600), controlPoint1: NSPoint(x: greenEnd.x - 50, y: greenEnd.y + 12), controlPoint2: NSPoint(x: 196, y: 685))
        green.set()
        greenTail.stroke()
        plug(green, at: NSPoint(x: 196, y: 600), angle: -90)

        let blueEnd = coil(5.4, 5.5, 214).last!, blueTail = line([blueEnd], cable)
        blueTail.curve(to: NSPoint(x: 770, y: 440), controlPoint1: NSPoint(x: blueEnd.x + 90, y: blueEnd.y - 20), controlPoint2: NSPoint(x: 640, y: 450))
        blueTail.curve(to: NSPoint(x: 800, y: 290), controlPoint1: NSPoint(x: 890, y: 430), controlPoint2: NSPoint(x: 890, y: 310))
        blue.set()
        blueTail.stroke()
        plug(blue, at: NSPoint(x: 800, y: 290), angle: 192)
    }
}
