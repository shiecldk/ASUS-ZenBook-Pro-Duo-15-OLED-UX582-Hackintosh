import AppKit
import SwiftUI
import WorkspaceBridge
import WorkspaceCore

@MainActor
final class DragController {
    var onDrop: ((LocalAction) -> Void)?
    /// A window was pushed under the bar.
    var onPush: ((WindowID) -> Void)?

    private struct Press {
        let id: WindowID
        let number: Int64
        let time: UInt64
        var window: WindowPress
    }

    private weak var workspace: Workspace?
    private var monitor: Any?
    private var local: Any?
    private var serial: UInt64 = 0
    private var generation: UInt64 = 0
    private var processing = false
    private var press: Press?
    private var capture: (source: MacWindowPort.DragSource, gesture: TitleDrag)?
    private var mode = DragZones.off
    private var zones: [DropTarget] = []
    private var panels: [UtilityPanel] = []
    /// The outline of the place a window would take.
    private var slot: UtilityPanel? {
        didSet { oldValue?.orderOut(nil) }
    }
    private var timeout: DispatchWorkItem?

    /// The app whose window may be on the move.
    var app: Int32? { press?.id.pid }
    var moving: Bool { capture != nil }

    /// A window that is dragged out of its zone gets its own size back in every mode.
    func start(_ port: MacWindowPort, _ workspace: Workspace, zones mode: DragZones) -> Bool {
        stop()
        self.workspace = workspace
        self.mode = mode
        let token = serial
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown,
        ]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self, weak port] event in
            guard let self, let port, self.serial == token else { return }
            self.process(event, port: port)
        }
        guard monitor != nil else { return false }
        // Global monitors never receive events dispatched to Workspace.
        // A local event can cancel a capture, never start or complete one.
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if let self, self.serial == token { self.cancel() }
            return event
        }
        guard local != nil else {
            stop()
            return false
        }
        return true
    }

    func stop() {
        serial &+= 1
        cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let local { NSEvent.removeMonitor(local) }
        monitor = nil
        local = nil
    }

    func cancel() {
        generation &+= 1
        capture = nil
        press = nil
        slot = nil
        hideZones()
        timeout?.cancel()
        timeout = nil
    }

    private func hideZones() {
        zones.removeAll()
        let visible = panels
        panels.removeAll()
        for panel in visible { panel.orderOut(nil) }
    }

    private func process(_ event: NSEvent, port: MacWindowPort) {
        if event.type == .leftMouseDown {
            cancel()
        } else if press == nil && !processing {
            return
        }
        guard !processing, port.consoleActive, AX.permitted, !SPSecureInput(),
            event.buttonNumber == 0, event.modifierFlags.isDisjoint(with: [.command, .control]),
            let now = gestureTime(event: event.timestamp, uptime: ProcessInfo.processInfo.systemUptime),
            let sample = event.cgEvent, sample.location.x.isFinite, sample.location.y.isFinite
        else {
            cancel()
            return
        }
        processing = true
        defer { processing = false }
        let zoned = mode == .always || mode == .option && event.modifierFlags.contains(.option)
        // Global callbacks are asynchronous. Use Quartz's event location,
        // already in AX coordinates, even if the cursor has moved on.
        let point = Point(sample.location.x, sample.location.y)
        let number = sample.getIntegerValueField(.mouseEventNumber)
        switch event.type {
        case .leftMouseDown:
            guard event.clickCount == 1, NSEvent.pressedMouseButtons == 1,
                let window = try? visibleWindows().front(at: point)
            else { return }
            press = Press(
                id: window.id, number: number, time: now,
                window: WindowPress(window.frame, at: point, on: try? port.context().pair))
            let token = generation
            let end = DispatchWorkItem { [weak self] in
                if let self, self.generation == token { self.cancel() }
            }
            timeout = end
            DispatchQueue.main.asyncAfter(deadline: .now() + TitleDrag.longest, execute: end)
        case .leftMouseDragged:
            guard NSEvent.pressedMouseButtons & ~1 == 0 else {
                cancel()
                return
            }
            track(to: point, now: now, port: port)
            if let gesture = capture?.gesture { show(gesture, zoned: zoned, at: point) }
        case .leftMouseUp:
            defer { cancel() }
            // A quick flick may show its first movement only now.
            track(to: point, now: now, port: port)
            let token = generation
            if let press, press.window.pushed { onPush?(press.id) }
            guard press?.number == number, NSEvent.pressedMouseButtons == 0, let (source, gesture) = capture,
                let live = try? port.dragWindow(source), generation == token,
                let action = gesture.finish(
                    live, context: gesture.context, at: point, time: now, targets: zoned ? zones : nil)
            else { return }
            port.withDrop(
                released: live,
                current: { [weak self] in self?.generation == token && NSEvent.pressedMouseButtons == 0 },
                perform: { onDrop?(action) })
        default: cancel()
        }
    }

    /// Leave the app alone until one of its windows really follows the pointer.
    private func track(to point: Point, now: UInt64, port: MacWindowPort) {
        guard let id = press?.id, let live = try? visibleWindows().frame(of: id) else {
            press = nil
            return
        }
        let moves = press?.window.follow(live, at: point, now: now) == true
        guard capture == nil, let press else { return }
        let (frame, start) = (press.window.frame, press.window.start)
        guard moves else {
            // Another size, or text, a tab or a slider.
            if live.size != frame.size || live == frame && hypot(point.x - start.x, point.y - start.y) > 80 {
                self.press = nil
            }
            return
        }
        let token = generation
        do {
            let source = try port.dragSource(press.id, from: frame)
            guard generation == token else { return }
            guard
                let gesture = TitleDrag(
                    source.window, in: source.target.context, at: start, time: press.time,
                    own: workspace?.ownSize(of: press.id, now: frame.size))
            else {
                self.press = nil
                return
            }
            capture = (source, gesture)
            // An app that answers too late gets the size again at the release.
            if let frame = gesture.ownFrame(live, at: point) { try? port.resize(source, to: frame, from: live) }
        } catch WorkspaceFailure.focusChanged {
            // The app of a window in the background is still coming forward.
            return
        } catch {
            if generation == token { self.press = nil }
            return
        }
    }

    /// Show the zones, and the place in the one under the pointer.
    private func show(_ gesture: TitleDrag, zoned: Bool, at point: Point) {
        let pair = gesture.context.pair
        if !zoned {
            hideZones()
        } else if zones.isEmpty {
            zones = Panel.allCases.flatMap { DropTarget.ribbon(in: pair.work($0), on: $0) }
            panels = zones.map {
                UtilityPanel(frame: Screens.appKit($0.frame), interactive: false, view: ZoneLabel(target: $0))
            }
            for panel in panels { panel.orderFrontRegardless() }
        }
        guard let target = zones.first(where: { $0.frame.contains(point) }),
            let frame = workspace?.preview(gesture.window, on: target.panel, zone: target.zone, in: gesture.context)
                .map(Screens.appKit)
        else {
            slot = nil
            return
        }
        guard slot?.frame != frame else { return }
        slot = .outline(at: frame)
        for panel in panels { panel.orderFrontRegardless() }
    }
}

