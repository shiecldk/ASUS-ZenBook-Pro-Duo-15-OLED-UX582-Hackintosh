import AppKit
import WorkspaceCore

/// Keep navigation local to the focused, selectable text view. Other editing and
/// selection commands still follow the ordinary AppKit responder chain.
@MainActor
final class ReaderText: NSTextView {
    enum Action { case previous, next, start, end, close }
    var onCommand: ((Action) -> Void)?

    override func pageUp(_ sender: Any?) { onCommand?(.previous) }
    override func pageDown(_ sender: Any?) { onCommand?(.next) }
    override func scrollPageUp(_ sender: Any?) { onCommand?(.previous) }
    override func scrollPageDown(_ sender: Any?) { onCommand?(.next) }
    override func scrollToBeginningOfDocument(_ sender: Any?) { onCommand?(.start) }
    override func scrollToEndOfDocument(_ sender: Any?) { onCommand?(.end) }
    override func cancelOperation(_ sender: Any?) { onCommand?(.close) }
}

@MainActor
final class ReaderWindows: NSObject, NSWindowDelegate {
    struct Access {
        let active: () -> Bool
        let foreground: () -> Bool
        let currentPair: () -> DisplayPair?
    }

    @MainActor
    private struct Pane {
        let panel: Panel
        let window: NSWindow
        let scroll: NSScrollView
        let text: ReaderText
        let clip: NSClipView
    }

    /// The reference identifies one opening, even if a later pair has the same dimensions.
    private final class Session {
        var pair: DisplayPair
        let access: Access?
        var panes: [Pane] = []
        let units: Int
        var layouts: [ReaderLayout] = []
        var size = ReaderSize.standard
        // Reflow keeps a UTF-16 position. A taller viewport can also clamp an ordinary
        // point offset temporarily. A new scroll or page command supersedes both.
        var character: Int?
        var unclamped: Double?
        var end = false
        var heights: [CGFloat] = []
        var widths: [CGFloat] = []
        var document = 0.0
        var anchor = 0.0
        var page: Double { Double(heights.reduce(CGFloat.zero, +)) }
        var maximum: Double { max(0, document - page) }
        var offsets: [Double] = []
        var presented = false

        func moved(to y: Double, endRequested: Bool = false) {
            anchor = y
            character = nil
            unclamped = nil
            end = endRequested || (y > 0 && maximum - y <= 1)
        }

        init(pair: DisplayPair, access: Access?, units: Int) {
            self.units = units
            self.pair = pair
            self.access = access
        }
    }

    private var session: Session?
    private var updating = false
    private var closing = false
    var windows: [NSWindow] { session?.panes.map(\.window) ?? [] }
    var closed: (() -> Void)?
    var interrupted: (() -> Void)?

    func open(text: String, pair: DisplayPair, access: Access) throws {
        try start(text: text, pair: pair, access: access)
    }

    /// Offscreen layout for the native tests. A session without access never orders a window.
    func prepare(text: String, pair: DisplayPair) throws {
        try start(text: text, pair: pair, access: nil)
    }

    private func start(text: String, pair: DisplayPair, access: Access?) throws {
        guard !updating, !closing, session == nil else { throw WorkspaceFailure.busy }
        guard (1...ReaderDocument.limit).contains(text.utf8.count), !text.utf8.contains(0) else {
            throw WorkspaceFailure.unsupported
        }
        updating = true
        defer { updating = false }
        let book = Session(pair: pair, access: access, units: text.utf16.count)
        session = book
        do {
            try verify(book)
            for panel in Panel.allCases {
                try addPane(panel, to: book, text: text)
            }
            try layout(book)
            try verify(book)
            if access != nil { try present(book) }
            for pane in book.panes {
                pane.clip.postsBoundsChangedNotifications = true
                pane.clip.postsFrameChangedNotifications = true
                for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                    NotificationCenter.default.addObserver(
                        self, selector: #selector(scrolled(_:)), name: name, object: pane.clip)
                }
            }
        } catch {
            if session === book { close() }
            throw error
        }
    }

