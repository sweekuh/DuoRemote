import Testing
import UIKit
@preconcurrency import RoyalVNCKit
@testable import DuoRemote

@MainActor
struct KeysTests {
    @Test func hidKeyMapSpotChecks() {
        #expect(HIDKeyMap.key(for: .keyboardA) == VNCKeyCode(asciiCharacter: UInt8(ascii: "a")))
        #expect(HIDKeyMap.key(for: .keyboardZ) == VNCKeyCode(asciiCharacter: UInt8(ascii: "z")))
        #expect(HIDKeyMap.key(for: .keyboard1) == VNCKeyCode(asciiCharacter: UInt8(ascii: "1")))
        #expect(HIDKeyMap.key(for: .keyboard0) == VNCKeyCode(asciiCharacter: UInt8(ascii: "0")))
        #expect(HIDKeyMap.key(for: .keyboardSlash) == VNCKeyCode(asciiCharacter: UInt8(ascii: "/")))
        #expect(HIDKeyMap.key(for: .keyboardReturnOrEnter) == VNCKeyCode.return)
        #expect(HIDKeyMap.key(for: .keyboardLeftArrow) == VNCKeyCode.leftArrow)
        #expect(HIDKeyMap.key(for: .keyboardLeftGUI) == VNCKeyCode.command)
        #expect(HIDKeyMap.key(for: .keyboardRightGUI) == VNCKeyCode.rightCommand)
        #expect(HIDKeyMap.key(for: .keyboardF5) == VNCKeyCode.f5)
        #expect(HIDKeyMap.key(for: .keyboardDeleteOrBackspace) == VNCKeyCode.delete)
        #expect(HIDKeyMap.key(for: .keyboardDeleteForward) == VNCKeyCode.forwardDelete)
    }

    @Test func doubleTapWithinWindowLocks() {
        let first = (modifier: Modifier.command, time: 10.0)
        #expect(ModifierTap.decide(previous: nil, modifier: .command, now: 10.0) == .tap)
        #expect(ModifierTap.decide(previous: first, modifier: .command, now: 10.2) == .lock)
    }

    @Test func slowOrDifferentKeyTapsAgain() {
        let first = (modifier: Modifier.command, time: 10.0)
        #expect(ModifierTap.decide(previous: first, modifier: .command, now: 10.5) == .tap)
        #expect(ModifierTap.decide(previous: first, modifier: .shift, now: 10.1) == .tap)
    }

    @Test func modifierKeyTapsLatchLockAndRelease() {
        let m = ModifierState()
        m.keyTapped(.command, now: 10.0)
        #expect(m.mode(of: .command) == .latched)
        m.keyTapped(.command, now: 10.2)
        #expect(m.mode(of: .command) == .locked)
        m.keyTapped(.command, now: 11.0)
        #expect(m.mode(of: .command) == .off)
    }
}

@MainActor
struct LaptopKeysTests {
    private let size = CGSize(width: 653, height: 210)

