import AppKit
import SwiftUI
import WorkspaceBridge
import WorkspaceCore

/// Watches for the shortcuts the firmware types for Fn+F8, F9 and F11. It runs on its own thread, so a busy
/// app never delays typing.
final class BurstTap: Thread {
    private var burst = FnBurst()
    private var pending: CGEvent?
    private var tap: CFMachPort?
    private let run: @Sendable (FnBurst.Action) -> Void

    init(run: @escaping @Sendable (FnBurst.Action) -> Void) {
        self.run = run
        super.init()
        name = "ScreenPadWorkspace.keys"
        qualityOfService = .userInteractive
    }

    override func main() {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp]
        tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: types.reduce(0) { $0 | 1 << $1.rawValue },
            callback: { _, type, event, context in
                let keys = Unmanaged<BurstTap>.fromOpaque(context!).takeUnretainedValue()
                return keys.handle(type, event) ? Unmanaged.passUnretained(event) : nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        // Losing Accessibility access leaves a dead tap. Stop, so the next check can start a new one.
        while !isCancelled && CFMachPortIsValid(tap) { CFRunLoopRunInMode(.defaultMode, 1, false) }
        CFMachPortInvalidate(tap)
    }

    /// Returns false to swallow the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        // Only the hardware has no sending process. This also skips our own replays.
        guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return true }
        let time = Double(event.timestamp) / 1e9
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        var verdict = FnBurst.Verdict.pass
        switch type {
        case .flagsChanged:
            if !flags.isDisjoint(with: [.maskCommand, .maskAlternate]) { burst.modifierPressed(at: time) }
        case .keyDown:
            verdict = burst.keyDown(
                code, win: !flags.isDisjoint(with: [.maskCommand, .maskAlternate]),
                shift: flags.contains(.maskShift), other: flags.contains(.maskControl), at: time)
        case .keyUp: verdict = burst.keyUp(code, at: time)
        default: break
        }
        switch verdict {
        case .pass: return true
        case .drop: return false
        case .hold:
            pending = event.copy()
            let timer = CFRunLoopTimerCreateWithHandler(
                nil, CFAbsoluteTimeGetCurrent() + FnBurst.release + 0.005, 0, 0, 0
            ) { [weak self] _ in
                if self?.burst.expire() == true { self?.replay() }
            }
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
            return false
        case .run(let action):
            pending = nil
            run(action)
            return false
        case .replay:
            replay()
            event.copy()?.post(tap: .cgSessionEventTap)
            return false
        }
    }

    private func replay() {
        pending?.post(tap: .cgSessionEventTap)
        pending = nil
    }
}

/// The blurred, see-through panel macOS puts behind its own volume and brightness indicators.
/// SwiftUI materials only blur what is inside the same window.
struct Glass: NSViewRepresentable {
    // The app's own Coordinator and Context types would otherwise be taken for SwiftUI's.
    typealias Coordinator = Void
    let material: NSVisualEffectView.Material
    let radius: CGFloat

    func makeNSView(context: NSViewRepresentableContext<Glass>) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) {
            NSBezierPath(roundedRect: $0, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        view.maskImage = mask
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: NSViewRepresentableContext<Glass>) {}
}

@MainActor
extension Coordinator {
    private static let camera = DispatchQueue(label: "ScreenPadWorkspace.camera")

    func watchBursts() {
        guard trusted, burstTap?.isFinished != false else { return }
        let tap = BurstTap { action in
            Task { @MainActor in Coordinator.live?.run(action) }
        }
        tap.start()
        burstTap = tap
    }

    func run(_ action: FnBurst.Action) {
        guard port.consoleActive else { return }
        switch action {
        case .displays:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)
        case .lock:
            // Control-Command-Q is the system's own Lock Screen shortcut.
            for down in [true, false] {
                let key = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: down)
                key?.flags = [.maskCommand, .maskControl]
                key?.post(tap: .cgSessionEventTap)
            }
        case .capture:
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app"))
        }
    }

    /// Keys that arrive through the firmware driver.
    func firmwareKey(_ key: Int32) {
        switch Int(key) {
        case Int(SPKeyTouchpad):
            // The touchpad driver needs a moment to switch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                let on = SPTouchpadOn()
                guard on >= 0 else { return }
                self?.overlay(.touchpad(on: on == 1))
            }
        case Int(SPKeyFnLock): overlay(.fnLock(on: true))
        case Int(SPKeyFnUnlock): overlay(.fnLock(on: false))
        case Int(SPKeyAssistant):
            guard port.consoleActive else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Siri.app"))
        case Int(SPKeyCamera): switchCamera()
        default: pad.keyPressed(key)
        }
    }

    private func switchCamera() {
        guard port.consoleActive else { return }
        Self.camera.async {
            let on = SPCameraOn()
            guard on >= 0 else { return }
            let changed = SPSetCamera(on == 0)
            DispatchQueue.main.async { [weak self] in
                guard changed else {
                    self?.overlay(.failed)
                    return
                }
                UserDefaults.standard.set(on == 1, forKey: Keys.cameraOff)
                self?.overlay(.camera(on: on == 0))
            }
        }
    }

    /// A restart or a deep sleep turns the camera back on. Keep it off if that is how the owner left it.
    func restoreCamera() {
        guard UserDefaults.standard.bool(forKey: Keys.cameraOff) else { return }
        Self.camera.asyncAfter(deadline: .now() + 2) {
            // USB may still be starting. An unreadable camera is not an off camera.
            for _ in 0..<5 {
                let on = SPCameraOn()
                if on == 0 || on == 1 && SPSetCamera(false) { return }
                sleep(2)
            }
        }
    }
}
