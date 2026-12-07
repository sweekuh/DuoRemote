@preconcurrency import RoyalVNCKit
import CoreGraphics
import Foundation
import IOSurface
import Observation
import UIKit
import UniformTypeIdentifiers

/// What the canvas view implements so the session can poke it (imperative, high frequency —
/// deliberately not observation).
protocol SessionDisplay: AnyObject {
    func framebufferDidChange()
    func cursorDidChange()
    func viewportDidChange()
}

/// One remote Mac. Long-lived: survives reconnects so the viewport and pointer stay put.
@Observable
final class VNCSession {
    enum Status: Equatable {
        case idle, connecting, connected
        case disconnected(Failure?)          // nil = disconnected by the user
    }

    enum Failure: Equatable {
        case authenticationFailed
        case network(String)
        case closedByServer
        /// Not reached through Tailscale, so the saved password wasn't sent.
        case outsideTailscale
        /// The Mac asked for a plain VNC password rather than a macOS sign-in.
        case insecureAuthentication
        /// The Mac is a Tailscale address or MagicDNS name, but Tailscale isn't carrying traffic
        /// on this device, so nothing was sent.
        case tailscaleOff
        /// The Mac's name didn't resolve, so nothing was sent.
        case notFound(String)
    }

    let hostname: String
    let port: UInt16

    private(set) var status: Status = .idle
    private(set) var framebufferSize: CGSize?
    /// This Mac's scroll speed (from the ••• menu); nil = the global default.
    var scrollSpeedOverride: Double?
    static let defaultScrollSpeed = 3.0
    static var globalScrollSpeed: Double {
        UserDefaults.standard.object(forKey: "scrollSpeed") as? Double ?? defaultScrollSpeed
    }
    var effectiveScrollSpeed: Double { scrollSpeedOverride ?? Self.globalScrollSpeed }
    var inputMode: InputMode = UserDefaults.standard.string(forKey: "defaultInputMode").flatMap(InputMode.init(rawValue:)) ?? .trackpad
    let modifiers = ModifierState()
    let isDemo: Bool
    /// Observe or control. Input reaches the Mac only in control, and only once this connection
    /// has drawn a frame, so nothing is sent at a screen the user hasn't seen.
    private(set) var gate = ControlGate()
    /// Last time input was dropped because the session was observing (throttled). The chrome
    /// nudges its Observe/Control switch when it changes.
    private(set) var lastBlockedInput: Date?

    /// The Mac's cursor is the text I-beam (heuristic from its shape).
    private(set) var cursorIsTextBeam = false
    /// Bumped when the user clicks into text (I-beam) — the shell opens the compose box.
    private(set) var composeRequests = 0
    /// Open the compose box automatically on a click into text. Read live, so the Settings
    /// switch applies to a session that's already open.
    var autoCompose: Bool { UserDefaults.standard.object(forKey: "autoCompose") as? Bool ?? true }
    /// Off once the user closes the compose box, until the pointer leaves text: in a document
    /// the whole window is an I-beam, and every click would otherwise reopen it.
    @ObservationIgnored private var autoComposeArmed = true
    /// Clipboard text waiting for the user to confirm before it's typed (multi-line or long).
    var pendingPaste: String? {
        didSet { if pendingPaste == nil, oldValue != nil { pasteFromCompose = false } }
    }
    @ObservationIgnored var pasteFromCompose = false
    /// Counts confirmed pastes that came from the text box: it clears its text on each.
    var composePastes = 0
    /// The open text box's Return: true if it sent its waiting text (with Return).
    @ObservationIgnored var composeReturn: (owner: UUID, send: () -> Bool)?
    /// Zoomed in from the whole screen: the zoom button offers to go back out.
    private(set) var zoomedIn = false
    /// A dialog on the Mac's screen, read on this device: its buttons are offered as big buttons.
    /// Nothing read is logged, kept or sent anywhere.
    private(set) var popup: Popup?
    /// The dialog as it looked when read, shown on the card. In memory only, while it's offered.
    private(set) var popupPicture: UIImage?
    private(set) var popupNote: PopupNote?
    /// Bumped when a clicked dialog went away: the screen shows that it was answered.
    private(set) var answered = 0
    /// A button was tapped but the dialog had changed: it's being read again.
    private(set) var popupChecking = false
    /// Bumped by the pop-up card's Password button: the screen opens hidden typing.
    private(set) var passwordRequests = 0
    /// Bumped when the saved password was typed on the Mac (not sent): the screen says so.
    private(set) var passwordsTyped = 0
    /// The Mac's lock screen is showing: the lock card offers its password.
    private(set) var macLocked = false
    /// Where unlocking has got to on the lock card.
    private(set) var lockNote: LockNote?
    /// The lock card was hidden. The Mac may still be locked, so nothing is typed blind until
    /// it's seen unlocked.
    private(set) var lockCardClosed = false
    /// The offered dialog was hidden. It may still be on the Mac, so nothing is typed blind
    /// until it's gone.
    private(set) var dismissedPopup: Popup?
    /// A short note under the Control switch.
    private(set) var toast: Toast?
    /// Set by the coordinator: this Mac's saved password can be typed (Face ID, Tailscale).
    @ObservationIgnored var savedPasswordTypable = false
    /// Set by the coordinator: this connection signed in with the saved password, so it's this
    /// Mac's current one.
    var signedInWithSavedPassword = false
    /// Typing on the Mac as you speak.
    let dictation = LiveDictation()
    /// Read live, so the Settings switch applies to a session that's already open.
    var popupHelperEnabled: Bool { UserDefaults.standard.object(forKey: "popupHelper") as? Bool ?? true }
    /// Recent connection events (state, auth, framebuffer, clipboard) for the diagnostics sheet.
    private(set) var eventLog: [String] = []

    // MARK: Canvas state (not observed — read by the canvas every frame)

