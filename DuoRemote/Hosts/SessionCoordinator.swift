import SwiftUI
import UIKit
import Observation
import LocalAuthentication

/// Reconnect backoff, kept pure so it can be tested.
enum RetryPolicy {
    static let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]

    /// Delay before retry number `attempt` (1-based). `nil` once retries are exhausted.
    static func delay(forAttempt attempt: Int) -> Duration? {
        guard attempt >= 1, attempt <= delays.count else { return nil }
        return delays[attempt - 1]
    }

    /// Whether a failure is worth retrying automatically.
    static func shouldRetry(_ failure: VNCSession.Failure?) -> Bool {
        switch failure {
        case .network, .closedByServer: true
        case .authenticationFailed, .outsideTailscale, .insecureAuthentication, .tailscaleOff, .notFound, nil: false
        }
    }
}

/// Owns the active session and its lifecycle (connect, credentials, background, reconnect).
@Observable
final class SessionCoordinator {
    let store: HostStore
    private(set) var active: VNCSession?
    private(set) var activeHost: Host?
    /// Non-nil → the shell presents `CredentialSheet` for this host.
    var credentialPrompt: Host?
    var liveMicSetupHost: Host?
    @ObservationIgnored private var liveMicRequests: [UUID: Int] = [:]
    /// Set with `credentialPrompt` when the Mac isn't reached through Tailscale: the address it
    /// resolved to, so the sheet can warn before a password is sent there.
    private(set) var outsideTailscaleAddress: String?
    /// Set with `credentialPrompt` when the Mac just refused a sign-in, so the sheet says why it's back.
    private(set) var signInRefused = false
    /// The outside-Tailscale address the refused sign-in had been approved for, for Sign In….
    private var refusedApprovedAddress: String?
    /// The account name the Mac just refused, so the sheet can name it.
    private(set) var refusedUsername: String?
    /// The Mac whose address is being looked up and checked, before anything is sent to it.
    private(set) var lookingUpHostID: UUID?
    /// The open connection goes through Tailscale and this Mac's password is saved: Type my Mac
    /// password is offered.
    private(set) var canTypeSavedPassword = false
    /// What confirms it's the owner before the saved password is typed, as this device has it.
    let ownerCheck = OwnerCheck.current()

    private struct Credentials {
        var username: String
        var password: String
        /// An address outside Tailscale the user chose to send these to.
        var approvedAddress: String?
        /// Read from the Keychain rather than typed for this connection.
        var saved = false
        /// Typed for this connection with Remember on: it's now the saved one too.
        var remembered = false
    }

    // Everything below is bookkeeping, not UI state.
    @ObservationIgnored private var sessions: [UUID: VNCSession] = [:]
    @ObservationIgnored private var credentials: Credentials?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryAttempt = 0
    @ObservationIgnored private var phase: ScenePhase = .active
    @ObservationIgnored private var resumeHost: Host?
    @ObservationIgnored private var observationGeneration = 0
    /// Macs that refused their saved password: it isn't sent again (each refusal makes the Mac
    /// wait longer) until a password typed in the sign-in sheet gets in.
    @ObservationIgnored private var refusedSaved: Set<UUID> = []
    /// The open connection was checked to go through Tailscale before it started.
    @ObservationIgnored private var activeOverTailscale = false
    @ObservationIgnored private var activeCheckedAddress: String?
    /// Face ID or the typing is under way: a second tap doesn't type it twice.
    @ObservationIgnored private var typingPassword = false

    /// Where the saved password may be typed: macOS asking for it, nowhere else.
    enum PasswordTarget {
        /// A dialog the card is offering, in macOS's own words for its password prompts.
        case dialog(Popup)
        /// The Mac's lock screen.
        case lockScreen
    }

    init(store: HostStore) {
        self.store = store
        store.passwordEdited = { [weak self] id in
            self?.refusedSaved.remove(id)
            if self?.activeHost?.id == id { self?.checkSavedPassword() }
        }
    }

    // MARK: Connecting

    /// Connects using the saved username + Keychain password, or asks for them.
    func connect(_ host: Host) {
        retryAttempt = 0
        startConnect(host, given: nil)
    }

