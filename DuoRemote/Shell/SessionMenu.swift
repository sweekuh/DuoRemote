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

    private var otherMacs: [Host] {
        session.isDemo ? [] : coordinator.store.hosts.filter { $0.id != coordinator.activeHost?.id }
    }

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
            if !otherMacs.isEmpty {
                Menu("Switch Mac", systemImage: "arrow.left.arrow.right") {
                    ForEach(otherMacs) { host in
                        Button(host.name, systemImage: host.symbolName) { coordinator.connect(host) }
                    }
                }
            }
            Picker("When I touch the screen", selection: $session.inputMode) {
                Label("Move the pointer", systemImage: "rectangle.and.hand.point.up.left").tag(InputMode.trackpad)
                Label("Click where I touch", systemImage: "hand.tap").tag(InputMode.direct)
            }
            .pickerStyle(.menu)
            Section {
                if HardwareKeyboard.shared.isConnected {
                    Toggle("Full screen", systemImage: "arrow.up.left.and.arrow.down.right", isOn: $session.prefersFullScreen)
                }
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
    var body: some View {
        NavigationStack {
            Form {
                if loading {
                    ProgressView("Checking saved receiver…")
                } else if saved {
                    Section("Receiver saved") {
                        Label("Saved for \(host.name) · not tested", systemImage: "checkmark.circle")
                        Text("Connect over Tailscale, tap Control, then choose the Voice deck. Saving never starts audio.")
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

struct VoiceDeck: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    @State private var paired = false
    @State private var checking = true
    @State private var problem: String?
    @State private var confirmLauncher = false
    @State private var showHelp = false

    private var working: Bool {
        session.liveMic.hasSession || session.voicePermissionPending || session.voiceStartPending || session.voicePreparation.stage == .opening
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Voice to \(coordinator.activeHost?.name ?? "this Mac")").font(.headline)
                        Spacer(minLength: 4)
                        Button("Receiver settings", systemImage: "gearshape") {
                            session.stopLiveMic()
                            coordinator.liveMicSetupHost = coordinator.activeHost
                        }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    Text(status).font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("voiceTransportStatus")
                    Text("Audio input only. Read replies on the Mac screen.")
                        .font(.caption).foregroundStyle(.secondary)
                    if session.liveMic.hasSession {
                        Text("Skydive status unknown. Phone mic mute does not mute Skydive; background listening may still count toward usage.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let notice = session.liveMic.stopNotice {
                        Text(notice).font(.callout)
                        Button("Dismiss notice", action: session.liveMic.dismissStopNotice).frame(minHeight: 44)
                    }
                    if let problem { Text(problem).font(.callout) }
                    if !working { entry }
                    DisclosureGroup(isExpanded: $showHelp) {
                        Text("Mute Voice or stop a task in Skydive on your Mac. \(AppInfo.name) can’t tell if Skydive is listening, even when its window is hidden.")
                            .font(.callout)
                        Text("Phone mic mute closes capture and the audio connection. Unmute reconnects only after your tap and never opens Skydive again. Stop Live Mic ends this forwarding session.")
                            .font(.callout)
                        Text("Select the dedicated virtual input for Skydive on the Mac. Restore any Mac input you deliberately changed when finished.")
                            .font(.callout)
                    } label: {
                        Label("Skydive controls", systemImage: "questionmark.circle").frame(minHeight: 44)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if working {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { captureButtons }
                    VStack(spacing: 8) { captureButtons }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .buttonStyle(.bordered)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("voiceDeck")
        .task(id: coordinator.liveMicSetupHost?.id) {
            if let host = coordinator.activeHost { paired = await coordinator.hasLiveMicLink(for: host.id) }
            checking = false
        }
        .confirmationDialog("Is Control–Space your Skydive shortcut?", isPresented: $confirmLauncher, titleVisibility: .visible) {
            Button("Open Skydive with Control–Space") { prepare(openLauncher: true) }
            Button("I'll open Skydive on the Mac") { prepare(openLauncher: false) }
        } message: {
            Text("This toggles its launcher and may hide an open window. It does not start Voice or the phone microphone.")
        }
    }

    private var status: String {
        if session.dictation.isOn { return "Dictating text · Live Mic off" }
        if session.voiceStartPending { return "Checking receiver…" }
        if session.voicePermissionPending { return "Checking microphone permission · capture off" }
        if session.voicePreparation.stage == .opening { return "Opening Skydive · phone mic off" }
        switch session.liveMic.state {
        case .off: return "Phone microphone off"
        case .connecting where session.liveMic.isResuming: return "Link dropped · reconnecting, phone mic off"
        case .connecting: return "Connecting · phone mic off"
        case .live where !session.liveMic.hasSentAudio: return "Mic on · waiting for the first audio frame"
        case .live: return "Sending iPhone audio to \(coordinator.activeHost?.name ?? "the Mac")"
        case .muted: return "Phone mic muted · audio disconnected"
        case .failed: return "Phone audio stopped"
        }
    }

    @ViewBuilder private var entry: some View {
        if checking {
            ProgressView("Checking saved receiver…")
        } else if session.isDemo {
            Text("Voice needs a saved Mac and a private receiver. The demo never captures audio.").font(.callout)
        } else if !paired {
            Text("Pair this saved Mac’s private receiver before using Voice.").font(.callout)
            Button("Set up receiver") { coordinator.liveMicSetupHost = coordinator.activeHost }.frame(minHeight: 44)
        } else if session.liveMicBlockedByKnownLock {
            Text("Unlock the Mac to use Voice. Audio stays off afterward.").font(.callout)
        } else if !session.canSendInput {
            Text("Tap Control above the Mac screen to use Voice.").font(.callout)
        } else if session.typingBlockedReason != nil {
            Text("Answer the Mac’s pop-up before preparing Voice.").font(.callout)
        } else if session.dictation.isOn {
            Text("Dictate is typing on the Mac. Cancel to discard any unfinished phrase before using Voice.").font(.callout)
            Button("Cancel Dictate", action: session.dictation.cancel).frame(minHeight: 44)
        } else if session.voicePreparation.stage == .ready {
            Text("Select the microphone in Skydive at the top of your Mac screen. Once Skydive is in Voice mode, start Live Mic here.").font(.callout)
            Button("Start Live Mic") { start() }.frame(minHeight: 44).accessibilityIdentifier("startLiveMic")
            Button("Back to Voice options") {
                session.cancelVoicePreparation()
                problem = nil
            }.frame(minHeight: 44)
        } else {
            Text("Open Skydive first. If it’s already listening, choose Live Mic only. Dictate types text.").font(.callout)
            Button("Skydive + Live Mic") { confirmLauncher = true }.frame(minHeight: 44)
                .accessibilityIdentifier("prepareSkydiveVoice")
            Button("Live Mic only") { start() }.frame(minHeight: 44)
        }
    }

    @ViewBuilder private var captureButtons: some View {
        if session.liveMic.state == .live || session.liveMic.state == .muted {
            Button(session.liveMic.state == .muted ? "Unmute phone mic" : "Mute phone mic") {
                if session.liveMic.state == .muted { start() } else { session.liveMic.mute() }
            }
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .accessibilityIdentifier("phoneMicMute")
        }
        Button("Stop Live Mic", systemImage: "stop.fill", role: .destructive) {
            session.stopLiveMic()
            problem = nil
        }
        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
        .accessibilityIdentifier("stopLiveMic")
    }

    private func prepare(openLauncher: Bool) {
        guard !session.dictation.isOn, !working, let ticket = session.voicePreparation.begin() else { return }
        problem = nil
        session.dictation.cancel()
        let intent = session.liveMic.intentGeneration
        Task {
            guard session.voicePreparation.generation == ticket,
                  session.voicePreparation.stage == .opening,
                  session.liveMic.intentGeneration == intent else { return }
            let opened: Bool
            if openLauncher { opened = await session.openSkydiveForLiveMic() }
            else { opened = session.canSendInput && !session.liveMicBlockedByKnownLock }
            guard session.liveMic.intentGeneration == intent, session.voicePreparation.generation == ticket else { return }
            session.voicePreparation.finish(ticket, opened: opened)
            if !opened { problem = "Skydive could not open. Choose Live Mic only to send audio without the shortcut." }
        }
    }

    private func start() {
        guard let host = coordinator.activeHost, !session.voicePermissionPending,
              !session.voiceStartPending, !session.liveMic.isOn, !session.dictation.isOn else { return }
        session.dictation.cancel()
        problem = nil
        let intent = session.liveMic.intentGeneration
        session.voicePermissionGeneration = intent
        Task {
            defer {
                if session.voicePermissionGeneration == intent { session.voicePermissionGeneration = nil }
            }
            guard session.liveMic.intentGeneration == intent else { return }
            let permitted = await session.liveMic.preparePermissionForExplicitStart()
            guard session.liveMic.intentGeneration == intent else { return }
            // Only the system permission prompt can temporarily make the app inactive.
            session.voicePermissionGeneration = nil
            guard permitted else {
                problem = "Allow microphone access in Settings, then tap Start Live Mic again. Nothing was captured."
                return
            }
            _ = await coordinator.startLiveMic(for: session, hostID: host.id) { message in
                guard session.liveMic.intentGeneration == intent, !session.liveMic.isOn else { return }
                problem = message
            }
        }
    }
}

struct CompactAudioStatus: View {
    let session: VNCSession
    let destination: String
    let showVoice: () -> Void

    var body: some View {
        if session.liveMic.hasSession || session.voicePermissionPending || session.voiceStartPending || session.voicePreparation.stage == .opening {
            HStack(spacing: 8) {
                Button(action: showVoice) {
                    Label(session.liveMic.state == .muted ? "Phone mic muted" : session.liveMic.hasSentAudio ? "Audio → \(destination)" : session.liveMic.isResuming ? "Reconnecting audio → \(destination)" : "Preparing audio → \(destination)", systemImage: "mic")
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 44)
                }
                Spacer(minLength: 0)
                Button("Stop Live Mic", role: .destructive, action: session.stopLiveMic)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("stopLiveMic")
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 12)
        } else if session.liveMic.stopNotice != nil, !session.dictation.isOn {
            Button("Phone audio stopped · Details", action: showVoice).frame(minHeight: 44)
                .padding(.horizontal, 12)
        }
    }
}