    @Test func everyRowFillsTheKeyboard() {
        for row in LaptopKeyLayout.rows { #expect(row.reduce(0) { $0 + $1.units } == LaptopKeyLayout.units) }
    }

    @Test func everyPrintableCharacterCanBeTyped() {
        var typed: Set<Character> = [" "]
        for cap in LaptopKeyLayout.rows.joined() {
            if case let .character(base, shifted) = cap.key { typed.formUnion([base, shifted]) }
        }
        for v in UInt8(0x20)...0x7E { #expect(typed.contains(Character(UnicodeScalar(v)))) }
    }

    @Test func noTapFallsBetweenKeys() {
        let cells = LaptopKeyLayout.cells(in: size)
        for (r, row) in cells.enumerated() {
            for (c, cell) in row.enumerated() {
                let hit = LaptopKeyLayout.position(at: CGPoint(x: cell.midX, y: cell.midY), in: size)
                #expect(hit?.row == r && hit?.column == c)
            }
            for (a, b) in zip(row, row.dropFirst()) { #expect(abs(a.maxX - b.minX) < 0.001) }
        }
        #expect(LaptopKeyLayout.position(at: CGPoint(x: -4, y: -4), in: size)! == (0, 0))
        #expect(LaptopKeyLayout.position(at: CGPoint(x: 900, y: 900), in: size)! == (4, 9))
        #expect(LaptopKeyLayout.position(at: .zero, in: .zero) == nil)
    }

    @Test func fnChangesTheTopRowAndArrows() {
        #expect(LaptopKey.character("1", shifted: "!").code(fn: true) == .f1)
        #expect(LaptopKey.character("=", shifted: "+").code(fn: true) == .f12)
        #expect(LaptopKey.character("q", shifted: "Q").code(fn: true) == VNCKeyCode(asciiCharacter: UInt8(ascii: "q")))
        #expect(LaptopKey.left.code(fn: true) == .home)
        #expect(LaptopKey.left.code(fn: false) == .leftArrow)
        #expect(LaptopKey.modifier(.shift).code(fn: false) == nil)
    }

    @Test func hintsFollowTheHeldModifiers() {
        let c = LaptopKey.character("c", shifted: "C")
        #expect(c.hint(with: [.command]) == "Copy")
        #expect(c.hint(with: []) == nil)
        #expect(c.hint(with: [.control]) == nil)
        #expect(LaptopKey.character("z", shifted: "Z").hint(with: [.command, .shift]) == "Redo")
    }

    @Test func trackpadKeepsRoomBelowTheKeys() {
        for deck in [CGSize(width: 653, height: 360), CGSize(width: 653, height: 300), CGSize(width: 1008, height: 580)] {
            let h = LaptopKeyLayout.keyboardHeight(deck: deck)
            #expect(deck.height - h >= 110)
            #expect(h / 5 >= 36)
        }
    }

    @Test func aRestingThumbIsNotAPointer() {
        #expect(TypingGuard.rests(at: 10.1, lastKey: 10))
        #expect(!TypingGuard.rests(at: 10.5, lastKey: 10))
        #expect(!TypingGuard.wakes(from: .zero, to: CGPoint(x: 4, y: 4)))
        #expect(TypingGuard.wakes(from: .zero, to: CGPoint(x: 20, y: 0)))
    }
}

@MainActor
struct MacShortcutTests {
    @Test func combinationsReadAsMacOSWritesThem() {
        #expect(MacShortcut(modifiers: [.command, .shift, .control, .option], key: "k").combination == "⌃⌥⇧⌘K")
        #expect(MacShortcut(modifiers: [.control], key: "up").combination == "⌃↑")
        #expect(MacShortcut(modifiers: [.command], key: "z").title == "⌘Z")
        #expect(MacShortcut(label: "Undo", modifiers: [.command], key: "z").title == "Undo")
        #expect(MacShortcut(app: "Safari").title == "Safari")
    }

    @Test func keysAreSentWithoutShift() {
        #expect(ShortcutKey.code("l") == VNCKeyCode(asciiCharacter: UInt8(ascii: "l")))
        #expect(ShortcutKey.code("L") == VNCKeyCode(asciiCharacter: UInt8(ascii: "l")))
        #expect(ShortcutKey.code("f5") == VNCKeyCode.f5)
        for bad in ["", "ab", "é", "\n", " ", "👍"] { #expect(ShortcutKey.code(bad) == nil) }
    }

    @Test func everyReadyMadeShortcutWorks() {
        let all = MacShortcut.starters + MacShortcut.suggestions
        for shortcut in all { #expect(shortcut.isUsable) }
        #expect(Set(all.map(\.combination)).count == all.count)
        #expect(!MacShortcut().isUsable)
        #expect(!MacShortcut(app: "  ").isUsable)
    }

    @Test func onlyControlCommandQLocks() {
        #expect(MacShortcut(modifiers: [.control, .command], key: "q").locksMac)
        #expect(!MacShortcut(modifiers: [.command], key: "q").locksMac)
        #expect(!MacShortcut(modifiers: [.control, .command, .shift], key: "q").locksMac)
    }

    @Test func eachMacKeepsItsOwnAcrossLaunches() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = HostStore(fileURL: url)
        var one = Host(name: "One", hostname: "one", username: "a")
        one.shortcuts = [MacShortcut(label: "Tab", modifiers: [.command], key: "t"), MacShortcut(app: "Safari")]
        store.add(one)
        store.add(Host(name: "Two", hostname: "two", username: "a"))
        let again = HostStore(fileURL: url)
        #expect(again.hosts[0].shortcuts == one.shortcuts)
        #expect(again.hosts[1].shortcuts == nil)
    }

    @Test func unreadableShortcutsDontLoseTheMac() throws {
        let json = #"{"name":"One","hostname":"one","shortcuts":[{"modifiers":["hyper"]}]}"#
        let host = try JSONDecoder().decode(Host.self, from: Data(json.utf8))
        #expect(host.name == "One")
        #expect(host.shortcuts == nil)
    }

    @Test func demoKeysCanBeEdited() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let c = SessionCoordinator(store: HostStore(fileURL: url))
        c.openDemo()
        #expect(c.shortcuts == MacShortcut.starters)
        c.setShortcuts([])
        #expect(c.shortcuts.isEmpty)
        #expect(c.store.hosts.isEmpty)
        c.disconnect()
    }

    @Test func trackingSpeedStaysInRange() {
        #expect(InputController.trackingSpeed(saved: nil) == 1)
        #expect(InputController.trackingSpeed(saved: 0) == 0.5)
        #expect(InputController.trackingSpeed(saved: 1.5) == 1.5)
        #expect(InputController.trackingSpeed(saved: 9) == 2)
    }

    @Test func dictationLanguageCodes() {
        #expect(DictationLanguage.code(Locale(identifier: "es_MX")) == "ES")
        #expect(DictationLanguage.code(Locale(identifier: "en_US")) == "EN")
    }
}

@MainActor
struct AppLockTests {
    private final class Owner {
        var answer: AppLock.Answer = .confirmed
        var asked = 0
        var before: (() -> Void)?
        func reply(_ reason: String) async -> AppLock.Answer { asked += 1; before?(); return answer }
    }

    private func make(on: Bool, _ owner: Owner) throws -> AppLock {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        defaults.set(on, forKey: "lockApp")
        return AppLock(defaults: defaults, ask: owner.reply)
    }

    @Test func offNeverLocksOrAsks() async throws {
        let owner = Owner(), lock = try make(on: false, owner)
        lock.enteredBackground()
        await lock.becameActive()
        #expect(!lock.isLocked)
        #expect(owner.asked == 0)
    }

    @Test func locksAtLaunchAndAfterTheBackground() async throws {
        let owner = Owner(), lock = try make(on: true, owner)
        #expect(lock.isLocked)
        await lock.becameActive()
        #expect(!lock.isLocked)
        lock.enteredBackground()
        #expect(lock.isLocked)
    }

    @Test func aRefusalStaysLockedAndIsntAskedAgainByItself() async throws {
        let owner = Owner(), lock = try make(on: true, owner)
        owner.answer = .refused
        await lock.becameActive()
        await lock.becameActive()   // Face ID going away makes the app active again
        #expect(lock.isLocked)
        #expect(owner.asked == 1)
        owner.answer = .confirmed
        await lock.unlock()
        #expect(!lock.isLocked)
    }

    @Test func aYesFromBeforeTheBackgroundDoesntOpenIt() async throws {
        let owner = Owner(), lock = try make(on: true, owner)
        owner.before = { lock.enteredBackground() }
        await lock.becameActive()
        #expect(lock.isLocked)
    }

    @Test func changingTheSettingNeedsTheOwner() async throws {
        let owner = Owner(), lock = try make(on: false, owner)
        owner.answer = .refused
        #expect(await lock.setOn(true) == false)
        owner.answer = .noPasscode
        #expect(await lock.setOn(true) == false)
        #expect(!lock.isOn)
        owner.answer = .confirmed
        #expect(await lock.setOn(true))
        owner.answer = .refused
        #expect(await lock.setOn(false) == false)
        #expect(lock.isOn)
    }
}
