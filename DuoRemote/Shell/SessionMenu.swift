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
    @State private var showPopupHelp = false
    @State private var showOpenApp = false
    @State private var confirmDisconnect = false

    private func openCopyText() {
        if let img = session.visibleSnapshot() { liveText = LiveTextImage(image: img) }
    }

    var body: some View {
        Menu {
            // The Mac's own actions first, nearest the thumb. Typing the saved password lives on
            // the pop-up and lock cards, where macOS is asking for it.
            Section {
                Button("Open an app…", systemImage: "magnifyingglass") { showOpenApp = true }
                Button("Lock the Mac", systemImage: "lock") { session.lockMac() }
            }
            if !session.isDemo {
                Section {
                    if session.liveMic.isOn {
                        Button("Stop Live Mic", systemImage: "mic.slash", role: .destructive) { session.liveMic.stop() }
                    } else {
                        Button("Live Mic…", systemImage: "waveform") { coordinator.liveMicSetupHost = coordinator.activeHost }
                    }
                }
            }
            Picker("When I touch the screen", selection: $session.inputMode) {
                Label("Move the pointer", systemImage: "rectangle.and.hand.point.up.left").tag(InputMode.trackpad)
                Label("Click where I touch", systemImage: "hand.tap").tag(InputMode.direct)
            }
            .pickerStyle(.menu)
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
                Button("Disconnect", systemImage: "xmark", role: .destructive) { confirmDisconnect = true }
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
        .disconnectConfirmation(isPresented: $confirmDisconnect, coordinator: coordinator)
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

    private static let suggestions = ["Messages", "Mail", "Safari", "System Settings", "Finder"]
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


/// Direct entry in the shared session chrome, without needing to open the session menu.
struct LiveMicControl: View {
    let session: VNCSession
    let coordinator: SessionCoordinator

    private var title: String {
        switch session.liveMic.state {
        case .off, .failed: "Live Mic"
        case .connecting: "Live Mic: Connecting"
        case .live: "Live Mic: Stop"
        }
    }

    var body: some View {
        Button {
            if session.liveMic.isOn { session.liveMic.stop() } else { coordinator.liveMicSetupHost = coordinator.activeHost }
        } label: {
            Label(title, systemImage: session.liveMic.isOn ? "mic.fill" : "waveform")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .foregroundStyle(session.liveMic.state == .live ? Color.red : Color.primary)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("liveMicControl")
        .accessibilityHint(session.liveMic.isOn ? "Stops sending live audio." : "Opens live audio receiver setup for this Mac.")
        #if DEBUG
        .onAppear {
            if session.isDemo && ProcessInfo.processInfo.arguments.contains("-qaLiveMicSetup") { coordinator.liveMicSetupHost = coordinator.activeHost }
        }
        #endif
    }
}

/// A deliberate voice action. The Mac launcher and audio transport are independent.
struct SkydiveLiveMicControl: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    @State private var busy = false

    var body: some View {
        Button {
            guard let host = coordinator.activeHost, !busy else { return }
            busy = true
            Task {
                defer { busy = false }
                let started = await coordinator.startLiveMic(for: session, hostID: host.id, openingSkydive: true)
                if !started {
                    session.showToast("Skydive Live Mic couldn’t start. Set up the receiver under Live Mic and check Control.", symbol: "waveform")
                }
            }
        } label: {
            Label("Skydive + Live Mic", systemImage: "waveform")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("skydiveLiveMicControl")
        .accessibilityHint("Opens the Mac’s Skydive shortcut and starts forwarding live audio. Choose Voice in Skydive.")
        .disabled(busy || !session.skydiveShortcutOnAuthenticatedTailnet || !session.canSendInput
                  || session.typingBlockedReason != nil || session.liveMic.isOn || session.dictation.isOn)
    }
}

/// Setup belongs to the saved Mac, not to the screen-sharing session.
struct LiveMicSheet: View {
    let coordinator: SessionCoordinator
    let host: Host
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint: String
    @State private var token = ""
    @State private var saved = false
    @State private var loading = true
    @State private var editingAddress: Bool
    @State private var busy = false
    @State private var problem: String?

    init(coordinator: SessionCoordinator, host: Host) {
        self.coordinator = coordinator
        self.host = host
        let configured = Bundle.main.object(forInfoDictionaryKey: "DuoLiveMicDefaultHost") as? String
        let suggested = LiveMicDestination.suggestedAddress(hostname: host.hostname, configuredHost: configured)
        _endpoint = State(initialValue: suggested)
        _editingAddress = State(initialValue: suggested.isEmpty)
    }

    private var link: LiveMicDestination? { LiveMicDestination(address: endpoint, token: token) }
    private var controlSession: VNCSession? {
        guard let session = coordinator.active, coordinator.liveMicAllowed(for: session, hostID: host.id) else { return nil }
        return session
    }

    var body: some View {
        NavigationStack {
            Form {
                if loading {
                    ProgressView("Checking saved receiver…")
                } else if saved {
                    Section("Receiver saved") {
                        Label("Ready for \(host.name)", systemImage: "checkmark.circle")
                        if let session = controlSession {
                            Button("Start Live Mic", systemImage: "mic.fill") {
                                busy = true
                                Task {
                                    let started = await coordinator.startLiveMic(for: session, hostID: host.id)
                                    busy = false
                                    if started { dismiss() } else { problem = "Live Mic couldn’t start for this Mac." }
                                }
                            }
                            .disabled(busy)
                        } else {
                            Text("When you’re ready to talk, connect over Tailscale, tap Control, then tap Skydive + Live Mic.")
                        }
                    }
                    Button("Forget receiver", role: .destructive) {
                        busy = true
                        problem = nil
                        Task {
                            let removed = await coordinator.removeLiveMicLink(for: host.id)
                            busy = false
                            if removed { saved = false } else { problem = "The saved receiver couldn’t be removed." }
                        }
                    }
                    .disabled(busy)
                } else {
                    Section {
                        SecureField("Pairing token from your Mac", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("liveMicPairingToken")
                        PasteButton(payloadType: String.self) { items in
                            if let pasted = items.first { token = pasted; problem = nil }
                        }
                        .accessibilityLabel("Paste pairing token")
                        Button("Save receiver") {
                            guard let link else { return }
                            problem = nil
                            busy = true
                            Task {
                                let stored = await coordinator.setLiveMicLink(link, for: host.id)
                                busy = false
                                if stored { saved = true; token = "" }
                                else { problem = "The receiver couldn’t be saved. Make sure this Mac is still in your list." }
                            }
                        }
                        .disabled(link == nil || busy)
                        .accessibilityIdentifier("liveMicSaveReceiver")
                        if !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && link == nil {
                            Text(LiveMicDestination.receiverURL(endpoint) == nil
                                 ? "Enter the full private wss:// receiver address below."
                                 : "Paste just the pairing token, without the terminal prompt or any other text.")
                                .foregroundStyle(.secondary)
                        }
                    } header: { Text("Pair with \(host.name)") } footer: {
                        Text("You can switch apps to copy your token. No connection or Control session is needed to save it.")
                    }
                    Section("Receiver address") {
                        if editingAddress {
                            TextField("wss://…ts.net/v1/live-mic", text: $endpoint)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("liveMicReceiverAddress")
                        } else {
                            Text(endpoint).font(.footnote)
                            Button("Change address") { editingAddress = true }
                        }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle("Live Mic")
            .accessibilityIdentifier("liveMicSetup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .task {
                saved = await coordinator.hasLiveMicLink(for: host.id)
                loading = false
            }
            .interactiveDismissDisabled(busy)
        }
    }
}
