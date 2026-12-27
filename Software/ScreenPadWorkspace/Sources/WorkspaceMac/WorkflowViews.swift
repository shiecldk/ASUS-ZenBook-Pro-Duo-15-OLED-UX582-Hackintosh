import SwiftUI
import WorkspaceCore

struct GroupView: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        Text(
            "Arrange moves the front eligible window of each running app. Open and arrange waits for all windows and matches linked files. Keep Task Groups in front while you wait."
        )
        HStack {
            TextField("Name this arrangement", text: $model.groupName)
            Button("Choose apps") { model.chooseGroupApps() }
            Button("Save group") { model.captureGroup() }
                .disabled(model.groupName.isEmpty || model.groups.count >= 12)
        }.disabled(!model.paired || !model.trusted || model.groupActive)
        if !model.captureChoices.isEmpty {
            GroupChoices(model: model)
        }
        Text("Groups store bundle identifiers and positions locally. Document links expire on quit.")
            .font(.callout).foregroundColor(.secondary)
        HStack {
            Picker("Wait up to", selection: $model.groupLimit) {
                ForEach(GroupLaunch.Limit.allCases, id: \.self) { limit in
                    Text("\(limit.rawValue) seconds").tag(limit)
                }
            }.fixedSize().disabled(model.groupActive)
            Spacer()
            Button("Undo") { model.choose(.undo) }
                .help("Restore the last window move. Apps and files stay open.")
                .disabled(model.groupActive || !model.workspace.canUndo || !model.paired || !model.trusted)
        }
        ForEach(model.groups + TaskGroup.presets, id: \.name) { group in
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(group.name).font(.headline)
                        Spacer()
                        if model.groups.contains(group) {
                            Button("Remove") { model.removeGroup(group) }.disabled(model.groupActive)
                        }
                    }
                    ForEach(group.slots, id: \.app) { slot in
                        HStack {
                            Text(slot.panel == .upper ? "Main" : "Pad")
                                .font(.caption.bold()).frame(width: 38, alignment: .leading)
                            if let zone = slot.zone {
                                Text(zone.title).font(.caption)
                            }
                            Text(appName(slot.app)).font(.callout).lineLimit(1).help(slot.app)
                            Spacer()
                            if model.groups.contains(group) {
                                PlacementMenu(model: model, group: group, slot: slot)
                            }
                            if model.documentType(for: slot.app) != nil {
                                if model.hasBookmark(for: slot.app, in: group) {
                                    Button("Unlink") { model.removeBookmark(for: slot.app, in: group) }
                                } else {
                                    Button("Link file…") { model.chooseBookmark(for: slot.app, in: group) }
                                }
                            }
                        }.disabled(model.groupActive)
                    }
                    HStack {
                        Button("Arrange") { model.runGroup(group, launch: false) }
                        Button("Open and arrange…") { model.runGroup(group, launch: true) }
                            .buttonStyle(.borderedProminent)
                    }.disabled(!model.paired || !model.trusted || model.groupActive)
                }.padding(6)
            }
        }
    }
}

private struct GroupChoices: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        VStack(alignment: .leading) {
            Text("Choose up to eight apps. Save group records their current positions.")
            ForEach(model.captureChoices, id: \.self) { app in
                Toggle(
                    appName(app),
                    isOn: Binding(
                        get: { model.selectedApps.contains(app) },
                        set: { chosen in
                            if chosen { model.selectedApps.insert(app) } else { model.selectedApps.remove(app) }
                        }
                    )
                )
                .disabled(!model.selectedApps.contains(app) && model.selectedApps.count >= 8)
            }
        }.disabled(model.groupActive)
    }
}

private struct PlacementMenu: View {
    @ObservedObject var model: Coordinator
    let group: TaskGroup
    let slot: Slot
    var body: some View {
        Menu("Place") {
            ForEach(Panel.allCases, id: \.self) { panel in
                Menu(panel.name) {
                    ForEach(Zone.allCases, id: \.self) { zone in
                        Button(zone.title) { model.place(slot.app, in: group, on: panel, zone: zone) }
                    }
                }
            }
        }
        .fixedSize()
        .accessibilityLabel("Change placement for " + appName(slot.app))
        .accessibilityValue(slot.zone?.title ?? "Saved position")
    }
}

struct QuickView: View {
    @ObservedObject var model: Coordinator

