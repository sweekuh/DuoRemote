@preconcurrency import RoyalVNCKit
import SwiftUI
import UIKit

enum DeckMode: String, CaseIterable { case trackpad, keyboard, voice }

/// Laptop pose (Duo half-open, fold horizontal): the Mac screen on the top half, this deck on
/// the bottom. Trackpad mode: modifiers | trackpad + click buttons | Esc/Tab/arrows.
/// Keyboard mode: a key row, with the system keyboard filling the rest of the deck.
struct LaptopDeck: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    @Binding var mode: DeckMode
    @Binding var keyboardShown: Bool
    @Binding var composeShown: Bool
    var bottomInset: CGFloat = 0
    @State private var touches = TrackpadTouches()
    @State private var confirmDisconnect = false

    var body: some View {
        VStack(spacing: 12) {
            deckContent
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, max(bottomInset, 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { DeckBackground() }
        .environment(\.colorScheme, .dark)
        .animation(.spring(duration: 0.35, bounce: 0.2), value: mode)
        .onChange(of: mode, initial: true) { _, m in
            keyboardShown = (m == .keyboard)
            if m != .keyboard {
                UIApplication.shared.dismissKeyboard()
            }
        }
    }

    @ViewBuilder private var deckContent: some View {
            header
            if mode != .keyboard, session.dictation.state != .off { DictationBar(session: session) }
            if mode == .trackpad {
                trackpadDeck
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else if mode == .voice {
                VoiceDeck(session: session, coordinator: coordinator)
            } else {
                KeyboardDeckTools(session: session, composeShown: $composeShown)
                // Keyboard mode: the keys live in LaptopKeyStrip, above the fold, so the
                // keyboard can't cover them. Only this header stays on the deck.
                Spacer(minLength: 0)
            }
    }

    private var header: some View {
        VStack(spacing: 8) {
            DeckHeader(session: session, coordinator: coordinator, mode: $mode, onSelect: { m in
                keyboardShown = m == .keyboard
            })
            if mode != .voice {
                CompactAudioStatus(session: session, destination: coordinator.activeHost?.name ?? "Mac") { mode = .voice }
            }
        }
    }

    // MARK: Trackpad mode (layout D)

    private var trackpadDeck: some View {
        // Slim modifier column, a full-height trackpad with click zones along its bottom edge,
        // slim keys on the right.
        HStack(spacing: 10) {
            VStack(spacing: 7) {
                ForEach(Modifier.allCases, id: \.self) { m in
                    DeckModifierKey(session: session, modifier: m)
                }
            }
            .frame(width: 58)

            TrackpadPad(session: session, touches: touches)

            VStack(spacing: 7) {
                DeckKey(label: Text("esc").font(.callout.weight(.medium)), accent: .nav) { session.press(.escape) }
                    .frame(height: 44)
                DeckKey(label: Image(systemName: "arrow.right.to.line"), accent: .nav) { session.press(.tab) }
                    .frame(height: 44)
                DeckKey(label: Image(systemName: "delete.left"), repeats: true, accent: .nav) { session.press(.delete) }
                    .frame(height: 44)
                DeckKey(label: Image(systemName: "return"), accent: .nav) { session.pressReturnKey() }
                    .frame(height: 44)
                Spacer(minLength: 0)
                ArrowCluster(session: session)
            }
            .frame(width: 96)
        }
    }
}

/// Laptop keyboard mode: modifiers and keys in a slim strip along the bottom of the screen
/// half, in the gutter above the fold, where the system keyboard can never cover them.
struct LaptopKeyStrip: View {
    let session: VNCSession

    static func columns(for width: CGFloat) -> Int {
        max(1, min(12, Int((max(width - 20, 0) + 5) / 49)))
    }

    static func height(for width: CGFloat) -> CGFloat {
        let rows = (12 + columns(for: width) - 1) / columns(for: width)
        return CGFloat(rows * 44 + (rows - 1) * 5 + 12)
    }

    var body: some View {
        GeometryReader { proxy in
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 5),
                                     count: Self.columns(for: proxy.size.width)), spacing: 5) {
                DeckKey(label: Text("esc"), accent: .nav) { session.press(.escape) }.stripKey()
                DeckKey(label: Image(systemName: "arrow.right.to.line"), accent: .nav) { session.press(.tab) }.stripKey()
                DeckKey(label: Image(systemName: "delete.left"), repeats: true, accent: .nav) { session.press(.delete) }.stripKey()
                DeckKey(label: Image(systemName: "return"), accent: .nav) { session.pressReturnKey() }.stripKey()
                ForEach([("arrow.left", VNCKeyCode.leftArrow), ("arrow.up", .upArrow),
                         ("arrow.down", .downArrow), ("arrow.right", .rightArrow)], id: \.0) { icon, key in
                    DeckKey(label: Image(systemName: icon), repeats: true, accent: .arrow) { session.press(key) }.stripKey()
                }
                ForEach(Modifier.allCases, id: \.self) { m in
                    DeckModifierKey(session: session, modifier: m).stripKey()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(white: 0.1))
        .environment(\.colorScheme, .dark)
    }
}

struct KeyboardDeckTools: View {
    let session: VNCSession
    @Binding var composeShown: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button("Text box", systemImage: "text.bubble") { composeShown.toggle() }
                    .frame(minWidth: 44, minHeight: 44)
                KeyBarDictationToggle(session: session)
                Button("Paste", systemImage: "doc.on.clipboard", action: session.pasteClipboard)
                    .frame(minWidth: 44, minHeight: 44)
                    .pasteBeamSource()
            }
            .buttonStyle(.bordered)
            if session.dictation.state != .off { DictationBar(session: session) }
        }
    }
}

