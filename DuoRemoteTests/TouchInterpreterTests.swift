import Metal
import AVFAudio
import Foundation
import Testing
import CoreGraphics
import IOSurface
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

    /// A slow click whose thumb flattens a few points after the hold is still a click, not a drag.
    @Test mutating func slowPressThatRollsAfterTheHoldStillClicks() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        #expect(t.tick(time: 0.46) == [.grabbed])
        #expect(t.update(touches: [0: CGPoint(x: 105, y: 102)], time: 0.6).isEmpty)
        #expect(t.update(touches: [:], time: 0.8) == [.click(.left, at: nil)])
    }

    /// Once the finger has rested, the lightest move drags.
    @Test mutating func afterRestingALightMoveDrags() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.tick(time: 0.46)
        let move = t.update(touches: [0: CGPoint(x: 104, y: 100)], time: 1.2)
        #expect(move.first == .buttonDown(at: nil))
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

    /// Rest, press a button with a light move, then lift: the release goes where the press was aimed.
    @Test mutating func rollBeforeReleaseIsUndone() {
        _ = t.update(touches: [0: CGPoint(x: 100, y: 100)], time: 0)
        _ = t.tick(time: 0.46)
        _ = t.update(touches: [0: CGPoint(x: 103, y: 101)], time: 1.21)
        _ = t.update(touches: [0: CGPoint(x: 106, y: 103)], time: 1.23)
        #expect(t.update(touches: [:], time: 1.24) == [.settle(undoMoves: 2), .buttonUp])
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
        guard case .panEnded? = t.update(touches: [:], time: 0.1).first else { Issue.record("a pan became a tap"); return }
    }

    @Test mutating func threeFingerSwipeIsOneStep() {
        t.swipes = true
        let a: [Int: CGPoint] = [0: CGPoint(x: 100, y: 50), 1: CGPoint(x: 130, y: 50), 2: CGPoint(x: 160, y: 50)]
        _ = t.update(touches: a, time: 0)
        #expect(t.update(touches: a.mapValues { CGPoint(x: $0.x - 20, y: $0.y) }, time: 0.03).isEmpty)
        #expect(t.update(touches: a.mapValues { CGPoint(x: $0.x - 40, y: $0.y + 5) }, time: 0.06) == [.swipe(.left)])
        #expect(t.update(touches: a.mapValues { CGPoint(x: $0.x - 90, y: $0.y) }, time: 0.09).isEmpty)
        #expect(t.update(touches: [:], time: 0.1).isEmpty)
        _ = t.update(touches: a, time: 1)
        #expect(t.update(touches: a.mapValues { CGPoint(x: $0.x, y: $0.y - 40) }, time: 1.05) == [.swipe(.up)])
    }

    @Test mutating func threeFingerTapShowsTheControls() {
        // Fingers land and lift one after another.
        _ = t.update(touches: [0: CGPoint(x: 0, y: 0)], time: 0)
        _ = t.update(touches: [0: CGPoint(x: 0, y: 0), 1: CGPoint(x: 30, y: 0)], time: 0.02)
        _ = t.update(touches: [0: CGPoint(x: 0, y: 0), 1: CGPoint(x: 30, y: 0), 2: CGPoint(x: 60, y: 0)], time: 0.04)
        #expect(t.update(touches: [0: CGPoint(x: 0, y: 0), 1: CGPoint(x: 30, y: 0)], time: 0.15) == [.showControls])
        #expect(t.update(touches: [0: CGPoint(x: 0, y: 0)], time: 0.16).isEmpty)
        #expect(t.update(touches: [:], time: 0.17).isEmpty)
    }

    @Test mutating func restingThreeFingersIsNotATap() {
        let a: [Int: CGPoint] = [0: CGPoint(x: 0, y: 0), 1: CGPoint(x: 30, y: 0), 2: CGPoint(x: 60, y: 0)]
        _ = t.update(touches: a, time: 0)
        guard case .panEnded? = t.update(touches: [:], time: 0.8).first else { Issue.record("a rest became a tap"); return }
    }

    @Test func showingTheControlsNeverReachesTheMac() {
        #expect(!TouchIntent.showControls.reachesMac)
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
        #expect(abs(s.viewport.scale - Viewport.readableScale(contentWidth: 2880)) < 1e-9)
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

/// Finding a Mac dialog's buttons in recognised text.
@MainActor
struct PopupScoutTests {
    private func button(_ label: String, x: CGFloat, y: CGFloat = 500, w: CGFloat = 80, h: CGFloat = 24,
                        isDefault: Bool = false) -> PopupButton {
        PopupButton(label: label, rect: CGRect(x: x, y: y, width: w, height: h), isDefault: isDefault)
    }
    private let screen = CGSize(width: 2880, height: 1800)

    @Test func aLineOfLabelsIsButtons() {
        let m = PopupScout.labelMatches(in: "Don\u{2019}t Allow   Allow")
        #expect(m?.map(\.label) == ["Don't Allow", "Allow"])
        #expect(m?.first?.range == 0..<11)
        #expect(m?.last?.range == 14..<19)
    }

    @Test func aSentenceIsNotButtons() {
        #expect(PopupScout.labelMatches(in: "Allow apps to access your Documents") == nil)
        #expect(PopupScout.labelMatches(in: "Openness") == nil)
        #expect(PopupScout.labelMatches(in: "Dont Allow  Allow") == nil)
    }

    @Test func aDroppedSpaceStillMatches() {
        #expect(PopupScout.labelMatches(in: "Don'tAllow")?.map(\.label) == ["Don't Allow"])
        #expect(PopupScout.labelMatches(in: "Always  Allow  Deny")?.map(\.label) == ["Always Allow", "Deny"])
    }

    @Test func anEllipsisMapsBackToTheLine() {
        let m = PopupScout.labelMatches(in: "Cancel  Use Password\u{2026}")
        #expect(m?.map(\.label) == ["Cancel", "Use Password..."])
        #expect(m?.last?.range == 8..<21)
    }

    @Test func twoButtonsSideBySideAreAPopup() {
        let lines = [PopupScout.Line(text: "Photo Tidy would like to access files", rect: CGRect(x: 300, y: 400, width: 500, height: 30))]
        let p = PopupScout.popup(buttons: [button("Allow", x: 600, isDefault: true), button("Don't Allow", x: 400, w: 130)],
                                 lines: lines, recent: nil, screen: screen)
        #expect(p?.buttons.map(\.label) == ["Don't Allow", "Allow"])
        #expect(p?.region.contains(CGPoint(x: 500, y: 415)) == true)
        #expect(p?.asksForPassword == false)
    }

    @Test func stackedButtonsAreAPopupTopToBottom() {
        let bs = [button("Cancel", x: 460, y: 620, w: 80), button("Always Allow", x: 425, y: 500, w: 150),
                  button("Allow", x: 470, y: 560, w: 60, isDefault: true)]
        #expect(PopupScout.popup(buttons: bs, lines: [], recent: nil, screen: screen)?.buttons.map(\.label)
                == ["Always Allow", "Allow", "Cancel"])
    }

    @Test func leftAlignedMenuItemsAreNotAStack() {
        let bs = [button("Close", x: 100, y: 300, w: 60), button("Save", x: 100, y: 330, w: 48)]
        #expect(PopupScout.popup(buttons: bs, lines: [], recent: nil, screen: screen) == nil)
    }

    @Test func aLoneButtonNeedsAFreshDefaultButton() {
        let ok = button("OK", x: 600, isDefault: true)
        let here = CGRect(x: 300, y: 300, width: 500, height: 300)
        #expect(PopupScout.popup(buttons: [ok], lines: [], recent: nil, screen: screen) == nil)
        #expect(PopupScout.popup(buttons: [button("Delete", x: 600)], lines: [], recent: here, screen: screen) == nil)
        #expect(PopupScout.popup(buttons: [ok], lines: [], recent: here, screen: screen)?.buttons == [ok])
    }

    @Test func aMisreadButtonBesideTheOthersMeansNone() {
        let lines = [PopupScout.Line(text: "Dony Allow", rect: CGRect(x: 400, y: 500, width: 130, height: 24))]
        let p = PopupScout.popup(buttons: [button("Allow", x: 600, isDefault: true), button("Always Allow", x: 700, w: 150)],
                                 lines: lines, recent: nil, screen: screen)
        #expect(p == nil)
    }

    @Test func passwordPromptsAreNoticed() {
        let lines = [PopupScout.Line(text: "Enter your password to allow this.", rect: CGRect(x: 380, y: 420, width: 400, height: 26))]
        let p = PopupScout.popup(buttons: [button("Cancel", x: 400), button("OK", x: 600, isDefault: true)],
                                 lines: lines, recent: nil, screen: screen)
        #expect(p?.asksForPassword == true)
        #expect(p?.asksForMacPassword == true)
    }

    @Test func onlyMacosOwnPromptsGetTheMacPassword() {
        #expect(PopupScout.isMacPasswordPrompt("Installer is trying to install new software. Enter your password to allow this."))
        #expect(PopupScout.isMacPasswordPrompt("codesign wants to access key \u{201C}dev\u{201D} in your keychain. To allow this, enter the \u{201C}login\u{201D} keychain password."))
        #expect(PopupScout.isMacPasswordPrompt("System Settings wants to make changes. Enter your password to allow this."))
        // Asking for a name too: the empty name field has the focus, so the password isn't typed.
        #expect(!PopupScout.isMacPasswordPrompt("Enter an administrator\u{2019}s name and password to allow this."))
        #expect(!PopupScout.isMacPasswordPrompt("Enter the password for your Apple Account \u{201C}me@example.com\u{201D}"))
        #expect(!PopupScout.isMacPasswordPrompt("Enter your name and password for the server \u{201C}nas\u{201D}."))
        #expect(!PopupScout.isMacPasswordPrompt("iCloud needs your password to allow this"))
        #expect(!PopupScout.isMacPasswordPrompt("The Wi-Fi network \u{201C}Home\u{201D} requires a WPA2 password."))
        // "Unlock" alone is how password managers and disks ask, too.
        #expect(!PopupScout.isMacPasswordPrompt("Enter your master password to unlock 1Password"))
        #expect(!PopupScout.isMacPasswordPrompt("Enter a password to unlock the disk image \u{201C}Backup\u{201D}"))
        #expect(!PopupScout.isMacPasswordPrompt("Enter the passcode to unlock this device. To allow this, continue."))
        let lines = [PopupScout.Line(text: "Enter the password for your Apple Account.", rect: CGRect(x: 380, y: 420, width: 400, height: 26))]
        let p = PopupScout.popup(buttons: [button("Cancel", x: 400), button("Continue", x: 600, isDefault: true)],
                                 lines: lines, recent: nil, screen: screen)
        #expect(p?.asksForPassword == true)
        #expect(p?.asksForMacPassword == false)
    }

    @Test func theLockScreenIsRecognised() {
        let whole = CGRect(origin: .zero, size: screen)
        let clock = PopupScout.Line(text: "9:41", rect: CGRect(x: 1290, y: 260, width: 300, height: 180))
        let field = PopupScout.Line(text: "Enter Password", rect: CGRect(x: 1340, y: 1400, width: 200, height: 30))
        let name = PopupScout.Line(text: "Zach", rect: CGRect(x: 1400, y: 1340, width: 80, height: 30))
        #expect(PopupScout.lockScreen(lines: [clock, name, field], area: whole, screen: screen) == true)
        // The field alone may be a web page asking to "Enter password": can't tell.
        #expect(PopupScout.lockScreen(lines: [name, field], area: whole, screen: screen) == nil)
        // A big clock alone may be a screen saver: can't tell either way.
        #expect(PopupScout.lockScreen(lines: [clock], area: whole, screen: screen) == nil)
        // A dark screen (the display asleep) can't tell either.
        #expect(PopupScout.lockScreen(lines: [], area: whole, screen: screen) == nil)
        // Part of the screen: can't tell from a field alone.
        #expect(PopupScout.lockScreen(lines: [field], area: CGRect(x: 1200, y: 1300, width: 500, height: 200), screen: screen) == nil)
        // A busy page with a login field isn't the lock screen.
        let page = (0..<20).map { PopupScout.Line(text: "Line \($0) of a web page", rect: CGRect(x: 200, y: 100 + CGFloat($0) * 60, width: 600, height: 30)) }
        #expect(PopupScout.lockScreen(lines: page + [field], area: whole, screen: screen) == nil)
        #expect(PopupScout.lockScreen(lines: page, area: whole, screen: screen) == false)
        // A small clock in the menu bar isn't its big clock.
        let menuClock = PopupScout.Line(text: "9:41", rect: CGRect(x: 2700, y: 10, width: 60, height: 28))
        #expect(PopupScout.lockScreen(lines: [menuClock], area: whole, screen: screen) == false)
        // The field check the lock card makes before typing.
        #expect(PopupScout.showsPasswordField(lines: [name, field], screen: screen))
        #expect(!PopupScout.showsPasswordField(lines: [clock, name], screen: screen))
        // Two displays side by side: the lock screen centres on one of them.
        let two = CGSize(width: screen.width * 2, height: screen.height)
        let leftField = PopupScout.Line(text: "Enter Password", rect: field.rect)
        let leftClock = PopupScout.Line(text: "9:41", rect: clock.rect)
        #expect(PopupScout.lockScreen(lines: [leftClock, leftField], area: CGRect(origin: .zero, size: two), screen: two) == true)
    }

    @Test func theSameDialogReadAgainIsTheSame() {
        let a = Popup(buttons: [button("Cancel", x: 400), button("OK", x: 600)], region: .zero, asksForPassword: false)
        let b = Popup(buttons: [button("Cancel", x: 403), button("OK", x: 602)], region: .zero, asksForPassword: false)
        let c = Popup(buttons: [button("Cancel", x: 400), button("Delete", x: 600)], region: .zero, asksForPassword: false)
        #expect(a.isSame(as: b))
        #expect(!a.isSame(as: c))
    }

    @Test func accentIsSaturatedNotGrey() {
        #expect(PopupScout.isAccent(red: 10, green: 115, blue: 242))
        #expect(!PopupScout.isAccent(red: 220, green: 220, blue: 220))
        #expect(!PopupScout.isAccent(red: 40, green: 40, blue: 60))
    }

    @Test func aGraphiteDefaultButtonStandsOutFromTheDialog() {
        func grey(_ v: UInt8) -> RGB { RGB(r: v, g: v, b: v) }
        func face(_ label: String, x: CGFloat, _ f: UInt8, bg: UInt8) -> PopupButton {
            var b = button(label, x: x)
            b.face = grey(f)
            b.backdrop = grey(bg)
            return b
        }
        func guessed(_ g: [PopupButton]) -> [Bool] { PopupScout.withGreyDefault(g).map(\.isGreyDefault) }
        // Light mode: the highlighted button is dark grey; the other sits close to the background.
        let light = PopupScout.withGreyDefault([face("Cancel", x: 400, 255, bg: 236), face("OK", x: 600, 120, bg: 236)])
        #expect(light.map(\.isGreyDefault) == [false, true])
        // Only a guess: it styles the card, but doesn't count as the Mac's active window.
        let guess = Popup(buttons: light, region: .zero, asksForPassword: true)
        #expect(guess.looksActive && !guess.isActive)
        // Dark mode: lighter than the others.
        #expect(guessed([face("Cancel", x: 400, 90, bg: 50), face("OK", x: 600, 150, bg: 50)]) == [false, true])
        // Behind another window, every button looks alike: none is the highlighted one.
        #expect(guessed([face("Cancel", x: 400, 255, bg: 236), face("OK", x: 600, 250, bg: 236)]) == [false, false])
        // One backdrop sample landed on a field's border: the samples disagree, so no guess.
        #expect(guessed([face("Cancel", x: 400, 255, bg: 190), face("OK", x: 600, 255, bg: 236)]) == [false, false])
        // Colours not known: nothing guessed.
        #expect(guessed([button("Cancel", x: 400), button("OK", x: 600)]) == [false, false])
        // A coloured default is left as it is.
        #expect(guessed([face("Cancel", x: 400, 255, bg: 236), button("OK", x: 600, isDefault: true)]) == [false, false])
    }

    @Test func aTitleReadAgainMayDifferByALetterButNotAWord() {
        let title = "Safari wants to make changes."
        #expect(PopupScout.titleMatches(title, in: ["Safari wants to make changes."]))
        #expect(PopupScout.titleMatches(title, in: ["Safarl wants to make changes"]))
        #expect(PopupScout.titleMatches(title, in: ["something else", "safari wants to make chanqes"]))
        // Another app's dialog: the app's name is the only word that differs.
        #expect(!PopupScout.titleMatches(title, in: ["Terminal wants to make changes."]))
        #expect(!PopupScout.titleMatches("Mail wants to use your keychain", in: ["Maps wants to use your keychain"]))
        #expect(!PopupScout.titleMatches(title, in: ["Safari wants to make"]))
        #expect(PopupScout.titleMatches("", in: []))
        #expect(PopupScout.editDistance("kitten", "sitting") == 3)
    }

    @Test func updatesAreTrackedByArea() {
        let u = UpdateTracker()
        u.reset(size: screen)
        u.record(CGRect(x: 0, y: 0, width: 100, height: 100), at: 1)
        #expect(u.settledAreas(at: 1.1).isEmpty)   // still drawing
        #expect(u.settledAreas(at: 2).isEmpty)     // too small to be a dialog
        u.record(CGRect(x: 1000, y: 800, width: 400, height: 300), at: 3)
        u.record(CGRect(x: 100, y: 1500, width: 4, height: 30), at: 3.1)   // a caret elsewhere
        #expect(u.settledAreas(at: 4) == [CGRect(x: 1000, y: 800, width: 400, height: 300)])
        #expect(u.settledAreas(at: 5).isEmpty)     // reported once
        #expect(u.changed(CGRect(x: 1100, y: 900, width: 10, height: 10), since: 2))
        #expect(!u.changed(CGRect(x: 1100, y: 900, width: 10, height: 10), since: 3))
        #expect(!u.changed(CGRect(x: 2000, y: 100, width: 50, height: 50), since: 0))
    }

    @Test func aBlinkingCaretDoesntHoldBackASettledDialog() {
        let u = UpdateTracker()
        u.reset(size: screen)
        u.record(CGRect(x: 1000, y: 800, width: 400, height: 300), at: 1)        // a dialog
        for i in 0..<10 { u.record(CGRect(x: 100, y: 1500, width: 4, height: 30), at: 1 + Double(i) * 0.3) }   // a caret
        #expect(u.settledAreas(at: 3.8) == [CGRect(x: 1000, y: 800, width: 400, height: 300)])
        // Dictation's look takes a big area that's still changing, too.
        u.record(CGRect(x: 600, y: 200, width: 300, height: 200), at: 4)
        #expect(u.settledAreas(at: 4.1).isEmpty)
        #expect(u.settledAreas(at: 4.1, busyToo: true) == [CGRect(x: 600, y: 200, width: 300, height: 200)])
    }

    @Test func smallChangesFarApartDontAddUpToADialog() {
        let u = UpdateTracker()
        u.reset(size: screen)
        u.record(CGRect(x: 100, y: 100, width: 100, height: 40), at: 1)       // a clock
        u.record(CGRect(x: 2500, y: 1600, width: 100, height: 40), at: 1.1)   // a progress label
        #expect(u.settledAreas(at: 2).isEmpty)
        u.record(CGRect(x: 500, y: 500, width: 160, height: 40), at: 3)       // a dialog drawing in parts
        u.record(CGRect(x: 520, y: 560, width: 160, height: 40), at: 3.1)
        #expect(u.settledAreas(at: 4) == [CGRect(x: 500, y: 500, width: 180, height: 100)])
    }

    @Test func farApartButtonsOnOneBaselineJoinWhenNothingIsBetween() {
        // A keychain prompt: Always Allow at the left, Deny and Allow at the right.
        let bs = [button("Always Allow", x: 300, w: 150), button("Deny", x: 900, w: 70),
                  button("Allow", x: 990, w: 70, isDefault: true)]
        let title = PopupScout.Line(text: "Photo Tidy wants to use your confidential information", rect: CGRect(x: 300, y: 420, width: 700, height: 26))
        #expect(PopupScout.popup(buttons: bs, lines: [title], recent: nil, screen: screen)?.buttons.map(\.label)
                == ["Always Allow", "Deny", "Allow"])
        let between = PopupScout.Line(text: "Some text on the page behind", rect: CGRect(x: 550, y: 500, width: 300, height: 24))
        #expect(PopupScout.popup(buttons: bs, lines: [title, between], recent: nil, screen: screen)?.buttons.map(\.label)
                == ["Deny", "Allow"])
    }

    @Test func touchIDPromptsDontOfferPasswordTyping() {
        let lines = [PopupScout.Line(text: "Touch ID or enter your password to allow this.", rect: CGRect(x: 380, y: 440, width: 420, height: 26))]
        let p = PopupScout.popup(buttons: [button("Use Password...", x: 400, w: 150), button("Cancel", x: 600)],
                                 lines: lines, recent: nil, screen: screen)
        #expect(p?.buttons.map(\.label) == ["Use Password...", "Cancel"])
        #expect(p?.asksForPassword == false)
    }

    @Test func aHelpButtonIsNotAMisreadButton() {
        let lines = [PopupScout.Line(text: "?", rect: CGRect(x: 300, y: 500, width: 24, height: 24))]
        #expect(PopupScout.popup(buttons: [button("Cancel", x: 400), button("OK", x: 600, isDefault: true)],
                                 lines: lines, recent: nil, screen: screen) != nil)
    }

    @Test func passwordTextFarAboveIsAnotherWindows() {
        let lines = [PopupScout.Line(text: "Change your password", rect: CGRect(x: 380, y: 100, width: 300, height: 26)),
                     PopupScout.Line(text: "Do you want to save the changes?", rect: CGRect(x: 380, y: 440, width: 400, height: 26))]
        let p = PopupScout.popup(buttons: [button("Cancel", x: 400), button("Save", x: 600, isDefault: true)],
                                 lines: lines, recent: nil, screen: screen)
        #expect(p?.asksForPassword == false)
        #expect(p?.region.contains(CGPoint(x: 500, y: 110)) == false)
    }
}

