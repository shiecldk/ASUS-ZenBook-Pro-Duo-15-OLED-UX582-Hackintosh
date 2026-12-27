import AppKit
import UniformTypeIdentifiers
import WorkspaceCore

struct NavigatorRow: Identifiable {
    let id: WindowID
    let context: Context
    let app, title: String
    let panel: Panel
    let icon: NSImage?
}

@MainActor
extension Coordinator {
    func loadPreferences() {
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()
        compact = defaults.bool(forKey: Keys.strip)
        hidden = defaults.bool(forKey: Keys.hidden)
        placeBar()
        chords = defaults.bool(forKey: Keys.chords)
        drags = defaults.string(forKey: Keys.drags).flatMap(DragZones.init) ?? .off
        if let data = defaults.data(forKey: Keys.pair), data.count <= 1_024 {
            port.binding = try? decoder.decode(Pairing.self, from: data)
        }
        if let data = defaults.data(forKey: Keys.groups), data.count <= 65_536,
            let saved = try? decoder.decode([TaskGroup].self, from: data), saved.count <= 12
        {
            for group in saved where !groups.contains(where: { $0.name == group.name }) {
                if (try? group.validate()) != nil { groups.append(group) }
            }
        }
        if let data = defaults.data(forKey: Keys.profiles), data.count <= 32_768,
            let loaded = try? decoder.decode([String: QuickProfile].self, from: data), loaded.count <= 64
        {
            profiles = loaded
        }
    }

    /// Shortcuts and drag zones stay as chosen. They are live only while both displays and the session are ready.
    func saveInputs() {
        UserDefaults.standard.set(chords, forKey: Keys.chords)
        UserDefaults.standard.set(drags.rawValue, forKey: Keys.drags)
        updateInputs()
    }

    func updateNavigator() {
        rows = []
        search = ""
        do {
            let desktop = try workspace.inventory()
            rows = try port.bounded(750) {
                let result = try desktop.eligible.compactMap { window -> NavigatorRow? in
                    guard let panel = desktop.context.pair.owner(of: window.frame) else { return nil }
                    let app = NSRunningApplication(processIdentifier: window.id.pid)
                    return NavigatorRow(
                        id: window.id, context: desktop.context, app: app?.localizedName ?? "Application",
                        title: try port.title(for: window.id), panel: panel, icon: app?.icon)
                }
                guard try port.context() == desktop.context, try port.currentFocus() == desktop.focus
                else { throw WorkspaceFailure.stale }
                return result
            }
            report("Showing \(rows.count) movable windows on the current Spaces.")
        } catch { fail(error) }
    }

    /// Go to a window and, with `panel`, take it to that display.
    func navigate(_ row: NavigatorRow, to panel: Panel? = nil) {
        do {
            guard NSApp.isActive, controls?.isKeyWindow == true else { throw WorkspaceFailure.focusChanged }
            let window = try port.read(row.id)
            let context = try port.context()
            guard context.sameDisplays(as: row.context), window.reason(on: context.pair) == nil,
                let app = NSRunningApplication(processIdentifier: row.id.pid), !app.isTerminated,
                NSApp.isActive, controls?.isKeyWindow == true
            else { throw WorkspaceFailure.stale }
            controls?.close()
            seeking = row.id
            guard app.activate(options: [.activateIgnoringOtherApps]) else { throw WorkspaceFailure.focusChanged }
            let wait = InteractionBudget(now: AX.now, milliseconds: 500)
            awaitFocus(row.id, in: context, to: panel, serial: navigationSerial, deadline: wait.end)
        } catch {
            seeking = nil
            fail(error)
        }
    }