    /// Connects with credentials just entered (which may not be saved).
    /// - Parameters:
    ///   - approvedAddress: an address outside Tailscale the user agreed to send them to.
    ///   - remembered: Remember was on, so this is now the saved password.
    func connect(_ host: Host, username: String, password: String, approvedAddress: String? = nil, remembered: Bool = false) {
        retryAttempt = 0
        startConnect(host, given: Credentials(username: username, password: password, approvedAddress: approvedAddress,
                                              remembered: remembered))
    }

    /// Try Again from the shell's disconnected overlay: re-checks the route, keeps a password
    /// typed this session (saved or not). Resets the backoff.
    func retry() {
        guard let host = activeHost else { return }
        retryAttempt = 0
        resumeHost = nil
        startConnect(host, given: credentials)
    }

    /// Shows the sign-in sheet again after a refused sign-in (instead of retrying a password the
    /// Mac just refused: each refused try makes it wait longer).
    func signInAgain() {
        guard let host = activeHost else { return }
        prompt(host, outsideAddress: refusedApprovedAddress, refusedUsername: refusedUsername, refused: true)
    }

    /// Drops the current connection and makes a new one (the screen never arrived).
    func reconnect() {
        guard let host = activeHost else { return }
        retryAttempt = 0
        resumeHost = nil
        startConnect(host, given: credentials, force: true)
    }

    /// Sets (or clears, with nil) the active Mac's scroll speed: applies now and is remembered.
    func setScrollSpeed(_ speed: Double?) {
        active?.scrollSpeedOverride = speed
        guard var host = activeHost.flatMap({ store.host(withID: $0.id) }) else { return }
        host.scrollSpeed = speed
        store.update(host)
        activeHost = host
    }

    /// The user's own keys for the active Mac.
    var shortcuts: [MacShortcut] { activeHost?.shortcuts ?? MacShortcut.starters }

    func setShortcuts(_ shortcuts: [MacShortcut]) {
        guard var host = activeHost.map({ store.host(withID: $0.id) ?? $0 }) else { return }
        host.shortcuts = shortcuts
        store.update(host)   // the demo isn't saved: its keys last as long as it's open
        activeHost = host
    }

    /// User-initiated disconnect.
    func disconnect() {
        cancelTasks()
        observationGeneration += 1
        resumeHost = nil
        credentials = nil
        active?.disconnect()
        // Drop the cached session: it holds the full-resolution framebuffer.
        if let id = activeHost?.id { sessions[id] = nil }
        active = nil
        activeHost = nil
        activeOverTailscale = false
        activeCheckedAddress = nil
        setCanTypeSavedPassword(false)
        updateIdleTimer()
    }

    // MARK: Live microphone

    func liveMicAllowed(for session: VNCSession, hostID: UUID) -> Bool {
        session.canSendInput && liveMicMayContinue(for: session, hostID: hostID)
    }

    /// Once started, a change of the Mac's screen size doesn't end the audio.
    func liveMicMayContinue(for session: VNCSession, hostID: UUID) -> Bool {
        phase == .active && active === session && activeHost?.id == hostID
            && store.host(withID: hostID) != nil && !session.isDemo && activeOverTailscale
            && session.isControlling && !session.dictation.isOn
            && !session.liveMicBlockedByKnownLock
    }

    private func liveMicHelp(for session: VNCSession, hostID: UUID) -> String {
        guard active === session, activeHost?.id == hostID, session.status == .connected, !session.isDemo else {
            return "Connect to this saved Mac first."
        }
        if !activeOverTailscale || activeCheckedAddress == nil { return "Connect to this Mac over Tailscale." }
        if session.liveMicBlockedByKnownLock { return "Unlock the Mac first." }
        if session.dictation.isOn { return "Stop Dictate first." }
        if !session.canSendInput { return "Turn on Control first." }
        return "Return to the active remote screen and try again."
    }

    func hasLiveMicLink(for hostID: UUID) async -> Bool {
        guard let encoded = (try? await store.keychain.get(key: LiveMicDestination.key(for: hostID))) ?? nil,
              let saved = try? JSONDecoder().decode(LiveMicDestination.self, from: Data(encoded.utf8)) else { return false }
        return LiveMicDestination(address: saved.endpoint.absoluteString, token: saved.token) != nil
    }

