import AppKit
import FanControls
import SwiftUI
import WorkspaceBridge
import WorkspaceCore

/// What the bar does after five seconds without use.
enum BarIdle: String, CaseIterable {
    case stay, fade, hide

    var label: String {
        switch self {
        case .stay: return "Stay when idle"
        case .fade: return "Fade when idle"
        case .hide: return "Hide when idle"
        }
    }
}

extension MacWindowPort {
    /// The desktop that a display shows, and whether a full-screen app or Split View made it.
    func desktop(on display: Display) -> (id: UInt64, full: Bool) {
        let area = display.frame.native
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        var full = false
        CGGetDisplaysWithPoint(CGPoint(x: area.midX, y: area.midY), 1, &id, &count)
        return count == 1 ? (SPDesktop(id, &full), full) : (0, false)
    }

    /// Displays that share their desktops leave the ordinary one together, but only one of them has the window.
    func covered(_ display: Display) -> Bool {
        desktop(on: display).full && (try? visibleWindows().reaches(display.frame)) == true
    }
}

@MainActor
extension Coordinator {
    private var edgeKey: String { compact ? Keys.stripEdge : Keys.edge }

    private var barIdle: BarIdle {
        UserDefaults.standard.string(forKey: Keys.idle).flatMap(BarIdle.init) ?? .fade
    }

    func saveBar() {
        UserDefaults.standard.set(compact, forKey: Keys.strip)
        UserDefaults.standard.set(hidden, forKey: Keys.hidden)
        placeBar()
    }

    /// The full bar and the strip each remember their own edge.
    func placeBar() {
        port.mode = hidden ? .hidden : compact ? .compact : .expanded
        port.edge = UserDefaults.standard.string(forKey: edgeKey).flatMap(BarEdge.init) ?? (compact ? .top : .bottom)
        port.floats = barIdle == .hide
        tucked = false
    }

    private func moveBar(to edge: BarEdge) {
        UserDefaults.standard.set(edge.rawValue, forKey: edgeKey)
        placeBar()
        scratch.hideIfLower()
        changeRail("Toolbar moved.")
        if edge == .bottom && dockHides {
            report("The Dock also opens at the bottom and covers the bar while it is out.", banner: true)
        }
    }

    /// A hidden Dock covers the bar only at the bottom. One on the left or right opened on the main screen alone.
    private var dockHides: Bool {
        guard let dock = UserDefaults(suiteName: "com.apple.dock") else { return false }
        return dock.bool(forKey: "autohide") && (dock.string(forKey: "orientation") ?? "bottom") == "bottom"
    }

    // MARK: Idle

    func railUsed(_ event: NSEvent.EventType) {
        // A touch leaves the pointer behind. The tab must not take that for a wish to see the bar again.
        if !tucked || event != .mouseEntered { wakeRail() }
    }

