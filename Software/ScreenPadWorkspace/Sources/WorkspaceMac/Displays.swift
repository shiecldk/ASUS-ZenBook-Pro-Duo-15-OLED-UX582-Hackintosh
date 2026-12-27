import AppKit
import CoreGraphics
import CryptoKit
import PanelRegistry
import WorkspaceBridge
import WorkspaceCore

extension Rect {
    init(_ r: CGRect) { self.init(r.origin.x, r.origin.y, r.width, r.height) }
    var native: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

@MainActor
enum Screens {
    static func inventory() throws -> [Display] {
        try snapshot(forRecovery: false).active
    }

    static func recovery() throws -> RescueScreens {
        let current = try snapshot(forRecovery: true)
        return RescueScreens(
            active: current.active, online: current.online,
            systemMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            separateSpaces: NSScreen.screensHaveSeparateSpaces)
    }

    // Keep the display IDs and geometry from before the route check.
    // A new ID can refer to a panel with the same persistent identity.
    private struct Observation: Equatable {
        let active: [Display]
        let identities: [CGDirectDisplayID: DisplayIdentity]
    }

    private static func snapshot(forRecovery: Bool) throws -> (active: [Display], online: [DisplayIdentity]) {
        let first = try read(forRecovery: forRecovery)
        let online = Array(first.identities.values)
        let active = try Display.checkingRoutes(first.active, online: online) { top, pad in
            guard let upper = first.identities.first(where: { $0.value == top })?.key,
                let lower = first.identities.first(where: { $0.value == pad })?.key
            else { return false }
            if let extra = first.identities.first(where: { $0.key != upper && $0.key != lower }) {
                let active = first.active.contains { $0.identity == extra.value }
                guard SPHasIntegratedPairWithExternal(upper, lower, extra.key, active) else { return false }
            } else {
                guard SPHasIntegratedPair(upper, lower) else { return false }
            }
            // Retain no registry handles. Repeat the display discovery across
            // the provider read, including the CoreGraphics geometry check.
            let after = try read(forRecovery: true)
            guard first == after else { throw WorkspaceFailure.stale }
            return true
        }
        try checkOnlineDisplays(active: active, online: online)
        return (active, online)
    }

    private static func read(forRecovery: Bool) throws -> Observation {
        let screens = NSScreen.screens
        guard let primary = screens.first, !screens.isEmpty, screens.count <= 32 else {
            throw WorkspaceFailure.absent
        }
        let top = primary.frame.maxY
        var ids = [CGDirectDisplayID](repeating: 0, count: 33)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(33, &ids, &count) == .success, (1...32).contains(count) else {
            throw WorkspaceFailure.unsafeInventory
        }
        var identities: [CGDirectDisplayID: DisplayIdentity] = [:]
        for id in ids.prefix(Int(count)) {
            guard id != 0, id != .max, identities[id] == nil else { throw WorkspaceFailure.ambiguous }
            guard CGDisplayIsInMirrorSet(id) == 0 else { throw WorkspaceFailure.mirrored }
            var bytes = [UInt8](repeating: 0, count: 16)
            let read = bytes.withUnsafeMutableBufferPointer { SPDisplayBytes(id, $0.baseAddress, UInt32($0.count)) }
            guard read, bytes.contains(where: { $0 != 0 })
            else { throw WorkspaceFailure.absent }
            let key = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
            identities[id] = DisplayIdentity(
                key: key, vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id))
        }
        let active = try screens.map { screen -> Display in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { throw WorkspaceFailure.unknown }
            guard CFGetTypeID(number) == CFNumberGetTypeID(), let id = UInt32(exactly: number.doubleValue)
            else { throw WorkspaceFailure.unknown }
            guard let identity = identities[id], CGDisplayIsActive(id) == 1 else { throw WorkspaceFailure.absent }
            let builtIn = CGDisplayIsBuiltin(id)
            guard builtIn == 0 || builtIn == 1 else { throw WorkspaceFailure.unsafeInventory }
            let frame = Rect(screen.frame).flipped(primaryTop: top)
            // A display can fall asleep between active-list enumeration and
            // use. Its framebuffer can remain in global desktop coordinates.
            guard CGDisplayIsAsleep(id) == 0 else { throw WorkspaceFailure.absent }
            if forRecovery && Rect(CGDisplayBounds(id)) != frame { throw RescueStop.changedDisplays }
            return Display(
                identity, frame: frame,
                visible: Rect(screen.visibleFrame).flipped(primaryTop: top),
                builtIn: builtIn == 1,
                primary: screen === primary && id == CGMainDisplayID(),
                mirrored: CGDisplayIsInMirrorSet(id) != 0, rotation: CGDisplayRotation(id),
                scale: screen.backingScaleFactor)
        }
        return Observation(active: active, identities: identities)
    }

    static func appKit(_ rect: Rect) -> CGRect {
        rect.flipped(primaryTop: Double(NSScreen.screens.first?.frame.maxY ?? 0)).native
    }
}

enum RailMode: String, CaseIterable {
    case expanded, compact, hidden

    /// How deep the thin strip is, in points. The Touch Bar has the same 30.
    static let strip = 30.0

    func reserve(_ edge: BarEdge) -> Double {
        switch self {
        case .expanded: return edge.vertical ? 216 : 88
        case .compact: return Self.strip
        case .hidden: return 0
        }
    }

    /// The strip takes the whole edge. The full bar floats beside it.
    @MainActor
    func frame(on pair: DisplayPair, at edge: BarEdge) -> CGRect {
        let gap = self == .compact ? 0.0 : 6
        let room = edge.vertical ? pair.lower.visible.height : pair.lower.visible.width
        return Self.place(
            depth: reserve(edge) - 2 * gap, length: self == .compact ? room : min(room - 16, 1_560),
            gap: gap, on: pair, at: edge)
    }

    /// What stays of a bar that hides itself. A finger needs about 4 mm.
    @MainActor
    static func tab(on pair: DisplayPair, at edge: BarEdge) -> CGRect {
        place(depth: 24, length: 160, gap: 0, on: pair, at: edge)
    }

    @MainActor
    private static func place(
        depth: Double, length: Double, gap: Double, on pair: DisplayPair, at edge: BarEdge
    ) -> CGRect {
        let visible = Screens.appKit(pair.lower.visible)
        let size = edge.vertical ? CGSize(width: depth, height: length) : CGSize(width: length, height: depth)
        // AppKit rounds the frame of a window as well.
        var origin = CGPoint(
            x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded())
        switch edge {
        case .bottom: origin.y = visible.minY + gap
        case .top: origin.y = visible.maxY - gap - depth
        case .left: origin.x = visible.minX + gap
        case .right: origin.x = visible.maxX - gap - depth
        }
        return CGRect(origin: origin, size: size)
    }
}
