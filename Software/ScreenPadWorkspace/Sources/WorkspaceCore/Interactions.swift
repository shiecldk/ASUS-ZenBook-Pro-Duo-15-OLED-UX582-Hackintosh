import Foundation

/// A place to drop a dragged window. Without a zone the window goes to the panel as Send would take it there.
public struct DropTarget: Equatable {
    public let frame: Rect
    public let panel: Panel
    public let zone: Zone?
    public init(_ frame: Rect, panel: Panel, zone: Zone?) {
        self.frame = frame
        self.panel = panel
        self.zone = zone
    }

    /// The zones of a panel, and last the way to the other one.
    public static func ribbon(in visible: Rect, on panel: Panel) -> [Self] {
        let zones: [Zone?] = [
            .leftHalf, .leftTwoThirds, .leftThird, .centerThird, .rightThird, .rightTwoThirds, .rightHalf, .full, nil,
        ]
        let width = min(1_080, visible.width - 24)
        guard width >= 540, visible.height >= 90 else { return [] }
        let step = width / Double(zones.count)
        return zones.enumerated().map { index, zone in
            let x = visible.x + (visible.width - width) / 2 + Double(index) * step
            return DropTarget(
                Rect(x + 3, visible.y + 16, step - 6, 64), panel: zone == nil ? panel.opposite : panel, zone: zone)
        }
    }
}

/// A window under the pressed button. macOS holds a dragged window at an edge until the pointer is 32 points ahead, then
/// lets it pass. A quick one passes without a stop.
package struct WindowPress {
    package let frame: Rect
    package let start: Point
    /// Where a toolbar at the top ends.
    private let line: Double?
    /// The pointer as the window began to move, in each direction.
    private var base: Point
    /// The pointer as the window reached the toolbar, and when it was 8 points ahead.
    private var reached: Double?
    private var ahead: UInt64?
    private var held = false
    /// The user pushed the window under the toolbar.
    package private(set) var pushed = false

    package init(_ frame: Rect, at point: Point, on pair: DisplayPair?) {
        self.frame = frame
        start = point
        base = point
        line = pair.flatMap { $0.edge == .top && $0.reserved > 0 ? $0.work(.lower).y : nil }
    }

    /// Whether the window moves along with the pointer, wherever its app takes hold of it. The pointer runs ahead in a
    /// quick drag, and a window can stick to an edge in one direction.
    package mutating func follow(_ live: Rect, at point: Point, now: UInt64) -> Bool {
        if live.x == frame.x { base.x = point.x }
        if live.y == frame.y { base.y = point.y }
        func along(_ window: Double, _ pointer: Double) -> Bool {
            abs(pointer) >= 20 && abs(window - pointer) <= max(10, abs(pointer) / 4)
        }
        lean(live, at: point, now: now)
        return live.size == frame.size
            && (along(live.x - frame.x, point.x - base.x) || along(live.y - frame.y, point.y - base.y))
    }

    /// Only a window that was held at the toolbar and pushed on goes underneath on purpose.
    private mutating func lean(_ live: Rect, at point: Point, now: UInt64) {
        guard let line else { return }
        if abs(live.y - line) <= 1 {
            let from = reached ?? point.y
            reached = from
            if from - point.y >= 8 {
                let since = ahead ?? now
                ahead = since
                held = held || now >= since + 30
            }
        } else if live.y > line || live.y + live.height / 2 < line {
            // Out again, on either side.
            (reached, ahead, held) = (nil, nil, false)
        }
        pushed = held && live.y < line - 1
    }
}

public struct TitleDrag {
    /// Seconds from the press.
    public static let longest = 10.0
    public let window: Window
    public let context: Context
    public let start: Point
    /// The size to give back to a window that leaves the place Workspace gave it.
    let own: Size?
    let origin: Panel
    let time: UInt64

    public init?(_ window: Window, in context: Context, at point: Point, time: UInt64, own: Size? = nil) {
        guard window.reason(on: context.pair) == nil, window.frame.contains(point),
            let origin = Panel.allCases.first(where: { context.pair.display($0).visible.contains(point) })
        else { return nil }
        self.window = window
        self.context = context
        start = point
        self.own = own
        self.time = time
        self.origin = origin
    }

    /// The pointer decides. The window itself can stick to an edge or get another size as it is released.
    /// Without targets the drag offers neither zones nor a flick.
    public func finish(
        _ live: Window, context current: Context, at point: Point, time end: UInt64, targets: [DropTarget]?
    ) -> LocalAction? {
        guard live.id == window.id, live.app == window.app, current == context,
            end >= time, end - time <= UInt64(Self.longest * 1_000), live.reason(on: current.pair) == nil
        else { return nil }
        if let destination = targets?.first(where: { $0.frame.contains(point) }) {
            return .place(window.id, on: destination.panel, zone: destination.zone, in: context, from: window.frame)
        }
        if targets != nil, flicks(to: point, in: end - time) {
            return .place(window.id, on: origin.opposite, zone: nil, in: context, from: window.frame)
        }
        if let own = ownFrame(live.frame, at: point), let panel = context.pair.owner(of: own),
            let place = try? own.fitting(minimum: Size(1, 1), in: context.pair.work(panel))
        {
            return .drop(window.id, at: place, in: context, from: window.frame)
        }
        // It may have got its size back on the way. Undo returns it to its old place all the same.
        return own == nil || live.frame.size == window.frame.size
            ? nil : .drop(window.id, at: live.frame, in: context, from: window.frame)
    }

