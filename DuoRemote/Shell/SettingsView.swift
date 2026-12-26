import Speech
import SwiftUI

/// App settings. Values live in UserDefaults; sessions read them when they start.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("defaultInputMode") private var inputMode = InputMode.trackpad.rawValue
    @AppStorage("scrollSpeed") private var scrollSpeed = VNCSession.defaultScrollSpeed
    @AppStorage("invertScroll") private var invertScroll = false
    @AppStorage("autoCompose") private var autoCompose = true
    @AppStorage("popupHelper") private var popupHelper = true
    @AppStorage("effectsEnabled") private var effectsEnabled = true
    @AppStorage("skyTheme") private var skyTheme = true

    @AppStorage("trackingSpeed") private var trackingSpeed = 1.0
    @AppStorage(DictationLanguage.secondKey) private var secondLanguage = ""
    @State private var languages: [String] = []
    @State private var lockRefused = false
    private let owner = OwnerCheck.current()

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Look and feel") {
                    Toggle(isOn: $effectsEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Effects")
                            Text("Highlight the trackpad edge, clicks and pastes").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: $skyTheme) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Follow the sky")
                            Text("Match the colors to your local time of day").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    SkyPreview()
                }

                Section {
                    Picker("When I touch the screen", selection: $inputMode) {
                        Text("Move the pointer").tag(InputMode.trackpad.rawValue)
                        Text("Click where I touch").tag(InputMode.direct.rawValue)
                    }
                    Toggle("Natural scrolling", isOn: Binding(get: { !invertScroll }, set: { invertScroll = !$0 }))
                    VStack(alignment: .leading) {
                        Text("Tracking speed: \(trackingSpeed, format: .number.precision(.fractionLength(0...2)))×")
                        Slider(value: $trackingSpeed, in: 0.5...2, step: 0.25) { Text("Tracking speed") }
                        Text("How far the pointer goes for each finger movement on a trackpad.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading) {
                        Text("Default scroll speed: \(scrollSpeed, format: .number.precision(.fractionLength(1)))×")
                        Slider(value: $scrollSpeed, in: 1...5, step: 0.25)
                        Text("Used for new connections. Each Mac can have its own speed: ••• → Scroll speed while connected.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("Open the text box when you click into text", isOn: $autoCompose)
                    Toggle(isOn: $popupHelper) {
                        Text("Buttons for pop-ups")
                        Text("Show larger buttons for supported Mac dialogs. English labels are read on this \(AppInfo.device). Tapping a button takes control of the Mac.")
                    }
                } header: {
                    Text("Controls")
                } footer: {
                    Text("Natural scrolling moves content with your finger. Scrolling changes apply to the next connection; the switches apply right away.")
                }

                Section {
                    Picker("Second language", selection: $secondLanguage) {
                        Text("None").tag("")
                        ForEach(languages, id: \.self) { Text(DictationLanguage.name($0)).tag($0) }
                    }
                } header: {
                    Text("Dictate")
                } footer: {
                    Text("Dictate uses this \(AppInfo.device)\u{2019}s language. With a second one, a button in the dictation bar switches between them.")
                }

                Section {
                    Toggle("Lock \(AppInfo.name)", isOn: Binding(get: { AppLock.shared.isOn }, set: { on in
                        Task { lockRefused = !(await AppLock.shared.setOn(on)) }
                    }))
                } footer: {
                    Text(lockRefused ? "Not changed: \(owner.name) didn\u{2019}t confirm it\u{2019}s you."
                         : "Asks for \(owner.name) when you open the app or come back to it.")
                }

                Section("Privacy") {
                    Label("Turn on Remember password to save a login in this \(AppInfo.device)’s Keychain.", systemImage: "key.fill")
                    Label("Your screen stays between this \(AppInfo.device) and your Mac.", systemImage: "arrow.left.arrow.right")
                    Label("Dictate and pop-up recognition run on this \(AppInfo.device). Live Mic sends audio to your paired Mac when you start it.", systemImage: "waveform")
                    Label("No \(AppInfo.name) account or usage tracking.", systemImage: "hand.raised.fill")
                }

                Section("About") {
                    HStack(spacing: 12) {
                        TapMark(size: 44)
                        VStack(alignment: .leading) {
                            Text(AppInfo.name).font(.headline)
                            Text("Version \(version)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                }
            }
            .navigationTitle("Settings")
            .task {
                let all = await DictationTranscriber.supportedLocales.map(\.identifier)
                languages = Set(all + (secondLanguage.isEmpty ? [] : [secondLanguage]))
                    .sorted { DictationLanguage.name($0).localizedStandardCompare(DictationLanguage.name($1)) == .orderedAscending }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}

/// A swatch of the current palette and the time of day it follows, e.g. "Afternoon".
private struct SkyPreview: View {
    var body: some View {
        let t = SkyTheme.shared
        HStack(spacing: 12) {
            Capsule()
                .fill(LinearGradient(colors: t.rim, startPoint: .leading, endPoint: .trailing))
                .frame(width: 72, height: 14)
            Text(t.following ? t.phaseName.capitalized : "Fixed neon palette")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Third-party licences, which must ship with every build (Acknowledgements.txt).
private struct AcknowledgementsView: View {
    private let text = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        ScrollView {
            Text(text)
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}
