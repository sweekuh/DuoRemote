import UIKit
import IOSurface
import CoreVideo

/// A generated 2880×1800 "desktop" in an IOSurface, for the demo session (layout checks,
/// screenshots) — exercises the same zero-copy render path as a real connection.
enum DemoFramebuffer {
    static func make(width: Int = 2880, height: Int = 1800) -> SurfaceBox? {
        guard let surface = IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .bytesPerRow: width * 4,
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let ctx = CGContext(data: surface.baseAddress, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Flip to UIKit coordinates (origin top-left).
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        let w = CGFloat(width), h = CGFloat(height)
        #if DEBUG
        if let desktop = storeDesktop {
            desktop.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            if ProcessInfo.processInfo.arguments.contains("-demoDialog") {
                drawDialog(in: CGRect(x: 1700, y: 500, width: 640, height: 560), app: "Reel Room")
            }
            return SurfaceBox(surface: surface, size: CGSize(width: width, height: height))
        }
        #endif
        let bg = CGGradient(colorsSpace: nil, colors: [UIColor(red: 0.04, green: 0.10, blue: 0.29, alpha: 1).cgColor, UIColor.systemTeal.cgColor] as CFArray, locations: nil)!
        ctx.drawLinearGradient(bg, start: .zero, end: CGPoint(x: w, y: h), options: [])

        // A 100 px grid, so zoom and pixel crispness are easy to judge.
        UIColor.white.withAlphaComponent(0.15).setStroke()
        let grid = UIBezierPath()
        stride(from: 0, through: w, by: 100).forEach { grid.move(to: CGPoint(x: $0, y: 0)); grid.addLine(to: CGPoint(x: $0, y: h)) }
        stride(from: 0, through: h, by: 100).forEach { grid.move(to: CGPoint(x: 0, y: $0)); grid.addLine(to: CGPoint(x: w, y: $0)) }
        grid.lineWidth = 2
        grid.stroke()

        // Menu bar + dock, like a Mac.
        UIColor.black.withAlphaComponent(0.35).setFill()
        UIBezierPath(rect: CGRect(x: 0, y: 0, width: w, height: 48)).fill()
        UIBezierPath(roundedRect: CGRect(x: w / 2 - 700, y: h - 150, width: 1400, height: 130), cornerRadius: 40).fill()
        let menu: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 28, weight: .semibold), .foregroundColor: UIColor.white]
        ("  Finder    File    Edit    View    Go    Window    Help" as NSString).draw(at: CGPoint(x: 20, y: 6), withAttributes: menu)

        // A window with text at a realistic size.
        UIColor.systemBackground.resolvedColor(with: .init(userInterfaceStyle: .light)).setFill()
        UIBezierPath(roundedRect: CGRect(x: 300, y: 260, width: 1500, height: 900), cornerRadius: 24).fill()
        let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: UIColor.black]
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 26), .foregroundColor: UIColor.darkGray]
        ("\(AppInfo.name) demo" as NSString).draw(at: CGPoint(x: 360, y: 320), withAttributes: title)
        ("This is a practice desktop. No Mac is connected.\nPinch to zoom in, then try the buttons on the sample dialog." as NSString)
            .draw(in: CGRect(x: 360, y: 430, width: 1380, height: 200), withAttributes: body)
        for (i, c) in [UIColor.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple].enumerated() {
            c.setFill()
            UIBezierPath(roundedRect: CGRect(x: 360 + CGFloat(i) * 230, y: 700, width: 200, height: 200), cornerRadius: 20).fill()
        }
        drawDialog(in: CGRect(x: 1700, y: 500, width: 640, height: 560))
        return SurfaceBox(surface: surface, size: CGSize(width: width, height: height))
    }

    #if DEBUG
    /// `-demoDesktop <path>`: a sample desktop to show instead, for App Store screenshots.
    static var storeDesktop: UIImage? {
        UserDefaults.standard.string(forKey: "demoDesktop").flatMap(UIImage.init(contentsOfFile:))
    }
    #endif

    /// Where the demo dialog's buttons are, for tests.
    static let dialogButtons = (dontAllow: CGRect(x: 1736, y: 960, width: 274, height: 64),
                                allow: CGRect(x: 2030, y: 960, width: 274, height: 64))

    /// A privacy prompt like macOS's, for the pop-up helper to find.
    private static func drawDialog(in r: CGRect, app: String = "Photo Tidy") {
        UIColor.black.withAlphaComponent(0.25).setFill()
        UIBezierPath(roundedRect: r.offsetBy(dx: 0, dy: 12), cornerRadius: 36).fill()
        UIColor(white: 0.96, alpha: 1).setFill()
        UIBezierPath(roundedRect: r, cornerRadius: 36).fill()

        let icon = CGRect(x: r.midX - 56, y: r.minY + 40, width: 112, height: 112)
        let iconFill = CGGradient(colorsSpace: nil, colors: [UIColor.systemPink.cgColor, UIColor.systemOrange.cgColor] as CFArray, locations: nil)!
        if let ctx = UIGraphicsGetCurrentContext() {
            ctx.saveGState()
            UIBezierPath(roundedRect: icon, cornerRadius: 26).addClip()
            ctx.drawLinearGradient(iconFill, start: CGPoint(x: icon.minX, y: icon.minY), end: CGPoint(x: icon.maxX, y: icon.maxY), options: [])
            ctx.restoreGState()
        }

        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let title: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 30, weight: .bold),
                                                    .foregroundColor: UIColor.black, .paragraphStyle: centred]
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 24),
                                                   .foregroundColor: UIColor(white: 0.25, alpha: 1), .paragraphStyle: centred]
        ("\u{201C}\(app)\u{201D} would like to access files in your Documents folder." as NSString)
            .draw(in: CGRect(x: r.minX + 40, y: r.minY + 176, width: r.width - 80, height: 90), withAttributes: title)
        ("Keeping app data separate makes it easier to manage your privacy and security." as NSString)
            .draw(in: CGRect(x: r.minX + 40, y: r.minY + 286, width: r.width - 80, height: 90), withAttributes: body)

        let label: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 26, weight: .medium),
                                                    .foregroundColor: UIColor.black, .paragraphStyle: centred]
        let buttons: [(String, CGRect, UIColor, UIColor)] = [
            ("Don\u{2019}t Allow", dialogButtons.dontAllow, UIColor(white: 0.86, alpha: 1), .black),
            ("Allow", dialogButtons.allow, UIColor(red: 0.04, green: 0.45, blue: 0.95, alpha: 1), .white),
        ]
        for (text, frame, fill, ink) in buttons {
            fill.setFill()
            UIBezierPath(roundedRect: frame, cornerRadius: frame.height / 2).fill()
            var attrs = label
            attrs[.foregroundColor] = ink
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(in: CGRect(x: frame.minX, y: frame.midY - size.height / 2, width: frame.width, height: size.height),
                                    withAttributes: attrs)
        }
    }
}
