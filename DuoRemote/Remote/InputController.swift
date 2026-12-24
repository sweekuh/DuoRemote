@preconcurrency import RoyalVNCKit
import CoreGraphics
import Foundation
import QuartzCore

/// Applies touch intents: viewport maths → pointer moves, clicks, scroll steps, zoom/pan, and
/// momentum for scroll + pan. Owned by the canvas view; acts on the session.
final class InputController {
    struct Tuning {
        /// Points of finger travel per wheel click at 1× and slow speeds (fast swipes send up to
        /// 5× more). macOS turns each VNC wheel click into only a small scroll, so this is low;
        /// the session's scroll speed (global default or this Mac's override) divides it.
        var baseScrollPointsPerStep: CGFloat = 4
        var invertScroll = UserDefaults.standard.bool(forKey: "invertScroll")
        var momentumTimeConstant: CGFloat = 0.35
        var momentumMinSpeed: CGFloat = 300    // pt/s to start momentum
        var momentumStopSpeed: CGFloat = 20
    }

    var tuning = Tuning()
    private unowned let session: VNCSession
    private var scrollRemainder = CGVector.zero
    private var lastScrollTime: CFTimeInterval = 0
    private var scrollMomentum: CGVector?
    private var panMomentum: CGVector?
    /// Where the pointer was before each recent finger move, newest last (for `.settle`).
    private var trail: [CGPoint] = []
    var onGrab: (() -> Void)?
    var onClick: (() -> Void)?

    init(session: VNCSession) { self.session = session }

    var isAnimating: Bool { scrollMomentum != nil || panMomentum != nil }

    func stopMomentum() {
        scrollMomentum = nil
        panMomentum = nil
        scrollRemainder = .zero
    }

    func handle(_ intents: [TouchIntent]) {
        for i in intents { handle(i) }
    }

    private func handle(_ intent: TouchIntent) {
        var intent = intent
        // Observing: drags look around the Mac's screen locally, and zoom works. A tap or press
        // that would reach the Mac is dropped, with the notice.
        if !session.canSendInput, let local = intent.whileObserving {
            guard let next = local else { return }
            // At the whole screen there's nowhere to look: say why the drag did nothing.
            if session.viewport.showsWholeContent { session.noteBlockedInput(); return }
            intent = next
        } else if intent.reachesMac, !session.canSendInput {
            session.noteBlockedInput()
            return
        }
        let vp = session.viewport
        let now = CACurrentMediaTime()
        switch intent {
        case let .pointerDelta(d, speed, direct):
            var g = Self.gain(speed: speed, precision: Self.precision(scale: vp.scale))
            if direct { g = min(g, 1) } else { g *= Self.trackingSpeed }
            g /= max(vp.scale, 0.0001)
            trail.append(session.pointer)
            if trail.count > 128 { trail.removeFirst(trail.count - 128) }
            session.movePointer(to: CGPoint(x: session.pointer.x + d.dx * g, y: session.pointer.y + d.dy * g))
            session.viewport.follow(session.pointer)
            session.aim.moved(speed: speed, at: now)
        case let .settle(k):
            session.aim.lifted(at: now)
            guard k > 0, !trail.isEmpty, session.canSendInput else { break }
            let back = min(k, trail.count)
            session.movePointer(to: trail[trail.count - back])
            trail.removeLast(back)
        case let .click(button, at):
            session.aim.stop()
            if let at { session.movePointer(to: vp.toContent(at)) }
            session.click(button == .left ? .left : .right)
            onClick?()
        case let .aimBegan(at):
            session.movePointer(to: vp.toContent(at))
            session.aim.hold(at: now)
        case let .buttonDown(at):
            // A direct-touch aim that turned into a drag keeps its loupe until the lift.
            if !session.aim.holding { session.aim.stop() }
            if let at { session.movePointer(to: vp.toContent(at)) }
            session.buttonDown(.left)
        case .buttonUp:
            session.aim.stop()
            session.buttonUp(.left)
        case .grabbed:
            onGrab?()
        case let .swipe(direction):
            session.aim.stop()
            session.swipe(direction)
            onClick?()
        case .showControls:
            session.showControls()
        case let .scroll(d):
            session.aim.stop()
            let dt = max(now - lastScrollTime, 1.0 / 120)
            lastScrollTime = now
            scroll(by: d, speed: dt > 0.1 ? 0 : d.length / CGFloat(dt))
        case let .scrollEnded(v):
            scrollRemainder = .zero
            if v.length > tuning.momentumMinSpeed { scrollMomentum = v }
        case let .zoom(factor, anchor):
            session.aim.stop()
            session.viewport.zoom(by: factor, anchor: anchor)
        case let .pan(d):
            session.aim.stop()
            session.viewport.pan(by: d)
        case let .panEnded(v):
            if v.length > tuning.momentumMinSpeed { panMomentum = v }
        }
    }

