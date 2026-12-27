import Foundation

/// Describes the most recent reversal without retaining application or window identifiers.
/// A recovered frame is counted only after the final batch inspection.
public struct RecoveryEvidence: Equatable {
    public let cause: WorkspaceFailure
    public let attempted: Int
    public let verified: Int
    public let failure: WorkspaceFailure?
}

/// Package adapters share the transaction deadline and compare the exact pre-write observation.
/// Third-party WorkspacePort implementations can keep the original protocol.
package protocol GuardedWorkspacePort: WorkspacePort {
    var operationDeadline: UInt64 { get set }
    /// Call willWrite immediately before dispatch. Even a timeout can follow a successful mutation.
    func setFrame(
        _ frame: Rect, replacing window: Window, in context: Context, focus: WindowID?, willWrite: () -> Void
    ) throws
}

package protocol PartialWriteEvidence: AnyObject {
    var lastApplied: Window? { get }
    /// The last size an app refused. Survives rollback.
    var refused: Refusal? { get set }
}

package struct Refusal {
    let window: WindowID
    let asked, kept: Size

    package init?(_ live: Window, asked: Rect) {
        guard !live.frame.rounded(into: asked) else { return nil }
        window = live.id
        self.asked = asked.size
        kept = live.frame.size
    }
}

/// Sizes that an app insisted on without declaring them.
struct Limits: Equatable {
    var least = Size(1, 1)
    var most = Size(100_000, 100_000)

    mutating func learn(_ refusal: Refusal) {
        func narrow(_ side: WritableKeyPath<Size, Double>) {
            let asked = refusal.asked[keyPath: side]
            let kept = refusal.kept[keyPath: side]
            if kept > asked + 1 { least[keyPath: side] = max(least[keyPath: side], kept) }
            // Rounding down to whole character cells is not a limit.
            if kept <= asked - 48 { most[keyPath: side] = min(most[keyPath: side], kept) }
        }
        narrow(\.width)
        narrow(\.height)
    }
}

final class Executor {
    let port: WorkspacePort
    let now: () -> UInt64
    var recovery: RecoveryEvidence?

    init(port: WorkspacePort, now: @escaping () -> UInt64) {
        self.port = port
        self.now = now
    }

    func bounded<T>(until deadline: UInt64, _ body: () throws -> T) throws -> T {
        let guarded = port as? GuardedWorkspacePort
        let old = guarded?.operationDeadline ?? .max
        let limit = min(old, deadline)
        guard now() < limit else { throw WorkspaceFailure.timeout }
        guarded?.operationDeadline = limit
        defer { guarded?.operationDeadline = old }
        let result = try body()
        guard now() < limit else { throw WorkspaceFailure.timeout }
        return result
    }

    func verify(_ context: Context, before deadline: UInt64) throws {
        try bounded(until: deadline) {
            guard try port.context() == context else { throw WorkspaceFailure.stale }
        }
    }

    func requireFocus(_ expected: WindowID?, in context: Context, before deadline: UInt64) throws {
        try bounded(until: deadline) {
            guard try port.currentFocus() == expected else { throw WorkspaceFailure.focusChanged }
            try verify(context, before: deadline)
        }
    }

    /// Some apps promote a sibling in response to the setter. Never raise a window in
    /// response to a focus change observed before a transaction or during inventory.
    private func afterWrite(_ original: WindowID?, in context: Context, before deadline: UInt64) throws {
        let current = try port.currentFocus()
        guard original != current else { return }
        guard let original, current?.pid == original.pid else { throw WorkspaceFailure.focusChanged }
        try verify(context, before: deadline)
        try port.focus(original, in: context, activate: false)
        try requireFocus(original, in: context, before: deadline)
    }

    func verifyMoved(_ history: History, on desktop: Desktop) throws {
        guard desktop.context == history.context else { throw WorkspaceFailure.stale }
        for move in history.moves {
            guard let w = desktop.window(move.window.id), w.app == move.window.app else {
                throw WorkspaceFailure.stale
            }
            try verifyReadback(w, move, in: desktop.context.pair)
        }
    }

    private func verifyReadback(_ live: Window, _ move: Move, in pair: DisplayPair) throws {
        guard live.id == move.window.id, live.app == move.window.app,
            live.reason(on: pair) == nil, live.frame.rounded(into: move.target),
            move.free || pair.room(move.panel, for: move.target.size).contains(live.frame, tolerance: 0.5),
            pair.owner(of: live.frame) == move.panel
        else { throw WorkspaceFailure.readback }
    }

    private func write(
        _ target: Rect, replacing live: Window, in context: Context, focus: WindowID?, willWrite: () -> Void = {}
    ) throws {
        if let guarded = port as? GuardedWorkspacePort {
            try guarded.setFrame(target, replacing: live, in: context, focus: focus, willWrite: willWrite)
        } else {
            // A public port cannot tell us how far a failed setter got.
            willWrite()
            try port.setFrame(target, for: live.id, in: context)
        }
    }

