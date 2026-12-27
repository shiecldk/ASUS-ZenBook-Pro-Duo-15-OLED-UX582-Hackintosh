import Foundation
import WorkspaceBridge
import WorkspaceCore

extension FanMode {
    public init?(_ panel: SPPanel) {
        guard panel.fan >= 0 else { return nil }
        self.init(
            rawValue: panel.fullSpeed ? Self.full.rawValue : panel.custom == 1 ? Self.custom.rawValue : panel.fan)
    }
}

extension FanProfile {
    /// The curve of the user's own that the fans follow now.
    init?(_ panel: SPPanel) {
        guard panel.custom == 1 else { return nil }
        self.init(bytes: withUnsafeBytes(of: panel.curve) { [UInt8]($0) }, base: panel.fan)
    }
}

/// Sends backlight and fan requests off the main thread. While one is in flight, only the newest level and the newest
/// curve wait.
@MainActor
public final class PadLevel: ObservableObject {
    public static let range = 10...255
    public var changed: ((SPPanel) -> Void)?
    public var pressed: ((Int32, SPPanel) -> Void)?
    private let queue = DispatchQueue(label: "ScreenPadWorkspace.level")
    private var next: Int?
    /// The level asked for last, until the panel reports back.
    public private(set) var wanted: Int?
    private var busy = false

    /// What the driver reported last.
    @Published public private(set) var panel: SPPanel?
    /// The curve asked for last, until the driver reports back.
    @Published private(set) var sending: FanProfile?
    /// The driver did not take the last curve.
    @Published private(set) var refused = false
    private var curveBusy = false
    /// Counts the choices of a mode or a curve, to notice a newer one.
    private var requests = 0

    /// What the laptop offers by itself, and the user's own curve if the driver can run one.
    public var modes: [FanMode] { FanMode.builtIn + ((panel?.temperature ?? -1) >= 0 ? [.custom] : []) }

    public init() {}

    public func refresh() {
        guard !busy else { return }
        run { true }
    }

    /// Read the panel after a key the firmware handled. It needs a moment to settle first. The fan key is the driver's
    /// own: what it published is current, while a request could have to wait two seconds for a curve.
    public func keyPressed(_ key: Int32) {
        if Int(key) == Int(SPKeyFan) {
            refused = false
            return report(key, SPLastPanel())
        }
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            let panel = SPReadPanel()
            DispatchQueue.main.async { [weak self] in self?.report(key, panel) }
        }
    }

    private func report(_ key: Int32, _ panel: SPPanel) {
        observe(panel)
        changed?(panel)
        pressed?(key, panel)
    }

    /// Custom means the curve used last, or at first the one of the present mode.
    public func setFan(_ mode: FanMode) {
        guard mode != .custom else {
            return setCurves(saved ?? FanProfile(asus: panel.flatMap(FanMode.init) ?? .standard))
        }
        sending = nil
        requests += 1
        refused = false
        run {
            // Leaving full speed first hands the fans back to the laptop's own control.
            SPSetFanFullSpeed(mode == .full) && (mode == .full || SPSetFanMode(mode.rawValue))
        }
    }

    public func set(_ level: Int) {
        let level = min(max(level, Self.range.lowerBound), Self.range.upperBound)
        wanted = level
        guard !busy else {
            next = level
            return
        }
        run { SPSetPadLevel(Int32(level)) }
    }

    private func run(_ request: @escaping @Sendable () -> Bool, done: (@MainActor (Bool) -> Void)? = nil) {
        busy = true
        queue.async { [weak self] in
            let taken = request()
            let panel = SPReadPanel()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.busy = false
                self.panel = panel
                if let next = self.next {
                    self.next = nil
                    self.set(next)
                } else {
                    self.wanted = nil
                    self.changed?(panel)
                }
                done?(taken)
                self.observe(panel)
            }
        }
    }

    // MARK: Curves

    /// Both apps share these. The driver forgets a curve at every restart.
    private let settings = UserDefaults(suiteName: "local.ux582.fans")

    private var saved: FanProfile? {
        settings?.data(forKey: "curves").flatMap {
            FanProfile(bytes: [UInt8]($0), base: Int32(settings?.integer(forKey: "mode") ?? 0))
        }
    }

    /// Keep what the driver reports, whoever asked for it. The fan key changes the mode as well. A curve that failed is
    /// still the user's choice.
    private func observe(_ panel: SPPanel) {
        self.panel = panel
        if panel.custom >= 0, !refused, sending == nil, settings?.bool(forKey: "custom") != (panel.custom == 1) {
            settings?.set(panel.custom == 1, forKey: "custom")
        }
        if let profile = FanProfile(panel), profile != saved {
            settings?.set(Data(profile.curves.bytes), forKey: "curves")
            settings?.set(profile.base.rawValue, forKey: "mode")
        }
    }

    /// Call once when an app starts. If the fans followed a curve before the restart, set it again, unless something
    /// has asked for a fan mode since then.
    public func restore(tries: Int = 3) {
        let last = requests
        run {
            true
        } done: { [weak self] _ in
            guard let self, self.requests == last, let panel = self.panel, panel.custom < 0,
                self.settings?.bool(forKey: "custom") == true, let saved = self.saved
            else { return }
            if panel.temperature >= 0 {
                self.setCurves(saved)
            } else if tries > 1 {
                // The controller did not answer.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.restore(tries: tries - 1) }
            }
        }
    }

    func setCurves(_ profile: FanProfile) {
        sending = profile
        requests += 1
        refused = false
        if !curveBusy { sendCurves() }
    }

    private func sendCurves(tries: Int = 3) {
        guard let profile = sending else {
            curveBusy = false
            return
        }
        curveBusy = true
        let request = requests
        run {
            (SPReadPanel().fan == profile.base.rawValue || SPSetFanMode(profile.base.rawValue))
                && SPSetFanCurve(profile.curves.bytes)
        } done: { [weak self] taken in
            guard let self else { return }
            // Since then the user drew another one, or chose another mode.
            guard self.requests == request else { return self.sendCurves() }
            if !taken, tries > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.sendCurves(tries: tries - 1)
                }
                return
            }
            self.curveBusy = false
            self.sending = nil
            self.refused = !taken
        }
    }

    /// Whether a request is still on its way. An app that quits has to wait for it.
    public var isSending: Bool { busy || sending != nil }
}