    /// Show the bar solid, then let it rest after five seconds without use.
    func wakeRail() {
        railFade?.cancel()
        if tucked {
            tucked = false
            return positionRail()
        }
        rail?.alphaValue = 1
        guard barIdle != .stay else { return }
        let rest = DispatchWorkItem { [weak self] in self?.restRail() }
        railFade = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: rest)
    }

    private func restRail() {
        // A finger may rest on the slider, and VoiceOver would lose its place.
        guard NSEvent.pressedMouseButtons == 0, !NSWorkspace.shared.isVoiceOverEnabled else { return wakeRail() }
        if barIdle == .hide {
            tucked = true
            return positionRail()
        }
        NSAnimationContext.runAnimationGroup {
            $0.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.4
            rail?.animator().alphaValue = 0.85
        }
    }

    // MARK: Dragging

    /// Move the bar with the pointer and outline the edge it would take.
    func dragRail(by offset: CGSize) {
        guard let rail, let edge = edgeUnderPointer, let pair = try? port.context().pair else { return }
        rail.setFrameOrigin(CGPoint(x: rail.frame.minX + offset.width, y: rail.frame.minY + offset.height))
        let place = port.mode.frame(on: pair, at: edge)
        guard railSlot?.frame != place else { return }
        railSlot = .outline(at: place)
        rail.orderFrontRegardless()
    }

    func dropRail() {
        moveBar(to: edgeUnderPointer ?? port.edge)
    }

    private var edgeUnderPointer: BarEdge? {
        guard let pair = try? port.context().pair else { return nil }
        let mouse = NSEvent.mouseLocation
        let point = Screens.appKit(Rect(mouse.x, mouse.y, 0, 0)).origin
        return .nearest(to: Point(point.x, point.y), in: pair.lower.visible)
    }

    // MARK: Touch Bar

    /// Only a strip along the top or bottom has room for it.
    private var fitsTouchBar: Bool { compact && !port.edge.vertical }

    private var wantsTouchBar: Bool { UserDefaults.standard.object(forKey: Keys.touchBar) as? Bool ?? true }

    func placeTouchBar(visible: Bool) {
        let shown = visible && fitsTouchBar && wantsTouchBar
        if shown != (touchBar != nil) { touchBar = shown ? .attach() : nil }
    }

    // MARK: Brightness and fans

    func stepPad(by change: Int) {
        guard let level = pad.wanted ?? padLevel else { return }
        let next = min(max(level + change, PadLevel.range.lowerBound), PadLevel.range.upperBound)
        pad.set(next)
        keepLevel(next)
    }

    /// Remember the level the user chose, and how it compares to the light of the main screen at that moment.
    func keepLevel(_ level: Int) {
        UserDefaults.standard.set(level, forKey: Keys.level)
        let light = SPReadOLED()
        if light > 0 { UserDefaults.standard.set(Double(level) / light, forKey: Keys.share) }
    }

    /// Dim or brighten the ScreenPad along with the main screen.
    func followOLED() {
        _ = SPWatchOLED { Task { @MainActor in Coordinator.live?.followOLED() } }
        let light = SPReadOLED()
        let share = UserDefaults.standard.double(forKey: Keys.share)
        guard linked, light > 0, share > 0, port.sessionActive else { return }
        pad.set(Int(min(share * light, 255).rounded()))
    }

    private var linked: Bool { UserDefaults.standard.bool(forKey: Keys.linked) }

    func fanMenu() -> NSMenu {
        let menu = NSMenu(title: "Fans")
        for mode in pad.modes {
            menu.addItem(ActionItem(mode.label, on: fanMode == mode) { [weak self] in self?.pad.setFan(mode) })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Fan curve") { [weak self] in self?.showControls(.fans) })
        return menu
    }

    // MARK: Task groups

    /// Every group, opened with one choice.
    func groupMenu() -> NSMenu {
        let menu = NSMenu(title: "Task Groups")
        for group in groups + TaskGroup.presets {
            menu.addItem(
                ActionItem(group.name) { [weak self] in
                    self?.choose(.groups)
                    self?.openGroup(group, until: AX.now + 1_000)
                })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Edit groups") { [weak self] in self?.choose(.groups) })
        return menu
    }

    /// A group runs from its own window, which takes a moment to come to the front.
    private func openGroup(_ group: TaskGroup, until deadline: UInt64) {
        guard controls?.isKeyWindow == true, NSWorkspace.shared.frontmostApplication == .current else {
            guard AX.now < deadline else {
                return report("Another app stayed in front, so the group did not open. Choose it again.", banner: true)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                self?.openGroup(group, until: deadline)
            }
            return
        }
        runGroup(group, launch: true, leaving: true)
    }

    /// Put that window away and bring the group forward, its first app last.
    func leaveGroups(for windows: [WindowID]) {
        controls?.close()
        for window in windows.reversed() {
            NSRunningApplication(processIdentifier: window.pid)?.activate(options: .activateIgnoringOtherApps)
        }
    }

    // MARK: Menu

    func installBarOptions(in menu: NSMenu) {
        menu.addItem(withTitle: "Bar", action: nil, keyEquivalent: "").submenu = barMenu()
        if fanMode != nil { menu.addItem(withTitle: "Fans", action: nil, keyEquivalent: "").submenu = fanMenu() }
    }

    /// The menu of the icon on the bar, also found under Bar in the menu bar.
    func barMenu() -> NSMenu {
        let menu = NSMenu(title: "Bar")
        // The strip has no room for this button.
        if compact, workspace.canUndo {
            menu.addItem(ActionItem("Undo last move") { [weak self] in self?.choose(.undo) })
            menu.addItem(.separator())
        }
        menu.addItem(
            ActionItem("Full bar", on: !compact) { [weak self] in
                if self?.compact == true { self?.choose(.compact) }
            })
        menu.addItem(
            ActionItem("Thin strip", on: compact) { [weak self] in
                if self?.compact == false { self?.choose(.compact) }
            })
        if fitsTouchBar {
            let show = !wantsTouchBar
            menu.addItem(
                ActionItem("Touch Bar", on: !show) { [weak self] in
                    guard let self else { return }
                    UserDefaults.standard.set(show, forKey: Keys.touchBar)
                    self.positionRail()
                    if show, self.rail != nil, !self.tucked, self.touchBar == nil {
                        self.report("This macOS offers no Touch Bar.", banner: true)
                    }
                })
        }
        menu.addItem(.separator())
        for edge in [BarEdge.top, .bottom, .left, .right] {
            menu.addItem(
                ActionItem(edge.rawValue.capitalized + " edge", on: port.edge == edge) { [weak self] in
                    self?.moveBar(to: edge)
                })
        }
        menu.addItem(.separator())
        for idle in BarIdle.allCases {
            menu.addItem(
                ActionItem(idle.label, on: barIdle == idle) { [weak self] in
                    guard let self else { return }
                    UserDefaults.standard.set(idle.rawValue, forKey: Keys.idle)
                    self.placeBar()
                    self.changeRail(nil)
                    self.wakeRail()
                })
        }
        if let level = padLevel {
            menu.addItem(.separator())
            menu.addItem(
                ActionItem("Brightness follows the main screen", on: linked) { [weak self] in
                    guard let self else { return }
                    UserDefaults.standard.set(!self.linked, forKey: Keys.linked)
                    self.keepLevel(level)
                })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Open Workspace") { [weak self] in self?.showControls(.recovery) })
        menu.addItem(ActionItem(hidden ? "Show bar" : "Hide bar") { [weak self] in self?.choose(.bar) })
        return menu
    }
}

/// A menu item that carries its own action.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, on: Bool = false, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
        state = on ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("Not used") }

    @objc private func choose() { run() }
}

