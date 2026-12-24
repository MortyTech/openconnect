import AppKit

/// The mark: an O with a network cable wound around it.
enum Glyph {
    enum Status { case off, busy, on }

    /// Menu bar: the O is empty when off, has a small dot while busy and a big one when connected.
    static func menuBar(_ status: Status, description: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            let centre = NSPoint(x: bounds.midX, y: bounds.midY), unit = bounds.width / 18
            NSColor.black.set()
            // Four arcs with slanted gaps: the turns of the cable.
            for i in 0..<4 {
                let start = CGFloat(i) * 90 + 57
                let inner = 4.9 * unit, outer = 7.9 * unit, slant: CGFloat = 16
                let arc = NSBezierPath()
                arc.appendArc(withCenter: centre, radius: outer, startAngle: start, endAngle: start + 72)
                arc.appendArc(withCenter: centre, radius: inner, startAngle: start + 72 + slant - 4, endAngle: start + slant + 4, clockwise: true)
                arc.close()
                arc.fill()
            }
            let dot = (status == .on ? 2.9 : status == .busy ? 1.4 : 0) * unit
            NSBezierPath(ovalIn: NSRect(x: centre.x - dot, y: centre.y - dot, width: 2 * dot, height: 2 * dot)).fill()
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

        let tileColor = NSColor(srgbRed: 0.09, green: 0.36, blue: 0.93, alpha: 1)
        let cableColor = NSColor(srgbRed: 1.0, green: 0.78, blue: 0.20, alpha: 1)
        tileColor.set()
        NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()

        let centre = NSPoint(x: 512, y: 566), radius: CGFloat = 206, ringWidth: CGFloat = 104, cable: CGFloat = 42
        let turns: CGFloat = 5, reach = ringWidth / 2 + cable / 2 + 8
        // The cable goes once around the O. Phase 0 is outside the ring, .pi inside it.
        func point(_ phase: CGFloat) -> NSPoint {
            let angle = -.pi / 2 - phase / turns
            let r = radius + reach * cos(phase)
            return NSPoint(x: centre.x + r * cos(angle), y: centre.y + r * sin(angle))
        }
        func circle(_ r: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: NSRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
        }
        func stroke(_ path: NSBezierPath, _ width: CGFloat, _ color: NSColor) {
            color.set()
            path.lineWidth = width
            path.stroke()
        }

        let ring = circle(radius + ringWidth / 2)
        ring.append(circle(radius - ringWidth / 2).reversed)
        NSColor.white.set()
        ring.fill()

        // Only the front half of each turn is drawn, cut at the ring, with a gap in the tile colour around it.
        // The first turn also has the straight tail that ends in the plug.
        let plug = NSRect(x: 690, y: point(0).y - 50, width: 112, height: 100)
        for turn in 0..<Int(turns) {
            let from = CGFloat(turn) * 2 * .pi, path = NSBezierPath()
            path.lineJoinStyle = .round
            if turn == 0 {
                path.move(to: NSPoint(x: plug.minX - 10, y: point(0).y))
                path.line(to: point(0))
            } else {
                path.move(to: point(from))
            }
            for step in 1...32 { path.line(to: point(from + .pi * CGFloat(step) / 32)) }

            NSGraphicsContext.saveGraphicsState()
            let clip = circle(radius + ringWidth / 2 + (turn == 0 ? 400 : 0))
            clip.append(circle(radius - ringWidth / 2).reversed)
            clip.addClip()
            stroke(path, cable + 36, tileColor)
            stroke(path, cable, cableColor)
            NSGraphicsContext.restoreGraphicsState()
        }

        NSColor.white.set()
        NSBezierPath(roundedRect: plug, xRadius: 18, yRadius: 18).fill()
        cableColor.set()
        NSBezierPath(roundedRect: NSRect(x: plug.minX - 26, y: plug.midY - 30, width: 34, height: 60), xRadius: 8, yRadius: 8).fill()
        tileColor.set()
        for i in -1...1 {
            NSBezierPath(roundedRect: NSRect(x: plug.maxX - 50, y: plug.midY + CGFloat(i) * 26 - 6, width: 34, height: 12), xRadius: 4, yRadius: 4).fill()
        }
    }
}
