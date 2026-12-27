import AppKit
import SwiftUI
import WorkspaceBridge
import WorkspaceCore

@MainActor
extension Coordinator {
    func openScratchpad(lower: Bool) {
        guard port.consoleActive else { return }
        guard !SPSecureInput() else { return fail(WorkspaceFailure.secureInput) }
        cancelGroup()
        seeking = nil
        dismissMarkers()
        let epoch = port.epoch
        guard let primary = NSScreen.screens.first else { return fail(WorkspaceFailure.absent) }
        let mainArea = primary.visibleFrame
        var area = mainArea
        var paired: DisplayPair?
        if lower {
            guard let pair = try? port.context().pair else {
                report("Check pairing or open Scratchpad from the menu on the main screen.", banner: true)
                return
            }
            paired = pair
            area = Screens.appKit(pair.work(.lower))
        }
        guard let frame = PageLayout.window(in: Rect(area)) else {
            report("Scratchpad needs more room. Try the main screen from the Workspace menu.", banner: true)
            return
        }
        let opened = scratch.present(
            frame: frame.native, lower: lower,
            placement: {
                guard NSScreen.screens.first?.visibleFrame == mainArea else { return false }
                guard let paired else { return true }
                return (try? self.port.context().pair) == paired && Screens.appKit(paired.work(.lower)) == area
            },
            allowed: { [weak self] in
                self?.port.epoch == epoch && self?.port.consoleActive == true && !SPSecureInput()
            }, recover: { [weak self] in self?.openScratchpad(lower: false) })
        if !opened && !scratch.ready && port.consoleActive && !SPSecureInput() {
            report("Couldn’t place the page. Check the displays and reopen Scratchpad from the menu.", banner: true)
        }
    }
}

struct TouchToolsView: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        Card {
            Label("Scratchpad", systemImage: "pencil.tip").font(.headline)
            Text(
                "Draw with the pointer or keyboard. A pen may appear as a pointer. "
                    + "Line width alone can’t verify pen pressure."
            )
            HStack {
                Button("Main screen") { model.openScratchpad(lower: false) }
                Button("ScreenPad") { model.openScratchpad(lower: true) }.disabled(!model.paired)
            }
            Text("One page in memory. Closing it, sleeping, or switching users erases the page.")
                .font(.callout).foregroundColor(.secondary)
        }
    }
}