    func setLiveMicLink(_ link: LiveMicDestination, for hostID: UUID) async -> Bool {
        guard store.host(withID: hostID) != nil,
              let data = try? JSONEncoder().encode(link), let encoded = String(data: data, encoding: .utf8) else {
            return false
        }
        do {
            try await store.keychain.set(encoded, key: LiveMicDestination.key(for: hostID))
            if store.host(withID: hostID) == nil {
                try? await store.keychain.delete(key: LiveMicDestination.key(for: hostID))
                return false
            }
            return true
        } catch { return false }
    }

    func removeLiveMicLink(for hostID: UUID) async -> Bool {
        if activeHost?.id == hostID { active?.liveMic.stop(reason: .pairingRemoved) }
        do {
            try await store.keychain.delete(key: LiveMicDestination.key(for: hostID))
            return true
        } catch { return false }
    }

    func startLiveMic(for session: VNCSession, hostID: UUID,
                      onBlocked: (String) -> Void = { _ in }) async -> Bool {
        let intent = session.liveMic.intentGeneration
        guard liveMicRequests[hostID] != intent, !session.liveMic.isOn else { return false }
        guard liveMicAllowed(for: session, hostID: hostID), let checkedAddress = activeCheckedAddress else {
            onBlocked(liveMicHelp(for: session, hostID: hostID))
            return false
        }
        liveMicRequests[hostID] = intent
        session.voiceStartGeneration = intent
        defer {
            if liveMicRequests[hostID] == intent { liveMicRequests[hostID] = nil }
            if session.voiceStartGeneration == intent { session.voiceStartGeneration = nil }
        }
        session.dictation.cancel()
        await LiveDictation.waitForAudioRelease()
        guard session.liveMic.intentGeneration == intent else { return false }
        let stored = try? await store.keychain.get(key: LiveMicDestination.key(for: hostID))
        guard session.liveMic.intentGeneration == intent else { return false }
        guard liveMicAllowed(for: session, hostID: hostID), activeCheckedAddress == checkedAddress else {
            onBlocked(liveMicHelp(for: session, hostID: hostID))
            return false
        }
        guard let encoded = stored,
              let saved = try? JSONDecoder().decode(LiveMicDestination.self, from: Data(encoded.utf8)),
              let link = LiveMicDestination(address: saved.endpoint.absoluteString, token: saved.token),
              let name = link.endpoint.host else {
            onBlocked("No usable receiver was found for this Mac. Check Receiver settings in Voice.")
            return false
        }
        session.liveMic.start(destination: link) { [weak self, weak session] in
            guard let self, let session, self.liveMicMayContinue(for: session, hostID: hostID) else { return false }
            let route = await Tailnet.route(to: name, port: UInt16(link.endpoint.port ?? 443))
            guard self.liveMicMayContinue(for: session, hostID: hostID) else { return false }
            return route == .tailnet(checkedAddress) && self.activeCheckedAddress == checkedAddress
        } mayCapture: { [weak self, weak session] in
            guard let self, let session else { return false }
            return self.liveMicMayContinue(for: session, hostID: hostID) && self.activeCheckedAddress == checkedAddress
        }
        return true
    }

    // MARK: Typing the saved password