    private func awaitFocus(
        _ id: WindowID, in context: Context, to panel: Panel?, serial: UInt64, deadline: UInt64
    ) {
        guard seeking == id, navigationSerial == serial else { return }
        guard AX.now < deadline, (try? port.context()) == context else {
            seeking = nil
            fail(WorkspaceFailure.stale)
            return
        }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if pid == id.pid {
            seeking = nil
            do {
                try workspace.perform(.navigate(id, in: context))
                if let panel { move(.send(panel)) }
            } catch { fail(error) }
        } else if pid == nil || pid == ProcessInfo.processInfo.processIdentifier {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                self?.awaitFocus(id, in: context, to: panel, serial: serial, deadline: deadline)
            }
        } else {
            seeking = nil
            fail(WorkspaceFailure.focusChanged)
        }
    }

    func loadApplications() {
        applications = Set(
            NSWorkspace.shared.runningApplications.compactMap {
                $0.activationPolicy == .regular ? $0.bundleIdentifier : nil
            }
        ).sorted()
        if !applications.contains(profileBundle) { profileBundle = applications.first ?? "" }
    }

    func saveProfile(_ value: QuickProfile) {
        guard applications.contains(profileBundle), !profileBundle.isEmpty,
            profiles.count < 64 || profiles[profileBundle] != nil
        else { return }
        profiles[profileBundle] = value
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: Keys.profiles) }
    }

    func bindCommands() {
        target = nil
        guard showTools, !hidden, !compact else { return }
        let serial = bindingSerial
        do {
            let binding = try port.commandTarget()
            guard serial == bindingSerial, showTools, !hidden, !compact else { return }
            target = binding
        } catch { fail(error) }
    }

    func commands(for binding: QuickBinding) -> [QuickCommand] {
        let choices = profiles[binding.target.app] ?? QuickProfile()
        return [choices.first, choices.second, choices.dial.step(forward: false), choices.dial.step(forward: true)]
    }

    func press(
        _ command: QuickCommand, for binding: QuickBinding, fromMenu: Bool = false,
        fromDial: Bool = false, sourceValid: () -> Bool = { true }
    ) {
        func stillBound() -> Bool {
            guard sourceValid(), commands(for: binding).contains(command) else { return false }
            if fromMenu { return menuTarget === binding && currentMenuOwner(binding.target.id.pid) }
            return target === binding && showTools && !hidden && !compact
        }
        guard !performingCommand, stillBound() else { return }
        if let event = NSApp.currentEvent {
            if event.type == .keyDown && event.isARepeat { return }
            // Adjustable actions can arrive while currentEvent still describes
            // an earlier click. The dial tracks its own gesture completions.
            if event.type == .keyDown || (!fromDial && event.type == .leftMouseUp) {
                guard binding.lastInput != event.timestamp else { return }
                binding.lastInput = event.timestamp
            }
        }
        performingCommand = true
        defer { performingCommand = false }
        cancelGroup()
        do {
            try port.run(command, on: binding, stillBound: stillBound)
            report("Requested \(command.route[1]) through the app menu.")
        } catch {
            if target === binding { target = nil }
            fail(error)
        }
    }

    func returnToReader() {
        guard readerOpen, !choosingText, let window = readerSource, window.isKeyWindow else { return }
        choosingText = true
        defer { choosingText = false }
        readerRequestExpired = false
        do {
            try reader.returnToText()
            try finishReaderHandoff(from: window)
        } catch {
            report("Reader could not return to the text. Check the displays before reopening.", banner: true)
        }
    }

    private var readerSource: NSWindow? {
        guard sectionName == .reader, NSApp.isActive, port.consoleActive,
            let controls, controls.isVisible, !controls.isMiniaturized, controls.isOnActiveSpace,
            controls.attachedSheet == nil
        else { return nil }
        return controls
    }

    private func finishReaderHandoff(from window: NSWindow) throws {
        window.close()
        try reader.confirmHandoff()
        readerOpen = true
        report("Reader open. Press Escape or close either window to finish.")
    }

    func changeReaderSize(_ size: ReaderSize) {
        guard readerOpen, !choosingText, readerSource?.isKeyWindow == true else { return }
        do {
            try reader.setTextSize(size)
            report("Reader text is \(reader.textSize.rawValue) points.")
        } catch {
            report("Couldn’t verify the new text size. Check the displays and reopen Reader.", banner: true)
        }
    }

    func openReader() {
        guard !readerOpen, !choosingText, let window = readerSource, window.isKeyWindow else { return }
        choosingText = true
        readerRequestExpired = false
        defer { choosingText = false }
        do {
            let context = try port.context()
            func checkSelection() throws {
                guard !readerRequestExpired, readerSource === window, window.isKeyWindow,
                    !readerOpen, try port.context() == context
                else { throw WorkspaceFailure.stale }
            }
            let picker = NSOpenPanel()
            picker.title = "Choose a local UTF-8 text file"
            picker.allowedContentTypes = [.plainText]
            picker.allowsMultipleSelection = false
            picker.resolvesAliases = false
            picker.canChooseDirectories = false
            guard picker.runModal() == .OK, let url = picker.url else { return }
            try checkSelection()
            let text: String
            do {
                text = try LocalDocument.readText(url)
            } catch {
                report(
                    "Choose an accessible, nonempty UTF-8 text file up to 1 MiB. Use a local copy that has finished saving."
                )
                return
            }
            try checkSelection()
            let access = ReaderWindows.Access(
                active: { [weak port] in port?.consoleActive == true && port?.epoch == context.epoch },
                foreground: { [weak self, weak window] in
                    guard let self, let window, !self.readerRequestExpired, self.readerSource === window else {
                        return false
                    }
                    return window.isKeyWindow || self.reader.windows.first?.isKeyWindow == true
                },
                currentPair: { [weak port] in try? port?.context().pair })
            do {
                try reader.open(text: text, pair: context.pair, access: access)
                try finishReaderHandoff(from: window)
            } catch {
                report("Reader could not open both windows. Check the displays and try again.", banner: true)
                return
            }
        } catch { fail(error) }
    }
}

