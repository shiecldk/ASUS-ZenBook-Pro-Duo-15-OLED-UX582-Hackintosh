import FanControls
import SwiftUI

@main
struct FanControl: App {
    @MainActor
    private final class Delegate: NSObject, NSApplicationDelegate {
        let pad = PadLevel()

        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

        /// The last curve can still be waiting for the one before it.
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            guard pad.isSending else { return .terminateNow }
            answer()
            return .terminateLater
        }

        private func answer() {
            guard pad.isSending else { return NSApp.reply(toApplicationShouldTerminate: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.answer() }
        }
    }

    @NSApplicationDelegateAdaptor private var delegate: Delegate

    var body: some Scene {
        WindowGroup("Fan Control") {
            FanEditor(pad: delegate.pad)
                .padding(20)
                .frame(
                    minWidth: 640, idealWidth: 720, maxWidth: .infinity, minHeight: 500, idealHeight: 580,
                    maxHeight: .infinity, alignment: .top
                )
                .onAppear { delegate.pad.restore() }
        }
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
