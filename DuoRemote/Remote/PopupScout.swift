import CoreGraphics
import Foundation
import Vision

/// One of a Mac dialog's buttons, read from the screen.
nonisolated struct PopupButton: Equatable, Sendable {
    let label: String
    /// Where the label's text is, in framebuffer pixels (origin top-left).
    let rect: CGRect
    /// Filled with the accent colour: Return presses it.
    var isDefault = false
    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
}

/// A dialog on the Mac's screen: its row of buttons, left to right as on the Mac.
nonisolated struct Popup: Equatable, Sendable {
    let buttons: [PopupButton]
    /// Roughly the whole dialog, for zooming to it.
    let region: CGRect
    /// The dialog mentions a password (an admin or keychain prompt).
    let asksForPassword: Bool

    var buttonsRect: CGRect { buttons.reduce(CGRect.null) { $0.union($1.rect) } }

    /// The same dialog read again: the same buttons in about the same place.
    func isSame(as other: Popup) -> Bool {
        let a = buttonsRect, b = other.buttonsRect
        return buttons.map(\.label) == other.buttons.map(\.label)
            && abs(a.midX - b.midX) < 24 && abs(a.midY - b.midY) < 24
    }
}

/// Finds a dialog's buttons in recognised text. Pure, so it's unit-tested.
///
/// A line counts only if it is nothing but button labels ("Don't Allow  Allow"), so sentences that
/// happen to contain "Allow" or "Open" don't. A dialog is a row or stack of such buttons; a single
/// button counts only where the screen has just changed, and only if it's the default button.
nonisolated enum PopupScout {
    /// Labels macOS puts on dialog buttons, in Title Case as macOS writes them. Longest first,
    /// so "Don't Allow" wins over "Allow".
    static let labels: [String] = [
        "Open System Settings", "Remind Me Tomorrow", "Remind Me Later", "Move to Trash", "Move to Bin",
        "Use Password...", "Always Allow", "Don't Allow", "Install Now", "Keep Both", "Don't Save",
        "Force Quit", "Shut Down", "Try Again", "Turn Off", "Turn On", "Not Now", "Continue", "Restart",
        "Replace", "Install", "Update", "Cancel", "Delete", "Unlock", "Allow", "Later", "Close", "Deny",
        "Open", "Quit", "Save", "Stop", "Done", "OK",
    ].sorted { $0.count > $1.count }

    struct Line: Equatable, Sendable {
        let text: String
        let rect: CGRect
    }

    /// The button labels in a line, as character offsets into `line`, or nil if the line is
    /// anything more than button labels. Curly quotes and the ellipsis match as typed.
    static func labelMatches(in line: String) -> [(label: String, range: Range<Int>)]? {
        // The line as typed on a keyboard, and where each of its characters came from.
        var chars: [Character] = []
        var origin: [Int] = []
        for (k, c) in line.enumerated() {
            let typed: String = switch c {
            case "\u{2019}", "\u{2018}": "'"
            case "\u{201C}", "\u{201D}": "\""
            case "\u{2026}": "..."
            default: String(c)
            }
            for t in typed { chars.append(t); origin.append(k) }
        }
        var used = [Bool](repeating: false, count: chars.count)
        var found: [(String, Range<Int>)] = []
        for label in labels {
            let l = Array(label)
            var i = 0
            while i < chars.count {
                if i == 0 || !chars[i - 1].isLetter,
                   let end = end(of: l, in: chars, at: i, used: used),
                   end == chars.count || !chars[end].isLetter {
                    for k in i..<end { used[k] = true }
                    found.append((label, origin[i]..<(origin[end - 1] + 1)))
                    i = end
                } else {
                    i += 1
                }
            }
        }
        guard !found.isEmpty else { return nil }
        // Nothing but labels, spaces and stray punctuation.
        for (k, c) in chars.enumerated() where !used[k] {
            if c.isLetter || c.isNumber { return nil }
        }
        return found.sorted { $0.1.lowerBound < $1.1.lowerBound }
    }

    /// Where `label` ends if it starts at `i`. Recognition sometimes drops the space between
    /// words ("Don'tAllow") or doubles it, so a space in a label matches any number of them.
    private static func end(of label: [Character], in chars: [Character], at i: Int, used: [Bool]) -> Int? {
        var j = i
        for c in label {
            if c == " " {
                while j < chars.count, chars[j] == " " { j += 1 }
            } else {
                guard j < chars.count, chars[j] == c, !used[j] else { return nil }
                j += 1
            }
        }
        return j
    }

    /// Picks the dialog from candidate buttons: groups side by side or stacked, preferring one
    /// where the screen just changed, then the one with more buttons.
    static func popup(buttons: [PopupButton], lines: [Line], recent: CGRect?, screen: CGSize) -> Popup? {
        func inRecent(_ g: [PopupButton]) -> Bool { recent.map { r in g.contains { $0.rect.intersects(r) } } ?? false }
        // A lone button counts only where the screen just changed and only filled with the accent
        // colour (a one-button alert's OK), so a lone menu item such as Delete doesn't.
        let usable = groups(buttons).filter { $0.count >= 2 || (inRecent($0) && $0[0].isDefault) }
        guard let group = usable.max(by: { a, b in
            let ra = inRecent(a), rb = inRecent(b)
            if ra != rb { return rb }
            return a.count < b.count
        }) else { return nil }
        // Short text in line with these buttons that isn't a label is likely a button misread:
        // offer none rather than some of them.
        let unread = lines.contains { line in
            line.text.count <= 20 && labelMatches(in: line.text) == nil
                && group.contains { together(PopupButton(label: "", rect: line.rect), $0) }
        }
        guard !unread else { return nil }

        let rowRect = group.reduce(CGRect.null) { $0.union($1.rect) }
        let h = group.map(\.rect.height).max() ?? 20
        // The dialog's text sits above its buttons, in roughly the same column.
        let column = CGRect(x: rowRect.minX - 14 * h, y: rowRect.minY - 22 * h,
                            width: rowRect.width + 28 * h, height: 22 * h + rowRect.height)
        let above = lines.filter { column.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) && $0.rect.maxY <= rowRect.maxY }
        var region = above.reduce(rowRect) { $0.union($1.rect) }.insetBy(dx: -2 * h, dy: -2 * h)
        region = region.intersection(CGRect(origin: .zero, size: screen))
        let asks = above.contains { $0.text.range(of: "password", options: .caseInsensitive) != nil }
        return Popup(buttons: macOrder(group), region: region, asksForPassword: asks)
    }

    /// Left to right along a row, top to bottom down a stack.
    static func macOrder(_ g: [PopupButton]) -> [PopupButton] {
        g.sorted { a, b in
            let h = max(a.rect.height, b.rect.height)
            return abs(a.rect.midY - b.rect.midY) < 0.6 * h ? a.rect.minX < b.rect.minX : a.rect.minY < b.rect.minY
        }
    }

    /// Buttons that belong together: side by side on one baseline, or stacked with their labels
    /// centred on one line (an alert with long or many buttons). Menu items, left-aligned and of
    /// different lengths, don't stack.
    static func groups(_ buttons: [PopupButton]) -> [[PopupButton]] {
        var parent = Array(buttons.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { i = parent[i] }; return i }
        for i in buttons.indices {
            for j in buttons.indices where j > i && together(buttons[i], buttons[j]) {
                parent[root(j)] = root(i)
            }
        }
        var byRoot: [Int: [PopupButton]] = [:]
        var order: [Int] = []
        for i in buttons.indices {
            let r = root(i)
            if byRoot[r] == nil { order.append(r) }
            byRoot[r, default: []].append(buttons[i])
        }
        return order.compactMap { byRoot[$0] }
    }

    static func together(_ a: PopupButton, _ b: PopupButton) -> Bool {
        let lo = min(a.rect.height, b.rect.height), h = max(a.rect.height, b.rect.height)
        guard lo > 0, h <= 1.6 * lo else { return false }
        let (l, r) = a.rect.minX <= b.rect.minX ? (a.rect, b.rect) : (b.rect, a.rect)
        let sideBySide = abs(a.rect.midY - b.rect.midY) < 0.6 * h && r.minX - l.maxX < 9 * h && r.minX - l.maxX > -0.5 * h
        let (t, u) = a.rect.minY <= b.rect.minY ? (a.rect, b.rect) : (b.rect, a.rect)
        let leftAligned = abs(a.rect.minX - b.rect.minX) < 0.25 * h && abs(a.rect.width - b.rect.width) > 0.25 * h
        let stacked = abs(a.rect.midX - b.rect.midX) < 0.5 * h && !leftAligned
            && u.minY - t.maxY < 2.5 * h && u.minY - t.maxY > -0.5 * h
        return sideBySide || stacked
    }

    /// The accent fill of a default button (blue unless the Mac's accent colour changed), as
    /// opposed to the grey of the others or a dialog's background.
    static func isAccent(red: UInt8, green: UInt8, blue: UInt8) -> Bool {
        let mx = max(red, green, blue), mn = min(red, green, blue)
        return Int(mx) - Int(mn) >= 70 && mx >= 110
    }
}

