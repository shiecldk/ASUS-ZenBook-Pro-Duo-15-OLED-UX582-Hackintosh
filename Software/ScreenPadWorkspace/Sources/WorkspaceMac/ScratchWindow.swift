import AppKit
import SwiftUI
import WorkspaceCore

/// One normal key window for drawing. The existing nonactivating toolbar never receives ink.
@MainActor
final class ScratchWindow: NSObject, NSWindowDelegate, ObservableObject {
    private(set) var window: NSWindow?
    private(set) var page = ScratchPage()
    private final class Presentation {
        var checked = false
    }
    private var presentation: Presentation?
    private var surface: ScratchCanvas.Surface?
    // Only the current draft needs its last mouse or keyboard action. A separate tablet
    // report has no position and cannot establish that the button is still held.
    private var last: (time: Double, action: ScratchPage.Action)?

    // A native report may be followed by a positioned one at the same instant. Keep one
    // pre-update value while the draft is active. Completed arrays share their storage.
    private var beforePressure: (time: Double, value: Double, page: ScratchPage)?
    private var tabletDevice: Int? {
        switch last?.action {
        case .down(.tablet(let id), _, _), .drag(.tablet(let id), _, _): return id
        default: return nil
        }
    }
    var drawingWithTablet: Bool { tabletDevice != nil }

    private var lower = false
    private(set) var acceptingSince = Double.infinity
    private var allowed: () -> Bool = { false }
    private var recover: () -> Void = {}
    weak var canvas: ScratchCanvas? {
        didSet {
            if oldValue !== canvas {
                oldValue?.setAccessibilityValue(nil)
                retireStroke()
            }
        }
    }
    @Published private(set) var status = ""
    @Published private(set) var confirming = false

    var ready: Bool {
        guard presentation?.checked == true, let window, window.isVisible, !window.isMiniaturized,
            window.isKeyWindow, window.isOnActiveSpace, window.occlusionState.contains(.visible), NSApp.isActive
        else { return false }
        return allowed()
    }

    @discardableResult
    func present(
        frame: NSRect, lower: Bool, placement: () -> Bool = { true }, allowed: @escaping () -> Bool,
        recover: @escaping () -> Void
    ) -> Bool {
        guard allowed() else { return false }
        cancel()
        let request = Presentation()
        presentation = request
        acceptingSince = .infinity
        self.allowed = allowed
        self.recover = recover
        self.lower = lower
        let window = prepare()
        // Activation, ordering, and focus can each reenter the display or session delegates.
        func stillAllowed(checkPlacement: Bool = false) -> Bool {
            guard request === presentation, window === self.window else { return false }
            guard allowed(), !window.isMiniaturized, Rect(frame).near(Rect(window.frame)),
                !checkPlacement || placement()
            else {
                if request === presentation { hide() }
                return false
            }
            return request === presentation && window === self.window
        }
        window.setFrame(frame, display: true)
        window.contentView?.layoutSubtreeIfNeeded()
        guard stillAllowed(checkPlacement: true) else { return false }
        NSApp.activate(ignoringOtherApps: true)
        guard stillAllowed(checkPlacement: true) else { return false }
        window.makeKeyAndOrderFront(nil)
        guard stillAllowed() else { return false }
        focusCanvas()
        guard stillAllowed(checkPlacement: true) else { return false }
        guard window.isVisible else {
            hide()
            return false
        }
        request.checked = true
        acceptingSince = ProcessInfo.processInfo.systemUptime.nextUp
        if let canvas, window.firstResponder === canvas {
            update("Arrows move. Space starts and finishes a stroke. Esc cancels.")
        } else {
            update("For keyboard drawing, choose a pen to focus the page.")
        }
        return true
    }