/// The pop-up helper end to end on the demo screen's dialog (on-device text recognition).
@MainActor
struct PopupSessionTests {
    @Test func theDemoDialogIsFoundWithItsDefaultButton() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let popup = try #require(s.popup)
        #expect(popup.buttons.map(\.label) == ["Don't Allow", "Allow"])
        #expect(popup.buttons.map(\.isDefault) == [false, true])
        #expect(DemoFramebuffer.dialogButtons.allow.contains(popup.buttons[1].center))
        #expect(DemoFramebuffer.dialogButtons.dontAllow.contains(popup.buttons[0].center))
        #expect(!popup.asksForPassword)
    }

    /// Paints over part of the demo screen, as the Mac redrawing would.
    private func paint(_ rect: CGRect, in s: VNCSession, red: CGFloat = 0.05, green: CGFloat = 0.46, blue: CGFloat = 0.95) {
        guard let box = s.surface else { Issue.record("no screen"); return }
        box.surface.lock(options: [], seed: nil)
        defer { box.surface.unlock(options: [], seed: nil) }
        let h = Int(box.size.height)
        guard let ctx = CGContext(data: box.surface.baseAddress, width: Int(box.size.width), height: h, bitsPerComponent: 8,
                                  bytesPerRow: box.surface.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { Issue.record("no context"); return }
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.fill(CGRect(x: rect.minX, y: CGFloat(h) - rect.maxY, width: rect.width, height: rect.height))
    }

    @Test func tappingAButtonWhileWatchingTakesControlAndClicks() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let allow = try #require(s.popup?.buttons.last)
        #expect(!s.canSendInput)
        #expect(s.answer(allow))
        #expect(s.canSendInput)
        #expect(s.popup == nil)
        #expect(DemoFramebuffer.dialogButtons.allow.contains(s.pointer))
    }

    @Test func aButtonThatChangedIsReadAgainThenClicked() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let allow = try #require(s.popup?.buttons.last)
        let pointer = s.pointer
        // A few pixels of the button changed after it was read.
        paint(CGRect(x: allow.faceRect.minX + 2, y: allow.faceRect.minY + 2, width: 4, height: 4), in: s)
        #expect(!s.answer(allow))
        #expect(s.popupChecking)
        #expect(s.pointer == pointer)
        await s.lookForPopup(now: ProcessInfo.processInfo.systemUptime)
        #expect(!s.popupChecking)
        #expect(s.popup == nil)
        #expect(DemoFramebuffer.dialogButtons.allow.contains(s.pointer))
    }

    @Test func aDialogStillOpenAfterTheClickSaysSo() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let allow = try #require(s.popup?.buttons.last)
        #expect(s.answer(allow))
        await s.lookForPopup(now: ProcessInfo.processInfo.systemUptime + 1.5)   // the demo dialog never goes
        #expect(s.popup?.buttons.map(\.label) == ["Don't Allow", "Allow"])
        #expect(s.popupNote == .stillOpen(clicked: "Allow", wasDefault: true))
        #expect(s.answered == 0)
        s.pressReturnForPopup()
        #expect(s.popup == nil)
        #expect(s.popupNote == nil)
    }

    @Test func anIgnoredCancelIsOfferedEscapeNotReturn() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let dontAllow = try #require(s.popup?.buttons.first)
        #expect(s.answer(dontAllow))
        await s.lookForPopup(now: ProcessInfo.processInfo.systemUptime + 1.5)
        // Return would press Allow, the other button: only Escape is offered.
        #expect(s.popupNote == .stillOpen(clicked: "Don't Allow", wasDefault: false))
        s.pressEscapeForPopup()
        #expect(s.popup == nil)
        #expect(PopupScout.isCancelLike("Don't Allow"))
        #expect(!PopupScout.isCancelLike("Allow"))
        #expect(!PopupScout.isCancelLike("Always Allow"))
    }

    @Test func theDialogIsReadAgainJustBeforeTyping() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let popup = try #require(s.popup)
        #expect(!popup.titleText.isEmpty)
        #expect(popup.isActive)
        let fresh = await s.rereadPopup(popup)
        #expect(fresh?.isSame(as: popup) == true)
        #expect(fresh?.isActive == true)
        #expect(PopupScout.wordsKey("Don\u{2019}t  Allow!") == PopupScout.wordsKey("dont allow"))
    }

    @Test func aHiddenDialogStillStopsTypingUntilItsGone() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let popup = try #require(s.popup)
        s.dismissPopup()
        #expect(s.popup == nil)
        #expect(s.dismissedPopup != nil)
        #expect(s.typingBlockedReason == "Answer the pop-up first")
        #expect(await s.openApp(named: "Safari") == false)
        s.toggleDictation()
        #expect(!s.dictation.isOn)
        s.unhidePopup()
        #expect(s.popup?.isSame(as: popup) == true)
        #expect(s.dismissedPopup == nil)
        // Gone from the Mac: typing is fine again.
        s.dismissPopup()
        paint(popup.region, in: s, red: 0.3, green: 0.6, blue: 0.7)
        s.updates.record(popup.region, at: ProcessInfo.processInfo.systemUptime)
        await s.lookForPopup(now: ProcessInfo.processInfo.systemUptime + 1.5)
        #expect(s.dismissedPopup == nil)
        #expect(s.typingBlockedReason == nil)
    }

    @Test func aDialogThatGoesAfterTheClickIsAnswered() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let popup = try #require(s.popup)
        #expect(s.answer(popup.buttons[1]))
        paint(popup.region, in: s, red: 0.3, green: 0.6, blue: 0.7)
        await s.lookForPopup(now: ProcessInfo.processInfo.systemUptime + 1.5)
        #expect(s.popup == nil)
        #expect(s.popupNote == nil)
        #expect(s.answered == 1)
        #expect(s.toast?.text == "Answered")
    }

    @Test func aDialogThatLostFocusIsntTypedInto() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let popup = try #require(s.popup)
        // Its highlighted button turned grey: it's not the Mac's active window any more.
        paint(DemoFramebuffer.dialogButtons.allow, in: s, red: 0.86, green: 0.86, blue: 0.86)
        let fresh = await s.rereadPopup(popup)
        #expect(fresh?.isActive != true)
    }

    @Test func hidingTheCardForgetsATapStillBeingChecked() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let allow = try #require(s.popup?.buttons.last)
        paint(CGRect(x: allow.faceRect.minX + 2, y: allow.faceRect.minY + 2, width: 4, height: 4), in: s)
        let pointer = s.pointer
        #expect(!s.answer(allow))
        s.dismissPopup()
        #expect(!s.popupChecking)
        s.unhidePopup()
        await s.lookForPopup(now: ProcessInfo.processInfo.systemUptime)
        // Shown again, but nothing is clicked without a new tap.
        #expect(s.popup != nil)
        #expect(s.pointer == pointer)
    }

    @Test func bringToFrontClicksOnlyTheDialogAsRead() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let popup = try #require(s.popup)
        #expect(!popup.titleRect.isNull)
        let allow = popup.buttons[1]
        paint(CGRect(x: allow.faceRect.minX + 2, y: allow.faceRect.minY + 2, width: 4, height: 4), in: s)
        let pointer = s.pointer
        s.bringPopupToFront()
        // Changed since it was read: read again, nothing clicked.
        #expect(s.pointer == pointer)
        #expect(s.popupChecking)
    }

    @Test func hiddenTypingGoesOnlyToTheDialogItWasOpenedFor() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        let popup = try #require(s.popup)
        s.requestPasswordEntry()
        #expect(s.passwordEntryTarget == .dialog(popup))
        #expect(await s.passwordEntryProblem() == nil)
        s.dismissPopup()
        #expect(await s.passwordEntryProblem()?.hasPrefix("The pop-up is hidden") == true)
        s.unhidePopup()
        // Gone from the Mac: nothing goes to whatever is in front now.
        paint(popup.region, in: s, red: 0.3, green: 0.6, blue: 0.7)
        s.updates.record(popup.region, at: ProcessInfo.processInfo.systemUptime)
        await s.lookForPopup(now: ProcessInfo.processInfo.systemUptime + 1.5)
        #expect(s.popup == nil)
        #expect(await s.passwordEntryProblem() == "The pop-up closed. Nothing was typed.")
        s.forgetPasswordEntryTarget()
        #expect(await s.passwordEntryProblem() == nil)
    }

    @Test func aDismissedDialogStaysDismissed() async {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        s.dismissPopup()
        #expect(s.popup == nil)
        s.updates.record(CGRect(origin: .zero, size: CGSize(width: 2880, height: 1800)), at: 150)
        await s.lookForPopup(now: 200)
        #expect(s.popup == nil)
    }

    @Test func theZoomButtonShowsTheDialog() async {
        let s = VNCSession.demo()
        s.viewport.setBounds(CGSize(width: 400, height: 300), insets: .zero, displayScale: 3)
        await s.lookForPopup(now: 100)
        guard let region = s.popup?.region else { Issue.record("no pop-up"); return }
        s.toggleZoom()
        #expect(!s.viewport.isFit)
        let shown = s.viewport.visibleRect
        let a = s.viewport.toView(CGPoint(x: region.minX, y: region.minY))
        let b = s.viewport.toView(CGPoint(x: region.maxX, y: region.maxY))
        #expect(shown.contains(a) && shown.contains(b))
    }

    @Test func theHelperCanBeTurnedOff() async {
        UserDefaults.standard.set(false, forKey: "popupHelper")
        defer { UserDefaults.standard.removeObject(forKey: "popupHelper") }
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        #expect(s.popup == nil)
    }
}