/// Which parts of the Mac's screen changed recently. Written on the library's threads for every
/// framebuffer rect; read on the main actor.
nonisolated final class UpdateTracker: @unchecked Sendable {
    /// Last change per cell, so "has this button redrawn since?" holds for any length of churn
    /// elsewhere on the screen.
    static let cell: CGFloat = 32
    private let lock = NSLock()
    private var burst = CGRect.null
    private var lastUpdate: TimeInterval = 0
    private var columns = 0, rows = 0
    private var changedAt: [TimeInterval] = []

    /// A new framebuffer size: forget everything (it all redraws).
    func reset(size: CGSize) {
        lock.lock(); defer { lock.unlock() }
        columns = max(Int((size.width / Self.cell).rounded(.up)), 1)
        rows = max(Int((size.height / Self.cell).rounded(.up)), 1)
        changedAt = Array(repeating: 0, count: columns * rows)
        burst = .null
    }

    func record(_ rect: CGRect, at t: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        burst = burst.union(rect)
        lastUpdate = t
        forCells(in: rect) { changedAt[$0] = t }
    }

    /// The area a burst of updates covered, once it has gone quiet (a dialog finished drawing).
    /// Reported once; small bursts (a caret blinking, the clock) are dropped.
    func settledBurst(at t: TimeInterval, quiet: TimeInterval = 0.35, minSize: CGSize = CGSize(width: 150, height: 60)) -> CGRect? {
        lock.lock(); defer { lock.unlock() }
        guard !burst.isNull, t - lastUpdate >= quiet else { return nil }
        let b = burst
        burst = .null
        return b.width >= minSize.width && b.height >= minSize.height ? b : nil
    }

    /// Something drew inside `rect` (or within a cell of it) after `t`.
    func changed(_ rect: CGRect, since t: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var changed = false
        forCells(in: rect) { if changedAt[$0] > t { changed = true } }
        return changed
    }

    private func forCells(in rect: CGRect, _ body: (Int) -> Void) {
        guard columns > 0, !rect.isNull, !rect.isEmpty else { return }
        let c0 = max(Int(rect.minX / Self.cell), 0), c1 = min(Int((rect.maxX - 1) / Self.cell), columns - 1)
        let r0 = max(Int(rect.minY / Self.cell), 0), r1 = min(Int((rect.maxY - 1) / Self.cell), rows - 1)
        guard c0 <= c1, r0 <= r1 else { return }
        for r in r0...r1 { for c in c0...c1 { body(r * columns + c) } }
    }
}