    private func choice<T>(_ key: WritableKeyPath<QuickProfile, T>) -> Binding<T> {
        Binding(
            get: { (model.profiles[model.profileBundle] ?? QuickProfile())[keyPath: key] },
            set: { value in
                var profile = model.profiles[model.profileBundle] ?? QuickProfile()
                profile[keyPath: key] = value
                model.saveProfile(profile)
            })
    }

    var body: some View {
        Card { choices }
        Card { safety }
    }

    @ViewBuilder private var choices: some View {
        Text(
            "Choose a running app, then customize two menu actions and one dial. Return to its window and choose Quick Keys on the toolbar or in the menu bar."
        )
        HStack {
            Picker("App", selection: $model.profileBundle) {
                ForEach(model.applications, id: \.self) { bundle in Text(appName(bundle)).tag(bundle) }
            }
            Button("Refresh") { model.loadApplications() }
        }
        if !model.profileBundle.isEmpty {
            Picker("First button", selection: choice(\.first)) { commands }
            Picker("Second button", selection: choice(\.second)) { commands }
            Picker("Dial", selection: choice(\.dial)) {
                ForEach(Dial.allCases, id: \.self) { option in Text(option.rawValue.capitalized).tag(option) }
            }
            Button("Reset this app") { model.saveProfile(QuickProfile()) }
        }
    }

    @ViewBuilder private var safety: some View {
        Text("Command safety").font(.headline)
        Text(
            "Menu paths must match one enabled English command. Undo and Redo may name the last action. A change of focus, a protected field, or secure input stops the action. Rebind to the intended window to continue."
        )
        Text(
            "Drag the dial horizontally for one step or use its minus and plus buttons. A successful menu press only confirms that the app accepted the request."
        )
        .foregroundColor(.secondary)
    }

    var commands: some View {
        ForEach(QuickCommand.allCases, id: \.self) { command in
            Text(command.route.joined(separator: " > ")).tag(command)
        }
    }
}

struct ReaderView: View {
    @ObservedObject var model: Coordinator
    var body: some View {
        Card { reading }
        Card { example }
        Card { assessment }
    }

    @ViewBuilder private var reading: some View {
        Text("Read across the seam").font(.headline)
        Text(
            "Open a local UTF-8 text file up to 1 MiB. Scroll either window or press Page Up or Page Down. Choose Reader again to adjust the text size. Press Escape in the text or close either window to finish."
        )
        if model.readerOpen {
            Picker(
                "Text size",
                selection: Binding(get: { model.reader.textSize }, set: { model.changeReaderSize($0) })
            ) {
                ForEach(ReaderSize.allCases, id: \.self) { size in
                    Text("\(size.rawValue) pt").accessibilityLabel("\(size.rawValue) points").tag(size)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            .disabled(model.choosingText)
            HStack {
                Button("Return to text") { model.returnToReader() }.buttonStyle(.borderedProminent)
                Button("Close both windows") { model.reader.close() }
            }
        } else {
            Button("Choose text file…") { model.openReader() }
                .buttonStyle(.borderedProminent).disabled(!model.paired || model.choosingText)
        }
        Text(
            "Changing displays, sleeping, or switching users closes both windows and clears the text. Spanning other apps across separate Spaces is unavailable."
        )
        .foregroundColor(.secondary)
    }

    @ViewBuilder private var example: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(spacing: 8) {
                diagram(rows: 5)
                diagram(rows: 2)
            }.frame(width: 160).accessibilityHidden(true)
            Text(
                "Both windows use the same text width. The lower window continues the page and stays blank if all the text fits above."
            )
            .frame(maxWidth: 340, alignment: .leading)
        }
    }

    @ViewBuilder private var assessment: some View {
        Text("Other apps").font(.headline)
        Text(
            "Check the current window geometry without stretching windows or changing Spaces. A successful fit still needs a separate trial for each app."
        )
        Button("Assess visible windows") { model.assessSpanning() }
            .disabled(!model.paired || !model.trusted)
        ForEach(Array(model.spanRows.enumerated()), id: \.offset) { row in
            Text(row.element).font(.callout)
        }
    }

    private func diagram(rows: Int) -> some View {
        VStack(spacing: 6) {
            ForEach(0..<rows, id: \.self) { index in
                Capsule().fill(Color.accentColor.opacity(index == rows - 1 ? 0.45 : 0.7)).frame(height: 4)
            }
        }
        .padding(12).background(Color.accentColor.opacity(0.08)).cornerRadius(8)
    }
}
