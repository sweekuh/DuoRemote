import CoreGraphics
import Foundation

/// What a touch sequence means, before any coordinate maths. Locations are view points.
enum TouchIntent: Equatable {
    /// Move the pointer by a finger delta; `speed` (pt/s) drives acceleration. `direct` is a
    /// held drag in direct mode: fine when slow, but never faster than the finger.
    case pointerDelta(CGVector, speed: CGFloat, direct: Bool = false)
    /// The finger steering the pointer lifted. Undo its last `undoMoves` pointer moves: a finger
    /// rolls as it lifts, and that roll shouldn't move the pointer off what the user aimed at.
    case settle(undoMoves: Int)
    /// Click; `at` is the finger location in direct mode, nil = at the current pointer.
    case click(Button, at: CGPoint?)
    case buttonDown(at: CGPoint?)
    case buttonUp
    /// Direct touch: a held finger aims. The pointer goes under it and the loupe shows; lifting clicks.
    case aimBegan(at: CGPoint)
    /// Two-finger scroll: centroid delta.
    case scroll(CGVector)
    case scrollEnded(velocity: CGVector)
    case zoom(factor: CGFloat, anchor: CGPoint)
    case pan(CGVector)
    case panEnded(velocity: CGVector)
    case grabbed   // hold recognised → haptic
    /// Three fingers swept across the deck's trackpad (only with `swipes`).
    case swipe(SwipeDirection)
    /// Three-finger tap: bring back the controls full screen hides.
    case showControls

    enum Button: Equatable { case left, right }
}

enum SwipeDirection: Equatable { case left, right, up, down }

/// Turns raw touches into intents. Pure state machine: feed it the full set of active touches
/// after every UIKit touch callback (`update`) and once per display frame (`tick`, for the hold
/// timer). Time is injected so tests can drive it.
struct TouchInterpreter {
    struct Thresholds {
        var slop: CGFloat = 8              // pt a finger may wander and still be a tap/hold
        var holdDuration: TimeInterval = 0.30   // lifting before this is a tap
        /// Trackpad: a finger resting this long is held (moving next drags). Longer than a direct
        /// hold, so a pause while aiming doesn't become a drag.
        var grabDuration: TimeInterval = 0.45
        /// Trackpad: after a hold, this much movement presses the button and starts a drag.
        var pressSlop: CGFloat = 3
        /// Trackpad: a still finger lifted within this long of touching is a slow, deliberate click;
        /// held longer it was resting, and lifting sends nothing.
        var restDuration: TimeInterval = 1.0
        /// Direct: an aiming finger held still this long presses the button (drag, long press).
        var dragHoldDuration: TimeInterval = 0.8
        var threeFingerTapMaxDuration: TimeInterval = 0.35
        var swipeDistance: CGFloat = 36
        var twoFingerTapMaxDuration: TimeInterval = 0.30
        var pinchCommitLogRatio: CGFloat = 0.10
        var scrollCommitDistance: CGFloat = 10
    }

    var mode: InputMode = .trackpad
    var thresholds = Thresholds()
    /// Three fingers swipe between desktops instead of looking around, which has no use when the
    /// whole Mac is in view.
    var swipes = false

    private enum State {
        case idle
        case oneDown(id: Int, start: CGPoint, last: CGPoint, t0: TimeInterval)
        case oneMoving(id: Int, last: CGPoint)
        /// Trackpad: held still. Nothing is pressed until the finger moves.
        case grabbed(id: Int, at: CGPoint, t0: TimeInterval)
        /// Trackpad: a slow press that crept as the finger flattened. Lifted soon and close by, it's
        /// still a click where it was pressed; further or longer, an ordinary fine move.
        case creeping(id: Int, start: CGPoint, last: CGPoint, t0: TimeInterval, moves: Int)
        /// Direct: held; the finger steers the pointer finely and lifting clicks.
        case aiming(id: Int, last: CGPoint, still: CGPoint, stillSince: TimeInterval)
        /// Direct: the second hold pressed the button. Tremor within `pressSlop` doesn't drag.
        case pressed(id: Int, at: CGPoint)
        /// The button is down: dragging.
        case holding(id: Int, last: CGPoint)
        case twoDown(ids: Set<Int>, c0: CGPoint, span0: CGFloat, t0: TimeInterval)
        case pinching(ids: Set<Int>, lastC: CGPoint, lastSpan: CGFloat)
        case scrolling(ids: Set<Int>, lastC: CGPoint)
        /// `tapFrom` is where and when it began, until it has moved too far to be a tap.
        case swiping(ids: Set<Int>, from: CGPoint, t0: TimeInterval)
        case threePan(ids: Set<Int>, lastC: CGPoint, tapFrom: (c: CGPoint, t: TimeInterval)?)
        case finishing    // ignore everything until all fingers lift
    }