    @ObservationIgnored var viewport = Viewport() {
        didSet { if zoomedIn == viewport.isFit { zoomedIn = !viewport.isFit } }
    }
    /// Pointer position in framebuffer pixels.
    @ObservationIgnored private(set) var pointer: CGPoint = .zero
    @ObservationIgnored private(set) var surface: SurfaceBox?
    @ObservationIgnored private(set) var cursor: CursorBox?
    @ObservationIgnored let frameDirty = DirtyFlag()
    /// Where the Mac's screen changed, fed by the connection; the pop-up helper reads from it.
    @ObservationIgnored let updates = UpdateTracker()
    @ObservationIgnored private var popupReadAt: TimeInterval = 0
    @ObservationIgnored private var dismissedPicture: UIImage?
    /// A read is under way: another waits rather than reading the same pixels twice.
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var pendingScan = CGRect.null
    @ObservationIgnored private var pendingRecent = CGRect.null
    @ObservationIgnored private var lastScan: TimeInterval = -.infinity
    @ObservationIgnored private var lastWholeScan: TimeInterval = -.infinity
    /// Clicks on dialog buttons so far: a read that started before one is out of date.
    @ObservationIgnored private var answers = 0
    @ObservationIgnored private var lastAnswer: (popup: Popup, label: String, wasDefault: Bool, t: TimeInterval)?
    @ObservationIgnored private var pendingAnswer: (label: String, at: CGPoint, t: TimeInterval)?
    @ObservationIgnored private var lockedHereAt: TimeInterval?
    @ObservationIgnored private var unlockCheck: Task<Void, Never>?
    /// How long after Return the lock screen is looked at again (shorter in tests).
    @ObservationIgnored var unlockCheckDelay: Duration = .seconds(2)
    /// The demo's pretend lock screen: on from Lock until a typed password is sent.
    @ObservationIgnored private var demoLocked = false
    /// The last password that went in was the saved one.
    @ObservationIgnored private var sentPasswordWasSaved = false
    @ObservationIgnored private var passwordSentAt: TimeInterval?
    /// When and where the left button went down, so a plain click into text can open the text box.
    @ObservationIgnored private var leftPress: (t: TimeInterval, at: CGPoint)?
    @ObservationIgnored weak var display: SessionDisplay?
    /// Called with the pointer (framebuffer pixels) on every click or button press — the canvas
    /// uses it for click ripples, whichever surface the click came from.
    @ObservationIgnored var clickObserver: ((CGPoint) -> Void)?
    /// A mouse button is held (dragging) — the canvas shows its precision loupe.
    @ObservationIgnored private(set) var isButtonHeld = false
    /// A finger is steering the pointer slowly — the canvas shows its loupe for that too.
    @ObservationIgnored var aim = AimTracker()
    /// The floating controls over the canvas, in window coordinates (set by the session screen).
    @ObservationIgnored var chromeFrame: CGRect = .null
    /// The pointer is under those controls: they fade and let touches through until it leaves.
    var pointerUnderChrome = false

    @ObservationIgnored private var connection: VNCConnection?
    @ObservationIgnored private var bridge: ConnectionBridge?
    @ObservationIgnored private var userDisconnecting = false
    @ObservationIgnored private var pendingMove = false
    @ObservationIgnored private var heldModifiers: [VNCKeyCode] = []
    @ObservationIgnored private var heldButton: VNCMouseButton?
    @ObservationIgnored private var log: (@Sendable (String) -> Void)?

    init(hostname: String, port: UInt16 = 5900) {
        self.hostname = hostname
        self.port = port
        self.isDemo = false
    }

    private init(demo: Void) {
        hostname = "demo"
        port = 0
        isDemo = true
        if let box = DemoFramebuffer.make() {
            surface = box
            framebufferSize = box.size
            viewport.setContentSize(box.size)
            pointer = CGPoint(x: box.size.width / 2, y: box.size.height / 2)
            // As if the whole screen had just drawn, dialog included.
            updates.reset(size: box.size)
            updates.record(CGRect(origin: .zero, size: box.size), at: -1)
        }
        status = .connected
        // Starts observing, like a real Mac, so the demo teaches the switch.
        gate = .ready
    }

    /// A session on a generated test pattern, no network. For layout checks and screenshots.
    static func demo() -> VNCSession { VNCSession(demo: ()) }

    // MARK: Connection