/// The ••• shortcuts: dictation, Open an App, Lock, nearby Macs, typing the saved password.
@MainActor
struct ShortcutTests {
    @Test func dictatedPhrasesAreSpacedAndNeverPressReturn() {
        #expect(DictationText.phrase("Hello there.", after: nil) == "Hello there.")
        #expect(DictationText.phrase("How are you?", after: ".") == " How are you?")
        #expect(DictationText.phrase(" new\nline ", after: " ") == "new line")
        #expect(DictationText.phrase(", then", after: "s") == ", then")
        #expect(DictationText.phrase("\n", after: "a") == "")
        let typed = DictationText.phrase("one\r\ntwo\u{2029}three\u{85}four", after: nil)
        #expect(typed == "one two three four")
    }

    @Test func spotlightGetsOneTrimmedLine() {
        #expect(SpotlightText.query("  Activity\nMonitor \n") == "Activity Monitor")
        #expect(SpotlightText.query("\n\t ") == "")
    }

    @Test func openAppTypesOnlyIntoSpotlightAndReturnWaitsForTheName() {
        // Spotlight opened: new words appeared where it draws.
        #expect(SpotlightText.appeared(in: ["Inbox", "Spotlight Search"], before: ["Inbox"]))
        #expect(!SpotlightText.appeared(in: ["Inbox", ""], before: ["Inbox"]))
        #expect(!SpotlightText.appeared(in: ["Inbox"], before: ["inbox"]))
        // Its field shows the name, newly, at the start of a line.
        #expect(SpotlightText.showsNew("Activity Monitor", in: ["ActivityMonitor — Application"], before: ["Spotlight Search"]))
        #expect(SpotlightText.showsNew("Café", in: ["Cafe"], before: []))
        #expect(!SpotlightText.showsNew("Mail", in: ["Mailboxes are full"], before: ["Mailboxes are full"]))
        #expect(!SpotlightText.showsNew("Mail", in: ["Check your Mail"], before: []))
        #expect(!SpotlightText.showsNew("Safari", in: ["Messages", "Mail"], before: []))
        #expect(!SpotlightText.showsNew("...", in: ["anything"], before: []))
    }

    @Test func bonjourTargetsBecomeHostnames() {
        #expect(NearbyMacs.hostname(fromTarget: "Studio-Mac.local.") == "Studio-Mac.local")
        #expect(NearbyMacs.hostname(fromTarget: ".") == "")
    }

