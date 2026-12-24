import SwiftUI
import UIKit

/// Full-bleed remote canvas + key bar + status overlay. No navigation bar, no system chrome.
struct SessionScreen: View {
    let session: VNCSession
    let coordinator: SessionCoordinator

    @State private var keyboardShown = false
    @State private var barCollapsed = false
    /// The text box opened itself on a click into text (see `composeRequests`).
    /// The text box's text and hidden-entry state, shared by both layouts' boxes. Hidden entry
    /// stays on for the session once it's on, until the user taps Show.
    @State private var composeText = ""
    @State private var composeSecure = false
    /// The box closed itself after a hidden password went in with Return.
    @State private var closedAfterPassword = false
    /// A hidden password just went in: offer to type it again for a few seconds.
    @State private var passwordSentID: UUID?
    @State private var barHeight: CGFloat = 0
    @State private var safeInsets = EdgeInsets()
    @State private var composeShown = false
    /// The fold and window size, in window coordinates. The key-bar split comes from these alone,
    /// never from the bar's own size, which the split changes (a feedback loop).
    @State private var fold: CGRect?
    @State private var windowSize: CGSize = .zero
    /// Hinge half-open / fully open (from the Duo's hinge sensor).
    @State private var hingeHalfOpen = false
    @State private var hingeFlat = false
    /// The fold while flat: inactive, zero thickness, but still where the halves meet.
    @State private var flatFold: CGRect?
    /// Full window size from a keyboard-independent view (laptop pose is pinned to this).
    @State private var fullSize: CGSize = .zero
    @AppStorage(LaptopDeck.keysHiddenKey) private var laptopKeysHidden = false
    @AppStorage("deckMode") private var deckMode: DeckMode = .trackpad
    private let hardwareKeyboard = HardwareKeyboard.shared
    /// Full screen hides the Control switch and its edge a moment after taking control.
    @State private var controlsShown = true

    #if DEBUG
    var previewFold: CGRect? = nil
    private let forceLaptop = ProcessInfo.processInfo.arguments.contains("-laptopDemo")
    #else
    private let forceLaptop = false
    #endif

    /// Laptop pose: the fold running across the window, half-open → screen on top, deck below.
    /// Also when flat, and on any tall window wide enough for the deck (iPad portrait).
    private var laptopFold: CGRect? {
        #if DEBUG
        if let previewFold, fullSize.height > 0 { return previewFold }
        #endif
        if forceLaptop, fullSize.height > 0 {
            return CGRect(x: 0, y: fullSize.height * 0.5 - 6, width: fullSize.width, height: 12)
        }
        if hingeHalfOpen, let fold, fold.width > fold.height { return fold }
        // Open flat with a real keyboard, a deck would only take room from the Mac's screen.
        if wantsFullScreen { return nil }
        if hingeFlat, let flatFold, flatFold.width > flatFold.height { return flatFold }
        // A flat Duo with no fold reported, or any tall window wide enough for a deck (an iPad in
        // portrait): split across the middle.
        if hingeFlat || fullSize.width >= Self.deckMinWidth, fullSize.height > fullSize.width {
            return CGRect(x: 0, y: fullSize.height / 2, width: fullSize.width, height: 0)
        }
        return nil
    }

    private var wantsFullScreen: Bool { hardwareKeyboard.isConnected && session.prefersFullScreen }
    /// The Mac's screen edge to edge, without keys. Half-folded, the deck stays.
    private var fullScreen: Bool { wantsFullScreen && laptopFold == nil }

    private var laptopKeysShown: Bool {
        laptopFold != nil && deckMode == .trackpad && (!laptopKeysHidden || hardwareKeyboard.isConnected)
    }

    /// What starts the controls' countdown again.
    private struct ControlsCountdown: Equatable {
        var fullScreen: Bool
        var controlling: Bool
        var requests: Int
    }

    private var barSplit: FoldSplit? {
        guard let fold, windowSize.width > 0 else { return nil }
        let minX: CGFloat = 8     // the bar spans the side insets too (see normalLayout)
        let bar = CGRect(x: minX, y: fold.midY, width: windowSize.width - 2 * minX, height: 1)
        return FoldSplit.decide(bar: bar, fold: fold)
    }
    /// Top of the software keyboard (ours or the text box's) in window points; nil when hidden.
    @State private var keyboardTop: CGFloat?

    /// What the key bar's ⌨︎ button shows and does: on if any keyboard is up; turning it off
    /// hides whichever keyboard is open (the text box stays, tap it to type again).
    private var keyboardToggle: Binding<Bool> {
        Binding(
            get: { keyboardShown || keyboardTop != nil },
            set: { show in
                if show {
                    keyboardShown = true
                } else {
                    keyboardShown = false
                    UIApplication.shared.dismissKeyboard()
                }
            })
    }

    /// Safe area (home indicator, keyboard, side bars) plus the key bar standing in it.
    private var obscuredInsets: EdgeInsets {
        // The text box still needs its room; otherwise nothing stands in front of the Mac.
        if fullScreen, !composeShown { return EdgeInsets() }
        var i = safeInsets
        // The side insets are the system's vertical-bar area (e.g. the Duo's outer display).
        // Status and bars are hidden in a session, so the Mac's screen may use that space.
        i.leading = 0
        i.trailing = 0
        i.bottom += barHeight
        return i
    }

