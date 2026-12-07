import SwiftUI

/// Touch points on the trackpad, in the trackpad's own coordinates, published for the rim glow.
@Observable
final class TrackpadTouches {
    var points: [CGPoint] = []
}

/// The trackpad's rim in the time of day's colours, brighter near each finger. Still: only
/// a finger changes it.
struct NeonRim: View {
    var touches: [CGPoint] = []
    var cornerRadius: CGFloat = 20
    var lineWidth: CGFloat = 3

    var body: some View {
        let theme = SkyTheme.shared
        let rim = theme.rim
        if !theme.effectsOn {
            // Effects off: a plain hairline instead of the coloured rim.
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                .allowsHitTesting(false)
        } else {
            Canvas { gc, size in draw(&gc, size: size, rim: rim) }
                .allowsHitTesting(false)
        }
    }

    private func draw(_ gc: inout GraphicsContext, size: CGSize, rim: [Color]) {
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let path = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect)
        let shading = GraphicsContext.Shading.conicGradient(
            Gradient(colors: rim + [rim[0]]), center: CGPoint(x: rect.midX, y: rect.midY), angle: .zero)
        gc.stroke(path, with: shading, lineWidth: lineWidth)

        // Finger glow: the same rim, brighter, masked to a radial patch around each touch.
        let full = Path(CGRect(origin: .zero, size: size))
        for p in touches {
            gc.drawLayer { l in
                l.stroke(path, with: shading, lineWidth: lineWidth + 1.5)
                l.stroke(path, with: .color(.white.opacity(0.55)), lineWidth: lineWidth - 1)
                l.blendMode = .destinationIn
                l.fill(full, with: .radialGradient(Gradient(colors: [.white, .clear]), center: p, startRadius: 0, endRadius: 80))
            }
            gc.drawLayer { l in
                l.opacity = 0.8
                l.addFilter(.blur(radius: 6))
                l.stroke(path, with: shading, lineWidth: lineWidth * 2.2)
                l.blendMode = .destinationIn
                l.fill(full, with: .radialGradient(Gradient(colors: [.white, .clear]), center: p, startRadius: 0, endRadius: 70))
            }
        }
    }

    /// A point `u` (0...1) of the way round a rounded rectangle, clockwise from the top-left.
    static func perimeterPoint(_ u: Double, rect: CGRect, radius r: CGFloat) -> CGPoint {
        let w = rect.width - 2 * r, h = rect.height - 2 * r
        let arc = Double.pi * r / 2
        var d = u * (2 * w + 2 * h + 4 * arc)
        func theta(_ d: Double) -> Double { d / Double(r) }
        if d < w { return CGPoint(x: rect.minX + r + d, y: rect.minY) }
        d -= w
        if d < arc { let a = theta(d); return CGPoint(x: rect.maxX - r + r * sin(a), y: rect.minY + r - r * cos(a)) }
        d -= arc
        if d < h { return CGPoint(x: rect.maxX, y: rect.minY + r + d) }
        d -= h
        if d < arc { let a = theta(d); return CGPoint(x: rect.maxX - r + r * cos(a), y: rect.maxY - r + r * sin(a)) }
        d -= arc
        if d < w { return CGPoint(x: rect.maxX - r - d, y: rect.maxY) }
        d -= w
        if d < arc { let a = theta(d); return CGPoint(x: rect.minX + r - r * sin(a), y: rect.maxY - r + r * cos(a)) }
        d -= arc
        if d < h { return CGPoint(x: rect.minX, y: rect.maxY - r - d) }
        d -= h
        let a = theta(d)
        return CGPoint(x: rect.minX + r - r * cos(a), y: rect.minY + r - r * sin(a))
    }
}

/// A fixed-seed starfield at night, still. Draws nothing by day.
struct StarField: View {
    private static let stars: [(x: Double, y: Double, size: Double, alpha: Double)] = {
        var seed: UInt64 = 0x5EED_2024
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        return (0..<70).map { _ in (next(), next(), 0.5 + next() * 0.9, 0.25 + next() * 0.6) }
    }()

    var body: some View {
        let theme = SkyTheme.shared
        let amount = theme.starAmount
        if amount > 0, theme.effectsOn {
            Canvas { gc, size in
                gc.opacity = amount
                for s in Self.stars {
                    let p = CGPoint(x: s.x * size.width, y: s.y * size.height)
                    gc.fill(Path(ellipseIn: CGRect(x: p.x - s.size / 2, y: p.y - s.size / 2, width: s.size, height: s.size)),
                            with: .color(.white.opacity(s.alpha)))
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Outline for a modifier: fainter while latched for the next key, solid while locked on.
struct ModifierGlow: View {
    let locked: Bool
    let color: Color
    var cornerRadius: CGFloat = 12

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 2)
            .opacity(locked ? 1 : 0.6)
            .allowsHitTesting(false)
    }
}