    private var state: State = .idle
    private var velocity = VelocityTracker()
    private var drift = LiftOffFilter()

    var isIdle: Bool { if case .idle = state { true } else { false } }

    mutating func update(touches: [Int: CGPoint], time t: TimeInterval) -> [TouchIntent] {
        let n = touches.count
        var out: [TouchIntent] = []

        switch state {
        case .idle:
            begin(touches, t)

        case let .oneDown(id, start, _, t0):
            if n == 0 {
                // Any lift before the hold fires is a tap, however slow.
                out.append(.click(.left, at: mode == .direct ? start : nil))
                state = .idle
            } else if n == 1, let p = touches[id] {
                if p.distance(to: start) > thresholds.slop {
                    state = .oneMoving(id: id, last: p)
                    velocity.reset(p, t)
                    out += oneFingerMove(from: start, to: p, t: t)
                    drift.add(p, t, moved: mode == .trackpad)
                } else {
                    state = .oneDown(id: id, start: start, last: p, t0: t0)
                    drift.add(p, t, moved: false)
                }
            } else {
                begin(touches, t)   // a second (or third) finger joined before we committed
            }

        case let .oneMoving(id, last):
            if n == 1, let p = touches[id] {
                velocity.add(p, t)
                out += oneFingerMove(from: last, to: p, t: t)
                drift.add(p, t, moved: mode == .trackpad)
                state = .oneMoving(id: id, last: p)
            } else {
                if mode == .direct {
                    out.append(.panEnded(velocity: n == 0 ? velocity.velocity : .zero))
                } else {
                    out.append(.settle(undoMoves: touches[id] == nil ? drift.movesToUndo(liftTime: t) : 0))
                }
                state = n == 0 ? .idle : .finishing
            }

        case let .grabbed(id, at, t0):
            if n == 1, let p = touches[id] {
                // While it could still be a slow click, a finger flattening on the glass rolls a
                // few points: only a clear move drags. Once it has rested, the lightest move does.
                let dragAfter = t - t0 < thresholds.restDuration ? thresholds.slop : thresholds.pressSlop
                if p.distance(to: at) > dragAfter {
                    // Press where the pointer is, then drag from there.
                    velocity.reset(p, t)
                    out.append(.buttonDown(at: nil))
                    out.append(.pointerDelta(CGVector(dx: p.x - at.x, dy: p.y - at.y), speed: 0))
                    drift.add(p, t, moved: true)
                    state = .holding(id: id, last: p)
                }
            } else {
                // A slow press lifted is a click. A finger that rested, or one joined by a second
                // to pinch, sends nothing: nothing was pressed.
                if touches[id] == nil, t - t0 < thresholds.restDuration { out.append(.click(.left, at: nil)) }
                state = n == 0 ? .idle : .finishing
            }

        case let .creeping(id, start, last, t0, moves):
            if n == 1, let p = touches[id] {
                velocity.add(p, t)
                out.append(.pointerDelta(CGVector(dx: p.x - last.x, dy: p.y - last.y), speed: velocity.speed))
                drift.add(p, t, moved: true)
                state = p.distance(to: start) > thresholds.slop
                    ? .oneMoving(id: id, last: p)
                    : .creeping(id: id, start: start, last: p, t0: t0, moves: moves + 1)
            } else if touches[id] == nil, t - t0 < thresholds.restDuration {
                out.append(.settle(undoMoves: moves))
                out.append(.click(.left, at: nil))
                state = n == 0 ? .idle : .finishing
            } else {
                out.append(.settle(undoMoves: touches[id] == nil ? drift.movesToUndo(liftTime: t) : 0))
                state = n == 0 ? .idle : .finishing
            }

        case let .aiming(id, last, still, stillSince):
            if n == 1, let p = touches[id] {
                velocity.add(p, t)
                out.append(.pointerDelta(CGVector(dx: p.x - last.x, dy: p.y - last.y), speed: velocity.speed, direct: true))
                drift.add(p, t, moved: true)
                let moved = p.distance(to: still) > thresholds.pressSlop
                state = .aiming(id: id, last: p, still: moved ? p : still, stillSince: moved ? t : stillSince)
            } else if touches[id] == nil {
                // Lifted: click where it was aiming, not where the finger rolled to.
                out.append(.settle(undoMoves: drift.movesToUndo(liftTime: t)))
                out.append(.click(.left, at: nil))
                state = n == 0 ? .idle : .finishing
            } else {
                // A second finger (to pinch for a closer look): never a click.
                out.append(.settle(undoMoves: 0))
                state = .finishing
            }

        case let .pressed(id, at):
            if n == 1, let p = touches[id] {
                if p.distance(to: at) > thresholds.pressSlop {
                    velocity.reset(p, t)
                    out.append(.pointerDelta(CGVector(dx: p.x - at.x, dy: p.y - at.y), speed: 0, direct: mode == .direct))
                    drift.add(p, t, moved: true)
                    state = .holding(id: id, last: p)
                }
            } else {
                out.append(.settle(undoMoves: 0))
                out.append(.buttonUp)
                state = n == 0 ? .idle : .finishing
            }

        case let .holding(id, last):
            if n == 1, let p = touches[id] {
                velocity.add(p, t)
                out.append(.pointerDelta(CGVector(dx: p.x - last.x, dy: p.y - last.y), speed: velocity.speed,
                                         direct: mode == .direct))
                drift.add(p, t, moved: true)
                state = .holding(id: id, last: p)
            } else {
                // Release where the finger was aiming, not where it rolled to as it lifted.
                out.append(.settle(undoMoves: touches[id] == nil ? drift.movesToUndo(liftTime: t) : 0))
                out.append(.buttonUp)
                state = n == 0 ? .idle : .finishing
            }

        case let .twoDown(ids, c0, span0, t0):
            if n == 2, Set(touches.keys) == ids {
                let c = centroid(touches), s = span(touches)
                if span0 > 0, abs(log(s / span0)) > thresholds.pinchCommitLogRatio {
                    out.append(.zoom(factor: s / span0, anchor: c))
                    out.append(.pan(CGVector(dx: c.x - c0.x, dy: c.y - c0.y)))
                    state = .pinching(ids: ids, lastC: c, lastSpan: s)
                } else if c.distance(to: c0) > thresholds.scrollCommitDistance {
                    velocity.reset(c, t)
                    out.append(.scroll(CGVector(dx: c.x - c0.x, dy: c.y - c0.y)))
                    state = .scrolling(ids: ids, lastC: c)
                }
            } else if n < 2 {
                if t - t0 <= thresholds.twoFingerTapMaxDuration {
                    out.append(.click(.right, at: mode == .direct ? c0 : nil))
                }
                state = n == 0 ? .idle : .finishing
            } else if n >= 3 {
                begin(touches, t)
            } else {
                begin(touches, t)   // same count, different fingers: rebase
            }

        case let .pinching(ids, lastC, lastSpan):
            if n == 2, Set(touches.keys) == ids {
                let c = centroid(touches), s = span(touches)
                if lastSpan > 0 { out.append(.zoom(factor: s / lastSpan, anchor: c)) }
                out.append(.pan(CGVector(dx: c.x - lastC.x, dy: c.y - lastC.y)))
                state = .pinching(ids: ids, lastC: c, lastSpan: s)
            } else {
                state = n == 0 ? .idle : .finishing
            }

        case let .scrolling(ids, lastC):
            if n == 2, Set(touches.keys) == ids {
                let c = centroid(touches)
                velocity.add(c, t)
                out.append(.scroll(CGVector(dx: c.x - lastC.x, dy: c.y - lastC.y)))
                state = .scrolling(ids: ids, lastC: c)
            } else {
                out.append(.scrollEnded(velocity: n == 0 || n == 1 ? velocity.velocity : .zero))
                state = n == 0 ? .idle : .finishing
            }

        case let .swiping(ids, from, t0):
            if n >= 3 {
                let c = centroid(touches)
                let d = CGVector(dx: c.x - from.x, dy: c.y - from.y)
                if Set(touches.keys) != ids {
                    state = .swiping(ids: Set(touches.keys), from: c, t0: t0)
                } else if max(abs(d.dx), abs(d.dy)) > thresholds.swipeDistance {
                    // One swipe, one step, however far the fingers go on.
                    out.append(.swipe(abs(d.dx) > abs(d.dy) ? (d.dx < 0 ? .left : .right) : (d.dy < 0 ? .up : .down)))
                    state = .finishing
                }
            } else {
                if t - t0 <= thresholds.threeFingerTapMaxDuration { out.append(.showControls) }
                state = n == 0 ? .idle : .finishing
            }

        case let .threePan(ids, lastC, tapFrom):
            if n >= 3 {
                let c = centroid(touches)
                var tapFrom = tapFrom
                if Set(touches.keys) == ids {
                    velocity.add(c, t)
                    out.append(.pan(CGVector(dx: c.x - lastC.x, dy: c.y - lastC.y)))
                    if let from = tapFrom, c.distance(to: from.c) > thresholds.slop { tapFrom = nil }
                } else {
                    velocity.reset(c, t)
                    tapFrom = nil
                }
                state = .threePan(ids: Set(touches.keys), lastC: c, tapFrom: tapFrom)
            } else if let tapFrom, t - tapFrom.t <= thresholds.threeFingerTapMaxDuration {
                out.append(.showControls)
                state = n == 0 ? .idle : .finishing
            } else {
                out.append(.panEnded(velocity: velocity.velocity))
                state = n == 0 ? .idle : .finishing
            }

        case .finishing:
            if n == 0 { state = .idle }
        }
        return out
    }

