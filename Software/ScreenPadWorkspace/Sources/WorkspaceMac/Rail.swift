import AppKit
import FanControls
import SwiftUI
import WorkspaceCore

struct Rail: View {
    @ObservedObject var model: Coordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var layoutTools = false

    private var vertical: Bool { model.port.edge.vertical }

    var body: some View {
        Group {
            if model.compact { strip } else { card }
        }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        // The bar is rebuilt after wake and display changes.
        .onAppear { model.pad.refresh() }
    }

    /// One row along the whole edge, as thin as the menu bar.
    private var strip: some View {
        Group {
            if vertical {
                VStack(spacing: 0) { stripTools }
            } else {
                HStack(spacing: 0) { stripTools }.padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BarHandle(model: model, label: ""))
        .background(Glass(material: .hudWindow, radius: 0))
    }

    @ViewBuilder
    private var stripTools: some View {
        handle(width: vertical ? RailMode.strip : 40, height: vertical ? 32 : RailMode.strip)
        if vertical {
            // A large Dock can leave the ScreenPad too short for all of them.
            Fitted(axis: .vertical) { VStack(spacing: 0) { stripGroups } }.layoutPriority(1)
        } else {
            stripGroups
        }
        Spacer(minLength: 0)
        if let bar = model.touchBar {
            TouchBarSlot(bar: bar).aspectRatio(TouchBarView.size, contentMode: .fit)
                .frame(maxWidth: TouchBarView.size.width).padding(.horizontal, 8)
            Spacer(minLength: 0)
        }
        if let level = model.padLevel {
            if vertical {
                tool("Brighter", icon: "sun.max") { model.stepPad(by: 26) }
                tool("Dimmer", icon: "sun.min") { model.stepPad(by: -26) }
            } else {
                LevelSlider(model: model, level: Double(level)).controlSize(.small).frame(width: 230)
            }
        }
        if let mode = model.fanMode {
            menu(mode.label, icon: mode.icon, label: "Fans, \(mode.label)", model.fanMenu)
                .help("Fans: \(mode.label)")
        }
        item(.compact)
    }

    private var stripGroups: some View {
        ForEach(Self.strip, id: \.self) { group in
            Divider().padding(vertical ? .horizontal : .vertical, 7).padding(vertical ? .vertical : .horizontal, 4)
            ForEach(group) { item($0) }
        }
    }

    /// The app's own icon. A click opens the bar's menu, a drag moves the bar.
    private func handle(width: Double, height: Double) -> some View {
        Button {
        } label: {
            Image(nsImage: Coordinator.menuIcon).frame(width: width, height: height).contentShape(Rectangle())
        }
        .buttonStyle(RailButton())
        .accessibilityHidden(true)
        .overlay(BarHandle(model: model, label: "Bar", menu: model.barMenu))
        .help("Click for the bar's menu. Drag to move the bar.")
    }

    private var card: some View {
        Group {
            if vertical {
                column
            } else {
                HStack(spacing: 4) {
                    handle(width: 48, height: Tile.height)
                    tools
                    item(.bar)
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
        .background(BarHandle(model: model, label: ""))
        .background(Glass(material: .hudWindow, radius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.primary.opacity(0.16)))
        .background(
            GeometryReader { card in
                Color.clear.onChange(of: card.size) { _ in
                    DispatchQueue.main.async { model.rail?.invalidateShadow() }
                }
            }
        )
        // Pages differ in length. Keep the buttons above them under the finger.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: vertical ? .top : .center)
    }

    /// Two columns fit every tool on the ScreenPad's short side.
    private var column: some View {
        VStack(spacing: 4) {
            Fitted(axis: .vertical) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Tile.width), spacing: 4), count: 2), spacing: 4) {
                    tools
                }
            }
            Divider().padding(.horizontal, 12)
            HStack(spacing: 4) {
                handle(width: 60, height: 34)
                foot(.compact, "Collapse")
                foot(.bar, "Hide bar")
            }
        }
        .padding(.vertical, 8)
    }

    /// The bar's own two buttons stay smaller than the tools.
    private func foot(_ action: WorkspaceItem, _ name: String) -> some View {
        Button {
            model.choose(action)
        } label: {
            Image(systemName: action.icon).font(.system(size: 15, weight: .medium))
                .frame(width: 60, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(RailButton())
        .foregroundStyle(.secondary)
        .accessibilityLabel(name)
        .help(name)
    }

    private static let strip: [[WorkspaceItem]] = [
        [.up, .down, .swap], [.leftHalf, .rightHalf, .full], [.find, .groups, .scratchpad],
    ]
    private static let windows: [WorkspaceItem] = [.left, .center, .right, .find, .groups, .reader, .scratchpad]
    private static let layouts: [WorkspaceItem] = [
        .leftHalf, .rightHalf, .leftTwoThirds, .rightTwoThirds, .full, .save, .recall, .undo,
    ]

    @ViewBuilder
    private var divider: some View { if !vertical { Divider().padding(.vertical, 8) } }

    @ViewBuilder
    private var tools: some View {
        if model.showTools {
            item(.quick)
            divider
            commandTools
            item(.keys)
        } else {
            item(.up)
            item(.down)
            item(.swap)
            divider
            if model.padLevel != nil || model.fanMode != nil {
                tool("Controls", icon: "switch.2", active: model.showLevel) {
                    model.showLevel.toggle()
                    model.pad.refresh()
                }
            }
            if model.showLevel {
                // Five fan buttons, and a slider about as long as the one on the strip.
                PanelControls(model: model, vertical: vertical).frame(maxWidth: vertical ? nil : 714)
            } else if vertical {
                windowTools
            } else {
                Fitted(axis: .horizontal) { HStack(spacing: 4) { windowTools } }
            }
            tool(layoutTools ? "Windows" : "Layouts", icon: layoutTools ? "macwindow" : "rectangle.split.2x1") {
                if model.showLevel { model.showLevel = false } else { layoutTools.toggle() }
            }
            item(.quick)
            if !vertical {
                divider
                item(.compact)
            }
        }
    }

    @ViewBuilder
    private var windowTools: some View {
        ForEach(layoutTools ? Self.layouts : Self.windows) { item($0) }
    }

    @ViewBuilder
    var commandTools: some View {
        if let binding = model.target {
            let choices = model.profiles[binding.target.app] ?? QuickProfile()
            let valid = { (model.profiles[binding.target.app] ?? QuickProfile()) == choices }
            let send: (QuickCommand) -> Void = { model.press($0, for: binding, sourceValid: valid) }
            let name = NSRunningApplication(processIdentifier: binding.target.id.pid)?.localizedName ?? "Active app"
            Text(name).font(.headline).lineLimit(1).frame(maxWidth: 110)
            tool(choices.first.route[1], icon: "1.circle") { send(choices.first) }
            tool(choices.second.route[1], icon: "2.circle") { send(choices.second) }
            Button {
                send(choices.dial.step(forward: false))
            } label: {
                Image(systemName: "minus").frame(width: 44, height: 48)
            }.buttonStyle(RailButton()).accessibilityLabel("Previous \(choices.dial.rawValue) step")
            StepDial(mode: choices.dial) {
                model.press($0, for: binding, fromDial: true, sourceValid: valid)
            }.id(ObjectIdentifier(binding))
            Button {
                send(choices.dial.step(forward: true))
            } label: {
                Image(systemName: "plus").frame(width: 44, height: 48)
            }.buttonStyle(RailButton()).accessibilityLabel("Next \(choices.dial.rawValue) step")
        } else {
            Text("Focus a window, then bind its menu commands.").font(.callout)
            tool("Bind app", icon: "scope", active: true) { model.bindCommands() }
        }
    }

    /// A tool that opens a menu.
    private func menu(
        _ title: String, icon: String, label: String, _ menu: @escaping () -> NSMenu
    ) -> some View {
        tool(title, icon: icon) {}.accessibilityHidden(true)
            .overlay(BarHandle(model: model, label: label, menu: menu, movable: false))
    }

    @ViewBuilder
    func item(_ action: WorkspaceItem) -> some View {
        if action == .groups {
            menu(action.label, icon: action.icon, label: action.label, model.groupMenu).help(action.label)
        } else {
            button(action)
        }
    }

    private func button(_ action: WorkspaceItem) -> some View {
        let name: String
        var icon = action.icon
        switch action {
        case .compact:
            name = model.compact ? "Expand" : "Collapse"
            if model.compact { icon = "arrow.up.left.and.arrow.down.right" }
        case .leftTwoThirds: name = "Left ⅔"
        case .rightTwoThirds: name = "Right ⅔"
        case .quick:
            name = model.showTools ? "Windows" : action.label
            if model.showTools { icon = "macwindow" }
        case .keys:
            name = "Customize"
            icon = "slider.horizontal.3"
        default: name = action.label
        }
        var tile: Zone?
        if case .tile(let zone) = action.local { tile = zone }
        return tool(name, icon: icon, zone: tile) {
            if action == .scratchpad { model.openScratchpad(lower: true) } else { model.choose(action) }
        }
        .help(action.label)
    }

    private func tool(
        _ title: String, icon: String, active: Bool = false,
        zone: Zone? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if model.compact {
                Image(systemName: icon).font(.system(size: 15, weight: .medium))
                    .frame(width: vertical ? RailMode.strip : 40, height: vertical ? 32 : RailMode.strip)
                    .contentShape(Rectangle())
            } else {
                tile(icon, title, zone: zone)
            }
        }
        .buttonStyle(RailButton(active: active))
        .accessibilityLabel(title)
    }
}

