@preconcurrency import RoyalVNCKit
import Foundation
import Observation

enum InputMode: String, CaseIterable, Identifiable {
    case trackpad, direct
    var id: String { rawValue }
}

enum Modifier: String, CaseIterable, Codable {
    case command, option, control, shift

    var keyCode: VNCKeyCode {
        switch self {
        case .command: .command
        case .option: .option
        case .control: .control
        case .shift: .shift
        }
    }

    var glyph: String {
        switch self { case .command: "⌘"; case .option: "⌥"; case .control: "⌃"; case .shift: "⇧" }
    }

    var name: String {
        switch self { case .command: "Command"; case .option: "Option"; case .control: "Control"; case .shift: "Shift" }
    }
}

/// Sticky modifiers driven by the key bar. A latched modifier applies to the next key press or
/// click and then clears; a locked one stays until tapped again. On the laptop deck a modifier can
/// also be held: it stays down on the Mac from the first key or click until the finger lifts, so
/// ⌘Tab Tab Tab works.
@Observable
final class ModifierState {
    enum Mode { case off, latched, locked }

    /// A finger down for less than this, with nothing pressed meanwhile, is a tap.
    static let tapDuration: TimeInterval = 0.4

    private(set) var mode: [Modifier: Mode] = [:]
    private(set) var held: Set<Modifier> = []
    /// Held ones the Mac has been told about.
    @ObservationIgnored private var engaged: Set<Modifier> = []
    @ObservationIgnored private var lastTap: (modifier: Modifier, time: TimeInterval)?

    func mode(of m: Modifier) -> Mode { mode[m] ?? .off }

    /// off → latched; latched or locked → off.
    func tap(_ m: Modifier) {
        mode[m] = mode(of: m) == .off ? .latched : .off
    }

    /// → locked.
    func lock(_ m: Modifier) {
        mode[m] = .locked
    }

    /// A tap on a modifier key: a double-tap locks it, a single tap toggles it.
    func keyTapped(_ m: Modifier, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        switch ModifierTap.decide(previous: lastTap, modifier: m, now: now) {
        case .tap:
            tap(m)
            lastTap = (m, now)
        case .lock:
            lock(m)
            lastTap = nil
        }
    }

    /// The active modifiers' key codes, in a stable order, without those already down on the Mac.
    /// Clears the latched ones. Core calls this around each key press or click.
    func consume() -> [VNCKeyCode] {
        let active = Modifier.allCases.filter { mode(of: $0) != .off }
        for m in active where mode(of: m) == .latched { mode[m] = .off }
        return active.filter { !engaged.contains($0) }.map(\.keyCode)
    }

    // MARK: Held

    func hold(_ m: Modifier) { held.insert(m) }

    /// The held modifiers to press on the Mac now, because a key or click is about to use them.
    /// Waiting until then keeps a plain tap from reaching the Mac.
    func engage() -> [VNCKeyCode] {
        let new = Modifier.allCases.filter { held.contains($0) && !engaged.contains($0) }
        engaged.formUnion(new)
        return new.map(\.keyCode)
    }

    /// The finger lifted. Returns the key to let up on the Mac, if it was pressed there; if not, a
    /// quick touch counts as a tap.
    func release(_ m: Modifier, heldFor: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> VNCKeyCode? {
        guard held.remove(m) != nil else { return nil }
        if engaged.remove(m) != nil { return m.keyCode }
        if heldFor < Self.tapDuration { keyTapped(m, now: now) }
        return nil
    }

    /// Lets go of everything held, whatever the fingers do. Returns the keys to let up on the Mac.
    func releaseHeld() -> [VNCKeyCode] {
        let down = Modifier.allCases.reversed().filter(engaged.contains).map(\.keyCode)
        held = []
        engaged = []
        return down
    }

    func reset() {
        mode = [:]
        held = []
        engaged = []
    }
}
