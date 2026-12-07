import Foundation
import Testing
import CoreGraphics
@testable import DuoRemote

@MainActor
struct TouchInterpreterTests {
    var t = TouchInterpreter()

    @Test mutating func tapClicksLeft() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        let out = t.update(touches: [:], time: 0.1)
        #expect(out == [.click(.left, at: nil)])
    }

    @Test mutating func directTapClicksAtFinger() {
        t.mode = .direct
        _ = t.update(touches: [0: CGPoint(x: 50, y: 60)], time: 0)
        #expect(t.update(touches: [:], time: 0.1) == [.click(.left, at: CGPoint(x: 50, y: 60))])
    }

    @Test mutating func slowTapStillClicks() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        #expect(t.update(touches: [:], time: 0.28) == [.click(.left, at: nil)])
    }

    @Test mutating func dragMovesPointer() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        let out = t.update(touches: [0: CGPoint(x: 120, y: 100)], time: 0.05)
        guard case let .pointerDelta(d, _, direct)? = out.first else { Issue.record("no delta"); return }
        #expect(d == CGVector(dx: 20, dy: 0))
        #expect(!direct)
        #expect(t.update(touches: [:], time: 0.1) == [.settle(undoMoves: 0)])
    }

    @Test mutating func holdThenDragIsButtonDrag() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        #expect(t.tick(time: 0.31).isEmpty)   // a pause while aiming isn't a hold yet
        #expect(t.tick(time: 0.46) == [.grabbed])   // nothing pressed yet
        let move = t.update(touches: [0: CGPoint(x: 140, y: 100)], time: 0.5)
        #expect(move == [.buttonDown(at: nil), .pointerDelta(CGVector(dx: 40, dy: 0), speed: 0)])
        #expect(t.update(touches: [:], time: 0.6) == [.settle(undoMoves: 0), .buttonUp])
    }

    /// Touching again and creeping onto a tiny button is a fine move, never a drag.
    @Test mutating func creepingFingerIsAFineMoveNotADrag() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        #expect(t.update(touches: [0: CGPoint(x: 105, y: 100)], time: 0.3).isEmpty)   // within the tap slop
        #expect(t.tick(time: 0.46) == [.pointerDelta(CGVector(dx: 5, dy: 0), speed: 0)])
        let more = t.update(touches: [0: CGPoint(x: 112, y: 100)], time: 0.6)
        guard case .pointerDelta? = more.first else { Issue.record("no move"); return }
        let lift = t.update(touches: [:], time: 0.7)
        #expect(lift.count == 1)
        if case .settle? = lift.first {} else { Issue.record("expected only a settle, got \(lift)") }
    }

    /// A slow press whose thumb flattens and drifts a few points is still a click, where it pressed.
    @Test mutating func slowPressThatDriftedStillClicks() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 104, y: 101)], time: 0.3)
        #expect(t.tick(time: 0.46) == [.pointerDelta(CGVector(dx: 4, dy: 1), speed: 0)])
        _ = t.update(touches: [0: CGPoint(x: 105, y: 102)], time: 0.55)
        #expect(t.update(touches: [:], time: 0.7) == [.settle(undoMoves: 2), .click(.left, at: nil)])
    }

    /// Creeping for longer than a press is aiming: the lift doesn't click.
    @Test mutating func longCreepDoesNotClick() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 104, y: 100)], time: 0.3)
        _ = t.tick(time: 0.46)
        let lift = t.update(touches: [:], time: 1.2)
        #expect(!lift.contains { if case .click = $0 { true } else { false } })
    }

    /// Pressing slowly and carefully on a tiny target is still a click.
    @Test mutating func slowPressStillClicks() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        #expect(t.tick(time: 0.46) == [.grabbed])
        #expect(t.update(touches: [:], time: 0.7) == [.click(.left, at: nil)])
    }

    /// A thumb resting while the user thinks must not click whatever the pointer is on.
    @Test mutating func restingFingerNeverClicks() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        #expect(t.tick(time: 0.46) == [.grabbed])
        _ = t.update(touches: [0: CGPoint(x: 101, y: 101)], time: 0.6)   // tremor, under the press slop
        #expect(t.tick(time: 2).isEmpty)
        #expect(t.update(touches: [:], time: 2.1).isEmpty)
    }

    /// Resting, then a second finger to pinch for a closer look: still no click.
    @Test mutating func pinchingAfterAHoldNeverClicks() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.tick(time: 0.46)
        let out = t.update(touches: [0: CGPoint(x: 100, y: 100), 1: CGPoint(x: 180, y: 100)], time: 0.5)
        #expect(!out.contains { if case .buttonUp = $0 { true } else if case .click = $0 { true } else { false } })
    }

    @Test mutating func directHoldAimsAndTheLiftClicks() {
        t.mode = .direct
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        #expect(t.tick(time: 0.31) == [.grabbed, .aimBegan(at: CGPoint(x: 100, y: 100))])
        let move = t.update(touches: [0: CGPoint(x: 104, y: 100)], time: 0.4)
        guard case let .pointerDelta(d, _, direct)? = move.first else { Issue.record("no move"); return }
        #expect(d == CGVector(dx: 4, dy: 0))
        #expect(direct)
        #expect(t.update(touches: [:], time: 0.6) == [.settle(undoMoves: 0), .click(.left, at: nil)])
    }

    @Test mutating func directAimStartsWhereTheFingerIsNow() {
        t.mode = .direct
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 106, y: 100)], time: 0.2)
        #expect(t.tick(time: 0.31) == [.grabbed, .aimBegan(at: CGPoint(x: 106, y: 100))])
    }

    @Test mutating func directAimPinchedIsNotAClick() {
        t.mode = .direct
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.tick(time: 0.31)
        let out = t.update(touches: [0: CGPoint(x: 100, y: 100), 1: CGPoint(x: 180, y: 100)], time: 0.5)
        #expect(out == [.settle(undoMoves: 0)])
        #expect(t.update(touches: [:], time: 0.6).isEmpty)
    }

    /// Holding still a second time presses: drags and long presses still work in direct touch.
    @Test mutating func directSecondHoldPresses() {
        t.mode = .direct
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.tick(time: 0.31)
        #expect(t.tick(time: 0.9).isEmpty)
        #expect(t.tick(time: 1.12) == [.grabbed, .buttonDown(at: nil)])
        #expect(t.update(touches: [:], time: 1.3) == [.settle(undoMoves: 0), .buttonUp])
    }

    /// Just after that press, a tremor doesn't drag; a real move does.
    @Test mutating func directPressIgnoresTremor() {
        t.mode = .direct
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.tick(time: 0.31)
        _ = t.tick(time: 1.12)
        #expect(t.update(touches: [0: CGPoint(x: 102, y: 100)], time: 1.2).isEmpty)
        #expect(t.update(touches: [0: CGPoint(x: 110, y: 100)], time: 1.3)
                == [.pointerDelta(CGVector(dx: 10, dy: 0), speed: 0, direct: true)])
        #expect(t.cancel() == [.settle(undoMoves: 0), .buttonUp])
    }

    @Test mutating func everyEndOfAPointerMoveSettles() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 130, y: 100)], time: 0.05)
        // A second finger joins: the move is over (and the loupe must close).
        #expect(t.update(touches: [0: CGPoint(x: 130, y: 100), 1: CGPoint(x: 200, y: 100)], time: 0.1) == [.settle(undoMoves: 0)])
        var u = TouchInterpreter()
        _ = u.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = u.update(touches: [0: CGPoint(x: 130, y: 100)], time: 0.05)
        #expect(u.cancel() == [.settle(undoMoves: 0)])
    }

    // MARK: Lift-off roll

    /// Move the pointer, stop on the target, then lift: the finger rolls a few points.
    @Test mutating func rollAfterAimingIsUndone() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 130, y: 100)], time: 0.05)
        _ = t.update(touches: [0: CGPoint(x: 160, y: 100)], time: 0.10)
        // Resting on the target sends no samples; then the lift rolls the finger.
        _ = t.update(touches: [0: CGPoint(x: 163, y: 102)], time: 0.45)
        _ = t.update(touches: [0: CGPoint(x: 166, y: 104)], time: 0.47)
        #expect(t.update(touches: [:], time: 0.48) == [.settle(undoMoves: 2)])
    }

    /// Hold to press a button, then lift: the release goes where the press was aimed.
    @Test mutating func rollBeforeReleaseIsUndone() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.tick(time: 0.46)
        _ = t.update(touches: [0: CGPoint(x: 103, y: 101)], time: 0.51)
        _ = t.update(touches: [0: CGPoint(x: 106, y: 103)], time: 0.53)
        #expect(t.update(touches: [:], time: 0.54) == [.settle(undoMoves: 2), .buttonUp])
    }

    @Test mutating func flickIsKept() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 130, y: 100)], time: 0.05)
        _ = t.update(touches: [0: CGPoint(x: 200, y: 100)], time: 0.10)
        #expect(t.update(touches: [:], time: 0.15) == [.settle(undoMoves: 0)])
    }

    /// Still travelling when the finger lifts: that's not aiming, so nothing is taken back.
    @Test mutating func movingIntoTheLiftIsKept() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        var x: CGFloat = 100
        for i in 1...25 {
            x += 3   // 150 pt/s
            _ = t.update(touches: [0: CGPoint(x: x, y: 100)], time: Double(i) * 0.02)
        }
        #expect(t.update(touches: [:], time: 0.5) == [.settle(undoMoves: 0)])
    }

    /// A steady slow approach right up to the lift is deliberate: keep it.
    @Test mutating func steadySlowApproachIsKept() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 110, y: 100)], time: 0.02)
        var x: CGFloat = 110
        for i in 2...25 {
            x += 1   // 50 pt/s
            _ = t.update(touches: [0: CGPoint(x: x, y: 100)], time: Double(i) * 0.02)
        }
        #expect(t.update(touches: [:], time: 0.5) == [.settle(undoMoves: 0)])
    }

    @Test mutating func quickTouchIsNeverUndone() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 110, y: 100)], time: 0.03)
        #expect(t.update(touches: [:], time: 0.06) == [.settle(undoMoves: 0)])
    }

    @Test mutating func twoFingerTapIsRightClick() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100), 1: CGPoint(x: 160, y: 100)], time: 0.02)
        let out = t.update(touches: [1: CGPoint(x: 160, y: 100)], time: 0.15)
        #expect(out == [.click(.right, at: nil)])
        #expect(t.update(touches: [:], time: 0.16).isEmpty)
    }

    @Test mutating func twoFingerDragScrolls() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100), 1: CGPoint(x: 160, y: 100)], time: 0)
        let out = t.update(touches: [0: CGPoint(x: 100, y: 80), 1: CGPoint(x: 160, y: 80)], time: 0.05)
        #expect(out == [.scroll(CGVector(dx: 0, dy: -20))])
        let end = t.update(touches: [:], time: 0.1)
        guard case .scrollEnded? = end.first else { Issue.record("no scroll end"); return }
    }

    @Test mutating func spreadingFingersPinches() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100), 1: CGPoint(x: 200, y: 100)], time: 0)
        let out = t.update(touches: [0: CGPoint(x: 80, y: 100), 1: CGPoint(x: 220, y: 100)], time: 0.05)
        guard case let .zoom(f, anchor)? = out.first else { Issue.record("no zoom"); return }
        #expect(abs(f - 1.4) < 1e-9)
        #expect(anchor == CGPoint(x: 150, y: 100))
    }

    @Test mutating func threeFingersPan() {
        let a: [Int: CGPoint] = [0: CGPoint(x: 0, y: 0), 1: CGPoint(x: 30, y: 0), 2: CGPoint(x: 60, y: 0)]
        _ = t.update(touches: a, time: 0)
        let b = a.mapValues { CGPoint(x: $0.x + 15, y: $0.y + 5) }
        #expect(t.update(touches: b, time: 0.05) == [.pan(CGVector(dx: 15, dy: 5))])
    }

    @Test func gainRampsWithSpeed() {
        #expect(InputController.gain(speed: 0) == 1)
        #expect(InputController.gain(speed: 5000) == 2.5)
    }

    @Test func slowMovementIsFinerThanTheFinger() {
        #expect(InputController.gain(speed: 10, precision: 0.3) == 0.3)
        #expect(InputController.gain(speed: 250, precision: 0.3) == 1)
        let mid = InputController.gain(speed: 120, precision: 0.3)
        #expect(mid > 0.3 && mid < 1)
    }

    @Test func precisionFollowsHowSmallTheMacIsDrawn() {
        #expect(InputController.precision(scale: 0.05) == 0.25)
        #expect(abs(InputController.precision(scale: 0.2) - 0.5) < 1e-9)
        #expect(InputController.precision(scale: 1) == 1)
    }
}

