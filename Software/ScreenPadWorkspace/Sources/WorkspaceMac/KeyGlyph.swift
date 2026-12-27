import SwiftUI
import WorkspaceCore

/// The symbols printed on the UX582 keys (ASUS manual, pages 42 to 44) in the style of macOS symbols:
/// round corners and line ends, and solid shapes. Drawn on a 48 point grid.
enum KeyGlyph: Equatable {
    case touchpad(on: Bool), camera(on: Bool), screenPad(on: Bool), fnLock(on: Bool), swap, failed
    case fan(FanMode)

    /// The panel has no text, so VoiceOver reads this instead.
    var label: String {
        switch self {
        case .touchpad(let on): return on ? "Trackpad on" : "Trackpad off"
        case .camera(let on): return on ? "Camera on" : "Camera off"
        case .screenPad(let on): return on ? "ScreenPad on" : "ScreenPad off"
        case .fnLock(let on): return on ? "Fn lock on" : "Fn lock off"
        case .swap: return "Windows swapped"
        case .failed: return "Camera busy"
        case .fan(let mode): return "Fan: \(mode.label)"
        }
    }

    /// The key itself shows the crossed-out form. Without the line it means on.
    var crossed: Bool {
        switch self {
        case .touchpad(let on), .camera(let on), .screenPad(let on): return !on
        default: return false
        }
    }

    var strokes: Path {
        Path { path in
            switch self {
            case .touchpad:
                panel(&path, CGRect(x: 3, y: 7, width: 42, height: 34), radius: 7)
                line(&path, (24, 41), (24, 33))
            case .screenPad(let on):
                // The upper display, open at the hinge like on the key.
                path.move(to: CGPoint(x: 3, y: 23))
                path.addLine(to: CGPoint(x: 3, y: 13))
                path.addArc(tangent1End: CGPoint(x: 3, y: 6), tangent2End: CGPoint(x: 10, y: 6), radius: 6)
                path.addLine(to: CGPoint(x: 38, y: 6))
                path.addArc(tangent1End: CGPoint(x: 45, y: 6), tangent2End: CGPoint(x: 45, y: 13), radius: 6)
                path.addLine(to: CGPoint(x: 45, y: 23))
                if !on { panel(&path, Self.lower, radius: 4) }
            case .swap:
                panel(&path, CGRect(x: 3, y: 5, width: 42, height: 38), radius: 7)
                line(&path, (3, 30), (9, 30))
                line(&path, (39, 30), (45, 30))
                for (x, tail, tip, back) in [(18.0, 34.0, 13.5, 19.0), (30.0, 14.0, 34.5, 29.0)] {
                    line(&path, (x, tail), (x, tip))
                    path.move(to: CGPoint(x: x - 5, y: back))
                    path.addLine(to: CGPoint(x: x, y: tip))
                    path.addLine(to: CGPoint(x: x + 5, y: back))
                }
            case .fan:
                path.addEllipse(in: CGRect(x: 3, y: 3, width: 42, height: 42))
            case .camera, .fnLock, .failed: break
            }
        }
    }

    /// A lit ScreenPad is solid. The fan has the key's ring, hub and four blades.
    var fills: Path {
        var path = Path()
        if self == .screenPad(on: true) {
            panel(&path, Self.lower.insetBy(dx: -1.5, dy: -1.5), radius: 5.5)
        }
        guard case .fan = self else { return path }
        path.addEllipse(in: CGRect(x: 21, y: 21, width: 6, height: 6))
        let blade = Path { blade in
            blade.move(to: CGPoint(x: 23, y: 19.5))
            blade.addCurve(to: CGPoint(x: 19, y: 8.5), control1: CGPoint(x: 18.5, y: 17), control2: CGPoint(x: 15, y: 11))
            blade.addCurve(to: CGPoint(x: 26.5, y: 19.5), control1: CGPoint(x: 27, y: 4.5), control2: CGPoint(x: 31.5, y: 13))
            blade.closeSubpath()
        }
        for quarter in 0..<4 {
            path.addPath(blade, transform: CGAffineTransform(translationX: 24, y: 24)
                .rotated(by: CGFloat(quarter) * .pi / 2).translatedBy(x: -24, y: -24))
        }
        return path
    }

    /// The ScreenPad key crosses out only the lower panel.
    var slash: Path {
        Path { path in
            if case .screenPad = self { line(&path, (13, 21), (37, 46)) } else { line(&path, (6, 5), (43, 44)) }
        }
    }

    private static let lower = CGRect(x: 3, y: 29, width: 42, height: 13)

    private func panel(_ path: inout Path, _ rect: CGRect, radius: CGFloat) {
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
    }

    private func line(_ path: inout Path, _ from: (Double, Double), _ to: (Double, Double)) {
        path.move(to: CGPoint(x: from.0, y: from.1))
        path.addLine(to: CGPoint(x: to.0, y: to.1))
    }
}

/// The square panel macOS shows for volume and brightness, for the keys macOS does not know.
struct KeyOverlay: View {
    static let side = 200.0
    let glyph: KeyGlyph

    var body: some View {
        VStack(spacing: 22) {
            symbol.frame(width: 96, height: 96)
            if case .fan(let mode) = glyph { level(mode) }
        }
        .foregroundStyle(.secondary)
        .frame(width: Self.side, height: Self.side)
        .background(Glass(material: .hudWindow, radius: 18))
        .accessibilityElement()
        .accessibilityLabel(glyph.label)
    }

    @ViewBuilder private var symbol: some View {
        switch glyph {
        case .fnLock(let on):
            VStack(spacing: 8) {
                Text("fn").font(.system(size: 54, weight: .medium).italic()).frame(height: 52)
                Image(systemName: on ? "lock.fill" : "lock.open.fill").font(.system(size: 28, weight: .medium))
            }
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 76))
        default: drawing
        }
    }

    private var drawing: some View {
        Canvas { context, size in
            if case .camera = glyph {
                let image = context.resolve(Text(Image(systemName: "camera.fill")).font(.system(size: 74)))
                context.draw(image, at: CGPoint(x: size.width / 2, y: size.height / 2))
            }
            context.scaleBy(x: size.width / 48, y: size.height / 48)
            let line = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
            context.stroke(glyph.strokes, with: .foreground, style: line)
            context.fill(glyph.fills, with: .foreground)
            guard glyph.crossed else { return }
            // Like the keys and macOS symbols, leave a gap on both sides of the line.
            context.blendMode = .destinationOut
            context.stroke(glyph.slash, with: .color(.black), style: StrokeStyle(lineWidth: 8.4, lineCap: .round))
            context.blendMode = .normal
            context.stroke(glyph.slash, with: .foreground, style: line)
        }
    }

    /// How hard the fans may work, in the blocks macOS uses for volume.
    private func level(_ mode: FanMode) -> some View {
        let filled = (FanMode.builtIn.firstIndex(of: mode) ?? 3) + 1
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(1..<5) { step in
                // The user's own curve climbs.
                Rectangle().frame(width: 38, height: mode == .custom ? 7 * Double(step) : 7)
                    .opacity(step <= filled ? 1 : 0.22)
            }
        }
        .frame(height: 7, alignment: .bottom)
    }
}
