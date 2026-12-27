import Foundation

/// A window of a running application. The token is its number in WindowServer, never a title or a list index.
public struct WindowID: Equatable, Hashable {
    public let pid: Int32
    public let token: UInt64
    public init(pid: Int32, token: UInt64) {
        self.pid = pid
        self.token = token
    }
}

public enum Skip: String {
    case hidden, minimized, dialog, fullScreen, otherSpace, resistant, external, ambiguous, unreadable
    case missing, changed, tooLarge

    package var label: String {
        switch self {
        case .hidden, .minimized, .dialog, .changed: return rawValue
        case .fullScreen: return "full screen"
        case .otherSpace: return "on another desktop"
        case .resistant: return "cannot be moved"
        case .external: return "on another display"
        case .ambiguous: return "between displays"
        case .unreadable: return "not readable"
        case .missing: return "closed"
        case .tooLarge: return "too large"
        }
    }
}

public struct Window: Equatable {
    public var id: WindowID
    public var app: String
    public var frame: Rect
    public var minimum: Size
    public var exclusion: Skip?

    public init(_ id: WindowID, app: String, frame: Rect, minimum: Size = Size(1, 1), exclusion: Skip? = nil) {
        self.id = id
        self.app = app
        self.frame = frame
        self.minimum = minimum
        self.exclusion = exclusion
    }

    public func reason(on pair: DisplayPair) -> Skip? {
        if let exclusion { return exclusion }
        guard frame.valid, minimum.valid else { return .unreadable }
        guard !pair.extras.contains(where: { $0.frame.overlap(frame) > 0 }) else { return .external }
        return pair.owner(of: frame) == nil ? .ambiguous : nil
    }
}

public struct Context: Equatable {
    public let epoch: UInt64
    public let pair: DisplayPair
    public init(epoch: UInt64, pair: DisplayPair) {
        self.epoch = epoch
        self.pair = pair
    }

    /// An app that opens or quits can resize the Dock, and with it the free area. Everything else must match.
    package func sameDisplays(as other: Self) -> Bool {
        epoch == other.epoch && pair.sameDisplays(as: other.pair)
    }
}

public struct Desktop {
    public var context: Context
    public var windows: [Window]
    public var focus: WindowID?
    public var skipped: [Skip: Int]

    public init(context: Context, windows: [Window], focus: WindowID?, skipped: [Skip: Int] = [:]) {
        self.context = context
        self.windows = windows
        self.focus = focus
        self.skipped = skipped
    }

    public var eligible: [Window] { windows.filter { $0.reason(on: context.pair) == nil } }

    public func window(_ id: WindowID) -> Window? { windows.first(where: { $0.id == id }) }

    package func validated() throws -> Self {
        guard context.epoch > 0, windows.count <= 256, skipped.values.allSatisfy({ (0...4096).contains($0) }),
            Set(windows.map(\.id)).count == windows.count,
            windows.allSatisfy({ $0.id.pid > 0 && $0.id.token > 0 })
        else {
            throw WorkspaceFailure.unsafeInventory
        }
        return self
    }
}

/// All calls run on one serial executor (the main thread in AppKit). Adapters check trust,
/// session, and epoch again before each mutation. Reading must query the affected app.
public protocol WorkspacePort: AnyObject {
    func context() throws -> Context
    func snapshot() throws -> Desktop
    func read(_ id: WindowID) throws -> Window
    func setFrame(_ frame: Rect, for id: WindowID, in context: Context) throws
    func currentFocus() throws -> WindowID?
    func focus(_ id: WindowID, in context: Context, activate: Bool) throws
}

public enum LocalAction {
    case send(Panel)
    case tile(Zone)
    /// Undo returns the window to `from`, where its drag began, or as near as it fits on that display.
    case place(WindowID, on: Panel, zone: Zone?, in: Context, from: Rect)
    /// Correct a window that came to rest under the toolbar or left a zone.
    case drop(WindowID, at: Rect, in: Context, from: Rect)
    case swap, rescue, save, recall, undo
    case navigate(WindowID, in: Context)
    case arrange(TaskGroup, in: Context)
    /// The lower work area changed. Take along windows that filled a zone of the old area or touched its top.
    case refit(from: Rect)
}

public struct Outcome: Equatable {
    public internal(set) var moved = 0
    public internal(set) var saved = 0
    public internal(set) var skipped: [Skip: Int] = [:]
    public init() {}
    public var skippedCount: Int { skipped.values.reduce(0, +) }

    mutating func skip(_ reason: Skip) { skipped[reason, default: 0] += 1 }
}

struct Move {
    var window: Window
    var target: Rect
    let panel: Panel
    /// The user chose this spot. It can reach over the edges of the work area.
    var free = false
}

struct History {
    let context: Context
    var moves: [Move]
    let focus: WindowID?

    /// Know the windows again that a refit has moved since.
    mutating func follow(_ refit: History) {
        for new in refit.moves {
            if let i = moves.firstIndex(where: { $0.window.id == new.window.id && $0.target.near(new.window.frame) }) {
                moves[i].target = new.target
            }
        }
    }
}

struct Placement {
    let id: WindowID
    let panel: Panel
    let frame: RelativeFrame
}

struct Plan {
    var moves: [Move] = []
    var outcome = Outcome()
    let desktop: Desktop
    /// Sizes that apps insisted on earlier in this session without declaring them.
    var learned: [WindowID: Limits] = [:]
    /// Where a window was before Workspace last moved it to the other display.
    var homes: [WindowID: Rect] = [:]
    var pair: DisplayPair { desktop.context.pair }