    @Test func lockAndOpenAppTakeControl() async {
        let s = VNCSession.demo()
        s.unlockCheckDelay = .milliseconds(10)
        #expect(!s.canSendInput)
        #expect(s.lockMac())
        #expect(s.canSendInput)
        #expect(s.macLocked)
        // Nothing is typed blind into the lock screen, even with its card hidden.
        #expect(await s.openApp(named: "Safari") == false)
        #expect(s.toast?.text == "Unlock the Mac first")
        s.closeLockCard()
        #expect(s.lockCardClosed)
        #expect(await s.openApp(named: "Safari") == false)
        s.showLockCard()
        #expect(s.macLocked)
        s.notePasswordTyped(onLockScreen: true)
        s.pressReturnOnLockScreen()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!s.macLocked)
        #expect(s.toast?.text == "Unlocked")
        s.observe()
        #expect(await s.openApp(named: "Safari"))
        #expect(s.canSendInput)
        #expect(await s.openApp(named: " \n") == false)
    }

    @Test func openAppWontTypeIntoAPopUp() async {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        #expect(s.popup != nil)
        #expect(await s.openApp(named: "Safari") == false)
        #expect(s.toast?.text == "Answer the pop-up first")
    }

    @Test func theLockCardTypesThenOffersReturnThenChecks() async {
        let s = VNCSession.demo()
        s.unlockCheckDelay = .milliseconds(10)
        s.lockMac()
        s.notePasswordTyped(onLockScreen: true)
        #expect(s.lockNote == .typed)
        #expect(s.toast == nil)
        s.pressReturnOnLockScreen()
        #expect(s.lockNote == .unlocking)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(s.lockNote == nil)
        #expect(!s.macLocked)
    }

    @Test func aRefusedLockScreenPasswordSaysSo() async {
        let s = VNCSession.demo()
        s.unlockCheckDelay = .milliseconds(10)
        s.demoRefusesPasswords = true
        s.lockMac()
        // Typed by hand (not the saved one), and the demo lock screen keeps asking.
        s.notePasswordSent()
        #expect(s.lockNote == .unlocking)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(s.lockNote == .refused(saved: false))
        #expect(s.macLocked)
        s.closeLockCard()
        #expect(!s.macLocked)
        #expect(s.lockCardClosed)
    }

    @Test func aHandTypedPasswordUnlocksTheDemo() async {
        let s = VNCSession.demo()
        s.unlockCheckDelay = .milliseconds(10)
        s.lockMac()
        s.notePasswordSent()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!s.macLocked)
        #expect(s.toast?.text == "Unlocked")
    }

    @Test func hidingTheLockCardKeepsWhereItGotTo() {
        let s = VNCSession.demo()
        s.lockMac()
        s.notePasswordTyped(onLockScreen: true)
        s.closeLockCard()
        #expect(s.lockCardClosed)
        s.showLockCard()
        #expect(s.macLocked)
        // Still typed: Face ID isn't offered again to type it twice.
        #expect(s.lockNote == .typed)
    }

    @Test func dictationWontStartOverAPopUp() async {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        s.toggleDictation()
        #expect(!s.dictation.isOn)
        #expect(s.toast?.text == "Answer the pop-up first")
    }

    @Test func aLatchedModifierIsntSpentOnAPopUpButton() async throws {
        let s = VNCSession.demo()
        await s.lookForPopup(now: 100)
        s.modifiers.tap(.command)
        let allow = try #require(s.popup?.buttons.last)
        #expect(s.answer(allow))
        #expect(s.modifiers.mode(of: .command) == .latched)
    }

    @Test func macNamesForNearbyMacs() {
        #expect(NearbyMacs.localHostname(forName: "Zach\u{2019}s Mac mini") == "Zachs-Mac-mini.local")
        #expect(NearbyMacs.localHostname(forName: "Studio  Mac") == "Studio-Mac.local")
        #expect(NearbyMacs.localHostname(forName: "Caf\u{E9}") == "Cafe.local")
        #expect(NearbyMacs.localHostname(forName: "\u{1F600}") == "")
        #expect(NearbyMacs.shortName(forLocal: "Studio-Mac.local.") == "studio-mac")
    }

    @Test func savedPasswordTypingNeedsTailscaleAndASavedPassword() async {
        let url = FileManager.default.temporaryDirectory.appending(path: "hosts-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let c = SessionCoordinator(store: HostStore(fileURL: url))
        c.openDemo()
        #expect(!c.canTypeSavedPassword)
        #expect(c.active?.savedPasswordTypable == false)
        #expect(await c.typeSavedPassword(into: .lockScreen) == false)
    }

    @Test func aTypedPasswordWithoutADialogJustSaysSo() {
        let s = VNCSession.demo()
        s.notePasswordTyped()
        #expect(s.passwordsTyped == 1)
        #expect(s.popupNote == nil)
        #expect(s.toast?.text == "Password typed")
    }

    @Test func goingBackToObservingStopsDictation() {
        let s = VNCSession.demo()
        s.observe()
        #expect(s.dictation.state == .off)
    }
}

/// The Mac screen's shader is compiled when the app runs: a mistake in it would show only as a
/// blank screen, so it's compiled here.
@MainActor
struct RendererTests {
    @Test func theScreenShaderCompiles() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil, "no Metal device")
        #expect(FramebufferRenderer() != nil)
    }
}

struct LiveMicPolicyTests {
    @Test func receiverRequiresPrivateTLSAndUnambiguousPath() {
        let token = String(repeating: "a", count: 43)
        let root = "wss://mini.example-tailnet.ts.net"
        #expect(LiveMicDestination(address: root + "/v1/live-mic", token: token)?
            .request().value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        for address in [
            "ws://mini.example-tailnet.ts.net/v1/live-mic",
            "wss://example.com/v1/live-mic",
            "wss://mini.example-tailnet.ts.net.evil.example/v1/live-mic",
            "wss://user@mini.example-tailnet.ts.net/v1/live-mic",
            root + "/v1/live-mic?token=must-not-leak",
            root + "/v1/live-mic#token",
            root + "/v1/%6cive-mic",
        ] {
            #expect(LiveMicDestination(address: address, token: token) == nil)
        }
        #expect(LiveMicDestination(address: root + "/v1/live-mic", token: token + "\nnext") == nil)
        #expect(LiveMicDestination(address: root + "/v1/live-mic", token: token + ".") == nil)
        #expect(LiveMicDestination(address: root + "/v1/live-mic", token: String(repeating: "a", count: 129)) == nil)
    }

    @Test func pastedTokenIgnoresOnlyBoundaryWhitespace() throws {
        let token = String(repeating: "t", count: 43)
        let address = "wss://mini.example-tailnet.ts.net:9451/v1/live-mic"
        let destination = try #require(LiveMicDestination(address: address, token: " " + token + "\r\n"))
        #expect(destination.token == token)
        #expect(LiveMicDestination(address: address, token: "prompt% " + token) == nil)
    }

    @Test func receiverSuggestionOnlyUsesMatchingSavedHostname() {
        let configured = "mini.example-tailnet.ts.net"
        #expect(LiveMicDestination.suggestedAddress(hostname: "Mini", configuredHost: configured)
                == "wss://mini.example-tailnet.ts.net:9451/v1/live-mic")
        #expect(LiveMicDestination.suggestedAddress(hostname: "other", configuredHost: configured).isEmpty)
        #expect(LiveMicDestination.suggestedAddress(hostname: "192.168.1.84", configuredHost: configured).isEmpty)
        #expect(LiveMicDestination.suggestedAddress(hostname: "other.example-tailnet.ts.net", configuredHost: configured)
                == "wss://other.example-tailnet.ts.net:9451/v1/live-mic")
    }

    @Test func audioPacingAbsorbsJitterAndResetsAfterAStall() {
        var pacer = LiveMicPacer()
        let start = ContinuousClock.now
        #expect(pacer.deadline(after: start) == start + .milliseconds(20))
        #expect(pacer.deadline(after: start + .milliseconds(29)) == start + .milliseconds(40))
        #expect(pacer.deadline(after: start + .milliseconds(59)) == start + .milliseconds(69))
        #expect(pacer.deadline(after: start + .milliseconds(200)) == start + .milliseconds(220))
        #expect(pacer.deadline(after: start + .milliseconds(220)) == start + .milliseconds(240))
    }

    @Test func dividesOddSizedChunksIntoExactWireFrames() {
        var framer = LiveMicFramer()
        let bytes = Data((0..<1600).map { UInt8(truncatingIfNeeded: $0) })
        var out: [Data] = []
        framer.feed(bytes.subdata(in: 0..<500)) { out.append($0) }
        #expect(out.isEmpty)
        framer.feed(bytes.subdata(in: 500..<1500)) { out.append($0) }
        #expect(out == [bytes.subdata(in: 0..<640), bytes.subdata(in: 640..<1280)])
        framer.feed(bytes.subdata(in: 1500..<1600)) { out.append($0) }
        #expect(out.count == 2)
    }
}

@MainActor
struct LiveMicGateTests {
    @Test func savedMacCanPairOfflineWithoutEnablingTheMicrophone() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let keychain = KeychainStore(service: "DuoRemote.test." + UUID().uuidString)
        do {
            try await keychain.set("synthetic-capability-probe", key: "capability")
            try await keychain.delete(key: "capability")
        } catch KeychainStoreError.unhandledError(status: -34018) {
            withKnownIssue("Unsigned simulator hosts lack the Keychain entitlement; entitled-device pairing remains an integration gate.") {
                Issue.record("Simulator Keychain returned errSecMissingEntitlement.")
            }
            return
        }
        let store = HostStore(fileURL: url, keychain: keychain)
        let coordinator = SessionCoordinator(store: store)
        let mac = Host(name: "Test Mac", hostname: "mini.example-tailnet.ts.net", username: "test")
        store.add(mac)
        let link = try #require(LiveMicDestination(address: "wss://mini.example-tailnet.ts.net:9451/v1/live-mic",
                                                   token: String(repeating: "a", count: 43)))
        #expect(coordinator.active == nil)
        #expect(!(await coordinator.setLiveMicLink(link, for: UUID())))
        #expect(await coordinator.setLiveMicLink(link, for: mac.id))
        #expect(await coordinator.hasLiveMicLink(for: mac.id))
        let session = VNCSession(hostname: mac.hostname)
        #expect(!(await coordinator.startLiveMic(for: session, hostID: mac.id)))
        #expect(session.liveMic.state == .off)
        #expect(await coordinator.removeLiveMicLink(for: mac.id))
        #expect(!(await coordinator.hasLiveMicLink(for: mac.id)))
        try? FileManager.default.removeItem(at: url)
    }

    @Test func disconnectedOrDemoSessionsCannotRequestMicrophone() async {
        let store = HostStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let coordinator = SessionCoordinator(store: store)
        let other = VNCSession(hostname: "mini")
        var problem: String?
        let started = await coordinator.startLiveMic(for: other, hostID: UUID()) { problem = $0 }
        #expect(!started)
        #expect(problem == "Connect to this saved Mac first.")
        #expect(other.liveMic.state == .off)
        coordinator.openDemo()
        guard let demo = coordinator.active, let host = coordinator.activeHost else {
            Issue.record("Expected an in-app demo")
            return
        }
        _ = demo.requestControl()
        #expect(!coordinator.liveMicAllowed(for: demo, hostID: host.id))
        #expect(!(await coordinator.startLiveMic(for: demo, hostID: host.id)))
        #expect(!(await coordinator.startLiveMic(for: demo, hostID: host.id)))
        #expect(!(await demo.openSkydiveForLiveMic()))
        #expect(demo.liveMic.state == .off)
    }
}

struct LiveMicLifecycleTests {
    @Test func nextAttemptClearsPreviousStopReason() throws {
        var mic = LiveMicLifecycle()
        let started1 = mic.begin()
        let first = try #require(started1)
        let accepted2 = mic.markLive(first)
        #expect(accepted2)
        let accepted3 = mic.end(.off, reason: .audioInterruption, attempt: first)
        #expect(accepted3)
        #expect(mic.lastStopReason == .audioInterruption)
        let started4 = mic.begin()
        let second = try #require(started4)
        #expect(second != first)
        #expect(mic.state == .connecting)
        #expect(mic.lastStopReason == nil)
        let accepted5 = mic.markLive(second)
        #expect(accepted5)
        #expect(mic.state == .live)
    }

    @Test func stoppingTwicePreservesFirstReasonAndGeneration() throws {
        var mic = LiveMicLifecycle()
        let started6 = mic.begin()
        let attempt = try #require(started6)
        let accepted7 = mic.end(.off, reason: .explicitStop, attempt: attempt)
        #expect(accepted7)
        let generation = mic.generation
        let accepted8 = !mic.end(.off, reason: .sessionEnded)
        #expect(accepted8)
        #expect(mic.lastStopReason == .explicitStop)
        #expect(mic.state == .off)
        #expect(mic.generation == generation)
        #expect(!mic.isCurrent(attempt))
    }

