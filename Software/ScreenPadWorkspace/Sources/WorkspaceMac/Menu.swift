import AppKit
import WorkspaceBridge
import WorkspaceCore

@MainActor
extension Coordinator {
    static func applicationMenu() -> NSMenu {
        let menu = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let header = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            let section = NSMenu(title: name)
            header.submenu = section
            menu.addItem(header)
            return section
        }
        let app = submenu("Workspace")
        app.addItem(withTitle: "Quit Workspace", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu("Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = submenu("Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return menu
    }

    static let menuIcon: NSImage = {
        let icon = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            for rect in [NSRect(x: 1.5, y: 7, width: 17, height: 9.5), NSRect(x: 1.5, y: 1.5, width: 17, height: 3)] {
                let outline = NSBezierPath(roundedRect: rect, xRadius: 1.2, yRadius: 1.2)
                outline.lineWidth = 1.4
                outline.stroke()
            }
            return true
        }
        icon.isTemplate = true
        return icon
    }()

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === quickMenu || menu === statusMenu || statusMenu == nil else { return }
        menu.removeAllItems()
        menu.autoenablesItems = false
        menuTarget = nil
        if menu === quickMenu {
            populateCommands(menu)
            return
        }
        statusMenu = menu
        quickMenu?.delegate = nil
        menuEpoch = port.epoch
        menuOwner = NSWorkspace.shared.frontmostApplication
        let online = (try? port.context()) != nil
        let enabled = online && AX.permitted && !SPSecureInput()
        func insert(_ action: WorkspaceItem, available: Bool = true) {
            var title = action.label
            if action == .bar && hidden { title = "Show bar" }
            if let shortcut = WorkspaceShortcut.allCases.first(where: { $0.action == action }),
                chords, enabled, !conflicts.contains(shortcut.key)
            {
                title += "   ⌃⌥⌘" + shortcut.key
            }
            let item = NSMenuItem(title: title, action: #selector(didSelect(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = available
            item.representedObject = action.rawValue
            if action == .swap { swapItem = item }
            item.image = NSImage(systemSymbolName: action.icon, accessibilityDescription: nil)
            menu.addItem(item)
        }
        insert(.settings)
        installTouchOptions(in: menu, online: online)
        if online || port.binding == nil {
            insert(.rescue, available: enabled)
        }
        windowRecovery.observe(port, paired: online)
        installRecovery(in: menu, paired: online)
        menu.addItem(.separator())
        for action in [
            WorkspaceItem.up, .down, .swap, .leftHalf, .rightHalf, .left, .center, .right,
            .leftTwoThirds, .rightTwoThirds, .full,
        ] {
            insert(action, available: enabled)
        }
        menu.addItem(.separator())
        let keys = NSMenuItem(title: "Quick Keys", action: nil, keyEquivalent: "")
        let commands = NSMenu(title: keys.title)
        commands.delegate = self
        commands.addItem(withTitle: "Check front window", action: nil, keyEquivalent: "")
        keys.submenu = commands
        keys.isEnabled = enabled && currentMenuOwner()
        menu.addItem(keys)
        quickMenu = commands
        for action in [WorkspaceItem.find, .groups, .keys, .reader, .scratchpad] { insert(action) }
        insert(.save, available: enabled)
        insert(.recall, available: enabled && workspace.canRecall)
        insert(.undo, available: enabled && workspace.canUndo)
        menu.addItem(.separator())
        insert(.bar, available: online)
        installBarOptions(in: menu)
        insert(.quit)
    }

    func currentMenuOwner(_ pid: pid_t? = nil) -> Bool {
        guard port.epoch == menuEpoch, let owner = menuOwner, !owner.isTerminated,
            owner.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            owner == NSWorkspace.shared.frontmostApplication
        else { return false }
        return pid == nil || owner.processIdentifier == pid
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === statusMenu {
            recoveryMenu.closed()
            if let item = swapItem {
                DispatchQueue.main.async { [weak self, weak item] in
                    if let self, let item, self.swapItem === item { self.swapItem = nil }
                }
            }
        }
        guard menu === quickMenu || menu === statusMenu, let binding = menuTarget else { return }
        // Let AppKit deliver a selection in the current turn. Never clear a later binding.
        DispatchQueue.main.async { [weak self, weak binding] in
            if let self, let binding, self.menuTarget === binding { self.menuTarget = nil }
        }
    }