@MainActor
struct PointerSettleTests {
    @Test func settleTakesBackTheRoll() {
        let s = VNCSession.demo()
        #expect(s.requestControl())
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        let input = InputController(session: s)
        input.handle([.pointerDelta(CGVector(dx: 10, dy: 0), speed: 300)])
        let aimed = s.pointer
        input.handle([.pointerDelta(CGVector(dx: 2, dy: 1), speed: 40), .pointerDelta(CGVector(dx: 2, dy: 1), speed: 40)])
        #expect(s.pointer != aimed)
        input.handle([.settle(undoMoves: 2)])
        #expect(s.pointer == aimed)
    }

    @Test func directDragNeverOutrunsTheFinger() {
        let s = VNCSession.demo()
        #expect(s.requestControl())
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        let input = InputController(session: s)
        let before = s.viewport.toView(s.pointer)
        input.handle([.pointerDelta(CGVector(dx: 20, dy: 0), speed: 3000, direct: true)])
        let after = s.viewport.toView(s.pointer)
        #expect(abs((after.x - before.x) - 20) < 0.01)
    }
}

@MainActor
struct LoupeTests {
    @Test func shrinksOnAShortCanvas() {
        #expect(Loupe.radius(in: CGRect(x: 0, y: 0, width: 400, height: 800)) == 92)
        #expect(Loupe.radius(in: CGRect(x: 0, y: 0, width: 700, height: 300)) == 75)
        #expect(Loupe.radius(in: CGRect(x: 0, y: 0, width: 200, height: 100)) == 56)
    }

