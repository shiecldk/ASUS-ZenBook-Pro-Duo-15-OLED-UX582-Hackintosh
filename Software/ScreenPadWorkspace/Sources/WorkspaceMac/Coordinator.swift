import AppKit
import FanControls
import SwiftUI
import WorkspaceBridge
import WorkspaceCore

@MainActor
public enum WorkspaceApplication {
    public static func run() {
        let app = NSApplication.shared
        let delegate = Coordinator()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class Coordinator: NSObject, ObservableObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    enum Keys {
        static let pair = "displayPair.v1"
        static let groups = "groups.v1"
        static let profiles = "quickProfiles.v1"
        static let level = "screenPadLevel.v1"
        static let share = "screenPadShare.v1"
        static let linked = "brightnessLinked.v1"
        static let edge = "barEdge.v1"
        static let stripEdge = "stripEdge.v1"
        static let strip = "barIsStrip.v1"
        static let hidden = "barHidden.v1"
        static let idle = "barIdle.v1"
        static let touchBar = "touchBar.v1"
        static let chords = "shortcuts.v1"
        static let drags = "dragZones.v1"
        static let cameraOff = "cameraOff.v1"
    }
    static weak var live: Coordinator?
    let port: MacWindowPort
    let workspace: Workspace
    let swaps: SwapDelivery
    let windowRecovery = WindowRecovery()
    let recoveryMenu = RecoveryMenu()
    let reader = ReaderWindows()
    let scratch = ScratchWindow()
    let drag = DragController()
    let pad = PadLevel()
    var controls: NSWindow?
    var rail: UtilityPanel?
    var railFade: DispatchWorkItem?
    /// The outline of the place a dragged bar would take.
    var railSlot: UtilityPanel? {
        didSet { oldValue?.orderOut(nil) }
    }
    /// The bar hid itself and left only its tab.
    var tucked = false
    /// The clear window behind the bar that dragged windows stop at.
    var ledge: NSPanel?
    var watch: WindowWatch?
    var titles = TitleWatch()
    var titleJob: DispatchWorkItem?
    var resizedByHand = false
    /// Only there while the strip shows it.
    @Published var touchBar: TouchBarView? {
        didSet { oldValue?.stop() }
    }
    /// The displays at the last refresh.
    private var settled: DisplayPair?
    /// The free area of the ScreenPad that the tiled windows of each desktop fit. The one at the start, under 0, counts
    /// for every desktop not shown since then.
    var fitted: [UInt64: Rect] = [:]
    var refitJob: DispatchWorkItem?
    var markers: [UtilityPanel] = []
    var statusItem: NSStatusItem?
    weak var statusMenu: NSMenu?
    weak var swapItem: NSMenuItem?
    weak var quickMenu: NSMenu?
    var menuEpoch: UInt64?
    var menuOwner: NSRunningApplication?
    var menuTarget: QuickBinding?
    var performingCommand = false
    private var session = SessionGate()
    var toast: UtilityPanel?
    var keyPanel: UtilityPanel?
    var keyFade: DispatchWorkItem?
    var burstTap: BurstTap?
    var helloUnlock: DispatchWorkItem?
    var helloTimer: Timer?
    var helloHint: UtilityPanel?
    var toastEnd: DispatchWorkItem?
    var groupPoll: DispatchWorkItem?
    var activeLaunch: GroupRun?
    var launchSerial: UInt64 = 0
    var seeking: WindowID? {
        didSet { navigationSerial &+= 1 }
    }
    private(set) var navigationSerial: UInt64 = 0
    var bookmarks: [String: GroupBookmark] = [:]

    @Published var sectionName: SectionName = .recovery {
        didSet {
            if sectionName != .navigator {
                rows = []
                search = ""
            }
            if sectionName != .recovery { dismissMarkers() }
            if sectionName != .reader {
                spanRows = []
                readerRequestExpired = true
            }
            if sectionName != .groups {
                cancelGroup()
                captureChoices = []
                selectedApps = []
            }
        }
    }
    @Published var status = ""
    @Published var match = "No active pair"
    @Published var paired = false
    @Published var trusted = false
    @Published var proposal: PairingProposal?
    @Published var upperConfirmed = false
    @Published var lowerConfirmed = false
    @Published var chords = false
    @Published var conflicts: [String] = []
    @Published var drags = DragZones.off
    @Published var compact = false
    @Published var hidden = false
    @Published var showTools = false
    /// Nil without the driver or while the ScreenPad is off.
    @Published var padLevel: Int?
    @Published var fanMode: FanMode?
    @Published var fanSpeeds: [Int32] = []
    @Published var showLevel = false
    @Published var target: QuickBinding? {
        didSet { bindingSerial &+= 1 }
    }
    private(set) var bindingSerial: UInt64 = 0
    @Published var profiles: [String: QuickProfile] = [:]
    @Published var applications: [String] = []
    @Published var profileBundle = ""
    @Published var groups: [TaskGroup] = []
    @Published var groupName = ""
    @Published var groupActive = false
    @Published var groupLimit = GroupLaunch.Limit.normal
    @Published var captureChoices: [String] = []
    @Published var selectedApps: Set<String> = []
    @Published var linkedApps: Set<String> = []
    @Published var rows: [NavigatorRow] = []
    @Published var search = ""
    @Published var readerOpen = false
    @Published var choosingText = false
    var readerRequestExpired = false
    @Published var spanRows: [String] = []

    override init() {
        let port = MacWindowPort()
        self.port = port
        workspace = Workspace(port: port, generation: port.epoch)
        swaps = SwapDelivery(port: port, workspace: workspace)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // An inactive login can receive sessionDidResignActive before didFinishLaunching.
        observe()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        session.launch()
        port.sessionActive = session.active
        Self.live = self
        NSApp.mainMenu = Self.applicationMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.menuIcon
        item.button?.toolTip = "ScreenPad Workspace"
        item.button?.setAccessibilityLabel("ScreenPad Workspace")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        reader.closed = { [weak self] in
            guard let self, self.readerOpen else { return }
            self.readerOpen = false
            self.status = "Reader closed."
        }
        reader.interrupted = { [weak self] in
            self?.report(
                "Reader closed because the two windows fell out of sync. Check the displays and reopen the file.",
                banner: true)
        }
        drag.onDrop = { [weak self] action in self?.move(action) }
        drag.onPush = { [weak self] window in self?.titles.leave(window) }
        pad.changed = { [weak self] in
            if $0.level < 0 {
                self?.padLevel = nil
            } else if $0.level >= PadLevel.range.lowerBound {
                // For a moment after a wake the firmware reports less than anyone can set.
                self?.padLevel = Int($0.level)
            }
            self?.fanMode = FanMode($0)
            self?.fanSpeeds = [$0.rpm, $0.rightRPM].filter { $0 >= 0 }.map { ($0 + 50) / 100 * 100 }
        }
        pad.pressed = { [weak self] in self?.showKey($0, $1) }
        _ = SPWatchKeys { key in
            Task { @MainActor in Coordinator.live?.firmwareKey(key) }
        }
        restoreCamera()
        watchPasswordDialogs()
        unlockWithHello()
        loadPreferences()
        refresh()
        // The firmware table starts the panel at full brightness on every boot.
        if let saved = UserDefaults.standard.object(forKey: Keys.level) as? Int { pad.set(saved) }
        pad.restore()
        followOLED()
        menuNeedsUpdate(menu)
        resumeTouch()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if port.consoleActive { showControls(.recovery) }
        return false
    }

    func applicationWillResignActive(_ notification: Notification) {
        cancelGroup()
        readerRequestExpired = true
        scratch.cancel()
    }

    func applicationWillTerminate(_ notification: Notification) {
        swaps.cancel()
        windowRecovery.reset()
        recoveryMenu.clear()
        scratch.close()
        _ = mapTouch(nil)
        SPUnregisterAll()
        drag.stop()
        reader.close()
        touchBar = nil
        cancelGroup()
        dismissMarkers()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        Self.live = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        if groupActive, let window = notification.object as? NSWindow, window === controls { cancelGroup() }
    }

    func windowWillClose(_ notification: Notification) {
        readerRequestExpired = true
        dismissMarkers()
        search = ""
        spanRows = []
        rows = []
        cancelGroup()
    }

    func observe() {
        let center = NSWorkspace.shared.notificationCenter
        let system = NotificationCenter.default
        system.addObserver(
            self, selector: #selector(topology(_:)), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        center.addObserver(
            self, selector: #selector(topology(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(foregroundChanged(_:)), name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        for name in [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            center.addObserver(self, selector: #selector(suspend(_:)), name: name, object: nil)
        }
        for name in [
            NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            center.addObserver(self, selector: #selector(resume(_:)), name: name, object: nil)
        }
    }

    @objc func suspend(_ note: Notification) {
        switch note.name {
        case NSWorkspace.willSleepNotification: session.suspend(.system)
        case NSWorkspace.screensDidSleepNotification: session.suspend(.screens)
        case NSWorkspace.sessionDidResignActiveNotification: session.suspend(.user)
        default: return
        }
        helloUnlock?.cancel()
        port.sessionActive = false
        controls?.orderOut(nil)
        scratch.close()
        resetContext()
    }

    @objc func resume(_ note: Notification) {
        switch note.name {
        case NSWorkspace.didWakeNotification:
            session.resume(.system)
            restoreCamera()
        case NSWorkspace.screensDidWakeNotification:
            session.resume(.screens)
            unlockWithHello()
        case NSWorkspace.sessionDidBecomeActiveNotification: session.resume(.user)
        default: return
        }
        // A return can arrive without the corresponding sleep or session-loss notification.
        scratch.close()
        port.sessionActive = session.active
        resetContext()
        resumeTouch()
        followOLED()
    }

    @objc func topology(_ notification: Notification) {
        let hadPair = paired
        let displayChange = notification.name == NSApplication.didChangeScreenParametersNotification
        defer { if displayChange { resumeTouch() } }
        // A new desktop or a Dock that moved leaves both displays, and every window on them, where they were.
        if let old = settled, let pair = try? port.context().pair, pair.sameDisplays(as: old) {
            readerRequestExpired = true
            if displayChange {
                swaps.cancel()
                windowRecovery.cancel()
                recoveryMenu.clear()
                drag.cancel()
                target = nil
            } else {
                captureChoices = []
                selectedApps = []
                cancelInput()
            }
            refresh()
            followFront()
            changeRail(nil, refitAfter: 0.6)
            return
        }
        resetContext(displayChange: displayChange)
        if hadPair && !paired {
            status =
                windowRecovery.detached
                ? "Open the Workspace menu from the affected app and choose Check missing window."
                : windowRecovery.stop.message
        }
    }

    @objc func foregroundChanged(_ notification: Notification) {
        swaps.cancel()
        windowRecovery.cancel()
        recoveryMenu.clear()
        target = nil
        menuTarget = nil
        menuOwner = nil
        menuEpoch = nil
        // frontmostApplication can still name the previous app when this notice arrives.
        let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let front = (activated ?? NSWorkspace.shared.frontmostApplication)?.processIdentifier
        // Dragging a window that was in the background brings its app forward.
        if drag.app != front { drag.cancel() }
        watchFront(front)
        if front != ProcessInfo.processInfo.processIdentifier {
            cancelGroup()
            if seeking?.pid != front { seeking = nil }
            rows = []
            search = ""
        }
        if !port.consoleActive || (trusted && !AX.permitted) {
            resetContext()
        } else if SPSecureInput() {
            cancelInput()
        } else if trusted != AX.permitted {
            refresh()
        } else if front != ProcessInfo.processInfo.processIdentifier {
            followFront()
        }
    }

    /// Bind Quick Keys to the app that came forward, once it has had time to report its window.
    private func followFront() {
        guard showTools else { return }
        let serial = bindingSerial
        let bind = DispatchWorkItem { [weak self] in
            guard let self, self.bindingSerial == serial, self.showTools, !self.hidden, !self.compact, self.trusted
            else { return }
            self.target = try? self.port.commandTarget()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: bind)
    }

    private func cancelInput() {
        swaps.cancel()
        windowRecovery.cancel()
        recoveryMenu.clear()
        scratch.cancel()
        cancelGroup()
        drag.cancel()
        seeking = nil
        target = nil
        menuTarget = nil
        menuEpoch = nil
        menuOwner = nil
        rows = []
        spanRows = []
        search = ""
    }

    func resetContext(displayChange: Bool = false) {
        swaps.cancel()
        readerRequestExpired = true
        scratch.hide()
        dismissMarkers()
        cancelInput()
        toastEnd?.cancel()
        toastEnd = nil
        captureChoices = []
        selectedApps = []
        toast?.orderOut(nil)
        reader.close()
        refitJob?.cancel()
        port.invalidate()
        if displayChange {
            windowRecovery.screenChanged(port)
        } else {
            windowRecovery.reset()
        }
        let epoch = port.epoch
        do {
            try workspace.invalidate(generation: epoch)
        } catch {
            // A notification can interrupt a synchronous action. Its old handles are
            // already gone. Let it unwind before clearing the matching workspace epoch.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.port.epoch == epoch, self.workspace.generation < epoch else { return }
                do { try self.workspace.invalidate(generation: epoch) } catch { self.report("Reopen Workspace.") }
            }
        }
        refresh()
        if controls?.isVisible == true { positionControls() }
    }

    func refresh() {
        trusted = port.consoleActive && AX.permitted
        watchBursts()
        do {
            let pair = try port.context().pair
            match =
                "Main screen and ScreenPad paired · \(Int(pair.lower.visible.width)) × \(Int(pair.lower.visible.height)) usable points below"
            paired = true
            settled = pair
            if fitted.isEmpty { fitted[0] = pair.work(.lower) }
        } catch {
            paired = false
            settled = nil
            match = (error as? WorkspaceFailure)?.guidance ?? "Check display pairing."
        }
        windowRecovery.observe(port, paired: paired)
        _ = mapTouch(try? port.context().pair)
        positionRail()
        updateInputs()
    }

    func report(_ text: String, banner: Bool = false) {
        status = text
        guard port.consoleActive else { return }
        if let element = (controls?.isKeyWindow == true ? controls as AnyObject? : statusItem?.button as AnyObject?) {
            NSAccessibility.post(
                element: element, notification: .announcementRequested,
                userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        guard banner, let screen = NSScreen.screens.first else { return }
        toastEnd?.cancel()
        toast?.orderOut(nil)
        let area = screen.visibleFrame
        guard area.width >= 180, area.height >= 100 else { return }
        let width = min(430, area.width - 20)
        let rect = NSRect(x: area.midX - width / 2, y: area.maxY - 94, width: width, height: 76)
        let content = Text(text).font(.body.weight(.medium)).multilineTextAlignment(.center)
            .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial).cornerRadius(14)
        let panel = UtilityPanel(frame: rect, interactive: false, view: content)
        panel.orderFrontRegardless()
        toast = panel
        let end = DispatchWorkItem { [weak self] in
            self?.toast?.orderOut(nil)
            self?.toast = nil
        }
        toastEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: end)
    }

    func fail(_ error: Error) {
        let uncertain = error as? QuickBinding.Unconfirmed
        let reason = (uncertain?.cause ?? error) as? WorkspaceFailure
        let recovery = workspace.lastRecovery
        if trusted && (!port.consoleActive || !AX.permitted) {
            resetContext()
        } else if reason == .secureInput {
            cancelInput()
        }
        if uncertain != nil {
            report("The command may have reached the app. Check the app before trying again.", banner: true)
            return
        }
        var message = reason?.guidance ?? "This action is unavailable."
        if reason == .readback, let detail = port.placementIssue { message = detail }
        if reason == .incompleteRollback, let proof = recovery {
            if proof.cause == .readback, let detail = port.placementIssue {
                message = detail + " Check both displays."
            }
            if proof.verified == proof.attempted, proof.failure == .focusChanged {
                message = "The front window changed. Check focus before moving anything else."
            }
            message += " Verified original positions for \(proof.verified) of \(proof.attempted)."
        }
        report(message, banner: true)
    }

    func move(_ action: LocalAction) {
        if case .swap = action {
            do {
                let ticket = try swaps.prepare(.control)
                try deliverSwap(ticket)
            } catch { fail(error) }
            return
        }
        swaps.cancel()
        cancelGroup()
        port.placementIssue = nil
        defer { port.placementIssue = nil }
        do {
            report(try workspace.perform(action))
        } catch {
            // Nobody asked for this correction. The window stays where it was dropped.
            if case .drop = action, error as? WorkspaceFailure != .incompleteRollback { return }
            fail(error)
        }
    }

    func report(_ result: Outcome) {
        var message = result.moved == 1 ? "Moved one window." : "Moved \(result.moved) windows."
        if result.saved > 0 { message = "Saved positions for \(result.saved) windows in this session." }
        if result == Outcome() { message = "Already in place." }
        if result.skippedCount > 0 {
            let reasons = result.skipped.keys.map(\.label).sorted().joined(separator: ", ")
            message += " Skipped \(result.skippedCount) (\(reasons))."
        }
        report(message, banner: result.skippedCount > 0 || result.moved == 0)
    }

    private func beginCommand() {
        windowRecovery.cancel()
        recoveryMenu.clear()
        cancelGroup()
        seeking = nil
    }

    func deliverSwap(_ ticket: SwapDelivery.Ticket) throws {
        report(try swaps.deliver(ticket, before: beginCommand))
        if case .shortcut = ticket.source { overlay(.swap) }
    }

    func choose(_ action: WorkspaceItem) {
        if action == .swap {
            move(.swap)
            return
        }
        beginCommand()
        if let local = action.local {
            move(local)
            return
        }
        swaps.cancel()
        switch action {
        case .find: showControls(.navigator)
        case .settings: showControls(.recovery)
        case .reader: showControls(.reader)
        case .scratchpad: openScratchpad(lower: false)
        case .groups: showControls(.groups)
        case .keys: showControls(.keys)
        case .bar, .compact:
            if action == .compact {
                compact.toggle()
                hidden = false
            } else {
                hidden.toggle()
            }
            target = nil
            showTools = false
            readerRequestExpired = true
            menuTarget = nil
            scratch.hideIfLower()
            saveBar()
            changeRail(hidden ? "Toolbar hidden. No power command was sent." : "Toolbar visible.")
        case .quick:
            showTools.toggle()
            if showTools { bindCommands() } else { target = nil }
        case .quit: NSApp.terminate(nil)
        default: break
        }
    }
}
