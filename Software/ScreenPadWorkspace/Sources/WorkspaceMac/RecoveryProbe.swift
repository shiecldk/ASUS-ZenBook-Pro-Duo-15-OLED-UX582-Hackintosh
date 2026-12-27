import AppKit
import ApplicationServices
import WorkspaceBridge
import WorkspaceCore

/// Only metadata for the current desktop. A missing row is never evidence
/// that a window is stranded. It may instead be on a different Space.
enum RescueVisibility {
    static func number(for pid: pid_t, frame: Rect) throws -> UInt32 {
        guard
            let rows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]]
        else { throw RescueStop.uncertainWindow }
        return try match(rows, pid: pid, frame: frame)
    }

    private static func numeric(_ value: Any?) throws -> Double {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID(), n.doubleValue.isFinite
        else { throw RescueStop.uncertainWindow }
        return n.doubleValue
    }

    private static func bounds(_ raw: Any?) throws -> Rect {
        guard let numbers = raw as? [String: NSNumber], numbers.count == 4 else {
            throw RescueStop.uncertainWindow
        }
        for value in numbers.values { _ = try numeric(value) }
        var rect = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(numbers as CFDictionary, &rect) else {
            throw RescueStop.uncertainWindow
        }
        return Rect(rect)
    }

    static func match(_ rows: [[String: Any]], pid: pid_t, frame: Rect) throws -> UInt32 {
        guard (1...4096).contains(rows.count), pid > 0, frame.valid else { throw RescueStop.uncertainWindow }
        var found: UInt32?
        var seen = Set<UInt32>()
        for row in rows {
            guard let layer = Int32(exactly: try numeric(row[kCGWindowLayer as String])),
                let id = UInt32(exactly: try numeric(row[kCGWindowNumber as String])), id > 0,
                seen.insert(id).inserted,
                let owner = Int32(exactly: try numeric(row[kCGWindowOwnerPID as String])), owner > 0
            else { throw RescueStop.uncertainWindow }
            // A floating sibling may be a sheet absent from the AX window list.
            // Only other processes may own additional rows on this desktop.
            if layer != 0 || found != nil {
                guard owner != pid else { throw WorkspaceFailure.ambiguous }
                continue
            }
            guard owner == pid, let visible = row[kCGWindowIsOnscreen as String] as? NSNumber,
                CFGetTypeID(visible) == CFBooleanGetTypeID(), visible.boolValue,
                try numeric(row[kCGWindowAlpha as String]) == 1,
                try bounds(row[kCGWindowBounds as String]) == frame
            else { throw RescueStop.uncertainWindow }
            // Require WindowServer's ordinary read-only sharing state. No images are requested.
            guard try numeric(row[kCGWindowSharingState as String]) == Double(CGWindowSharingType.readOnly.rawValue)
            else { throw RescueStop.protectedWindow }
            found = id
        }
        guard let found else { throw RescueStop.uncertainWindow }
        return found
    }
}

/// An in-memory comparison only, created *after* detachment. Every operation
/// reacquires the app, field, window and WindowServer number from scratch.
@MainActor
struct RecoveryProbe {
    let app: NSRunningApplication
    let launched: Date
    let bundle: String
    let window: AXUIElement
    let field: AXUIElement
    let number: UInt32
    let frame: Rect

    func matches(_ original: Self, at expected: Rect) throws {
        guard app == original.app, launched == original.launched, bundle == original.bundle,
            number == original.number, CFEqual(window, original.window), CFEqual(field, original.field)
        else { throw WorkspaceFailure.focusChanged }
        guard frame == expected else { throw WorkspaceFailure.readback }
    }

    static func requireFront(_ owner: NSRunningApplication) throws {
        let pid = owner.processIdentifier
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
            let bundle = owner.bundleIdentifier, (1...255).contains(bundle.utf8.count),
            let launch = owner.started, launch.timeIntervalSinceReferenceDate.isFinite,
            let front = NSWorkspace.shared.frontmostApplication, let live = NSRunningApplication(processIdentifier: pid)
        else { throw WorkspaceFailure.focusChanged }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        guard instances.count == 1, let instance = instances.first else { throw WorkspaceFailure.ambiguous }
        for app in [owner, front, live, instance] {
            guard app == owner, app.processIdentifier == pid, app.started == launch, app.bundleIdentifier == bundle,
                app.activationPolicy == .regular, !app.isTerminated, !app.isHidden, app.isActive
            else { throw WorkspaceFailure.focusChanged }
        }
    }