    @Test func magnifiesSmallScreensMore() {
        #expect(Loupe.zoom(scale: 0.1) == 5)
        #expect(abs(Loupe.zoom(scale: 0.2) - 3) < 1e-9)
        #expect(Loupe.zoom(scale: 1) == 2.2)
        #expect(Loupe.helpsAiming(scale: 0.2))
        #expect(!Loupe.helpsAiming(scale: 0.3))
    }

    private let area = CGRect(x: 0, y: 0, width: 400, height: 800)

    @Test func sitsOnThePointerWhenNoFingerCoversIt() {
        #expect(Loupe.center(source: CGPoint(x: 200, y: 400), radius: 92, clearOfFinger: false, in: area) == CGPoint(x: 200, y: 400))
        #expect(Loupe.center(source: CGPoint(x: 10, y: 10), radius: 92, clearOfFinger: false, in: area) == CGPoint(x: 92, y: 92))
    }

    @Test func clearsTheFingerAboveOrBeside() {
        #expect(Loupe.center(source: CGPoint(x: 200, y: 400), radius: 92, clearOfFinger: true, in: area) == CGPoint(x: 200, y: 276))
        // A window's close button near the top: no room above, so beside, away from the edge.
        #expect(Loupe.center(source: CGPoint(x: 50, y: 60), radius: 92, clearOfFinger: true, in: area) == CGPoint(x: 174, y: 92))
        #expect(Loupe.center(source: CGPoint(x: 380, y: 60), radius: 92, clearOfFinger: true, in: area) == CGPoint(x: 256, y: 92))
    }

