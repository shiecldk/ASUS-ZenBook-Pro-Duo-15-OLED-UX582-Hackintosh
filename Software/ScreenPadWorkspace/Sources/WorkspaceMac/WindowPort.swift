import AppKit
import ApplicationServices
import Darwin
import WorkspaceBridge
import WorkspaceCore

/// Every ordinary window on the current desktops. It cannot prove what is on hidden Spaces.
func visibleWindows() throws -> VisibleOrder {
    guard
        let rows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID) as? [[String: Any]], rows.count <= 4096
    else { throw WorkspaceFailure.unsafeInventory }
    let own = ProcessInfo.processInfo.processIdentifier
    return VisibleOrder(
        rows.compactMap { row in
            guard let layer = row[kCGWindowLayer as String] as? NSNumber, layer.intValue == 0,
                let number = row[kCGWindowNumber as String] as? NSNumber,
                let owner = row[kCGWindowOwnerPID as String] as? NSNumber,
                let bounds = row[kCGWindowBounds as String] as? [String: NSNumber],
                let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                let alpha = row[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue > 0,
                // The clear window behind the bar is none to work with.
                owner.int32Value != own || (row[kCGWindowSharingState as String] as? NSNumber)?.intValue != 0
            else { return nil }
            return (
                WindowID(pid: owner.int32Value, token: number.uint64Value),
                Rect(x.doubleValue, y.doubleValue, w.doubleValue, h.doubleValue)
            )
        })
}

/// Previews can show the labels without a live focus or process.
final class QuickBinding {
    let target: CommandTarget
    fileprivate let focus: AX.CommandFocus?
    fileprivate let launch: Date?
    var lastInput: TimeInterval?

    init(_ target: CommandTarget, focus: AX.CommandFocus? = nil, launch: Date? = nil) {
        self.target = target
        self.focus = focus
        self.launch = launch
    }

    struct Unconfirmed: Error {
        let cause: Error
    }
}

@MainActor
final class MacWindowPort {
    private struct Handle {
        let item: AXUIElement
        let application: NSRunningApplication
    }

    var binding: Pairing?
    var mode: RailMode = .expanded
    var edge = BarEdge.bottom
    /// A bar that hides itself lies over the windows and takes no room from them.
    var floats = false
    private var reserved: Double { floats ? 0 : mode.reserve(edge) }
    var sessionActive = false
    var operationDeadline = UInt64.max
    private(set) var lastApplied: Window?
    var refused: Refusal?
    var placementIssue: String?
    private(set) var epoch: UInt64 = 1
    private var handles: [WindowID: Handle] = [:]
    typealias DocumentCheck = () -> URL?
    private var linked: [WindowID: DocumentCheck] = [:]
    private var undoLinks: [WindowID: DocumentCheck] = [:]
    private var undoingGroup = false
    private var groupCheck: (() throws -> Void)?
    private var swapCheck: ((Context, WindowID?) throws -> Void)?
    private var placingDrop = false
    private var dropCheck: ((Window) throws -> Void)?

    // Keep the original action bound through the first AX mutation. After
    // that, the executor owns readback, focus recovery, and any rollback.
    func withSwapCheck<T>(
        _ check: @escaping (Context, WindowID?) throws -> Void, _ perform: () throws -> T
    ) throws -> T {
        guard swapCheck == nil else { throw WorkspaceFailure.busy }
        swapCheck = check
        defer { swapCheck = nil }
        return try perform()
    }

    func invalidate() {
        handles.removeAll()
        linked.removeAll()
        undoLinks.removeAll()
        lastApplied = nil
        epoch += 1
    }

    var consoleActive: Bool {
        guard sessionActive, let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return ConsoleAccess.permits(
            uid: geteuid(), session: info[kCGSessionUserIDKey],
            onConsole: info[kCGSessionOnConsoleKey], loggedIn: info[kCGSessionLoginDoneKey])
    }

    func context() throws -> Context {
        guard consoleActive else { throw WorkspaceFailure.denied }
        guard let binding else { throw WorkspaceFailure.unpaired }
        let generation = epoch
        let pair = try binding.resolve(Screens.inventory(), reserved: reserved, edge: edge)
        return Context(epoch: generation, pair: pair)
    }

