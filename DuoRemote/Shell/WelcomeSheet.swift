import SwiftUI

/// Help: what the app is, setup, answering pop-ups, gestures and the plain-words disclaimers.
/// Opened from the hosts screen.
struct WelcomeSheet: View {
    enum Section: Hashable { case top, popUps }
    var startAt: Section = .top
    let onDone: () -> Void

    var body: some View {
        ScrollViewReader { reader in
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                setupCard
                popUpsCard.id(Section.popUps)
                shortcutsCard
                gesturesCard
                securityCard
                Text("Independent project, not affiliated with, sponsored or endorsed by Apple Inc. or Tailscale Inc. Apple, iPhone, iPad, Mac and macOS are trademarks of Apple Inc., registered in the U.S. and other countries and regions. Tailscale is a trademark of Tailscale Inc. Based on DuoRemote (MIT licence). Provided as-is, with no warranty. Use at your own risk, and only with computers you own or are authorised to access.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .frame(maxWidth: 600)
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .onAppear { if startAt != .top { reader.scrollTo(startAt, anchor: .top) } }
        }
        .background { WelcomeBackground() }
        .safeAreaBar(edge: .bottom) {
            Button(action: onDone) {
                Text("Done")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.indigo)
            .frame(maxWidth: 600)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        }
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "macbook.and.iphone")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(LinearGradient(colors: [.indigo, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: .rect(cornerRadius: 20, style: .continuous))
                .accessibilityHidden(true)
            Text("Welcome to \(AppInfo.name)")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("See and control your Mac from your \(AppInfo.device), using the Screen Sharing built into macOS. There is nothing to install on the Mac.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    private var setupCard: some View {
        WelcomeCard(title: "Set up in 3 steps", symbol: "list.number") {
            VStack(alignment: .leading, spacing: 16) {
                step(1, "Let the Mac share its screen", LocalizedStringKey(SetupText.shareScreen))
                step(2, "Connect the two", LocalizedStringKey(SetupText.connect(AppInfo.device)))
                step(3, "Add your Mac", LocalizedStringKey(SetupText.addMac))
            }
        }
    }

    private func step(_ n: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(LinearGradient(colors: [.indigo, .blue], startPoint: .top, endPoint: .bottom), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// What an admin would tell someone answering a Mac's dialogs from a phone.
    private var popUpsCard: some View {
        WelcomeCard(title: "Answering pop-ups", symbol: "macwindow") {
            VStack(alignment: .leading, spacing: 12) {
                point("**Buttons for pop-ups:** when a dialog appears, a picture of it and its buttons show under the Control switch, in the Mac's order. Tap one to click it on the Mac; that takes control if you were only watching. Tap the picture to zoom to the dialog. It reads English button labels, on this \(AppInfo.device) only, and keeps nothing; turn it off in Settings.")
                point("**Return** presses the highlighted (blue) button. **esc** presses Cancel.")
                point("**Password prompts:** tap **Type Mac password** (after Face ID it types the saved one into macOS's own password prompts, when the prompt is the Mac's active window) or **Type password** on the pop-up, or click the password field. Typing is hidden, and iOS Passwords can fill it from the key above the keyboard. Press Return to send it.")
                point("**Tab between buttons:** on the Mac, turn on Keyboard navigation (System Settings → Keyboard). Then **tab** moves between a dialog's buttons and **space** presses the outlined one.")
                point("**Touch ID prompts:** click **Use Password…** first.")
                point("**Keychain prompts:** Allow lets that app in this once. Always Allow stops it asking again.")
                point("**Some approvals may ignore remote clicks,** such as allowing a system extension in Privacy & Security. If a dialog is still open after a tap, the pop-up card says so and offers the key that does the same: **Return** for the highlighted button, **Esc** for Cancel or Don't Allow. If that doesn't work either, it needs someone at the Mac.")
                point("**A Mac with no screen attached:** in System Settings → Energy, turn on Prevent automatic sleeping when the display is off, and Wake for network access. After a restart with FileVault on, the Mac must be unlocked at the Mac before Screen Sharing can connect.")
            }
        }
    }

    /// The ••• menu's shortcuts for things that are slow to do by pointing.
    private var shortcutsCard: some View {
        WelcomeCard(title: "Shortcuts", symbol: "bolt") {
            VStack(alignment: .leading, spacing: 12) {
                point("**Type Mac password:** on a Mac password pop-up or the lock screen card, Face ID types this Mac's saved password into it. You then tap the pop-up's button or Return. Offered only for macOS's own password prompts, when the password is saved and the Mac is reached through Tailscale.")
                point("**Dictate** (the microphone key): speak, and each phrase is typed on the Mac once it's final. Your words become text on this \(AppInfo.device); audio isn't kept. It never presses Return, and stops if a pop-up appears.")
                point("**••• → Open an app…:** opens it on the Mac with Spotlight.")
                point("**••• → Lock the Mac:** locks it right away. The lock card then offers its password.")
            }
        }
    }

    private var gesturesCard: some View {
        WelcomeCard(title: "Gestures", symbol: "hand.tap") {
            VStack(alignment: .leading, spacing: 12) {
                gesture("hand.point.up.left", "Drag", "moves the pointer")
                gesture("hand.tap", "Tap", "clicks where the pointer is")
                gesture("hand.tap.fill", "Two-finger tap", "right-clicks")
                gesture("arrow.up.and.down.and.arrow.left.and.right", "Two-finger drag", "scrolls")
                gesture("hand.draw", "Hold, then drag", "drags")
                gesture("arrow.up.left.and.arrow.down.right", "Pinch", "zooms")
                gesture("hand.raised.fingers.spread", "Three-finger drag", "pans when zoomed in")
                Divider()
                Label {
                    Text("**Small buttons.** The magnifier beside Observing zooms in on the pointer, and back out. Move slowly for finer control; the pointer stays put as you lift.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "plus.magnifyingglass").foregroundStyle(.indigo)
                }
                Label {
                    Text("**Click where I touch** (••• → When I touch the screen): touch and hold to aim, with a magnifier above your finger, then lift to click. Hold still again to drag.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "hand.tap").foregroundStyle(.indigo)
                }
                Divider()
                Label {
                    Text(LocalizedStringKey(SetupText.observeControl))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "eye").foregroundStyle(.indigo)
                }
                Divider()
                Label {
                    Text("**Laptop pose on iPhone Duo.** Fold it halfway: the Mac screen is on top, and a trackpad and keys are below.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "laptopcomputer").foregroundStyle(.indigo)
                }
            }
        }
    }

    private func gesture(_ symbol: String, _ name: LocalizedStringKey, _ effect: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(.indigo)
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(name).font(.subheadline.weight(.semibold))
            Text(effect).font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var securityCard: some View {
        WelcomeCard(title: "Good to know", symbol: "lock.shield") {
            VStack(alignment: .leading, spacing: 12) {
                point("macOS Screen Sharing doesn't encrypt what's on your screen or what you type, beyond the sign-in. Use Tailscale or a network you trust.")
                point("The app can't verify the identity of the Mac it connects to. If you connect outside Tailscale, a fake server on that network could capture the password.")
                point("So a saved password is sent only when your Mac is reached through Tailscale. Anywhere else, the app asks first.")
                point("A password is kept only if you turn on Remember password, and then only in the Keychain on this \(AppInfo.device). Typing it on the Mac needs Face ID or your passcode each time.")
                point("No accounts, no analytics, no servers.")
            }
        }
    }

    private func point(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(.indigo).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private struct WelcomeCard<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: symbol)
                .font(.headline)
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 28, style: .continuous))
    }
}

private struct WelcomeBackground: View {
    var body: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground)
            RadialGradient(colors: [.indigo.opacity(0.30), .clear], center: .topLeading, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [.cyan.opacity(0.18), .clear], center: .topTrailing, startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }
}

/// Setup and help copy shared by the welcome sheet and the empty hosts screen.
nonisolated enum SetupText {
    static let shareScreen = "On your Mac, open System Settings → General → Sharing. Turn on Remote Management (or Screen Sharing), click ⓘ, and add your account under Allow access for."

    static func connect(_ device: String) -> String {
        "Install [Tailscale](https://tailscale.com) on your Mac and \(device) to connect from anywhere, or put both on the same network. With Tailscale, turn on MagicDNS so you can use the name of your Mac instead of its IP address."
    }

    static let addMac = "Tap Add Mac. Use your Mac account name and its login password, even if your Mac logs in automatically."

    static let observeControl = "**Observing, then Controlling.** Every connection starts by only showing the Mac: taps and typing stay on this device, and when zoomed in a drag looks around. Tap Observing at the top of the screen to control the Mac; an orange edge means you're in control."
}