    var body: some View {
        screen
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeInsets = $0 }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
            .background {
                // Measured on a full-window view that ignores the keyboard: when the keyboard rose,
                // the fold briefly fell outside the shrinking view and laptop pose flickered off.
                Color.clear
                    .ignoresSafeArea()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { fullSize = $0 }
                    .onGeometryChange(for: CGRect?.self) { DuoFold.division(in: $0) } action: { new in
                        // While half-open, keep the last fold through momentary dropouts.
                        if new != nil || !hingeHalfOpen { fold = new }
                    }
                    .onGeometryChange(for: CGRect?.self) { DuoFold.divisionIncludingInactive(in: $0) } action: { flatFold = $0 }
            }
            .onHingeChange { _, new in
                hingeHalfOpen = new.hinge?.status == .partiallyOpen
                hingeFlat = new.hinge?.status == .fullyOpen
            }
            .onChange(of: laptopFold == nil) { _, notLaptop in
                if notLaptop {
                    keyboardShown = false
                } else {
                    barCollapsed = false   // laptop pose has no key bar to bring back
                    restoreDeckKeyboard()
                }
            }
            .onChange(of: deckMode) { _, mode in
                if mode == .voice { session.enterVoiceDeck() }
                keyboardShown = mode == .keyboard
                if mode != .keyboard { UIApplication.shared.dismissKeyboard(); composeShown = false }
            }
            .onChange(of: keyboardShown) { _, shown in
                // iOS dismisses the keyboard when a fold moves the app between screens; in laptop
                // keyboard mode, bring it back.
                if !shown { restoreDeckKeyboard() }
            }
            .animation(.spring(duration: 0.45, bounce: 0.15), value: laptopFold == nil)
            .overlay { PasteBeamOverlay() }
            .overlay {
                FloatingChrome(session: session, coordinator: coordinator, barCollapsed: $barCollapsed,
                               fullScreen: fullScreen, controlsShown: !fullScreen || controlsShown,
                               bottomInset: laptopFold.map { deckMode == .keyboard ? max((stripHeight - $0.height) / 2, 0) : 0 } ?? barHeight)
            }
            .overlay(alignment: .bottom) {
                // Laptop pose: the text box floats on the keyboard's top edge, or above the key
                // strip in keyboard mode (keyboard avoidance is off in laptop pose, so it's placed
                // by hand).
                if let f = laptopFold, passwordSentID != nil, !composeShown, session.popup == nil, !session.macLocked {
                    let stripTop = deckMode == .keyboard ? f.minY - max((stripHeight - f.height) / 2, 0) : .infinity
                    let top = min(keyboardTop ?? fullSize.height, stripTop)
                    PasswordSentChip(retry: typePasswordAgain)
                        .padding(.bottom, max(fullSize.height - top, 0) + 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .ignoresSafeArea()
                        .transition(.opacity)
                }
                if let f = laptopFold, composeShown {
                    let stripTop = deckMode == .keyboard ? f.minY - max((stripHeight - f.height) / 2, 0) : .infinity
                    let top = min(keyboardTop ?? fullSize.height, stripTop)
                    ComposeBox(session: session, isShown: $composeShown, text: $composeText, secure: $composeSecure,
                               onPasswordSent: passwordSent)
                        .padding(.bottom, max(fullSize.height - top, 0) + 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .ignoresSafeArea()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background { KeyboardInput(session: session, softwareKeyboardShown: $keyboardShown, isSuspended: composeShown) }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
                keyboardTop = frame.height > 100 ? frame.minY : nil   // ignore the hardware-keyboard shortcut bar
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardTop = nil
            }
            .onChange(of: composeShown) { was, shown in
                if was, !shown {
                    session.forgetPasswordEntryTarget()
                    // Closed by the user: don't open it again on every click into text. Closed after
                    // a password: a refused one brings the same field back, so stay ready.
                    if !closedAfterPassword { session.composeDismissed() }
                    closedAfterPassword = false
                    composeText = ""
                }
            }
            .onChange(of: session.passwordRequests) { _, _ in
                // The pop-up card's Password: hidden typing, which iOS Passwords can fill.
                composeSecure = true
                withAnimation(.snappy) { barCollapsed = false; composeShown = true }
            }
            .task { await session.watchForPopups() }
            #if DEBUG
            .task {
                if ProcessInfo.processInfo.arguments.contains("-voiceDemo") { deckMode = .voice }
                if ProcessInfo.processInfo.arguments.contains("-demoKeyboard") { keyboardShown = true }
                if ProcessInfo.processInfo.arguments.contains("-demoZoom") {
                    try? await Task.sleep(for: .seconds(2))
                    session.toggleZoom()
                }
            }
            #endif
            // The microphone is never left on behind another screen.
            .onDisappear {
                session.cancelVoicePreparation()
                session.dictation.cancel()
                session.liveMic.stop(reason: .screenClosed)
            }
            .onChange(of: session.macLocked) { _, locked in
                if locked {
                    session.cancelVoicePreparation()
                    session.dictation.cancel()
                    session.liveMic.stop(reason: .macLocked)
                }
            }
            .task(id: passwordSentID) {
                guard passwordSentID != nil else { return }
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                withAnimation(.snappy) { passwordSentID = nil }
            }
            .onChange(of: composeShown) { _, shown in if shown { passwordSentID = nil } }
            .onChange(of: session.composeRequests) { _, _ in
                // Opened by a click into a field on the Mac, which on a pop-up is usually a
                // password: start hidden, so nothing shows or is learned.
                // With a real keyboard in full screen, or the laptop deck's keys, typing already goes
                // straight there.
                guard !fullScreen, !laptopKeysShown else { return }
                session.forgetPasswordEntryTarget()
                if !composeShown { composeSecure = true }
                withAnimation(.snappy) { barCollapsed = false; composeShown = true }
            }
            .alert(pasteTitle, isPresented: pasteConfirmShown) {
                Button("Paste") { session.confirmPaste() }
                Button("Cancel", role: .cancel) { session.pendingPaste = nil }
            } message: {
                Text("Line breaks are typed as Shift-Return. Some apps, such as Terminal, treat that as Return and run what's typed.")
            }
            .persistentSystemOverlays(.hidden)
            .defersSystemGestures(on: .all)
            .statusBarHidden()
            // Laptop pose: the keyboard must not push the screen and deck up (SwiftUI's keyboard
            // avoidance did, even with ignoresSafeArea further in). The normal layout keeps it so
            // the key bar rides the keyboard.
            .ignoresSafeArea(.keyboard, edges: laptopFold != nil ? .all : [])
    }

    /// Taking control in full screen leaves only the Mac's screen. Observing, the switch stays: so
    /// no switch means controlling. Kept for VoiceOver and Switch Control, which can't use the
    /// three-finger tap.
    private func countDownControls() async {
        withAnimation(.snappy) { controlsShown = true }
        guard fullScreen, session.gate.mode == .control,
              !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return }
        if session.controlsRequests == 0 {
            session.showToast("Tap with three fingers for controls", symbol: "hand.raised.fingers.spread")
        }
        try? await Task.sleep(for: .seconds(4))
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.3)) { controlsShown = false }
    }

    private func passwordSent() {
        session.notePasswordSent()
        closedAfterPassword = true
        withAnimation(.snappy) { composeShown = false }
        passwordSentID = UUID()
    }

    private func typePasswordAgain() {
        passwordSentID = nil
        composeSecure = true
        withAnimation(.snappy) { barCollapsed = false; composeShown = true }
    }

    private var pasteConfirmShown: Binding<Bool> {
        Binding(get: { session.pendingPaste != nil }, set: { if !$0 { session.pendingPaste = nil } })
    }

    private var pasteTitle: String {
        let lines = KeyMapping.pasteLines(session.pendingPaste ?? "")
        let chars = lines.reduce(0) { $0 + $1.count }
        return "Paste \(chars.formatted()) characters on \(lines.count.formatted()) \(lines.count == 1 ? "line" : "lines")?"
    }

    private func restoreDeckKeyboard() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard laptopFold != nil, deckMode == .keyboard, !composeShown, !keyboardShown else { return }
            keyboardShown = true
        }
    }

    private var screen: some View {
        base
            .onChange(of: hardwareKeyboard.isConnected) { _, connected in
                if connected { session.prefersFullScreen = true }
            }
            .onChange(of: fullScreen, initial: true) { _, on in
                if on { keyboardShown = false }
            }
            .task(id: ControlsCountdown(fullScreen: fullScreen, controlling: session.gate.mode == .control,
                                        requests: session.controlsRequests)) { await countDownControls() }
            .animation(.snappy, value: fullScreen)
    }

    @ViewBuilder private var base: some View {
        if let f = laptopFold {
            laptopLayout(fold: f)
        } else {
            normalLayout
        }
    }

    /// Screen on the top half (same input mode as the normal layout — trackpad by default, since
    /// half a screen is too small for direct touch), deck on the bottom half.
    private func laptopLayout(fold f: CGRect) -> some View {
        // Pinned to the full window: a GeometryReader places its child at the window's origin,
        // and the explicit size never changes with the keyboard, so nothing can push it up.
        GeometryReader { _ in
            laptopStack(fold: f)
                .frame(width: fullSize.width, height: fullSize.height, alignment: .top)
        }
        .ignoresSafeArea()
    }

    private var stripHeight: CGFloat { LaptopKeyStrip.height(for: fullSize.width) }
    /// Narrower tall windows (phones, iPad split view) keep the key bar.
    private static let deckMinWidth: CGFloat = 700

    private func laptopStack(fold f: CGRect) -> some View {
        // Keyboard mode: the key strip sits centred on the fold (the gutter between the Mac's
        // screen and the keyboard) instead of taking height from the screen.
        let overhang = deckMode == .keyboard ? max((stripHeight - f.height) / 2, 0) : 0
        return VStack(spacing: 0) {
            RemoteCanvas(session: session)
                .overlay { ControlEdge(session: session) }
                .frame(height: max(f.minY - overhang, 0))
            if deckMode == .keyboard {
                LaptopKeyStrip(session: session)
                    .frame(height: f.height + 2 * overhang)
                    .transition(.opacity)
            } else {
                Color.black.frame(height: f.height)
            }
            LaptopDeck(session: session, coordinator: coordinator, mode: $deckMode,
                       keyboardShown: $keyboardShown, composeShown: $composeShown,
                       bottomInset: safeInsets.bottom)
                .transition(.move(edge: .bottom))
        }
        .animation(.spring(duration: 0.35, bounce: 0.15), value: deckMode)
        .ignoresSafeArea()
    }

    private var normalLayout: some View {
        RemoteCanvas(session: session, obscuredInsets: obscuredInsets, fillsScreen: fullScreen)
            .ignoresSafeArea()
            .overlay { if !fullScreen || controlsShown { ControlEdge(session: session).ignoresSafeArea() } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !barCollapsed, !fullScreen {
                    VStack(spacing: 6) {
                        // The pop-up card says this itself, from what's on the Mac.
                        if passwordSentID != nil, !composeShown, session.popup == nil, !session.macLocked {
                            PasswordSentChip(retry: typePasswordAgain)
                                .transition(.opacity)
                        }
                        if composeShown {
                            ComposeBox(session: session, isShown: $composeShown, text: $composeText, secure: $composeSecure,
                               onPasswordSent: passwordSent)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        SessionBar(session: session, coordinator: coordinator, split: barSplit, mode: $deckMode,
                                   voiceHeight: min(max(fullSize.height * 0.42, 240), 340),
                                   keyboardShown: keyboardToggle, composeShown: $composeShown) {
                            // The text box goes with the keys: left open out of sight, it would
                            // keep the hardware keyboard from reaching the Mac.
                            withAnimation(.snappy) { barCollapsed = true; composeShown = false }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .ignoresSafeArea(.container, edges: .horizontal)   // use the side-bar area too
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    VStack(spacing: 4) {
                        if fullScreen, passwordSentID != nil, !composeShown, session.popup == nil, !session.macLocked {
                            PasswordSentChip(retry: typePasswordAgain)
                                .transition(.opacity)
                        }
                        // Opened from a pop-up card to type a password.
                        if fullScreen, composeShown {
                            ComposeBox(session: session, isShown: $composeShown, text: $composeText, secure: $composeSecure,
                                       onPasswordSent: passwordSent)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        FoldClearContent(split: barSplit) {
                            VStack(spacing: 4) {
                                CompactAudioStatus(session: session, destination: coordinator.activeHost?.name ?? "Mac") {
                                    deckMode = .voice
                                    barCollapsed = false
                                    session.prefersFullScreen = false
                                }
                                if session.dictation.state != .off { DictationBar(session: session) }
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                }
            }
    }
}

/// The key bar, split either side of a vertical fold when one crosses it.
private struct SessionBar: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    let split: FoldSplit?
    @Binding var mode: DeckMode
    let voiceHeight: CGFloat
    @Binding var keyboardShown: Bool
    @Binding var composeShown: Bool
    let collapse: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            DeckHeader(session: session, coordinator: coordinator, mode: $mode, split: split, collapse: collapse) { choice in
                keyboardShown = choice == .keyboard
            }
            if mode == .voice {
                if session.dictation.state != .off {
                    FoldClearContent(split: split) { DictationBar(session: session) }
                }
                FoldClearContent(split: split) { voice }
            } else {
                if mode == .keyboard {
                    FoldClearContent(split: split) { KeyboardDeckTools(session: session, composeShown: $composeShown) }
                }
                keys
                FoldClearContent(split: split) {
                    VStack(spacing: 4) {
                        CompactAudioStatus(session: session, destination: coordinator.activeHost?.name ?? "Mac") { mode = .voice }
                        if mode != .keyboard, session.dictation.state != .off { DictationBar(session: session) }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .background { Color.black.opacity(0.92).padding(.vertical, -4) }
        .environment(\.colorScheme, .dark)
    }

    private var voice: some View {
        VoiceDeck(session: session, coordinator: coordinator).frame(height: voiceHeight)
    }

    @ViewBuilder private var keys: some View {
        if let split {
            FoldSplitRow(split: split) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        KeyBarShortcuts(session: session, coordinator: coordinator)
                        KeyBarModifierKeys(session: session)
                    }.padding(8)
                }
                    .scrollIndicators(.hidden)
                    .fixedSize(horizontal: false, vertical: true)
            } right: {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        KeyBarMouseKeys(session: session)
                        KeyBarNavigationKeys(session: session)
                    }.padding(8)
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            KeyBar(session: session, coordinator: coordinator, keyboardShown: $keyboardShown) { EmptyView() }
        }
    }
}

/// One-handed zoom, beside the Control switch: in on the pointer to where the Mac's controls are
/// big enough to aim at, or back out to the whole screen. Works while observing (it's local).
private struct ZoomButton: View {
    let session: VNCSession

    var body: some View {
        Button(session.zoomedIn ? "Zoom out to the whole screen" : session.popup != nil ? "Zoom in on the pop-up" : "Zoom in on the pointer",
               systemImage: session.zoomedIn ? "minus.magnifyingglass" : "plus.magnifyingglass") {
            withAnimation(.snappy) { session.toggleZoom() }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .labelStyle(.iconOnly)
        .font(.subheadline.weight(.semibold))
        .frame(width: 44, height: 44)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .sensoryFeedback(.impact(weight: .light), trigger: session.zoomedIn)
    }
}

/// Always-visible Observe/Control switch. Every connection starts observing; control waits for a
/// frame from this connection, so the first tap that reaches the Mac is aimed at what's on screen.
/// Controlling is a solid orange capsule (and an orange edge round the Mac's screen), so it reads
/// at a glance over any wallpaper.
private struct ControlModePill: View {
    let session: VNCSession

    private var controlling: Bool { session.gate.mode == .control }
    private var ready: Bool { session.gate.hasFreshFrame }

    var body: some View {
        Button {
            if controlling { session.observe() } else { session.requestControl() }
        } label: {
            Label(title, systemImage: controlling ? "hand.point.up.left.fill" : "eye")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .modifier(PillFace(controlling: controlling))
        .disabled(!controlling && !ready)
        .symbolEffect(.bounce, value: session.lastBlockedInput)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel("Control mode")
        .accessibilityValue(controlling ? "Controlling" : ready ? "Observing" : "Waiting for the screen")
        .accessibilityHint(controlling ? "Switches to observing. Taps and typing stop reaching the Mac."
                                       : "Switches to controlling. Taps, typing and scrolling will reach the Mac.")
        .onChange(of: controlling) { _, now in
            AccessibilityNotification.Announcement(
                now ? "Controlling the Mac" : "Observing. Taps and typing stay on this \(AppInfo.device).").post()
        }
    }

    private var title: String {
        if controlling { return "Controlling" }
        if !ready { return "Waiting for screen…" }
        return session.gate.controlLost ? "Reconnected · tap to control" : "Observing · tap to control"
    }
}

private struct PillFace: ViewModifier {
    let controlling: Bool

    func body(content: Content) -> some View {
        if controlling {
            content
                .foregroundStyle(.black)
                .background(.orange, in: .capsule)
        } else {
            content
                .foregroundStyle(.primary)
                .glassEffect(.regular, in: .capsule)
        }
    }
}

/// A 2 pt orange edge round the Mac's screen while controlling.
private struct ControlEdge: View {
    let session: VNCSession

    var body: some View {
        if session.gate.mode == .control {
            // A 4 pt stroke on the edge, clipped to its inner half: 2 pt that follows the corners.
            ConcentricRectangle()
                .stroke(.orange, lineWidth: 4)
                .clipShape(ConcentricRectangle())
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }
}

/// After a hidden password went in with Return: if the Mac didn't take it, one tap types it again.
private struct PasswordSentChip: View {
    let retry: () -> Void

    var body: some View {
        Button(action: retry) {
            Label("Password sent · Not accepted? Type again", systemImage: "key.fill")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel("Password sent. Type it again")
    }
}

/// A Mac dialog's buttons as big buttons, in the Mac's order, the default one filled as on the
/// Mac. Tapping one clicks it on the Mac (while controlling, and only if it hasn't redrawn since
/// it was read). Nothing is clicked unless the user taps.
private struct PopupCard: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    let popup: Popup
    /// Room under the Control switch: the card never runs onto the keys or the fold.
    let room: CGSize

    private var defaultButton: PopupButton? { popup.buttons.first(where: \.isDefault) }

    /// The picture shrinks to leave the buttons room, sits beside them when the space is wider
    /// than tall, and goes when there's too little room either way.
    private var pictureHeight: CGFloat { min(170, room.height - 250) }
    private var pictureBeside: Bool { pictureHeight < 80 && room.width >= 400 && room.height >= 170 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Label(headline, systemImage: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(session.popupNote == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                Spacer(minLength: 4)
                Button("Hide these buttons", systemImage: "xmark") {
                    withAnimation(.snappy) { session.dismissPopup() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
            }
            .padding(.vertical, -6)

            if pictureBeside {
                HStack(alignment: .top, spacing: 10) {
                    picture(maxHeight: min(170, room.height - 70))
                        .frame(maxWidth: room.width * 0.38)
                    controls
                }
            } else {
                if pictureHeight >= 80 { picture(maxHeight: pictureHeight) }
                controls
            }
        }
        .padding(.leading, 12)
        .padding([.trailing, .vertical], 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pop-up on the Mac")
        .sensoryFeedback(.impact(weight: .light), trigger: popup.buttons.map(\.label))
        .sensoryFeedback(.warning, trigger: session.popupNote) { _, new in
            switch new {
            case .passwordRefused, .stillOpen, .stillBehind: true
            default: false
            }
        }
        .onAppear { announce() }
        .onChange(of: popup.buttons.map(\.label)) { _, _ in announce() }
        .onChange(of: session.popupNote) { _, note in
            if note != nil { AccessibilityNotification.Announcement(headline).post() }
        }
    }

    // What's being asked, as the Mac shows it, so nobody answers blind. Tap to zoom to it.
    private func picture(maxHeight: CGFloat) -> some View {
        Group {
            if let picture = session.popupPicture {
                Button {
                    withAnimation(.snappy) { session.showPopup() }
                } label: {
                    Image(uiImage: picture)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: maxHeight)
                        .clipShape(.rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Picture of the pop-up")
                .accessibilityHint("Zooms the Mac's screen to it")
            }
        }
    }

    /// Little room (landscape with the keyboard up): the buttons only.
    private var compact: Bool { room.height < 170 }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let detail, !compact {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                passwordRow
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { chips(fill: false) }
                    VStack(spacing: 8) { chips(fill: true) }
                }
                // A key instead of the ignored click, only where that key presses the same button.
                if case .stillOpen(let clicked, let wasDefault) = session.popupNote {
                    if wasDefault, let defaultButton {
                        Button {
                            session.pressReturnForPopup()
                        } label: {
                            Label("Press Return · \(defaultButton.label)", systemImage: "return").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .accessibilityHint("Presses \(defaultButton.label), the highlighted button, with the keyboard instead")
                    } else if PopupScout.isCancelLike(clicked) {
                        Button {
                            session.pressEscapeForPopup()
                        } label: {
                            Label("Press Esc · \(clicked)", systemImage: "escape").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .accessibilityHint("Presses Escape, which answers \(clicked) in most Mac dialogs")
                    }
                }
            }
            .controlSize(.large)
            .disabled(session.popupChecking)
        }
    }

    /// The saved password is offered only where macOS asks for this Mac's own password, and
    /// not again once the Mac refused it.
    @ViewBuilder private var passwordRow: some View {
        let savedRefused = session.popupNote == .passwordRefused(saved: true)
        if session.popupNote == .passwordTyped || session.holdsSavedPassword(popup) {
            // Typed once: a second tap would add it to the field again.
            Label("Typed", systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityLabel("Password typed into the dialog")
        } else if popup.asksForPassword, !popup.looksActive, !popup.titleRect.isNull {
            // Behind another window, a password would go to that window instead.
            Button {
                session.bringPopupToFront()
            } label: {
                Label("Bring to front", systemImage: "macwindow.and.cursorarrow").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .accessibilityHint("Clicks the pop-up's title on the Mac, so it's the active window. It doesn't answer it.")
        } else if popup.asksForMacPassword, popup.isActive, coordinator.canTypeSavedPassword, !savedRefused {
            HStack(spacing: 8) {
                Button {
                    Task { await coordinator.typeSavedPassword(into: .dialog(popup)) }
                } label: {
                    Label("Type Mac password", systemImage: coordinator.ownerCheck.symbol).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityHint("After \(coordinator.ownerCheck.name), types this Mac's saved password into the dialog. It isn't sent until you tap its button.")
                Button("Type it myself", systemImage: "keyboard") { session.requestPasswordEntry() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
            }
        } else if popup.asksForPassword, popup.looksActive {
            Button {
                session.requestPasswordEntry()
            } label: {
                Label("Type password", systemImage: "key.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .accessibilityHint("Opens hidden typing for the password")
        }
    }

    private var headline: String {
        if session.popupChecking { return "Checking the Mac's screen…" }
        // Little room hides the detail: the headline carries what to do.
        switch session.popupNote {
        case .stillOpen(let clicked, let wasDefault):
            if compact, wasDefault, defaultButton != nil { return "Still open · try Return" }
            if compact, PopupScout.isCancelLike(clicked) { return "Still open · try Esc" }
            return "Still open after the click"
        case .passwordRefused: return compact ? "Still asking · check Caps Lock" : "Still asking for the password"
        case .passwordTyped:
            if compact, let defaultButton { return "Typed · tap \(defaultButton.label)" }
            return "Password typed"
        case .inFront(let clicked):
            if let clicked { return "In front now · tap \(clicked) again" }
            return "In front now"
        case .stillBehind: return "Still behind another window"
        case nil:
            if popup.asksForPassword, !popup.looksActive { return "Pop-up behind another window" }
            return "Pop-up on the Mac"
        }
    }

    private var symbol: String {
        switch session.popupNote {
        case .stillOpen, .passwordRefused, .stillBehind: "exclamationmark.circle"
        case .passwordTyped, .inFront: "checkmark.circle"
        case nil: "macwindow"
        }
    }

    private var detail: String? {
        switch session.popupNote {
        case .stillOpen(let clicked, let wasDefault):
            if wasDefault && defaultButton != nil {
                "Some Mac dialogs ignore remote clicks. Try Return; if it stays open, it needs someone at the Mac."
            } else if PopupScout.isCancelLike(clicked) {
                "Some Mac dialogs ignore remote clicks. Try Esc; if it stays open, it needs someone at the Mac."
            } else {
                "Some Mac dialogs ignore remote clicks. If it stays open, it needs someone at the Mac."
            }
        case .passwordRefused(saved: true) where session.signedInWithSavedPassword:
            "The saved password signs in to this Mac, so this pop-up may want a different one: an administrator's, or an older keychain password. Check Caps Lock on the Mac and type it yourself."
        case .passwordRefused(saved: true):
            "The saved password didn't work here. Check Caps Lock on the Mac and type it yourself; if it's out of date, update it in Edit Mac."
        case .passwordRefused(saved: false):
            "It may have been wrong or empty, or the Mac is asking a second time. Hidden typing is open; check Caps Lock and the Mac's keyboard layout."
        case .passwordTyped:
            if let defaultButton { "Now tap \(defaultButton.label) to send it." } else { "Now tap the button that continues." }
        case .inFront(let clicked?):
            "It was behind another window: the click brought it to the front without answering. Tap \(clicked) again."
        case .inFront(nil):
            "It's the Mac's active window now, so a password goes into it."
        case .stillBehind:
            "The click didn't bring it forward. Click it on the Mac, or close what's in front of it. If it's already in front, tap its password field on the screen to type."
        case nil:
            if popup.asksForPassword, !popup.looksActive {
                "A password typed now would go to the window in front of it. Bring it to the front first. If it's already in front, tap its password field on the screen to type."
            } else { nil }
        }
    }

    @ViewBuilder private func chips(fill: Bool) -> some View {
        ForEach(Array(popup.buttons.enumerated()), id: \.offset) { _, b in
            if b.isDefault || b.isGreyDefault {
                Button { session.answer(b) } label: { Text(b.label).frame(maxWidth: fill ? .infinity : nil) }
                    .buttonStyle(.glassProminent)
                    .accessibilityHint("Default button. Clicks it on the Mac")
            } else {
                Button { session.answer(b) } label: { Text(b.label).frame(maxWidth: fill ? .infinity : nil) }
                    .buttonStyle(.glass)
                    .accessibilityHint("Clicks it on the Mac")
            }
        }
    }

    private func announce() {
        let names = popup.buttons.map(\.label).formatted(.list(type: .or))
        AccessibilityNotification.Announcement("Pop-up on the Mac: \(names)").post()
    }
}

/// The Mac is locked: its password, typed with Face ID, then Return, then a look to see
/// whether it unlocked.
private struct LockCard: View {
    let session: VNCSession
    let coordinator: SessionCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Label(headline, systemImage: symbol)
                    .font(.footnote.weight(.semibold))
                Spacer(minLength: 4)
                Button("Hide", systemImage: "xmark") { withAnimation(.snappy) { session.closeLockCard() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.footnote.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .padding(.vertical, -6)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                switch session.lockNote {
                case .typed:
                    Button {
                        session.pressReturnOnLockScreen()
                    } label: {
                        Label("Press Return to unlock", systemImage: "return").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                case .unlocking:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Checking the Mac's screen…").font(.subheadline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                case .refused(saved: true):
                    typeMyselfButton
                case nil, .refused(saved: false):
                    if coordinator.canTypeSavedPassword {
                        HStack(spacing: 8) {
                            Button {
                                Task { await coordinator.typeSavedPassword(into: .lockScreen) }
                            } label: {
                                Label("Type Mac password", systemImage: coordinator.ownerCheck.symbol).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                            .accessibilityHint("After \(coordinator.ownerCheck.name), types this Mac's saved password on its lock screen. Return is up to you.")
                            Button("Type it myself", systemImage: "keyboard") { typeMyself() }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.glass)
                        }
                    } else {
                        typeMyselfButton
                    }
                }
            }
            .controlSize(.large)
        }
        .padding(.leading, 12)
        .padding([.trailing, .vertical], 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
        .sensoryFeedback(.warning, trigger: session.lockNote) { _, new in
            if case .refused = new { true } else { false }
        }
        .onAppear { AccessibilityNotification.Announcement("The Mac is locked").post() }
        .onChange(of: session.lockNote) { _, note in
            if note != nil { AccessibilityNotification.Announcement(headline).post() }
        }
    }

    private var typeMyselfButton: some View {
        Button {
            typeMyself()
        } label: {
            Label("Type password", systemImage: "key.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .accessibilityHint("Opens hidden typing for the password")
    }

    /// Wakes a sleeping display first: its first key would otherwise be lost.
    private func typeMyself() {
        if !session.canSendInput { session.requestControl() }
        session.wakeForTyping()
        session.requestPasswordEntry()
    }

    private var headline: String {
        switch session.lockNote {
        case .typed: "Password typed"
        case .unlocking: "Unlocking…"
        case .refused: "Still locked: not accepted"
        case nil: "Mac is locked"
        }
    }

    private var symbol: String {
        switch session.lockNote {
        case .typed: "checkmark.circle"
        case .unlocking: "lock.rotation"
        case .refused: "exclamationmark.circle"
        case nil: "lock.fill"
        }
    }

    private var detail: String? {
        switch session.lockNote {
        case .refused(saved: true):
            "The saved password wasn't accepted. Type it yourself, and if it's out of date, update it in Edit Mac."
        case .refused(saved: false):
            "Check Caps Lock and the Mac's keyboard layout, then try again."
        default: nil
        }
    }
}

/// The pop-up card or lock card was hidden; what it was for may still be on the Mac.
private struct HiddenCardPill: View {
    let text: String
    let show: () -> Void

    var body: some View {
        Button(action: show) {
            HStack(spacing: 6) {
                Text(text)
                Text("Show").foregroundStyle(.tint)
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel("\(text). Show")
    }
}

/// A short note under the Control switch: a clicked dialog went away, the Mac unlocked,
/// Spotlight didn't open…
private struct ToastView: View {
    let toast: VNCSession.Toast

    var body: some View {
        Label(toast.text, systemImage: toast.symbol)
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .onAppear { AccessibilityNotification.Announcement(toast.text).post() }
    }
}

/// While dictating: what's heard (typed on the Mac once each phrase is final) and Stop.
struct DictationBar: View {
    let session: VNCSession
    @AppStorage(DictationLanguage.secondKey) private var second = ""
    @AppStorage(DictationLanguage.usesSecondKey) private var usesSecond = false

    private var dictation: LiveDictation { session.dictation }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: failure == nil ? "mic.fill" : "mic.slash.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(failure == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .symbolEffect(.pulse, isActive: dictation.state == .listening)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(dictation.hearing.isEmpty ? .secondary : .primary)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
            if failure == nil, !second.isEmpty {
                let locale = usesSecond ? Locale(identifier: second) : .current
                Button(DictationLanguage.code(locale)) { session.switchDictationLanguage() }
                    .buttonStyle(.glass)
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Dictation language")
                    .accessibilityValue(DictationLanguage.name(locale.identifier))
                    .accessibilityHint("Switches to your other language")
            }
            if failure == nil {
                Button("Stop", systemImage: "stop.fill") { dictation.stop() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glassProminent)
                    .tint(.orange)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Stop dictation")
            } else {
                Button("Close", systemImage: "xmark") { dictation.clearFailure() }
                    .frame(minWidth: 44, minHeight: 44)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
            }
        }
        .padding(.leading, 14)
        .padding([.trailing, .vertical], 6)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .task(id: failure) {
            guard failure != nil else { return }
            AccessibilityNotification.Announcement(text).post()
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { dictation.clearFailure() }
        }
    }

    private var failure: String? {
        if case .failed(let message) = dictation.state { message } else { nil }
    }

    private var text: String {
        if let failure { return failure }
        switch dictation.state {
        case .starting: return "Getting dictation ready…"
        default: return dictation.hearing.isEmpty ? "Listening · speak to type on the Mac" : dictation.hearing
        }
    }
}

/// Shown when a tap, drag or typed text was kept from the Mac because the session is observing.
private struct BlockedInputNotice: View {
    let session: VNCSession

    var body: some View {
        HStack(spacing: 12) {
            Label(session.gate.hasFreshFrame ? FailureText.blockedObserving : FailureText.blockedWaiting,
                  systemImage: "eye")
                .font(.subheadline.weight(.semibold))
            if session.gate.hasFreshFrame {
                Button("Control") { session.requestControl() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .foregroundStyle(.black)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

extension View {
    /// Asks before Disconnect: a stray tap would otherwise end the session and forget a password
    /// that wasn't remembered.
    func disconnectConfirmation(isPresented: Binding<Bool>, coordinator: SessionCoordinator) -> some View {
        confirmationDialog("Disconnect from \(coordinator.activeHost?.name ?? "the Mac")?",
                           isPresented: isPresented, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { coordinator.disconnect() }
        } message: {
            Text("If the password isn't remembered on this \(AppInfo.device), you'll enter it again next time.")
        }
    }
}

/// Status overlay, the Observe/Control switch, notices and the collapsed-bar button. All stay on
/// the larger side of any fold.
private struct FloatingChrome: View {
    let session: VNCSession
    let coordinator: SessionCoordinator
    @Binding var barCollapsed: Bool
    var fullScreen = false
    /// Full screen's controls are out of sight until a three-finger tap.
    var controlsShown = true
    /// The key bar's height: the cards keep clear of it.
    var bottomInset: CGFloat = 0
    @State private var clear: CGRect?
    /// A new value each time input is kept from the Mac; shows the notice for a few seconds.
    @State private var noticeID: UUID?
    @State private var noticeShown = false
    /// Connected, but no frame for a while.
    @State private var screenStalled = false
    @State private var controlsHeight: CGFloat = 44

    /// Full screen leaves a pop-up on the Mac uncovered, to be answered there. The card comes back
    /// with the controls, and for what the Mac's own buttons can't do: a password, or a click it ignored.
    private func showsCard(_ popup: Popup) -> Bool {
        controlsShown || popup.asksForPassword || session.popupNote != nil
    }

    private var waitingForScreen: Bool { session.status == .connected && !session.gate.hasFreshFrame }

    var body: some View {
        GeometryReader { proxy in
            let full = CGRect(origin: .zero, size: proxy.size)
            let side = clear ?? full
            let region = CGRect(x: side.minX, y: side.minY, width: side.width, height: max(side.height - bottomInset, 0))
            ZStack(alignment: .topLeading) {
                status
                    .position(x: region.midX, y: region.midY)
                if session.status == .connected {
                    // Top leading: clear of the Mac's notifications and menu-bar status items,
                    // which are what this app is mostly for.
                    VStack(alignment: .leading, spacing: 8) {
                        controlAndZoom
                            .frame(maxWidth: max(region.width - 24, 0), alignment: .leading)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
                        // The card stays put and tappable wherever the pointer goes, and nothing
                        // is inserted above it, so a chip never moves under a finger.
                        let cardWidth = min(420, max(region.width - 24, 0))
                        if let popup = session.popup, showsCard(popup) {
                            PopupCard(session: session, coordinator: coordinator, popup: popup,
                                      room: CGSize(width: cardWidth, height: max(region.height - controlsHeight - 32, 0)))
                                .frame(maxWidth: cardWidth, alignment: .leading)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        } else if session.macLocked {
                            LockCard(session: session, coordinator: coordinator)
                                .frame(maxWidth: min(360, cardWidth), alignment: .leading)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        } else if session.dismissedPopup != nil, controlsShown {
                            HiddenCardPill(text: "Pop-up hidden") { withAnimation(.snappy) { session.unhidePopup() } }
                                .transition(.opacity)
                        } else if session.lockCardClosed, controlsShown {
                            HiddenCardPill(text: "Lock screen hidden") { withAnimation(.snappy) { session.showLockCard() } }
                                .transition(.opacity)
                        }
                        // Notices do not displace the deck's audio Stop control.
                        if let toast = session.toast {
                            ToastView(toast: toast)
                                .frame(maxWidth: cardWidth, alignment: .leading)
                                .transition(.scale.combined(with: .opacity))
                        }
                        if noticeShown {
                            BlockedInputNotice(session: session)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy, value: session.popup)
                    .animation(.snappy, value: session.macLocked)
                    .animation(.snappy, value: session.dismissedPopup == nil)
                    .animation(.snappy, value: session.lockCardClosed)
                    .animation(.snappy, value: session.toast)
                    .animation(.snappy, value: session.dictation.state)
                    .padding([.top, .leading], 12)
                    .frame(width: region.width, height: region.height, alignment: .topLeading)
                    .offset(x: region.minX, y: region.minY)
                    .transition(.opacity)
                }
                if barCollapsed, !fullScreen {
                    Button("Show keys", systemImage: "keyboard.chevron.compact.up") {
                        withAnimation(.snappy) { barCollapsed = false }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .position(x: region.minX + 16 + 22, y: region.maxY - 16 - 22)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .onGeometryChange(for: CGRect.self) { p in
                foldClearRegion(container: CGRect(origin: .zero, size: p.size), fold: DuoFold.division(in: p))
            } action: { clear = $0 }
        }
        .onChange(of: session.lastBlockedInput) { _, new in
            if new != nil { noticeID = UUID() }
        }
        .task(id: noticeID) {
            guard noticeID != nil else { return }
            withAnimation(.snappy) { noticeShown = true }
            AccessibilityNotification.Announcement(
                session.gate.hasFreshFrame ? FailureText.blockedObserving : FailureText.blockedWaiting).post()
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { noticeShown = false }
        }
        .sensoryFeedback(.warning, trigger: noticeID)
        .task(id: session.toast?.id) {
            guard let toast = session.toast else { return }
            try? await Task.sleep(for: .seconds(toast.seconds))
            guard !Task.isCancelled else { return }
            session.dismissToast(toast)
        }
        .sensoryFeedback(.success, trigger: session.answered)
        .sensoryFeedback(.success, trigger: session.passwordsTyped)
        .onChange(of: session.gate.mode) { _, mode in
            if mode == .control { withAnimation(.snappy) { noticeShown = false } }
        }
        .task(id: waitingForScreen) {
            screenStalled = false
            guard waitingForScreen else { return }
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { screenStalled = true }
        }
        .onChange(of: session.status) { _, status in
            guard status == .connected, !session.isDemo else { return }
            let name = coordinator.activeHost?.name ?? "the Mac"
            AccessibilityNotification.Announcement(
                session.gate.controlLost ? "Reconnected to \(name). Observing; tap Control to control it again."
                                         : "Connected to \(name). Observing.").post()
        }
    }

    private var controlAndZoom: some View {
        HStack(spacing: 8) {
            ControlModePill(session: session)
            ZoomButton(session: session)
            if fullScreen {
                SessionMenu(session: session, coordinator: coordinator)
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
        }
        // Keep the original controls out of the way of the Mac’s window buttons. The
        // microphone’s Stop affordance stays visible irrespective of cursor position.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { session.chromeFrame = $0 }
        .opacity(!controlsShown ? 0 : session.pointerUnderChrome ? 0.12 : 1)
        .allowsHitTesting(controlsShown && !session.pointerUnderChrome)
        .accessibilityHidden(!controlsShown)
        .animation(.easeOut(duration: 0.15), value: session.pointerUnderChrome)
    }

    @ViewBuilder private var status: some View {
        // A retry first looks the Mac up again (the Tailscale check); show that as connecting too.
        let lookingUp = coordinator.activeHost.map { $0.id == coordinator.lookingUpHostID } ?? false
        switch session.status {
        case .connecting:
            connecting
        case _ where lookingUp:
            connecting
        case .connected where screenStalled && waitingForScreen:
            card(title: "Still waiting for the screen", message: "The Mac may be busy.") {
                Button("Reconnect") { coordinator.reconnect() }
                    .buttonStyle(.glassProminent)
            }
        case .disconnected(let failure?):
            card(title: FailureText.title(failure), message: FailureText.message(failure, device: AppInfo.device),
                 detail: FailureText.detail(failure)) {
                if failure == .authenticationFailed {
                    Button("Sign In…") { coordinator.signInAgain() }
                        .buttonStyle(.glassProminent)
                } else {
                    Button("Try Again") { coordinator.retry() }
                        .buttonStyle(.glassProminent)
                }
                Button("Close") { coordinator.disconnect() }
                    .buttonStyle(.glass)
            }
        default:
            EmptyView()
        }
    }

    private func card<Buttons: View>(title: String, message: String, detail: String? = nil,
                                     @ViewBuilder buttons: () -> Buttons) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.headline)
            Text(message).font(.subheadline)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            HStack { buttons() }
                .controlSize(.large)
                .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(18)
        .frame(maxWidth: 340)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
    }

    private var connecting: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Connecting to \(coordinator.activeHost?.name ?? session.hostname)…")
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
    }
}

/// What the session screen says when nothing reached the Mac, and why.
enum FailureText {
    static let blockedObserving = "Observing: nothing was sent to the Mac."
    static let blockedWaiting = "Waiting for the screen: nothing was sent."

    static func title(_ f: VNCSession.Failure) -> String {
        switch f {
        case .authenticationFailed: "Sign-in refused"
        case .network: "Couldn't reach the Mac"
        case .closedByServer: "The Mac ended the session"
        case .outsideTailscale: "Not on Tailscale"
        case .tailscaleOff: "Tailscale is off"
        case .notFound: "Can't find the Mac"
        case .insecureAuthentication: "Not a macOS sign-in"
        }
    }

    static func message(_ f: VNCSession.Failure, device: String) -> String {
        switch f {
        case .authenticationFailed:
            "Check the account name and password, and that this account is allowed under Remote Management on the Mac."
        case .network:
            "Check that the Mac is awake and Tailscale is on, then tap Try Again."
        case .closedByServer:
            "It may have restarted or gone to sleep. Tap Try Again to reconnect."
        case .outsideTailscale:
            "This Mac isn't reached through Tailscale, so your saved password wasn't sent. Turn on Tailscale, then tap Try Again."
        case .tailscaleOff:
            "Tailscale isn't connected on this \(device), so your password wasn't sent. Turn on Tailscale, then tap Try Again. Not using Tailscale? In Edit Mac, use the Mac's local name (ending in .local) or its IP address."
        case .notFound(let name) where name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")).hasSuffix(".local"):
            "Nothing on this network answers to “\(name)”, so nothing was sent. A .local name works only on the Mac's own Wi-Fi. Away from it, use the Mac's Tailscale name in Edit Mac."
        case .notFound(let name):
            "Nothing answers to “\(name)”, so nothing was sent. Turn on Tailscale on this \(device), or check the name in Edit Mac."
        case .insecureAuthentication:
            "This Mac didn't offer a macOS sign-in, so your password wasn't sent. Another VNC server may be answering instead of Screen Sharing."
        }
    }

    /// The system's own words for a network failure, shown small under the advice.
    static func detail(_ f: VNCSession.Failure) -> String? {
        if case .network(let message) = f { message } else { nil }
    }
}