    private func check() throws {
        guard consoleActive, AX.permitted else { throw WorkspaceFailure.denied }
        guard !SPSecureInput() else { throw WorkspaceFailure.secureInput }
    }

    func bounded<T>(_ milliseconds: UInt64, _ work: () throws -> T) throws -> T {
        let old = operationDeadline
        let ax = AX(milliseconds: milliseconds, until: old)
        operationDeadline = ax.budget.end
        defer { operationDeadline = old }
        try check()
        try ax.check()
        let result = try work()
        try ax.check()
        try check()
        return result
    }

    private func id(for item: AXUIElement, app: NSRunningApplication, ax: AX) throws -> WindowID? {
        let pid = app.processIdentifier
        guard try ax.owns(item, pid: pid), !app.isTerminated else { throw WorkspaceFailure.stale }
        guard let number = try ax.number(item) else { return nil }
        let id = WindowID(pid: pid, token: UInt64(number))
        handles[id] = Handle(item: item, application: app)
        return id
    }

    private func handle(_ id: WindowID) throws -> Handle {
        try check()
        guard let value = handles[id], !value.application.isTerminated,
            value.application == NSRunningApplication(processIdentifier: id.pid)
        else { throw WorkspaceFailure.stale }
        return value
    }

    func currentFocus() throws -> WindowID? {
        try check()
        let ax = AX(milliseconds: 240, until: operationDeadline)
        guard let front = NSWorkspace.shared.frontmostApplication else { throw WorkspaceFailure.missingFocus }
        if front.processIdentifier == ProcessInfo.processInfo.processIdentifier { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        guard try ax.get(app, "AXFrontmost") as? Bool == true else { throw WorkspaceFailure.focusChanged }
        guard let focused = try ax.element(app, "AXFocusedWindow") else { return nil }
        let result = try id(for: focused, app: front, ax: ax)
        guard NSWorkspace.shared.frontmostApplication == front,
            try ax.get(app, "AXFrontmost") as? Bool == true
        else { throw WorkspaceFailure.focusChanged }
        try check()
        return result
    }

    private func inspect(_ id: WindowID, frame: Rect?, visible: VisibleOrder, ax: AX) throws -> Window {
        let ref = try handle(id)
        let (element, app) = (ref.item, ref.application)
        var w = Window(id, app: app.bundleIdentifier ?? "", frame: frame ?? Rect(0, 0, 0, 0))
        func classify() throws -> Skip? {
            if app.isHidden { return .hidden }
            guard try ax.get(element, "AXRole") as? String == "AXWindow",
                try ax.get(element, "AXSubrole") as? String == "AXStandardWindow"
            else { return .dialog }
            guard let modal = try ax.get(element, "AXModal") as? Bool else { return .unreadable }
            if modal { return .dialog }
            guard let minimized = try ax.get(element, "AXMinimized") as? Bool else { return .unreadable }
            if minimized { return .minimized }
            let keys = try ax.attributes(element)
            guard keys.contains("AXFullScreen"), let full = try ax.get(element, "AXFullScreen") as? Bool
            else { return .unreadable }
            if full { return .fullScreen }
            guard frame != nil else { return .unreadable }
            guard visible.rank(w) != nil else { return .otherSpace }
            guard try ax.writable(element, "AXPosition"), try ax.writable(element, "AXSize")
            else { return .resistant }
            if keys.contains("AXMinSize") { w.minimum = try ax.minimum(element) }
            return nil
        }
        w.exclusion = try classify()
        return w
    }

    func snapshot() throws -> Desktop {
        try bounded(2_000) {
            let ax = AX(milliseconds: 2_000, until: operationDeadline)
            let initial = try context()
            let focused = try currentFocus()
            try swapCheck?(initial, focused)
            let visible = try visibleWindows()
            let own = ProcessInfo.processInfo.processIdentifier
            var result: [Window] = []
            var skipped: [Skip: Int] = [:]
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.processIdentifier != own
            }
            guard apps.count <= 256 else { throw WorkspaceFailure.capacity }
            for app in apps {
                let pid = app.processIdentifier
                if app.isHidden {
                    skipped[.hidden, default: 0] += 1
                    continue
                }
                guard visible.contains(pid), !app.isTerminated else { continue }
                do {
                    guard let elements = try ax.list(AXUIElementCreateApplication(pid), "AXWindows", limit: 96) else {
                        skipped[.unreadable, default: 0] += 1
                        continue
                    }
                    guard result.count + elements.count <= 256 else { throw WorkspaceFailure.capacity }
                    result += try elements.compactMap { item in
                        guard let id = try id(for: item, app: app, ax: ax) else { return nil }
                        return try inspect(id, frame: ax.frame(item), visible: visible, ax: ax)
                    }
                } catch WorkspaceFailure.timeout {
                    // An app that hangs must not hold up the others.
                    try ax.check()
                    skipped[.unreadable, default: 0] += 1
                }
            }
            guard try context() == initial, try currentFocus() == focused else { throw WorkspaceFailure.stale }
            try swapCheck?(initial, focused)
            try checkLinks(in: &result, pair: initial.pair, ax: ax)
            let live = Set(result.map(\.id))
            handles = handles.filter { live.contains($0.key) || $0.key == focused }
            return Desktop(
                context: initial, windows: visible.sorted(result, focus: focused), focus: focused, skipped: skipped)
        }
    }