    @Test func obsoleteCallbacksCannotChangeNewAttempt() throws {
        var mic = LiveMicLifecycle()
        let started9 = mic.begin()
        let old = try #require(started9)
        let accepted10 = mic.end(.off, reason: .controlLost)
        #expect(accepted10)
        let started11 = mic.begin()
        let current = try #require(started11)
        let accepted12 = !mic.markLive(old)
        #expect(accepted12)
        #expect(mic.state == .connecting)
        let accepted13 = !mic.end(.failed("Synthetic stale close"), reason: .remoteSocketClosed(code: 1008), attempt: old)
        #expect(accepted13)
        let accepted14 = mic.markLive(current)
        #expect(accepted14)
        let accepted15 = !mic.end(.off, reason: .audioRouteChanged, attempt: old)
        #expect(accepted15)
        let accepted16 = !mic.end(.off, reason: .audioInterruption, attempt: old)
        #expect(accepted16)
        #expect(mic.state == .live)
        #expect(mic.lastStopReason == nil)
        #expect(mic.generation == current)
        #expect(mic.isCurrent(current))
    }

    @Test func duplicateStartDoesNotReplaceActiveAttempt() throws {
        var mic = LiveMicLifecycle()
        let started17 = mic.begin()
        let current = try #require(started17)
        let accepted18 = mic.markLive(current)
        #expect(accepted18)
        let accepted19 = mic.begin() == nil
        #expect(accepted19)
        #expect(mic.state == .live)
        #expect(mic.isCurrent(current))
    }

    @Test func dismissingFailureKeepsItsOriginalReason() throws {
        var mic = LiveMicLifecycle()
        let started20 = mic.begin()
        let current = try #require(started20)
        let accepted21 = mic.end(.failed("Synthetic transport failure"), reason: .networkError(code: -1005), attempt: current)
        #expect(accepted21)
        let accepted22 = !mic.end(.off, reason: .explicitStop)
        #expect(accepted22)
        #expect(mic.state == .off)
        #expect(mic.lastStopReason == .networkError(code: -1005))
    }

    @Test func transportReasonsUseOnlyKnownCodes() {
        typealias Reason = LiveMicLifecycle.StopReason
        #expect(Reason.transport(closeCode: .policyViolation, error: nil) == .remoteSocketClosed(code: 1008))
        #expect(Reason.transport(closeCode: .invalid, error: URLError(.networkConnectionLost)) == .networkError(code: -1005))
        #expect(Reason.transport(closeCode: .invalid, error: POSIXError(.ENOTCONN)) == .networkError(code: 57))
        #expect(Reason.transport(closeCode: .invalid, error: nil) == .unknown)
        #expect(Reason.transport(closeCode: .invalid, error: URLError(.cancelled)) == .unknown)
        #expect(Reason.transport(closeCode: .invalid, error: NSError(domain: "Synthetic", code: 1)) == .unknown)
    }
}