    /// Only an explicit action in the Reader controls may bring an existing pair forward.
    func returnToText() throws {
        guard let book = session, book.presented, !updating else { throw WorkspaceFailure.stale }
        updating = true
        defer { updating = false }
        do { try present(book) } catch {
            if session === book { close() }
            throw error
        }
    }

    private func present(_ book: Session) throws {
        func confirm() throws {
            try verify(book)
            guard book.access?.foreground() == true, session === book else { throw WorkspaceFailure.focusChanged }
        }
        try confirm()
        if book.presented { _ = try collectScroll(book) }
        for pane in book.panes where pane.window.firstResponder !== pane.text {
            guard pane.window.makeFirstResponder(pane.text), pane.window.firstResponder === pane.text else {
                throw WorkspaceFailure.focusChanged
            }
            try confirm()
        }
        for pane in book.panes {
            pane.window.orderFront(nil)
            guard pane.window.isVisible else { throw WorkspaceFailure.readback }
            try confirm()
        }
        let upper = book.panes[0].window
        upper.makeKeyAndOrderFront(nil)
        try confirm()
        try requireFocus(book)
        book.presented = true
        // Attaching a window to a different backing scale can change its clip size.
        try layout(book, readingClips: false)
        try confirm()
        try requireFocus(book)
    }

    private func requireFocus(_ book: Session) throws {
        guard session === book, NSApp.isActive, book.panes.first?.window.isKeyWindow == true,
            book.panes.allSatisfy({ $0.window.firstResponder === $0.text })
        else { throw WorkspaceFailure.focusChanged }
    }

    /// Closing the source window ends its authorization and can change the key window.
    /// Check the resulting pair without using the expired picker or taking focus again.
    func confirmHandoff() throws {
        guard let book = session, book.presented, !updating else { throw WorkspaceFailure.stale }
        updating = true
        defer { updating = false }
        do {
            try requireFocus(book)
            try layout(book)
            try requireFocus(book)
        } catch {
            if session === book { close() }
            throw error
        }
    }

    var textSize: ReaderSize { session?.size ?? .standard }

    func setTextSize(_ size: ReaderSize) throws {
        guard let book = session, !updating else { throw WorkspaceFailure.stale }
        updating = true
        defer { updating = false }
        do {
            book.size = size
            try layout(book)
        } catch {
            if session === book { close() }
            throw error
        }
    }

    private func frame(_ panel: Panel, on pair: DisplayPair) -> NSRect {
        let width = floor(min(840, pair.work(.upper).width - 40, pair.work(.lower).width - 40))
        let area = Screens.appKit(pair.work(panel))
        let y = area.minY.rounded(.up) + 4
        let height = area.maxY.rounded(.down) - y - 4
        return NSRect(x: (area.midX - width / 2).rounded(), y: y, width: width, height: height)
    }

