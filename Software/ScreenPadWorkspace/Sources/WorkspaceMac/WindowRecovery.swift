import AppKit
import ApplicationServices
import WorkspaceBridge
import WorkspaceCore

/// A local, one-window exception to the normal two-display placement path.
/// No callback, shortcut, or display notification can confirm a check.
@MainActor
final class WindowRecovery {
    final class Check {
        fileprivate let probe: RecoveryProbe
        fileprivate let destination: Rect
        fileprivate let checkedAt: UInt64
        fileprivate let deadline: UInt64

        fileprivate init(_ probe: RecoveryProbe, destination: Rect, now: UInt64) {
            self.probe = probe
            self.destination = destination
            checkedAt = now
            deadline = InteractionBudget(now: now, milliseconds: 15_000).end
        }
    }

    private var paired: PairedScreens?
    private var display: DetachedScreen?
    private var revision: UInt64 = 0
    private var expiry: DispatchWorkItem?
    private(set) var checked: Check?
    private(set) var stop: RescueStop = .noHistory
    var prepared: Bool { paired != nil }
    var detached: Bool { display != nil }
    var requiresStageConfirmation: Bool { display?.confirmStageManagerOff == true }

    func cancel() {
        revision &+= 1
        checked = nil
        expiry?.cancel()
        expiry = nil
    }

    func reset(_ reason: RescueStop = .noHistory) {
        cancel()
        display = nil
        paired = nil
        stop = reason
    }

    /// Record only display evidence while the ordinary resolved pair is live.
    /// Reopening the menu on a single screen cannot restart either time limit.
    func observe(_ port: MacWindowPort, paired live: Bool) {
        guard port.consoleActive, let binding = port.binding else { return reset() }
        if live {
            reset()
            do {
                paired = try PairedScreens(Screens.recovery(), binding: binding, epoch: port.epoch, now: AX.now)
            } catch {
                reset(error as? RescueStop ?? .changedDisplays)
            }
        } else if let display {
            do {
                try verify(display, port: port)
                if let checked, AX.now >= checked.deadline || AX.now < checked.checkedAt { cancel() }
            } catch {
                // verify retires contradictory evidence even during a setter.
                cancel()
            }
        } else if paired != nil {
            // A loss first discovered by a menu read missed the transition.
            reset(.changedDisplays)
        }
    }

    /// Called immediately after retiring the old port epoch. Do not infer a
    /// disappearance from a failed ordinary pairing check.
    func screenChanged(_ port: MacWindowPort) {
        let previous = paired
        reset()
        guard let previous, port.consoleActive, let binding = port.binding else { return }
        do {
            display = try previous.removingLower(
                Screens.recovery(), binding: binding, epoch: port.epoch, now: AX.now)
        } catch {
            reset(error as? RescueStop ?? .changedDisplays)
        }
    }

    private func verify(_ loss: DetachedScreen, port: MacWindowPort) throws {
        guard display === loss else { throw WorkspaceFailure.stale }
        do {
            guard port.consoleActive else { throw WorkspaceFailure.denied }
            guard let snapshot = try? Screens.recovery() else { throw RescueStop.changedDisplays }
            try loss.validate(snapshot, binding: port.binding, epoch: port.epoch, now: AX.now)
        } catch RescueStop.settling {
            throw RescueStop.settling
        } catch {
            if display === loss { reset(error as? RescueStop ?? .changedDisplays) }
            throw error
        }
    }

    private func inSession<T>(
        owner: NSRunningApplication, port: MacWindowPort, workspace: Workspace,
        deadline: UInt64 = .max, operation: @MainActor (DetachedScreen, AX, @MainActor () throws -> Void) throws -> T
    ) throws -> T {
        guard let loss = display else { throw stop }
        let serial = revision
        let started = AX.now
        return try workspace.whileDetached(loss) {
            try port.bounded(1_500) {
                let ax = AX(milliseconds: 1_500, until: min(deadline, port.operationDeadline), patience: .max)
                @MainActor func validate() throws {
                    try self.verify(loss, port: port)
                    try RecoveryProbe.requireFront(owner)
                    try ax.check()
                    guard self.revision == serial, AX.now >= started else { throw WorkspaceFailure.stale }
                }
                try validate()
                let value = try operation(loss, ax, validate)
                try validate()
                return value
            }
        }
    }

    func preflight(owner: NSRunningApplication, port: MacWindowPort, workspace: Workspace) throws {
        cancel()
        let check = try inSession(owner: owner, port: port, workspace: workspace) { loss, ax, validate in
            let original = try RecoveryProbe.read(owner, ax: ax)
            let destination = try loss.destination(for: original.frame)
            try validate()
            let fresh = try RecoveryProbe.read(owner, ax: ax)
            try fresh.matches(original, at: original.frame)
            return Check(fresh, destination: destination, now: AX.now)
        }
        checked = check
        let work = DispatchWorkItem { [weak self, weak check] in
            guard let self, let check, self.checked === check else { return }
            self.cancel()
        }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    func confirm(_ check: Check, owner: NSRunningApplication, port: MacWindowPort, workspace: Workspace) throws {
        guard checked === check else { throw RescueStop.expired }
        cancel()  // Consume before any reentrant AX work.
        guard owner == check.probe.app else { throw WorkspaceFailure.focusChanged }
        guard AX.now >= check.checkedAt, AX.now < check.deadline else { throw RescueStop.expired }
        var attempted = false
        do {
            try inSession(owner: owner, port: port, workspace: workspace, deadline: check.deadline) {
                loss, ax, validate in
                let fresh = try RecoveryProbe.read(owner, ax: ax)
                try fresh.matches(check.probe, at: check.probe.frame)
                guard try loss.destination(for: fresh.frame) == check.destination else {
                    throw RescueStop.changedDisplays
                }
                var point = check.destination.native.origin
                guard let value = AXValueCreate(.cgPoint, &point) else { throw WorkspaceFailure.invalidGeometry }
                try validate()
                let final = try RecoveryProbe.read(owner, ax: ax)
                try final.matches(fresh, at: fresh.frame)
                try ax.call(final.window, failure: .resistant) {
                    try final.verifyFront(ax: ax)
                    try validate()
                    guard AX.now >= check.checkedAt else { throw RescueStop.expired }
                    attempted = true
                    return AXUIElementSetAttributeValue(final.window, "AXPosition" as CFString, value)
                }
                try validate()
                let observed = try RecoveryProbe.read(owner, ax: ax)
                try observed.matches(fresh, at: check.destination)
                try observed.verifyFront(ax: ax)
            }
        } catch {
            // Even a timeout can follow a successful setter. Never retry or
            // roll the window back onto a screen that is no longer present.
            if attempted {
                reset(.uncertainResult)
                throw RescueStop.uncertainResult
            }
            throw error
        }
    }
}
