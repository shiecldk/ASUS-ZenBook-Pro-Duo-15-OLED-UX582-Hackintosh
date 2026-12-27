import AppKit
import WorkspaceBridge
import WorkspaceCore

extension RescueStop {
    var message: String {
        switch self {
        case .noHistory: return "No recent pair. Use the app’s Window menu or Mission Control."
        case .unsupportedDesktop: return "Requires macOS 12 or macOS 13 with shared Spaces and Stage Manager off."
        case .changedDisplays: return "Display evidence changed. Use the app’s Window menu or Mission Control."
        case .settling: return "The display is changing. Wait a moment and check again."
        case .expired: return "This check expired. Use Recovery and pairing for other options."
        case .reachable: return "Part of the window is already on the main screen. Use the app’s Window menu."
        case .outsideLower: return "The window is outside the former ScreenPad area. Check Mission Control."
        case .tooLarge: return "This window won’t fit without resizing. Try Zoom in the app’s Window menu."
        case .uncertainWindow:
            return "The front window or its desktop could not be verified. Try the app’s Window menu."
        case .protectedWindow: return "This field or window may be protected. Use the app’s own controls."
        case .uncertainResult: return "The move may have happened. Check the main screen and the app’s Window menu."
        }
    }
}

/// Bind a local menu selection to the exact pending check. A stale confirmation
/// must never become a new preflight or target a replacement window.
@MainActor
final class RecoveryMenu {
    enum Choice {
        case check
        case move(WindowRecovery.Check)
        case cancel, expired
    }

    private weak var primary: NSMenuItem?
    private weak var cancelItem: NSMenuItem?
    private weak var pending: WindowRecovery.Check?
    private var title = ""
    private var confirms = false

    func clear() {
        primary = nil
        cancelItem = nil
        pending = nil
        title = ""
        confirms = false
    }

    func closed() {
        guard let item = primary else { return }
        // AppKit can deliver the action just after menuDidClose. Clear only
        // the item from this tracking session, not the next opening.
        DispatchQueue.main.async { [weak self, weak item] in
            if let self, let item, self.primary === item { self.clear() }
        }
    }

    func install(in menu: NSMenu, owner: Coordinator, unavailable: String?) {
        let rescue = owner.windowRecovery
        @MainActor func add(_ label: String) -> NSMenuItem {
            let item = NSMenuItem(title: label, action: #selector(Coordinator.recoverSingle(_:)), keyEquivalent: "")
            item.target = owner
            item.isEnabled = unavailable == nil
            menu.addItem(item)
            return item
        }
        pending = rescue.checked
        confirms = pending != nil
        if confirms {
            title =
                rescue.requiresStageConfirmation
                ? "Confirm Stage Manager is off and move to main screen" : "Move checked window to main screen"
            primary = add(title)
            cancelItem = add("Cancel window recovery")
        } else {
            title = "Check missing window…"
            primary = add(title)
            if let unavailable {
                menu.addItem(withTitle: unavailable, action: nil, keyEquivalent: "").isEnabled = false
            }
        }
    }

    func take(_ item: NSMenuItem, from owner: Coordinator) -> Choice? {
        guard let menu = owner.statusMenu, item.menu === menu, menu.items.contains(where: { $0 === item }),
            item.isEnabled, item.target === owner, item.action == #selector(Coordinator.recoverSingle(_:))
        else { return nil }
        if item === cancelItem, item.title == "Cancel window recovery" {
            clear()
            return .cancel
        }
        guard item === primary, item.title == title else { return nil }
        defer { clear() }
        if confirms {
            guard let pending, owner.windowRecovery.checked === pending else { return .expired }
            return .move(pending)
        }
        return owner.windowRecovery.checked == nil ? .check : nil
    }
}

@MainActor
extension Coordinator {
    func checkRecoverySetup() {
        let paired = (try? port.context()) != nil
        windowRecovery.observe(port, paired: paired)
        guard paired, windowRecovery.prepared else { return report(windowRecovery.stop.message) }
        guard AX.permitted, !SPSecureInput() else {
            return report("Check Accessibility and leave secure input before using window actions.")
        }
        report(
            "Both displays verified for up to 10 minutes. Bring windows to the main screen before disconnecting whenever possible."
        )
    }

    func installRecovery(in menu: NSMenu, paired: Bool) {
        recoveryMenu.clear()
        guard !paired, port.binding != nil else { return }
        let reason: String?
        if !windowRecovery.detached {
            reason = windowRecovery.stop.message
        } else if !port.consoleActive || !AX.permitted || SPSecureInput() {
            reason = "Check Accessibility and leave secure input before using window actions."
        } else if !currentMenuOwner() {
            reason = "Return to the intended app and reopen this menu."
        } else if performingCommand || groupActive || seeking != nil {
            reason = "Wait for the current operation to finish."
        } else {
            reason = nil
        }
        if reason != nil { windowRecovery.cancel() }
        recoveryMenu.install(in: menu, owner: self, unavailable: reason)
    }

    @objc func recoverSingle(_ sender: NSMenuItem) {
        guard let choice = recoveryMenu.take(sender, from: self) else { return }
        if case .cancel = choice {
            windowRecovery.cancel()
            report("Window recovery canceled.")
            return
        }
        do {
            guard currentMenuOwner(), let owner = menuOwner, !performingCommand, !groupActive, seeking == nil,
                port.operationDeadline == .max
            else { throw WorkspaceFailure.focusChanged }
            switch choice {
            case .check:
                try windowRecovery.preflight(owner: owner, port: port, workspace: workspace)
                report(
                    "Reopen the Workspace menu now to confirm one move. The check expires within 15 seconds.",
                    banner: true)
            case .move(let check):
                try windowRecovery.confirm(check, owner: owner, port: port, workspace: workspace)
                report("Verified one window on the main screen at its original size.", banner: true)
            case .expired: report(RescueStop.expired.message, banner: true)
            case .cancel: break
            }
        } catch {
            windowRecovery.cancel()
            if let reason = error as? RescueStop {
                report(reason.message, banner: true)
            } else if let issue = error as? WorkspaceFailure, [.ambiguous, .capacity].contains(issue) {
                report(
                    "Recovery needs a single unambiguous window in the front app. Use its Window menu.", banner: true)
            } else if let issue = error as? WorkspaceFailure, [.resistant, .readback].contains(issue) {
                report("The app changed the window or won’t let Workspace move it. Try its Window menu.", banner: true)
            } else {
                fail(error)
            }
        }
    }
}
