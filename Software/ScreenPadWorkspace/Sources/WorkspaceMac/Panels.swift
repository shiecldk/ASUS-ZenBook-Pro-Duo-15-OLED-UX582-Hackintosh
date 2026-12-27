import AppKit
import FanControls
import SwiftUI
import WorkspaceBridge
import WorkspaceCore

final class UtilityPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init<Content: View>(frame: CGRect, interactive: Bool, view: Content) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        // Setting this to false would also catch clicks on the clear area around the bar.
        if !interactive { ignoresMouseEvents = true }
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        contentView = FirstClickView(rootView: view)
        setFrame(frame, display: true)
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        SPPinWindow(UInt32(clamping: windowNumber))
    }

    var used: ((NSEvent.EventType) -> Void)?
    private static let uses: Set<NSEvent.EventType> = [
        .mouseEntered, .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel,
    ]

    override func sendEvent(_ event: NSEvent) {
        if Self.uses.contains(event.type) { used?(event.type) }
        if !scrolls(event) { super.sendEvent(event) }
    }

    private var drag: (start: CGPoint, last: CGPoint, list: NSScrollView)?
    private var scrolling = false

    /// AppKit scrolls with two fingers or a wheel. Let one finger on the touchscreen drag a list that overflows.
    private func scrolls(_ event: NSEvent) -> Bool {
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown:
            scrolling = false
            drag = contentView?.scrollView(at: point).map { (point, point, $0) }
        case .leftMouseDragged:
            guard let drag else { break }
            if !scrolling, hypot(point.x - drag.start.x, point.y - drag.start.y) > 10 {
                scrolling = true
                // Release outside the window so the button under the finger does not fire.
                if let release = NSEvent.mouseEvent(
                    with: .leftMouseUp, location: CGPoint(x: -9_999, y: -9_999), modifierFlags: [],
                    timestamp: event.timestamp, windowNumber: windowNumber, context: nil,
                    eventNumber: event.eventNumber, clickCount: 0, pressure: 0)
                {
                    super.sendEvent(release)
                }
            }
            guard scrolling, let content = drag.list.documentView else { break }
            let clip = drag.list.contentView
            let up = content.isFlipped ? 1.0 : -1.0
            var bounds = clip.bounds
            bounds.origin.x += drag.last.x - point.x
            bounds.origin.y += (point.y - drag.last.y) * up
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            drag.list.reflectScrolledClipView(clip)
            self.drag?.last = point
        case .leftMouseUp:
            drag = nil
            defer { scrolling = false }
            return scrolling
        default: break
        }
        return scrolling && event.type == .leftMouseDragged
    }
}

extension NSView {
    /// The scroll view under a window point whose content does not fit.
    fileprivate func scrollView(at point: CGPoint) -> NSScrollView? {
        for view in subviews.reversed() where !view.isHidden {
            if let found = view.scrollView(at: point) { return found }
        }
        guard let list = self as? NSScrollView, let size = list.documentView?.frame.size,
            size.width > list.contentSize.width + 1 || size.height > list.contentSize.height + 1,
            convert(bounds, to: nil).contains(point)
        else { return nil }
        return list
    }
}

private final class FirstClickView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
extension Coordinator {
    func positionRail() {
        railSlot = nil
        var frame: CGRect?
        if port.mode != .hidden, let pair = try? port.context().pair, !port.covered(pair.lower) {
            frame = tucked ? RailMode.tab(on: pair, at: port.edge) : port.mode.frame(on: pair, at: port.edge)
        }
        placeTouchBar(visible: frame != nil && !tucked)
        defer { placeLedge() }
        // A bar built anew on every change of desktop flashes.
        if let rail, rail.frame == frame { return }
        rail?.orderOut(nil)
        rail = nil
        guard let frame else { return }
        let panel =
            tucked
            ? UtilityPanel(frame: frame, interactive: true, view: BarTab(vertical: port.edge.vertical))
            : UtilityPanel(frame: frame, interactive: true, view: Rail(model: self))
        panel.title = "Workspace toolbar"
        panel.hasShadow = port.mode == .expanded && !tucked
        panel.acceptsMouseMovedEvents = true
        panel.used = { [weak self] in self?.railUsed($0) }
        panel.orderFrontRegardless()
        rail = panel
        if !tucked { wakeRail() }
    }

    /// Redraw the bar after its size or edge changes and move windows and Reader out of its way.
    func changeRail(_ message: String?, refitAfter delay: Double = 0) {
        positionRail()
        do {
            try reader.updateToolbar()
            if let message { report(message) }
        } catch {
            report(
                "Reader closed because the new window positions could not be verified. Check the displays before reopening.",
                banner: true)
        }
        refit(after: delay)
    }

