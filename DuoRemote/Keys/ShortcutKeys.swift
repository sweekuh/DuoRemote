import SwiftUI

/// Opens the user's own keys for this Mac. One key rather than a row of them, so the Mac keeps the space.
struct ShortcutsButton<Face: View>: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    @ViewBuilder let face: Face
    @State private var showKeys = false
    @State private var showEditor = false
    @State private var editNext = false

    var body: some View {
        Button { showKeys = true } label: { face }
            .buttonStyle(.plain)
            .accessibilityLabel("Shortcuts")
            .accessibilityIdentifier("shortcutsButton")
            .popover(isPresented: $showKeys) {
                ShortcutPad(session: session, coordinator: coordinator, close: { showKeys = false },
                            edit: { editNext = true; showKeys = false })
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(Color(white: 0.11))
                    // The editor waits until the popover is gone: iOS shows one at a time.
                    .onDisappear { if editNext { editNext = false; showEditor = true } }
            }
            .sheet(isPresented: $showEditor) { ShortcutsEditor(coordinator: coordinator) }
            #if DEBUG
            .task {
                if ProcessInfo.processInfo.arguments.contains("-shortcutPad") { showKeys = true }
                if ProcessInfo.processInfo.arguments.contains("-shortcutEditor") { showEditor = true }
            }
            #endif
    }
}

private struct ShortcutPad: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    let close: () -> Void
    let edit: () -> Void
    @State private var presses = 0

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Shortcuts").font(.headline)
                Spacer()
                Button("Edit", action: edit).frame(minWidth: 44, minHeight: 44)
            }
            if coordinator.shortcuts.isEmpty {
                Text("No shortcuts yet. Tap Edit to add a key or an app.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
                    ForEach(coordinator.shortcuts) { shortcut in
                        Button {
                            presses += 1
                            session.run(shortcut)
                            // Keys are often pressed again; an app or the lock changes the screen.
                            if shortcut.app != nil || shortcut.locksMac || !session.canSendInput { close() }
                        } label: { cap(shortcut) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(shortcut.title)
                            .accessibilityValue(shortcut.spoken)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(14)
        .frame(width: 320)
        .frame(maxHeight: 340)
        .fixedSize(horizontal: false, vertical: true)
        .sensoryFeedback(.impact(weight: .light), trigger: presses)
        .environment(\.colorScheme, .dark)
    }

    private func cap(_ shortcut: MacShortcut) -> some View {
        VStack(spacing: 3) {
            Text(shortcut.title).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            Group {
                if shortcut.app != nil { Text("Open") } else if !shortcut.label.isEmpty { Text(shortcut.combination) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(Color(white: 0.2), in: .rect(cornerRadius: 12, style: .continuous))
        .contentShape(.rect)
    }
}

/// Add, change, reorder and remove this Mac's shortcuts.
struct ShortcutsEditor: View {
    let coordinator: SessionCoordinator
    @Environment(\.dismiss) private var dismiss

    private var unused: [MacShortcut] {
        MacShortcut.suggestions.filter { s in
            !coordinator.shortcuts.contains { $0.app == nil && $0.modifiers == s.modifiers && $0.key == s.key }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(coordinator.shortcuts) { shortcut in
                        NavigationLink {
                            ShortcutForm(shortcut: shortcut) { changed in
                                coordinator.setShortcuts(coordinator.shortcuts.map { $0.id == changed.id ? changed : $0 })
                            }
                        } label: {
                            LabeledContent(shortcut.title, value: shortcut.app == nil ? shortcut.combination : "Open")
                        }
                    }
                    .onMove { from, to in
                        var all = coordinator.shortcuts
                        all.move(fromOffsets: from, toOffset: to)
                        coordinator.setShortcuts(all)
                    }
                    .onDelete { gone in
                        var all = coordinator.shortcuts
                        all.remove(atOffsets: gone)
                        coordinator.setShortcuts(all)
                    }
                    NavigationLink {
                        ShortcutForm(shortcut: MacShortcut()) { coordinator.setShortcuts(coordinator.shortcuts + [$0]) }
                    } label: { Label("Add a shortcut or app", systemImage: "plus") }
                } footer: {
                    Text("Only for \(coordinator.activeHost?.name ?? "this Mac"). Swipe to delete; touch and hold to move.")
                }
                if !unused.isEmpty {
                    Section("Suggestions") {
                        ForEach(unused) { shortcut in
                            Button {
                                coordinator.setShortcuts(coordinator.shortcuts + [shortcut])
                            } label: {
                                LabeledContent {
                                    HStack { Text(shortcut.combination); Image(systemName: "plus.circle.fill").foregroundStyle(.tint) }
                                } label: { Text(shortcut.title).foregroundStyle(Color.primary) }
                            }
                            .accessibilityHint("Adds it")
                        }
                    }
                }
            }
            .navigationTitle("Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct ShortcutForm: View {
    @State var shortcut: MacShortcut
    let save: (MacShortcut) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var opensApp = false
    @State private var typed = ""
    @State private var special = ""

    var body: some View {
        Form {
            Picker("Kind", selection: $opensApp) {
                Text("Press keys").tag(false)
                Text("Open an app").tag(true)
            }
            .pickerStyle(.segmented)
            if opensApp {
                TextField("App name", text: Binding(get: { shortcut.app ?? "" }, set: { shortcut.app = $0 }),
                          prompt: Text("Safari, Terminal…"))
                    .autocorrectionDisabled()
            } else {
                Section("Hold") {
                    HStack(spacing: 8) {
                        ForEach([Modifier.control, .option, .shift, .command], id: \.self) { m in
                            Toggle(m.glyph, isOn: Binding(get: { shortcut.modifiers.contains(m) }, set: { on in
                                if on { shortcut.modifiers.insert(m) } else { shortcut.modifiers.remove(m) }
                            }))
                            .toggleStyle(.button)
                            .font(.title3)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .accessibilityLabel(m.name)
                        }
                    }
                }
                Section("Then press") {
                    Picker("Key", selection: $special) {
                        Text("A letter or symbol").tag("")
                        ForEach(ShortcutKey.named, id: \.id) { Text($0.spoken).tag($0.id) }
                    }
                    if special.isEmpty {
                        TextField("Letter, number or symbol", text: $typed)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onChange(of: typed) { _, new in
                                if new.count > 1, let last = new.last { typed = String(last) }
                            }
                    }
                }
            }
            Section {
                TextField("Name (optional)", text: $shortcut.label)
            } footer: {
                if result.isUsable { Text(result.spoken) }
            }
        }
        .navigationTitle(result.isUsable ? result.title : "New shortcut")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(result); dismiss() }.disabled(!result.isUsable)
            }
        }
        .onAppear {
            opensApp = shortcut.app != nil
            if ShortcutKey.named.contains(where: { $0.id == shortcut.key }) { special = shortcut.key } else { typed = shortcut.key }
        }
    }

    private var result: MacShortcut {
        var s = shortcut
        s.label = shortcut.label.trimmingCharacters(in: .whitespaces)
        if opensApp {
            s.app = SpotlightText.query(shortcut.app ?? "")
            s.key = ""
            s.modifiers = []
        } else {
            s.app = nil
            s.key = special.isEmpty ? ShortcutKey.typed(typed) ?? "" : special
        }
        return s
    }
}