    func read(_ id: WindowID) throws -> Window {
        try bounded(1_000) {
            let ax = AX(milliseconds: 1_000, until: operationDeadline, patience: .max)
            let ref = try handle(id)
            try checkDocument(id, item: ref.item, ax: ax)
            return try inspect(id, frame: ax.frame(ref.item), visible: visibleWindows(), ax: ax)
        }
    }

    func setFrame(_ rect: Rect, for id: WindowID, in expected: Context) throws {
        try setFrame(rect, replacing: read(id), in: expected, focus: currentFocus())
    }

    func setFrame(
        _ rect: Rect, replacing window: Window, in expected: Context, focus: WindowID?, willWrite: () -> Void = {}
    ) throws {
        lastApplied = nil
        // Only the first move of a drop checks the gesture. A rollback must work without it, and so must a second try
        // at another size, which starts from the same frame.
        let checkDrop = dropCheck
        dropCheck = nil
        // Terminal rounds each size and took up to 1.1 seconds. Running out here leaves the window half moved.
        try bounded(2_000) {
            let ax = AX(milliseconds: 2_000, until: operationDeadline, patience: .max)
            let ref = try handle(window.id)
            guard window.reason(on: expected.pair) == nil, try read(window.id) == window,
                rect.valid, expected.pair.owner(of: rect) != nil
            else { throw WorkspaceFailure.stale }
            guard let owner = NSWorkspace.shared.frontmostApplication else { throw WorkspaceFailure.focusChanged }
            var current = window
            var requested = window.frame
            var steps = placementSteps(from: window.frame, to: rect, on: expected.pair)
            var planned = steps.count
            var index = 0
            while index < steps.count {
                let step = steps[index]
                defer { index += 1 }
                guard try ax.get(ref.item, "AXModal") as? Bool == false,
                    try ax.get(ref.item, "AXMinimized") as? Bool == false,
                    try ax.get(ref.item, "AXFullScreen") as? Bool == false
                else { throw WorkspaceFailure.stale }
                try checkDocument(window.id, item: ref.item, ax: ax)
                try checkGroupSource()
                let resize = step.x == requested.x && step.y == requested.y
                let moved = resize ? step : Rect(step.x, step.y, current.frame.width, current.frame.height)
                @MainActor func beforeWrite() throws {
                    // The handle still works after a change of Space, but then the window is no longer listed.
                    guard !ref.application.isTerminated, !ref.application.isHidden,
                        try ax.frame(ref.item) == current.frame, try visibleWindows().rank(current) != nil
                    else { throw WorkspaceFailure.stale }
                    // These reads can outlast a focus change or a display change. Look at both last.
                    let liveFocus = try currentFocus()
                    guard liveFocus == focus, NSWorkspace.shared.frontmostApplication == owner else {
                        throw WorkspaceFailure.focusChanged
                    }
                    let liveContext = try context()
                    guard liveContext == expected else { throw WorkspaceFailure.stale }
                    if index == 0 { try checkDrop?(window) }
                    if let check = swapCheck {
                        swapCheck = nil
                        try check(liveContext, liveFocus)
                    }
                    try check()
                    try ax.check()
                    willWrite()
                }
                if resize {
                    var size = step.native.size
                    try ax.set(ref.item, "AXSize", .cgSize, &size, beforeWrite: beforeWrite)
                } else {
                    var origin = step.native.origin
                    try ax.set(ref.item, "AXPosition", .cgPoint, &origin, beforeWrite: beforeWrite)
                }
                var latest: Rect?
                var repeats = 0
                let observed: Rect
                do {
                    observed = try settledPlacement(target: step, or: moved) {
                        try ax.check()
                        guard !ref.application.isTerminated, !ref.application.isHidden else {
                            throw WorkspaceFailure.stale
                        }
                        let next = try ax.frame(ref.item)
                        repeats = next == latest ? repeats + 1 : 0
                        latest = next
                        guard let frame = latest,
                            frame.rounded(into: step) || frame.near(step) || frame.near(moved)
                        else { return (latest, false) }
                        var candidate = current
                        candidate.frame = frame
                        return (frame, try visibleWindows().rank(candidate) != nil)
                    } wait: {
                        try ax.check()
                        guard AX.now + 16 < ax.budget.end else {
                            throw WorkspaceFailure.timeout
                        }
                        Thread.sleep(forTimeInterval: 0.016)
                    }
                } catch WorkspaceFailure.readback {
                    if placementIssue == nil {
                        if let frame = latest, frame.near(step) {
                            placementIssue = "WindowServer did not confirm the new position."
                        } else if let frame = latest, resize {
                            placementIssue =
                                "Requested \(Int(step.width)) × \(Int(step.height)) points. The app reported \(Int(frame.width)) × \(Int(frame.height))."
                        } else {
                            placementIssue = "The app did not confirm the requested window position."
                        }
                    }
                    // The app settled on its own size after this write. Record it so rollback can restore the
                    // window. Any other origin means someone else moved it.
                    let origin = resize ? current.frame : step
                    if let frame = latest, repeats >= 3,
                        frame.near(Rect(origin.x, origin.y, frame.width, frame.height))
                    {
                        var live = current
                        live.frame = frame
                        if try visibleWindows().rank(live) != nil {
                            lastApplied = live
                            if resize, let refusal = Refusal(live, asked: step) { refused = refusal }
                        }
                    }
                    throw WorkspaceFailure.readback
                }
                requested = step
                try checkDocument(window.id, item: ref.item, ax: ax)
                current.frame = observed
                lastApplied = current
                if index == 0, !resize, observed.height > step.height + 1 {
                    // Not every app cuts a window that is too tall for the ScreenPad.
                    steps = [step] + placementSteps(from: observed, to: rect)
                    planned = steps.count
                }
                if index == steps.count - 1, let panel = expected.pair.owner(of: rect),
                    let smaller = trimmedPlacement(
                        rect, observed: observed, in: expected.pair.room(panel, for: rect.size),
                        attempt: steps.count - planned)
                {
                    steps.append(smaller)
                }
            }
        }
    }

