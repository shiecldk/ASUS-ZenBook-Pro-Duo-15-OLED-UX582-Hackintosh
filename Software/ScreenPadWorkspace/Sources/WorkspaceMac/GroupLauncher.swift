import AppKit
import UniformTypeIdentifiers
import WorkspaceCore

private struct Launch {
    let bundle: String
    let app: GroupFile
    let document: URL?
}

@MainActor
extension Coordinator {
    func persistGroups() {
        if let data = try? JSONEncoder().encode(groups), data.count <= 65_536 {
            UserDefaults.standard.set(data, forKey: Keys.groups)
        }
    }

    func chooseGroupApps() {
        do {
            let options = try TaskGroup.choices(workspace.inventory())
            guard !options.isEmpty else { throw WorkspaceFailure.noWindows }
            captureChoices = options
            selectedApps = Set(options.prefix(8))
        } catch { fail(error) }
    }

    func place(_ app: String, in group: TaskGroup, on panel: Panel, zone: Zone) {
        guard !groupActive, let i = groups.firstIndex(of: group) else { return }
        do {
            groups[i] = try group.placing(app, on: panel, in: zone)
            persistGroups()
            report("Updated the saved group. Choose Arrange to move its windows.")
        } catch { fail(error) }
    }

    func captureGroup() {
        do {
            guard !groupActive, groups.count < 12,
                !(groups + TaskGroup.presets).contains(where: { $0.name == groupName })
            else { throw WorkspaceFailure.invalidGroup }
            let desktop = try workspace.inventory()
            let choices = captureChoices.isEmpty ? Set(TaskGroup.choices(desktop)) : selectedApps
            let group = try TaskGroup.capture(desktop, name: groupName, selecting: choices)
            captureChoices = []
            selectedApps = []
            groups.append(group)
            groupName = ""
            persistGroups()
            report("Saved one position per app. Session Save remembers individual windows.")
        } catch { fail(error) }
    }

    func removeGroup(_ group: TaskGroup) {
        guard !groupActive else { return }
        groups.removeAll { $0.name == group.name }
        persistGroups()
        for slot in group.slots { removeBookmark(for: slot.app, in: group) }
    }

    private func bookmarkKey(_ app: String, _ group: TaskGroup) -> String {
        group.name + "\u{001f}" + app
    }

    func hasBookmark(for app: String, in group: TaskGroup) -> Bool {
        linkedApps.contains(bookmarkKey(app, group))
    }

    func removeBookmark(for app: String, in group: TaskGroup) {
        guard !groupActive else { return }
        let key = bookmarkKey(app, group)
        bookmarks[key] = nil
        linkedApps.remove(key)
    }

    func documentType(for app: String) -> UTType? {
        switch app {
        case "com.apple.Preview": return .pdf
        case "com.apple.TextEdit": return .plainText
        default: return nil
        }
    }

    private func checkSource(_ source: NSWindow, group: TaskGroup, serial: UInt64) throws {
        guard launchSerial == serial, sectionName == .groups, controls === source, NSApp.isActive,
            source.isKeyWindow, source.isVisible, !source.isMiniaturized, source.isOnActiveSpace,
            source.attachedSheet == nil,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
            (groups + TaskGroup.presets).contains(group)
        else { throw WorkspaceFailure.focusChanged }
        guard port.consoleActive else { throw WorkspaceFailure.denied }
    }

