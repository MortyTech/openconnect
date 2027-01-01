import AppKit

/// The mark: two linked rings, for two kinds of VPN that are up at the same time.
enum Glyph {
    enum Status { case off, busy, on }

    /// The left ring is in front where they cross at the top, the right one at the bottom.
    private struct Rings {
        let centre: NSPoint
        /// Between the middles of the two rings.
        let distance: CGFloat
        let a: CGFloat, b: CGFloat, width: CGFloat, gap: CGFloat

        func draw(left: NSColor, right: NSColor) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            // A layer of its own, so that the gaps are cut out of the mark and not out of what is behind it.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { context.endTransparencyLayer() }
            right.set()
            ring(1, width).stroke()
            left.set()
            ring(-1, width).stroke()
            for (side, color, bottom) in [(-1, left, centre.y), (1, right, centre.y - 2 * b)] as [(CGFloat, NSColor, CGFloat)] {
                context.saveGState()
                context.clip(to: CGRect(x: centre.x - 4 * a, y: bottom, width: 8 * a, height: 2 * b))
                context.setBlendMode(.clear)
                ring(side, width + 2 * gap).stroke()
                context.setBlendMode(.normal)
                color.set()
                ring(side, width).stroke()
                context.restoreGState()
            }
        }

        private func ring(_ side: CGFloat, _ width: CGFloat) -> NSBezierPath {
            let path = NSBezierPath(ovalIn: NSRect(x: centre.x + side * distance / 2 - a, y: centre.y - b, width: 2 * a, height: 2 * b))
            path.lineWidth = width
            return path
        }
    }

    private static func scale(to bounds: NSRect, grid: CGFloat) {
        let scale = NSAffineTransform()
        scale.translateX(by: bounds.minX, yBy: bounds.minY)
        scale.scale(by: bounds.width / grid)
        scale.concat()
    }

    /// Menu bar: one ring is pale while connecting. When off, the menu bar itself dims the mark.
    static func menuBar(_ status: Status, description: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            scale(to: bounds, grid: 18)
            Rings(centre: NSPoint(x: 9, y: 9), distance: 6.4, a: 4.6, b: 6, width: 1.9, gap: 0.9)
                .draw(left: .black, right: .black.withAlphaComponent(status == .busy ? 0.35 : 1))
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
        scale(to: bounds, grid: 1024)
        NSColor(srgbRed: 0.10, green: 0.14, blue: 0.27, alpha: 1).set()
        NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()
        Rings(centre: NSPoint(x: 512, y: 512), distance: 250, a: 175, b: 225, width: 72, gap: 24)
            .draw(left: NSColor(srgbRed: 0.05, green: 0.70, blue: 0.56, alpha: 1), right: NSColor(srgbRed: 0.14, green: 0.45, blue: 1, alpha: 1))
    }
}