    @Test func staysCentredInASmallArea() {
        let small = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(Loupe.center(source: CGPoint(x: 5, y: 5), radius: 92, clearOfFinger: false, in: small) == CGPoint(x: 50, y: 50))
    }
}

@MainActor
struct AimTrackerTests {
    @Test func slowSteeringBringsTheLoupe() {
        var a = AimTracker()
        a.moved(speed: 50, at: 0)
        #expect(!a.isAiming(at: 0.1))
        a.moved(speed: 60, at: 0.35)
        #expect(a.isAiming(at: 0.35))
    }

    @Test func travellingFastPutsItAway() {
        var a = AimTracker()
        a.moved(speed: 50, at: 0)
        a.moved(speed: 900, at: 0.4)
        #expect(!a.isAiming(at: 0.4))
    }

    @Test func itLingersBrieflyAfterTheLift() {
        var a = AimTracker()
        a.moved(speed: 50, at: 0)
        a.moved(speed: 50, at: 0.4)
        a.lifted(at: 0.5)
        #expect(a.isAiming(at: 1.2))
        #expect(!a.isAiming(at: 1.6))
        // A fresh touch long after settles again first; then resting the finger keeps it up.
        a.moved(speed: 40, at: 2)
        #expect(!a.isAiming(at: 2.1))
        #expect(a.isAiming(at: 5))
    }