struct LiveMicAudioPolicyTests {
    @Test func onlyVerifiedBuiltInCanSettleBeforeEngineStart() throws {
        let selected = try #require(LiveMicInputIdentity(ports: [builtIn]))
        let other = try #require(LiveMicInputIdentity(ports: [external]))
        for event in [AVAudioSession.RouteChangeReason.categoryChange, .routeConfigurationChange] {
            for ports in [nil, []] as [[LiveMicInputIdentity.Port]?] {
                #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: ports, after: selected,
                                                          event: event, settlingBeforeStart: true) == nil)
                #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: ports, after: selected,
                                                          event: event) != nil)
                #expect(LiveMicAudioPolicy.routeStopReason(captured: other, before: ports, after: other,
                                                          event: event, settlingBeforeStart: true) != nil)
            }
        }
        for event in [nil, .newDeviceAvailable, .oldDeviceUnavailable, .unknown, .override] as [AVAudioSession.RouteChangeReason?] {
            #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: [], after: selected,
                                                      event: event, settlingBeforeStart: true) != nil)
        }
        for ports in [[builtIn, builtIn], [external]] {
            #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: ports, after: selected,
                                                      event: .categoryChange, settlingBeforeStart: true) != nil)
        }
        for current in [nil, other] {
            #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: [], after: current,
                                                      event: .categoryChange, settlingBeforeStart: true) != nil)
        }
    }

    @Test func runningBuiltInMicSurvivesARouteUpdateWithoutHistory() throws {
        let selected = try #require(LiveMicInputIdentity(ports: [builtIn]))
        let other = try #require(LiveMicInputIdentity(ports: [external]))
        func reason(_ captured: LiveMicInputIdentity, before: [LiveMicInputIdentity.Port]?, after: LiveMicInputIdentity?,
                    _ event: AVAudioSession.RouteChangeReason?, running: Bool = true) -> LiveMicLifecycle.StopReason? {
            LiveMicAudioPolicy.routeStopReason(captured: captured, before: before, after: after,
                                               event: event, engineRunning: running)
        }
        for event in [AVAudioSession.RouteChangeReason.categoryChange, .routeConfigurationChange] {
            for ports in [nil, []] as [[LiveMicInputIdentity.Port]?] {
                #expect(reason(selected, before: ports, after: selected, event) == nil)
                #expect(reason(selected, before: ports, after: selected, event, running: false) != nil)
                #expect(reason(selected, before: ports, after: other, event) == .audioRouteChanged)
                #expect(reason(selected, before: ports, after: nil, event) == .audioRouteUnverified(.current))
                #expect(reason(other, before: ports, after: other, event) != nil)
            }
            #expect(reason(selected, before: [external], after: selected, event) == .audioRouteChanged)
            #expect(reason(selected, before: [builtIn, builtIn], after: selected, event) != nil)
        }
        for event in [nil, .newDeviceAvailable, .oldDeviceUnavailable, .unknown, .override] as [AVAudioSession.RouteChangeReason?] {
            #expect(reason(selected, before: [], after: selected, event) != nil)
        }
    }

    @Test func everyBatchIsCheckedAfterItWasCaptured() throws {
        let mic = try #require(LiveMicInputIdentity(ports: [builtIn]))
        let other = try #require(LiveMicInputIdentity(ports: [external]))
        let ms: UInt64 = 1_000_000
        var g = LiveMicInputGuard(captured: mic)
        var reads = 0
        // Five frames from one tap buffer share one check; the next buffer gets its own.
        for i in 0..<5 as Range<UInt64> {
            #expect(g.verdict(capturedAt: 1000 * ms, now: (1001 + i * 20) * ms) { reads += 1; return mic } == .send)
        }
        #expect(reads == 1)
        #expect(g.verdict(capturedAt: 1100 * ms, now: 1101 * ms) { reads += 1; return mic } == .send)
        #expect(reads == 2)
        // A switch nobody reported, with the engine still running, stops before its audio is sent.
        #expect(g.verdict(capturedAt: 1200 * ms, now: 1201 * ms) { other } == .stop(.audioRouteChanged))
    }

    @Test func audioAroundAnUnexplainedRouteReportIsDropped() throws {
        let mic = try #require(LiveMicInputIdentity(ports: [builtIn]))
        let ms: UInt64 = 1_000_000
        var g = LiveMicInputGuard(captured: mic)
        #expect(g.verdict(capturedAt: 1000 * ms, now: 1001 * ms) { mic } == .send)
        g.routeUnexplained(at: 1010 * ms)
        // Already checked and queued, but captured before the report.
        #expect(g.verdict(capturedAt: 1000 * ms, now: 1020 * ms) { mic } == .drop)
        #expect(g.verdict(capturedAt: 1100 * ms, now: 1101 * ms) { mic } == .drop)
        #expect(g.verdict(capturedAt: 1200 * ms, now: 1201 * ms) { mic } == .send)
    }

    @Test func aMissingInputSendsNothingAndSoonStops() throws {
        let mic = try #require(LiveMicInputIdentity(ports: [builtIn]))
        let ms: UInt64 = 1_000_000
        var g = LiveMicInputGuard(captured: mic)
        #expect(g.verdict(capturedAt: 1000 * ms, now: 1001 * ms) { nil } == .drop)
        #expect(g.verdict(capturedAt: 1100 * ms, now: 1101 * ms) { nil } == .drop)
        var recovered = g
        #expect(recovered.verdict(capturedAt: 1200 * ms, now: 1201 * ms) { mic } == .drop)
        #expect(recovered.verdict(capturedAt: 1400 * ms, now: 1401 * ms) { mic } == .send)
        #expect(g.verdict(capturedAt: 1510 * ms, now: 1511 * ms) { nil } == .stop(.audioRouteUnverified(.running)))
    }

    @Test func dictationEndsOnlyWhenTheMicrophoneIsLostAndSaysWhy() {
        typealias Kind = AVAudioSession.InterruptionType
        #expect(DictationAudioPolicy.interruptionNotice(type: Kind.began.rawValue) != nil)
        #expect(DictationAudioPolicy.interruptionNotice(type: Kind.ended.rawValue) == nil)
        #expect(DictationAudioPolicy.interruptionNotice(type: nil) != nil)
        #expect(DictationAudioPolicy.configurationNotice(engineRunning: true) == nil)
        #expect(DictationAudioPolicy.configurationNotice(engineRunning: false) != nil)
    }

    @Test func openingErrorsIdentifyTheFailedStepWithoutServerText() {
        typealias Reason = LiveMicLifecycle.StopReason
        #expect(Reason.openingFailure(status: 401, closeCode: .invalid, error: nil) == .receiverUnauthorized)
        #expect(Reason.openingFailure(status: 409, closeCode: .invalid, error: nil) == .receiverBusy)
        #expect(Reason.openingFailure(status: nil, closeCode: .invalid, error: nil) == .receiverUnreachable)
    }

    private var builtIn: LiveMicInputIdentity.Port {
        .init(uid: "fixture", kind: AVAudioSession.Port.builtInMic.rawValue, dataSourceID: nil)
    }

    @Test func emptyActivationCanResolveToOneBuiltInMicAtTheInputNode() throws {
        let selected = try LiveMicAudioPolicy.startupInput(activated: [], atNode: [builtIn])
        #expect(selected.ports == [builtIn])
        #expect(LiveMicAudioPolicy.configurationStopReason(
            captured: selected, ports: [], captureStarted: false, engineRunning: false) == nil)
        #expect(LiveMicAudioPolicy.configurationStopReason(
            captured: selected, ports: [], captureStarted: false, engineRunning: true) == .audioRouteUnverified(.preparing))
        #expect(LiveMicAudioPolicy.configurationStopReason(
            captured: selected, ports: [], captureStarted: true, engineRunning: true) == .audioRouteUnverified(.running))
        #expect(LiveMicAudioPolicy.configurationStopReason(
            captured: selected, ports: [builtIn, builtIn], captureStarted: false, engineRunning: false)
            == .audioRouteUnverified(.preparing))
        #expect(LiveMicAudioPolicy.configurationStopReason(
            captured: selected, ports: [external], captureStarted: false, engineRunning: false) == .audioRouteChanged)
    }

    private var external: LiveMicInputIdentity.Port {
        .init(uid: "other", kind: "external", dataSourceID: nil)
    }

    @Test func startupCannotGuessOrReplaceAnInput() throws {
        typealias Reason = LiveMicLifecycle.StopReason
        #expect(throws: Reason.audioRouteUnverified(.noInput)) {
            try LiveMicAudioPolicy.startupInput(activated: [], atNode: [])
        }
        for ports in [[external], [builtIn, external], [builtIn, builtIn],
                      [.init(uid: "", kind: builtIn.kind, dataSourceID: nil)]] {
            #expect(throws: Reason.audioRouteUnverified(.activation)) {
                try LiveMicAudioPolicy.startupInput(activated: [], atNode: ports)
            }
        }
        #expect(throws: Reason.audioRouteUnverified(.activation)) {
            try LiveMicAudioPolicy.startupInput(activated: [builtIn, builtIn], atNode: [builtIn])
        }
        #expect(throws: Reason.audioRouteChanged) {
            try LiveMicAudioPolicy.startupInput(activated: [external], atNode: [builtIn])
        }
        let stable = try LiveMicAudioPolicy.startupInput(activated: [external], atNode: [external])
        #expect(stable.ports == [external])
    }

    @Test func engineChecksRequireTheOriginalInput() throws {
        let selected = try #require(LiveMicInputIdentity(ports: [builtIn]))
        for check in [LiveMicLifecycle.InputCheck.prepared, .started] {
            #expect(LiveMicAudioPolicy.inputStopReason(captured: selected, after: selected, check: check) == nil)
            #expect(LiveMicAudioPolicy.inputStopReason(captured: selected, after: nil, check: check)
                    == .audioRouteUnverified(check))
            #expect(LiveMicAudioPolicy.inputStopReason(captured: selected, after: input(), check: check)
                    == .audioRouteChanged)
        }
    }

    @Test func startupFailureStaysOffAndPreservesTheFirstNotice() throws {
        var mic = LiveMicLifecycle()
        let attempt = mic.begin()
        let current = try #require(attempt)
        let failure = LiveMicLifecycle.StopReason.audioRouteUnverified(.prepared)
        let stopped = mic.end(.off, reason: failure, attempt: current)
        let accepted = mic.markLive(current)
        #expect(!accepted)
        let replaced = mic.end(.failed("later"), reason: .audioUnavailable, attempt: current)
        #expect(stopped && !replaced)
        #expect(mic.state == .off)
        #expect(mic.lastStopReason == failure)
        #expect(mic.lastStopReason?.notice?.contains("before the engine started") == true)
    }

    @Test func preparationFailureExplainsWhenVerificationFailed() throws {
        let selected = try #require(input())
        let reason = try #require(LiveMicAudioPolicy.configurationStopReason(
            captured: selected, ports: [], captureStarted: false, engineRunning: false))
        #expect(reason.notice?.contains("preparing") == true)
        #expect(reason.notice?.contains("synthetic-input") == false)
    }

    @Test func missingHistoryCannotBeWaivedByAnAudioEvent() throws {
        let selected = try #require(LiveMicInputIdentity(ports: [builtIn]))
        let events: [AVAudioSession.RouteChangeReason?] = [
            nil, .unknown, .categoryChange, .routeConfigurationChange, .newDeviceAvailable,
            .oldDeviceUnavailable, .override, .wakeFromSleep, .noSuitableRouteForCategory
        ]
        for event in events {
            for (ports, issue) in [
                (nil, LiveMicLifecycle.PreviousInputIssue.unavailable),
                ([], .empty), ([builtIn, builtIn], .ambiguous),
                ([.init(uid: "", kind: builtIn.kind, dataSourceID: nil)], .ambiguous),
                ([.init(uid: "fixture", kind: "", dataSourceID: nil)], .ambiguous)
            ] as [([LiveMicInputIdentity.Port]?, LiveMicLifecycle.PreviousInputIssue)] {
                let reason = try #require(LiveMicAudioPolicy.routeStopReason(
                    captured: selected, before: ports, after: selected, event: event))
                #expect(reason == .audioRouteUnverified(.previous(issue, event)))
                #expect(reason.notice?.contains("fixture") == false)
                #expect(reason.notice?.contains("disconnected") == false)
            }
        }
    }

    @Test func routeReasonIsDiagnosticOnly() throws {
        let selected = try #require(LiveMicInputIdentity(ports: [builtIn]))
        let other = try #require(LiveMicInputIdentity(ports: [external]))
        let category = try #require(LiveMicAudioPolicy.routeStopReason(
            captured: selected, before: [], after: selected, event: .categoryChange))
        let configuration = try #require(LiveMicAudioPolicy.routeStopReason(
            captured: selected, before: [], after: selected, event: .routeConfigurationChange))
        #expect(category.notice != configuration.notice)
        #expect(category.notice?.contains("category") == true)
        #expect(configuration.notice?.contains("configuration") == true)
        #expect(LiveMicAudioPolicy.routeStopReason(
            captured: selected, before: [external], after: selected, event: .categoryChange) == .audioRouteChanged)
        #expect(LiveMicAudioPolicy.routeStopReason(
            captured: selected, before: nil, after: other, event: .categoryChange) == .audioRouteChanged)
        #expect(LiveMicAudioPolicy.routeStopReason(
            captured: selected, before: nil, after: nil, event: .categoryChange) == .audioRouteUnverified(.current))
        #expect(LiveMicAudioPolicy.routeStopReason(
            captured: selected, before: [builtIn], after: selected, event: .routeConfigurationChange) == nil)
    }

    @Test func missingPreviousInputAfterLiveStaysOffUntilExplicitStart() throws {
        let selected = try #require(LiveMicInputIdentity(ports: [builtIn]))
        var mic = LiveMicLifecycle()
        let start = mic.begin()
        let attempt = try #require(start)
        mic.markLive(attempt)
        #expect(mic.state == .live)
        let reason = try #require(LiveMicAudioPolicy.routeStopReason(
            captured: selected, before: [], after: selected, event: .categoryChange))
        let stopped = mic.end(.off, reason: reason, attempt: attempt)
        let interrupted = mic.end(.off, reason: .audioInterruption, attempt: attempt)
        let rearmed = mic.markLive(attempt)
        #expect(stopped && !interrupted && !rearmed)
        #expect(mic.state == .off)
        #expect(mic.lastStopReason == reason)
        let next = mic.begin()
        let nextAttempt = try #require(next)
        let stale = mic.end(.off, reason: reason, attempt: attempt)
        #expect(!stale)
        #expect(mic.isCurrent(nextAttempt))
        #expect(mic.lastStopReason == nil)
    }

    @Test func missingRouteHistoryIsDistinctFromMissingCurrentInput() throws {
        let selected = input()
        let history = try #require(LiveMicAudioPolicy.routeStopReason(captured: selected, before: nil, after: selected))
        let current = try #require(LiveMicAudioPolicy.routeStopReason(captured: selected, before: selected?.ports, after: nil))
        #expect(history.notice != current.notice)
        #expect(history.notice?.contains("previous") == true)
        #expect(current.notice?.contains("current") == true)
    }

    private func input(_ uid: String = "synthetic-input", dataSource: Int? = 1) -> LiveMicInputIdentity? {
        LiveMicInputIdentity(ports: [.init(uid: uid, kind: "synthetic-mic", dataSourceID: dataSource)])
    }

    @Test func sameInputRouteNotificationDoesNotStopCapture() {
        let selected = input()
        #expect(selected != nil)
        #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: selected?.ports, after: selected) == nil)
    }

    @Test func actualInputOrDataSourceChangeStopsCapture() {
        let selected = input()
        #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: selected?.ports, after: input("other-input")) == .audioRouteChanged)
        #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: selected?.ports, after: input(dataSource: 2)) == .audioRouteChanged)
        // A route that changed away and back is still an observed input change.
        #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: input("other-input")?.ports, after: selected) == .audioRouteChanged)
    }

    @Test func missingOrUnknownInputIdentityStopsClosed() {
        let selected = input()
        #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: selected?.ports, after: nil) == .audioRouteUnverified(.current))
        #expect(LiveMicAudioPolicy.routeStopReason(captured: selected, before: nil, after: selected) == .audioRouteUnverified(.previous(.unavailable, nil)))
        #expect(LiveMicAudioPolicy.routeStopReason(captured: nil, before: selected?.ports, after: selected) == .audioRouteUnverified(.activation))
        #expect(input("") == nil)
        #expect(LiveMicInputIdentity(ports: []) == nil)
    }

    @Test func portOrderIsNotAnInputChange() throws {
        let a = LiveMicInputIdentity.Port(uid: "a", kind: "synthetic-mic", dataSourceID: nil)
        let b = LiveMicInputIdentity.Port(uid: "b", kind: "synthetic-mic", dataSourceID: nil)
        let before = try #require(LiveMicInputIdentity(ports: [a, b]))
        let after = try #require(LiveMicInputIdentity(ports: [b, a]))
        #expect(LiveMicAudioPolicy.routeStopReason(captured: before, before: before.ports, after: after) == nil)
        #expect(LiveMicInputIdentity(ports: [a, a]) == nil)
    }

    @Test func sameInputConfigurationNotificationNeedsNoStopWhileEngineRuns() throws {
        let selected = try #require(input())
        #expect(LiveMicAudioPolicy.configurationStopReason(captured: selected, ports: selected.ports, captureStarted: false, engineRunning: false) == nil)
        #expect(LiveMicAudioPolicy.configurationStopReason(captured: selected, ports: selected.ports, captureStarted: true, engineRunning: true) == nil)
        #expect(LiveMicAudioPolicy.configurationStopReason(captured: selected, ports: selected.ports, captureStarted: true, engineRunning: false) == .audioConfigurationChanged)
        #expect(LiveMicAudioPolicy.configurationStopReason(captured: selected, ports: [external], captureStarted: true, engineRunning: true) == .audioRouteChanged)
        #expect(LiveMicAudioPolicy.configurationStopReason(captured: selected, ports: [], captureStarted: false, engineRunning: false) == .audioRouteUnverified(.preparing))
    }

    @Test func interruptionBeganStopsEndedDoesNothingAndUnknownStaysUnknown() {
        #expect(LiveMicAudioPolicy.interruptionStopReason(type: AVAudioSession.InterruptionType.began.rawValue) == .audioInterruption)
        #expect(LiveMicAudioPolicy.interruptionStopReason(type: AVAudioSession.InterruptionType.ended.rawValue) == nil)
        #expect(LiveMicAudioPolicy.interruptionStopReason(type: nil) == .unknown)
        #expect(LiveMicAudioPolicy.interruptionStopReason(type: 999) == .unknown)
    }

    @Test func interruptionEndedCannotStopANewExplicitAttempt() throws {
        var mic = LiveMicLifecycle()
        let firstStart = mic.begin()
        let old = try #require(firstStart)
        let began = try #require(LiveMicAudioPolicy.interruptionStopReason(type: AVAudioSession.InterruptionType.began.rawValue))
        let stopped = mic.end(.off, reason: began, attempt: old)
        #expect(stopped)
        let nextStart = mic.begin()
        let current = try #require(nextStart)
        let becameLive = mic.markLive(current)
        #expect(becameLive)
        if let reason = LiveMicAudioPolicy.interruptionStopReason(type: AVAudioSession.InterruptionType.ended.rawValue) {
            _ = mic.end(.off, reason: reason, attempt: current)
        }
        #expect(mic.state == .live)
        #expect(mic.isCurrent(current))
        #expect(mic.lastStopReason == nil)
    }

    @Test func lateInputChangeAfterStopCannotRearmOrStopANewAttempt() throws {
        var mic = LiveMicLifecycle()
        let firstStart = mic.begin()
        let old = try #require(firstStart)
        let stopped = mic.end(.off, reason: .explicitStop, attempt: old)
        #expect(stopped)
        let reason = try #require(LiveMicAudioPolicy.routeStopReason(captured: input(), before: input()?.ports, after: input("other")))
        let ignoredWhileOff = !mic.end(.off, reason: reason, attempt: old)
        #expect(ignoredWhileOff)
        #expect(mic.state == .off)
        #expect(mic.lastStopReason == .explicitStop)
        let nextStart = mic.begin()
        let current = try #require(nextStart)
        let becameLive = mic.markLive(current)
        #expect(becameLive)
        let ignoredWhileLive = !mic.end(.off, reason: reason, attempt: old)
        #expect(ignoredWhileLive)
        #expect(mic.state == .live)
        #expect(mic.isCurrent(current))
        #expect(mic.lastStopReason == nil)
    }
}

