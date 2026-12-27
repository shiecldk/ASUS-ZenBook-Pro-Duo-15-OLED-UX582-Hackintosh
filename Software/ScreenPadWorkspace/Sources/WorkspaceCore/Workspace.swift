import Foundation

/// Call on the same serial executor as the port. Only this object mutates desktop geometry.
public final class Workspace {
    let executor: Executor
    var port: WorkspacePort { executor.port }
    let now: () -> UInt64
    private var saved: (Context, [Placement])?
    private var learned: [WindowID: Limits] = [:]
    private var homes: [WindowID: Rect] = [:]
    /// The size a window had before Workspace changed it, and the size it got. Both outlast sleep.
    private var sizes: [WindowID: (own: Size, given: Size)] = [:]
    private(set) var undo: History?
    var working = false
    public private(set) var generation: UInt64

    public init(
        port: WorkspacePort, generation: UInt64,
        now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
    ) {
        executor = Executor(port: port, now: now)
        self.now = now
        self.generation = generation
    }

    public var lastRecovery: RecoveryEvidence? { executor.recovery }
    public var canUndo: Bool { undo != nil }
    public var canRecall: Bool { saved != nil }

    func remember(_ history: History?) {
        undo = history
        (port as? GroupWindowPort)?.rememberDocuments(for: Set(history?.moves.map(\.window.id) ?? []))
    }

    /// Advance only after invalidating the adapter's handles. No write through the former generation.
    public func invalidate(generation next: UInt64) throws {
        guard !working, next > generation, next <= UInt64(Int64.max) else { throw WorkspaceFailure.stale }
        generation = next
        executor.recovery = nil
        remember(nil)
        saved = nil
        learned.removeAll()
        homes.removeAll()
    }

    /// The size a window had before Workspace changed it. Nil if that never happened or its user changed it since.
    public func ownSize(of id: WindowID, now size: Size) -> Size? {
        guard let (own, given) = sizes[id], own != size, abs(given.width - size.width) <= 1,
            abs(given.height - size.height) <= 1
        else { return nil }
        return own
    }

    /// Where a window would go. Asks no app.
    public func preview(_ window: Window, on panel: Panel, zone: Zone?, in context: Context) -> Rect? {
        var plan = Plan(
            desktop: Desktop(context: context, windows: [window], focus: window.id), learned: learned, homes: homes)
        guard (try? plan.add(window, to: panel, zone: zone)) != nil else { return nil }
        return plan.moves.first?.target ?? window.frame
    }

    public func inventory() throws -> Desktop {
        try inventory(until: .max)
    }

    package func inventory(until deadline: UInt64) throws -> Desktop {
        guard !working else { throw WorkspaceFailure.busy }
        working = true
        defer { working = false }
        return try snapshot(before: min(deadline, now().addingClamped(5_000)))
    }

    func snapshot(before deadline: UInt64) throws -> Desktop {
        try executor.bounded(until: deadline) {
            let desktop = try port.snapshot().validated()
            try executor.requireFocus(desktop.focus, in: desktop.context, before: deadline)
            return desktop
        }
    }

    @discardableResult
    public func perform(_ action: LocalAction) throws -> Outcome {
        if case .undo = action, !working, let port = port as? GroupWindowPort {
            return try port.withUndoDocuments { try perform(action, selection: nil) }
        }
        // Each attempt has its own five seconds. Several apps may each refuse a size once.
        let deadline = now().addingClamped(10_000)
        var askedAgain = false
        while true {
            do {
                let outcome = try perform(action, selection: nil, until: deadline)
                // It is in this zone already, perhaps only as large as its app once allowed. Ask the app again.
                guard case .tile = action, outcome.moved == 0, !askedAgain, !learned.isEmpty else { return outcome }
                askedAgain = true
                learned.removeAll()
            } catch WorkspaceFailure.readback {
                guard learnRefusal() else { throw WorkspaceFailure.readback }
            } catch WorkspaceFailure.minimumSize {
                // Ask the app again next time.
                learned.removeAll()
                throw WorkspaceFailure.minimumSize
            }
        }
    }

    /// Many apps enforce a minimum or fixed size without declaring it. After every window is back in place,
    /// plan again around the size the app kept.
    private func learnRefusal() -> Bool {
        guard let recovery = executor.recovery, recovery.failure == nil, recovery.verified == recovery.attempted,
            let refusal = (port as? PartialWriteEvidence)?.refused
        else { return false }
        let old = learned[refusal.window] ?? Limits()
        var limits = old
        limits.learn(refusal)
        guard limits != old else { return false }
        learned[refusal.window] = limits
        return true
    }

    /// Returns nil if an app insists on another size. Select the windows again and retry.
    package func arrange(_ selection: GroupSelection) throws -> Outcome? {
        do {
            return try perform(.arrange(selection.wait.group, in: selection.wait.context), selection: selection)
        } catch WorkspaceFailure.readback {
            guard learnRefusal() else { throw WorkspaceFailure.readback }
            return nil
        } catch WorkspaceFailure.minimumSize {
            learned.removeAll()
            throw WorkspaceFailure.minimumSize
        }
    }