    @Test func aDirectHoldShowsItUntilTheLift() {
        var a = AimTracker()
        a.hold(at: 5)
        #expect(a.holding && a.isAiming(at: 5))
        a.lifted(at: 6)
        #expect(!a.holding && !a.isAiming(at: 6.1))
    }

    @Test func aClickEndsIt() {
        var a = AimTracker()
        a.moved(speed: 50, at: 0)
        a.stop()
        #expect(!a.isAiming(at: 0.5))
    }
}

@MainActor
struct TouchIntentGateTests {
    @Test func releasesAndLocalViewChangesNeverReachTheMac() {
        #expect(!TouchIntent.buttonUp.reachesMac)
        #expect(!TouchIntent.zoom(factor: 2, anchor: .zero).reachesMac)
        #expect(!TouchIntent.pan(CGVector(dx: 1, dy: 1)).reachesMac)
        #expect(!TouchIntent.panEnded(velocity: .zero).reachesMac)
        #expect(!TouchIntent.settle(undoMoves: 2).reachesMac)
    }

    @Test func pointerClicksAndScrollsReachTheMac() {
        #expect(TouchIntent.click(.left, at: nil).reachesMac)
        #expect(TouchIntent.buttonDown(at: nil).reachesMac)
        #expect(TouchIntent.pointerDelta(CGVector(dx: 1, dy: 0), speed: 10).reachesMac)
        #expect(TouchIntent.scroll(CGVector(dx: 0, dy: 4)).reachesMac)
        #expect(TouchIntent.scrollEnded(velocity: .zero).reachesMac)
        #expect(TouchIntent.grabbed.reachesMac)
    }
}

@MainActor
struct ComposeAndNamingTests {
    @Test func theKeyBarsReturnSendsTheWaitingText() {
        let s = VNCSession.demo()
        var sent = 0
        s.composeReturn = (UUID(), { sent += 1; return true })
        s.pressReturnKey()
        #expect(sent == 1)
        s.composeReturn = (UUID(), { false })   // empty box: an ordinary Return
        s.pressReturnKey()
        #expect(sent == 1)
    }

    @Test func windowsLineBreaksAreSeveralLines() {
        #expect(KeyMapping.pasteLines("rm -rf build\r\nmake").count == 2)
        #expect(KeyMapping.pasteLines("rm -rf build\rmake").count == 2)
        #expect(KeyMapping.pasteLines("hunter2\r\n") == ["hunter2"])
    }

    @Test func returnKeyVersusPastedLines() {
        #expect(ComposeInput.withoutTypedReturn(old: "hello", new: "hello\n") == "hello")
        #expect(ComposeInput.withoutTypedReturn(old: "hello", new: "hel\nlo") == "hello")   // caret mid-text
        #expect(ComposeInput.withoutTypedReturn(old: "a\nb", new: "a\nb\n") == "a\nb")      // pasted lines, then Return
        #expect(ComposeInput.withoutTypedReturn(old: "", new: "rm -rf build\nmake\n") == nil)
        #expect(ComposeInput.withoutTypedReturn(old: "a", new: "a\nb") == nil)
    }

    @Test func passwordsGoOutAsTyped() {
        #expect(ComposeInput.straightened("it\u{2019}s \u{201C}x\u{201D} \u{2014}force\u{2026}") == "it's \"x\" --force...")
        #expect(ComposeInput.straightened("Pa55-wörd!") == "Pa55-wörd!")
    }

