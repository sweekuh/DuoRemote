import CoreGraphics
import Foundation

/// The precision loupe: a magnifier over the remote screen while the user aims at something
/// small (a held drag, or steering the pointer slowly). Geometry only; the shader draws it.
enum Loupe {
    static let maxRadius: CGFloat = 92
    /// Direct touch: the finger covers the pointer, so the lens sits this far from it.
    static let lift: CGFloat = 124
    /// Mac pixels are magnified to about this many points, so its controls are big enough to aim at.
    static let targetScale: CGFloat = 0.6
    static let minZoom: CGFloat = 2.2
    static let maxZoom: CGFloat = 5

    /// Smaller on a short canvas (landscape, laptop pose), so it never hides most of the screen.
    static func radius(in area: CGRect) -> CGFloat {
        min(maxRadius, max(56, 0.25 * min(area.width, area.height)))
    }

    /// Magnification for a screen drawn at `scale` points per Mac pixel.
    static func zoom(scale: CGFloat) -> CGFloat {
        min(max(targetScale / max(scale, 0.0001), minZoom), maxZoom)
    }

    /// Steering slowly only brings the loupe up while the Mac's screen is drawn small.
    static func helpsAiming(scale: CGFloat) -> Bool {
        targetScale / max(scale, 0.0001) >= minZoom
    }

    /// Where the lens goes: on the pointer when nothing covers it (trackpad), or `lift` above
    /// the finger (direct), beside it when there's no room above. Always fully inside `area`.
    /// The pointer is drawn at the lens centre, so wherever it lands the user aims at what it shows.
    static func center(source s: CGPoint, radius r: CGFloat, clearOfFinger: Bool, in area: CGRect) -> CGPoint {
        var c = s
        if clearOfFinger {
            if s.y - lift - r >= area.minY {
                c.y = s.y - lift
            } else if s.x + lift + r <= area.maxX {
                c.x = s.x + lift
            } else {
                c.x = s.x - lift
            }
        }
        return CGPoint(x: clamp(c.x, area.minX + r, area.maxX - r), y: clamp(c.y, area.minY + r, area.maxY - r))
    }

    /// Keeps `v` in `lo...hi`, or centres it when the range is too small for the lens.
    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        lo > hi ? (lo + hi) / 2 : min(max(v, lo), hi)
    }
}

/// Notices careful aiming: a finger steering the pointer slowly for a moment. The loupe shows
/// while that lasts and briefly after the finger lifts, so the user sees where a tap will land.
struct AimTracker {
    /// Finger speeds (pt/s): at or below `slow` is aiming, at or above `fast` is travelling.
    var slow: CGFloat = 120
    var fast: CGFloat = 400
    /// Slow steering this long before the loupe comes up…
    var settleDelay: TimeInterval = 0.3
    /// …and it stays this long after the finger lifts.
    var linger: TimeInterval = 1.0

    private var since: TimeInterval?
    private var fingerDown = false
    /// A direct-touch hold is aiming: the loupe shows over the finger, however big the screen is drawn.
    private(set) var holding = false
    private var liftedAt: TimeInterval = -.infinity

    mutating func moved(speed: CGFloat, at t: TimeInterval) {
        // A new touch long after the last one starts afresh.
        if !fingerDown, t - liftedAt > linger { since = nil }
        fingerDown = true
        if speed >= fast { since = nil } else if speed <= slow, since == nil { since = t }
    }

    /// A direct-touch hold began aiming.
    mutating func hold(at t: TimeInterval) {
        holding = true
        fingerDown = true
        since = t
    }

    /// The finger lifted, or the gesture ended some other way.
    mutating func lifted(at t: TimeInterval) {
        fingerDown = false
        liftedAt = t
        // A direct-touch aim ends with its finger; there's no tap to come.
        if holding { holding = false; since = nil }
    }

    /// Clicked, pressed, scrolled or zoomed: the aiming is over.
    mutating func stop() {
        since = nil
        holding = false
    }

    func isAiming(at t: TimeInterval) -> Bool {
        if holding { return true }
        guard let since, t - since >= settleDelay else { return false }
        return fingerDown || t - liftedAt <= linger
    }
}