    /// Types this Mac's saved password where macOS asks for it (a password dialog the card
    /// offers, or the lock screen), once Face ID or the passcode confirms it's the owner. Only
    /// over Tailscale, only while that dialog or the lock screen is still showing; never presses
    /// Return. The password is read from the Keychain for this and not kept.
    @discardableResult
    func typeSavedPassword(into target: PasswordTarget) async -> Bool {
        guard !typingPassword else { return false }
        typingPassword = true
        defer { typingPassword = false }
        guard canTypeSavedPassword, let session = active, let host = activeHost, session.status == .connected,
              stillShowing(target, in: session) else { return false }
        if case .lockScreen = target {
            if !session.canSendInput { session.requestControl() }
            session.wakeForTyping()   // the display wakes while Face ID runs
        }
        let context = LAContext()
        let confirmed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                           localizedReason: "Type your password on \u{201C}\(host.name)\u{201D}")) ?? false
        guard confirmed, canTypeSavedPassword, active === session, activeHost?.id == host.id, session.status == .connected,
              stillShowing(target, in: session),
              let password = (try? await store.keychain.password(forHostID: host.id)) ?? nil, !password.isEmpty,
              canTypeSavedPassword, active === session, stillShowing(target, in: session) else {
            if active === session { session.showToast("Not typed", symbol: "xmark.circle") }
            return false
        }
        // Read the Mac's screen once more, just before typing: the answer is moments old.
        switch target {
        case .lockScreen:
            // Only into the lock screen's own field, not behind a screen saver or a sleeping
            // display. It may take a moment to wake after Shift.
            var field = await session.lockFieldShowing()
            for pause in [500, 700] where field != true {
                try? await Task.sleep(for: .milliseconds(pause))
                field = await session.lockFieldShowing()
            }
            guard field == true, canTypeSavedPassword, active === session, activeHost?.id == host.id,
                  stillShowing(target, in: session) else {
                if active === session { session.showToast("Not typed: the Mac's password field isn't showing", symbol: "xmark.circle") }
                return false
            }
        case .dialog(let popup):
            // The same dialog, still the Mac's active window (so the password goes into it, not
            // the window behind), still in macOS's words for its own password.
            let fresh = await session.rereadPopup(popup)
            guard let fresh, fresh.asksForMacPassword, fresh.isActive, !session.holdsSavedPassword(fresh),
                  canTypeSavedPassword, active === session, activeHost?.id == host.id, stillShowing(target, in: session) else {
                if active === session {
                    let text = if let fresh, session.holdsSavedPassword(fresh) {
                        "Already typed: tap the dialog's button to send it."
                    } else if let fresh, !fresh.isActive {
                        "Not typed: the pop-up isn\u{2019}t shown as the Mac\u{2019}s active window. Bring it to the front, then try again."
                    } else {
                        "Not typed: the pop-up changed. Look at the card again."
                    }
                    session.showToast(text, symbol: "xmark.circle")
                }
                return false
            }
        }
        if !session.canSendInput { session.requestControl() }
        guard session.typeRaw(password) else {
            session.showToast("Not typed", symbol: "xmark.circle")
            return false
        }
        if case .lockScreen = target { session.notePasswordTyped(onLockScreen: true) } else { session.notePasswordTyped() }
        return true
    }

    private func stillShowing(_ target: PasswordTarget, in session: VNCSession) -> Bool {
        switch target {
        // As the card shows it now, not when it was first offered.
        case .dialog(let popup):
            session.popup.map { $0.isSame(as: popup) && $0.asksForMacPassword && $0.isActive } ?? false
        case .lockScreen: session.macLocked
        }
    }

    private func setCanTypeSavedPassword(_ value: Bool) {
        canTypeSavedPassword = value
        active?.savedPasswordTypable = value
    }

    private func checkSavedPassword() {
        // Never carried over from another Mac while this one is checked.
        setCanTypeSavedPassword(false)
        guard let host = activeHost, activeOverTailscale else { return }
        Task {
            let saved = (try? await store.keychain.hasPassword(forHostID: host.id)) ?? false
            guard activeHost?.id == host.id else { return }
            setCanTypeSavedPassword(saved && activeOverTailscale)
        }
    }

    /// Every connect, retry and reconnect comes through here, so each one re-checks the route
    /// before a password goes out.
    private func startConnect(_ requested: Host, given: Credentials?, force: Bool = false) {
        active?.liveMic.stop(reason: .sessionEnded)
        cancelTasks()
        let host = store.host(withID: requested.id) ?? requested
        lookingUpHostID = host.id
        connectTask = Task {
            defer { if !Task.isCancelled { lookingUpHostID = nil } }
            let route = await Tailnet.route(to: host.hostname, port: host.port)
            guard !Task.isCancelled else { return }
            // Nothing to send a password to: say why instead of asking for one.
            if !host.allowOutsideTailscale {
                if Tailnet.looksOff(hostname: host.hostname, route: route, tunnelUp: Tailnet.tunnelUp()) {
                    begin(host, credentials: given, address: nil, blocked: .tailscaleOff)
                    return
                }
                if route == .unresolved {
                    begin(host, credentials: given, address: nil, blocked: .notFound(host.hostname))
                    return
                }
            }
            var resolved = given
            let savedWasRefused = refusedSaved.contains(host.id)
            if resolved == nil, !host.username.isEmpty, !savedWasRefused {
                let saved = try? await store.keychain.password(forHostID: host.id)
                if let password = saved ?? nil, !password.isEmpty {
                    resolved = Credentials(username: host.username, password: password, saved: true)
                }
            }
            guard !Task.isCancelled else { return }
            let outside: String? = if case .outside(let address) = route { address } else { nil }
            guard let resolved else {
                if savedWasRefused, given == nil {
                    prompt(host, outsideAddress: outside, refusedUsername: host.username, refused: true)
                } else {
                    prompt(host, outsideAddress: outside)
                }
                return
            }
            if CredentialPolicy.maySend(over: route, allowOutsideTailscale: host.allowOutsideTailscale,
                                        approvedAddress: resolved.approvedAddress) {
                let overTailscale = if case .tailnet = route { true } else { false }
                begin(host, credentials: resolved, address: route.address, force: force, overTailscale: overTailscale)
            } else {
                if activeHost?.id == host.id { active?.block(.outsideTailscale) }
                credentials = nil
                prompt(host, outsideAddress: outside)
            }
        }
    }

    private func prompt(_ host: Host, outsideAddress: String?, refusedUsername: String? = nil, refused: Bool = false) {
        if !refused { refusedApprovedAddress = nil }
        outsideTailscaleAddress = outsideAddress
        signInRefused = refused
        self.refusedUsername = refused ? refusedUsername : nil
        credentialPrompt = host
    }

    /// - Parameters:
    ///   - credentials: nil only with `blocked` (nothing is sent); Try Again then looks them up again.
    ///   - address: the checked address to connect to (nil = let the library resolve the name).
    ///   - blocked: show this failure instead of connecting.
    ///   - force: reconnect even if a connection is up.
    ///   - overTailscale: the route was checked to go through Tailscale.
    private func begin(_ host: Host, credentials: Credentials?, address: String?, blocked: VNCSession.Failure? = nil,
                       force: Bool = false, overTailscale: Bool = false) {
        if let current = active, activeHost?.id != host.id { current.disconnect() }

        let session: VNCSession
        if let existing = sessions[host.id], existing.hostname == host.hostname, existing.port == host.port {
            session = existing
        } else {
            session = VNCSession(hostname: host.hostname, port: host.port)
            sessions[host.id] = session
        }
        session.scrollSpeedOverride = store.host(withID: host.id)?.scrollSpeed ?? host.scrollSpeed

        self.credentials = credentials
        resumeHost = nil
        activeHost = host
        active = session
        activeOverTailscale = overTailscale && blocked == nil
        activeCheckedAddress = activeOverTailscale ? address : nil
        session.skydiveShortcutOnAuthenticatedTailnet = activeOverTailscale && !host.allowOutsideTailscale
        session.signedInWithSavedPassword = credentials.map { $0.saved || $0.remembered } ?? false
        checkSavedPassword()
        observe(session)

        if let blocked {
            session.block(blocked)
        } else if let credentials {
            let underway = session.status == .connecting || session.status == .connected
            if force || !underway {
                session.connect(username: credentials.username, password: credentials.password,
                                address: address, allowOtherAuth: host.allowOutsideTailscale)
            }
        }
        updateIdleTimer()
    }

    // MARK: Status observation

    private func observe(_ session: VNCSession) {
        observationGeneration += 1
        arm(session, generation: observationGeneration)
    }

    /// `withObservationTracking` fires once, so each change re-arms. A stale generation ends the chain.
    private func arm(_ session: VNCSession, generation: Int) {
        withObservationTracking {
            _ = session.status
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == generation, self.active === session else { return }
                self.statusChanged(session.status)
                self.arm(session, generation: generation)
            }
        }
    }

    private func statusChanged(_ status: VNCSession.Status) {
        updateIdleTimer()
        // We disconnect on purpose when backgrounding; don't react to that.
        guard resumeHost == nil else { return }
        switch status {
        case .connected:
            if let id = activeHost?.id { refusedSaved.remove(id) }
            if let id = activeHost?.id, var saved = store.host(withID: id) {
                saved.lastConnected = Date()
                store.update(saved)
            }
            retryAttempt = 0
            retryTask?.cancel()
            retryTask = nil
        case .disconnected(.authenticationFailed?):
            retryTask?.cancel()
            retryTask = nil
            let tried = credentials?.username
            // An address outside Tailscale the user already agreed to: keep it, so the retyped
            // password can go there without asking again.
            let approved = credentials?.approvedAddress
            refusedApprovedAddress = approved
            if credentials?.saved == true, let id = activeHost?.id { refusedSaved.insert(id) }
            credentials = nil
            if let host = activeHost { prompt(host, outsideAddress: approved, refusedUsername: tried, refused: true) }
        case .disconnected(let failure) where RetryPolicy.shouldRetry(failure):
            scheduleRetry()
        default:
            break
        }
    }

    private func scheduleRetry() {
        guard phase == .active else { return }
        retryAttempt += 1
        guard let delay = RetryPolicy.delay(forAttempt: retryAttempt) else { return }
        retryTask?.cancel()
        retryTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, phase == .active, active != nil, let host = activeHost, let credentials else { return }
            retryTask = nil
            startConnect(host, given: credentials)
        }
    }

    // MARK: Scene lifecycle

    func scenePhaseChanged(_ newPhase: ScenePhase) {
        phase = newPhase
        switch newPhase {
        case .background:
            active?.dictation.cancel()
            active?.liveMic.stop(reason: .appBackgrounded)
            active?.cancelVoicePreparation()
            retryTask?.cancel()
            retryTask = nil
            guard let session = active, !session.isDemo, let host = activeHost else { break }
            switch session.status {
            case .connected, .connecting, .disconnected(.network?), .disconnected(.closedByServer?):
                resumeHost = host
                let app = UIApplication.shared
                let task = app.beginBackgroundTask(withName: "vnc-disconnect")
                session.disconnect()
                if task != .invalid { app.endBackgroundTask(task) }
            default:
                break
            }
        case .inactive:
            active?.suspendVoiceInput()
        case .active:
            if let host = resumeHost {
                resumeHost = nil
                retryAttempt = 0
                startConnect(host, given: credentials)
            }
        default:
            break
        }
        updateIdleTimer()
    }

    // MARK: Helpers

    private func cancelTasks() {
        connectTask?.cancel()
        connectTask = nil
        lookingUpHostID = nil
        retryTask?.cancel()
        retryTask = nil
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = active?.status == .connected
    }

    /// Opens a demo session: a built-in test pattern, no network. Lets anyone try the controls
    /// before setting up a Mac.
    func openDemo() {
        // A Mac still being looked up mustn't replace the demo or put a sign-in sheet over it.
        cancelTasks()
        credentialPrompt = nil
        activeHost = Host(name: "Demo", hostname: "demo", username: "")
        activeOverTailscale = false
        activeCheckedAddress = nil
        active = .demo()
        setCanTypeSavedPassword(false)
        updateIdleTimer()
    }
}

#if DEBUG
extension SessionCoordinator {
    /// Design-review screenshots (see DemoState): the sign-in sheet as it appears for real.
    func demoPrompt(_ host: Host, outsideAddress: String? = nil, refusedUsername: String? = nil) {
        prompt(host, outsideAddress: outsideAddress, refusedUsername: refusedUsername, refused: refusedUsername != nil)
    }

    /// A failure screen for a made-up Mac; nothing is sent.
    func demoFailure(_ failure: VNCSession.Failure, on host: Host) {
        begin(host, credentials: nil, address: nil, blocked: failure)
    }
}
#endif

/// How this device confirms it's the owner: Face ID, Touch ID, Optic ID, or the passcode.
struct OwnerCheck {
    let name: String
    let symbol: String

    static func current() -> OwnerCheck {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            return OwnerCheck(name: "your passcode", symbol: "lock.fill")
        }
        switch context.biometryType {
        case .faceID: return OwnerCheck(name: "Face ID", symbol: "faceid")
        case .touchID: return OwnerCheck(name: "Touch ID", symbol: "touchid")
        case .opticID: return OwnerCheck(name: "Optic ID", symbol: "opticid")
        default: return OwnerCheck(name: "your passcode", symbol: "lock.fill")
        }
    }
}
