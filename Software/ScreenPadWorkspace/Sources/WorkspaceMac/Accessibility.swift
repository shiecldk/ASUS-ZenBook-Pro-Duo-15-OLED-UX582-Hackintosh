import AppKit
import ApplicationServices
import CryptoKit
import WorkspaceBridge
import WorkspaceCore

struct AX {
    let budget: InteractionBudget
    let patience: UInt64

    static var now: UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
    static var permitted: Bool { AXIsProcessTrusted() }

    static func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// An app lays out its window before it answers the next call. Whoever moves one needs `patience` for the whole
    /// budget, because giving up early would undo a move that still goes through.
    init(milliseconds: UInt64, until deadline: UInt64, patience: UInt64 = 250) {
        budget = InteractionBudget(now: Self.now, milliseconds: milliseconds, deadline: deadline)
        self.patience = patience
    }

    func check() throws {
        _ = try budget.timeout(at: Self.now)
        guard Self.permitted else { throw WorkspaceFailure.denied }
        guard !SPSecureInput() else { throw WorkspaceFailure.secureInput }
    }

    /// A timeout is per object, even for CFEqual elements. Never change the process default.
    @discardableResult
    func call(
        _ item: AXUIElement, failure: WorkspaceFailure? = .unverified, _ action: () throws -> AXError
    ) throws -> Bool {
        try check()
        let seconds = try budget.timeout(at: Self.now, patience: patience)
        guard AXUIElementSetMessagingTimeout(item, seconds) == .success else { throw WorkspaceFailure.unverified }
        try check()
        let result = try action()
        try check()
        switch result {
        case .success: return true
        case .cannotComplete: throw WorkspaceFailure.timeout
        case .invalidUIElement: throw WorkspaceFailure.stale
        case .attributeUnsupported, .noValue:
            if let failure { throw failure }
            return false
        default: throw failure ?? WorkspaceFailure.unverified
        }
    }

    func owns(_ item: AXUIElement, pid: pid_t) throws -> Bool {
        var owner: pid_t = 0
        try call(item) { AXUIElementGetPid(item, &owner) }
        return owner == pid
    }

    /// Nil for what is no window, such as the desktop that Finder lists among its own.
    func number(_ window: AXUIElement) throws -> UInt32? {
        var number: UInt32 = 0
        let found = try call(window, failure: nil) {
            let status = SPWindowNumber(window, &number)
            return status == .illegalArgument ? .noValue : status
        }
        return found ? number : nil
    }