    private static func flag(_ ax: AX, _ item: AXUIElement, _ name: String, _ expected: Bool) throws {
        guard let value = try ax.get(item, name), CFGetTypeID(value) == CFBooleanGetTypeID(),
            (value as? Bool) == expected
        else { throw RescueStop.uncertainWindow }
    }

    private static func rejectProtection(_ item: AXUIElement, ax: AX, window: Bool = false) throws {
        let keys = try ax.attributes(item)
        if window && !keys.contains("AXFullScreen") { throw RescueStop.uncertainWindow }
        if keys.contains("AXProtectedContent") {
            do { try flag(ax, item, "AXProtectedContent", false) } catch { throw RescueStop.protectedWindow }
        }
    }

    private static func focusedField(
        _ ax: AX, application: AXUIElement, pid: pid_t, window: AXUIElement
    ) throws -> AXUIElement {
        try flag(ax, application, "AXFrontmost", true)
        try flag(ax, application, "AXHidden", false)
        guard let main = try ax.element(application, "AXMainWindow"), CFEqual(main, window),
            let focused = try ax.element(application, "AXFocusedWindow"), CFEqual(focused, window)
        else { throw WorkspaceFailure.focusChanged }
        let field = try ax.safeField(pid: pid, window: window)
        if !CFEqual(field, window) {
            guard let top = try ax.element(field, "AXTopLevelUIElement"), CFEqual(top, window),
                try ax.get(field, "AXSubrole") == nil,
                let role = try ax.get(field, "AXRole") as? String,
                ["AXTextArea", "AXTable", "AXOutline", "AXList", "AXScrollArea"].contains(role)
            else { throw RescueStop.protectedWindow }
            try flag(ax, field, "AXFocused", true)
            try rejectProtection(field, ax: ax)
        }
        return field
    }

    private static func soleWindow(_ app: AXUIElement, pid: pid_t, ax: AX) throws -> AXUIElement {
        guard try ax.owns(app, pid: pid),
            let windows = try ax.list(app, "AXWindows", limit: 2), windows.count == 1,
            let window = windows.first, try ax.owns(window, pid: pid)
        else { throw WorkspaceFailure.ambiguous }
        guard try ax.get(window, "AXRole") as? String == "AXWindow",
            try ax.get(window, "AXSubrole") as? String == "AXStandardWindow"
        else { throw RescueStop.uncertainWindow }
        try flag(ax, window, "AXMain", true)
        try flag(ax, window, "AXModal", false)
        try flag(ax, window, "AXMinimized", false)
        try rejectProtection(window, ax: ax, window: true)
        try flag(ax, window, "AXFullScreen", false)
        guard let children = try ax.list(window, "AXChildren", limit: 32) else {
            throw RescueStop.uncertainWindow
        }
        for child in children {
            guard try ax.owns(child, pid: pid), let role = try ax.get(child, "AXRole") as? String,
                !role.isEmpty, !["AXSheet", "AXDialog", "AXWindow", "AXDrawer"].contains(role)
            else { throw RescueStop.uncertainWindow }
        }
        guard try ax.writable(window, "AXPosition") else { throw WorkspaceFailure.resistant }
        return window
    }

    static func read(_ owner: NSRunningApplication, ax: AX) throws -> Self {
        try ax.check()
        try requireFront(owner)
        let pid = owner.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        guard let launched = owner.started, let bundle = owner.bundleIdentifier else {
            throw WorkspaceFailure.focusChanged
        }
        let window = try soleWindow(app, pid: pid, ax: ax)
        guard let frame = try ax.frame(window) else { throw RescueStop.uncertainWindow }
        let number = try RescueVisibility.number(for: pid, frame: frame)
        let field = try focusedField(ax, application: app, pid: pid, window: window)
        try requireFront(owner)
        try ax.check()
        return Self(
            app: owner, launched: launched, bundle: bundle, window: window, field: field, number: number, frame: frame)
    }

    /// AX and WindowServer can change independently during a read. Reverse
    /// the probe order and finish with the foreground window and its number.
    func verifyFront(ax: AX) throws {
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        let verified = try Self.focusedField(ax, application: application, pid: pid, window: window)
        guard CFEqual(verified, field),
            CFEqual(try Self.soleWindow(application, pid: pid, ax: ax), window),
            try ax.frame(window) == frame,
            let focused = try ax.element(application, "AXFocusedWindow"), CFEqual(focused, window),
            let current = try ax.element(application, "AXFocusedUIElement"), CFEqual(current, field),
            try RescueVisibility.number(for: pid, frame: frame) == number
        else { throw WorkspaceFailure.focusChanged }
        try Self.requireFront(app)
        try ax.check()
    }
}