struct DeckHeader: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    @Binding var mode: DeckMode
    var split: FoldSplit? = nil
    var collapse: (() -> Void)? = nil
    var onSelect: (DeckMode) -> Void = { _ in }

    var body: some View {
        Group {
            if let split {
                FoldSplitRow(split: split) {
                    DeckModePicker(mode: $mode, onSelect: onSelect)
                } right: { accessories.frame(maxWidth: .infinity, alignment: .trailing) }
            } else {
                HStack(spacing: 8) {
                    DeckModePicker(mode: $mode, onSelect: onSelect).layoutPriority(1)
                    Spacer(minLength: 0)
                    accessories
                }
            }
        }
        .padding(.horizontal, split == nil ? 8 : 0)
        .padding(.vertical, 4)
    }

    private var accessories: some View {
        HStack(spacing: 4) {
            if let collapse {
                Button("Hide controls", systemImage: "chevron.down", action: collapse)
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
            SessionMenu(session: session, coordinator: coordinator)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Pieces

/// Brushed-dark deck with a faint top highlight, like the palm rest of a dark laptop.
private struct DeckBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.13), Color(white: 0.07)], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.white.opacity(0.08), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.25))
            LinearGradient(colors: [SkyTheme.shared.deckTint, .clear], startPoint: .bottom, endPoint: .top)
            StarField()
        }
        .ignoresSafeArea()
    }
}

/// The trackpad: a glassy recessed surface with a fine edge highlight.
private struct TrackpadPad: View {
    let session: VNCSession
    let touches: TrackpadTouches
    private let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    var body: some View {
        let live = session.canSendInput
        TrackpadSurface(session: session, touches: touches)
            .background {
                shape.fill(Color(red: 0.095, green: 0.1, blue: 0.12))
            }
            .overlay(alignment: .top) {
                Text(live ? "tap to click · two fingers to scroll" : "Observing · touches stay on this \(AppInfo.device)")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.top, 10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottom) {
                // Click zones, like an old MacBook's button: hold one with a thumb while
                // dragging on the pad with the other finger.
                HStack(spacing: 0) {
                    DeckClickZone(session: session, button: .left, title: "click")
                    Rectangle().fill(.white.opacity(0.10)).frame(width: 1).padding(.vertical, 8)
                    DeckClickZone(session: session, button: .right, title: "right click")
                }
                .frame(height: 44)
                .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.10)).frame(height: 1).padding(.horizontal, 12) }
                .opacity(live ? 1 : 0.4)
            }
            .overlay { NeonRim(touches: touches.points, cornerRadius: 20) }
            .clipShape(shape)
    }
}