struct LiveMicRecoveryTests {
    private typealias Reason = LiveMicLifecycle.StopReason
    private let start = ContinuousClock.now

    @Test func aFirstStartThatFailsIsReportedNotRetried() {
        var recovery = LiveMicRecovery()
        #expect(recovery.delay(after: .receiverUnreachable, at: start) == nil)
    }

    @Test func aDroppedLinkReopensAndBacksOff() {
        var recovery = LiveMicRecovery()
        recovery.wentLive(at: start)
        #expect(recovery.delay(after: .remoteSocketClosed(code: 1008), at: start + .seconds(25)) == .milliseconds(300))
        #expect(recovery.delay(after: .receiverBusy, at: start + .seconds(26)) == .seconds(1))
        #expect(recovery.delay(after: .receiverUnreachable, at: start + .seconds(28)) == .seconds(2))
    }

    @Test func itGivesUpAfterAMinuteWithoutASettledLink() {
        var recovery = LiveMicRecovery()
        recovery.wentLive(at: start)
        #expect(recovery.delay(after: .networkError(code: -1005), at: start + .seconds(20)) != nil)
        // Briefly live, then dropped again: still the same failure.
        recovery.wentLive(at: start + .seconds(50))
        #expect(recovery.delay(after: .remoteSocketClosed(code: 1011), at: start + .seconds(52)) != nil)
        #expect(recovery.delay(after: .networkError(code: -1005), at: start + .seconds(81)) == nil)
    }

    @Test func aSettledLinkStartsAFreshMinute() {
        var recovery = LiveMicRecovery()
        recovery.wentLive(at: start)
        _ = recovery.delay(after: .networkError(code: -1005), at: start + .seconds(20))
        recovery.wentLive(at: start + .seconds(22))
        #expect(recovery.delay(after: .networkError(code: -1005), at: start + .seconds(600)) == .milliseconds(300))
    }

    @Test func whatTheUserTheMacOrIOSDecidedStaysStopped() {
        let final: [Reason] = [
            .explicitStop, .controlLost, .macLocked, .screenClosed, .sessionEnded, .appInactive, .appBackgrounded,
            .pairingRemoved, .dictationStarted, .eligibilityLost, .permissionDenied, .audioInterruption,
            .audioRouteChanged, .audioRouteUnverified(.running), .audioConfigurationChanged, .receiverUnauthorized, .receiverMessageUnexpected,
            .remoteSocketClosed(code: 1003), .unknown,
        ]
        for reason in final {
            var recovery = LiveMicRecovery()
            recovery.wentLive(at: start)
            #expect(recovery.delay(after: reason, at: start + .seconds(30)) == nil, "\(reason)")
        }
    }

    @Test func aReconnectKeepsTheSameMicrophone() throws {
        let port = { (uid: String) in LiveMicInputIdentity.Port(uid: uid, kind: "Synthetic", dataSourceID: nil) }
        let first = try #require(LiveMicInputIdentity(ports: [port("first")]))
        let other = try #require(LiveMicInputIdentity(ports: [port("other")]))
        #expect(LiveMicAudioPolicy.resumeStopReason(began: nil, now: first) == nil)
        #expect(LiveMicAudioPolicy.resumeStopReason(began: first, now: first) == nil)
        #expect(LiveMicAudioPolicy.resumeStopReason(began: first, now: other) == .audioRouteChanged)
    }

    @Test func resumingIgnoresTheOldAttemptAndStopStillWins() throws {
        var mic = LiveMicLifecycle()
        let began = mic.begin()
        let first = try #require(began)
        mic.markLive(first)
        let resumed = mic.resume(from: first)
        let second = try #require(resumed)
        #expect(mic.state == .connecting)
        #expect(!mic.isCurrent(first))
        let stopped = mic.end(.off, reason: .explicitStop)
        #expect(stopped)
        let revived = mic.markLive(second)
        #expect(!revived)
        let again = mic.resume(from: second)
        #expect(again == nil)
    }
}

@MainActor
struct LiveMicKnownLockTests {
    @Test func noKnownLockDoesNotBlockCapture() {
        let session = VNCSession.demo()
        #expect(!session.macLocked)
        #expect(!session.lockCardClosed)
        #expect(!session.liveMicBlockedByKnownLock)
    }

    @Test func lockingAndHidingTheLockCardBothBlockCapture() {
        let session = VNCSession.demo()
        #expect(session.requestControl())
        #expect(session.lockMac())
        #expect(session.macLocked)
        #expect(session.liveMicBlockedByKnownLock)
        session.closeLockCard()
        #expect(!session.macLocked)
        #expect(session.lockCardClosed)
        #expect(session.liveMicBlockedByKnownLock)
        session.showLockCard()
        #expect(session.liveMicBlockedByKnownLock)
    }
}

#if DEBUG
@MainActor
private final class SyntheticForwardingCapture {
    enum Mode { case twoBursts, missingFrames }
    let mode: Mode
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var secondBurstFinished = false
    private var task: Task<Void, Never>?
    private var feed: (@MainActor (Data) -> Void)?

    init(_ mode: Mode) { self.mode = mode }

    func start(_ feed: @escaping @MainActor (Data) -> Void) -> @MainActor () -> Void {
        starts += 1
        self.feed = feed
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let firstFrames = mode == .twoBursts ? 150 : 40
                for _ in 0..<firstFrames {
                    try Task.checkCancellation()
                    feed(Data(repeating: 1, count: 640))
                    try await Task.sleep(for: .milliseconds(20))
                }
                if mode == .missingFrames {
                    try await Task.sleep(for: .seconds(3))
                } else {
                    // This is generated silence, not a microphone mute implementation.
                    for _ in 0..<250 {
                        try Task.checkCancellation()
                        feed(Data(count: 640))
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                for _ in 0..<150 {
                    try Task.checkCancellation()
                    feed(Data(repeating: 2, count: 640))
                    try await Task.sleep(for: .milliseconds(20))
                }
                secondBurstFinished = true
                while !Task.isCancelled {
                    feed(Data(count: 640))
                    try await Task.sleep(for: .milliseconds(20))
                }
            } catch { }
        }
        return { [weak self] in
            self?.stops += 1
            self?.task?.cancel()
            self?.task = nil
        }
    }

    func lateFrame() { feed?(Data(repeating: 2, count: 640)) }
}

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DUO_MIC_FIXTURE_WS"] != nil,
                             "Requires the isolated receiver fixture runner"))
@MainActor
struct LiveMicForwardingEntryTests {
    private struct Stats: Codable {
        var connections: Int
        var opens: Int
        var stops: Int
        var burst1Frames: Int
        var silenceFrames: Int
        var burst2Frames: Int
        var unexpectedFrames: Int
        var active: Bool
        var pauseSeconds: Double?
        var lastCloseCode: Int?
        var testCase: String?
    }
    private enum FixtureError: Error { case timeout, invalidResponse }

    private func stats(reset: Bool = false) async throws -> Stats {
        let address = try #require(ProcessInfo.processInfo.environment["DUO_MIC_FIXTURE_HTTP"])
        let base = try #require(URL(string: address))
        #expect(base.host == "127.0.0.1")
        var request = URLRequest(url: base.appendingPathComponent(reset ? "reset" : "stats"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        if reset { request.httpMethod = "POST" }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw FixtureError.invalidResponse }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Stats.self, from: data)
    }

    private func microphone(_ source: SyntheticForwardingCapture) throws -> LiveMicrophone {
        let address = try #require(ProcessInfo.processInfo.environment["DUO_MIC_FIXTURE_WS"])
        let endpoint = try #require(URL(string: address))
        return try #require(LiveMicrophone(syntheticEndpointForTesting: endpoint, capture: source.start))
    }

    private func destination() throws -> LiveMicDestination {
        try #require(LiveMicDestination(address: "wss://mini.example-tailnet.ts.net:9451/v1/live-mic",
                                       token: "synthetic-test-only-ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
    }