    /// - Parameters:
    ///   - address: the already-checked address to connect to, instead of resolving `hostname` again.
    ///   - allowOtherAuth: answer sign-in requests other than a macOS one.
    func connect(username: String, password: String, address: String? = nil, allowOtherAuth: Bool = false) {
        connect(credentials: .init(username: username, password: password), address: address,
                allowOtherAuth: allowOtherAuth, log: { [weak self] line in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.note(line) } }
        })
    }

    func note(_ line: String) {
        let stamp = Date.now.formatted(date: .omitted, time: .standard)
        eventLog.append("\(stamp)  \(line)")
        if eventLog.count > 200 { eventLog.removeFirst(eventLog.count - 200) }
    }

    /// `credentials == nil` → the auth request is answered with nothing (smoke test).
    func connect(credentials: ConnectionBridge.Credentials?, address: String? = nil, allowOtherAuth: Bool = false,
                 log: (@Sendable (String) -> Void)? = nil) {
        guard !isDemo else { return }
        tearDown()
        gate.connectionStarted()
        modifiers.reset()
        self.log = log
        let settings = VNCConnection.Settings(isDebugLoggingEnabled: false,
                                              hostname: address ?? hostname,
                                              port: port,
                                              isShared: true,
                                              isScalingEnabled: false,
                                              useDisplayLink: false,
                                              inputMode: .forwardAllKeyboardShortcutsAndHotKeys,
                                              isClipboardRedirectionEnabled: false,
                                              colorDepth: .depth24Bit,
                                              frameEncodings: .default)
        let connection = VNCConnection(settings: settings)
        connection.isUnauthenticatedAccessAllowed = allowOtherAuth   // a Mac with no sign-in at all
        let bridge = ConnectionBridge(session: self, credentials: credentials, allowOtherAuth: allowOtherAuth,
                                      dirty: frameDirty, updates: updates, log: log)
        connection.delegate = bridge
        connection.clipboardDelegate = bridge
        self.connection = connection
        self.bridge = bridge
        userDisconnecting = false
        status = .connecting
        connection.connect()
    }

    func disconnect() {
        dictation.cancel()
        guard !isDemo else { return }
        userDisconnecting = true
        releaseHeldInput()
        connection?.disconnect()
        if connection == nil { status = .disconnected(nil) }
    }

    /// Shows `failure` without connecting (e.g. the password would leave Tailscale).
    func block(_ failure: Failure) {
        guard !isDemo else { return }
        tearDown()
        gate.connectionEnded()
        modifiers.reset()
        status = .disconnected(failure)
    }

    private func tearDown() {
        dictation.cancel()
        connection?.delegate = nil
        connection?.disconnect()
        connection = nil
        bridge = nil
        heldModifiers = []
        heldButton = nil
        isButtonHeld = false
        pendingMove = false
        forgetPopup()
    }

    // Called by ConnectionBridge on the main actor. Callbacks from a superseded connection are dropped.

    func bridge(_ b: ConnectionBridge, didChange s: VNCConnection.Status, authFailed: Bool, authRefused: Bool, message: String?) {
        guard b === bridge else { return }
        switch s {
        case .connecting: status = .connecting
        case .connected: status = .connected
        case .disconnecting: break
        case .disconnected:
            if userDisconnecting { status = .disconnected(nil) }
            else if authRefused { status = .disconnected(.insecureAuthentication) }
            else if authFailed { status = .disconnected(.authenticationFailed) }
            else if let message { status = .disconnected(.network(message)) }
            else { status = .disconnected(.closedByServer) }
            connection?.delegate = nil
            connection = nil
            bridge = nil
            gate.connectionEnded()
            invalidatePendingInput()
            dictation.cancel()
            forgetPopup()
        }
    }

    /// The first framebuffer update since this connection began or the framebuffer was resized.
    func bridgeDidReceiveFrame(_ b: ConnectionBridge) {
        guard b === bridge else { return }
        gate.frameArrived()
    }

    func bridge(_ b: ConnectionBridge, didSetFramebuffer box: SurfaceBox) {
        guard b === bridge else { return }
        // A new or resized framebuffer: input waits for a frame drawn at the new geometry.
        gate.geometryChanged()
        invalidatePendingInput()
        let firstFrame = surface == nil
        forgetPopup()
        surface = box
        framebufferSize = box.size
        viewport.setContentSize(box.size)
        if firstFrame || pointer.x >= box.size.width || pointer.y >= box.size.height {
            pointer = CGPoint(x: box.size.width / 2, y: box.size.height / 2)
        }
        display?.framebufferDidChange()
    }

    func bridge(_ b: ConnectionBridge, didReceiveClipboard text: String) {
        guard b === bridge else { return }
        guard !text.isEmpty else { return }
        UIPasteboard.general.setShortLivedText(text)
    }

    func bridge(_ b: ConnectionBridge, didUpdateCursor box: CursorBox) {
        guard b === bridge else { return }
        cursor = box
        cursorIsTextBeam = Self.looksLikeTextBeam(box)
        if !cursorIsTextBeam { autoComposeArmed = true }
        display?.cursorDidChange()
    }

    // MARK: Pointer (framebuffer pixels)

    /// One-handed zoom: from the whole screen in to where the Mac's controls are big enough to
    /// aim at, centred on the pointer; from any zoom, back out to the whole screen.
    /// With a dialog on screen, in on the dialog instead.
    func toggleZoom() {
        if viewport.isFit, let popup {
            viewport.zoom(toShow: popup.region)
        } else if viewport.isFit {
            let readable = Viewport.readableScale(contentWidth: framebufferSize?.width ?? 0)
            viewport.zoom(toScale: max(readable, viewport.fitScale * 2), around: pointer)
        } else {
            viewport.zoomToFit()
        }
        display?.viewportDidChange()
    }

    /// Moves the local pointer; the move is sent on the next `flushPointer()` (once per frame).
    func movePointer(to p: CGPoint) {
        guard canSendInput else { noteBlockedInput(); return }
        pointer = viewport.clampToContent(p)
        pendingMove = true
    }

    func flushPointer() {
        guard pendingMove else { return }
        pendingMove = false
        guard canSendInput else { return }
        let (x, y) = wirePointer
        connection?.mouseMove(x: x, y: y)
    }

    func click(_ button: VNCMouseButton) {
        guard canSendInput else { noteBlockedInput(); return }
        buttonDown(button)
        buttonUp(button)
    }

    /// The user closed the compose box: don't reopen it until the pointer has left text.
    func composeDismissed() { autoComposeArmed = false }

    /// The key bar's and deck's Return: sends the text box's waiting text first, if there is any,
    /// so a password isn't left unsent behind an empty Return.
    func pressReturnKey() {
        if composeReturn?.send() == true { return }
        press(.return)
    }

    /// After a left click, give the Mac a moment to update the cursor shape; if it's the text
    /// I-beam, the click was (very likely) into text → ask the shell for the compose box.
    private func checkForTextClick() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, self.status == .connected, self.cursorIsTextBeam, self.autoComposeArmed else { return }
            self.composeRequests += 1
        }
    }

    /// I-beam: taller than wide, hotspot near the middle. (Arrows have a top-left hotspot;
    /// crosshairs/move cursors are square.)
    static func looksLikeTextBeam(_ c: CursorBox) -> Bool {
        guard !c.hidden, let img = c.image else { return false }
        let w = CGFloat(img.width), h = CGFloat(img.height)
        guard w > 0, h > 0, w < h * 0.7 else { return false }
        let fx = c.hotspot.x / w, fy = c.hotspot.y / h
        return (0.25...0.75).contains(fx) && (0.3...0.7).contains(fy)
    }

    /// Presses a mouse button with the latched/locked modifiers held until `buttonUp`.
    func buttonDown(_ button: VNCMouseButton) {
        guard canSendInput else { noteBlockedInput(); return }
        flushPointer()
        heldModifiers = modifiers.consume()
        heldModifiers.forEach { connection?.keyDown($0) }
        let (x, y) = wirePointer
        connection?.mouseButtonDown(button, x: x, y: y)
        heldButton = button
        isButtonHeld = true
        leftPress = button == .left ? (ProcessInfo.processInfo.systemUptime, pointer) : nil
        clickObserver?(pointer)
    }

    /// Always goes out for a held button, even after control ends, so nothing stays pressed.
    func buttonUp(_ button: VNCMouseButton) {
        guard heldButton != nil else { return }
        flushPointer()
        let (x, y) = wirePointer
        connection?.mouseButtonUp(button, x: x, y: y)
        heldButton = nil
        isButtonHeld = false
        heldModifiers.reversed().forEach { connection?.keyUp($0) }
        heldModifiers = []
        // A plain click (from any surface: canvas, deck, key bar), not a drag or a long press.
        if button == .left, let press = leftPress, ProcessInfo.processInfo.systemUptime - press.t < 0.6,
           press.at.distance(to: pointer) < 2, canSendInput, autoCompose, autoComposeArmed {
            checkForTextClick()
        }
        leftPress = nil
    }

    func scroll(_ wheel: VNCMouseWheel, steps: UInt32) {
        guard steps > 0 else { return }
        guard canSendInput else { noteBlockedInput(); return }
        flushPointer()
        let (x, y) = wirePointer
        connection?.mouseWheel(wheel, x: x, y: y, steps: steps)
    }

    private var wirePointer: (UInt16, UInt16) {
        (UInt16(clamping: Int(pointer.x.rounded())), UInt16(clamping: Int(pointer.y.rounded())))
    }

    private func releaseHeldInput() {
        if let heldButton { buttonUp(heldButton) }
    }

    // MARK: Observe / control

    var canSendInput: Bool { gate.allowsInput(connected: status == .connected) }

    /// Switches to control if connected and this connection has drawn a frame.
    @discardableResult
    func requestControl() -> Bool {
        gate.requestControl(connected: status == .connected)
    }

    func observe() {
        gate.observe()
        invalidatePendingInput()
        dictation.cancel()
    }

    /// Starts or stops typing on the Mac as you speak. Starting it takes control.
    func toggleDictation() {
        if dictation.isOn { dictation.stop(); return }
        guard lockCardClosed, !macLocked, popup == nil, dismissedPopup == nil else { startDictation(); return }
        // The lock card was hidden: look whether the Mac is still locked first.
        Task {
            if await lockFieldShowing() == false { lockCardClosed = false }
            startDictation()
        }
    }

    private func startDictation() {
        guard !dictation.isOn else { return }
        if let reason = typingBlockedReason {
            showToast(reason, symbol: "mic.slash")
            return
        }
        if !canSendInput { requestControl() }
        guard canSendInput else { noteBlockedInput(); return }
        // A space or a word must never land in a dialog or the lock screen: before each phrase
        // the screen is looked at where it changed, and dictation stops instead.
        dictation.start(checking: { [weak self] in
            await self?.screenClearForTyping() ?? false
        }, typing: { [weak self] phrase in
            guard let self, typingBlockedReason == nil else { return false }
            return typeRaw(phrase)
        })
    }

    /// Why words typed blind mustn't go to the Mac now: they'd land in a dialog (shown or
    /// hidden) or on the lock screen. nil: nothing in the way that's known of.
    var typingBlockedReason: String? {
        if popup != nil || dismissedPopup != nil { return "Answer the pop-up first" }
        if macLocked || lockCardClosed { return "Unlock the Mac first" }
        return nil
    }

    /// Looks where the screen just changed, now rather than at the next regular look, so a
    /// dialog that appeared since then is found before more is typed.
    func screenClearForTyping() async -> Bool {
        var waited = 0
        while reading, waited < 40 {
            try? await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
        let now = ProcessInfo.processInfo.systemUptime
        for area in updates.settledAreas(at: now, quiet: 0.15) {
            pendingScan = pendingScan.union(area)
            pendingRecent = pendingRecent.union(area)
        }
        if !pendingScan.isNull, !reading {
            lastScan = -.infinity
            await lookForPopup(now: now)
        }
        return typingBlockedReason == nil
    }

    /// Releases a held button and drops an unsent pointer move.
    func dropPointerInput() {
        releaseHeldInput()
        pendingMove = false
    }

    /// Drops everything in flight, latched modifiers included.
    func invalidatePendingInput() {
        dropPointerInput()
        modifiers.reset()
    }

    func noteBlockedInput() {
        if let last = lastBlockedInput, Date.now.timeIntervalSince(last) < 1.5 { return }
        lastBlockedInput = .now
    }

    // MARK: Keyboard

    /// Raw key events (hardware keyboard). No sticky modifiers applied. Key-ups always go out,
    /// so a key can't stay down on the Mac.
    func keyDown(_ key: VNCKeyCode) {
        guard canSendInput else { noteBlockedInput(); return }
        connection?.keyDown(key)
    }
    func keyUp(_ key: VNCKeyCode) { connection?.keyUp(key) }

    /// Down + up, wrapped in the latched/locked modifiers.
    func press(_ key: VNCKeyCode) {
        withModifiers { $0.tap(key) }
    }

    /// Types text, wrapped in the latched/locked modifiers. \n → Return, \t → Tab.
    func type(_ text: String) {
        let codes = KeyMapping.keyCodes(for: text)
        guard !codes.isEmpty else { return }
        withModifiers { c in codes.forEach(c.tap) }
    }

    private func withModifiers(_ body: (VNCConnection) -> Void) {
        guard canSendInput else { noteBlockedInput(); return }
        let mods = modifiers.consume()
        guard let c = connection else { return }
        mods.forEach { c.keyDown($0) }
        body(c)
        mods.reversed().forEach { c.keyUp($0) }
    }

    // MARK: Clipboard

    /// iPhone → Mac: types `text` into whatever has focus on the Mac — the same path as the
    /// compose box. (No clipboard message: macOS Screen Sharing ignores ClientCutText from
    /// non-Apple clients and can then swallow the keystrokes that follow.)
    func pasteToMac(_ text: String) {
        // Never submit: drop trailing line breaks, and type inner ones as Shift-Return (a soft
        // line break in chat and web apps, an ordinary newline in editors).
        let lines = KeyMapping.pasteLines(text)
        guard canSendInput else {
            noteBlockedInput()
            note("paste to Mac: nothing sent — observing")
            return
        }
        guard !lines.isEmpty, let c = connection else {
            note("paste to Mac: nothing sent\(connection == nil ? " — not connected" : "")")
            return
        }
        note("paste to Mac: typing \(lines.reduce(0) { $0 + $1.count }) chars")
        for (i, line) in lines.enumerated() {
            KeyMapping.keyCodes(for: line).forEach(c.tap)
            if i < lines.count - 1 {
                c.keyDown(.shift); c.tap(.return); c.keyUp(.shift)
            }
        }
    }

    /// Types text without applying the sticky modifiers (compose box). False if nothing was sent
    /// (observing, or not connected), so the caller can keep the text.
    @discardableResult
    func typeRaw(_ text: String) -> Bool {
        guard canSendInput else { noteBlockedInput(); return false }
        if isDemo { return true }
        guard let c = connection else { return false }
        KeyMapping.keyCodes(for: text).forEach(c.tap)
        return true
    }

    // MARK: Snapshot

    /// The part of the Mac's screen currently visible on the canvas, as an image (for Live Text).
    func visibleSnapshot() -> UIImage? {
        guard let box = surface else { return nil }
        let vp = viewport, visible = vp.visibleRect
        let a = vp.clampToContent(vp.toContent(CGPoint(x: visible.minX, y: visible.minY)))
        let b = vp.clampToContent(vp.toContent(CGPoint(x: visible.maxX, y: visible.maxY)))
        var crop = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).integral
        if crop.width <= 8 || crop.height <= 8 { crop = CGRect(origin: .zero, size: box.size) }
        return Self.image(of: box, in: crop).map { UIImage(cgImage: $0) }
    }

    /// Part of the framebuffer (pixels) copied into memory we own. Only the rows it covers are
    /// read. Safe off the main actor.
    nonisolated static func image(of box: SurfaceBox, in rect: CGRect) -> CGImage? {
        let surf = box.surface
        let crop = rect.integral.intersection(CGRect(x: 0, y: 0, width: surf.width, height: surf.height))
        guard !crop.isNull, crop.width >= 1, crop.height >= 1 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        surf.lock(options: .readOnly, seed: nil)
        defer { surf.unlock(options: .readOnly, seed: nil) }
        // Copy into memory we own while the surface is locked; an image that only wraps the
        // surface would keep reading it after the decoder rewrites or frees it.
        let rowBytes = surf.bytesPerRow, rows = Int(crop.height)
        guard let provider = CGDataProvider(dataInfo: nil, data: surf.baseAddress.advanced(by: Int(crop.minY) * rowBytes),
                                            size: rows * rowBytes, releaseData: { _, _, _ in }),
              let band = CGImage(width: surf.width, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                 space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                 shouldInterpolate: false, intent: .defaultIntent),
              let copy = CGContext(data: nil, width: Int(crop.width), height: rows,
                                   bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        copy.draw(band, in: CGRect(x: -crop.minX, y: 0, width: CGFloat(surf.width), height: CGFloat(rows)))
        return copy.makeImage()
    }

    // MARK: Pop-ups

    /// What the card says about the dialog, after a tap.
    enum PopupNote: Equatable {
        /// The same dialog is still there after `clicked` was clicked (or pressed with a key).
        /// `wasDefault`: it was the highlighted button, which Return also presses.
        case stillOpen(clicked: String, wasDefault: Bool)
        /// A password went in and the same password dialog is still there (wrong, empty, or a
        /// second prompt that looks the same). `saved`: it was the saved password.
        case passwordRefused(saved: Bool)
        /// The saved password was typed into it; it hasn't been sent yet.
        case passwordTyped
    }

    /// Watches for dialogs while the session screen is shown (its `.task` runs this).
    func watchForPopups() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            await lookForPopup(now: ProcessInfo.processInfo.systemUptime)
        }
    }

    /// One look: reads where the screen settled after changing, and where the offered dialog's
    /// buttons redrew. At most about once a second (the whole screen at most every 3 s, never in
    /// Low Power Mode or when the phone is hot), on-device, never while the screen is churning
    /// (a video never settles).
    func lookForPopup(now: TimeInterval) async {
        guard popupHelperEnabled else {
            if popup != nil || dismissedPopup != nil || macLocked || lockCardClosed { forgetPopup() }
            return
        }
        guard !reading, status == .connected, gate.hasFreshFrame, let box = surface else { return }
        for area in updates.settledAreas(at: now) {
            pendingScan = pendingScan.union(area)
            pendingRecent = pendingRecent.union(area)
        }
        if let popup {
            // Something drew near its buttons. If they look exactly as read (a caret blinking
            // beside them isn't a change), nothing to do; otherwise read the dialog again.
            if updates.changed(popup.buttonsRect.insetBy(dx: -8, dy: -8), since: popupReadAt) {
                if buttonsUnchanged(popup, in: box) { popupReadAt = now } else { pendingScan = pendingScan.union(popup.region) }
            }
            // Read the dialog whole, or a part of it would look like it went away.
            if pendingScan.intersects(popup.region) { pendingScan = pendingScan.union(popup.region) }
        }
        guard !pendingScan.isNull, now - lastScan >= 1 else { return }
        let screen = CGRect(origin: .zero, size: box.size)
        let big = pendingScan.width * pendingScan.height > 0.5 * screen.width * screen.height
        if big {
            let info = ProcessInfo.processInfo
            if info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                pendingScan = .null
                pendingRecent = .null
                popupChecking = false
                pendingAnswer = nil
                return
            }
            guard now - lastWholeScan >= 3 else { return }
            lastWholeScan = now
        }
        let area = big ? screen : pendingScan.insetBy(dx: -64, dy: -64).intersection(screen).integral
        // A whole-screen change (a switch of app or Space) is no hint where a dialog is.
        let recent: CGRect? = big || pendingRecent.isNull ? nil : pendingRecent
        pendingScan = .null
        pendingRecent = .null
        lastScan = now
        let clicks = answers

        reading = true
        let result = await Task.detached(priority: .utility) { () -> PopupReader.Result? in
            guard let image = Self.image(of: box, in: area) else { return nil }
            return PopupReader.read(image, origin: area.origin, screen: box.size, recent: recent)
        }.value
        reading = false
        // Superseded: another connection or framebuffer, or a button was clicked meanwhile (this
        // read may show the dialog from before the click).
        guard surface?.surface === box.surface, status == .connected, clicks == answers else {
            popupChecking = false
            return
        }
        if let locked = result?.locked { noteLockScreen(locked, now: now) }
        let found = result?.popup
        // It changed while it was read: read it again.
        if let found, !buttonsUnchanged(found, in: box) {
            pendingScan = pendingScan.union(found.region)
            return
        }
        popupChecking = false
        if let found {
            if let dismissed = dismissedPopup, found.isSame(as: dismissed) { return }
            dismissedPopup = nil
            dismissedPicture = nil
            if dictation.isOn {
                dictation.cancel()
                showToast("Dictation stopped: pop-up on the Mac", symbol: "mic.slash")
            }
            popupNote = note(for: found, now: now)
            if case .passwordRefused = popupNote { requestPasswordEntry() }
            if popup != found { popup = found }
            popupPicture = result?.picture.map { UIImage(cgImage: $0, scale: 2, orientation: .up) }
            popupReadAt = now
            if let wanted = pendingAnswer, now - wanted.t < 4,
               let b = found.buttons.first(where: { $0.label == wanted.label && $0.center.distance(to: wanted.at) < 24 }) {
                // Tapped while it was being checked: the same button is still there, so click it.
                pendingAnswer = nil
                if canSendInput { click(b, in: found) }
            }
        } else {
            if let current = popup, area.contains(current.buttonsRect) {
                popup = nil
                popupPicture = nil
                popupNote = nil
            }
            if let dismissed = dismissedPopup, area.contains(dismissed.buttonsRect) {
                dismissedPopup = nil
                dismissedPicture = nil
            }
            if let last = lastAnswer, now - last.t < 6, area.contains(last.popup.buttonsRect) {
                lastAnswer = nil
                answered += 1
                showToast("Answered", symbol: "checkmark.circle.fill")
            }
        }
        if let wanted = pendingAnswer, now - wanted.t >= 4 { pendingAnswer = nil }
    }

    private func note(for found: Popup, now: TimeInterval) -> PopupNote? {
        let shown = popup?.isSame(as: found) == true
        let clicked = lastAnswer.map { now - $0.t < 6 && found.isSame(as: $0.popup) } ?? false
        if found.asksForPassword, let sent = passwordSentAt, now - sent < 8, shown || clicked {
            passwordSentAt = nil
            lastAnswer = nil
            return .passwordRefused(saved: sentPasswordWasSaved)
        }
        if clicked, let last = lastAnswer {
            lastAnswer = nil
            return .stillOpen(clicked: last.label, wasDefault: last.wasDefault)
        }
        // The same dialog keeps its note until it changes.
        return shown ? popupNote : nil
    }

    /// The dialog's buttons look exactly as they did when read.
    private func buttonsUnchanged(_ popup: Popup, in box: SurfaceBox) -> Bool {
        popup.buttons.allSatisfy { $0.signature != 0 && Self.signature(of: $0, in: box) == $0.signature }
    }

    nonisolated static func signature(of button: PopupButton, in box: SurfaceBox) -> UInt64 {
        signature(of: button.faceRect, in: box)
    }

    nonisolated static func signature(of rect: CGRect, in box: SurfaceBox) -> UInt64 {
        let r = rect.integral.intersection(CGRect(origin: .zero, size: box.size))
        guard !r.isNull, let image = image(of: box, in: r) else { return 0 }
        return PopupReader.signature(of: r, in: image, origin: r.origin)
    }

    /// Clicks one of the offered dialog's buttons on the Mac. Tapping it is the choice to
    /// control the Mac, so it takes control first (which still needs a fresh frame). It clicks
    /// only if the button looks exactly as it did when read; otherwise the dialog is read again
    /// and the same button, if it's still there, is clicked then.
    @discardableResult
    func answer(_ button: PopupButton) -> Bool {
        guard let popup, popup.buttons.contains(button) else { return false }
        if !canSendInput { requestControl() }
        guard canSendInput, let box = surface else { noteBlockedInput(); return false }
        guard button.signature != 0, Self.signature(of: button, in: box) == button.signature else {
            popupChecking = true
            pendingAnswer = (button.label, button.center, ProcessInfo.processInfo.systemUptime)
            pendingScan = pendingScan.union(popup.region)
            lastScan = -.infinity
            return false
        }
        // Any button but a cancel one sends the password (Allow and Always Allow both do): if
        // the dialog stays, it was refused.
        if !PopupScout.isCancelLike(button.label), popup.asksForPassword || popupNote == .passwordTyped { notePasswordSent() }
        click(button, in: popup)
        return true
    }

    private func click(_ button: PopupButton, in popup: Popup) {
        movePointer(to: button.center)
        rawClick()
        didAnswer(popup, clicked: button.label, wasDefault: button.isDefault)
        // A Touch ID prompt's Use Password… brings up a password field: be ready to type
        // (unless the card can type the saved password into it).
        if button.label == "Use Password...", !savedPasswordTypable { requestPasswordEntry() }
        viewport.follow(pointer)
        display?.viewportDidChange()
    }

    /// For a dialog that ignored a click on its highlighted button: Return presses it from the
    /// keyboard.
    func pressReturnForPopup() {
        guard let popup, let button = popup.buttons.first(where: \.isDefault) else { return }
        if !canSendInput { requestControl() }
        guard canSendInput else { noteBlockedInput(); return }
        if popup.asksForPassword || popupNote == .passwordTyped { notePasswordSent() }
        rawTap(.return)
        didAnswer(popup, clicked: button.label, wasDefault: true)
    }

    /// For a dialog that ignored a click on a cancel button: Escape presses it from the keyboard.
    func pressEscapeForPopup() {
        guard let popup, case .stillOpen(let label, _) = popupNote, PopupScout.isCancelLike(label) else { return }
        if !canSendInput { requestControl() }
        guard canSendInput else { noteBlockedInput(); return }
        rawTap(.escape)
        didAnswer(popup, clicked: label, wasDefault: false)
    }

    /// A click where the pointer is, without the sticky modifiers (a latched ⌘ is for the
    /// user's next click, not a dialog's button), and not taken as a click into text.
    private func rawClick() {
        guard canSendInput else { return }
        flushPointer()
        let (x, y) = wirePointer
        connection?.mouseButtonDown(.left, x: x, y: y)
        connection?.mouseButtonUp(.left, x: x, y: y)
        clickObserver?(pointer)
    }

    /// One key, without the sticky modifiers.
    private func rawTap(_ key: VNCKeyCode) {
        guard canSendInput, !isDemo else { return }
        connection?.tap(key)
    }

    private func didAnswer(_ popup: Popup, clicked label: String, wasDefault: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        answers += 1
        lastAnswer = (popup, label, wasDefault, now)
        self.popup = nil
        popupPicture = nil
        popupNote = nil
        // Look again in a moment: gone means answered; still there means it ignored the click
        // (some system approvals ignore remote clicks), and the card says so.
        pendingScan = pendingScan.union(popup.region)
        lastScan = now
    }

    /// Hides the offered dialog until a different one appears. While it may still be there,
    /// shortcuts and dictation don't type.
    func dismissPopup() {
        dismissedPopup = popup
        dismissedPicture = popupPicture
        popup = nil
        popupPicture = nil
        popupNote = nil
    }

    /// Brings back the hidden dialog, and reads it again (it may have changed or gone).
    func unhidePopup() {
        guard let hidden = dismissedPopup else { return }
        dismissedPopup = nil
        popup = hidden
        popupPicture = dismissedPicture
        dismissedPicture = nil
        pendingScan = pendingScan.union(hidden.region)
        lastScan = -.infinity
    }

    /// Zooms in on the offered dialog.
    func showPopup() {
        guard let popup else { return }
        viewport.zoom(toShow: popup.region)
        display?.viewportDidChange()
    }

    /// The dialog wants a password: the screen opens hidden typing (iOS Passwords can fill it).
    func requestPasswordEntry() { passwordRequests += 1 }

    /// A password just went in: if its dialog (or the lock screen) stays, the card says so.
    func notePasswordSent() {
        if popup == nil, macLocked {
            startUnlockCheck(saved: lockNote == .typed)
            return
        }
        sentPasswordWasSaved = popupNote == .passwordTyped
        passwordSentAt = ProcessInfo.processInfo.systemUptime
    }

    /// The saved password was typed on the Mac (not sent). The card it was typed for says
    /// what's next.
    func notePasswordTyped(onLockScreen: Bool = false) {
        passwordsTyped += 1
        if onLockScreen, macLocked {
            lockNote = .typed
        } else if let popup, popup.asksForPassword {
            popupNote = .passwordTyped
            // Read it again so its picture shows the filled field.
            pendingScan = pendingScan.union(popup.region)
            lastScan = -.infinity
        } else {
            showToast("Password typed", symbol: "checkmark.circle.fill")
        }
    }

    /// The offered dialog is still on the Mac and looks exactly as read: its buttons (if it
    /// lost focus, its highlighted button turns grey) and its title. If not, it's read again.
    func popupStillShown(_ expected: Popup) -> Bool {
        guard let popup, popup.isSame(as: expected), let box = surface else { return false }
        let titleUnchanged = popup.titleSignature == 0 || Self.signature(of: popup.titleRect, in: box) == popup.titleSignature
        guard buttonsUnchanged(popup, in: box), titleUnchanged else {
            popupChecking = true
            pendingScan = pendingScan.union(popup.region)
            lastScan = -.infinity
            return false
        }
        return true
    }

    // MARK: Lock screen

    enum LockNote: Equatable {
        /// The saved password is in the lock screen's field; Return sends it.
        case typed
        /// Return was pressed: looking whether the Mac unlocked.
        case unlocking
        /// The lock screen is still asking. `saved`: the saved password was the one refused.
        case refused(saved: Bool)
    }

    private func noteLockScreen(_ locked: Bool, now: TimeInterval) {
        if locked {
            guard !lockCardClosed, !macLocked else { return }
            macLocked = true
            lockNote = nil
        } else {
            // Just locked from here: the lock screen may not have drawn yet.
            if let t = lockedHereAt, now - t < 10 { return }
            if lockNote == .unlocking { showToast("Unlocked", symbol: "lock.open.fill") }
            endLock()
        }
    }

    private func endLock() {
        unlockCheck?.cancel()
        unlockCheck = nil
        lockedHereAt = nil
        lockCardClosed = false
        macLocked = false
        lockNote = nil
    }

    /// Hides the lock card. Until the Mac is seen unlocked, shortcuts and dictation don't type.
    func closeLockCard() {
        unlockCheck?.cancel()
        lockCardClosed = true
        macLocked = false
        lockNote = nil
    }

    /// Brings the hidden lock card back.
    func showLockCard() {
        guard lockCardClosed else { return }
        lockCardClosed = false
        macLocked = true
        lockNote = nil
    }

    /// A sleeping display swallows the first key: Shift wakes it without typing anything.
    func wakeForTyping() {
        rawTap(.shift)
    }

    /// Return on the lock screen, then a look to see whether it unlocked.
    func pressReturnOnLockScreen() {
        if !canSendInput { requestControl() }
        guard canSendInput else { noteBlockedInput(); return }
        rawTap(.return)
        startUnlockCheck(saved: lockNote == .typed)
    }

    /// After a password went in on the lock screen: once it's had time to unlock, the lower
    /// middle of the screen is read. Its password field still there means it was refused.
    private func startUnlockCheck(saved: Bool) {
        lockNote = .unlocking
        lockedHereAt = nil
        if isDemo, saved { demoLocked = false }
        unlockCheck?.cancel()
        unlockCheck = Task { [weak self] in
            guard let delay = self?.unlockCheckDelay else { return }
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            var showing = await lockFieldShowing()
            if showing == true {
                // Slow to redraw, or refused: one more look.
                try? await Task.sleep(for: delay * 0.75)
                guard !Task.isCancelled else { return }
                showing = await lockFieldShowing()
            }
            guard !Task.isCancelled, lockNote == .unlocking else { return }
            switch showing {
            case true?: lockNote = .refused(saved: saved)
            case false?:
                endLock()
                showToast("Unlocked", symbol: "lock.open.fill")
            case nil: lockNote = nil   // no screen to read: the card offers the password again
            }
        }
    }

    /// Reads the lower middle of the Mac's screen for the lock screen's password field ("Enter
    /// Password"). A small read, so it runs in Low Power Mode too. nil: nothing to read.
    func lockFieldShowing() async -> Bool? {
        if isDemo { return demoLocked }
        guard status == .connected, let box = surface else { return nil }
        let size = box.size
        let band = CGRect(x: size.width * 0.25, y: size.height * 0.5, width: size.width * 0.5, height: size.height * 0.45).integral
        let lines = await Task.detached(priority: .userInitiated) { () -> [PopupScout.Line]? in
            guard let image = Self.image(of: box, in: band) else { return nil }
            return PopupReader.lines(in: image, origin: band.origin)
        }.value
        guard surface?.surface === box.surface, status == .connected, let lines else { return nil }
        return PopupScout.showsPasswordField(lines: lines, screen: size)
    }

    // MARK: Notes

    struct Toast: Equatable {
        let id = UUID()
        let text: String
        let symbol: String
        /// Long enough to read.
        var seconds: Double { max(2.5, Double(text.count) / 14) }
    }

    func showToast(_ text: String, symbol: String) {
        toast = Toast(text: text, symbol: symbol)
    }

    func dismissToast(_ toast: Toast) {
        if self.toast?.id == toast.id { self.toast = nil }
    }

    // MARK: Shortcuts

    /// Holds `modifiers` around one key, whatever the sticky modifiers are. Like a pop-up
    /// button, choosing a shortcut is the choice to control the Mac.
    private func chord(_ modifiers: [VNCKeyCode], _ key: VNCKeyCode) -> Bool {
        if !canSendInput { requestControl() }
        guard canSendInput else { noteBlockedInput(); return false }
        if isDemo { return true }
        guard let c = connection else { return false }
        modifiers.forEach { c.keyDown($0) }
        c.tap(key)
        modifiers.reversed().forEach { c.keyUp($0) }
        return true
    }

    /// Locks the Mac (Control-Command-Q). The lock card then offers its password.
    @discardableResult
    func lockMac() -> Bool {
        guard chord([.control, .command], VNCKeyCode(0x71)) else { return false }   // q
        unlockCheck?.cancel()
        lockedHereAt = ProcessInfo.processInfo.systemUptime
        lockCardClosed = false
        macLocked = true
        lockNote = nil
        if isDemo { demoLocked = true }
        return true
    }

    /// Opens an app with Spotlight: Command-Space, its name, Return. The pauses let Spotlight
    /// open and find it, and Return is pressed only if Spotlight is seen showing the name; if
    /// control is given up meanwhile, the rest isn't sent.
    @discardableResult
    func openApp(named name: String) async -> Bool {
        let name = SpotlightText.query(name)
        guard !name.isEmpty else { return false }
        // The lock card was hidden: look whether the Mac is still locked.
        if lockCardClosed, !macLocked, popup == nil, dismissedPopup == nil, await lockFieldShowing() == false {
            lockCardClosed = false
        }
        // Typed blind, the name and Return would go into the dialog or the lock screen.
        if let reason = typingBlockedReason {
            showToast(reason, symbol: "exclamationmark.circle")
            return false
        }
        let sent = ProcessInfo.processInfo.systemUptime
        guard chord([.command], .space) else { return false }
        try? await Task.sleep(for: .milliseconds(450))
        // Spotlight draws near the top centre. Nothing changed there: it didn't open, so stop.
        if !isDemo, let size = surface?.size {
            let spot = CGRect(x: size.width * 0.2, y: size.height * 0.06, width: size.width * 0.6, height: size.height * 0.42)
            if !updates.changed(spot, since: sent) {
                try? await Task.sleep(for: .milliseconds(350))
                guard updates.changed(spot, since: sent) else {
                    showToast("Spotlight didn't open", symbol: "magnifyingglass")
                    return false
                }
            }
        }
        guard canSendInput, typingBlockedReason == nil, typeRaw(name) else { return false }
        try? await Task.sleep(for: .milliseconds(900))
        guard canSendInput, typingBlockedReason == nil else { return false }
        if !isDemo {
            // Return goes only to Spotlight showing what was typed: anywhere else it could send
            // a message or confirm something.
            guard await spotlightShows(name) == true, canSendInput, typingBlockedReason == nil else {
                showToast("Spotlight didn't open. Check the Mac: \u{201C}\(name)\u{201D} may have been typed where the cursor was.",
                          symbol: "magnifyingglass")
                return false
            }
            rawTap(.return)
        }
        return true
    }

    /// Reads the top middle of the screen, where Spotlight's field is, for `name`.
    private func spotlightShows(_ name: String) async -> Bool? {
        guard status == .connected, let box = surface else { return nil }
        let size = box.size
        let band = CGRect(x: size.width * 0.2, y: size.height * 0.04, width: size.width * 0.6, height: size.height * 0.44).integral
        let lines = await Task.detached(priority: .userInitiated) { () -> [PopupScout.Line]? in
            guard let image = Self.image(of: box, in: band) else { return nil }
            return PopupReader.lines(in: image, origin: band.origin)
        }.value
        guard surface?.surface === box.surface, let lines else { return nil }
        return SpotlightText.shows(name, in: lines.map(\.text))
    }

    private func forgetPopup() {
        endLock()
        demoLocked = false
        popup = nil
        popupPicture = nil
        popupNote = nil
        popupChecking = false
        dismissedPopup = nil
        dismissedPicture = nil
        pendingScan = .null
        pendingRecent = .null
        pendingAnswer = nil
        lastAnswer = nil
    }

    // MARK: View commands

    func zoomToFit() {
        viewport.zoomToFit()
        display?.viewportDidChange()
    }

    func zoomToActualPixels() {
        viewport.zoomToActualPixels(around: pointer)
        display?.viewportDidChange()
    }
}