/// Segmented glass switch with a sliding highlight.
struct DeckModePicker: View {
    @Binding var mode: DeckMode
    var onSelect: (DeckMode) -> Void = { _ in }
    @Namespace private var ns

    var body: some View {
        ViewThatFits(in: .horizontal) {
            segments(compact: false)
            Menu {
                ForEach(DeckMode.allCases, id: \.self) { choice in
                    Button(choice.rawValue.capitalized) { mode = choice; onSelect(choice) }
                }
            } label: {
                Label(mode.rawValue.capitalized, systemImage: "chevron.up.chevron.down")
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .sensoryFeedback(.selection, trigger: mode)
    }

    private func segments(compact: Bool) -> some View {
        HStack(spacing: 2) {
            segment(.trackpad, "Trackpad", "rectangle.and.hand.point.up.left", compact)
            segment(.keyboard, "Keyboard", "keyboard", compact)
            segment(.voice, "Voice", "waveform", compact)
        }
    }

    private func segment(_ m: DeckMode, _ title: String, _ icon: String, _ compact: Bool) -> some View {
        Button {
            mode = m
            onSelect(m)
        } label: {
            Group {
                if compact { Image(systemName: icon) } else { Text(title).fixedSize() }
            }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(mode == m ? .primary : .secondary)
                .background {
                    if mode == m {
                        Capsule().fill(.white.opacity(0.16)).matchedGeometryEffect(id: "seg", in: ns)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == m ? .isSelected : [])
        .accessibilityIdentifier("deckMode.\(m.rawValue)")
    }
}

private extension View {
    func stripKey() -> some View { frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, maxHeight: 44) }
}

/// A key on the deck: glass, pressable, optional auto-repeat while held. Repeating keys fire on
/// press-down; the others on lift inside the key. Any end of the touch, a cancel included (a call,
/// Notification Center), lets the key up.
private struct DeckKey<Label: View>: View {
    let label: Label
    var repeats = false
    var tint: Color? = nil
    var accent: SkyAccent? = nil
    var glow: ModifierState.Mode? = nil
    let action: () -> Void
    @GestureState private var pressed = false
    @State private var size: CGSize = .zero
    @State private var repeater = KeyRepeater()

    init(label: Label, repeats: Bool = false, tint: Color? = nil, accent: SkyAccent? = nil,
         glow: ModifierState.Mode? = nil, action: @escaping () -> Void) {
        self.label = label
        self.repeats = repeats
        self.tint = tint
        self.accent = accent
        self.glow = glow
        self.action = action
    }

    var body: some View {
        label
            .font(.title3)
            // Dark face with a sky-coloured outline and label.
            .foregroundStyle(accent?.color ?? SkyTheme.shared.labelColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 34)
            .background {
                let face = RoundedRectangle(cornerRadius: 12, style: .continuous)
                ZStack {
                    face.fill(Color(red: 0.075, green: 0.08, blue: 0.095))
                    if let tint { face.fill(tint.opacity(pressed ? 0.45 : 0.3)) }
                    if pressed { face.fill((accent?.color ?? .white).opacity(0.22)) }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder((accent?.color ?? .white).opacity(accent == nil ? 0.18 : 0.85), lineWidth: 1.5)
                    .shadow(color: (accent?.color ?? .clear).opacity(0.45), radius: 4)
                    .allowsHitTesting(false)
            }
            .overlay {
                if let accent, let glow, glow != .off {
                    ModifierGlow(locked: glow == .locked, color: accent.color)
                }
            }
            .scaleEffect(pressed ? 0.94 : 1)
            .animation(.spring(duration: 0.18), value: pressed)
            .contentShape(.rect)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($pressed) { _, state, _ in state = true }
                .onEnded { value in
                    let inside = CGRect(origin: .zero, size: size).insetBy(dx: -8, dy: -8).contains(value.location)
                    if !repeats, inside { action() }
                })
            .onChange(of: pressed) { _, down in
                if down, repeats { repeater.begin(repeats: true, action) } else { repeater.end() }
            }
            .onDisappear { repeater.end() }
            .sensoryFeedback(.impact(weight: .light), trigger: pressed) { _, new in new }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// ⌘ ⌥ ⌃ ⇧ — tap to latch, double-tap to lock, tap again to release. Lit when active.
private struct DeckModifierKey: View {
    let session: VNCSession
    let modifier: Modifier

    var body: some View {
        let state = session.modifiers.mode(of: modifier)
        DeckKey(label: Text(modifier.glyph).font(.title2), tint: state == .off ? nil : SkyTheme.shared.keyAccent.opacity(0.35),
                accent: .key, glow: state) {
            guard session.canSendInput else { session.noteBlockedInput(); return }
            session.modifiers.keyTapped(modifier)
        }
        .accessibilityLabel(modifier.name)
        .accessibilityValue(state == .locked ? "Locked" : state == .latched ? "On" : "Off")
        .overlay(alignment: .bottom) {
            if state == .locked {
                Capsule().fill(.white).frame(width: 16, height: 3).padding(.bottom, 5).allowsHitTesting(false)
            }
        }
    }
}

/// A click zone along the trackpad's bottom edge: press = mouse button down, release = up.
private struct DeckClickZone: View {
    let session: VNCSession
    let button: VNCMouseButton
    let title: String
    /// Resets on any end of the touch, a cancel included, so the button always comes back up.
    @GestureState private var down = false

    var body: some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(SkyTheme.shared.navAccent.opacity(down ? 1 : 0.75))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if down { Rectangle().fill(SkyTheme.shared.navAccent.opacity(0.18)) } }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).updating($down) { _, state, _ in state = true })
            .onChange(of: down) { _, isDown in
                if isDown {
                    session.buttonDown(button)
                    session.display?.viewportDidChange()
                } else {
                    session.buttonUp(button)
                }
            }
            .onDisappear { if down { session.buttonUp(button) } }
            .sensoryFeedback(.impact(weight: .medium), trigger: down)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                session.buttonDown(button)
                session.buttonUp(button)
            }
    }
}

