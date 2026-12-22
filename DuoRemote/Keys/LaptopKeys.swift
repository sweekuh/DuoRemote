import CoreGraphics
import Foundation
@preconcurrency import RoyalVNCKit

/// A key on the laptop deck's keyboard.
enum LaptopKey: Hashable {
    /// `base` is what it types; `shifted` is what the Mac makes of it with Shift.
    case character(_ base: Character, shifted: Character)
    case escape, tab, delete, forwardDelete, `return`, space
    case left, up, down, right
    case modifier(Modifier)
    case fn

    /// The key to send. With fn held: F1 to F12, forward delete, Home, End and Page Up/Down.
    func code(fn: Bool) -> VNCKeyCode? {
        switch self {
        case let .character(base, _):
            if fn, let i = Self.functionRow.firstIndex(of: base) { return Self.functionCodes[i] }
            return base.asciiValue.map { VNCKeyCode(asciiCharacter: $0) }
        case .escape: return .escape
        case .tab: return .tab
        case .delete: return fn ? .forwardDelete : .delete
        case .forwardDelete: return .forwardDelete
        case .return: return .return
        case .space: return .space
        case .left: return fn ? .home : .leftArrow
        case .right: return fn ? .end : .rightArrow
        case .up: return fn ? .pageUp : .upArrow
        case .down: return fn ? .pageDown : .downArrow
        case .modifier, .fn: return nil
        }
    }

    /// Holding a letter on a Mac offers accents, so only these repeat.
    var repeats: Bool {
        switch self {
        case .delete, .forwardDelete, .space, .left, .up, .down, .right: true
        default: false
        }
    }

    static let functionRow = Array("1234567890-=")
    private static let functionCodes: [VNCKeyCode] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]

    /// What the key does with these modifiers held, for the few shortcuts that are the same in
    /// every Mac app or belong to macOS itself.
    func hint(with modifiers: Set<Modifier>) -> String? {
        switch modifiers {
        case [.command]:
            switch self {
            case let .character(c, _): return Self.commandHints[c]
            case .tab: return "Apps"
            case .space: return "Spotlight"
            case .left: return "Start"
            case .right: return "End"
            case .up: return "Top"
            case .down: return "Bottom"
            default: return nil
            }
        case [.command, .shift]:
            switch self {
            case .character("z", _): return "Redo"
            case .character("3", _): return "Screen"
            case .character("4", _): return "Area"
            case .character("5", _): return "Record"
            default: return nil
            }
        case [.command, .option]: return self == .escape ? "Force Quit" : nil
        case [.control]:
            switch self {
            case .left, .right: return "Space"
            case .up: return "Windows"
            default: return nil
            }
        case [.option]:
            switch self {
            case .left, .right, .delete: return "Word"
            default: return nil
            }
        default: return nil
        }
    }

    private static let commandHints: [Character: String] = [
        "a": "All", "c": "Copy", "f": "Find", "h": "Hide", "m": "Shrink", "n": "New", "o": "Open", "p": "Print",
        "q": "Quit", "s": "Save", "v": "Paste", "w": "Close", "x": "Cut", "z": "Undo", "`": "Window", ",": "Settings",
    ]
}

/// Where the keys go: a Mac laptop's five rows, 15 units wide, the arrows full size.
enum LaptopKeyLayout {
    struct Cap: Equatable {
        let key: LaptopKey
        let units: CGFloat
    }

    static let units: CGFloat = 15

    static let rows: [[Cap]] = [
        [Cap(key: .escape, units: 1)] + characters("1234567890-=", "!@#$%^&*()_+") + [Cap(key: .delete, units: 2)],
        [Cap(key: .tab, units: 1.5)] + characters("qwertyuiop[]", "QWERTYUIOP{}")
            + [Cap(key: .character("\\", shifted: "|"), units: 1.5)],
        [Cap(key: .character("`", shifted: "~"), units: 1.75)] + characters("asdfghjkl;'", "ASDFGHJKL:\"")
            + [Cap(key: .return, units: 2.25)],
        [Cap(key: .modifier(.shift), units: 2)] + characters("zxcvbnm,./", "ZXCVBNM<>?")
            + [Cap(key: .modifier(.shift), units: 1), Cap(key: .up, units: 1), Cap(key: .forwardDelete, units: 1)],
        [Cap(key: .fn, units: 1), Cap(key: .modifier(.control), units: 1), Cap(key: .modifier(.option), units: 1),
         Cap(key: .modifier(.command), units: 1.25), Cap(key: .space, units: 5.5),
         Cap(key: .modifier(.command), units: 1.25), Cap(key: .modifier(.option), units: 1),
         Cap(key: .left, units: 1), Cap(key: .down, units: 1), Cap(key: .right, units: 1)],
    ]

    private static func characters(_ base: String, _ shifted: String) -> [Cap] {
        zip(base, shifted).map { Cap(key: .character($0, shifted: $1), units: 1) }
    }

    /// The whole cell of every key, row by row. Cells touch, so no tap falls between two keys.
    static func cells(in size: CGSize) -> [[CGRect]] {
        let unit = size.width / units, height = size.height / CGFloat(rows.count)
        return rows.enumerated().map { r, row in
            var x: CGFloat = 0
            return row.map { cap in
                defer { x += cap.units * unit }
                return CGRect(x: x, y: CGFloat(r) * height, width: cap.units * unit, height: height)
            }
        }
    }

    /// The key under a finger; just outside the edge still counts as the nearest key.
    static func position(at p: CGPoint, in size: CGSize) -> (row: Int, column: Int)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let r = min(max(Int(p.y / size.height * CGFloat(rows.count)), 0), rows.count - 1)
        let row = cells(in: size)[r]
        return (r, row.firstIndex { p.x < $0.maxX } ?? row.count - 1)
    }

    /// Splits the deck: keys as tall as is comfortable, and the trackpad gets the rest.
    static func keyboardHeight(deck: CGSize) -> CGFloat {
        let pitch = min(max(deck.width / units, 38), 56)
        return max(min(pitch * CGFloat(rows.count), deck.height * 0.62), 0)
    }
}

/// Tells a thumb resting on the trackpad while typing from a finger that means to use it.
enum TypingGuard {
    static let window: TimeInterval = 0.3
    static let wakeDistance: CGFloat = 12

    /// A touch this soon after a key is probably the typing hand.
    static func rests(at t: TimeInterval, lastKey: TimeInterval) -> Bool { t - lastKey < window }
    /// Until it moves like a pointing finger.
    static func wakes(from start: CGPoint, to p: CGPoint) -> Bool {
        hypot(p.x - start.x, p.y - start.y) > wakeDistance
    }
}
