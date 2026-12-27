import AppKit
import ApplicationServices
import WorkspaceCore

@MainActor
extension Coordinator {
    /// Give the bar an edge that windows feel. macOS holds a dragged window at the edge of a normal window until the
    /// pointer is 32 points ahead, then lets it pass. It takes no notice of the bar, which floats above that level, so
    /// a clear window lies behind it.
    func placeLedge() {
        let band = rail == nil ? nil : (try? port.context().pair.band).map(Screens.appKit)
        if ledge?.frame != band {
            ledge?.orderOut(nil)
            ledge = band.map(NSPanel.ledge)
        }
        watchFront()
    }

    /// Hear from the front app while the bar takes room from its windows. One that has just started answers late.
    func watchFront(_ front: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier, tries: Int = 5) {
        titleJob?.cancel()
        let app = ledge != nil && trusted && front != ProcessInfo.processInfo.processIdentifier ? front : nil
        if watch?.app != app { watch = app.flatMap(WindowWatch.init) }
        guard let app else { return }
        if watch != nil { return windowChanged() }
        guard tries > 1 else { return }
        checkTitles(after: 1) { $0.watchFront(app, tries: tries - 1) }
    }

    func windowChanged(resized: Bool = false) {
        if resized, NSEvent.pressedMouseButtons != 0, !drag.moving { resizedByHand = true }
        checkTitles(after: 0.12) { $0.windowSettled() }
    }

    private func checkTitles(after delay: Double, _ work: @escaping @MainActor (Coordinator) -> Void) {
        titleJob?.cancel()
        let job = DispatchWorkItem { [weak self] in
            if let self { work(self) }
        }
        titleJob = job
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: job)
    }

    /// Bring a title bar out from under the bar, unless its user put it there.
    private func windowSettled() {
        guard NSEvent.pressedMouseButtons == 0 else { return windowChanged() }
        // macOS notes the edges as the button goes down, and only those that no other window covers.
        ledge?.orderFrontRegardless()
        let byHand = resizedByHand
        resizedByHand = false
        guard !groupActive, let context = try? port.context(), let id = try? port.currentFocus(),
            let frame = try? visibleWindows().frame(of: id)
        else { return }
        if byHand { titles.leave(id) }
        if let (place, from) = titles.check(id, at: frame, on: context.pair, now: AX.now) {
            move(.drop(id, at: place, in: context, from: from))
            titles.moved(id, now: AX.now)
            // Its app refused.
            if (try? visibleWindows().frame(of: id)) == frame { titles.leave(id) }
        }
    }
}

extension NSPanel {
    fileprivate static func ledge(at frame: CGRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        // Screenshots and window pickers leave it out, and so does visibleWindows().
        panel.sharingType = .none
        panel.setAccessibilityElement(false)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        return panel
    }
}

/// Hears from an app when another of its windows comes forward, moves or gets a new size.
@MainActor
final class WindowWatch {
    let app: pid_t
    private let observer: AXObserver

    init?(_ app: pid_t) {
        self.app = app
        var made: AXObserver?
        let status = AXObserverCreate(
            app,
            { _, _, name, _ in
                let resized = name as String == kAXWindowResizedNotification
                MainActor.assumeIsolated { Coordinator.live?.windowChanged(resized: resized) }
            }, &made)
        guard status == .success, let made else { return nil }
        observer = made
        let element = AXUIElementCreateApplication(app)
        AXUIElementSetMessagingTimeout(element, 0.25)
        for name in [kAXFocusedWindowChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
            guard AXObserverAddNotification(made, element, name as CFString, nil) == .success else { return nil }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
    }

    deinit { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
}