    /// Fit the tiled windows of this desktop to the free area of the ScreenPad. The others follow once they are shown.
    /// The Dock needs a moment to settle, and a busy app one to answer.
    func refit(after delay: Double = 0, tries: Int = 8) {
        refitJob?.cancel()
        guard delay == 0, !groupActive else {
            let job = DispatchWorkItem { [weak self] in self?.refit(tries: tries) }
            refitJob = job
            DispatchQueue.main.asyncAfter(deadline: .now() + max(delay, 0.6), execute: job)
            return
        }
        guard let pair = try? port.context().pair else { return }
        let desktop = port.desktop(on: pair.lower).id
        let area = pair.work(.lower)
        let old = fitted[desktop] ?? fitted[0] ?? area
        do {
            if area != old, try workspace.perform(.refit(from: old)).skipped[.unreadable] != nil, tries > 1 {
                return refit(after: 0.6, tries: tries - 1)
            }
        } catch WorkspaceFailure.timeout where tries > 1 {
            return refit(after: 0.6, tries: tries - 1)
        } catch {
            report("Windows on the ScreenPad kept their size. " + ((error as? WorkspaceFailure)?.guidance ?? ""))
        }
        fitted[desktop] = area
    }

    func showControls(_ section: SectionName) {
        guard port.consoleActive else { return }
        windowRecovery.cancel()
        recoveryMenu.clear()
        seeking = nil
        if section == .navigator { updateNavigator() }
        if section == .keys { loadApplications() }
        sectionName = section
        if controls == nil {
            let rect = NSRect(x: 0, y: 0, width: 860, height: 640)
            let window = NSWindow(
                contentRect: rect, styleMask: [.titled, .closable, .resizable],
                backing: .buffered, defer: false)
            window.title = "ScreenPad Workspace"
            window.minSize = NSSize(width: 850, height: 330)
            window.isReleasedWhenClosed = false
            window.tabbingMode = .disallowed
            window.isRestorable = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: Controls(model: self))
            window.collectionBehavior = [.moveToActiveSpace]
            controls = window
        }
        positionControls()
        NSApp.activate(ignoringOtherApps: true)
        controls?.makeKeyAndOrderFront(nil)
    }

    func positionControls() {
        guard let window = controls, let primary = NSScreen.screens.first else { return }
        let fallback = primary.visibleFrame
        let visible = (try? port.context().pair.upper.visible).map(Screens.appKit) ?? fallback
        let w = min(visible.width - 16, max(850, window.frame.width))
        let h = min(visible.height - 16, max(510, window.frame.height))
        window.setFrame(NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h), display: true)
    }

    func beginPairing() {
        guard port.consoleActive else { return }
        dismissMarkers()
        do {
            let candidate = try PairingProposal(Screens.inventory())
            for display in candidate.inventory {
                let area = Screens.appKit(display.visible)
                let label = display.primary ? "A    Main screen" : "B    ScreenPad"
                let rect = NSRect(x: area.midX - 148, y: area.maxY - 90, width: 296, height: 70)
                let marker = UtilityPanel(
                    frame: rect, interactive: false,
                    view:
                        Text(label).font(.title2.bold()).foregroundColor(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.accentColor).cornerRadius(16))
                marker.orderFrontRegardless()
                markers.append(marker)
            }
            proposal = candidate
            report("Confirm the two labels on the physical panels.")
        } catch { fail(error) }
    }

    func confirmPairing() {
        guard port.consoleActive, let proposal else { return }
        do {
            var answers = Set<Panel>()
            if upperConfirmed { answers.insert(.upper) }
            if lowerConfirmed { answers.insert(.lower) }
            let binding = try proposal.confirm(markers: answers, current: Screens.inventory())
            let record = try JSONEncoder().encode(binding)
            UserDefaults.standard.set(record, forKey: Keys.pair)
            port.binding = binding
            resetContext()
            report("Both internal displays are paired.")
        } catch {
            dismissMarkers()
            fail(error)
        }
    }

    func dismissMarkers() {
        for marker in markers { marker.orderOut(nil) }
        markers.removeAll()
        proposal = nil
        upperConfirmed = false
        lowerConfirmed = false
    }

    func forgetPair() {
        guard port.consoleActive else { return }
        UserDefaults.standard.removeObject(forKey: Keys.pair)
        port.binding = nil
        resetContext()
        report("Pairing cleared. No display or power command was sent.")
    }
}

@MainActor
extension Coordinator {
    func showKey(_ key: Int32, _ panel: SPPanel) {
        switch Int(key) {
        case Int(SPKeyFan):
            guard let mode = FanMode(panel) else { return }
            overlay(.fan(mode))
        case Int(SPKeyScreenPad):
            overlay(.screenPad(on: panel.level >= 0))
            followOLED()
        default: break
        }
    }

    func overlay(_ glyph: KeyGlyph) {
        // The first screen holds the menu bar. The ScreenPad may have just gone dark.
        guard port.consoleActive, let screen = NSScreen.screens.first else { return }
        keyFade?.cancel()
        keyPanel?.orderOut(nil)
        let side = KeyOverlay.side
        let frame = NSRect(x: screen.frame.midX - side / 2, y: screen.frame.minY + 140, width: side, height: side)
        let panel = UtilityPanel(frame: frame, interactive: false, view: KeyOverlay(glyph: glyph))
        panel.hasShadow = false
        panel.level = .statusBar
        panel.orderFrontRegardless()
        keyPanel = panel
        NSAccessibility.post(element: panel, notification: .announcementRequested,
            userInfo: [.announcement: glyph.label, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        let fade = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup {
                $0.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.3
                self?.keyPanel?.animator().alphaValue = 0
            } completionHandler: {
                panel.orderOut(nil)
            }
        }
        keyFade = fade
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: fade)
    }
}