    /// Call once per frame: fires the hold timers. A hold never presses the mouse button by
    /// itself, so a resting thumb can't click: on the trackpad, moving after the hold presses
    /// (a drag); in direct touch the hold aims, and only a second, longer hold presses.
    mutating func tick(time t: TimeInterval) -> [TouchIntent] {
        switch state {
        case let .oneDown(id, _, last, t0) where mode == .direct && t - t0 >= thresholds.holdDuration:
            velocity.reset(last, t)
            state = .aiming(id: id, last: last, still: last, stillSince: t)
            // Under the finger as it is now: the steering that follows starts from here.
            return [.grabbed, .aimBegan(at: last)]
        case let .oneDown(id, start, last, t0) where mode == .trackpad && t - t0 >= thresholds.grabDuration:
            velocity.reset(last, t)
            if last.distance(to: start) > thresholds.pressSlop {
                // Creeping, not resting: the finest kind of pointer move, never a drag.
                state = .creeping(id: id, start: start, last: last, t0: t0, moves: 1)
                drift.add(last, t, moved: true)
                return [.pointerDelta(CGVector(dx: last.x - start.x, dy: last.y - start.y), speed: 0)]
            }
            state = .grabbed(id: id, at: last, t0: t0)
            return [.grabbed]
        case let .aiming(id, last, _, stillSince) where t - stillSince >= thresholds.dragHoldDuration:
            state = .pressed(id: id, at: last)
            return [.grabbed, .buttonDown(at: nil)]
        default:
            return []
        }
    }

