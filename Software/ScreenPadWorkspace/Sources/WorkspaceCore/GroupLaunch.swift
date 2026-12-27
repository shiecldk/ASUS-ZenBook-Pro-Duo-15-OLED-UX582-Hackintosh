import Foundation

/// During placement the adapter verifies the originating controls. During
/// recovery it checks only the affected windows and their session links.
package protocol GroupWindowPort: WorkspacePort {
    func checkGroupSource() throws
    func beginGroupRecovery()
    func rememberDocuments(for windows: Set<WindowID>)
    func withUndoDocuments(_ work: () throws -> Outcome) throws -> Outcome
}

package struct GroupSelection {
    let wait: GroupWait
    package let windows: [Window]

    func check(_ desktop: Desktop, moved: Set<WindowID> = []) throws {
        guard desktop.context == wait.context else { throw WorkspaceFailure.stale }
        guard desktop.focus == wait.focus else { throw WorkspaceFailure.focusChanged }
        guard windows.count == wait.group.slots.count else { throw WorkspaceFailure.stale }
        // The executor verifies moved windows against their destinations.
        for window in windows where !moved.contains(window.id) && desktop.window(window.id) != window {
            throw WorkspaceFailure.stale
        }
    }
}

package struct GroupLaunch {
    package enum Limit: UInt64, CaseIterable {
        case quick = 4
        case normal = 15
        case slow = 30
    }

    package private(set) var wait: GroupWait
    package let documents: Set<String>
    package private(set) var pending: Set<String>
    package private(set) var processes: [String: Int32]
    /// Apps that had their window before the launch.
    private let open: Set<String>
    private var pinned: [String: Window]
    package var readyCount: Int { pinned.count }

    package init(
        _ group: TaskGroup, desktop: Desktop, running: [String: Int32],
        requests: Set<String>, documents: Set<String>, now: UInt64,
        limit: Limit = .quick, matchingDocuments: Set<WindowID> = []
    ) throws {
        wait = try GroupWait(group, desktop: desktop, now: now, limit: limit)
        let apps = Set(group.slots.map(\.app))
        guard documents.isSubset(of: apps), Set(running.keys).union(requests) == apps,
            running.values.allSatisfy({ $0 > 0 }), Set(running.values).count == running.count
        else { throw WorkspaceFailure.invalidGroup }
        self.documents = documents
        processes = running
        pending = requests
        var original: [String: Window] = [:]
        let visible = desktop.eligible
        for app in apps {
            let linked = documents.contains(app)
            let eligible = visible.filter { $0.app == app && (!linked || matchingDocuments.contains($0.id)) }
            if linked && eligible.count > 1 { throw WorkspaceFailure.ambiguous }
            if let window = eligible.first {
                guard running[app] == window.id.pid else { throw WorkspaceFailure.stale }
                guard !requests.contains(app) else { throw WorkspaceFailure.invalidGroup }
                original[app] = window
            } else if linked && !requests.contains(app) {
                throw WorkspaceFailure.invalidGroup
            }
        }
        open = Set(original.keys)
        pinned = original
    }

    package mutating func accept(_ app: String, pid: Int32, now: UInt64) throws {
        guard now < wait.deadline else { throw WorkspaceFailure.timeout }
        guard pending.contains(app), pid > 0, processes[app] == nil || processes[app] == pid,
            !processes.contains(where: { $0.key != app && $0.value == pid })
        else { throw WorkspaceFailure.launchFailed }
        pending.remove(app)
        processes[app] = pid
    }

    /// Check every slot even when an earlier app is still starting. A window that
    /// was open must stay as it was.
    package mutating func selection(
        on desktop: Desktop, matchingDocuments: Set<WindowID>, now: UInt64
    ) throws -> GroupSelection? {
        guard now < wait.deadline else { throw WorkspaceFailure.timeout }
        guard desktop.context.sameDisplays(as: wait.context) else { throw WorkspaceFailure.stale }
        guard desktop.focus == wait.focus else { throw WorkspaceFailure.focusChanged }
        wait.context = desktop.context
        let eligible = desktop.eligible
        for slot in wait.group.slots where !pending.contains(slot.app) {
            let app = slot.app
            let linked = documents.contains(app)
            let candidates = eligible.filter {
                $0.app == app && $0.id.pid == processes[app] && (!linked || matchingDocuments.contains($0.id))
            }
            if linked && candidates.count > 1 { throw WorkspaceFailure.ambiguous }
            if open.contains(app) {
                guard candidates.contains(where: { $0 == pinned[app] }) else {
                    // An app that missed one read has not moved its window.
                    let unread = desktop.skipped[.unreadable] != nil && !desktop.windows.contains { $0.app == app }
                    throw unread ? WorkspaceFailure.timeout : .stale
                }
            } else {
                // A new app can still open, close and settle windows while the others start.
                pinned[app] = candidates.first
            }
        }
        guard pending.isEmpty, readyCount == wait.group.slots.count else { return nil }
        return GroupSelection(wait: wait, windows: wait.group.slots.compactMap { pinned[$0.app] })
    }
}

extension TaskGroup {
    package static func choices(_ desktop: Desktop) -> [String] {
        var seen = Set<String>()
        return desktop.eligible.compactMap { window in
            guard Slot.validBundle(window.app), seen.insert(window.app.lowercased()).inserted else { return nil }
            return window.app
        }
    }

    package static func capture(_ desktop: Desktop, name: String, selecting apps: Set<String>) throws -> Self {
        guard (1...8).contains(apps.count) else { throw WorkspaceFailure.invalidGroup }
        guard apps.isSubset(of: choices(desktop)) else { throw WorkspaceFailure.stale }
        var selected = desktop
        selected.windows = desktop.windows.filter { apps.contains($0.app) }
        return try capture(selected, name: name)
    }

    package func placing(_ app: String, on panel: Panel, in zone: Zone) throws -> Self {
        guard let i = slots.firstIndex(where: { $0.app == app }) else { throw WorkspaceFailure.invalidGroup }
        var edited = slots
        edited[i] = Slot(app, panel, zone)
        let result = TaskGroup(name: name, slots: edited)
        try result.validate()
        return result
    }
}
