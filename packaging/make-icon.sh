#!/bin/bash
# Draws packaging/AppIcon.icns and icon.png from Glyph.swift.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/main.swift" <<'S'
import AppKit
let folder = CommandLine.arguments[1]
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        Glyph.appIcon(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
    }
}
S
mkdir "$work/AppIcon.iconset"
swiftc -o "$work/draw" "$work/main.swift" ../Sources/OpenConnect/Glyph.swift
"$work/draw" "$work/AppIcon.iconset"
iconutil -c icns -o AppIcon.icns "$work/AppIcon.iconset"
cp "$work/AppIcon.iconset/icon_128x128@2x.png" icon.png
echo "Made packaging/AppIcon.icns"