    /// Touches were cancelled by the system: release anything held, and end any aiming.
    mutating func cancel() -> [TouchIntent] {
        defer { state = .idle }
        switch state {
        case .holding, .pressed: return [.settle(undoMoves: 0), .buttonUp]
        case .oneMoving, .aiming, .grabbed, .creeping: return [.settle(undoMoves: 0)]
        default: return []
        }
    }

    // MARK: Helpers

    private mutating func begin(_ touches: [Int: CGPoint], _ t: TimeInterval) {
        switch touches.count {
        case 0: state = .idle
        case 1:
            let (id, p) = touches.first!
            state = .oneDown(id: id, start: p, last: p, t0: t)
            drift.reset(p, t)
        case 2:
            state = .twoDown(ids: Set(touches.keys), c0: centroid(touches), span0: span(touches), t0: t)
        default:
            let c = centroid(touches)
            velocity.reset(c, t)
            state = swipes ? .swiping(ids: Set(touches.keys), from: c, t0: t)
                : .threePan(ids: Set(touches.keys), lastC: c, tapFrom: touches.count == 3 ? (c, t) : nil)
        }
    }

    private func oneFingerMove(from a: CGPoint, to b: CGPoint, t: TimeInterval) -> [TouchIntent] {
        let d = CGVector(dx: b.x - a.x, dy: b.y - a.y)
        return mode == .direct ? [.pan(d)] : [.pointerDelta(d, speed: velocity.speed)]
    }