    private func perform(
        _ action: LocalAction, selection: GroupSelection?, until limit: UInt64 = .max
    ) throws -> Outcome {
        guard !working else { throw WorkspaceFailure.busy }
        working = true
        defer { working = false }
        let deadline = min(now().addingClamped(5_000), limit, selection?.wait.deadline ?? .max)
        executor.recovery = nil
        (port as? PartialWriteEvidence)?.refused = nil
        let desktop = try snapshot(before: deadline)
        var plan = Plan(desktop: desktop, learned: learned, homes: homes)
        let pair = plan.pair
        func focused() throws -> Window {
            guard let id = desktop.focus, let window = desktop.window(id) else { throw WorkspaceFailure.missingFocus }
            return window
        }
        func validate(_ context: Context) throws {
            guard desktop.context == context else { throw WorkspaceFailure.stale }
        }
        switch action {
        case .send(let panel):
            try plan.add(focused(), to: panel)
        case .tile(let zone):
            try plan.add(focused(), to: .lower, zone: zone)
        case .place(let id, let panel, let zone, let context, let start):
            try validate(context)
            let w = try focused()
            guard w.id == id else { throw WorkspaceFailure.focusChanged }
            try plan.add(w, to: panel, zone: zone, from: start)
        case .drop(let id, let place, let context, _):
            try validate(context)
            let w = try focused()
            guard w.id == id else { throw WorkspaceFailure.focusChanged }
            guard w.reason(on: pair) == nil else { throw WorkspaceFailure.resistant }
            try plan.settle(w, at: place)
        case .swap:
            try plan.all(swap: true)
        case .rescue:
            try plan.all(swap: false)
        case .save:
            let placements: [Placement] = try desktop.eligible.compactMap { w in
                guard let panel = pair.owner(of: w.frame) else { return nil }
                let f = try RelativeFrame(w.frame, in: pair.work(panel))
                return Placement(id: w.id, panel: panel, frame: f)
            }
            guard !placements.isEmpty else { throw WorkspaceFailure.noWindows }
            try executor.requireFocus(desktop.focus, in: desktop.context, before: deadline)
            saved = (desktop.context, placements)
            plan.outcome.saved = placements.count
            plan.outcome.skipped = desktop.skipped
            return plan.outcome
        case .recall:
            guard let (context, entries) = saved else { throw WorkspaceFailure.noWindows }
            guard context.epoch == desktop.context.epoch, context.pair.pairing == pair.pairing
            else { throw WorkspaceFailure.stale }
            for entry in entries {
                guard let w = desktop.window(entry.id) else {
                    plan.outcome.skip(.missing)
                    continue
                }
                try plan.add(w, to: entry.panel, relative: entry.frame)
            }
        case .undo:
            guard let undo else { throw WorkspaceFailure.noWindows }
            try plan.restore(undo)
        case .navigate(let id, let context):
            try validate(context)
            try executor.bounded(until: deadline) {
                guard let w = desktop.window(id), w.reason(on: pair) == nil,
                    try port.read(id) == w
                else { throw WorkspaceFailure.stale }
                try executor.requireFocus(desktop.focus, in: context, before: deadline)
                try port.focus(id, in: context, activate: true)
                try executor.requireFocus(id, in: context, before: deadline)
            }
            return plan.outcome
        case .refit(let old):
            plan.outcome.skipped = desktop.skipped
            for w in desktop.eligible where pair.owner(of: w.frame) == .lower {
                do { try plan.follow(w, from: old) } catch WorkspaceFailure.minimumSize {
                    plan.outcome.skip(.tooLarge)
                }
            }
            guard !plan.moves.isEmpty else { return plan.outcome }
        case .arrange(let group, let context):
            try validate(context)
            try group.validate()
            try selection?.check(desktop)
            let candidates = selection?.windows ?? desktop.eligible
            for slot in group.slots {
                guard let w = candidates.first(where: { $0.app == slot.app })
                else {
                    plan.outcome.skip(.missing)
                    continue
                }
                do { try plan.add(w, to: slot.panel, zone: slot.zone, relative: slot.position) } catch WorkspaceFailure
                    .minimumSize where selection == nil
                { plan.outcome.skip(.tooLarge) }
            }
        }
        var history: History
        do {
            history = try executor.perform(plan, deadline: deadline, group: selection)
        } catch WorkspaceFailure.incompleteRollback {
            remember(nil)
            throw WorkspaceFailure.incompleteRollback
        }
        if !history.moves.isEmpty {
            switch action {
            case .place(_, _, _, _, let start), .drop(_, _, _, let start): history.moves[0].window.frame = start
            default: break
            }
            for move in history.moves {
                let (id, frame) = (move.window.id, move.window.frame)
                if pair.owner(of: frame) == move.panel.opposite { homes[id] = frame }
                sizes[id] = (ownSize(of: id, now: frame.size) ?? frame.size, move.target.size)
            }
            if case .refit = action { undo?.follow(history) } else { remember(history) }
        }
        plan.outcome.moved = history.moves.count
        return plan.outcome
    }
}
