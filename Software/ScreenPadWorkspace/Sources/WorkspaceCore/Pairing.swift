import Foundation

/// A local digest of the system display identity plus the monitor's public product codes.
/// Keys and live display handles never enter diagnostics or workflow files.
public struct DisplayIdentity: Equatable, Hashable, Codable {
    public let key: String
    public let vendor, product: UInt32
    public init(key: String, vendor: UInt32, product: UInt32) {
        self.key = key
        self.vendor = vendor
        self.product = product
    }
    fileprivate var isOLED: Bool { vendor == 0x4c83 && product == 0x4143 }
    fileprivate var isScreenPad: Bool { vendor == 0x09e5 && product == 0x085f }

    var usable: Bool {
        (1...128).contains(key.utf8.count) && vendor > 0 && product > 0
            && vendor != .max && product != .max
    }
}

// Only the lower observation carries this transient association. The upper
// display must still match when it is the sole survivor during recovery.
private struct IntegratedRoute: Equatable {
    let active: [Display]
    let online: Set<DisplayIdentity>

    func matches(_ displays: [Display]) -> Bool {
        var current = displays
        for index in current.indices { current[index].integratedRoute = nil }
        return current == active
    }
}

public struct Display: Equatable {
    public var identity: DisplayIdentity
    public var frame, visible: Rect
    public var builtIn, primary, mirrored: Bool
    public var rotation, scale: Double
    fileprivate var integratedRoute: IntegratedRoute?

    public init(
        _ identity: DisplayIdentity, frame: Rect, visible: Rect, builtIn: Bool,
        primary: Bool = false, mirrored: Bool = false, rotation: Double = 0, scale: Double = 1
    ) {
        self.identity = identity
        self.frame = frame
        self.visible = visible
        self.builtIn = builtIn
        self.primary = primary
        self.mirrored = mirrored
        self.rotation = rotation
        self.scale = scale
    }
}

extension Display {
    /// Rebuild the exception from a current inventory. Product codes alone
    /// never qualify the lower screen, even after the user previously paired it.
    package static func checkingRoutes(
        _ active: [Self], online: [DisplayIdentity],
        confirm: (DisplayIdentity, DisplayIdentity) throws -> Bool
    ) throws -> [Self] {
        var current = active
        for index in current.indices { current[index].integratedRoute = nil }
        guard (2...3).contains(online.count), (2...online.count).contains(current.count),
            online.allSatisfy(\.usable), Set(online.map(\.key)).count == online.count,
            Set(current.map(\.identity)).count == current.count,
            current.allSatisfy({ online.contains($0.identity) && !$0.mirrored }),
            current.filter(\.primary).count == 1, current.filter(\.builtIn).count == 1,
            let top = current.first(where: { $0.primary }), top.builtIn, top.rotation == 0,
            top.identity.isOLED, online.filter(\.isOLED).count == 1,
            online.filter(\.isScreenPad).count == 1,
            let index = current.firstIndex(where: { $0.identity.isScreenPad }), current[index].rotation == 0,
            try confirm(top.identity, current[index].identity)
        else { return current }
        let route = IntegratedRoute(active: current, online: Set(online))
        current[index].integratedRoute = route
        return current
    }
}

public struct Pairing: Equatable, Codable {
    public let upper, lower: DisplayIdentity
    private init(upper: DisplayIdentity, lower: DisplayIdentity) {
        self.upper = upper
        self.lower = lower
    }

    /// The caller must show markers on both screens and confirm this same proposal.
    public static func propose(_ displays: [Display]) throws -> Self {
        // An asleep third output is absent from the marker inventory.
        guard displays.count == 2, displays.allSatisfy({ $0.integratedRoute?.online.count != 3 }),
            let top = displays.first(where: { $0.primary }),
            let pad = displays.first(where: { !$0.primary })
        else { throw WorkspaceFailure.unpaired }
        let pairing = Pairing(upper: top.identity, lower: pad.identity)
        _ = try pairing.resolve(displays)
        return pairing
    }

