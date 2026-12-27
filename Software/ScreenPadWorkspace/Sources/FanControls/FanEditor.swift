import Combine
import SwiftUI
import WorkspaceBridge
import WorkspaceCore

/// Choose how the fans run, or draw a curve for them.
public struct FanEditor: View {
    @ObservedObject private var pad: PadLevel
    @State private var fans = Fans.both
    @State private var step = 0
    /// What a finger on the chart is changing.
    @State private var moved: FanProfile?
    @State private var past: [FanProfile] = []

    public init(pad: PadLevel) { self.pad = pad }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let panel = pad.panel {
                if let mode = pad.sending == nil ? FanMode(panel) : .custom {
                    editor(panel, mode)
                } else {
                    Text("The fan driver does not answer. PanelFirmware.kext has to be loaded.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Watch(pad: pad) { degrees, rpm in
                if let next = stepped(degrees: degrees, rpm: rpm) { set(next) }
                return curve != nil
            }
        )
        .onAppear { pad.refresh() }
    }

    @ViewBuilder
    private func editor(_ panel: SPPanel, _ mode: FanMode) -> some View {
        Choice(title: "Fan mode", values: pad.modes, chosen: mode, pick: pad.setFan) {
            Label($0.label, systemImage: $0.icon).fixedSize().frame(maxWidth: .infinity)
        }
        readings(panel)
        if pad.modes.contains(.custom) {
            FanChart(
                curves: mode == .full ? nil : mode == .custom ? profile?.curves : FanProfile(asus: mode).curves,
                panel: panel, curve: mode == .custom ? curve : nil,
                tint: fans == .both ? .primary : fans == .left ? .left : .right, step: $step,
                move: { moved = profile?.with($0, for: fans) },
                drop: {
                    let dropped = moved
                    moved = nil
                    if let dropped { set(dropped) }
                }
            )
            .frame(minHeight: 170, idealHeight: 220)
            // A drag that the window cuts short never drops.
            .onDisappear { moved = nil }
            if mode == .custom, let profile, let curve { controls(profile, curve) }
            Text(note(mode)).font(.callout).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true).opacity(pad.refused ? 0 : 1)
                .overlay(alignment: .topLeading) {
                    if pad.refused {
                        Label(
                            "The driver refused the last curve. The chart shows what the fans do now.",
                            systemImage: "exclamationmark.triangle.fill")
                    }
                }
        } else {
            Text("A curve of your own needs PanelFirmware 1.5 or later.").foregroundColor(.secondary)
        }
    }

    // MARK: Changes

    // A key can run an action from before the last change. So every action asks for these when it runs.
    private var profile: FanProfile? { moved ?? pad.sending ?? pad.panel.flatMap(FanProfile.init) }
    private var curve: FanCurve? { profile.map(curve(of:)) }

    private func curve(of profile: FanProfile) -> FanCurve {
        fans == .right ? profile.curves.right : profile.curves.left
    }

    /// Send a profile to the driver and remember the one it replaces.
    private func set(_ next: FanProfile) {
        guard let profile, profile != next else { return }
        past.append(profile)
        pad.setCurves(next)
    }

    private func set(_ curve: FanCurve) {
        if let profile { set(profile.with(curve, for: fans)) }
    }

    /// The curve with its one speed or its selected step changed, nil where a neighbor or a rule is in the way.
    private func stepped(degrees: Int = 0, rpm: Int = 0) -> FanCurve? {
        guard let curve else { return nil }
        let now = curve.steps[step]
        let next =
            curve.constant.map { FanCurve(constant: $0 + rpm) }
            ?? curve.moving(step, to: .init(from: now.from + degrees, rpm: now.rpm + rpm))
        return next == curve ? nil : next
    }

    private func toggleOneSpeed() {
        guard let profile, let curve else { return }
        if curve.constant == nil {
            // Start with the speed the curve asks for right now.
            set(FanCurve(constant: curve.rpm(at: Int(pad.panel?.temperature ?? 0))))
        } else {
            let last = past.last { self.curve(of: $0).constant == nil } ?? FanProfile(asus: profile.base)
            set(fans == .both ? last : profile.with(self.curve(of: last), for: fans))
        }
    }

    // MARK: Parts

    private func readings(_ panel: SPPanel) -> some View {
        HStack(spacing: 18) {
            if panel.temperature >= 0 { Text("Processor \(panel.temperature) °C") }
            fan("Left fan", panel.rpm, .left)
            fan("Right fan", panel.rightRPM, .right)
            if panel.sustained > 0 {
                Text("Power limit \(panel.sustained) W, bursts \(panel.burst) W").foregroundColor(.secondary)
            }
        }
        .font(.callout.monospacedDigit()).lineLimit(1)
    }

    /// The name of a fan next to its line, which makes this the legend of the chart too.
    @ViewBuilder
    private func fan(_ name: String, _ rpm: Int32, _ tint: Color) -> some View {
        if rpm >= 0 {
            HStack(spacing: 6) {
                Path { path in
                    path.move(to: CGPoint(x: 1, y: 4))
                    path.addLine(to: CGPoint(x: 21, y: 4))
                }
                .stroke(tint, style: tint == .right ? .dashed : .solid).frame(width: 22, height: 8)
                Text("\(name) \(String((rpm + 50) / 100 * 100)) rpm")
            }
        }
    }

    @ViewBuilder
    private func controls(_ profile: FanProfile, _ curve: FanCurve) -> some View {
        HStack(spacing: 10) {
            Choice(title: "Fans", values: Fans.allCases, chosen: fans, pick: { fans = $0 }) { Text($0.rawValue) }
            Button(action: toggleOneSpeed) { Text("One speed").padding(.horizontal, 10) }
                .buttonStyle(Touch(on: curve.constant != nil))
                .accessibilityAddTraits(curve.constant != nil ? .isSelected : [])
            Spacer(minLength: 0)
            Text("Based on").accessibilityHidden(true)
            Choice(
                title: "Based on", values: [FanMode.quiet, .standard, .performance], chosen: profile.base,
                pick: { set(FanProfile(asus: $0)) }
            ) { Text($0.label) }
        }
        if curve.constant == nil { table(curve) }
        HStack(spacing: 10) {
            if let rpm = curve.constant {
                Adjuster(title: "speed", value: "\(rpm) rpm", set: set) { stepped(rpm: $0 * 100) }
            } else {
                Adjuster(
                    title: "temperature of step \(step + 1)", value: "\(curve.steps[step].from) °C", set: set
                ) { stepped(degrees: $0) }
                Adjuster(title: "speed of step \(step + 1)", value: "\(curve.steps[step].rpm) rpm", set: set) {
                    stepped(rpm: $0 * 100)
                }
            }
            Spacer(minLength: 0)
            Button {
                // A refused curve leaves its own start behind, which is still in use.
                while let last = past.popLast() {
                    if last != self.profile { return pad.setCurves(last) }
                }
            } label: {
                Text("Undo").padding(.horizontal, 10)
            }
            .keyboardShortcut("z").disabled(past.isEmpty)
            Button {
                if let base = self.profile?.base { set(FanProfile(asus: base)) }
            } label: {
                Text("Reset").padding(.horizontal, 10)
            }
            .disabled(profile == FanProfile(asus: profile.base)).help("Load ASUS's curve again")
        }
        .buttonStyle(Touch())
    }

    /// The steps as numbers. A touch on one selects it.
    private func table(_ curve: FanCurve) -> some View {
        HStack(spacing: 4) {
            ForEach(curve.steps.indices, id: \.self) { index in
                let now = curve.steps[index]
                Button {
                    step = index
                } label: {
                    VStack(spacing: 1) {
                        Text("\(now.from) °C")
                        Text(String(now.rpm))
                    }
                    .font(.callout.monospacedDigit()).frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(Touch(on: index == step))
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
                .help("Step \(index + 1), key \(index + 1)")
                .accessibilityLabel("Step \(index + 1)")
                .accessibilityValue("From \(now.from) degrees, \(now.rpm) rpm")
                .accessibilityAddTraits(index == step ? .isSelected : [])
            }
        }
    }

    private func note(_ mode: FanMode) -> String {
        switch mode {
        case .full: return "Both fans turn as fast as they can. Choose Custom to draw a curve."
        case .custom:
            let last =
                fans == .both && profile?.curves.left != profile?.curves.right
                ? "The fans differ now. A change here gives both the curve of the left one."
                : "The curve runs without an app. After a restart, Fan Control or ScreenPad Workspace sets it again."
            return """
                A step starts at 30 to 95 °C and runs at 1500 to 5500 rpm, from 80 °C on at 2300 rpm or more. Below \
                the first step a fan stands still. It slows down 4 °C later than it speeds up.
                \(last)
                """
        default:
            return "ASUS's own curve. A sensor on the board can hold the fans below it. Choose Custom to draw yours."
        }
    }
}

