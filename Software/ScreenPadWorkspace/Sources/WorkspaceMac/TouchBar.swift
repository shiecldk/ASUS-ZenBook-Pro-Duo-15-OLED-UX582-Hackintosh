import AppKit
import SwiftUI

// macOS draws the Touch Bar of the app in front once it takes one to be attached. There is no public call for
// that. The private ones are looked up by name, and if one is missing the strip has no Touch Bar.
private let framework = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

private func function<T>(_ name: String, as type: T.Type) -> T? {
    dlsym(framework, name).map { unsafeBitCast($0, to: type) }
}

/// Shows the Touch Bar and passes touches on to it.
final class TouchBarView: NSView {
    private typealias Frame =
        @convention(block) (
            CGDisplayStreamFrameStatus, UInt64, IOSurfaceRef?, CGDisplayStreamUpdate?
        ) -> Void

    /// In points.
    static let size = CGSize(width: 1_004, height: 30)

    private let post: (UInt, CGPoint) -> Void
    /// Detaches the Touch Bar. The view stays black after that.
    let stop: () -> Void

    static func attach() -> TouchBarView? {
        // The other style adds an Esc key, which the laptop already has.
        let withoutEscape = 3
        guard #available(macOS 13, *),
            let create = function(
                "DFRTouchBarSimulatorCreate",
                as: (@convention(c) (Int, CFDictionary?, Int) -> Unmanaged<AnyObject>?).self),
            let attached = function(
                "DFRTouchBarSimulatorGetTouchBar", as: (@convention(c) (AnyObject) -> Unmanaged<AnyObject>?).self),
            let watch = function(
                "DFRTouchBarCreateDisplayStream",
                as: (@convention(c) (AnyObject, CFDictionary?, DispatchQueue, @escaping Frame) -> Unmanaged<
                    CGDisplayStream
                >?).self),
            let post = function(
                "DFRTouchBarSimulatorPostEventWithMouseActivity",
                as: (@convention(c) (AnyObject, UInt, CGPoint) -> Bool).self),
            let invalidate = function(
                "DFRTouchBarSimulatorInvalidate", as: (@convention(c) (AnyObject) -> Void).self),
            let simulator = create(withoutEscape, nil, withoutEscape)?.takeRetainedValue()
        else { return nil }
        let picture = CALayer()
        picture.backgroundColor = .black
        // A fade between pictures would hold on to all three surfaces of the stream and lose the last one.
        picture.actions = ["contents": NSNull()]
        guard let bar = attached(simulator)?.takeUnretainedValue(),
            let stream = watch(
                bar, nil, .main,
                { status, _, surface, _ in
                    if status == .frameComplete, let surface { picture.contents = surface }
                })?.takeRetainedValue()
        else {
            invalidate(simulator)
            return nil
        }
        stream.start()
        return TouchBarView(picture, post: { _ = post(simulator, $0, $1) }) {
            stream.stop()
            invalidate(simulator)
        }
    }

    private init(_ picture: CALayer, post: @escaping (UInt, CGPoint) -> Void, stop: @escaping () -> Void) {
        self.post = post
        self.stop = stop
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        layer = picture
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Touch Bar")
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { touch(event) }
    override func mouseDragged(with event: NSEvent) { touch(event) }
    override func mouseUp(with event: NSEvent) { touch(event) }

    private func touch(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let scale = Self.size.width / bounds.width
        post(event.type.rawValue, CGPoint(x: point.x * scale, y: point.y * scale))
    }
}

/// The one Touch Bar moves along when the strip is built anew.
struct TouchBarSlot: NSViewRepresentable {
    // The app's own Coordinator would otherwise be taken for SwiftUI's.
    typealias Coordinator = Void
    let bar: TouchBarView

    func makeNSView(context: NSViewRepresentableContext<Self>) -> NSView { NSView() }

    func updateNSView(_ slot: NSView, context: NSViewRepresentableContext<Self>) {
        guard bar.superview !== slot else { return }
        for old in slot.subviews { old.removeFromSuperview() }
        bar.frame = slot.bounds
        bar.autoresizingMask = [.width, .height]
        slot.addSubview(bar)
    }
}