    private func centroid(_ touches: [Int: CGPoint]) -> CGPoint {
        let ps = touches.values
        let n = CGFloat(max(ps.count, 1))
        return CGPoint(x: ps.reduce(0) { $0 + $1.x } / n, y: ps.reduce(0) { $0 + $1.y } / n)
    }

    /// Distance between the two touches (pinch span). Uses the first two by id.
    private func span(_ touches: [Int: CGPoint]) -> CGFloat {
        let ps = touches.sorted { $0.key < $1.key }.map(\.value)
        guard ps.count >= 2 else { return 0 }
        return ps[0].distance(to: ps[1])
    }
}

/// Velocity over the last ~80 ms of samples.
struct VelocityTracker {
    private var samples: [(p: CGPoint, t: TimeInterval)] = []

    mutating func reset(_ p: CGPoint, _ t: TimeInterval) { samples = [(p, t)] }

    mutating func add(_ p: CGPoint, _ t: TimeInterval) {
        samples.append((p, t))
        while samples.count > 2, t - samples[0].t > 0.08 { samples.removeFirst() }
    }

    var velocity: CGVector {
        guard let first = samples.first, let last = samples.last, last.t - first.t > 0.001 else { return .zero }
        let dt = CGFloat(last.t - first.t)
        return CGVector(dx: (last.p.x - first.p.x) / dt, dy: (last.p.y - first.p.y) / dt)
    }

    var speed: CGFloat { let v = velocity; return (v.dx * v.dx + v.dy * v.dy).squareRoot() }
}

/// A finger rolls as it lifts, so the last touch samples slide a few points even when the user
/// had stopped on the target. Counts the pointer moves made in that last moment so they can be
/// undone, putting a release (or the next tap) back where the user aimed.
struct LiftOffFilter {
    /// The moment before the lift whose movement may be roll.
    var window: TimeInterval = 0.1
    /// More travel than this in that moment is a deliberate flick, not roll.
    var maxRoll: CGFloat = 16
    /// Just before that, the finger must have been slow (aiming): at most this far in `aimWindow`.
    var aimWindow: TimeInterval = 0.15
    var maxAimTravel: CGFloat = 10

    private struct Sample { var p: CGPoint; var t: TimeInterval; var moved: Bool }
    private var samples: [Sample] = []

    /// The finger touched down.
    mutating func reset(_ p: CGPoint, _ t: TimeInterval) { samples = [Sample(p: p, t: t, moved: false)] }

    /// A new finger position; `moved` = it moved the pointer (one pointer move per sample).
    mutating func add(_ p: CGPoint, _ t: TimeInterval, moved: Bool) {
        samples.append(Sample(p: p, t: t, moved: moved))
        // Keep the newest sample older than the furthest look-back, so "where was the finger
        // then" stays answerable while it rests (a still finger sends no samples).
        let horizon = t - window - aimWindow
        while samples.count > 2, samples[1].t <= horizon { samples.removeFirst() }
    }

    /// How many of the latest pointer moves were roll, for a lift at `t`.
    func movesToUndo(liftTime t: TimeInterval) -> Int {
        // A touch shorter than the window is a quick flick: nothing to tell apart.
        guard let first = samples.first, first.t <= t - window, let last = samples.last,
              let refIndex = samples.lastIndex(where: { $0.t <= t - window }) else { return 0 }
        let ref = samples[refIndex]
        let undo = samples[(refIndex + 1)...].filter(\.moved).count
        let roll = last.p.distance(to: ref.p)
        guard undo > 0, roll <= maxRoll else { return 0 }
        let before = samples.last { $0.t <= t - window - aimWindow } ?? first
        let approach = ref.p.distance(to: before.p)
        guard approach <= maxAimTravel else { return 0 }
        // A steady slow approach keeps its last moment. Roll is a burst faster than the approach,
        // or a turn back against it.
        let burst = roll / window >= 2 * approach / aimWindow
        let turnedBack = (last.p.x - ref.p.x) * (ref.p.x - before.p.x) + (last.p.y - ref.p.y) * (ref.p.y - before.p.y) < 0
        return burst || turnedBack ? undo : 0
    }
}

extension CGPoint {
    func distance(to o: CGPoint) -> CGFloat { ((x - o.x) * (x - o.x) + (y - o.y) * (y - o.y)).squareRoot() }
}