    // Defer AX work until the submenu opens. Recovery must stay reachable even if another app hangs.
    private func populateCommands(_ menu: NSMenu) {
        do {
            guard currentMenuOwner(), let launch = menuOwner?.started,
                NSWorkspace.shared.frontmostApplication?.started == launch,
                statusMenu?.items.contains(where: { $0.submenu === menu && $0.isEnabled }) == true
            else { throw WorkspaceFailure.focusChanged }
            let binding = try port.commandTarget()
            guard currentMenuOwner(binding.target.id.pid), menu === quickMenu,
                NSWorkspace.shared.frontmostApplication?.started == launch
            else { throw WorkspaceFailure.focusChanged }
            menuTarget = binding
            for (i, command) in commands(for: binding).enumerated() {
                if i == 2 { menu.addItem(.separator()) }
                let item = NSMenuItem(
                    title: command.route.joined(separator: " > "),
                    action: #selector(pressMenuCommand(_:)), keyEquivalent: "")
                item.representedObject = command.rawValue
                item.target = self
                menu.addItem(item)
            }
        } catch {
            let text = (error as? WorkspaceFailure)?.guidance ?? "No command available"
            menu.addItem(withTitle: text, action: nil, keyEquivalent: "").isEnabled = false
        }
    }

    @objc func pressMenuCommand(_ sender: NSMenuItem) {
        guard !performingCommand, let menu = quickMenu, sender.menu === menu, let binding = menuTarget,
            let position = menu.items.firstIndex(where: { $0 === sender })
        else { return }
        defer { if menuTarget === binding { menuTarget = nil } }
        let choices = commands(for: binding)
        let index = position < 2 ? position : position - 1
        guard position != 2, choices.indices.contains(index) else { return }
        let command = choices[index]
        press(command, for: binding, fromMenu: true) {
            menu === quickMenu && sender.menu === menu && sender.isEnabled && sender.target === self
                && sender.action == #selector(pressMenuCommand(_:))
                && menu.items.indices.contains(position) && menu.items[position] === sender
                && statusMenu?.items.contains(where: { $0.submenu === menu && $0.isEnabled }) == true
                && sender.representedObject as? String == command.rawValue
                && sender.title == command.route.joined(separator: " > ")
                && commands(for: binding) == choices
        }
    }

    @objc func didSelect(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String, let action = WorkspaceItem(rawValue: code) else { return }
        if action == .swap || sender === swapItem {
            guard action == .swap, let menu = statusMenu, sender === swapItem, sender.menu === menu,
                sender.target === self, sender.isEnabled, sender.action == #selector(didSelect(_:)),
                menu.items.contains(where: { $0 === sender })
            else { return }
            // AppKit rebuilds the menu on open. Consume this selection once.
            swapItem = nil
        }
        if action.local != nil {
            guard port.epoch == menuEpoch, let menuOwner, !menuOwner.isTerminated,
                menuOwner == NSWorkspace.shared.frontmostApplication
            else {
                fail(WorkspaceFailure.focusChanged)
                return
            }
        }
        choose(action)
    }

    private func queueShortcut(_ code: UInt32, registration: UInt32) {
        guard let key = WorkspaceShortcut(rawValue: code),
            let owner = NSWorkspace.shared.frontmostApplication
        else { return }
        if key.action == .swap {
            do {
                let ticket = try swaps.prepare(
                    .shortcut { [weak self] in
                        guard let self else { return false }
                        return (self.chords || !key.chord) && self.paired && SPIsRegistered(code, registration)
                            && !owner.isTerminated && NSWorkspace.shared.frontmostApplication == owner
                    })
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.swaps.isPending(ticket) else { return }
                    do { try self.deliverSwap(ticket) } catch { self.fail(error) }
                }
            } catch { fail(error) }
            return
        }
        let limit = InteractionBudget(now: AX.now, milliseconds: 250)
        do {
            let focus = key.action.local == nil ? nil : try port.currentFocus()
            DispatchQueue.main.async { [weak self] in
                guard let self, AX.now < limit.end, SPIsRegistered(code, registration),
                    self.chords, self.paired, self.port.consoleActive, AX.permitted, !SPSecureInput(),
                    !owner.isTerminated, NSWorkspace.shared.frontmostApplication == owner
                else { return }
                do {
                    if key.action.local != nil, try self.port.currentFocus() != focus {
                        throw WorkspaceFailure.focusChanged
                    }
                    guard AX.now < limit.end else { throw WorkspaceFailure.timeout }
                    self.choose(key.action)
                } catch { self.fail(error) }
            }
        } catch { fail(error) }
    }

    func updateInputs() {
        swaps.unregisterShortcut()
        SPUnregisterAll()
        conflicts = []
        drag.stop()
        guard paired, trusted, port.consoleActive else { return }
        for key in WorkspaceShortcut.allCases where chords || !key.chord {
            if !SPRegister(
                key.rawValue,
                { code, registration in
                    guard Thread.isMainThread else { return }
                    MainActor.assumeIsolated {
                        Coordinator.live?.queueShortcut(code, registration: registration)
                    }
                })
            {
                conflicts.append(key.key)
            }
        }
        if !drag.start(port, workspace, zones: drags), drags != .off {
            drags = .off
            report("The mouse monitor is unavailable. Use toolbar buttons or shortcuts.")
        }
    }
}