/// Inverted-T arrow keys, like a laptop.
private struct ArrowCluster: View {
    let session: VNCSession

    var body: some View {
        VStack(spacing: 6) {
            DeckKey(label: Image(systemName: "arrowtriangle.up.fill").font(.caption), repeats: true, accent: .arrow) { session.press(.upArrow) }
                .frame(width: 38)
            HStack(spacing: 6) {
                DeckKey(label: Image(systemName: "arrowtriangle.left.fill").font(.caption), repeats: true, accent: .arrow) { session.press(.leftArrow) }
                DeckKey(label: Image(systemName: "arrowtriangle.down.fill").font(.caption), repeats: true, accent: .arrow) { session.press(.downArrow) }
                DeckKey(label: Image(systemName: "arrowtriangle.right.fill").font(.caption), repeats: true, accent: .arrow) { session.press(.rightArrow) }
            }
        }
        .frame(height: 86)
    }
}

private struct DeckIconButton: View {
    let systemImage: String
    let label: String
    var tint: Color = .white
    /// A toggle that's on: blue glass, white symbol.
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(.blue).interactive() : .regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

/// ☀ by day, ☾ at night, next to the mode switch. Tap it to turn all effects on or off.
private struct SkyGlyph: View {
    @AppStorage("effectsEnabled") private var effectsEnabled = true

    var body: some View {
        let t = SkyTheme.shared
        Button {
            effectsEnabled.toggle()
        } label: {
            Image(systemName: t.isNight ? "moon.fill" : "sun.max.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(effectsEnabled ? t.rim[0] : Color.white.opacity(0.35))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: effectsEnabled)
        .accessibilityLabel(effectsEnabled ? "Turn effects off" : "Turn effects on")
    }
}
