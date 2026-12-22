@preconcurrency import RoyalVNCKit
import SwiftUI

/// Esc, Tab, Delete, Return, arrows (what answers a dialog comes first), right click,
/// then ⌘ ⌥ ⌃ ⇧ (sticky), the keyboard toggle and a trailing accessory slot.
/// The modifier and navigation groups are separate views so the shell can split them (e.g. around a fold).
struct KeyBar<Accessory: View>: View {
    let session: VNCSession
    @Binding var keyboardShown: Bool
    let accessory: Accessory

    init(session: VNCSession, keyboardShown: Binding<Bool>, @ViewBuilder accessory: () -> Accessory) {
        self.session = session
        self._keyboardShown = keyboardShown
        self.accessory = accessory()
    }

    @State private var width: CGFloat = 0

    /// Below this width the controls move to a second row so the keys keep the full width.
    private let twoRowWidth: CGFloat = 600

    var body: some View {
        Group {
            if width > 0 && width < twoRowWidth {
                VStack(spacing: 4) {
                    keys
                    // On the narrowest phones the controls scroll rather than run off the edge.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            controls
                        }
                        .padding(.horizontal, 8)
                        ScrollView(.horizontal) {
                            controls.padding(.horizontal, 8)
                        }
                        .scrollIndicators(.hidden)
                        .defaultScrollAnchor(.leading)   // the keyboard and mic keys stay in view
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 8) {
                    keys
                    controls.padding(.trailing, 8)
                }
                .frame(minHeight: 52)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var keys: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    KeyBarNavigationKeys(session: session)
                    KeyBarMouseKeys(session: session)
                    KeyBarModifierKeys(session: session)
                }
                .padding(.horizontal, 8)
            }
        }
        .scrollIndicators(.hidden)
        .fixedSize(horizontal: false, vertical: true)   // a horizontal ScrollView is greedy vertically
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                accessory
            }
        }
    }
}

// MARK: - Groups

/// ⌘ ⌥ ⌃ ⇧. Tap = latch; double-tap = lock; tap again = off.
struct KeyBarModifierKeys: View {
    let session: VNCSession
    @State private var haptic = 0

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Modifier.allCases, id: \.self) { modifier in
                let mode = session.modifiers.mode(of: modifier)
                Button {
                    // While observing a latched modifier would ride on the first click after
                    // Control (a stray ⌃ turns it into a right-click).
                    guard session.canSendInput else { session.noteBlockedInput(); return }
                    haptic += 1
                    session.modifiers.keyTapped(modifier)
                } label: {
                    KeyCap(label: Text(modifier.glyph), state: mode == .locked ? .locked : mode == .latched ? .latched : .off, accent: .key)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(modifier.name)
                .accessibilityValue(mode == .locked ? "Locked" : mode == .latched ? "On" : "Off")
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
    }
}

/// Esc, Tab, Space, Delete, Return, ← ↑ ↓ →. Delete and the arrows repeat while held. Return is kept
/// apart from esc: on a Mac dialog one is the default button, the other Cancel.
struct KeyBarNavigationKeys: View {
    let session: VNCSession

    var body: some View {
        HStack(spacing: 8) {
            RepeatingKey(session: session, key: .escape, repeats: false, name: "Escape") { Text("esc").font(.callout.weight(.medium)) }
            RepeatingKey(session: session, key: .tab, repeats: false, name: "Tab") { Image(systemName: "arrow.right.to.line") }
            // With Keyboard navigation on, Space presses a dialog's outlined button.
            RepeatingKey(session: session, key: .space, repeats: false, name: "Space") { Image(systemName: "space") }
            RepeatingKey(session: session, key: .delete, repeats: true, name: "Delete") { Image(systemName: "delete.left") }
            RepeatingKey(session: session, key: .return, repeats: false, name: "Return") { Image(systemName: "return") }
            RepeatingKey(session: session, key: .leftArrow, repeats: true, name: "Left", accent: .arrow) { Image(systemName: "arrow.left") }
            RepeatingKey(session: session, key: .upArrow, repeats: true, name: "Up", accent: .arrow) { Image(systemName: "arrow.up") }
            RepeatingKey(session: session, key: .downArrow, repeats: true, name: "Down", accent: .arrow) { Image(systemName: "arrow.down") }
            RepeatingKey(session: session, key: .rightArrow, repeats: true, name: "Right", accent: .arrow) { Image(systemName: "arrow.right") }
        }
    }
}