    private func limits(of window: Window) -> Limits {
        var limits = learned[window.id] ?? Limits()
        for side in [\Size.width, \Size.height] {
            limits.least[keyPath: side] = max(limits.least[keyPath: side], window.minimum[keyPath: side])
            limits.most[keyPath: side] = max(limits.most[keyPath: side], limits.least[keyPath: side])
        }
        return limits
    }

    private func allowed(_ size: Size, for window: Window) -> Size {
        let limits = limits(of: window)
        return Size(
            min(max(size.width, limits.least.width), limits.most.width),
            min(max(size.height, limits.least.height), limits.most.height))
    }

    /// A zone in the size that the app allows.
    private func frame(of zone: Zone, for window: Window, in area: Rect) -> Rect {
        let frame = zone.frame(in: area)
        let size = allowed(frame.size, for: window)
        return Rect(max(area.x, min(frame.x, area.maxX - size.width)), frame.y, size.width, size.height)
    }

    func zone(of window: Window, at frame: Rect, in area: Rect) -> Zone? {
        Zone.allCases.first { frame.rounded(into: self.frame(of: $0, for: window, in: area)) }
    }

    mutating func add(
        _ window: Window, to panel: Panel, zone: Zone? = nil,
        relative: RelativeFrame? = nil, from start: Rect? = nil
    ) throws {
        if let reason = window.reason(on: pair) {
            outcome.skip(reason)
            return
        }
        let frame = start ?? window.frame
        guard let source = pair.owner(of: frame) else { throw WorkspaceFailure.ambiguous }
        let limits = limits(of: window)
        let room = pair.room(panel, for: limits.least)
        var target: Rect
        if let relative {
            target = try relative.resolved(in: room, minimum: limits.least)
        } else if zone == nil, source != panel, let home = homes[window.id], pair.owner(of: home) == panel {
            target = try home.fitting(minimum: limits.least, in: room)
        } else if let zone = zone ?? self.zone(of: window, at: frame, in: pair.work(source)) {
            target = self.frame(of: zone, for: window, in: pair.work(panel))
            guard room.contains(target) else { throw WorkspaceFailure.minimumSize }
        } else {
            // A window outside the zones keeps its size as far as it fits.
            let spot = try RelativeFrame(frame, in: pair.work(source)).resolved(in: room, minimum: limits.least)
            target = try Rect(spot.x, spot.y, frame.width, frame.height).fitting(minimum: limits.least, in: room)
        }
        target.width = min(target.width, limits.most.width)
        target.height = min(target.height, limits.most.height)
        // AppKit stops a window one point short of the Dock.
        if !window.frame.near(target) { moves.append(Move(window: window, target: target, panel: panel)) }
    }

    /// Move a window to a spot of the user's own choice.
    mutating func settle(_ window: Window, at place: Rect) throws {
        guard let panel = pair.owner(of: place) else { throw WorkspaceFailure.ambiguous }
        let size = allowed(place.size, for: window)
        let target = Rect(place.x, place.y, size.width, size.height)
        moves.append(Move(window: window, target: target, panel: panel, free: true))
    }

    /// Take a window along as the lower work area changes.
    mutating func follow(_ window: Window, from old: Rect) throws {
        let area = pair.work(.lower)
        let frame = window.frame
        if let zone = zone(of: window, at: frame, in: old) {
            try add(window, to: .lower, zone: zone)
        } else if area.y != old.y, abs(frame.y - old.y) <= 1 || (old.y..<max(old.y, area.y)).contains(frame.y) {
            try settle(window, at: Rect(frame.x, area.y, frame.width, min(frame.height, area.height)))
        }
    }

    mutating func all(swap: Bool) throws {
        outcome.skipped = desktop.skipped
        for w in desktop.windows {
            if let reason = w.reason(on: pair) {
                outcome.skip(reason)
                continue
            }
            guard let owner = pair.owner(of: w.frame) else { throw WorkspaceFailure.ambiguous }
            if !swap && w.frame.overlap(pair.lower.frame) == 0 { continue }
            do { try add(w, to: swap ? owner.opposite : .upper) } catch WorkspaceFailure.minimumSize {
                outcome.skip(.tooLarge)
            }
        }
    }

    mutating func restore(_ history: History) throws {
        guard history.context.epoch == desktop.context.epoch,
            history.context.pair.pairing == pair.pairing
        else { throw WorkspaceFailure.stale }
        for previous in history.moves {
            guard let live = desktop.window(previous.window.id), live.app == previous.window.app else {
                outcome.skip(.missing)
                continue
            }
            if let reason = live.reason(on: pair) {
                outcome.skip(reason)
                continue
            }
            if !live.frame.near(previous.target) {
                outcome.skip(.changed)
                continue
            }
            guard let panel = history.context.pair.owner(of: previous.window.frame) else {
                outcome.skip(.ambiguous)
                continue
            }
            do {
                let original = previous.window.frame
                let before = history.context.pair.work(panel)
                let least = limits(of: live).least
                let goal: Rect
                if pair.work(panel) == before && pair.room(panel, for: original.size).contains(original) {
                    goal = original
                } else {
                    goal = try RelativeFrame(original, in: before)
                        .resolved(in: pair.room(panel, for: least), minimum: least)
                }
                guard goal.width >= live.minimum.width, goal.height >= live.minimum.height
                else { throw WorkspaceFailure.minimumSize }
                if !live.frame.near(goal) { moves.append(Move(window: live, target: goal, panel: panel)) }
            } catch WorkspaceFailure.minimumSize { outcome.skip(.tooLarge) }
        }
    }
}