private struct ZoneLabel: View {
    let target: DropTarget
    var body: some View {
        VStack(spacing: 3) {
            if let zone = target.zone {
                ZoneGlyph(zone: zone).frame(width: 48, height: 24)
            } else {
                Image(systemName: target.panel == .upper ? "arrow.up" : "arrow.down")
                    .font(.system(size: 18, weight: .semibold)).frame(height: 24)
            }
            Text(target.zone?.title ?? target.panel.name).font(.caption.weight(.semibold))
        }
        .foregroundColor(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.accentColor.opacity(0.6)).cornerRadius(12)
        .background(Glass(material: .hudWindow, radius: 12))
    }
}

extension Panel {
    var name: String { self == .upper ? "Main screen" : "ScreenPad" }
}

extension Zone {
    var title: String {
        switch self {
        case .full: return "Fill"
        case .leftHalf: return "Left ½"
        case .rightHalf: return "Right ½"
        case .leftThird: return "Left ⅓"
        case .centerThird: return "Center ⅓"
        case .rightThird: return "Right ⅓"
        case .leftTwoThirds: return "Left ⅔"
        case .rightTwoThirds: return "Right ⅔"
        }
    }
}

struct ZoneGlyph: View {
    let zone: Zone
    var body: some View {
        GeometryReader { proxy in
            let full = Rect(0, 0, proxy.size.width, proxy.size.height)
            let area = zone.frame(in: full)
            RoundedRectangle(cornerRadius: 3).stroke(lineWidth: 1.3)
            RoundedRectangle(cornerRadius: 1.5)
                .frame(width: max(1, area.width - 4), height: max(1, area.height - 4))
                .offset(x: area.x + 2, y: area.y + 2)
        }.accessibilityHidden(true)
    }
}