    func perform(_ plan: Plan, deadline: UInt64, group: GroupSelection?) throws -> History {
        let context = plan.desktop.context
        var history = History(context: context, moves: plan.moves, focus: plan.desktop.focus)
        var attempted = 0
        var inFlight = false
        do {
            try bounded(until: deadline) {
                try verify(context, before: deadline)
                for (index, move) in plan.moves.enumerated() {
                    try verify(context, before: deadline)
                    let live = try port.read(move.window.id)
                    guard live == move.window, live.reason(on: context.pair) == nil,
                        move.free || context.pair.room(move.panel, for: move.target.size).contains(move.target)
                    else { throw WorkspaceFailure.stale }
                    // A window can get its size back while it is being dragged. Undo still needs to know the move.
                    if move.free, live.frame == move.target { continue }
                    try requireFocus(history.focus, in: context, before: deadline)
                    try write(move.target, replacing: live, in: context, focus: history.focus) {
                        // Several AX attributes can belong to one move.
                        if !inFlight {
                            attempted += 1
                            inFlight = true
                        }
                    }
                    guard inFlight else { throw WorkspaceFailure.unverified }
                    try verify(context, before: deadline)
                    let placed = try port.read(live.id)
                    try verifyReadback(placed, move, in: context.pair)
                    // Undo and the final audit compare against the size the app chose.
                    history.moves[index].target = placed.frame
                    inFlight = false
                    try afterWrite(history.focus, in: context, before: deadline)
                }
                if attempted > 0 {
                    let audit = try port.snapshot().validated()
                    try verifyMoved(history, on: audit)
                    try group?.check(audit, moved: Set(history.moves.map(\.window.id)))
                }
                try requireFocus(history.focus, in: context, before: deadline)
                if group != nil { try (port as? GroupWindowPort)?.checkGroupSource() }
            }
            history.moves.removeAll { !$0.free && $0.target == $0.window.frame }
            return history
        } catch {
            if attempted > 0 {
                if group != nil { (port as? GroupWindowPort)?.beginGroupRecovery() }
                let partial = History(
                    context: context, moves: Array(history.moves.prefix(attempted)), focus: history.focus)
                try rollback(
                    partial, cause: error as? WorkspaceFailure ?? .unknown, includingPartialWrite: inFlight)
            }
            throw error
        }
    }

    /// Reverse the actual setter order. Leave a window alone after an unexplained change and go on with the others.
    func rollback(_ history: History, cause: WorkspaceFailure, includingPartialWrite: Bool) throws {
        let context = history.context
        let deadline = now().addingClamped(4_000)
        let receipt = (port as? PartialWriteEvidence)?.lastApplied
        var failure: WorkspaceFailure?
        var verified = 0
        func record(_ error: Error) {
            if failure == nil { failure = error as? WorkspaceFailure ?? .unknown }
        }
        func restored(_ frame: Rect, _ original: Rect) -> Bool {
            let goal = context.pair.attainable(original)
            return frame.near(original) || goal != original && frame.rounded(into: goal)
        }
        for (index, move) in history.moves.reversed().enumerated() {
            let original = move.window
            do {
                try bounded(until: deadline) {
                    try verify(context, before: deadline)
                    let live = try port.read(original.id)
                    guard live.id == original.id, live.app == original.app, live.reason(on: context.pair) == nil
                    else { throw WorkspaceFailure.stale }
                    if live.frame == original.frame { return }
                    let goal = context.pair.attainable(original.frame)
                    if includingPartialWrite && index == 0 && port is PartialWriteEvidence {
                        guard receipt == live else { throw WorkspaceFailure.stale }
                    } else {
                        guard live.frame.near(move.target) else { throw WorkspaceFailure.stale }
                    }
                    let focus = try port.currentFocus()
                    try verify(context, before: deadline)
                    try write(goal, replacing: live, in: context, focus: focus)
                    let back = try port.read(live.id)
                    guard back.id == live.id, back.app == live.app, back.reason(on: context.pair) == nil,
                        restored(back.frame, original.frame)
                    else { throw WorkspaceFailure.readback }
                }
            } catch { record(error) }
        }
        do {
            verified = try bounded(until: deadline) {
                try verify(context, before: deadline)
                let audit = try port.snapshot().validated()
                guard audit.context == context else { throw WorkspaceFailure.stale }
                let count = history.moves.filter { move in
                    let original = move.window
                    guard let w = audit.window(original.id) else { return false }
                    return w.app == original.app && w.reason(on: context.pair) == nil
                        && restored(w.frame, original.frame)
                }.count
                try verify(context, before: deadline)
                return count
            }
            if verified != history.moves.count { record(WorkspaceFailure.readback) }
            try requireFocus(history.focus, in: context, before: deadline)
        } catch { record(error) }
        recovery = RecoveryEvidence(cause: cause, attempted: history.moves.count, verified: verified, failure: failure)
        if failure != nil { throw WorkspaceFailure.incompleteRollback }
    }
}

extension UInt64 {
    func addingClamped(_ amount: UInt64) -> UInt64 { self > .max - amount ? .max : self + amount }
}