/// Reads a dialog's buttons from part of the Mac's screen with on-device text recognition.
/// Nothing read is logged or leaves the device.
nonisolated enum PopupReader {
    /// - Parameters:
    ///   - image: the part of the framebuffer at `origin` (pixels).
    ///   - recent: where the screen just changed, in framebuffer pixels.
    static func read(_ image: CGImage, origin: CGPoint, screen: CGSize, recent: CGRect?) -> Popup? {
        // Big areas (a whole 5K screen) are read at half size: dialog text stays legible.
        let factor: CGFloat = image.width * image.height > 6_000_000 ? 0.5 : 1
        let source = factor < 1 ? scaled(image, by: factor) ?? image : image
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: source, options: [:])
        guard (try? handler.perform([request])) != nil, let results = request.results else { return nil }

        let w = CGFloat(image.width), h = CGFloat(image.height)
        func toScreen(_ box: CGRect) -> CGRect {
            // Vision: normalised, origin bottom-left.
            CGRect(x: origin.x + box.minX * w, y: origin.y + (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        }
        var lines: [PopupScout.Line] = []
        var buttons: [PopupButton] = []
        for observation in results {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            lines.append(.init(text: text, rect: toScreen(observation.boundingBox)))
            guard let matches = PopupScout.labelMatches(in: text) else { continue }
            for m in matches {
                let lo = text.index(text.startIndex, offsetBy: m.range.lowerBound)
                let hi = text.index(text.startIndex, offsetBy: m.range.upperBound)
                guard let box = try? candidate.boundingBox(for: lo..<hi)?.boundingBox else { continue }
                let rect = toScreen(box)
                buttons.append(PopupButton(label: m.label, rect: rect, isDefault: isDefault(rect, in: image, origin: origin)))
            }
        }
        return PopupScout.popup(buttons: buttons, lines: lines, recent: recent, screen: screen)
    }

    /// The button's face just beyond its label is the accent colour on both sides.
    private static func isDefault(_ rect: CGRect, in image: CGImage, origin: CGPoint) -> Bool {
        let gap = max(rect.height * 0.5, 3)
        let points = [CGPoint(x: rect.minX - gap, y: rect.midY), CGPoint(x: rect.maxX + gap, y: rect.midY)]
        return points.allSatisfy { p in
            guard let (r, g, b) = pixel(at: CGPoint(x: p.x - origin.x, y: p.y - origin.y), in: image) else { return false }
            return PopupScout.isAccent(red: r, green: g, blue: b)
        }
    }

    private static func pixel(at p: CGPoint, in image: CGImage) -> (UInt8, UInt8, UInt8)? {
        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down))
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let one = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var px: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (px[0], px[1], px[2])
    }

    private static func scaled(_ image: CGImage, by f: CGFloat) -> CGImage? {
        let w = Int(CGFloat(image.width) * f), h = Int(CGFloat(image.height) * f)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}