extension UtilityPanel {
    /// Outlines the place that a dragged bar or window would take.
    static func outline(at frame: CGRect) -> UtilityPanel {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let panel = UtilityPanel(
            frame: frame, interactive: false,
            view: shape.fill(Color.accentColor.opacity(0.35))
                .overlay(shape.stroke(Color.accentColor, lineWidth: 2)).padding(1))
        panel.hasShadow = false
        panel.orderFrontRegardless()
        return panel
    }
}

/// Touch it, or move the pointer over it, to bring the bar back.
struct BarTab: View {
    let vertical: Bool
    var body: some View {
        Capsule().fill(Color.primary.opacity(0.5)).frame(width: vertical ? 5 : 110, height: vertical ? 110 : 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Glass(material: .hudWindow, radius: 12))
            .accessibilityElement()
            .accessibilityLabel("Show bar")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { MainActor.assumeIsolated { Coordinator.live?.wakeRail() } }
    }
}

/// Opens a menu on a click and moves the bar on a drag. SwiftUI can follow neither the pointer while its own
/// window moves nor open a menu that already exists.
struct BarHandle: NSViewRepresentable {
    // The app's own Coordinator and Context types would otherwise be taken for SwiftUI's.
    typealias Coordinator = Void
    let model: WorkspaceMac.Coordinator
    let label: String
    var menu: (() -> NSMenu)?
    var movable = true

    func makeNSView(context: NSViewRepresentableContext<Self>) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: NSViewRepresentableContext<Self>) { view.settings = self }

    final class Handle: NSView {
        fileprivate var settings: BarHandle?
        private var last: CGPoint?
        private var moving = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            last = NSEvent.mouseLocation
            moving = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let settings, settings.movable, let last else { return }
            let point = NSEvent.mouseLocation
            // A finger never lands perfectly still.
            guard moving || hypot(point.x - last.x, point.y - last.y) > 8 else { return }
            moving = true
            settings.model.dragRail(by: CGSize(width: point.x - last.x, height: point.y - last.y))
            self.last = point
        }

        override func mouseUp(with event: NSEvent) {
            guard last != nil else { return }
            last = nil
            if moving {
                settings?.model.dropRail()
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                open()
            }
        }

        override func rightMouseDown(with event: NSEvent) { open() }

        private func open() {
            guard let settings, let menu = settings.menu?() else { return }
            let size = menu.size
            let corner: CGPoint
            switch settings.model.port.edge {
            case .top: corner = CGPoint(x: 0, y: 0)
            case .bottom: corner = CGPoint(x: 0, y: bounds.height + size.height)
            case .left: corner = CGPoint(x: bounds.width, y: bounds.height)
            case .right: corner = CGPoint(x: -size.width, y: bounds.height)
            }
            settings.model.railFade?.cancel()
            menu.popUp(positioning: nil, at: corner, in: self)
            settings.model.wakeRail()
        }

        override func isAccessibilityElement() -> Bool { settings?.menu != nil }
        override func accessibilityRole() -> NSAccessibility.Role? { .menuButton }
        override func accessibilityLabel() -> String? { settings?.label }
        override func accessibilityPerformPress() -> Bool {
            open()
            return true
        }
    }
}