/// Right click at the pointer (as well as the two-finger tap).
struct KeyBarMouseKeys: View {
    let session: VNCSession
    @State private var haptic = 0

    var body: some View {
        HStack(spacing: 8) {
            Button {
                haptic += 1
                session.click(.right)
            } label: {
                KeyCap(label: Image(systemName: "contextualmenu.and.cursorarrow"), state: .off, accent: .nav)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Right click")
        }
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
    }
}

struct KeyBarKeyboardToggle: View {
    @Binding var shown: Bool
    @State private var haptic = 0

    var body: some View {
        Button {
            haptic += 1
            shown.toggle()
        } label: {
            KeyCap(label: Image(systemName: shown ? "keyboard.chevron.compact.down" : "keyboard")
                        .font(.title2)
                        .frame(minWidth: 52, minHeight: 44),
                   state: shown ? .latched : .off, accent: .nav)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
        .accessibilityLabel(shown ? "Hide keyboard" : "Show keyboard")
    }
}

/// Dictate: speak, and each phrase is typed on the Mac. Tap again, or Stop in its bar, to stop.
struct KeyBarDictationToggle: View {
    let session: VNCSession
    @State private var confirmSwitch = false

    var body: some View {
        let on = session.dictation.isOn
        Button {
            if session.liveMic.hasSession || session.voiceStartPending || session.voicePermissionPending { confirmSwitch = true }
            else { session.toggleDictation() }
        } label: {
            KeyCap(label: Text(on ? "Stop" : "Dictate")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .frame(minWidth: 52, minHeight: 44),
                   state: on ? .latched : .off, accent: .nav)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: on)
        .accessibilityLabel(on ? "Stop dictating text" : "Dictate text")
        .accessibilityIdentifier("dictateTextControl")
        .confirmationDialog("Stop Live Mic and use Dictate?", isPresented: $confirmSwitch, titleVisibility: .visible) {
            Button("Stop Live Mic and use Dictate") { session.stopLiveMic(); session.toggleDictation() }
        } message: { Text("Dictate types text on the Mac. It does not talk to Skydive Voice.") }
    }
}

// MARK: - Pieces

private struct KeyCap<Label: View>: View {
    enum KeyState { case off, latched, locked }
    let label: Label
    let state: KeyState
    var accent: SkyAccent = .nav

    var body: some View {
        label
            .font(.title3)
            .foregroundStyle(state == .locked ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .frame(minWidth: 44, minHeight: 44)
            .overlay(alignment: .bottom) {
                if state == .locked {
                    Capsule().fill(.white).frame(width: 18, height: 3).padding(.bottom, 5)
                }
            }
            .glassEffect(glass, in: .rect(cornerRadius: 14))
            .overlay {
                // A light sky-coloured outline; the glass stays the main surface.
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(accent.color.opacity(0.4), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(.rect(cornerRadius: 14))
    }

    private var glass: Glass {
        switch state {
        case .off: .regular.interactive()
        case .latched: .regular.tint(.accentColor.opacity(0.45)).interactive()
        case .locked: .regular.tint(.accentColor).interactive()
        }
    }
}

/// Keys that repeat (Delete, arrows) fire on press-down and repeat while held. The others fire
/// on lift, inside the key, like any button: a swipe along the bar never answers a dialog.
private struct RepeatingKey<Label: View>: View {
    let session: VNCSession
    let key: VNCKeyCode
    let repeats: Bool
    let name: String
    var accent: SkyAccent = .nav
    @ViewBuilder let label: Label
    @State private var repeater = KeyRepeater()
    @State private var haptic = 0

    var body: some View {
        Button {
            guard !repeats else { return }
            if key == .return { session.pressReturnKey() } else { session.press(key) }
        } label: {
            KeyCap(label: label, state: .off, accent: accent)
        }
        .buttonStyle(PressReportingStyle { pressed in
            if pressed {
                haptic += 1
                if repeats { repeater.begin(repeats: true) { [session, key] in session.press(key) } }
            } else {
                repeater.end()
            }
        })
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
        .accessibilityLabel(name)
        .onDisappear { repeater.end() }
    }
}

private struct PressReportingStyle: ButtonStyle {
    let onChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in onChange(pressed) }
    }
}