    func chooseBookmark(for app: String, in group: TaskGroup) {
        guard !groupActive, let source = controls, group.slots.contains(where: { $0.app == app }),
            let type = documentType(for: app)
        else { return }
        let serial = launchSerial
        let epoch = port.epoch
        do {
            try checkSource(source, group: group, serial: serial)
            let picker = NSOpenPanel()
            picker.title = "Choose one local document for this session"
            picker.canChooseDirectories = false
            picker.resolvesAliases = false
            picker.allowsMultipleSelection = false
            picker.allowedContentTypes = [type]
            guard picker.runModal() == .OK, let url = picker.url else { return }
            try checkSource(source, group: group, serial: serial)
            let bookmark = try GroupBookmark(url, type: type)
            try checkSource(source, group: group, serial: serial)
            guard !groupActive, epoch == port.epoch else { throw WorkspaceFailure.stale }
            let key = bookmarkKey(app, group)
            bookmarks[key] = bookmark
            linkedApps.insert(key)
            report("Linked for this session. Opening the file needs separate confirmation.")
        } catch {
            guard serial == launchSerial else { return }
            report("Choose a readable local file that has finished downloading, then keep Task Groups in front.")
        }
    }

    private func application(for bundle: String) throws -> GroupFile {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            throw WorkspaceFailure.launchFailed
        }
        guard let file = try? GroupFile(url), Bundle(url: file.url)?.bundleIdentifier == bundle else {
            throw WorkspaceFailure.launchFailed
        }
        return file
    }

    private func running(_ bundle: String) throws -> NSRunningApplication? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }
        guard apps.count <= 1 else { throw WorkspaceFailure.ambiguous }
        return apps.first
    }

    private func confirm(_ requests: [Launch], group: TaskGroup) -> Bool {
        guard !requests.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Open apps for “\(group.name)”?"
        let summary = requests.map { request in
            request.app.url.path + (request.document.map { "\n    " + $0.path } ?? "")
        }.joined(separator: "\n")
        alert.informativeText = summary + "\n\nUndo restores window positions. Apps and documents stay open."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open and arrange")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// `leaving` closes this window once the group is in place.
    func runGroup(_ group: TaskGroup, launch: Bool, leaving: Bool = false) {
        guard !groupActive, let source = controls else { return }
        cancelGroup()
        let serial = launchSerial
        do {
            try group.validate()
            try checkSource(source, group: group, serial: serial)
            let desktop = try workspace.inventory()
            try checkSource(source, group: group, serial: serial)
            guard launch else {
                move(.arrange(group, in: desktop.context))
                return
            }

            var apps: [String: NSRunningApplication] = [:]
            var links: [String: GroupBookmark] = [:]
            for slot in group.slots {
                apps[slot.app] = try running(slot.app)
                links[slot.app] = bookmarks[bookmarkKey(slot.app, group)]
            }
            let pids = apps.mapValues(\.processIdentifier)
            let documents = try links.mapValues { try $0.resolve() }
            let matches = try port.matchingDocuments(documents, processes: pids, in: desktop, until: .max)
            let requests = try launchRequests(group, on: desktop, running: apps, documents: documents, matches: matches)
            try checkSource(source, group: group, serial: serial)
            guard confirm(requests, group: group) else { return }
            try checkSource(source, group: group, serial: serial)
            let launch = try GroupLaunch(
                group, desktop: desktop, running: pids, requests: Set(requests.map(\.bundle)),
                documents: Set(documents.keys), now: AX.now, limit: groupLimit, matchingDocuments: matches)
            let run = GroupRun(launch, source: source, serial: serial, applications: apps, links: links)
            run.leaving = leaving
            activeLaunch = run
            groupActive = true
            try start(run, requests: requests, documents: documents, matches: matches)
        } catch {
            stopGroup(error, serial: serial)
        }
    }

    private struct ExcludedWindow: Error {}

    private func launchRequests(
        _ group: TaskGroup, on desktop: Desktop, running apps: [String: NSRunningApplication],
        documents: [String: URL], matches: Set<WindowID>
    ) throws -> [Launch] {
        let eligible = desktop.eligible
        var requests: [Launch] = []
        for slot in group.slots {
            let app = slot.app
            let document = documents[app]
            let candidates = eligible.filter { $0.app == app && (document == nil || matches.contains($0.id)) }
            guard document == nil || candidates.count <= 1 else { throw WorkspaceFailure.ambiguous }
            if !candidates.isEmpty { continue }
            // An app such as Finder can be running with no window. Ask it to
            // reopen only after confirmation. Leave excluded windows alone.
            if apps[app]?.isHidden == true || (document == nil && desktop.windows.contains { $0.app == app }) {
                throw ExcludedWindow()
            }
            let file = try application(for: app)
            if let running = apps[app] {
                guard let actual = running.bundleURL, (try? GroupFile(actual)) == file else {
                    throw WorkspaceFailure.launchFailed
                }
            }
            requests.append(Launch(bundle: app, app: file, document: document))
        }
        return requests
    }

    private func start(
        _ run: GroupRun, requests: [Launch], documents: [String: URL], matches: Set<WindowID>
    ) throws {
        // The modal loop can outlive the original apps, windows, or files.
        // Validate the entire batch before issuing even the first request.
        if !requests.isEmpty {
            let deadline = run.launch.wait.deadline
            let fresh = try workspace.inventory(until: deadline)
            let current = try port.matchingDocuments(
                documents, processes: run.launch.processes, in: fresh, until: deadline)
            _ = try run.launch.selection(on: fresh, matchingDocuments: current, now: AX.now)
            guard current == matches, try run.links.mapValues({ try $0.resolve() }) == documents else {
                throw WorkspaceFailure.stale
            }
            for request in requests {
                if request.document == nil && fresh.windows.contains(where: { $0.app == request.bundle }) {
                    throw WorkspaceFailure.stale
                }
                try checkRequest(request, run: run)
            }
        }
        try checkRun(run)
        for request in requests {
            try checkRequest(request, run: run)
            try checkRun(run)
            open(request, run: run)
        }
        pollGroup(run)
    }

    private func checkRequest(_ request: Launch, run: GroupRun) throws {
        let current = try running(request.bundle)
        guard current?.isHidden != true, current == run.applications[request.bundle],
            try application(for: request.bundle) == request.app,
            try run.links[request.bundle]?.resolve() == request.document
        else { throw WorkspaceFailure.launchFailed }
    }

    private func checkRun(_ run: GroupRun) throws {
        let wait = run.launch.wait
        try checkSource(run.source, group: wait.group, serial: run.serial)
        guard activeLaunch === run, try port.context().sameDisplays(as: wait.context),
            try port.currentFocus() == wait.focus
        else { throw WorkspaceFailure.stale }
        for (bundle, app) in run.applications {
            guard !app.isTerminated, let current = try running(bundle), current == app,
                current.started == app.started
            else { throw WorkspaceFailure.launchFailed }
        }
        for (app, link) in run.links {
            guard bookmarks[bookmarkKey(app, wait.group)] === link else { throw WorkspaceFailure.stale }
        }
        try checkSource(run.source, group: wait.group, serial: run.serial)
        guard AX.now < wait.deadline else { throw WorkspaceFailure.timeout }
    }

    private func open(_ request: Launch, run: GroupRun) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        config.createsNewApplicationInstance = false
        config.allowsRunningApplicationSubstitution = false
        let bundle = request.bundle
        let file = request.app
        let url = file.url
        let completion: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self, weak run] app, error in
            DispatchQueue.main.async { [weak self, weak run] in
                guard let self, let run, self.activeLaunch === run else { return }
                do {
                    guard error == nil, let app, !app.isTerminated, app.bundleIdentifier == bundle,
                        let actual = app.bundleURL, try GroupFile(actual) == file
                    else { throw WorkspaceFailure.launchFailed }
                    try self.checkRun(run)
                    try run.launch.accept(bundle, pid: app.processIdentifier, now: AX.now)
                    run.applications[bundle] = app
                } catch { self.stopGroup(error, serial: run.serial) }
            }
        }
        if let document = request.document {
            NSWorkspace.shared.open(
                [document], withApplicationAt: url, configuration: config, completionHandler: completion)
        } else {
            NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: completion)
        }
    }

    private func readyWindows(_ run: GroupRun) throws -> GroupSelection? {
        let deadline = run.launch.wait.deadline
        let pending = run.launch.pending
        // No window can become eligible until at least one reply arrives.
        if !pending.isEmpty && run.launch.readyCount + pending.count == run.launch.wait.group.slots.count {
            return nil
        }
        let documents = try run.links.filter { !pending.contains($0.key) }.mapValues { try $0.resolve() }
        do {
            let desktop = try workspace.inventory(until: deadline)
            let matches = try port.matchingDocuments(
                documents, processes: run.launch.processes, in: desktop, until: deadline)
            return try run.launch.selection(on: desktop, matchingDocuments: matches, now: AX.now)
        } catch WorkspaceFailure.timeout where AX.now < deadline {
            // A starting app can miss an AX read. Never retry a launch or a write.
            try checkRun(run)
            return nil
        }
    }

    private func pollGroup(_ run: GroupRun) {
        guard activeLaunch === run else { return }
        let count = run.launch.readyCount
        if count != run.reported {
            run.reported = count
            report("Waiting for windows. \(count) of \(run.launch.wait.group.slots.count) ready.")
        }
        let poll = DispatchWorkItem { [weak self, weak run] in
            guard let self, let run, self.activeLaunch === run else { return }
            do {
                try self.checkRun(run)
                guard let selection = try self.readyWindows(run) else {
                    self.pollGroup(run)
                    return
                }
                try self.checkRun(run)
                var checks: [WindowID: MacWindowPort.DocumentCheck] = [:]
                for window in selection.windows {
                    checks[window.id] = run.links[window.app]?.check()
                }
                let result = try self.port.withDocuments(checks, checking: { try self.checkRun(run) }) {
                    try self.workspace.arrange(selection)
                }
                guard self.activeLaunch === run else { return }
                guard let result else {
                    self.pollGroup(run)
                    return
                }
                self.cancelGroup()
                self.report(result)
                if run.leaving { self.leaveGroups(for: selection.windows.map(\.id)) }
            } catch { self.stopGroup(error, serial: run.serial) }
        }
        groupPoll = poll
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: poll)
    }

    private func stopGroup(_ error: Error, serial: UInt64) {
        guard launchSerial == serial else {
            if error as? WorkspaceFailure == .incompleteRollback { fail(error) }
            return
        }
        cancelGroup()
        switch error {
        case is ExcludedWindow:
            report("Show a normal window for each app on these desktops, then try again.")
        case is GroupBookmark.Unavailable:
            report("A linked file changed or is unavailable. Unlink it and choose a local file again.")
        case WorkspaceFailure.timeout:
            report("Time ran out. Check each window and linked file, or choose a longer wait. Opened apps stay open.")
        case WorkspaceFailure.ambiguous:
            report("A linked file is open in two windows, or an app is running twice. Close one and try again.")
        case WorkspaceFailure.stale:
            report("Check the open windows, linked files, and displays before trying again.")
        default: fail(error)
        }
    }

    func cancelGroup() {
        launchSerial &+= 1
        groupPoll?.cancel()
        groupPoll = nil
        activeLaunch = nil
        if groupActive {
            status = "Placement canceled. Apps and files may still open."
            groupActive = false
        }
    }
}

@MainActor
final class GroupRun {
    var launch: GroupLaunch
    let source: NSWindow
    let serial: UInt64
    var applications: [String: NSRunningApplication]
    let links: [String: GroupBookmark]
    var leaving = false
    var reported = -1

    init(
        _ launch: GroupLaunch, source: NSWindow, serial: UInt64,
        applications: [String: NSRunningApplication], links: [String: GroupBookmark]
    ) {
        self.launch = launch
        self.source = source
        self.serial = serial
        self.applications = applications
        self.links = links
    }
}
