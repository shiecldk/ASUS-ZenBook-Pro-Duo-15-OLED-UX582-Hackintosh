import Foundation

public struct Slot: Codable, Equatable {
    public let app: String
    public let panel: Panel
    public let zone: Zone?
    public let position: RelativeFrame?

    public init(_ app: String, _ panel: Panel, _ zone: Zone) {
        self.app = app
        self.panel = panel
        self.zone = zone
        position = nil
    }

    public init(_ app: String, _ panel: Panel, position: RelativeFrame) {
        self.app = app
        self.panel = panel
        self.position = position
        zone = nil
    }

    static func validBundle(_ app: String) -> Bool {
        let parts = app.split(separator: ".", omittingEmptySubsequences: false)
        return (3...180).contains(app.utf8.count) && parts.count > 1
            && parts.allSatisfy { part in
                !part.isEmpty
                    && part.utf8.allSatisfy {
                        $0 == 45 || (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    }
            }
    }

    var valid: Bool {
        Self.validBundle(app) && (zone == nil) != (position == nil) && (position?.valid ?? true)
    }
}

public struct TaskGroup: Codable, Equatable {
    public let name: String
    public let slots: [Slot]
    public init(name: String, slots: [Slot]) {
        self.name = name
        self.slots = slots
    }

    public func validate() throws {
        guard (1...60).contains(name.utf8.count), name == name.trimmingCharacters(in: .whitespacesAndNewlines),
            name.rangeOfCharacter(from: .controlCharacters) == nil, (1...8).contains(slots.count),
            Set(slots.map { $0.app.lowercased() }).count == slots.count,
            slots.allSatisfy(\.valid)
        else { throw WorkspaceFailure.invalidGroup }
    }

    /// A group follows applications across launches. Session layouts separately track every window.
    public static func capture(_ desktop: Desktop, name: String) throws -> Self {
        var seen = Set<String>()
        var slots: [Slot] = []
        let pair = desktop.context.pair
        for w in desktop.eligible where Slot.validBundle(w.app) && seen.insert(w.app.lowercased()).inserted {
            guard let panel = pair.owner(of: w.frame) else { continue }
            let frame = try RelativeFrame(w.frame, in: pair.work(panel))
            slots.append(Slot(w.app, panel, position: frame))
        }
        let group = TaskGroup(name: name, slots: slots)
        try group.validate()
        return group
    }

    public static let presets: [Self] = [
        TaskGroup(
            name: "Development",
            slots: [
                Slot("com.apple.dt.Xcode", .upper, .full),
                Slot("com.apple.Terminal", .lower, .leftHalf),
                Slot("com.apple.Safari", .lower, .rightHalf),
            ]),
        TaskGroup(
            name: "ML monitoring",
            slots: [
                Slot("com.apple.dt.Xcode", .upper, .full),
                Slot("com.apple.Terminal", .lower, .leftThird),
                Slot("com.apple.ActivityMonitor", .lower, .centerThird),
                Slot("com.apple.finder", .lower, .rightThird),
            ]),
        TaskGroup(
            name: "Creative review",
            slots: [
                Slot("com.apple.Preview", .upper, .full),
                Slot("com.apple.finder", .lower, .leftHalf),
                Slot("com.apple.Notes", .lower, .rightHalf),
            ]),
    ]
}

public struct GroupWait {
    public let group: TaskGroup
    public internal(set) var context: Context
    public let deadline: UInt64
    public let focus: WindowID?

    init(_ group: TaskGroup, desktop: Desktop, now: UInt64, limit: GroupLaunch.Limit) throws {
        try group.validate()
        self.group = group
        context = desktop.context
        deadline = now.addingClamped(limit.rawValue * 1_000)
        focus = desktop.focus
    }
}
