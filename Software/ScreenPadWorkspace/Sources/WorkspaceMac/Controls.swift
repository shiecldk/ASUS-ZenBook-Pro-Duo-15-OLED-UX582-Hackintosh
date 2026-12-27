import FanControls
import SwiftUI
import WorkspaceCore

struct Controls: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SectionName.allCases) { section in
                        Button {
                            model.sectionName = section
                            model.status = ""
                            if section == .navigator { model.updateNavigator() }
                            if section == .keys { model.loadApplications() }
                        } label: {
                            Label(section.rawValue, systemImage: section.icon)
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .padding(.horizontal, 10)
                                .foregroundColor(model.sectionName == section ? .white : .primary)
                                .background(model.sectionName == section ? Color.accentColor : Color.clear)
                                .cornerRadius(6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(model.sectionName == section ? .isSelected : [])
                    }
                    Spacer()
                    Label(
                        model.paired ? "Pair online" : "Check pair",
                        systemImage: model.paired ? "checkmark.circle" : "info.circle"
                    )
                    .foregroundColor(.secondary).font(.callout).padding(.horizontal, 8)
                    Button("Quit Workspace") { model.choose(.quit) }.padding(.horizontal, 8)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 160).padding(10).background(.thinMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(model.sectionName.rawValue).font(.title2.bold())
                    Spacer()
                    Button(WorkspaceItem.rescue.label) { model.choose(.rescue) }
                    .disabled(!model.trusted || !model.paired)
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch model.sectionName {
                        case .recovery: RecoveryView(model: model)
                        case .navigator: NavigatorView(model: model)
                        case .groups: GroupView(model: model)
                        case .keys: QuickView(model: model)
                        case .reader: ReaderView(model: model)
                        case .touch: TouchToolsView(model: model)
                        case .fans: FanEditor(pad: model.pad)
                        case .input: InputView(model: model)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
                }
                HStack {
                    Text(model.status).font(.callout).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                        .accessibilityLabel("Status, " + model.status)
                    if model.sectionName == .groups && model.groupActive {
                        Button("Cancel") { model.cancelGroup() }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityLabel("Cancel pending arrangement")
                    }
                }
            }.padding(20)
        }
        .frame(minWidth: 850, minHeight: 320)
    }
}

/// The name shown in Finder, or the identifier when the app is not installed.
func appName(_ bundle: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return bundle }
    let name = FileManager.default.displayName(atPath: url.path)
    return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
}

/// One rounded group, like the ones in System Settings.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) { content }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }
}

