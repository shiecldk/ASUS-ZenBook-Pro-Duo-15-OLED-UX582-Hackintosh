import AppKit
import SwiftUI

/// Helps HelloID, the face unlock for the UX582's infrared camera, start where macOS only knows passwords.
/// Both the lock screen and password dialogs ask it when Return arrives with an empty password field.
@MainActor
extension Coordinator {
    private static var helloActive: Bool {
        // The rule is missing while HelloID is off.
        (try? String(contentsOfFile: "/etc/pam.d/screensaver", encoding: .utf8))?
            .split(separator: "\n").contains { $0.hasPrefix("auth") && $0.contains("pam_ux582_face.so") } == true
    }

    private static var locked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Look for the owner once after the screen wakes up locked. Locking by hand does not start it, so a person
    /// still sitting there can lock the laptop.
    func unlockWithHello() {
        guard AX.permitted, Self.helloActive else { return }
        let asked = Date()
        helloUnlock?.cancel()
        let work = DispatchWorkItem {
            let typed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            // Someone has begun to type a password. Return would send half of it.
            guard Self.locked, typed > Date().timeIntervalSince(asked) - 0.3 else { return }
            for down in [true, false] {
                CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: down)?.post(tap: .cgSessionEventTap)
            }
        }
        helloUnlock = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// macOS cannot offer HelloID in its password dialogs, so say it next to them.
    func watchPasswordDialogs() {
        helloTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { _ in
            Task { @MainActor in Coordinator.live?.offerHello() }
        }
        helloTimer?.tolerance = 0.3
    }

    private func offerHello() {
        let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.SecurityAgent").first
        guard let agent, port.consoleActive, !Self.locked, let dialog = Self.passwordDialog(agent.processIdentifier), Self.helloActive
        else {
            helloHint?.orderOut(nil)
            helloHint = nil
            return
        }
        guard helloHint == nil, let screen = NSScreen.screens.first else { return }
        let size = CGSize(width: 260, height: 44)
        let frame = CGRect(x: dialog.midX - size.width / 2, y: screen.frame.maxY - dialog.maxY - 12 - size.height,
            width: size.width, height: size.height)
        let hint = UtilityPanel(frame: frame, interactive: false, view: HelloHint())
        hint.level = .screenSaver
        hint.orderFrontRegardless()
        helloHint = hint
    }

    /// The frame of a dialog with a password field and two buttons. Keychain requests have three, and need the password.
    private static func passwordDialog(_ pid: pid_t) -> CGRect? {
        func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
            // Each element has its own. Without one, an app that hangs would stop the bar for six seconds.
            AXUIElementSetMessagingTimeout(element, 0.3)
            var found: AnyObject?
            AXUIElementCopyAttributeValue(element, name as CFString, &found)
            return found
        }
        for window in value(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            let parts = value(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let buttons = parts.filter { value($0, kAXRoleAttribute) as? String == kAXButtonRole }
            guard buttons.count == 2,
                parts.contains(where: { value($0, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole })
            else { continue }
            var point = CGPoint.zero
            var size = CGSize.zero
            guard let position = value(window, kAXPositionAttribute), let extent = value(window, kAXSizeAttribute),
                AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(extent as! AXValue, .cgSize, &size)
            else { continue }
            return CGRect(origin: point, size: size)
        }
        return nil
    }
}

private struct HelloHint: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "face.smiling").font(.system(size: 20)).foregroundColor(.accentColor)
            Text("Press Return to use HelloID").font(.system(size: 13))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Glass(material: .popover, radius: 12))
    }
}