    func focus(_ id: WindowID, in expected: Context, activate: Bool) throws {
        // A sibling may have received a real click during a drag. Never
        // raise the original window in response to that change.
        guard !placingDrop else { throw WorkspaceFailure.focusChanged }
        // Navigator already asked Launch Services to activate the app. Never reactivate
        // a background process after waiting for its windows.
        try bounded(800) {
            let ax = AX(milliseconds: 800, until: operationDeadline)
            let ref = try handle(id)
            @MainActor func checkFront() throws {
                guard try context() == expected, !ref.application.isTerminated else { throw WorkspaceFailure.stale }
                guard NSWorkspace.shared.frontmostApplication == ref.application else {
                    throw WorkspaceFailure.focusChanged
                }
                try check()
            }
            try checkFront()
            let original = try currentFocus()
            guard try read(id).reason(on: expected.pair) == nil else { throw WorkspaceFailure.stale }
            // A same-app focus change can be a click on another monitor.
            // Only recover focus automatically while both windows belong to the pair.
            @MainActor func checkRecovery() throws {
                guard !activate else { return }
                guard let original, let current = try currentFocus(), current == original || current == id,
                    let frame = try ax.frame(handle(current).item), expected.pair.owner(of: frame) != nil,
                    let target = try ax.frame(ref.item), expected.pair.owner(of: target) != nil,
                    try currentFocus() == current
                else { throw WorkspaceFailure.focusChanged }
                try checkFront()
                try ax.check()
            }
            let main = try ax.writable(ref.item, "AXMain")
            guard try currentFocus() == original else { throw WorkspaceFailure.focusChanged }
            try checkFront()
            if main {
                try ax.call(ref.item, failure: .focusChanged) {
                    try checkRecovery()
                    return AXUIElementSetAttributeValue(ref.item, "AXMain" as CFString, kCFBooleanTrue)
                }
                let next = try currentFocus()
                guard next == id || next == original else { throw WorkspaceFailure.focusChanged }
            }
            try checkFront()
            try ax.call(ref.item, failure: .focusChanged) {
                try checkRecovery()
                return AXUIElementPerformAction(ref.item, "AXRaise" as CFString)
            }
        }
    }