    /// Construct without ordering the window on screen, including for offscreen layout checks.
    func prepare() -> NSWindow {
        if let window { return window }
        let next = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 984, height: 440),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        next.title = "Scratchpad"
        next.isRestorable = false
        next.isReleasedWhenClosed = false
        next.tabbingMode = .disallowed
        next.collectionBehavior = [.moveToActiveSpace]
        next.minSize = NSSize(width: 600, height: 260)
        next.delegate = self
        next.contentView = NSHostingView(rootView: ScratchView(model: self))
        window = next
        return next
    }

    private func retireDelivery() {
        beforePressure = nil
        last = nil
        surface = nil
    }

    private func interrupt() {
        retireDelivery()
        if acceptingSince.isFinite { acceptingSince = ProcessInfo.processInfo.systemUptime.nextUp }
    }

    // SwiftUI may replace the responder during layout. Do not publish another view update mid-layout.
    func retireStroke() {
        interrupt()
        page.cancel()
        canvas?.needsDisplay = true
    }

    func focusCanvas() {
        if let canvas, let window, canvas.window === window { _ = window.makeFirstResponder(canvas) }
    }

    func bringToMain() {
        hide()
        recover()
    }

    func hideIfLower() {
        if lower { hide() }
    }

    func hide() {
        presentation = nil
        acceptingSince = .infinity
        cancel()
        window?.orderOut(nil)
    }

    func close() {
        window?.close()
        discard()
    }

    private func discard() {
        presentation = nil
        retireDelivery()
        acceptingSince = .infinity
        allowed = { false }
        recover = {}
        page.edit(.clear)
        confirming = false
        status = ""
        canvas = nil
        window = nil
    }

    private func current(_ notification: Notification) -> Bool {
        guard let source = notification.object as? NSWindow else { return false }
        return source === window
    }

    func windowWillClose(_ notification: Notification) {
        guard current(notification) else { return }
        discard()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard current(notification), presentation?.checked == true else { return }
        cancel()
        acceptingSince = ProcessInfo.processInfo.systemUptime.nextUp
    }

    func windowDidResignKey(_ notification: Notification) {
        guard current(notification) else { return }
        acceptingSince = .infinity
        cancel()
    }

    func windowDidResize(_ notification: Notification) {
        if current(notification) { cancel() }
    }
    func windowDidMove(_ notification: Notification) {
        if current(notification) { cancel() }
    }
    func windowDidChangeScreen(_ notification: Notification) {
        if current(notification) { cancel() }
    }
    func windowDidChangeBackingProperties(_ notification: Notification) {
        if current(notification) { cancel() }
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard current(notification) else { return }
        if !ready { cancel() }
    }

    func cancel() {
        interrupt()
        let changed = page.cancel() == .cancelled
        let pending = confirming
        if pending { confirming = false }
        if changed || pending { update("Canceled. Finished strokes are unchanged.") }
    }

    func requestClear() {
        guard ready else { return cancel() }
        cancel()
        confirming = true
        update("Clear the page and its Undo history?")
    }

    func edit(_ edit: ScratchPage.Edit) {
        guard ready else { return cancel() }
        if case .clear = edit {
            guard confirming else { return }
        } else if confirming {
            return
        }
        confirming = false
        interrupt()
        let result = page.edit(edit)
        switch edit {
        case .select(let tool): update(tool.rawValue + " pen")
        case .clear: update("Page cleared.")
        case .undo: update(result == .cancelled ? "Stroke canceled." : "Undo · \(count)")
        case .redo: update("Redo · \(count)")
        }
        focusCanvas()
    }

    private var count: String {
        page.strokes.count == 1 ? "1 stroke" : "\(page.strokes.count) strokes"
    }

    /// Coalesce a repeated press or key step, without suppressing a distinct release at the same time.
    /// Drag and pressure reports already coalesce by location in ScratchPage.
    private func repeats(_ action: ScratchPage.Action, at time: Double) -> Bool {
        guard let last, last.time == time else { return false }
        switch (last.action, action) {
        case (.toggle, .toggle): return true
        case (.step(let a), .step(let b)): return a == b
        case (.down(let a, let p, let x), .down(let b, let q, let y)): return a == b && p == q && x == y
        default: return false
        }
    }

    func input(_ action: ScratchPage.Action, time: Double) {
        guard !confirming else { return }
        let permitted = ready
        guard permitted, time >= acceptingSince, let canvas, canvas.window === window,
            window?.firstResponder === canvas,
            let current = canvas.surface, page.draft == nil || current == surface
        else { return cancel() }
        if let last, time - last.time > 15 { return cancel() }
        if repeats(action, at: time) { return }

        // Prefer a positioned event at a tied timestamp in either delivery order. Otherwise a
        // duplicate native report can change the width of the preceding mark as well as this one.
        if case .pressure(let device, let value) = action {
            guard device == tabletDevice, (0...1).contains(value) else { return cancel() }
            if time == last?.time { return }
            if let prior = beforePressure, time == prior.time {
                if value != prior.value { cancel() }
                return
            }
            beforePressure = (time, value, page)
        } else if let prior = beforePressure {
            if time == prior.time {
                page = prior.page
                canvas.needsDisplay = true
            }
            beforePressure = nil
        }
        let result = page.accept(action, at: time, now: ProcessInfo.processInfo.systemUptime, permitted: permitted)
        if page.draft == nil {
            // The page forgets its event clock on finish. Keep only a lower bound across strokes.
            switch result {
            case .finished, .moved:
                retireDelivery()
                acceptingSince = time.nextUp
            case .unchanged: break
            default: interrupt()
            }
        } else {
            surface = current
            switch action {
            case .pressure: break
            default: last = (time, action)
            }
        }
        show(result, for: action)
    }

    private func show(_ result: ScratchPage.Result, for action: ScratchPage.Action) {
        switch result {
        case .unchanged: return
        case .drawing, .moved:
            canvas?.needsDisplay = true
            if page.keyboardDrawing && page.draft?.marks.count == 1 {
                update("Drawing. Press Space to finish or Esc to cancel.")
            }
        case .finished:
            switch action {
            case .up(.tablet, _, _):
                let marks = page.strokes.last?.marks ?? []
                let varied = marks.contains { $0.width != marks.first?.width }
                let detail = varied ? "Width varied" : "One width"
                update(count + " · Tablet event · " + detail, announce: false, describeWidths: true)
            case .toggle: update(count + " · Keyboard")
            default: update(count + " · Pointer event", announce: false)
            }
        case .cancelled: update("Stroke canceled. Start again inside the page.")
        case .unavailable: update("Input paused. Return to this window and start a fresh stroke.")
        case .full: update("Page or stroke limit reached. Try a shorter stroke, Undo, or Clear.")
        case .edited: break
        }
    }

    private func update(_ message: String, announce: Bool = true, describeWidths: Bool = false) {
        status = message
        canvas?.needsDisplay = true
        canvas?.setAccessibilityValue(describeWidths ? message : count)
        if announce, let window, ready {
            NSAccessibility.post(
                element: window, notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
}

private struct ScratchView: View {
    @ObservedObject var model: ScratchWindow

    private func control(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).lineLimit(1).frame(minWidth: 44, minHeight: 38)
        }.buttonStyle(.bordered)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                if model.confirming {
                    Text("Erase all strokes?").font(.headline)
                    control("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
                    control("Erase page") { model.edit(.clear) }
                } else {
                    ForEach(ScratchPage.Tool.allCases, id: \.self) { tool in
                        Button {
                            model.edit(.select(tool))
                        } label: {
                            Text(tool.rawValue).underline(model.page.tool == tool).frame(minWidth: 44, minHeight: 38)
                        }
                        .buttonStyle(.bordered)
                        .foregroundColor(model.page.tool == tool ? .accentColor : .primary)
                        .accessibilityAddTraits(model.page.tool == tool ? .isSelected : [])
                    }
                    Divider().frame(height: 26)
                    control("Undo") { model.edit(.undo) }.disabled(!model.page.canUndo)
                        .keyboardShortcut("z", modifiers: [.command])
                    control("Redo") { model.edit(.redo) }.disabled(!model.page.canRedo)
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                    control("Clear…") { model.requestClear() }.disabled(!model.page.canUndo && !model.page.canRedo)
                }
                Spacer(minLength: 4)
                control("Main screen") { model.bringToMain() }
            }.frame(height: 44)
            PageView(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(model.status).font(.callout).lineLimit(2)
                Spacer(minLength: 4)
                Text("Erased on close or sleep").font(.caption).foregroundColor(.secondary).fixedSize()
            }.frame(minHeight: 30)
        }.padding(12)
    }
}

private struct PageView: NSViewRepresentable {
    let model: ScratchWindow

    func makeNSView(context: NSViewRepresentableContext<Self>) -> ScratchCanvas {
        let view = ScratchCanvas(frame: .zero)
        view.model = model
        model.canvas = view
        return view
    }

    func updateNSView(_ view: ScratchCanvas, context: NSViewRepresentableContext<Self>) {
        view.needsDisplay = true
    }
}