    private func wait(_ seconds: Int = 10, until predicate: () async throws -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        while clock.now < deadline {
            if try await predicate() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw FixtureError.timeout
    }

    private func record(_ value: Stats, testCase: String) throws {
        var result = value
        result.testCase = testCase
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(result)
        print("SYNTHETIC_FORWARDING_RESULT " + (String(data: data, encoding: .utf8) ?? "{}"))
    }

    @Test func batchedTapBuffersReachReceiverAtAudioRate() async throws {
        _ = try await stats(reset: true)
        let address = try #require(ProcessInfo.processInfo.environment["DUO_MIC_FIXTURE_WS"])
        let endpoint = try #require(URL(string: address))
        var deliver: (@MainActor (Data) -> Void)?
        let mic = try #require(LiveMicrophone(syntheticEndpointForTesting: endpoint) { feed in
            deliver = feed
            return { deliver = nil }
        })
        defer { mic.stop() }
        mic.start(destination: try destination(), stillAllowed: { true }, mayCapture: { true })
        try await wait { deliver != nil }
        #expect(!mic.hasSentAudio)
        let start = ContinuousClock.now
        // 20 callbacks containing 100 ms of continuous, synthetic mono PCM each.
        for n in 1...20 {
            deliver?(Data(repeating: 1, count: 5 * LiveMicFramer.bytesPerFrame))
            try await Task.sleep(until: start + .milliseconds(100 * n), clock: .continuous)
        }
        try await Task.sleep(for: .milliseconds(60))
        let result = try await stats()
        try record(result, testCase: "batched_tap")
        #expect(result.active && result.connections == 1)
        #expect((97...100).contains(result.burst1Frames))
        #expect(mic.hasSentAudio)
        #expect(mic.state == .live)
        mic.stop()
        try await wait { try await !stats().active }
    }

    @Test func eligibilityLossDuringABatchDiscardsPendingAudio() async throws {
        _ = try await stats(reset: true)
        let address = try #require(ProcessInfo.processInfo.environment["DUO_MIC_FIXTURE_WS"])
        let endpoint = try #require(URL(string: address))
        let mic = try #require(LiveMicrophone(syntheticEndpointForTesting: endpoint) { feed in
            feed(Data(repeating: 1, count: 6 * LiveMicFramer.bytesPerFrame))
            return {}
        })
        defer { mic.stop() }
        // Revoke eligibility immediately after the first send while five frames are queued.
        mic.start(destination: try destination(), stillAllowed: { true }, mayCapture: { [weak mic] in
            mic?.hasSentAudio == false
        })
        try await wait { !mic.isOn }
        try await wait { try await !stats().active }
        #expect(mic.lastStopReason == .eligibilityLost)
        let stopped = try await stats()
        #expect(!mic.hasSentAudio)
        #expect(stopped.burst1Frames <= 1)
        #expect(stopped.connections == 1)
    }

    @Test func twoTaskSizedBurstsAndFiveSecondPauseUseOneStartAndOneConnection() async throws {
        _ = try await stats(reset: true)
        let source = SyntheticForwardingCapture(.twoBursts)
        let mic = try microphone(source)
        defer { mic.stop() }
        var eligibilityChecks = 0
        mic.start(destination: try destination(), stillAllowed: {
            eligibilityChecks += 1
            return true
        }, mayCapture: { true })
        try await wait(20) { source.secondBurstFinished }
        try await wait { try await stats().burst2Frames >= 140 }
        let flowing = try await stats()
        #expect(mic.state == .live)
        #expect(mic.lastStopReason == nil)
        #expect(eligibilityChecks == 2)
        #expect(source.starts == 1)
        #expect(flowing.connections == 1)
        #expect(flowing.opens == 1)
        #expect(flowing.active)
        #expect((140...150).contains(flowing.burst1Frames))
        #expect((140...150).contains(flowing.burst2Frames))
        #expect(flowing.silenceFrames >= 240)
        #expect((flowing.pauseSeconds ?? 0) >= 5)
        #expect(flowing.unexpectedFrames == 0)
        try record(flowing, testCase: "two_bursts_one_connection")
        mic.stop()
        mic.stop()
        try await wait { try await !stats().active }
        let stopped = try await stats()
        source.lateFrame()
        try await Task.sleep(for: .milliseconds(250))
        let late = try await stats()
        #expect(mic.state == .off)
        #expect(mic.lastStopReason == .explicitStop)
        #expect(mic.stopNotice == nil)
        #expect(source.stops == 1)
        #expect(late.connections == 1)
        #expect(late.burst2Frames == stopped.burst2Frames)
        #expect(!late.active)
    }

    @Test func fiveSecondPhoneMuteClosesAndExplicitUnmuteStartsOnlyOneNewTransport() async throws {
        _ = try await stats(reset: true)
        let source = SyntheticForwardingCapture(.twoBursts)
        let mic = try microphone(source)
        defer { mic.stop() }
        let target = try destination()
        mic.start(destination: target, stillAllowed: { true }, mayCapture: { true })
        try await wait { try await stats().burst1Frames >= 10 }
        mic.mute()
        try await wait { try await !stats().active }
        let muted = try await stats()
        #expect(mic.state == .muted)
        #expect(source.stops == 1)
        source.lateFrame()
        try await Task.sleep(for: .seconds(5))
        let silent = try await stats()
        #expect(!silent.active)
        #expect(silent.connections == 1)
        #expect(silent.burst1Frames == muted.burst1Frames)
        #expect(silent.burst2Frames == 0)
        #expect(source.starts == 1)
        mic.start(destination: target, stillAllowed: { true }, mayCapture: { true })
        mic.start(destination: target, stillAllowed: { true }, mayCapture: { true })
        try await wait { try await stats().burst1Frames > muted.burst1Frames + 10 }
        #expect(mic.state == .live)
        #expect(source.starts == 2)
        #expect(try await stats().connections == 2)
        mic.stop()
        mic.stop()
        try await wait { try await !stats().active }
        source.lateFrame()
        try await Task.sleep(for: .milliseconds(250))
        #expect(mic.state == .off)
        #expect(source.stops == 2)
        #expect(try await stats().connections == 2)
        try record(try await stats(), testCase: "five_second_mute_explicit_unmute")
    }

    @Test func aPauseWithoutFramesReconnectsByItselfUntilStop() async throws {
        _ = try await stats(reset: true)
        let source = SyntheticForwardingCapture(.missingFrames)
        let mic = try microphone(source)
        defer { mic.stop() }
        mic.start(destination: try destination(), stillAllowed: { true }, mayCapture: { true })
        try await wait(20) { mic.isResuming }
        #expect(mic.isOn)
        #expect(mic.stopNotice == nil)
        #expect(source.stops == 1)
        try await wait { mic.state == .live && mic.hasSentAudio }
        let reopened = try await stats()
        #expect(reopened.connections == 2)
        #expect(reopened.lastCloseCode == 1008)
        #expect(source.starts == 2)
        try record(reopened, testCase: "missing_frames_reconnects")
        mic.stop()
        try await wait { try await !stats().active }
        try await Task.sleep(for: .seconds(1))
        #expect(mic.state == .off)
        #expect(source.starts == 2)
        #expect(try await stats().connections == 2)
    }

    @Test func captureEligibilityLossAfterReadyProducesVisibleReasonWithoutStartingCapture() async throws {
        _ = try await stats(reset: true)
        let source = SyntheticForwardingCapture(.twoBursts)
        let mic = try microphone(source)
        defer { mic.stop() }
        mic.start(destination: try destination(), stillAllowed: { true }, mayCapture: { false })
        try await wait { mic.state == .off && mic.lastStopReason == .eligibilityLost }
        try await wait { try await !stats().active }
        let rejected = try await stats()
        #expect(rejected.connections == 1)
        #expect(source.starts == 0)
        #expect(mic.stopNotice?.contains("no longer eligible") == true)
        try record(rejected, testCase: "capture_gate_after_ready")
        mic.dismissStopNotice()
        #expect(mic.stopNotice == nil)
        #expect(mic.lastStopReason == .eligibilityLost)
        #expect(!mic.isOn)
    }
}

@MainActor
struct LiveMicDiagnosticNoticeTests {
    @Test func reasonsAreNonContentAndUnknownRemainsVisible() {
        #expect(LiveMicLifecycle.StopReason.explicitStop.notice == nil)
        #expect(LiveMicLifecycle.StopReason.unknown.notice?.contains("unknown") == true)
        #expect(LiveMicLifecycle.StopReason.audioInterruption.notice != LiveMicLifecycle.StopReason.audioRouteChanged.notice)
        let timeout = LiveMicLifecycle.StopReason.remoteSocketClosed(code: 1008).notice
        #expect(timeout?.contains("Skydive") == false)
        #expect(timeout?.contains("timed out") == true)
        #expect(LiveMicLifecycle.StopReason.remoteSocketClosed(code: 1011).notice?.contains("audio output") == true)
        #expect(LiveMicLifecycle.StopReason.remoteSocketClosed(code: 1000).notice?.contains("timed out") == false)
    }

    @Test func syntheticEntryCannotTargetARemoteOrNonFixtureURL() {
        let source = SyntheticForwardingCapture(.twoBursts)
        for address in ["ws://example.com:1234/v1/live-mic", "ws://127.0.0.1:1234/other",
                        "wss://127.0.0.1:1234/v1/live-mic", "ws://127.0.0.1:1234/v1/live-mic?token=bad"] {
            let endpoint = URL(string: address)!
            #expect(LiveMicrophone(syntheticEndpointForTesting: endpoint, capture: source.start) == nil)
        }
        #expect(source.starts == 0)
    }
}
#endif

struct SkydiveShortcutTests {
    @Test func launcherOnlySendsControlSpace() {
        #expect(SkydiveShortcut.launcherModifiers == [.control])
        #expect(SkydiveShortcut.launcherKey == .space)
        #expect(SkydiveShortcut.launcherKey != .return)
    }
}


struct VoicePreparationTests {
    @Test func pendingDictationCannotCrossStopObserveOrVoicePreparation() throws {
        var flow = VoicePreparation()
        let old = flow.dictationTicket(intent: 0)
        #expect(flow.accepts(old, intent: 0))
        #expect(!flow.accepts(old, intent: 1))
        flow.cancel()
        #expect(!flow.accepts(old, intent: 0))
        let next = flow.dictationTicket(intent: 1)
        let started = flow.begin()
        let opening = try #require(started)
        #expect(!flow.accepts(next, intent: 1))
        #expect(!flow.accepts(flow.dictationTicket(intent: 1), intent: 1))
        flow.finish(opening, opened: true)
        #expect(!flow.accepts(next, intent: 1))
        flow.cancel()
        #expect(!flow.accepts(next, intent: 1))
        #expect(flow.accepts(flow.dictationTicket(intent: 2), intent: 2))
    }

    @Test func aDoubleTapAndRetryCannotToggleTheLauncherTwice() throws {
        var flow = VoicePreparation()
        let ticketValue = flow.begin()
        let ticket = try #require(ticketValue)
        let accepted1 = flow.begin() == nil
        #expect(accepted1)
        flow.finish(ticket, opened: true)
        #expect(flow.stage == .ready)
        let accepted2 = flow.begin() == nil
        #expect(accepted2)
        flow.cancel()
        flow.finish(ticket, opened: true)
        #expect(flow.stage == .idle)
    }

    @Test func stopRejectsStalePreparationAfterANewStart() throws {
        var flow = VoicePreparation()
        let oldValue = flow.begin()
        let old = try #require(oldValue)
        flow.cancel()
        let freshValue = flow.begin()
        let fresh = try #require(freshValue)
        flow.finish(old, opened: true)
        #expect(flow.stage == .opening)
        flow.finish(fresh, opened: true)
        #expect(flow.stage == .ready)
    }
}

@MainActor
struct PhoneMicMuteTests {
    @Test func openingVoiceRevokesDelayedDictateWithoutSendingAnotherShortcut() throws {
        let session = VNCSession.demo()
        let intent = session.liveMic.intentGeneration
        let ticket = session.voicePreparation.dictationTicket(intent: intent)
        session.enterVoiceDeck()
        #expect(!session.voicePreparation.accepts(ticket, intent: intent))
        let started = session.voicePreparation.begin()
        let opening = try #require(started)
        session.voicePreparation.finish(opening, opened: true)
        session.enterVoiceDeck()
        #expect(session.voicePreparation.stage == .ready)
        #expect(!session.liveMic.isOn)
        #expect(!session.dictation.isOn)
    }

    @Test func inactiveDuringReceiverLookupRevokesTheStartEvenWithAPendingPermissionCallback() {
        let session = VNCSession.demo()
        let intent = session.liveMic.intentGeneration
        session.voicePermissionGeneration = intent
        session.suspendVoiceInput()
        #expect(session.voicePermissionPending)
        session.voiceStartGeneration = intent
        session.suspendVoiceInput()
        #expect(!session.voicePermissionPending)
        #expect(!session.voiceStartPending)
        #expect(session.liveMic.intentGeneration != intent)
        #expect(!session.liveMic.isOn)
    }

    @Test func pendingLiveMicBlocksDictationBeforePermissionOrCapture() {
        let session = VNCSession.demo()
        session.voicePermissionGeneration = session.liveMic.intentGeneration
        session.toggleDictation()
        #expect(session.dictation.state == .off)
        #expect(session.toast?.text == "Stop Live Mic before using Dictate.")
        session.voicePermissionGeneration = nil
        session.voiceStartGeneration = session.liveMic.intentGeneration
        session.toggleDictation()
        #expect(session.dictation.state == .off)
    }

    @Test func stopInvalidatesPreflightEvenBeforeCaptureStarts() {
        let mic = LiveMicrophone()
        let intent = mic.intentGeneration
        mic.stop()
        #expect(mic.intentGeneration != intent)
        #expect(mic.state == .off)
        #expect(!mic.hasSession)
    }


    @Test func stopClearsOnlyTheCurrentPermissionAndStartIntent() {
        let session = VNCSession.demo()
        let old = session.liveMic.intentGeneration
        session.voiceStartGeneration = old
        session.voicePermissionGeneration = old
        #expect(session.voiceStartPending)
        #expect(session.voicePermissionPending)
        session.stopLiveMic()
        #expect(!session.voiceStartPending)
        #expect(!session.voicePermissionPending)
        session.voicePermissionGeneration = session.liveMic.intentGeneration
        #expect(session.voicePermissionPending)
        #expect(session.voicePermissionGeneration != old)
    }

    @Test func muteRejectsOldReadyAndStopClearsResumeIntent() throws {
        var mic = LiveMicLifecycle()
        let firstValue = mic.begin()
        let first = try #require(firstValue)
        let accepted3 = mic.markLive(first)
        #expect(accepted3)
        let accepted4 = mic.end(.muted, reason: .explicitStop)
        #expect(accepted4)
        #expect(mic.state == .muted)
        #expect(!mic.isOn)
        let accepted5 = !mic.markLive(first)
        #expect(accepted5)
        let unmuteValue = mic.begin()
        let unmute = try #require(unmuteValue)
        #expect(unmute != first)
        let accepted6 = mic.end(.off, reason: .explicitStop)
        #expect(accepted6)
        let accepted7 = !mic.markLive(unmute)
        #expect(accepted7)
        #expect(mic.state == .off)
    }
}