    // Parse AXDocument as data. Never resolve a path supplied by another app.
    static func localPath(_ url: URL) -> String? {
        guard url.isFileURL, url.baseURL == nil, url.host == nil || url.host == "" || url.host == "localhost",
            url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
            url.path.hasPrefix("/"), !url.path.hasPrefix("//"), !url.absoluteString.contains("%00"),
            url.path.rangeOfCharacter(from: .controlCharacters) == nil,
            !url.pathComponents.contains(".."), !url.pathComponents.contains(".")
        else { return nil }
        return url.path
    }

    private func matches(_ url: URL, item: AXUIElement, ax: AX) throws -> Bool {
        guard let text = try ax.get(item, "AXDocument") as? String, text.utf8.count <= 8192,
            let document = URL(string: text), let path = Self.localPath(document)
        else { return false }
        return path.utf8.elementsEqual(url.path.utf8)
    }

    private func checkDocument(_ id: WindowID, item: AXUIElement, ax: AX) throws {
        guard let resolve = linked[id] else { return }
        guard let url = resolve(), try matches(url, item: item, ax: ax) else { throw WorkspaceFailure.stale }
    }

    private func checkLinks(in windows: inout [Window], pair: DisplayPair, ax: AX) throws {
        for (id, resolve) in linked {
            guard let i = windows.firstIndex(where: { $0.id == id }), windows[i].reason(on: pair) == nil else {
                continue
            }
            guard let url = resolve(), try matches(url, item: handle(id).item, ax: ax) else {
                windows[i].exclusion = .changed
                continue
            }
            // Launch needs one unique match, even on the fresh transaction snapshot.
            // Undo already knows the exact window and may skip it independently.
            if groupCheck != nil {
                for w in windows where w.id.pid == id.pid && w.id != id && w.reason(on: pair) == nil {
                    if try matches(url, item: handle(w.id).item, ax: ax) { throw WorkspaceFailure.ambiguous }
                }
            }
        }
    }

    func matchingDocuments(
        _ documents: [String: URL], processes: [String: Int32], in desktop: Desktop, until deadline: UInt64
    ) throws -> Set<WindowID> {
        guard !documents.isEmpty else { return [] }
        let ax = AX(milliseconds: 500, until: deadline)
        var result = Set<WindowID>()
        for window in desktop.eligible {
            guard processes[window.app] == window.id.pid, let url = documents[window.app] else { continue }
            if try matches(url, item: handle(window.id).item, ax: ax) { result.insert(window.id) }
        }
        return result
    }