/// Observe vs control, and whether the current connection has drawn a frame at its current
/// geometry. Every connection starts observing; control is an explicit choice that needs a fresh
/// frame, and losing the connection ends it.
nonisolated struct ControlGate: Equatable, Sendable {
    enum Mode: Equatable, Sendable { case observe, control }

    private(set) var mode: Mode = .observe
    private(set) var hasFreshFrame = false
    /// Control ended because the connection did (a drop, or the app going to the background),
    /// not because the user chose to observe. The switch says so until the user picks again.
    private(set) var controlLost = false

    /// A frame is on screen and the session is observing (the demo's starting state).
    static var ready: ControlGate {
        var g = ControlGate()
        g.frameArrived()
        return g
    }

    /// Controlling, with a frame on screen.
    static var unlocked: ControlGate {
        var g = ready
        g.requestControl(connected: true)
        return g
    }

    func allowsInput(connected: Bool) -> Bool {
        connected && mode == .control && hasFreshFrame
    }

    /// True if control was granted.
    @discardableResult
    mutating func requestControl(connected: Bool) -> Bool {
        guard connected, hasFreshFrame else { return false }
        mode = .control
        controlLost = false
        return true
    }

    mutating func observe() {
        mode = .observe
        controlLost = false
    }

    mutating func connectionStarted() { endConnection() }

    mutating func connectionEnded() { endConnection() }

    private mutating func endConnection() {
        if mode == .control { controlLost = true }
        mode = .observe
        hasFreshFrame = false
    }

    /// The Mac's framebuffer was created or resized: wait for a frame at the new size.
    mutating func geometryChanged() { hasFreshFrame = false }

    mutating func frameArrived() { hasFreshFrame = true }
}

extension UIPasteboard {
    /// Writing never prompts (reading would). Local-only and short-lived: no Handoff, and it expires.
    func setShortLivedText(_ text: String) {
        setItems([[UTType.utf8PlainText.identifier: text]],
                 options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(600)])
    }
}

private extension VNCConnection {
    func tap(_ key: VNCKeyCode) {
        keyDown(key)
        keyUp(key)
    }
}
