import AppKit

// Draw an app icon at every standard iconset resolution. The name of the iconset, Workspace or FanControl, says which.
@main
enum Icon {
    enum Failure: Error { case arguments, bitmap }
    static let top = NSColor(srgbRed: 0.30, green: 0.29, blue: 0.79, alpha: 1)
    static let bottom = NSColor(srgbRed: 0.05, green: 0.11, blue: 0.26, alpha: 1)
    static let accent = NSColor(srgbRed: 0.24, green: 0.89, blue: 0.81, alpha: 1)

    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw Failure.arguments }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let draw: () -> Void
        switch directory.deletingPathExtension().lastPathComponent {
        case "Workspace": draw = surfaces
        case "FanControl": draw = fan
        default: throw Failure.arguments
        }
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                guard
                    let bitmap = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                    let surface = NSGraphicsContext(bitmapImageRep: bitmap)
                else { throw Failure.bitmap }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = surface
                let k = CGFloat(pixels) / 1024
                surface.cgContext.scaleBy(x: k, y: k)
                let base = NSBezierPath(
                    roundedRect: NSRect(x: 82, y: 82, width: 860, height: 860),
                    xRadius: 180, yRadius: 180)
                NSGradient(starting: bottom, ending: top)?.draw(in: base, angle: 66)
                draw()
                NSGraphicsContext.restoreGraphicsState()
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure.bitmap }
                let suffix = scale == 1 ? "" : "@2x"
                let name = "icon_\(points)x\(points)\(suffix).png"
                try png.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
            }
        }
    }

    /// The same two surfaces as the menu icon.
    static func surfaces() {
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 209, y: 425, width: 606, height: 336), xRadius: 48, yRadius: 48).fill()
        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 209, y: 257, width: 606, height: 116), xRadius: 35, yRadius: 35).fill()
        bottom.setFill()
        NSBezierPath(roundedRect: NSRect(x: 261, y: 477, width: 502, height: 232), xRadius: 14, yRadius: 14).fill()
    }

    /// The four blades and the hub of the fan key.
    static func fan() {
        let blade = NSBezierPath()
        blade.move(to: NSPoint(x: -18, y: 81))
        blade.curve(
            to: NSPoint(x: -90, y: 279), controlPoint1: NSPoint(x: -99, y: 126), controlPoint2: NSPoint(x: -162, y: 234)
        )
        blade.curve(
            to: NSPoint(x: 45, y: 81), controlPoint1: NSPoint(x: 54, y: 351), controlPoint2: NSPoint(x: 135, y: 198))
        blade.close()
        var place = AffineTransform(translationByX: 512, byY: 512)
        NSColor.white.setFill()
        for _ in 0..<4 {
            let turned = blade.copy() as! NSBezierPath
            turned.transform(using: place)
            turned.fill()
            place.rotate(byDegrees: 90)
        }
        accent.setFill()
        NSBezierPath(ovalIn: NSRect(x: 452, y: 452, width: 120, height: 120)).fill()
    }
}
