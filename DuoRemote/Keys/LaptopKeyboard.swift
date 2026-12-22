import SwiftUI
import UIKit

/// The laptop deck's keyboard. One UIKit view tracks every finger, so keys go out in the order they
/// were struck and a modifier can be held while others are pressed.
struct LaptopKeyboard: UIViewRepresentable {
    let session: VNCSession
    // Read by the parent's body, so a change redraws the keys.
    let modes: [Modifier: ModifierState.Mode]
    let held: Set<Modifier>
    let live: Bool

    init(session: VNCSession) {
        self.session = session
        modes = session.modifiers.mode
        held = session.modifiers.held
        live = session.canSendInput
    }

    func makeUIView(context: Context) -> LaptopKeyboardView { LaptopKeyboardView(session: session) }

    func updateUIView(_ view: LaptopKeyboardView, context: Context) {
        view.attach(session)
        view.show(modes: modes, held: held, live: live)
    }

    static func dismantleUIView(_ view: LaptopKeyboardView, coordinator: ()) { view.releaseAll() }
}

final class LaptopKeyboardView: UIView {
    private struct Press {
        let cap: LaptopKeyCap
        let time: TimeInterval
    }

    private var session: VNCSession
    private let caps: [[LaptopKeyCap]]
    private var presses: [ObjectIdentifier: Press] = [:]
    private var repeater = KeyRepeater()
    private var repeating: ObjectIdentifier?
    private var modes: [Modifier: ModifierState.Mode] = [:]
    private var held: Set<Modifier> = []
    private var fnLatched = false
    /// fn has already changed a key, so lifting it doesn't latch it.
    private var fnUsed = false
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    init(session: VNCSession) {
        self.session = session
        caps = LaptopKeyLayout.rows.map { $0.map { LaptopKeyCap(key: $0.key) } }
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        for cap in caps.joined() {
            cap.onActivate = { [weak self] key in self?.activate(key) }
            addSubview(cap)
        }
        redraw()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func attach(_ s: VNCSession) {
        guard s !== session else { return }
        releaseAll()
        session = s
    }

    func show(modes: [Modifier: ModifierState.Mode], held: Set<Modifier>, live: Bool) {
        self.modes = modes
        self.held = held
        alpha = live ? 1 : 0.45
        redraw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (row, cells) in zip(caps, LaptopKeyLayout.cells(in: bounds.size)) {
            for (cap, cell) in zip(row, cells) { cap.frame = cell.insetBy(dx: 2.5, dy: 2.5) }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { releaseAll() } else { haptic.prepare() }
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let at = LaptopKeyLayout.position(at: touch.location(in: self), in: bounds.size) else { continue }
            down(caps[at.row][at.column], id: ObjectIdentifier(touch), time: touch.timestamp)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { up(ObjectIdentifier(touch), time: touch.timestamp, cancelled: false) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { up(ObjectIdentifier(touch), time: touch.timestamp, cancelled: true) }
    }

    private func down(_ cap: LaptopKeyCap, id: ObjectIdentifier, time: TimeInterval) {
        guard session.canSendInput else { session.noteBlockedInput(); return }
        presses[id] = Press(cap: cap, time: time)
        haptic.impactOccurred(intensity: 0.7)
        switch cap.key {
        case let .modifier(m):
            session.modifierDown(m)
        case .fn:
            fnUsed = false
        default:
            // Like a real keyboard, a new key ends the last one's repeat.
            repeater.end()
            repeating = id
            let key = cap.key, fn = fnActive
            repeater.begin(repeats: key.repeats) { [weak self] in self?.send(key, fn: fn) }
            if fn { fnUsed = true; fnLatched = false }
        }
        redraw()
    }

    private func up(_ id: ObjectIdentifier, time: TimeInterval, cancelled: Bool) {
        guard let press = presses.removeValue(forKey: id) else { return }
        if repeating == id { repeater.end(); repeating = nil }
        switch press.cap.key {
        case let .modifier(m):
            // The Mac's other ⌘ may still be held.
            if !presses.values.contains(where: { $0.cap.key == press.cap.key }) {
                session.modifierUp(m, heldFor: cancelled ? .infinity : time - press.time)
            }
        case .fn:
            if !cancelled, !fnUsed, time - press.time < ModifierState.tapDuration { fnLatched.toggle() }
        default: break
        }
        redraw()
    }

    func releaseAll() {
        for id in Array(presses.keys) { up(id, time: 0, cancelled: true) }
        repeater.end()
        repeating = nil
    }

    private var fnActive: Bool { fnLatched || presses.values.contains { $0.cap.key == .fn } }

    private func send(_ key: LaptopKey, fn: Bool) {
        session.deckKeyStruck()
        if key == .return { session.pressReturnKey() } else if let code = key.code(fn: fn) { session.press(code) }
    }

    /// VoiceOver and Switch Control: one press, or a modifier for the next key.
    private func activate(_ key: LaptopKey) {
        guard session.canSendInput else { session.noteBlockedInput(); return }
        switch key {
        case let .modifier(m): session.modifiers.keyTapped(m)
        case .fn: fnLatched.toggle()
        default:
            let fn = fnActive
            fnLatched = false
            send(key, fn: fn)
        }
        redraw()
    }

    // MARK: Drawing

    private func redraw() {
        let fn = fnActive
        let active = held.union(Modifier.allCases.filter { modes[$0] ?? .off != .off })
        let down = Set(presses.values.map { ObjectIdentifier($0.cap) })
        for cap in caps.joined() {
            var state = LaptopKeyCap.Look.plain
            switch cap.key {
            case let .modifier(m):
                if modes[m] == .locked { state = .locked } else if active.contains(m) { state = .on }
            case .fn: if fn { state = .on }
            default: break
            }
            cap.show(state, pressed: down.contains(ObjectIdentifier(cap)), fn: fn,
                     shift: active.contains(.shift), hint: cap.key.hint(with: active))
        }
    }
}

/// One key. It only draws; `LaptopKeyboardView` reads the touches.
final class LaptopKeyCap: UIView {
    enum Look { case plain, on, locked }

    let key: LaptopKey
    var onActivate: ((LaptopKey) -> Void)?
    private let label = UILabel()
    private let small = UILabel()
    private let lockBar = UIView()

    init(key: LaptopKey) {
        self.key = key
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 7
        layer.cornerCurve = .continuous
        for l in [label, small] {
            l.textAlignment = .center
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.6
            addSubview(l)
        }
        lockBar.backgroundColor = .black
        lockBar.layer.cornerRadius = 1.5
        addSubview(lockBar)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityLabel = spokenName
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func accessibilityActivate() -> Bool {
        onActivate?(key)
        return true
    }

    func show(_ look: Look, pressed: Bool, fn: Bool, shift: Bool, hint: String?) {
        let lit = look != .plain
        backgroundColor = lit ? UIColor(white: 0.88, alpha: 1)
            : UIColor(white: pressed ? 0.42 : isCharacter ? 0.215 : 0.155, alpha: 1)
        label.textColor = lit ? .black : .white
        small.textColor = lit ? .black : UIColor(white: 0.8, alpha: 1)
        lockBar.isHidden = look != .locked

        let faces = faces(fn: fn, shift: shift)
        label.text = faces.main
        small.text = hint ?? faces.small
        label.font = .systemFont(ofSize: faces.main.count > 1 ? 14 : 18, weight: .medium)
        small.font = .systemFont(ofSize: 11, weight: .medium)
        accessibilityValue = look == .locked ? "Locked" : lit ? "On" : hint
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds.insetBy(dx: 2, dy: 3)
        if small.text == nil {
            label.frame = area
        } else {
            let split = area.height * 0.58
            label.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: split)
            small.frame = CGRect(x: area.minX, y: area.minY + split, width: area.width, height: area.height - split)
        }
        small.isHidden = small.text == nil
        lockBar.frame = CGRect(x: bounds.midX - 8, y: bounds.maxY - 6, width: 16, height: 3)
    }

    private var isCharacter: Bool {
        switch key { case .character, .space: true; default: false }
    }

    private func faces(fn: Bool, shift: Bool) -> (main: String, small: String?) {
        switch key {
        case let .character(base, shifted):
            if fn, let i = LaptopKey.functionRow.firstIndex(of: base) { return ("F\(i + 1)", nil) }
            if base.isLetter { return (base.uppercased(), nil) }
            return shift ? (String(shifted), nil) : (String(base), String(shifted))
        case .escape: return ("esc", nil)
        case .tab: return ("⇥", nil)
        case .delete: return (fn ? "⌦" : "⌫", nil)
        case .forwardDelete: return ("⌦", nil)
        case .return: return ("⏎", nil)
        case .space: return ("", nil)
        case .left: return (fn ? "home" : "←", nil)
        case .right: return (fn ? "end" : "→", nil)
        case .up: return (fn ? "pg↑" : "↑", nil)
        case .down: return (fn ? "pg↓" : "↓", nil)
        case let .modifier(m): return (m.glyph, nil)
        case .fn: return ("fn", nil)
        }
    }

    private var spokenName: String {
        switch key {
        case let .character(base, _): String(base)
        case .escape: "Escape"
        case .tab: "Tab"
        case .delete: "Delete"
        case .forwardDelete: "Forward delete"
        case .return: "Return"
        case .space: "Space"
        case .left: "Left"
        case .right: "Right"
        case .up: "Up"
        case .down: "Down"
        case let .modifier(m): m.name
        case .fn: "Function"
        }
    }
}