private enum Fans: String, CaseIterable {
    case both = "Both fans"
    case left = "Left"
    case right = "Right"
}

extension FanProfile {
    fileprivate func with(_ curve: FanCurve, for fans: Fans) -> Self {
        var next = self
        if fans != .right { next.curves.left = curve }
        if fans != .left { next.curves.right = curve }
        return next
    }
}

/// Fan speed against the temperature of the processor. Drag a step to move it.
private struct FanChart: View {
    let curves: FanCurves?
    let panel: SPPanel
    /// The curve to change, nil in a mode of ASUS.
    let curve: FanCurve?
    let tint: Color
    @Binding var step: Int
    let move: (FanCurve) -> Void
    let drop: () -> Void
    /// The curve and its steps at the place where the finger came down. There can be several, or none.
    @State private var grip: (curve: FanCurve, steps: [Int])?
    @State private var pointer: CGPoint?

    var body: some View {
        GeometryReader { space in
            let plot = Plot(space.size)
            Canvas { context, _ in draw(&context, plot) }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged {
                            pointer = $0.location
                            drag($0, plot)
                        }
                        .onEnded { _ in
                            grip = nil
                            drop()
                        }
                )
                .followingPointer { pointer = $0 }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.12)))
        .accessibilityElement().accessibilityAddTraits(.isImage)
        .accessibilityLabel("Chart of the fan speed against the temperature of the processor")
        .accessibilityValue([spoken("Left", curves?.left), spoken("Right", curves?.right)].joined(separator: ". "))
    }

    private func spoken(_ name: String, _ curve: FanCurve?) -> String {
        guard let curve else { return "\(name) fan: full speed" }
        return "\(name) fan: " + curve.steps.map { "from \($0.from) degrees \($0.rpm)" }.joined(separator: ", ")
    }

    private struct Plot {
        static let hottest = 100.0, coldest = 25.0, fastest = 6_000.0
        let area: CGRect

        init(_ size: CGSize) {
            area = CGRect(x: 46, y: 24, width: max(size.width - 72, 1), height: max(size.height - 48, 1))
        }

        func point(_ temperature: Int, _ rpm: Int) -> CGPoint {
            let right = (Double(temperature) - Self.coldest) / (Self.hottest - Self.coldest)
            return CGPoint(
                x: area.minX + min(max(right, 0), 1) * area.width,
                y: area.maxY - min(Double(rpm) / Self.fastest, 1) * area.height)
        }

        /// Where the line of a single speed is held.
        func handle(_ rpm: Int) -> CGPoint { point(40, rpm) }

        func step(at point: CGPoint) -> FanCurve.Step {
            let degrees = Self.coldest + (point.x - area.minX) / area.width * (Self.hottest - Self.coldest)
            let rpm = (area.maxY - point.y) / area.height * Self.fastest
            return .init(from: Int(degrees.rounded()), rpm: Int(rpm.rounded()))
        }
    }

    // MARK: Dragging

    private func steps(at point: CGPoint, _ curve: FanCurve, _ plot: Plot) -> [Int] {
        if let rpm = curve.constant { return abs(plot.handle(rpm).y - point.y) < 40 ? [0] : [] }
        let distances = curve.steps.map { step -> CGFloat in
            let place = plot.point(step.from, step.rpm)
            return hypot(place.x - point.x, place.y - point.y)
        }
        guard let nearest = distances.min(), nearest < 40 else { return [] }
        return distances.indices.filter { distances[$0] < nearest + 1 }
    }

    private func drag(_ drag: DragGesture.Value, _ plot: Plot) {
        guard let curve else { return }
        let grip = grip ?? (curve, steps(at: drag.startLocation, curve, plot))
        self.grip = grip
        guard let first = grip.steps.first, let last = grip.steps.last else { return }
        let right = drag.translation.width
        let up = -drag.translation.height
        // A finger never lands perfectly still.
        guard curve != grip.curve || hypot(right, up) > 3 else {
            step = last
            return
        }
        if let rpm = grip.curve.constant {
            return move(FanCurve(constant: plot.step(at: CGPoint(x: 0, y: plot.handle(rpm).y - up)).rpm))
        }
        // Of steps that lie on each other only the last can go up or right, and only the first down or left.
        step = (abs(right) > abs(up) ? right : up) > 0 ? last : first
        let from = grip.curve.steps[step]
        let place = plot.point(from.from, from.rpm)
        move(grip.curve.moving(step, to: plot.step(at: CGPoint(x: place.x + right, y: place.y - up))))
    }

    // MARK: Drawing

    private func draw(_ context: inout GraphicsContext, _ plot: Plot) {
        let area = plot.area
        let ink = GraphicsContext.Shading.color(.primary.opacity(0.12))
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ anchor: UnitPoint) {
            context.draw(Text(text).font(.caption).foregroundColor(.secondary), at: CGPoint(x: x, y: y), anchor: anchor)
        }
        func line(_ from: CGPoint, _ to: CGPoint) -> Path {
            Path { path in
                path.move(to: from)
                path.addLine(to: to)
            }
        }
        for rpm in stride(from: 0, through: 6_000, by: 1_000) {
            let y = plot.point(0, rpm).y
            context.stroke(line(CGPoint(x: area.minX, y: y), CGPoint(x: area.maxX, y: y)), with: ink)
            label(String(rpm), area.minX - 8, y, .trailing)
        }
        label("rpm", area.minX - 8, area.minY - 9, .bottomTrailing)
        for temperature in stride(from: 30, through: 100, by: 10) {
            let x = plot.point(temperature, 0).x
            label(temperature == 100 ? "100 °C" : String(temperature), x, area.maxY + 6, .top)
        }
        if curve != nil {
            let corner = plot.point(FanCurve.hot.from, FanCurve.hot.rpm)
            let zone = CGRect(x: corner.x, y: corner.y, width: area.maxX - corner.x, height: area.maxY - corner.y)
            context.fill(Path(zone), with: .color(.primary.opacity(0.05)))
            context.stroke(
                line(corner, CGPoint(x: area.maxX, y: corner.y)), with: .color(.secondary),
                style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            label("\(FanCurve.hot.rpm) rpm or more", zone.midX, corner.y + 4, .top)
        }
        let now = plot.point(Int(panel.temperature), 0).x
        context.stroke(
            line(CGPoint(x: now, y: area.minY), CGPoint(x: now, y: area.maxY)), with: .color(.primary.opacity(0.4)))
        label("now", now, area.minY - 3, .bottom)
        if let curves {
            context.stroke(stairs(curves.left, plot), with: .color(.left), style: .solid)
            context.stroke(stairs(curves.right, plot), with: .color(.right), style: .dashed)
        }
        func dot(_ center: CGPoint, _ radius: CGFloat, _ color: Color) {
            let circle = Path(ellipseIn: CGRect(origin: center, size: .zero).insetBy(dx: -radius, dy: -radius))
            let surface = GraphicsContext.Shading.color(Color(nsColor: .textBackgroundColor))
            context.stroke(circle, with: surface, lineWidth: 4)
            context.fill(circle, with: surface)
            context.fill(circle, with: .color(color))
        }
        // The smaller one stays visible on the bigger one.
        for (rpm, radius, color) in [(panel.rpm, 6.0, Color.left), (panel.rightRPM, 4.0, .right)] where rpm >= 0 {
            dot(plot.point(Int(panel.temperature), Int(rpm)), radius, color)
        }
        guard let curve else { return readout(context, plot) }
        if let rpm = curve.constant {
            dot(plot.handle(rpm), 8, tint)
        } else {
            for (index, place) in curve.steps.enumerated() where index != step {
                dot(plot.point(place.from, place.rpm), 5, tint)
            }
            dot(plot.point(curve.steps[step].from, curve.steps[step].rpm), 8, tint)
        }
        readout(context, plot)
    }

    private func stairs(_ curve: FanCurve, _ plot: Plot) -> Path {
        Path { path in
            path.move(to: plot.point(0, 0))
            var rpm = 0
            for step in curve.steps {
                path.addLine(to: plot.point(step.from, rpm))
                path.addLine(to: plot.point(step.from, step.rpm))
                rpm = step.rpm
            }
            path.addLine(to: plot.point(100, rpm))
        }
    }

    /// The numbers under the pointer, or of the step a finger is moving.
    private func readout(_ context: GraphicsContext, _ plot: Plot) {
        let text: String
        let place: CGPoint
        if let grip, !grip.steps.isEmpty, let curve {
            let now = curve.steps[step]
            text = curve.constant.map { "\($0) rpm" } ?? "\(now.from) °C, \(now.rpm) rpm"
            place = curve.constant.map(plot.handle) ?? plot.point(now.from, now.rpm)
        } else if let pointer, let curves, plot.area.contains(pointer) {
            let temperature = plot.step(at: pointer).from
            let speeds = [curves.left, curves.right].map { String($0.rpm(at: temperature)) }
            text = "\(temperature) °C, left \(speeds[0]) and right \(speeds[1]) rpm"
            place = CGPoint(x: plot.point(temperature, 0).x, y: plot.area.minY + 44)
            context.stroke(
                Path { path in
                    path.move(to: CGPoint(x: place.x, y: plot.area.minY))
                    path.addLine(to: CGPoint(x: place.x, y: plot.area.maxY))
                }, with: .color(.primary.opacity(0.25)))
        } else {
            return
        }
        let words = context.resolve(Text(text).font(.callout.weight(.medium).monospacedDigit()))
        let size = words.measure(in: plot.area.size)
        // Above the finger, but inside the chart.
        let half = size.width / 2 + 8
        let x = min(max(place.x, plot.area.minX + half), plot.area.maxX - half)
        let center = CGPoint(x: x, y: max(place.y - 34, plot.area.minY + size.height / 2 + 4))
        let frame = CGRect(origin: center, size: .zero).insetBy(dx: -half, dy: -size.height / 2 - 4)
        let box = Path(roundedRect: frame, cornerRadius: 6)
        context.fill(box, with: .color(Color(nsColor: .windowBackgroundColor)))
        context.stroke(box, with: .color(.primary.opacity(0.2)))
        context.draw(words, at: center)
    }
}