    private func addPane(_ panel: Panel, to book: Session, text: String) throws {
        let rect = frame(panel, on: book.pair)
        guard rect.width >= 320, rect.height >= 120 else { throw WorkspaceFailure.invalidGeometry }
        let window = NSWindow(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.animationBehavior = .none
        window.isRestorable = false
        window.isMovable = false
        window.title = panel == .upper ? "Reader · Main screen" : "Reader · Continuation"
        window.setFrame(rect, display: false)
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.borderType = .noBorder
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        let view = ReaderText(frame: NSRect(x: 0, y: 0, width: rect.width, height: 1))
        guard session === book else {
            window.close()
            throw WorkspaceFailure.stale
        }
        book.panes.append(Pane(panel: panel, window: window, scroll: scroll, text: view, clip: scroll.contentView))
        // Assigning the text or document view can synchronously retire this opening.
        defer {
            if session !== book {
                view.onCommand = nil
                view.string = ""
                scroll.documentView = nil
            }
        }
        window.delegate = self
        view.setAccessibilityLabel(panel == .upper ? "Reader, upper text" : "Reader, continuation")
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.drawsBackground = true
        view.backgroundColor = .textBackgroundColor
        view.textColor = .textColor
        guard session === book else { throw WorkspaceFailure.stale }
        view.string = text
        guard session === book else { throw WorkspaceFailure.stale }
        view.onCommand = { [weak self, weak book] command in
            guard let self, let book, self.session === book else { return }
            self.navigate(command, from: panel, in: book)
        }
        scroll.documentView = view
        guard session === book else { throw WorkspaceFailure.stale }
        guard window.makeFirstResponder(view), window.firstResponder === view else {
            throw WorkspaceFailure.focusChanged
        }
        try verify(book)
    }

    private func verify(_ book: Session) throws {
        guard session === book,
            book.panes.allSatisfy({
                $0.window.attachedSheet == nil && $0.window.contentView === $0.scroll
                    && $0.scroll.contentView === $0.clip
                    && $0.scroll.documentView === $0.text
            })
        else { throw WorkspaceFailure.stale }
        guard let access = book.access else { return }
        guard access.active(), access.currentPair() == book.pair, session === book else {
            throw WorkspaceFailure.stale
        }
        for pane in book.panes {
            let window = pane.window
            let display = book.pair.display(pane.panel)
            guard Rect(window.frame).near(Rect(frame(pane.panel, on: book.pair))),
                Rect(Screens.appKit(book.pair.work(pane.panel))).contains(Rect(window.frame))
            else { throw WorkspaceFailure.readback }
            // Check each window as it becomes visible. Waiting for the second ordering
            // could allow the first to move back from a different screen unnoticed.
            if book.presented || window.isVisible {
                guard window.isVisible, window.isOnActiveSpace, !window.isMiniaturized,
                    let screen = window.screen,
                    Rect(screen.frame).near(Rect(Screens.appKit(display.frame)), tolerance: 0.01),
                    Rect(screen.visibleFrame).near(Rect(Screens.appKit(display.visible)), tolerance: 0.01),
                    screen.backingScaleFactor == display.scale, window.backingScaleFactor == display.scale
                else { throw WorkspaceFailure.stale }
            }
        }
    }

    private func sizeChanged(_ book: Session) -> Bool {
        book.panes.map { $0.clip.bounds.width } != book.widths
            || book.panes.map { $0.clip.bounds.height } != book.heights
    }

    // A bounds notification can arrive after a page command, toolbar change, or return.
    // Read both clips before changing them. A changed height can itself clamp a clip.
    private func collectScroll(_ book: Session) throws -> Bool {
        guard !book.offsets.isEmpty else { return false }
        var requested: Double?
        var horizontal = false
        for (i, pane) in book.panes.enumerated() {
            let bounds = pane.clip.bounds
            guard bounds.origin.x.isFinite, bounds.origin.y.isFinite else { throw WorkspaceFailure.readback }
            if bounds.minX != 0 { horizontal = true }
            guard bounds.height == book.heights[i], bounds.minY != book.offsets[i] else { continue }
            guard
                let flow = ReaderFlow(
                    document: book.document, upperHeight: book.heights[0], lowerHeight: book.heights[1],
                    source: pane.panel, offset: bounds.minY)
            else { throw WorkspaceFailure.invalidGeometry }
            if let requested {
                guard abs(requested - flow.upper) <= 1 else { throw WorkspaceFailure.readback }
            } else {
                requested = flow.upper
            }
        }
        guard let requested else { return horizontal }
        book.moved(to: requested)
        return true
    }

    private func layout(_ book: Session, readingClips: Bool = true) throws {
        if readingClips { _ = try collectScroll(book) }
        // A scroller or a backing transition can change a clip during layout. Retry from current
        // measurements, never recursively from a notification or indefinitely on an unstable desktop.
        for _ in 0..<3 {
            try verify(book)
            guard book.panes.count == 2 else { throw WorkspaceFailure.stale }
            for pane in book.panes { pane.scroll.layoutSubtreeIfNeeded() }
            let widths = book.panes.map { $0.clip.bounds.size.width }
            let heights = book.panes.map { $0.clip.bounds.size.height }
            guard widths.allSatisfy({ (240...840).contains($0) }),
                heights.allSatisfy({ (60...100_000).contains($0) })
            else { throw WorkspaceFailure.invalidGeometry }

            let column = floor(min(widths[0], widths[1])) - 40
            let reflow = book.layouts.first?.width != column || book.layouts.first?.size != book.size
            if reflow || widths != book.widths || heights != book.heights {
                try measure(book, widths: widths, heights: heights, column: column, reflow: reflow)
            }
            if sizeChanged(book) { continue }
            let top = book.end ? book.maximum : (book.unclamped ?? book.anchor)
            try synchronize(book, offset: top)
            book.unclamped = top > book.anchor ? top : nil
            return
        }
        throw WorkspaceFailure.readback
    }

    private func measure(
        _ book: Session, widths: [CGFloat], heights: [CGFloat], column: CGFloat, reflow: Bool
    ) throws {
        // Capture one logical character before the first reflow. Repeatedly taking the leading
        // character of the new row would walk backwards through the document on every round trip.
        let top = book.unclamped ?? book.anchor
        if reflow, !book.end, book.character == nil, top > 0, let previous = book.layouts.first {
            let visible = book.panes[0].clip.bounds.minY
            book.character = try previous.leadingUnit(at: abs(visible - top) <= 1 ? visible : top)
        }
        if reflow { book.unclamped = nil }
        var layouts: [ReaderLayout] = []
        for (index, pane) in book.panes.enumerated() {
            guard session === book else { throw WorkspaceFailure.stale }
            if widths != book.widths {
                pane.text.textContainerInset = NSSize(width: (widths[index] - column) / 2, height: 0)
            }
            if reflow {
                layouts.append(try ReaderLayout(pane.text, width: column, size: book.size, units: book.units))
            } else {
                layouts.append(book.layouts[index])
            }
        }
        guard session === book else { throw WorkspaceFailure.stale }
        if reflow, let character = book.character, !book.end {
            let row = try layouts[0].top(containing: character)
            guard try layouts[1].top(containing: character) == row else { throw WorkspaceFailure.readback }
            book.anchor = row
        }
        book.layouts = layouts
        book.document = max(ceil(layouts[0].height), heights[0] + heights[1])
        book.widths = widths
        book.heights = heights
        for (index, pane) in book.panes.enumerated() {
            let size = NSSize(width: widths[index], height: book.document)
            if pane.text.frame.size != size { pane.text.setFrameSize(size) }
            guard session === book else { throw WorkspaceFailure.stale }
        }
    }

    private func check(_ pane: Pane, _ index: Int, in book: Session) throws {
        guard session === book, pane.scroll.documentView === pane.text, pane.scroll.contentView === pane.clip,
            pane.clip.bounds.size.height == book.heights[index], pane.clip.bounds.size.width == book.widths[index],
            abs(pane.text.frame.width - book.widths[index]) <= 0.5, abs(pane.text.frame.height - book.document) <= 0.5
        else { throw WorkspaceFailure.readback }
    }

    private func synchronize(_ book: Session, offset: Double) throws {
        guard session === book, book.heights.count == 2, book.widths.count == 2, book.layouts.count == 2,
            let flow = ReaderFlow(
                document: book.document, upperHeight: book.heights[0], lowerHeight: book.heights[1],
                source: .upper, offset: offset)
        else { throw WorkspaceFailure.invalidGeometry }

        let desired = [flow.upper, flow.lower]
        for (i, pane) in book.panes.enumerated() {
            try check(pane, i, in: book)
            let point = NSPoint(x: 0, y: desired[i])
            if pane.clip.bounds.origin != point {
                pane.clip.scroll(to: point)
                guard session === book else { throw WorkspaceFailure.stale }
                pane.scroll.reflectScrolledClipView(pane.clip)
            }
        }
        try verify(book)
        var actual: [Double] = []
        for (i, pane) in book.panes.enumerated() {
            try check(pane, i, in: book)
            try book.layouts[i].check(pane.text)
            let bounds = pane.clip.bounds
            let visible = pane.clip.documentVisibleRect
            guard Rect(visible).near(Rect(bounds), tolerance: 0.5),
                abs(visible.minY - desired[i]) <= 1, abs(visible.minX) <= 0.5
            else { throw WorkspaceFailure.readback }
            actual.append(bounds.minY)
        }
        let upper = book.panes[0].clip.documentVisibleRect
        let lower = book.panes[1].clip.documentVisibleRect
        guard abs(lower.minY - upper.maxY) <= 1 else { throw WorkspaceFailure.readback }
        try book.layouts[0].compare(book.layouts[1], from: upper.minY, to: lower.maxY)
        guard session === book else { throw WorkspaceFailure.stale }
        book.anchor = flow.upper
        book.offsets = actual
    }

    @objc private func scrolled(_ notification: Notification) {
        guard !updating, let book = session, let clip = notification.object as? NSClipView,
            book.panes.contains(where: { $0.clip === clip })
        else { return }
        updating = true
        defer { updating = false }
        do {
            try verify(book)
            if sizeChanged(book) {
                try layout(book)
            } else if try collectScroll(book) {
                try synchronize(book, offset: book.anchor)
            }
        } catch { interrupt(book) }
    }

    private func navigate(_ command: ReaderText.Action, from panel: Panel, in book: Session) {
        // Escape wins even when a layout or scroll callback is still unwinding.
        if case .close = command { return close() }
        guard !updating else { return }
        updating = true
        defer { updating = false }
        func focused() -> Bool {
            guard book.presented else { return true }
            guard NSApp.isActive, let pane = book.panes.first(where: { $0.panel == panel }) else { return false }
            return pane.window.isKeyWindow && pane.window.firstResponder === pane.text
        }
        do {
            try verify(book)
            guard focused() else { return }
            if sizeChanged(book) {
                try layout(book)
                guard focused() else { return }
            } else {
                _ = try collectScroll(book)
            }
            let page = max(1, book.page - 40)
            let offset: Double
            switch command {
            case .close: return
            case .next: offset = book.anchor + page
            case .previous: offset = book.anchor - page
            case .start: offset = 0
            case .end: offset = book.document
            }
            try synchronize(book, offset: offset)
            book.moved(to: book.anchor, endRequested: command == .end)
        } catch { interrupt(book) }
    }

    /// The toolbar or the Dock may leave a different part of the same two screens.
    /// A different display, scale or session needs a new file choice. On another desktop Reader waits.
    func updateToolbar() throws {
        guard let book = session, book.panes.allSatisfy({ $0.window.isOnActiveSpace }) else { return }
        guard !updating else {
            close()
            throw WorkspaceFailure.busy
        }
        updating = true
        defer { updating = false }
        do {
            guard let access = book.access, access.active(), let next = access.currentPair(),
                next.sameDisplays(as: book.pair), session === book
            else { throw WorkspaceFailure.stale }
            _ = try collectScroll(book)
            book.pair = next
            for pane in book.panes {
                let rect = frame(pane.panel, on: next)
                guard rect.width >= 320, rect.height >= 120 else { throw WorkspaceFailure.invalidGeometry }
                if pane.window.frame != rect { pane.window.setFrame(rect, display: true) }
                guard session === book else { throw WorkspaceFailure.stale }
            }
            try layout(book, readingClips: false)
            try verify(book)
        } catch {
            if session === book { close() }
            throw error
        }
    }

    func windowDidChangeScreen(_ notification: Notification) { recheck(notification) }
    func windowDidChangeBackingProperties(_ notification: Notification) { recheck(notification) }
    func windowDidResize(_ notification: Notification) { recheck(notification) }
    func windowDidMove(_ notification: Notification) { recheck(notification) }

    private func recheck(_ notification: Notification) {
        guard !updating, let book = session, let window = notification.object as? NSWindow,
            book.panes.contains(where: { $0.window === window })
        else { return }
        updating = true
        defer { updating = false }
        do { try layout(book) } catch { interrupt(book) }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
            session?.panes.contains(where: { $0.window === window }) == true
        else { return }
        retire(except: window)
    }

    private func interrupt(_ book: Session) {
        guard session === book else { return }
        close()
        if session == nil { interrupted?() }
    }

    func close() { retire(except: nil) }

    private func retire(except sender: NSWindow?) {
        guard let book = session else { return }
        closing = true
        session = nil
        NotificationCenter.default.removeObserver(self)
        for pane in book.panes {
            pane.window.delegate = nil
            pane.text.onCommand = nil
            pane.text.string = ""
            pane.scroll.documentView = nil
            pane.window.contentView = nil
            if pane.window !== sender { pane.window.close() }
        }
        closed?()
        closing = false
    }
}
