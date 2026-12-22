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