/// A list as long as its content that scrolls when the ScreenPad has no room for it.
private struct Fitted<Content: View>: View {
    let axis: Axis
    @ViewBuilder let content: Content
    @State private var length = CGFloat.infinity

    var body: some View {
        ScrollView(axis == .vertical ? .vertical : .horizontal, showsIndicators: false) {
            content.background(
                GeometryReader { area in
                    let size = axis == .vertical ? area.size.height : area.size.width
                    Color.clear.onAppear { length = size }.onChange(of: size) { length = $0 }
                })
        }
        .frame(maxWidth: axis == .horizontal ? length : nil, maxHeight: axis == .vertical ? length : nil)
    }
}

private enum Tile {
    static let width = 92.0, height = 58.0
}

/// Plain until the pointer is over it, like a macOS toolbar button.
struct RailButton: ButtonStyle {
    var active = false
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, active: active)
    }

    private struct Face: View {
        let configuration: Configuration
        let active: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundColor(active ? .white : nil)
                .background(active ? Color.accentColor : .primary.opacity(shade))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(active && configuration.isPressed ? 0.66 : 1)
                .onHover { hovering = $0 }
        }

        private var shade: Double { configuration.isPressed ? 0.22 : hovering ? 0.1 : 0 }
    }
}

/// ScreenPad brightness and the fan modes the firmware offers. The laptop's own controller keeps running the fans.
private struct PanelControls: View {
    @ObservedObject var model: Coordinator
    let vertical: Bool
    private let update = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if vertical {
                content
            } else {
                HStack(spacing: 4) { content }.padding(.horizontal, 8)
            }
        }
        .onReceive(update) { _ in model.pad.refresh() }
    }

    @ViewBuilder
    private var content: some View {
        if let level = model.padLevel {
            if vertical {
                step("Brighter", icon: "sun.max", by: 26)
                step("Dimmer", icon: "sun.min", by: -26)
            } else {
                LevelSlider(model: model, level: Double(level))
            }
        }
        if let mode = model.fanMode {
            ForEach(model.pad.modes, id: \.self) { choice in
                // Once the user's own curve is on, this button leads to it.
                let edits = choice == .custom && mode == .custom
                Button {
                    if edits { model.showControls(.fans) } else { model.pad.setFan(choice) }
                } label: {
                    tile(
                        choice.icon, edits ? "Edit curve" : choice.label,
                        choice == mode ? model.fanSpeeds.map(String.init).joined(separator: " / ") : nil)
                }
                .buttonStyle(RailButton(active: choice == mode))
                .help(choice == mode ? speeds : choice.label)
                .accessibilityLabel(edits ? "Edit the fan curve" : "Fan, \(choice.label)")
                .accessibilityValue(choice == mode ? "On, \(speeds)" : "Off")
            }
        }
    }

    private var speeds: String {
        zip(["Left", "Right"], model.fanSpeeds).map { "\($0) fan \($1) rpm" }.joined(separator: ", ")
    }

    private func step(_ title: String, icon: String, by change: Int) -> some View {
        Button {
            model.stepPad(by: change)
        } label: {
            tile(icon, title)
        }
        .buttonStyle(RailButton())
        .accessibilityLabel(title)
    }
}

