import Testing
@preconcurrency import RoyalVNCKit
@testable import DuoRemote

@MainActor
struct ModifierStateTests {
    @Test func latchedClearsAfterConsume() {
        let m = ModifierState()
        m.tap(.command)
        #expect(m.mode(of: .command) == .latched)
        #expect(m.consume() == [VNCKeyCode.command])
        #expect(m.mode(of: .command) == .off)
        #expect(m.consume().isEmpty)
    }

    @Test func lockedSurvivesConsume() {
        let m = ModifierState()
        m.lock(.shift)
        m.tap(.option)
        #expect(m.consume() == [VNCKeyCode.option, VNCKeyCode.shift])
        #expect(m.consume() == [VNCKeyCode.shift])
        m.tap(.shift)
        #expect(m.mode(of: .shift) == .off)
    }

    @Test func heldStaysDownAcrossKeys() {
        let m = ModifierState()
        m.hold(.command)
        #expect(m.engage() == [VNCKeyCode.command])
        #expect(m.consume().isEmpty)
        // The second Tab of ⌘Tab Tab: still down, not pressed again.
        #expect(m.engage().isEmpty)
        #expect(m.consume().isEmpty)
        #expect(m.release(.command, heldFor: 0.2) == VNCKeyCode.command)
        #expect(m.mode(of: .command) == .off)
        #expect(m.engage().isEmpty)
    }

    @Test func untouchedHoldIsATapOnlyWhenQuick() {
        let m = ModifierState()
        m.hold(.option)
        #expect(m.release(.option, heldFor: 0.1, now: 10) == nil)
        #expect(m.mode(of: .option) == .latched)
        m.hold(.shift)
        #expect(m.release(.shift, heldFor: 1, now: 12) == nil)
        #expect(m.mode(of: .shift) == .off)
        m.hold(.control)
        #expect(m.release(.control, heldFor: .infinity, now: 14) == nil)
        #expect(m.mode(of: .control) == .off)
    }

    @Test func latchedAndHeldTogether() {
        let m = ModifierState()
        m.tap(.shift)
        m.hold(.command)
        #expect(m.engage() == [VNCKeyCode.command])
        #expect(m.consume() == [VNCKeyCode.shift])
        // A latched one that is also held is pressed once.
        m.tap(.command)
        #expect(m.consume().isEmpty)
        #expect(m.mode(of: .command) == .off)
    }

    @Test func lettingGoOfEverythingLeavesNothingDown() {
        let m = ModifierState()
        m.hold(.command)
        m.hold(.shift)
        _ = m.engage()
        m.hold(.option)
        #expect(m.releaseHeld() == [VNCKeyCode.shift, VNCKeyCode.command])
        // The fingers lift later: no second key-up, no latch.
        #expect(m.release(.command, heldFor: 0.1) == nil)
        #expect(m.release(.option, heldFor: 0.1) == nil)
        #expect(m.mode(of: .option) == .off)
    }
}