    public func resolve(_ displays: [Display], reserved: Double = 0, edge: BarEdge = .bottom) throws -> DisplayPair {
        guard (2...32).contains(displays.count), displays.filter(\.primary).count == 1,
            displays.allSatisfy({ $0.frame.contains($0.visible) && (0.5...8).contains($0.scale) }),
            reserved.isFinite, reserved >= 0
        else { throw WorkspaceFailure.invalidGeometry }
        guard !displays.contains(where: { $0.mirrored }) else { throw WorkspaceFailure.mirrored }
        guard upper.key != lower.key, upper.usable, lower.usable else { throw WorkspaceFailure.ambiguous }
        func match(_ id: DisplayIdentity) throws -> Display {
            guard let display = displays.first(where: { $0.identity == id }) else { throw WorkspaceFailure.absent }
            guard
                displays.filter({ d in
                    d.identity.key == id.key || (d.identity.vendor == id.vendor && d.identity.product == id.product)
                }).count == 1
            else { throw WorkspaceFailure.ambiguous }
            guard display.rotation == 0 else { throw WorkspaceFailure.unsupported }
            return display
        }
        let top = try match(upper)
        let pad = try match(lower)
        guard top.builtIn, top.integratedRoute == nil else { throw WorkspaceFailure.externalDisplay }
        if !pad.builtIn || pad.integratedRoute != nil {
            guard !pad.builtIn, pad.integratedRoute?.matches(displays) == true
            else { throw WorkspaceFailure.externalDisplay }
        }
        let a = top.frame
        let b = pad.frame
        guard top.primary, !pad.primary, (1.6...2.0).contains(a.width / a.height),
            (3.1...3.9).contains(b.width / b.height), b.y >= a.maxY,
            min(a.maxX, b.maxX) > max(a.x, b.x), edge.trim(pad.visible, by: reserved).width >= 760,
            edge.trim(pad.visible, by: reserved).height >= 160, top.visible.width >= 600, top.visible.height >= 360
        else { throw WorkspaceFailure.unpaired }
        let extras = displays.filter { $0.identity != upper && $0.identity != lower }
        guard extras.allSatisfy({ $0.frame.overlap(a) == 0 && $0.frame.overlap(b) == 0 })
        else { throw WorkspaceFailure.ambiguous }
        return DisplayPair(pairing: self, upper: top, lower: pad, extras: extras, reserved: reserved, edge: edge)
    }
}

/// The ScreenPad border that holds the toolbar.
public enum BarEdge: String, CaseIterable {
    case bottom, top, left, right

    public var vertical: Bool { self == .left || self == .right }

    public func trim(_ rect: Rect, by amount: Double) -> Rect {
        var rect = rect
        if vertical { rect.width -= amount } else { rect.height -= amount }
        if self == .left { rect.x += amount }
        if self == .top { rect.y += amount }
        return rect
    }

    /// The edge a dragged toolbar goes to.
    public static func nearest(to point: Point, in area: Rect) -> Self {
        let distances: [(edge: Self, distance: Double)] = [
            (.bottom, area.maxY - point.y), (.top, point.y - area.y),
            (.left, point.x - area.x), (.right, area.maxX - point.x),
        ]
        return distances.min { $0.distance < $1.distance }!.edge
    }
}

public struct DisplayPair: Equatable {
    public let pairing: Pairing
    public let upper, lower: Display
    public let extras: [Display]
    public let reserved: Double
    public let edge: BarEdge

    public func display(_ panel: Panel) -> Display { panel == .upper ? upper : lower }

    public func work(_ panel: Panel) -> Rect {
        let frame = display(panel).visible
        return panel == .lower ? edge.trim(frame, by: reserved) : frame
    }

    /// Where a window of this size can go. One that does not fit beside the toolbar can reach under it,
    /// with its title bar clear.
    package func room(_ panel: Panel, for size: Size) -> Rect {
        let work = work(panel)
        if size.width <= work.width, size.height <= work.height { return work }
        let free = display(panel).visible
        return Rect(work.x, work.y, free.maxX - work.x, free.maxY - work.y)
    }