private struct RecoveryView: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        if !model.paired && model.port.binding != nil && model.proposal == nil {
            Card { missingWindow }
        }
        Card { displays }
        Card { access }
        Card { recovery }
    }

    @ViewBuilder private var displays: some View {
        Text(model.match).font(.headline)
        Text(
            "First disconnect external monitors. Use an extended desktop with the main screen above the ScreenPad. Confirm both labels on the laptop."
        )
        if model.proposal != nil {
            Toggle("A is on the main screen", isOn: $model.upperConfirmed)
            Toggle("B is on the ScreenPad", isOn: $model.lowerConfirmed)
            HStack {
                Button("Confirm pair") { model.confirmPairing() }
                    .disabled(!model.upperConfirmed || !model.lowerConfirmed)
                    .buttonStyle(.borderedProminent)
                Button("Cancel") { model.dismissMarkers() }.keyboardShortcut(.cancelAction)
            }
        } else {
            HStack {
                Button("Identify displays") { model.beginPairing() }.buttonStyle(.borderedProminent)
                Button("Forget pair") { model.forgetPair() }.disabled(model.port.binding == nil)
                Button("Refresh") { model.refresh() }
            }
        }
    }

    @ViewBuilder private var missingWindow: some View {
        Text("Missing a window after disconnecting?").font(.headline)
        Text(
            "Return to the app with Command-Tab. Choose the window in its Window menu. Open the two-screen menu bar icon and choose Check missing window. Reopen the menu to confirm within 15 seconds."
        )
        Text(
            "If Stage Manager is on, you can’t identify the window, or the check is unavailable, try Zoom in the app’s Window menu or look in Mission Control. If needed, return to the last working display arrangement."
        )
        Button("Close instructions") { model.controls?.performClose(nil) }
    }

    @ViewBuilder private var access: some View {
        Text(model.trusted ? "Accessibility granted" : "Accessibility needed for window actions").font(.headline)
        Text(
            "Workspace reads window positions and changes their size and location. Navigator reads titles while open. Quick Keys can press supported menu items. Workspace also watches for the shortcuts the laptop sends for Fn+F8, F9 and F11, and presses Return on an empty lock screen to start HelloID. Pairing, recovery instructions, and the reader work without this permission."
        )
        if !model.trusted {
            Button("Request Accessibility…") {
                guard model.port.consoleActive else { return }
                AX.requestPermission()
            }
            Text("Review the request in System Settings or System Preferences. Return here and choose Refresh.")
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var recovery: some View {
        HStack {
            Button(model.hidden ? "Show bar" : "Hide bar") { model.choose(.bar) }.disabled(!model.paired)
            Button("Undo last move") { model.choose(.undo) }.disabled(!model.workspace.canUndo || !model.trusted)
        }
        if model.paired {
            Text(
                "Before disconnecting, choose Bring windows to main screen. Use the same action if the ScreenPad is dark but still paired. Hiding the bar leaves power unchanged."
            )
            Button("Check recovery setup") { model.checkRecoverySetup() }.disabled(model.proposal != nil)
            Text(
                "Recovery after a disconnect needs a recent pair. It can move one window at a time on macOS 12 or on macOS 13 with shared Spaces and Stage Manager off."
            )
        } else if model.port.binding == nil {
            Text("Missing a window? Return to the app and try Zoom in its Window menu or check Mission Control.")
        }
        Button("Open scratchpad on main screen") { model.openScratchpad(lower: false) }
    }
}

private struct NavigatorView: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        HStack {
            TextField("Find an app or window", text: $model.search)
            Button("Refresh") { model.updateNavigator() }
        }
        Text("Current Spaces only. Titles clear when you leave Navigator.").foregroundColor(.secondary)
        let rows = model.rows.filter {
            model.search.isEmpty || $0.app.localizedCaseInsensitiveContains(model.search)
                || $0.title.localizedCaseInsensitiveContains(model.search)
        }
        if rows.isEmpty { Text("No matching windows. Check pairing and Accessibility in Recovery.") }
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { row in
                HStack(spacing: 4) {
                    Button {
                        model.navigate(row)
                    } label: {
                        HStack(spacing: 10) {
                            if let icon = row.icon { Image(nsImage: icon).resizable().frame(width: 32, height: 32) }
                            VStack(alignment: .leading) {
                                Text(row.app).font(.headline)
                                if !row.title.isEmpty { Text(row.title).lineLimit(1).foregroundColor(.secondary) }
                            }
                            Spacer()
                            Text(row.panel.name).font(.caption.bold())
                        }.frame(minHeight: 48).padding(.horizontal, 10).contentShape(Rectangle())
                    }
                    let send = row.panel == .upper ? WorkspaceItem.down : .up
                    Button {
                        model.navigate(row, to: row.panel.opposite)
                    } label: {
                        Image(systemName: send.icon).frame(width: 48, height: 48).contentShape(Rectangle())
                    }
                    .help(send.label)
                    .accessibilityLabel("\(send.label), \(row.app)")
                }.buttonStyle(RailButton())
            }
        }
    }
}

private struct InputView: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        Card { shortcuts }
        Card { dragging }
        Card { safeguards }
    }

    @ViewBuilder private var shortcuts: some View {
        Text("Shortcuts").font(.headline)
        Toggle("Use Control + Option + Command shortcuts", isOn: $model.chords)
            .onChange(of: model.chords) { _ in model.saveInputs() }
        Text("Disable matching shortcuts in other apps first. Use the menu bar if another app owns a shortcut.")
        if !model.conflicts.isEmpty {
            Text("Unavailable keys · " + model.conflicts.joined(separator: ", ")).foregroundColor(.orange)
        }
        ForEach(WorkspaceShortcut.allCases, id: \.rawValue) { key in
            HStack {
                Text(key.chord ? "⌃⌥⌘" + key.key : key.key).font(.body.monospaced())
                    .frame(width: 110, alignment: .leading)
                Text(key.action.label)
            }
        }
    }

    @ViewBuilder private var dragging: some View {
        Picker("Drop zones while dragging a window", selection: $model.drags) {
            ForEach(DragZones.allCases, id: \.self) { Text($0.label) }
        }
        .onChange(of: model.drags) { _ in model.saveInputs() }
        Text(
            "Drag a window by its title bar and release it over a zone or the name of the other screen, or flick it there. Release it elsewhere to leave it there. A window dragged out of its zone gets its old size back, even with this off. For this Workspace watches only the mouse."
        )
    }

    @ViewBuilder private var safeguards: some View {
        Button("Touch tools") { model.sectionName = .touch }
        Text("Draw on a temporary page.")
        Text(
            "Keyboard lock, microphone, and phone controls are unavailable here. Use the relevant app or system control. Fn+F10 switches the camera."
        ).foregroundColor(.secondary)
    }
}
