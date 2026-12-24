@preconcurrency import RoyalVNCKit
import Foundation

/// A key of the user's own: a key combination, or an app to open. Kept with the saved Mac.
struct MacShortcut: Codable, Hashable, Identifiable {
    var id = UUID()
    /// What the key says. Empty: the combination itself.
    var label = ""
    var modifiers: Set<Modifier> = []
    /// A named key (`ShortcutKey.named`) or one typed character. Unused when `app` is set.
    var key = ""
    /// Opens this app through Spotlight instead of pressing keys.
    var app: String?

    var title: String { label.isEmpty ? app ?? combination : label }

    /// As macOS writes it: ⌃⌥⇧⌘ and then the key.
    var combination: String {
        let order: [Modifier] = [.control, .option, .shift, .command]
        return order.filter(modifiers.contains).map(\.glyph).joined() + ShortcutKey.title(key)
    }

    /// In words, for VoiceOver.
    var spoken: String {
        if let app { return "Open \(app)" }
        let order: [Modifier] = [.control, .option, .shift, .command]
        return (order.filter(modifiers.contains).map(\.name) + [ShortcutKey.spoken(key)]).joined(separator: " ")
    }

    var isUsable: Bool {
        if let app { return !SpotlightText.query(app).isEmpty }
        return ShortcutKey.code(key) != nil
    }

    /// Control-Command-Q locks the Mac, so it goes the way Lock the Mac does and the lock card appears.
    var locksMac: Bool { app == nil && modifiers == [.control, .command] && key == "q" }

    /// What a Mac starts with: the same in every app.
    static let starters: [MacShortcut] = [
        .init(label: "Windows", modifiers: [.control], key: "up"),
        .init(label: "Last app", modifiers: [.command], key: "tab"),
        .init(label: "Find in menus", modifiers: [.shift, .command], key: "/"),
        .init(label: "Close", modifiers: [.command], key: "w"),
        .init(label: "Undo", modifiers: [.command], key: "z"),
        .init(label: "Full screen", modifiers: [.control, .command], key: "f"),
    ]

    static let suggestions: [MacShortcut] = [
        .init(label: "Copy", modifiers: [.command], key: "c"),
        .init(label: "Paste on Mac", modifiers: [.command], key: "v"),
        .init(label: "Save", modifiers: [.command], key: "s"),
        .init(label: "Find", modifiers: [.command], key: "f"),
        .init(label: "New tab", modifiers: [.command], key: "t"),
        .init(label: "Reload", modifiers: [.command], key: "r"),
        .init(label: "Address bar", modifiers: [.command], key: "l"),
        .init(label: "Next window", modifiers: [.command], key: "`"),
        .init(label: "Desktop left", modifiers: [.control], key: "left"),
        .init(label: "Desktop right", modifiers: [.control], key: "right"),
        .init(label: "Screenshot", modifiers: [.shift, .command], key: "4"),
        .init(label: "Hide app", modifiers: [.command], key: "h"),
        .init(label: "Force quit", modifiers: [.option, .command], key: "escape"),
    ]
}

/// The keys a shortcut can press.
enum ShortcutKey {
    static let named: [(id: String, title: String, spoken: String, code: VNCKeyCode)] = [
        ("return", "↩", "Return", .return), ("tab", "⇥", "Tab", .tab), ("space", "Space", "Space", .space),
        ("escape", "esc", "Escape", .escape), ("delete", "⌫", "Delete", .delete),
        ("forwardDelete", "⌦", "Forward Delete", .forwardDelete),
        ("left", "←", "Left Arrow", .leftArrow), ("right", "→", "Right Arrow", .rightArrow),
        ("up", "↑", "Up Arrow", .upArrow), ("down", "↓", "Down Arrow", .downArrow),
        ("home", "↖", "Home", .home), ("end", "↘", "End", .end),
        ("pageUp", "⇞", "Page Up", .pageUp), ("pageDown", "⇟", "Page Down", .pageDown),
        ("f1", "F1", "F1", .f1), ("f2", "F2", "F2", .f2), ("f3", "F3", "F3", .f3), ("f4", "F4", "F4", .f4),
        ("f5", "F5", "F5", .f5), ("f6", "F6", "F6", .f6), ("f7", "F7", "F7", .f7), ("f8", "F8", "F8", .f8),
        ("f9", "F9", "F9", .f9), ("f10", "F10", "F10", .f10), ("f11", "F11", "F11", .f11), ("f12", "F12", "F12", .f12),
    ]

    static func code(_ key: String) -> VNCKeyCode? {
        if let special = named.first(where: { $0.id == key }) { return special.code }
        guard let typed = typed(key), let ascii = typed.first?.asciiValue else { return nil }
        return VNCKeyCode(asciiCharacter: ascii)
    }

    /// One printable character, as the key without Shift; nil for anything else.
    static func typed(_ text: String) -> String? {
        guard text.count == 1, let c = text.lowercased().first, let ascii = c.asciiValue, (0x21...0x7E).contains(ascii) else { return nil }
        return String(c)
    }

    static func title(_ key: String) -> String { named.first { $0.id == key }?.title ?? key.uppercased() }
    static func spoken(_ key: String) -> String { named.first { $0.id == key }?.spoken ?? key.uppercased() }
}