    /// The room of the toolbar, one point short of the work area. macOS keeps that gap between windows that touch.
    package var band: Rect? {
        guard reserved > 1 else { return nil }
        let (area, depth) = (lower.visible, reserved - 1)
        switch edge {
        case .bottom: return Rect(area.x, area.maxY - depth, area.width, depth)
        case .top: return Rect(area.x, area.y, area.width, depth)
        case .left: return Rect(area.x, area.y, depth, area.height)
        case .right: return Rect(area.maxX - depth, area.y, depth, area.height)
        }
    }

    /// Where a window belongs that AppKit zoomed over the toolbar, or whose title bar lies under a toolbar at the top.
    func clear(_ frame: Rect) -> Rect {
        let area = work(.lower)
        guard reserved > 0, owner(of: frame) == .lower else { return frame }
        if frame.near(lower.visible) { return area }
        guard edge == .top, frame.y < area.y - 1 else { return frame }
        return Rect(frame.x, area.y, frame.width, min(frame.height, area.height))
    }

    /// Only the area that the menu bar, the Dock and the toolbar leave free may differ.
    public func sameDisplays(as other: Self) -> Bool {
        func fixed(_ display: Display) -> Display {
            var display = display
            display.visible = display.frame
            display.integratedRoute = nil
            return display
        }
        return pairing == other.pairing && fixed(upper) == fixed(other.upper) && fixed(lower) == fixed(other.lower)
            && lower.integratedRoute?.online == other.lower.integratedRoute?.online
            && extras.map(fixed) == other.extras.map(fixed)
    }

    public func owner(of window: Rect) -> Panel? {
        let a = upper.frame.overlap(window)
        let b = lower.frame.overlap(window)
        guard a != b, max(a, b) > 0,
            extras.allSatisfy({ $0.frame.overlap(window) == 0 })
        else { return nil }
        return a > b ? .upper : .lower
    }

    /// AppKit refuses a window on the ScreenPad more height than the Dock leaves free, even the height it had before.
    /// Come as close as that allows, with the title bar clear of the toolbar.
    func attainable(_ frame: Rect) -> Rect {
        guard owner(of: frame) == .lower, frame.height > lower.visible.height else { return frame }
        return Rect(frame.x, work(.lower).y, frame.width, lower.visible.height)
    }
}

/// Bind confirmation to the inventory that was actually shown, including geometry and scale.
public struct PairingProposal {
    public let inventory: [Display]
    private let candidate: Pairing

    public init(_ inventory: [Display]) throws {
        candidate = try .propose(inventory)
        self.inventory = inventory
    }

    public func confirm(markers: Set<Panel>, current: [Display]) throws -> Pairing {
        guard markers == Set(Panel.allCases) else { throw WorkspaceFailure.denied }
        guard current == inventory, try Pairing.propose(current) == candidate else { throw WorkspaceFailure.stale }
        return candidate
    }
}

/// NSScreen lists the active desktop. Look for a duplicate internal identity among
/// all online outputs too, including displays asleep during pairing or reconnect.
package func checkOnlineDisplays(active: [Display], online: [DisplayIdentity]) throws {
    guard !active.isEmpty, active.count <= 32, (active.count...32).contains(online.count) else {
        throw WorkspaceFailure.unsafeInventory
    }
    for route in active.compactMap(\.integratedRoute) {
        guard route.matches(active), online.count == route.online.count, Set(online) == route.online
        else { throw WorkspaceFailure.unsafeInventory }
    }
    for display in active where display.builtIn || display.integratedRoute != nil {
        let id = display.identity
        guard id.usable, online.contains(id) else { throw WorkspaceFailure.absent }
        guard online.filter({ $0.key == id.key || ($0.vendor == id.vendor && $0.product == id.product) }).count == 1
        else { throw WorkspaceFailure.ambiguous }
    }
}