    func get(_ item: AXUIElement, _ key: String) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let success = try call(item, failure: nil) { AXUIElementCopyAttributeValue(item, key as CFString, &value) }
        return success ? value : nil
    }

    func element(_ item: AXUIElement, _ key: String) throws -> AXUIElement? {
        guard let value = try get(item, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func list(_ item: AXUIElement, _ key: String, limit count: Int) throws -> [AXUIElement]? {
        var values: CFArray?
        let success = try call(item, failure: nil) {
            let result = AXUIElementCopyAttributeValues(item, key as CFString, 0, count + 1, &values)
            // macOS calls the range illegal when the array is empty, as for a menu item without a submenu.
            var total = -1
            guard result == .illegalArgument,
                AXUIElementGetAttributeValueCount(item, key as CFString, &total) == .success, total == 0
            else { return result }
            values = [] as CFArray
            return .success
        }
        guard success, let values else { return nil }
        guard CFArrayGetCount(values) <= count else { throw WorkspaceFailure.capacity }
        let objects = values as NSArray
        guard objects.allSatisfy({ CFGetTypeID($0 as CFTypeRef) == AXUIElementGetTypeID() }) else {
            throw WorkspaceFailure.unsafeInventory
        }
        return objects.map { $0 as! AXUIElement }
    }

    /// Only use optional attributes actually published by this window's accessibility server.
    func attributes(_ item: AXUIElement) throws -> Set<String> {
        var names: CFArray?
        try call(item) { AXUIElementCopyAttributeNames(item, &names) }
        guard let names, CFArrayGetCount(names) <= 512, let keys = names as? [String] else {
            throw WorkspaceFailure.unsafeInventory
        }
        return Set(keys)
    }

    func writable(_ item: AXUIElement, _ key: String) throws -> Bool {
        var value: DarwinBoolean = false
        let success = try call(item, failure: nil) { AXUIElementIsAttributeSettable(item, key as CFString, &value) }
        return success && value.boolValue
    }

    func attribute<T>(_ item: AXUIElement, _ key: String, as type: AXValueType, into value: inout T) throws -> Bool {
        guard let result = try get(item, key), CFGetTypeID(result) == AXValueGetTypeID() else { return false }
        let data = result as! AXValue
        return AXValueGetType(data) == type && withUnsafeMutablePointer(to: &value) { AXValueGetValue(data, type, $0) }
    }

    func frame(_ item: AXUIElement) throws -> Rect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard try attribute(item, "AXPosition", as: .cgPoint, into: &origin),
            try attribute(item, "AXSize", as: .cgSize, into: &size)
        else { return nil }
        let result = Rect(CGRect(origin: origin, size: size))
        return result.valid ? result : nil
    }

    func minimum(_ item: AXUIElement) throws -> Size {
        var size = CGSize.zero
        guard try attribute(item, "AXMinSize", as: .cgSize, into: &size),
            Size(size.width, size.height).valid
        else { throw WorkspaceFailure.invalidGeometry }
        return Size(size.width, size.height)
    }

    @MainActor
    func set<T>(
        _ item: AXUIElement, _ key: String, _ type: AXValueType, _ value: inout T,
        beforeWrite: @MainActor () throws -> Void = {}
    ) throws {
        guard let ax = withUnsafePointer(to: &value, { AXValueCreate(type, $0) }) else {
            throw WorkspaceFailure.invalidGeometry
        }
        try call(item, failure: .resistant) {
            try beforeWrite()
            return AXUIElementSetAttributeValue(item, key as CFString, ax)
        }
    }

    func safeField(pid: pid_t, window: AXUIElement) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        guard let field = try element(app, "AXFocusedUIElement"), try owns(field, pid: pid),
            let role = try get(field, "AXRole") as? String, !role.isEmpty
        else { throw WorkspaceFailure.secureInput }
        if !CFEqual(field, window) {
            guard let owner = try element(field, "AXWindow"), CFEqual(owner, window) else {
                throw WorkspaceFailure.focusChanged
            }
        }
        let subrole = try get(field, "AXSubrole") as? String
        guard role != "AXSecureTextField", subrole != "AXSecureTextField",
            role != "AXTextField" || subrole?.isEmpty == false
        else { throw WorkspaceFailure.secureInput }
        return field
    }

    struct CommandFocus: Equatable {
        let field: AXUIElement
        let document: [UInt8]?

        static func == (lhs: Self, rhs: Self) -> Bool {
            CFEqual(lhs.field, rhs.field) && lhs.document == rhs.document
        }
    }

    private func flag(_ item: AXUIElement, _ key: String, _ expected: Bool) throws -> Bool {
        guard let value = try get(item, key), CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
        return value as? Bool == expected
    }

    func commandFocus(pid: pid_t, window: AXUIElement) throws -> CommandFocus {
        func checkProtection(_ item: AXUIElement) throws {
            if try attributes(item).contains("AXProtectedContent"), try !flag(item, "AXProtectedContent", false) {
                throw WorkspaceFailure.secureInput
            }
        }
        let app = AXUIElementCreateApplication(pid)
        let field = try safeField(pid: pid, window: window)
        if !CFEqual(field, window) {
            // AXWindow also names the document window for controls in a sheet.
            guard let top = try element(field, "AXTopLevelUIElement"), CFEqual(top, window),
                try flag(field, "AXFocused", true)
            else { throw WorkspaceFailure.focusChanged }
            try checkProtection(field)
        }
        try checkProtection(window)
        guard let children = try list(window, "AXChildren", limit: 64) else { throw WorkspaceFailure.unverified }
        for child in children {
            guard try owns(child, pid: pid), let role = try get(child, "AXRole") as? String,
                !role.isEmpty, !["AXSheet", "AXDialog", "AXWindow"].contains(role)
            else { throw WorkspaceFailure.focusChanged }
        }
        // Editors can reuse both AX objects for another tab. Compare the
        // optional URL as opaque bytes. Never retain the path or open the URL.
        var document: [UInt8]?
        if let value = try get(window, "AXDocument") {
            guard let url = value as? String, (1...8_192).contains(url.utf8.count) else {
                throw WorkspaceFailure.unverified
            }
            document = Array(SHA256.hash(data: Data(url.utf8)))
        }
        guard try flag(window, "AXModal", false), try flag(window, "AXMinimized", false),
            try flag(window, "AXFullScreen", false), try flag(window, "AXMain", true),
            try flag(app, "AXHidden", false), try flag(app, "AXFrontmost", true),
            let main = try element(app, "AXMainWindow"), CFEqual(main, window),
            let focused = try element(app, "AXFocusedWindow"), CFEqual(focused, window)
        else { throw WorkspaceFailure.focusChanged }
        return CommandFocus(field: field, document: document)
    }

    struct CommandPath: Equatable {
        let bar, heading, menu, item: AXUIElement

        static func == (lhs: Self, rhs: Self) -> Bool {
            CFEqual(lhs.bar, rhs.bar) && CFEqual(lhs.heading, rhs.heading)
                && CFEqual(lhs.menu, rhs.menu) && CFEqual(lhs.item, rhs.item)
        }
    }

    // Recheck the resolved leaf after reading window state. A menu can
    // remove, disable, or rename it without invalidating the AX reference.
    func confirms(_ path: CommandPath, pid: pid_t, command: QuickCommand) throws -> Bool {
        guard let items = try list(path.menu, "AXChildren", limit: 128),
            items.contains(where: { CFEqual($0, path.item) }), try owns(path.item, pid: pid),
            try get(path.item, "AXRole") as? String == "AXMenuItem",
            command.accepts(try get(path.item, "AXTitle") as? String),
            try flag(path.item, "AXEnabled", true),
            try list(path.item, "AXChildren", limit: 1)?.isEmpty != false
        else { return false }
        return true
    }

    func menuPath(pid: pid_t, command: QuickCommand) throws -> CommandPath {
        guard let bar = try element(AXUIElementCreateApplication(pid), "AXMenuBar"), try owns(bar, pid: pid),
            try get(bar, "AXRole") as? String == "AXMenuBar"
        else { throw WorkspaceFailure.commandUnavailable }
        func match(_ menu: AXUIElement, _ role: String, _ accepts: (String?) -> Bool) throws -> AXUIElement {
            guard let children = try list(menu, "AXChildren", limit: 128) else {
                throw WorkspaceFailure.commandUnavailable
            }
            let options = try children.filter { item in
                guard try owns(item, pid: pid), try get(item, "AXRole") as? String == role else { return false }
                return accepts(try get(item, "AXTitle") as? String)
            }
            guard options.count == 1, let match = options.first, try flag(match, "AXEnabled", true)
            else { throw WorkspaceFailure.commandUnavailable }
            return match
        }
        let parent = try match(bar, "AXMenuBarItem") { $0 == command.route[0] }
        guard let menus = try list(parent, "AXChildren", limit: 1), let menu = menus.first,
            try owns(menu, pid: pid), try get(menu, "AXRole") as? String == "AXMenu",
            try flag(menu, "AXEnabled", true)
        else { throw WorkspaceFailure.commandUnavailable }
        let item = try match(menu, "AXMenuItem", command.accepts)
        return CommandPath(bar: bar, heading: parent, menu: menu, item: item)
    }
}

#if canImport(AppKit)
extension NSRunningApplication {
    /// When its process began. macOS knows a launch date only for apps that were opened, not for the Finder and
    /// others that launchd starts.
    var started: Date? {
        if let launchDate { return launchDate }
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processIdentifier]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }
}
#endif