    func withDocuments(
        _ documents: [WindowID: DocumentCheck], checking: @escaping () throws -> Void,
        _ work: () throws -> Outcome?
    ) throws -> Outcome? {
        guard groupCheck == nil, !undoingGroup else { throw WorkspaceFailure.busy }
        linked = documents
        groupCheck = checking
        defer {
            groupCheck = nil
            linked.removeAll()
        }
        return try work()
    }

    func title(for id: WindowID) throws -> String {
        let ax = AX(milliseconds: 100, until: operationDeadline)
        let ref = try handle(id)
        guard let value = try ax.get(ref.item, "AXTitle") as? String else { return "" }
        return String(value.prefix(140))
    }

    struct DragSource {
        let window: Window
        let target: CommandTarget
        let launch: Date
    }

    /// Ask the app only once one of its windows follows the pointer. Until then a press is none of our business.
    func dragSource(_ id: WindowID, from frame: Rect) throws -> DragSource {
        try bounded(200) {
            let ax = AX(milliseconds: 200, until: operationDeadline)
            guard try currentFocus() == id, let launch = try handle(id).application.started else {
                throw WorkspaceFailure.focusChanged
            }
            let window = try inspect(id, frame: frame, visible: VisibleOrder([(id, frame)]), ax: ax)
            let target = CommandTarget(window: window, context: try context())
            _ = try commandOwner(target, launch: launch)
            return DragSource(window: window, target: target, launch: launch)
        }
    }

    /// Give a window another size in the middle of its drag. macOS goes on moving it from wherever it is.
    func resize(_ source: DragSource, to frame: Rect, from start: Rect) throws {
        try bounded(250) {
            let ax = AX(milliseconds: 250, until: operationDeadline, patience: .max)
            let item = try commandOwner(source.target, launch: source.launch).item
            var size = frame.native.size
            try ax.set(item, "AXSize", .cgSize, &size)
            // The pointer has moved on. Only the way to it along the title bar counts.
            guard frame.x != start.x, let now = try visibleWindows().frame(of: source.target.id) else { return }
            var origin = CGPoint(x: now.x + frame.x - start.x, y: now.y)
            try ax.set(item, "AXPosition", .cgPoint, &origin)
        }
    }

    /// An app learns the last movement of its window only after the release. Some then give a window on another
    /// display the size it last had there. Wait until both are done.
    func dragWindow(_ source: DragSource) throws -> Window {
        try bounded(2_000) {
            let target = source.target
            var live = try read(target.id)
            while true {
                Thread.sleep(forTimeInterval: 0.032)
                let next = try read(target.id)
                if next == live, next.exclusion != .otherSpace { break }
                live = next
            }
            _ = try commandOwner(target, launch: source.launch)
            guard try currentFocus() == target.id, try context() == target.context else {
                throw WorkspaceFailure.focusChanged
            }
            return live
        }
    }

    /// Place a window that was just dropped, unless something changes before the first write.
    func withDrop(released: Window, current: @escaping () -> Bool, perform: () -> Void) {
        guard !placingDrop, current() else { return }
        placingDrop = true
        defer {
            dropCheck = nil
            placingDrop = false
        }
        dropCheck = { original in
            guard original == released, current() else { throw WorkspaceFailure.stale }
        }
        perform()
    }

    private func commandOwner(_ target: CommandTarget, launch: Date) throws -> Handle {
        let ref = try handle(target.id)
        guard let front = NSWorkspace.shared.frontmostApplication, front == ref.application,
            front.processIdentifier == target.id.pid, front.bundleIdentifier == target.app,
            front.started == launch, ref.application.started == launch,
            front.activationPolicy == .regular, front.isActive, !front.isTerminated, !front.isHidden
        else { throw WorkspaceFailure.focusChanged }
        return ref
    }

    private func checkedField(_ target: CommandTarget, launch: Date, ax: AX) throws -> AX.CommandFocus {
        let ref = try commandOwner(target, launch: launch)
        let live = try read(target.id)
        let field = try ax.commandFocus(pid: target.id.pid, window: ref.item)
        try target.check(focus: currentFocus(), window: live, in: context(), secure: SPSecureInput())
        _ = try commandOwner(target, launch: launch)
        return field
    }