// MARK: Pieces

extension Color {
    /// Two hues that color-blind eyes can tell apart as well, each in a step for a light and for a dark background.
    fileprivate static let left = pair(0x257DE0, 0x338CED)
    fileprivate static let right = pair(0xF47230, 0xE76624)

    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { look in
                let hex = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            })
    }
}

extension StrokeStyle {
    /// The left fan has a solid line and the right one a dashed line on top, so both show where they meet.
    fileprivate static let solid = StrokeStyle(lineWidth: 2, lineJoin: .round)
    fileprivate static let dashed = StrokeStyle(lineWidth: 2, lineJoin: .round, dash: [6, 6])
}

extension View {
    @ViewBuilder
    fileprivate func followingPointer(_ moved: @escaping (CGPoint?) -> Void) -> some View {
        if #available(macOS 13, *) {
            onContinuousHover { phase in
                if case .active(let point) = phase { moved(point) } else { moved(nil) }
            }
        } else {
            self
        }
    }
}

/// Buttons high enough for a finger on the ScreenPad.
private struct Touch: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minHeight: 32).contentShape(Rectangle())
            .foregroundColor(on ? .white : .primary)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(on ? Color.accentColor : .primary.opacity(configuration.isPressed ? 0.18 : 0.08))
            )
            .opacity(enabled ? 1 : 0.4)
    }
}