enum LocalDocument {
    static func validate(_ url: URL, type: UTType) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey, .volumeIsLocalKey]
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else {
            throw WorkspaceFailure.denied
        }
        let info = try url.resourceValues(forKeys: keys)
        guard info.isRegularFile == true, info.isSymbolicLink == false,
            info.volumeIsLocal == true, info.contentType?.conforms(to: type) == true
        else {
            throw WorkspaceFailure.unsupported
        }
    }

    static func readText(_ url: URL) throws -> String {
        try ReaderDocument.read(url) { local in
            try validate(local, type: .plainText)
            let info = try local.resourceValues(forKeys: [.isAliasFileKey, .isUbiquitousItemKey, .isReadableKey])
            guard info.isReadable == true, info.isAliasFile == false, info.isUbiquitousItem != true else {
                throw WorkspaceFailure.unsupported
            }
        }
    }
}

@MainActor
extension Coordinator {
    func assessSpanning() {
        spanRows = []
        do {
            let desktop = try workspace.inventory()
            let separate = NSScreen.screensHaveSeparateSpaces
            spanRows = desktop.windows.map { window in
                let app = NSRunningApplication(processIdentifier: window.id.pid)?.localizedName ?? "Application"
                let verdict = SpanAssessment(window: window, on: desktop.context.pair, separateSpaces: separate)
                let reason: String
                switch verdict {
                case .excluded(let why): reason = "Excluded (\(why.rawValue))"
                case .separateSpaces: reason = "Displays have separate Spaces"
                case .reservedSeam: reason = "Usable frames do not meet at the seam"
                case .tooSmall: reason = "Shared area falls below the app’s minimum size"
                case .manualTrialOnly: reason = "Geometry fits. App behavior needs a manual test."
                }
                return app + " · " + reason
            }
            report("Checked \(spanRows.count) windows without moving them.")
        } catch { fail(error) }
    }
}