    /// A straddling window can have its title on the opposite panel
    /// from most of its frame. Follow the title through the gesture.
    private func flicks(to point: Point, in time: UInt64) -> Bool {
        let dy = point.y - start.y
        let dx = point.x - start.x
        return Panel.allCases.contains { context.pair.display($0).visible.contains(point) }
            && time > 0 && time <= 280 && abs(dy) >= 90 && abs(dy) >= 2 * abs(dx)
            && abs(dy) / Double(time) >= 0.75 && (dy > 0) == (origin == .upper)
    }

    /// The window in its own size as far as its display has room, with the pointer still on its title bar.
    /// Nil if it has that size.
    package func ownFrame(_ frame: Rect, at point: Point) -> Rect? {
        guard let own, let panel = context.pair.owner(of: frame) else { return nil }
        let room = context.pair.work(panel)
        // An app can round what the display has room for down to whole lines.
        func has(_ side: KeyPath<Size, Double>) -> Bool {
            let (size, own, room) = (frame.size[keyPath: side], own[keyPath: side], room.size[keyPath: side])
            return own > room ? (room - 48...room + 1).contains(size) : abs(size - own) <= 1
        }
        guard !has(\.width) || !has(\.height) else { return nil }
        let (width, height) = (min(own.width, room.width), min(own.height, room.height))
        let grip = point.x - frame.x
        // Past the new end of the title bar, the pointer keeps its share of it.
        let x = grip < width - 40 ? frame.x : (point.x - grip * width / frame.width).rounded()
        return Rect(x, frame.y, width, height)
    }
}

/// The lower viewport follows the last visible line on the upper screen. Both text views
/// lay out the same local document at the same width. Each scroll event has one source.
public struct ReaderFlow: Equatable {
    public let upper, lower: Double

    public init?(
        document: Double, upperHeight: Double, lowerHeight: Double,
        source: Panel, offset: Double
    ) {
        guard document.isFinite, document >= 0, upperHeight.isFinite, upperHeight > 0,
            lowerHeight.isFinite, lowerHeight > 0, offset.isFinite
        else { return nil }
        let anchor = source == .upper ? offset : offset - upperHeight
        upper = min(max(0, anchor), max(0, document - upperHeight - lowerHeight))
        lower = min(upper + upperHeight, max(0, document - lowerHeight))
    }
}

public enum QuickCommand: String, CaseIterable, Codable {
    case undo, redo, zoomIn, zoomOut, actualSize, nextPage, previousPage, rotateLeft, rotateRight

    public var route: [String] {
        switch self {
        case .undo: return ["Edit", "Undo"]
        case .redo: return ["Edit", "Redo"]
        case .zoomIn: return ["View", "Zoom In"]
        case .zoomOut: return ["View", "Zoom Out"]
        case .actualSize: return ["View", "Actual Size"]
        case .nextPage: return ["Go", "Next Page"]
        case .previousPage: return ["Go", "Previous Page"]
        case .rotateLeft: return ["Tools", "Rotate Left"]
        case .rotateRight: return ["Tools", "Rotate Right"]
        }
    }

    /// Apps name Undo and Redo after the last action, as in "Undo Typing".
    public func accepts(_ title: String?) -> Bool {
        title == route[1] || (self == .undo || self == .redo) && title?.hasPrefix(route[1] + " ") == true
    }
}

public enum Dial: String, CaseIterable, Codable {
    case zoom, pages, rotation
    public func step(forward: Bool) -> QuickCommand {
        switch self {
        case .zoom: return forward ? .zoomIn : .zoomOut
        case .pages: return forward ? .nextPage : .previousPage
        case .rotation: return forward ? .rotateRight : .rotateLeft
        }
    }
}

public struct QuickProfile: Equatable, Codable {
    public var first, second: QuickCommand
    public var dial: Dial

    public init(first: QuickCommand = .undo, second: QuickCommand = .redo, dial: Dial = .zoom) {
        self.first = first
        self.second = second
        self.dial = dial
    }
}

public struct CommandTarget: Equatable {
    public let id: WindowID
    public let app: String
    public let context: Context
    public init(window: Window, context: Context) {
        id = window.id
        app = window.app
        self.context = context
    }

    public func check(focus: WindowID?, window: Window, in current: Context, secure: Bool?) throws {
        guard secure == false else { throw WorkspaceFailure.secureInput }
        guard current == context, window.reason(on: context.pair) == nil else { throw WorkspaceFailure.stale }
        guard focus == id, window.id == id, window.app == app, Slot.validBundle(app)
        else { throw WorkspaceFailure.focusChanged }
    }
}

/// Geometry can rule out a continuous spanning window. Only an app-specific physical
/// trial can establish that the app will actually accept and retain the resulting frame.
public enum SpanAssessment: Equatable {
    case excluded(Skip)
    case separateSpaces
    case reservedSeam
    case tooSmall
    case manualTrialOnly

    public init(window: Window, on pair: DisplayPair, separateSpaces: Bool) {
        if let reason = window.reason(on: pair) {
            self = .excluded(reason)
            return
        }
        guard !separateSpaces else {
            self = .separateSpaces
            return
        }
        let upper = pair.work(.upper)
        let lower = pair.work(.lower)
        guard upper.maxY == lower.y else {
            self = .reservedSeam
            return
        }
        let width = min(upper.maxX, lower.maxX) - max(upper.x, lower.x)
        guard width >= window.minimum.width, upper.height + lower.height >= window.minimum.height
        else {
            self = .tooSmall
            return
        }
        self = .manualTrialOnly
    }
}
