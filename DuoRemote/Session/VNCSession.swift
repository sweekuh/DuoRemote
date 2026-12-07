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
                                      dirty: frameDirty, log: log)
        connection.delegate = bridge
        connection.clipboardDelegate = bridge
        self.connection = connection
        self.bridge = bridge
        userDisconnecting = false
        status = .connecting
        connection.connect()
    }

    func disconnect() {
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
        connection?.delegate = nil
        connection?.disconnect()
        connection = nil
        bridge = nil
        heldModifiers = []
        heldButton = nil
        isButtonHeld = false
        pendingMove = false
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
    func toggleZoom() {
        if viewport.isFit {
            viewport.zoom(toScale: max(Viewport.readableScale, viewport.fitScale * 2), around: pointer)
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
        if button == .left, autoCompose, autoComposeArmed { checkForTextClick() }
    }

    /// After a left click, give the Mac a moment to update the cursor shape; if it's the text
    /// I-beam, the click was (very likely) into text → ask the shell for the compose box.
    /// The user closed the compose box: don't reopen it until the pointer has left text.
    func composeDismissed() { autoComposeArmed = false }

    /// The key bar's and deck's Return: sends the text box's waiting text first, if there is any,
    /// so a password isn't left unsent behind an empty Return.
    func pressReturnKey() {
        if composeReturn?.send() == true { return }
        press(.return)
    }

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
        let surf = box.surface
        let vp = viewport, visible = vp.visibleRect
        let a = vp.clampToContent(vp.toContent(CGPoint(x: visible.minX, y: visible.minY)))
        let b = vp.clampToContent(vp.toContent(CGPoint(x: visible.maxX, y: visible.maxY)))
        var crop = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).integral
        if crop.width <= 8 || crop.height <= 8 { crop = CGRect(x: 0, y: 0, width: surf.width, height: surf.height) }

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        surf.lock(options: .readOnly, seed: nil)
        defer { surf.unlock(options: .readOnly, seed: nil) }
        // Copy into memory we own while the surface is locked; an image that only wraps the
        // surface would keep reading it after the decoder rewrites or frees it.
        guard let wrapped = CGContext(data: surf.baseAddress, width: surf.width, height: surf.height,
                                      bitsPerComponent: 8, bytesPerRow: surf.bytesPerRow, space: space, bitmapInfo: info)?.makeImage(),
              let copy = CGContext(data: nil, width: Int(crop.width), height: Int(crop.height),
                                   bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        copy.draw(wrapped, in: CGRect(x: -crop.minX, y: crop.maxY - CGFloat(surf.height),
                                      width: CGFloat(surf.width), height: CGFloat(surf.height)))
        return copy.makeImage().map { UIImage(cgImage: $0) }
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
