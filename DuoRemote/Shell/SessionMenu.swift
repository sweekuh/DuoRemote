import SwiftUI

/// The key bar's trailing accessory: input mode, zoom commands, disconnect.
struct SessionMenu: View {
    @Bindable var session: VNCSession
    let coordinator: SessionCoordinator
    @State private var showLog = false
    @State private var showScrollSpeed = false
    @State private var liveText: LiveTextImage?
    @State private var showCopyIntro = false
    @State private var continueToCopy = false
    @AppStorage("hasSeenCopyTextIntro") private var hasSeenCopyIntro = false
    @AppStorage("autoCompose") private var autoCompose = true
    @State private var showPopupHelp = false
    @State private var showOpenApp = false

    private func openCopyText() {
        if let img = session.visibleSnapshot() { liveText = LiveTextImage(image: img) }
    }

    var body: some View {
        Menu {
            Picker("When I touch the screen", selection: $session.inputMode) {
                Label("Move the pointer", systemImage: "rectangle.and.hand.point.up.left").tag(InputMode.trackpad)
                Label("Click where I touch", systemImage: "hand.tap").tag(InputMode.direct)
            }
            .pickerStyle(.menu)
            Toggle(isOn: $autoCompose) {
                Label("Text box on click into text", systemImage: "character.cursor.ibeam")
            }
            Section {
                if coordinator.canTypeSavedPassword {
                    Button("Type my Mac password", systemImage: "faceid") {
                        Task { await coordinator.typeSavedPassword() }
                    }
                }
                Button(session.dictation.isOn ? "Stop dictation" : "Dictate", systemImage: session.dictation.isOn ? "mic.slash" : "mic") {
                    session.toggleDictation()
                }
                Button("Open an app…", systemImage: "magnifyingglass") { showOpenApp = true }
                Button("Lock the Mac", systemImage: "lock") { session.lockMac() }
            }
            Section {
                Button("Actual pixels", systemImage: "1.magnifyingglass") { session.zoomToActualPixels() }
            }
            Section {
                Button("Copy text from screen", systemImage: "text.viewfinder") {
                    if hasSeenCopyIntro { openCopyText() } else { showCopyIntro = true }
                }
            }
            Section {
                Button("Scroll speed…", systemImage: "arrow.up.and.down.text.horizontal") { showScrollSpeed = true }
                Button("Help with pop-ups", systemImage: "questionmark.circle") { showPopupHelp = true }
                Button("Connection log", systemImage: "list.bullet.rectangle") { showLog = true }
            }
            Section {
                Button("Disconnect", systemImage: "xmark", role: .destructive) { coordinator.disconnect() }
            }
        } label: {
            Label("Session", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .sheet(isPresented: $showLog) { ConnectionLogView(session: session) }
        .sheet(isPresented: $showPopupHelp) { WelcomeSheet(startAt: .popUps) { showPopupHelp = false } }
        .sheet(isPresented: $showScrollSpeed) { ScrollSpeedSheet(session: session, coordinator: coordinator) }
        .sheet(isPresented: $showOpenApp) { OpenAppSheet(session: session) }
        .fullScreenCover(item: $liveText) { LiveTextSheet(image: $0.image) }
        #if DEBUG
        .task {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-copyTextIntro") { showCopyIntro = true }
            if args.contains("-copyTextScreen") { openCopyText() }
        }
        #endif
        .sheet(isPresented: $showCopyIntro, onDismiss: {
            // Present the copy view only once the intro sheet has fully closed.
            if continueToCopy { continueToCopy = false; openCopyText() }
        }) {
            CopyTextIntro(onContinue: {
                hasSeenCopyIntro = true
                continueToCopy = true
                showCopyIntro = false
            }, onCancel: { showCopyIntro = false })
        }
    }
}

/// Recent connection events — e.g. to see whether the Mac sends clipboard messages at all.
struct ConnectionLogView: View {
    let session: VNCSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(session.eventLog.reversed(), id: \.self) { Text($0).font(.caption.monospaced()) }
                .overlay { if session.eventLog.isEmpty { ContentUnavailableView("No events yet", systemImage: "list.bullet") } }
                .navigationTitle("Connection log")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .topBarLeading) {
                        ShareLink(item: session.eventLog.joined(separator: "\n"))
                    }
                    ToolbarItem(placement: .bottomBar) {
                        let reports = Diagnostics.reports()
                        if reports.isEmpty {
                            Text("No crash reports").foregroundStyle(.secondary)
                        } else {
                            ShareLink(items: reports) {
                                Label("Crash reports (\(reports.count))", systemImage: "ladybug")
                            }
                        }
                    }
                }
        }
    }
}

/// Identifiable wrapper so a snapshot can drive `fullScreenCover(item:)`.
struct LiveTextImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// This Mac's scroll speed: follow the global default, or set its own. Applies immediately.
struct ScrollSpeedSheet: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var custom = false
    @State private var speed = VNCSession.defaultScrollSpeed

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use the default (\(VNCSession.globalScrollSpeed, format: .number.precision(.fractionLength(1)))×)", isOn: Binding(
                        get: { !custom },
                        set: { custom = !$0; apply() }))
                    if custom {
                        VStack(alignment: .leading) {
                            Text("\(speed, format: .number.precision(.fractionLength(2)))×").font(.title3.monospacedDigit())
                            Slider(value: $speed, in: 1...5, step: 0.25) { _ in apply() }
                        }
                    }
                } footer: {
                    Text("Applies straight away and is remembered for \(coordinator.activeHost?.name ?? "this Mac"). The default is in Settings: the gear on the main screen.")
                }
            }
            .navigationTitle("Scroll speed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                custom = session.scrollSpeedOverride != nil
                speed = session.scrollSpeedOverride ?? VNCSession.globalScrollSpeed
            }
        }
        .presentationDetents([.medium])
    }

    private func apply() { coordinator.setScrollSpeed(custom ? speed : nil) }
}

/// Opens an app on the Mac with Spotlight. Recent names are kept on this device only.
struct OpenAppSheet: View {
    let session: VNCSession
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool
    /// Newline-separated, most recent first.
    @AppStorage("recentApps") private var recentApps = ""

    private static let suggestions = ["System Settings", "Activity Monitor", "Terminal", "Safari", "Finder"]
    private var recents: [String] { recentApps.split(separator: "\n").map(String.init) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("App name", text: $name, prompt: Text("Safari, Terminal, System Settings…"))
                        .focused($focused)
                        .submitLabel(.go)
                        .autocorrectionDisabled()
                        .onSubmit(open)
                } footer: {
                    Text("Opens it on the Mac with Spotlight (Command-Space). This takes control of the Mac.")
                }
                Section(recents.isEmpty ? "Suggestions" : "Recent") {
                    ForEach(recents.isEmpty ? Self.suggestions : recents, id: \.self) { app in
                        Button(app) {
                            name = app
                            open()
                        }
                    }
                }
            }
            .navigationTitle("Open an App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open", action: open).disabled(SpotlightText.query(name).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private func open() {
        let app = SpotlightText.query(name)
        guard !app.isEmpty else { return }
        recentApps = ([app] + recents.filter { $0.caseInsensitiveCompare(app) != .orderedSame }).prefix(6).joined(separator: "\n")
        dismiss()
        Task { await session.openApp(named: app) }
    }
}
