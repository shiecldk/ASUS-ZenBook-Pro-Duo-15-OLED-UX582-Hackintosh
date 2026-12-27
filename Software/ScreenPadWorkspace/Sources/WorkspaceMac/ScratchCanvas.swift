import AppKit
import WorkspaceCore

/// Local responder only. Never ask non-mouse events for a location or ordinary mouse events for tablet data.
@MainActor
final class ScratchCanvas: NSView {
    weak var model: ScratchWindow?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel("Scratchpad canvas")
        setAccessibilityHelp("Use the arrows to move. Press Space to start or finish a stroke. Escape cancels.")
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if model?.canvas === self && window !== newWindow { model?.retireStroke() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resignFirstResponder() -> Bool {
        if model?.canvas === self && model?.confirming == false { model?.cancel() }
        return super.resignFirstResponder()
    }

    /// Compare the view transform as well as the delegate notifications. Coordinates stay in points.
    struct Surface: Equatable {
        let bounds, frame: NSRect
        let origin: NSPoint
        let backing: CGFloat
    }

    var surface: Surface? {
        guard let window, Rect(bounds).valid, Rect(window.frame).valid, window.backingScaleFactor.isFinite,
            window.backingScaleFactor > 0
        else { return nil }
        let origin = convert(NSPoint.zero, from: nil)
        guard origin.x.isFinite, origin.y.isFinite else { return nil }
        return Surface(bounds: bounds, frame: window.frame, origin: origin, backing: window.backingScaleFactor)
    }

    override func viewDidHide() {
        if model?.canvas === self { model?.retireStroke() }
        super.viewDidHide()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if model?.canvas === self { model?.retireStroke() }
    }

    override func cancelOperation(_ sender: Any?) {
        guard let model, model.canvas === self, window === model.window else { return }
        model.cancel()
    }

    private func owner(of event: NSEvent, expected: NSEvent.EventType) -> ScratchWindow? {
        guard let model, model.canvas === self else { return nil }
        let canFocus = expected == .leftMouseDown && model.page.draft == nil
        guard let window, window === model.window, event.type == expected, !isHiddenOrHasHiddenAncestor,
            model.ready, canFocus || window.firstResponder === self
        else {
            model.cancel()
            return nil
        }
        // Ignore unrelated tablet traffic only after checking for a local interruption.
        if expected == .tabletPoint && !model.drawingWithTablet { return nil }
        guard event.window === window, (0...0.25).contains(ProcessInfo.processInfo.systemUptime - event.timestamp)
        else {
            model.cancel()
            return nil
        }
        // A duplicate release from a finished stroke must not cancel a new one.
        return event.timestamp >= model.acceptingSince ? model : nil
    }

    override func mouseDown(with event: NSEvent) { pointer(event, expected: .leftMouseDown) }
    override func mouseDragged(with event: NSEvent) { pointer(event, expected: .leftMouseDragged) }
    override func mouseUp(with event: NSEvent) { pointer(event, expected: .leftMouseUp) }

    override func rightMouseDown(with event: NSEvent) {
        if model?.canvas === self { model?.cancel() }
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if model?.canvas === self { model?.cancel() }
        super.otherMouseDown(with: event)
    }

    private func pointer(_ event: NSEvent, expected: NSEvent.EventType) {
        guard let model = owner(of: event, expected: expected) else { return }
        guard !model.confirming, let layout = PageLayout(in: Rect(bounds)) else { return model.cancel() }
        let source: ScratchPage.Source
        let pressure: Double?
        switch event.subtype {
        case .mouseEvent:
            source = .pointer
            pressure = nil
        case .tabletPoint:
            let value = Double(event.pressure)
            guard (0...1).contains(value) else { return model.cancel() }
            source = .tablet(event.deviceID)
            pressure = value
        default: return model.cancel()
        }
        let location = event.locationInWindow
        guard location.x.isFinite, location.y.isFinite else { return model.cancel() }
        let local = convert(location, from: nil)
        guard let point = layout.point(at: Point(local.x, local.y)) else { return model.cancel() }
        let action: ScratchPage.Action
        switch expected {
        case .leftMouseDown:
            if window?.firstResponder !== self {
                guard let before = surface else { return model.cancel() }
                model.focusCanvas()
                guard owner(of: event, expected: expected) === model else { return }
                guard window?.firstResponder === self, surface == before else { return model.cancel() }
            }
            action = .down(source, point, pressure)
        case .leftMouseDragged: action = .drag(source, point, pressure)
        case .leftMouseUp: action = .up(source, point, pressure)
        default: return model.cancel()
        }
        model.input(action, time: event.timestamp)
    }

    override func tabletPoint(with event: NSEvent) {
        guard model?.page.draft != nil, let model = owner(of: event, expected: .tabletPoint) else { return }
        model.input(.pressure(event.deviceID, Double(event.pressure)), time: event.timestamp)
    }

    override func tabletProximity(with event: NSEvent) {
        if model?.canvas === self { model?.cancel() }
    }

    override func keyDown(with event: NSEvent) {
        guard let model = owner(of: event, expected: .keyDown) else { return }
        guard event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty else {
            return super.keyDown(with: event)
        }
        let action: ScratchPage.Action
        switch event.keyCode {
        case 53: return model.cancel()
        case 49:
            guard !event.isARepeat else { return }
            action = .toggle
        case 123: action = .step(.left)
        case 124: action = .step(.right)
        case 125: action = .step(.down)
        case 126: action = .step(.up)
        default: return super.keyDown(with: event)
        }
        model.input(action, time: event.timestamp)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let model, model.canvas === self, let layout = PageLayout(in: Rect(bounds)) else { return }
        let paper = NSBezierPath(rect: layout.frame.native)
        NSColor.textBackgroundColor.setFill()
        paper.fill()
        paper.addClip()
        drawGuides(layout)
        for stroke in model.page.strokes { draw(stroke, on: layout) }
        if let draft = model.page.draft { draw(draft, on: layout) }
        if model.page.showsCursor && window?.firstResponder === self {
            let p = layout.local(model.page.cursor)
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    private func drawGuides(_ layout: PageLayout) {
        let rules = NSBezierPath()
        let sheet = layout.frame
        for row in 1..<8 {
            let y = sheet.y + Double(row) * sheet.height / 8
            rules.move(to: NSPoint(x: sheet.x, y: y))
            rules.line(to: NSPoint(x: sheet.maxX, y: y))
        }
        NSColor.separatorColor.withAlphaComponent(0.32).setStroke()
        rules.lineWidth = 0.75
        rules.stroke()
    }

    private func draw(_ stroke: ScratchPage.Stroke, on layout: PageLayout) {
        guard let first = stroke.marks.first else { return }
        let color: NSColor = stroke.tool == .accent ? .controlAccentColor : .labelColor
        color.setFill()
        color.setStroke()
        func point(_ mark: ScratchPage.Mark) -> NSPoint {
            let p = layout.local(mark.point)
            return NSPoint(x: p.x, y: p.y)
        }
        func width(_ mark: ScratchPage.Mark) -> Double { max(1, mark.width * layout.scale) }

        let start = point(first)
        let d = width(first)
        if stroke.marks.count == 1 {
            NSBezierPath(ovalIn: NSRect(x: start.x - d / 2, y: start.y - d / 2, width: d, height: d)).fill()
            return
        }

        // A constant-width pencil uses one path per stroke. Limit path splits on small pressure changes.
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = d
        path.move(to: start)
        var previous = start
        for next in stroke.marks.dropFirst() {
            let w = width(next)
            let end = point(next)
            if abs(path.lineWidth - w) > 0.25 {
                // Give both samples part of the segment, even when the first two widths differ.
                let mid = NSPoint(x: (previous.x + end.x) / 2, y: (previous.y + end.y) / 2)
                path.line(to: mid)
                path.stroke()
                path.removeAllPoints()
                path.move(to: mid)
                path.lineWidth = w
            }
            previous = end
            path.line(to: previous)
        }
        path.stroke()
    }
}
