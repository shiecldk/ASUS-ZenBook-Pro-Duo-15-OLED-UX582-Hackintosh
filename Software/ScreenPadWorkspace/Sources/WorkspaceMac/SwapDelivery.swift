import Foundation
import WorkspaceBridge
import WorkspaceCore

/// The app accepts local controls and registered shortcuts.
@MainActor
final class SwapDelivery {
    enum Source {
        case control
        case shortcut(stillRegistered: @MainActor () -> Bool)
    }

    final class Ticket {
        let source: Source
        fileprivate let context: Context
        fileprivate let focus: WindowID?
        fileprivate let revision, started: UInt64

        fileprivate init(_ source: Source, context: Context, focus: WindowID?, revision: UInt64, started: UInt64) {
            self.source = source
            self.context = context
            self.focus = focus
            self.revision = revision
            self.started = started
        }
    }

    private let port: MacWindowPort
    private let workspace: Workspace
    private var revision: UInt64 = 0
    private var running = false
    private var pending: Ticket?

    init(port: MacWindowPort, workspace: Workspace) {
        self.port = port
        self.workspace = workspace
    }

    func isPending(_ ticket: Ticket) -> Bool { ticket === pending }

    func cancel() {
        revision &+= 1
        pending = nil
    }

    func unregisterShortcut() {
        if case .shortcut = pending?.source { cancel() }
    }

    private func requireReady(_ source: Source, revision start: UInt64) throws {
        guard port.epoch == workspace.generation else { throw WorkspaceFailure.stale }
        guard port.consoleActive, AX.permitted else { throw WorkspaceFailure.denied }
        guard !SPSecureInput() else { throw WorkspaceFailure.secureInput }
        switch source {
        case .control: break
        case .shortcut(let stillRegistered):
            guard stillRegistered() else { throw WorkspaceFailure.denied }
        }
        guard start == revision else { throw WorkspaceFailure.stale }
    }

    private func withCommand<T>(_ body: () throws -> T) throws -> T {
        running = true
        defer { running = false }
        return try body()
    }

    func prepare(_ source: Source) throws -> Ticket {
        let now = AX.now
        if let pending, now < pending.started || now - pending.started >= 250 { cancel() }
        guard !running, pending == nil else { throw WorkspaceFailure.busy }
        return try withCommand {
            let start = revision
            try requireReady(source, revision: start)
            let context = try port.context()
            // Every window takes part, so the desktop or a dialog may have the focus. It only must not change.
            let focus = try port.currentFocus()
            guard start == revision else { throw WorkspaceFailure.stale }
            let ticket = Ticket(source, context: context, focus: focus, revision: start, started: now)
            pending = ticket
            return ticket
        }
    }

    func deliver(_ ticket: Ticket, before: () -> Void) throws -> Outcome {
        guard !running, ticket === pending else { throw WorkspaceFailure.stale }
        pending = nil
        return try withCommand { try execute(ticket, before: before) }
    }

    private func execute(_ ticket: Ticket, before: () -> Void) throws -> Outcome {
        func validate(_ context: Context, _ focus: WindowID?) throws {
            guard context == ticket.context else { throw WorkspaceFailure.stale }
            guard focus == ticket.focus else { throw WorkspaceFailure.focusChanged }
            try self.requireReady(ticket.source, revision: ticket.revision)
        }

        try validate(port.context(), port.currentFocus())
        let now = AX.now
        guard now >= ticket.started, now - ticket.started < 250 else { throw WorkspaceFailure.timeout }
        before()
        return try port.withSwapCheck(validate) { try workspace.perform(.swap) }
    }
}
