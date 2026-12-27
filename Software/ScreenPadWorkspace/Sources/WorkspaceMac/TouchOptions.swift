import AppKit
import WorkspaceBridge
import WorkspaceCore

@MainActor
extension Coordinator {
    func installTouchOptions(in menu: NSMenu, online: Bool) {
        let running = touchHelperRunning
        // PanelRoute is an optional separate app. Without it these items have nothing to open.
        guard running || touchHelper != nil || showTouchAtLaunch else { return }
        let touch = menu.addItem(
            withTitle: running ? "PanelRoute is open" : "ScreenPad touch options…",
            action: #selector(openTouchOptions), keyEquivalent: "")
        touch.target = self
        touch.isEnabled = online && !running
        let startup = menu.addItem(
            withTitle: "Start touch automatically", action: #selector(toggleTouchStartup), keyEquivalent: "")
        startup.target = self
        startup.state = showTouchAtLaunch ? .on : .off
        startup.isEnabled = showTouchAtLaunch || (online && touchHelper != nil)
    }

    // PanelRoute owns HID access and the covered check. Process presence
    // alone cannot tell us which mode, if any, the user selected.
    private var touchHelperRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "local.duolink.panelroute").isEmpty
    }

    private var touchHelper: URL? {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let url = folder.appendingPathComponent("PanelRoute.app", isDirectory: true)
        guard url.resolvingSymlinksInPath().path == url.path,
            let helper = Bundle(url: url), helper.bundleIdentifier == "local.duolink.panelroute",
            helper.executableURL?.lastPathComponent == "PanelRoute"
        else { return nil }
        return url
    }

    var showTouchAtLaunch: Bool { UserDefaults.standard.bool(forKey: "showTouchOptionsAtLaunch") }

    @objc private func toggleTouchStartup() {
        UserDefaults.standard.set(!showTouchAtLaunch, forKey: "showTouchOptionsAtLaunch")
    }

    @objc private func openTouchOptions() { openTouch() }

    /// Tell the touchscreen driver where each panel sits, so a tap first moves the cursor there.
    /// Returns false when the installed driver cannot do this.
    func mapTouch(_ pair: DisplayPair?) -> Bool {
        let panels: [(product: Int32, frame: Rect?)] = [(0x2c56, pair?.upper.frame), (0x2c23, pair?.lower.frame)]
        return panels.map { panel in
            let frame = panel.frame ?? Rect(0, 0, 0, 0)
            return SPSetTouchBounds(
                panel.product, Int32(frame.x), Int32(frame.y), Int32(frame.width), Int32(frame.height))
        }.allSatisfy { $0 }
    }

    /// Without the driver setting, PanelRoute routes touch. It ends with the display session. Give it time to
    /// close, then start it again.
    func resumeTouch() {
        guard showTouchAtLaunch, !mapTouch(try? port.context().pair) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.openTouch(["--touchscreen"]) }
    }

    private func openTouch(_ arguments: [String] = []) {
        guard port.consoleActive, (try? port.context()) != nil, !touchHelperRunning else { return }
        guard let url = touchHelper else {
            report("Place PanelRoute.app beside ScreenPadWorkspace.app.", banner: true)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.activates = arguments.isEmpty
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] app, error in
            if app == nil || error != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.report("Could not open PanelRoute. Check the copy beside Workspace.", banner: true)
                }
            }
        }
    }
}