    func commandTarget() throws -> QuickBinding {
        try bounded(750) {
            guard let id = try currentFocus(), let launch = try handle(id).application.started else {
                throw WorkspaceFailure.missingFocus
            }
            let target = try CommandTarget(window: read(id), context: context())
            let ax = AX(milliseconds: 750, until: operationDeadline)
            let focus = try checkedField(target, launch: launch, ax: ax)
            return QuickBinding(target, focus: focus, launch: launch)
        }
    }

    func run(_ command: QuickCommand, on binding: QuickBinding, stillBound: () -> Bool = { true }) throws {
        guard let focus = binding.focus, let launch = binding.launch, stillBound() else {
            throw WorkspaceFailure.focusChanged
        }
        let target = binding.target
        let pid = target.id.pid
        var attempted = false
        do {
            try bounded(1_200) {
                let ax = AX(milliseconds: 1_200, until: operationDeadline)
                let app = AXUIElementCreateApplication(pid)
                @MainActor func requireField() throws {
                    guard let current = try ax.element(app, "AXFocusedUIElement"), CFEqual(current, focus.field) else {
                        throw WorkspaceFailure.focusChanged
                    }
                }
                @MainActor func verifyFocus(before path: AX.CommandPath? = nil) throws {
                    let ref = try commandOwner(target, launch: launch)
                    guard try ax.commandFocus(pid: pid, window: ref.item) == focus else {
                        throw WorkspaceFailure.focusChanged
                    }
                    if let path, try !ax.confirms(path, pid: pid, command: command) {
                        throw WorkspaceFailure.commandUnavailable
                    }
                    try requireField()
                    guard try context() == target.context else { throw WorkspaceFailure.stale }
                    _ = try commandOwner(target, launch: launch)
                    guard stillBound() else { throw WorkspaceFailure.focusChanged }
                    try ax.check()
                }
                try invokeCommand(
                    budget: ax.budget, now: { AX.now },
                    field: {
                        let current = try self.checkedField(target, launch: launch, ax: ax)
                        guard current == focus, stillBound() else { throw WorkspaceFailure.focusChanged }
                        return current
                    },
                    resolve: { try ax.menuPath(pid: pid, command: command) },
                    confirm: { try ax.confirms($0, pid: pid, command: command) },
                    same: ==,
                    press: { path in
                        try ax.call(path.item, failure: .commandUnavailable) {
                            // Check both sides of the final lookup. AX calls, including
                            // timeout setup, can return after focus or menu changes.
                            try requireField()
                            guard try ax.menuPath(pid: pid, command: command) == path else {
                                throw WorkspaceFailure.commandUnavailable
                            }
                            try verifyFocus(before: path)
                            attempted = true
                            return AXUIElementPerformAction(path.item, "AXPress" as CFString)
                        }
                    })
                try verifyFocus()
            }
        } catch {
            // An app can act before replying, even when AX reports a timeout.
            if attempted { throw QuickBinding.Unconfirmed(cause: error) }
            throw error
        }
    }
}

// Swift 6 can check the actor when a synchronous core protocol calls back.
// On Swift 5.9 the main-actor coordinator owns the port and all transactions.
#if compiler(>=6)
extension MacWindowPort: @preconcurrency GuardedWorkspacePort, @preconcurrency PartialWriteEvidence,
    @preconcurrency GroupWindowPort
{}
#else
extension MacWindowPort: GuardedWorkspacePort, PartialWriteEvidence, GroupWindowPort {}
#endif

extension MacWindowPort {
    func checkGroupSource() throws { try groupCheck?() }

    func beginGroupRecovery() {
        // Cancellation stops forward writes. Rollback still has to verify
        // each actual document, frame, owner, focus, and desktop.
        groupCheck = nil
    }

    func rememberDocuments(for windows: Set<WindowID>) {
        undoLinks = linked.filter { windows.contains($0.key) }
    }

    func withUndoDocuments(_ work: () throws -> Outcome) throws -> Outcome {
        guard !undoingGroup, groupCheck == nil else { throw WorkspaceFailure.busy }
        linked = undoLinks
        undoingGroup = true
        defer {
            linked.removeAll()
            undoingGroup = false
        }
        return try work()
    }
}