    /// A mouse wheel or trackpad scroll: the system already adds its own momentum.
    func scrollWheel(by d: CGVector, speed: CGFloat) {
        scroll(by: d, speed: speed)
    }

    /// Advances momentum by `dt` seconds.
    func tick(dt: CGFloat) {
        let decay = exp(-dt / tuning.momentumTimeConstant)
        if var v = scrollMomentum {
            scroll(by: CGVector(dx: v.dx * dt, dy: v.dy * dt), speed: v.length)
            v = CGVector(dx: v.dx * decay, dy: v.dy * decay)
            scrollMomentum = v.length < tuning.momentumStopSpeed ? nil : v
        }
        if var v = panMomentum {
            session.viewport.pan(by: CGVector(dx: v.dx * dt, dy: v.dy * dt))
            v = CGVector(dx: v.dx * decay, dy: v.dy * decay)
            panMomentum = v.length < tuning.momentumStopSpeed ? nil : v
        }
    }

    /// Natural scrolling: fingers up (dy < 0) → content moves up → wheel down.
    private func scroll(by d: CGVector, speed: CGFloat) {
        let sign: CGFloat = (tuning.invertScroll ? -1 : 1) * Self.scrollGain(speed: speed)
        scrollRemainder.dx += d.dx * sign
        scrollRemainder.dy += d.dy * sign
        let step = tuning.baseScrollPointsPerStep / CGFloat(max(session.effectiveScrollSpeed, 0.25))
        let ySteps = Int(scrollRemainder.dy / step)
        let xSteps = Int(scrollRemainder.dx / step)
        if ySteps != 0 {
            session.scroll(ySteps < 0 ? .down : .up, steps: UInt32(abs(ySteps)))
            scrollRemainder.dy -= CGFloat(ySteps) * step
        }
        if xSteps != 0 {
            session.scroll(xSteps < 0 ? .right : .left, steps: UInt32(abs(xSteps)))
            scrollRemainder.dx -= CGFloat(xSteps) * step
        }
    }

    /// Scroll acceleration: 1× for slow, precise drags, up to 5× for fast swipes (pt/s).
    static func scrollGain(speed: CGFloat) -> CGFloat {
        let t = min(max((speed - 250) / 1500, 0), 1)
        return 1 + 4 * (t * t * (3 - 2 * t))
    }

    /// The user's own pointer speed (Settings): 1 = as designed.
    static var trackingSpeed: CGFloat {
        trackingSpeed(saved: UserDefaults.standard.object(forKey: "trackingSpeed") as? Double)
    }

    static func trackingSpeed(saved: Double?) -> CGFloat { CGFloat(min(max(saved ?? 1, 0.5), 2)) }

    /// Pointer acceleration, in pointer points per finger point: slow, careful movement is finer
    /// than the finger (down to `precision`) so small controls can be hit; ordinary speed is 1:1;
    /// flicks go up to 2.5× to cross the screen. Speeds in finger pt/s.
    static func gain(speed: CGFloat, precision: CGFloat = 1) -> CGFloat {
        if speed < 250 {
            return precision + (1 - precision) * smoothstep((speed - 30) / 220)
        }
        return 1 + 1.5 * smoothstep((speed - 250) / 1000)
    }

    /// How fine slow movement gets on a screen drawn at `scale` points per Mac pixel: about 2.5
    /// Mac pixels per finger point, never coarser than the finger and never finer than a quarter.
    static func precision(scale: CGFloat) -> CGFloat {
        min(max(scale * 2.5, 0.25), 1)
    }

    private static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

extension CGVector {
    var length: CGFloat { (dx * dx + dy * dy).squareRoot() }
}

extension TouchIntent {
    /// What a drag does while observing: it looks around instead of moving the Mac's pointer.
    /// nil: not a drag (handled as usual); .some(nil): dropped quietly.
    var whileObserving: TouchIntent?? {
        switch self {
        case let .pointerDelta(d, _, _), let .scroll(d): .some(.pan(d))
        case let .scrollEnded(v): .some(.panEnded(velocity: v))
        // Holding or aiming before a drag or click: nothing is pressed yet, so nothing to say.
        case .grabbed, .buttonDown, .aimBegan: .some(nil)
        default: nil
        }
    }

    /// Sends something to the Mac (or moves the pointer that will). Releases don't count:
    /// a held button must always be able to come back up.
    var reachesMac: Bool {
        switch self {
        case .pointerDelta, .click, .buttonDown, .aimBegan, .grabbed, .scroll, .scrollEnded, .swipe: true
        // Settling only takes back moves already made (or blocked).
        case .settle, .buttonUp, .zoom, .pan, .panEnded, .showControls: false
        }
    }
}