/// One of several values.
private struct Choice<Value: Hashable, Label: View>: View {
    let title: String
    let values: [Value]
    let chosen: Value
    let pick: (Value) -> Void
    @ViewBuilder let label: (Value) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                Button {
                    pick(value)
                } label: {
                    label(value).lineLimit(1).padding(.horizontal, 9)
                }
                .buttonStyle(Touch(on: value == chosen))
                .accessibilityAddTraits(value == chosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

/// A number between two buttons.
private struct Adjuster: View {
    let title: String
    let value: String
    let set: (FanCurve) -> Void
    /// The curve one step down (-1) or up (1), if there is one.
    let next: (Int) -> FanCurve?

    var body: some View {
        HStack(spacing: 4) {
            button("minus", "Lower", -1)
            Text(value).monospacedDigit().frame(minWidth: 68).accessibilityHidden(true)
            button("plus", "Raise", 1)
        }
        .help("The arrow keys do the same")
    }

    private func button(_ icon: String, _ verb: String, _ change: Int) -> some View {
        Button {
            if let curve = next(change) { set(curve) }
        } label: {
            Image(systemName: icon).frame(width: 36, height: 32)
        }
        .disabled(next(change) == nil)
        .accessibilityLabel("\(verb) the \(title)").accessibilityValue(value)
    }
}

/// Reads the driver every two seconds while the window can be seen, since a closed window keeps its views. It also
/// takes the arrow keys, which SwiftUI does not give to buttons with a style of their own.
private struct Watch: NSViewRepresentable {
    let pad: PadLevel
    /// Degrees and rpm to add. False leaves the key to others.
    let arrow: (Int, Int) -> Bool

    // WorkspaceCore has a Context of its own.
    func makeNSView(context: NSViewRepresentableContext<Self>) -> Keys { Keys(pad) }
    func updateNSView(_ view: Keys, context: NSViewRepresentableContext<Self>) { view.arrow = arrow }

    final class Keys: NSView {
        var arrow: ((Int, Int) -> Bool)?
        private var clock: AnyCancellable?

        init(_ pad: PadLevel) {
            super.init(frame: .zero)
            clock = Timer.publish(every: 2, on: .main, in: .common).autoconnect().sink { [weak self] _ in
                if self?.window?.occlusionState.contains(.visible) == true { pad.refresh() }
            }
        }

        required init?(coder: NSCoder) { fatalError("Not used") }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return false }
            switch event.specialKey {
            case .leftArrow?: return arrow?(-1, 0) ?? false
            case .rightArrow?: return arrow?(1, 0) ?? false
            case .downArrow?: return arrow?(0, -100) ?? false
            case .upArrow?: return arrow?(0, 100) ?? false
            default: return false
            }
        }
    }
}