@MainActor
private func tile(_ icon: String, _ title: String, _ detail: String? = nil, zone: Zone? = nil) -> some View {
    VStack(spacing: detail == nil ? 5 : 1) {
        if let zone {
            ZoneGlyph(zone: zone).frame(width: 38, height: 20)
        } else {
            Image(systemName: icon).font(.system(size: detail == nil ? 21 : 17, weight: .medium))
                .frame(height: detail == nil ? 22 : 18)
        }
        Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.84)
        if let detail { Text(detail).font(.system(size: 12).monospacedDigit()) }
    }
    .frame(width: Tile.width, height: Tile.height).contentShape(Rectangle())
}

private func percent(_ level: Int) -> String { "\(Int((Double(level) / 255 * 100).rounded()))%" }

private struct LevelSlider: View {
    @ObservedObject var model: Coordinator
    @State var level: Double

    /// What the user asks for, unlike a change of `level`, which the panel's own reports cause as well.
    private var moved: Binding<Double> {
        Binding(get: { level }) {
            if Int($0) != Int(level) { model.pad.set(Int($0)) }
            level = $0
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "sun.min").accessibilityHidden(true)
            Slider(
                value: moved, in: Double(PadLevel.range.lowerBound)...Double(PadLevel.range.upperBound)
            ) { editing in
                if !editing { model.keepLevel(Int(level)) }
            }
            .onChange(of: model.padLevel) { if let now = $0 { level = Double(now) } }
            .accessibilityLabel("ScreenPad brightness")
            Text(percent(Int(level))).font(.headline.monospacedDigit()).frame(width: 52)
        }
    }
}

private struct StepDial: View {
    let mode: Dial
    let action: (QuickCommand) -> Void
    @GestureState private var tilt = 0.0
    @State private var lastRelease: Date?

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.22), lineWidth: 2)
            Circle().trim(from: 0.28, to: 0.96).stroke(
                Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round)
            )
            .rotationEffect(.degrees(tilt))
            Text(mode.rawValue.capitalized).font(.caption.weight(.semibold))
        }
        .frame(width: 56, height: 56).contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 6)
                .updating($tilt) { value, angle, _ in angle = min(90, max(-90, Double(value.translation.width) * 2)) }
                .onEnded { value in
                    let delta = value.translation
                    guard delta.width.isFinite, abs(delta.width) > 12, abs(delta.width) > abs(delta.height),
                        lastRelease.map({ $0 < value.time }) ?? true
                    else { return }
                    lastRelease = value.time
                    action(mode.step(forward: delta.width > 0))
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mode.rawValue.capitalized) dial")
        .accessibilityHint("Drag left or right for one step.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: action(mode.step(forward: true))
            case .decrement: action(mode.step(forward: false))
            @unknown default: break
            }
        }
    }
}