    @Test func linesFromTheBoxAreConfirmedThenCleared() {
        let s = VNCSession.demo()
        #expect(s.requestControl())
        s.requestComposePaste("make\nmake test")
        #expect(s.pendingPaste == "make\nmake test")
        s.pendingPaste = nil   // Cancel: the box keeps its text
        #expect(s.composePastes == 0)
        s.requestComposePaste("make\nmake test")
        s.confirmPaste()
        #expect(s.composePastes == 1)
        s.pendingPaste = "from the clipboard"
        s.confirmPaste()
        #expect(s.composePastes == 1)
    }

    @Test func shortNamesWithTailscaleOffSayTailscaleIsOff() {
        #expect(Tailnet.looksOff(hostname: "my-mac", route: .unresolved, tunnelUp: false))
        #expect(!Tailnet.looksOff(hostname: "my-mac", route: .unresolved, tunnelUp: true))
        #expect(!Tailnet.looksOff(hostname: "my-mac.local", route: .unresolved, tunnelUp: false))
        #expect(!Tailnet.looksOff(hostname: "my-mac", route: .outside("192.168.1.20"), tunnelUp: false))
        #expect(!Tailnet.isShortName("10"))
    }

    @Test func observingDragAtTheWholeScreenSaysWhy() {
        let s = VNCSession.demo()
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        InputController(session: s).handle([.grabbed, .pointerDelta(CGVector(dx: 20, dy: 0), speed: 300)])
        #expect(s.lastBlockedInput != nil)
    }

    @Test func observingDragsLookAround() {
        let s = VNCSession.demo()
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        s.toggleZoom()
        #expect(s.zoomedIn)
        let input = InputController(session: s)
        let before = s.viewport.offset
        let pointer = s.pointer
        input.handle([.grabbed, .pointerDelta(CGVector(dx: 20, dy: 0), speed: 300)])
        #expect(abs(s.viewport.offset.x - before.x - 20) < 0.01)
        #expect(s.pointer == pointer)
        #expect(s.lastBlockedInput == nil)
        input.handle([.click(.left, at: nil)])
        #expect(s.lastBlockedInput != nil)
        s.toggleZoom()
        #expect(!s.zoomedIn)
    }

    @Test func onlyThePastedLinesGoToTheMac() {
        #expect(ComposeInput.inserted(old: "", new: "make\nmake test") == "make\nmake test")
        #expect(ComposeInput.inserted(old: "cd app", new: "cd app; make\nls") == "; make\nls")
        #expect(ComposeInput.inserted(old: "ab", new: "a1\n2b") == "1\n2")
        #expect(ComposeInput.inserted(old: "aa", new: "aa\naa") == "\naa")
    }

    @Test func namesComeFromTheHostname() {
        #expect(HostNaming.suggestedName(for: "studio-mac.tail1234.ts.net") == "Studio Mac")
        #expect(HostNaming.suggestedName(for: "zachs_mini") == "Zachs Mini")
        #expect(HostNaming.suggestedName(for: "100.101.102.103") == "100.101.102.103")
        #expect(HostNaming.suggestedName(for: "fd7a:115c:a1e0::1") == "fd7a:115c:a1e0::1")
        #expect(HostNaming.suggestedName(for: "  ") == "")
    }

    @Test func zoomKeyGoesInOnThePointerAndBackOut() {
        let s = VNCSession.demo()
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        #expect(s.viewport.isFit)
        s.toggleZoom()
        #expect(abs(s.viewport.scale - Viewport.readableScale) < 1e-9)
        let centre = s.viewport.toView(s.pointer)
        #expect(abs(centre.x - 200) < 1 && abs(centre.y - 150) < 1)
        s.toggleZoom()
        #expect(s.viewport.isFit)
    }
}

@MainActor
struct ViewportFitTests {
    @Test func aRotationThatClampsToTheWholeScreenIsFit() {
        let s = VNCSession.demo()
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        s.viewport.zoom(by: 1.01, anchor: CGPoint(x: 200, y: 150))
        #expect(!s.viewport.isFit)
        s.viewport.setBounds(CGSize(width: 300, height: 400), insets: .zero, displayScale: 3)
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        #expect(s.viewport.scale >= s.viewport.fitScale)
        #expect(s.viewport.isFit == (abs(s.viewport.scale - s.viewport.fitScale) < 0.0001))
    }
}
