@preconcurrency import RoyalVNCKit
import SwiftUI
import os

/// Asks for a host's account name + password, then connects. When the Mac isn't reached through
/// Tailscale (but Tailscale isn't simply off), it says so first and the password is sent only if
/// the user goes ahead.
struct CredentialSheet: View {
    let host: Host
    let coordinator: SessionCoordinator

    @State private var username: String
    @State private var password = ""
    /// Opt-in: a password is kept only when the user chooses to. On when one is already saved.
    @State private var remember = false
    @State private var rememberTouched = false
    /// Whether a password is saved for this Mac (nil until the Keychain has answered). Nothing in
    /// the Keychain changes before then.
    @State private var hasSaved: Bool?
    private let outsideAddress: String?
    private let refused: Bool
    private let refusedUsername: String?
    private enum Field { case account, password }
    @FocusState private var focus: Field?

    init(host: Host, coordinator: SessionCoordinator) {
        self.host = host
        self.coordinator = coordinator
        outsideAddress = coordinator.outsideTailscaleAddress
        refused = coordinator.signInRefused
        refusedUsername = coordinator.refusedUsername
        _username = State(initialValue: coordinator.refusedUsername ?? host.username)
    }

    private var canConnect: Bool {
        !username.isEmpty && !password.isEmpty && VNCCredentialLimit.fits(username) && VNCCredentialLimit.fits(password)
    }

    private var rememberBinding: Binding<Bool> {
        Binding(get: { remember }, set: { remember = $0; rememberTouched = true })
    }

    var body: some View {
        NavigationStack {
            Form {
                if refused {
                    Section {
                        Label {
                            Text(CredentialText.refused(account: refusedUsername ?? host.username))
                        } icon: {
                            Image(systemName: "lock.trianglebadge.exclamationmark.fill").foregroundStyle(.orange)
                        }
                    } header: {
                        Text("\(host.name) refused the sign-in")
                    }
                }
                Section {
                    // Fillable from iOS Passwords: one tap instead of typing the Mac's password.
                    TextField("Account name", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .account)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        // Return connects, but never to a Mac outside Tailscale: that stays a deliberate tap.
                        .submitLabel(outsideAddress == nil ? .go : .done)
                        .onSubmit { if outsideAddress == nil, canConnect { connect() } }
                } header: {
                    Text("\(host.name) (\(host.hostname))")
                } footer: {
                    if !VNCCredentialLimit.fits(username) || !VNCCredentialLimit.fits(password) {
                        ErrorText(CredentialText.tooLong)
                    } else {
                        Text(CredentialText.accountHint)
                    }
                }
                if let outsideAddress {
                    Section {
                        Label {
                            Text(CredentialText.outside(hostname: host.hostname, address: outsideAddress))
                        } icon: {
                            Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
                        }
                    } header: {
                        Text("Not on Tailscale")
                    }
                }
                Section {
                    Toggle(CredentialText.rememberLabel(AppInfo.device), isOn: rememberBinding)
                } footer: {
                    Text(CredentialText.rememberFooter(AppInfo.device))
                }
                if outsideAddress != nil {
                    // Deliberately not the toolbar's main action: going ahead is the unusual choice.
                    Section {
                        Button("Connect Anyway", role: .destructive, action: connect)
                            .disabled(!canConnect)
                    } footer: {
                        Text("To stop asking for \(host.name), turn on Allow outside Tailscale in Edit Mac.")
                    }
                }
            }
            .navigationTitle("Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { coordinator.credentialPrompt = nil }
                }
                if outsideAddress == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Connect", action: connect)
                            .disabled(!canConnect)
                    }
                }
            }
            .task { await loadSavedState() }
            .onAppear { focus = username.isEmpty ? .account : .password }
        }
    }

    private func loadSavedState() async {
        let saved = (try? await coordinator.store.keychain.password(forHostID: host.id)) ?? nil
        let has = !(saved ?? "").isEmpty
        hasSaved = has
        if !rememberTouched { remember = has }
    }

    private func connect() {
        var target = coordinator.store.host(withID: host.id) ?? host
        if remember { target.username = username }
        coordinator.store.update(target)
        // Forget a saved password only when the user turned Remember off, never by default.
        if remember || hasSaved == true {
            let keychain = coordinator.store.keychain
            let id = target.id
            let secret = remember ? password : nil
            Task {
                do {
                    if let secret {
                        try await keychain.setPassword(secret, forHostID: id)
                    } else {
                        try await keychain.deletePassword(forHostID: id)
                    }
                } catch {
                    Logger.keychain.error("Couldn't update the saved password: \(String(describing: error), privacy: .public)")
                }
            }
        }
        target.username = username
        coordinator.credentialPrompt = nil
        coordinator.connect(target, username: username, password: password, approvedAddress: outsideAddress,
                            remembered: remember)
    }
}

nonisolated enum CredentialText {
    /// The Mac reports only that it refused, not why: a wrong password and an account that isn't
    /// allowed to share the screen look the same from here, so name both.
    static func refused(account: String) -> String {
        let name = account.isEmpty ? "your account" : "“\(account)”"
        return """
        The Mac doesn't say why. Check both:
        1. Password: the login password for \(name), not your Apple Account password. A Mac that \
        logs in automatically still has one.
        2. Access: on the Mac, System Settings → General → Sharing → ⓘ next to Remote Management \
        (or Screen Sharing) → Allow access for: add \(name), with Observe and Control if offered.
        Each refused try makes the Mac wait longer.
        """
    }

    static let accountHint = "The account name and login password you use on the Mac, even if it logs in automatically."

    static func outside(hostname: String, address: String) -> String {
        "\(hostname) isn't reached through Tailscale (it's at \(address)). Anyone on this network could pretend to be your Mac and capture the password you send. Go ahead only if you trust this network."
    }

    static func rememberLabel(_ device: String) -> String { "Remember password on this \(device)" }

    static func rememberFooter(_ device: String) -> String {
        "Off: you're asked each time. On: kept in the Keychain on this \(device) only, and sent automatically only over Tailscale (unless Edit Mac allows otherwise). Over Tailscale it can also be typed into the Mac's password pop-ups and lock screen, with Face ID, when you tap."
    }

    static let tooLong = "Screen Sharing accepts usernames and passwords up to 63 bytes: about 63 letters, fewer with accents or emoji."
}
