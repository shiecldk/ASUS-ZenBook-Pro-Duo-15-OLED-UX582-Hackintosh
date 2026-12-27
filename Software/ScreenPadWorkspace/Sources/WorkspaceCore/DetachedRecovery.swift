/// These value types never contain a live display handle, window handle or app name.
/// They have no persisted representation.
package enum RescueStop: Error, Equatable {
    case noHistory, unsupportedDesktop, changedDisplays, settling, expired
    case reachable, outsideLower, tooLarge, uncertainWindow, protectedWindow, uncertainResult
}

package struct RescueScreens: Equatable {
    package let active: [Display]
    package let online: [DisplayIdentity]
    package let systemMajor: Int
    package let separateSpaces: Bool

    package init(active: [Display], online: [DisplayIdentity], systemMajor: Int, separateSpaces: Bool) {
        self.active = active
        self.online = online
        self.systemMajor = systemMajor
        self.separateSpaces = separateSpaces
    }

    fileprivate func requireOnly(_ count: Int) throws {
        // No public per-window Stage Manager membership check. On Ventura we
        // also require explicit local confirmation that Stage Manager is off.
        guard systemMajor == 12 || (systemMajor == 13 && !separateSpaces) else {
            throw RescueStop.unsupportedDesktop
        }
        guard active.count == count, online.count == count,
            Set(active.map(\.identity)) == Set(online), Set(online).count == count
        else { throw RescueStop.changedDisplays }
        try checkOnlineDisplays(active: active, online: online)
    }
}

/// Evidence that the saved, user-confirmed pair was actually present in this session.
/// A preference alone or an observation made after removal cannot construct this proof.
package struct PairedScreens {
    private let pair: DisplayPair
    private let observed: UInt64
    private let epoch: UInt64
    private let major: Int
    private let separate: Bool

    package init(_ screens: RescueScreens, binding: Pairing, epoch: UInt64, now: UInt64) throws {
        try screens.requireOnly(2)
        let pair = try binding.resolve(screens.active)
        guard epoch > 0, epoch < UInt64(Int64.max), now > 0, pair.upper.frame.x == 0, pair.upper.frame.y == 0
        else { throw RescueStop.changedDisplays }
        self.pair = pair
        self.epoch = epoch
        observed = now
        major = screens.systemMajor
        separate = screens.separateSpaces
    }

    /// Consume only on the immediately following display change, never on a
    /// Space or session change. The Dock may have moved to the remaining screen.
    package func removingLower(_ current: RescueScreens, binding: Pairing, epoch: UInt64, now: UInt64) throws
        -> DetachedScreen
    {
        try current.requireOnly(1)
        guard now >= observed, now - observed < 600_000 else { throw RescueStop.expired }
        guard epoch == self.epoch + 1, binding == pair.pairing,
            current.systemMajor == major, current.separateSpaces == separate, let upper = current.active.first
        else { throw RescueStop.changedDisplays }
        var expected = pair.upper
        expected.visible = upper.visible
        guard upper == expected, upper.frame.contains(upper.visible),
            upper.visible.width >= 600, upper.visible.height >= 360
        else { throw RescueStop.changedDisplays }
        return DetachedScreen(
            screens: current, upper: upper, lower: pair.lower.frame, binding: binding, epoch: epoch, lostAt: now)
    }
}

/// A one-display transition, never a synthetic pair. Compare by instance to
/// prevent an old check from crossing even a geometrically identical reconnect.
package final class DetachedScreen {
    private let screens: RescueScreens
    private let upper: Display
    private let lower: Rect
    private let binding: Pairing
    private let lostAt: UInt64
    package let epoch: UInt64

    fileprivate init(
        screens: RescueScreens, upper: Display, lower: Rect, binding: Pairing, epoch: UInt64, lostAt: UInt64
    ) {
        self.screens = screens
        self.upper = upper
        self.lower = lower
        self.binding = binding
        self.epoch = epoch
        self.lostAt = lostAt
    }

    package var confirmStageManagerOff: Bool { screens.systemMajor == 13 }

    package func validate(_ current: RescueScreens, binding: Pairing?, epoch: UInt64, now: UInt64) throws {
        guard current == screens, binding == self.binding, epoch == self.epoch else {
            throw RescueStop.changedDisplays
        }
        guard now >= lostAt, now - lostAt < 120_000 else { throw RescueStop.expired }
        guard now - lostAt >= 750 else { throw RescueStop.settling }
    }

    /// Deliberately leave partial intersections and windows under the Dock
    /// alone. Move only within the old lower footprint, with one position write.
    package func destination(for frame: Rect) throws -> Rect {
        guard frame.valid, frame.width >= 80, frame.height >= 48 else { throw RescueStop.uncertainWindow }
        guard frame.overlap(upper.frame) == 0 else { throw RescueStop.reachable }
        guard lower.contains(frame) else { throw RescueStop.outsideLower }
        let work = upper.visible
        guard frame.width <= work.width, frame.height <= work.height else { throw RescueStop.tooLarge }
        let target = Rect(
            (work.x + (work.width - frame.width) / 2).rounded(),
            (work.y + (work.height - frame.height) / 2).rounded(),
            frame.width, frame.height)
        guard work.contains(target) else { throw RescueStop.tooLarge }
        return target
    }
}

extension Workspace {
    /// Share the existing serial gate with normal placement.
    /// The local recovery has no Undo to a missing screen.
    package func whileDetached<T>(_ loss: DetachedScreen, _ work: () throws -> T) throws -> T {
        guard !working else { throw WorkspaceFailure.busy }
        guard generation == loss.epoch else { throw WorkspaceFailure.stale }
        working = true
        defer { working = false }
        return try work()
    }
}
