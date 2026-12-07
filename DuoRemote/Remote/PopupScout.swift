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
    /// The button's face as read (a hash of its pixels around the label), so a tap can check it
    /// is still there, unchanged, before clicking. 0 = not known.
    var signature: UInt64 = 0
    /// The colour of the button's face beside its label, and of the dialog just above the
    /// button: with a Graphite accent the highlighted button is told apart by these, not by hue.
    var face: RGB?
    var backdrop: RGB?
    /// Not coloured, but greyer-and-darker (or lighter) than the others: likely the highlighted
    /// button with a Graphite accent. A guess, so it styles the card but never lets a password
    /// or Return go to the Mac on its own.
    var isGreyDefault = false
    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    /// The pixels the signature covers: the label and a little of the button around it.
    var faceRect: CGRect { rect.insetBy(dx: -0.4 * rect.height, dy: -0.25 * rect.height).integral }
}

nonisolated struct RGB: Equatable, Sendable {
    let r: UInt8, g: UInt8, b: UInt8
    var luma: Int { (299 * Int(r) + 587 * Int(g) + 114 * Int(b)) / 1000 }
    var chroma: Int { Int(max(r, g, b)) - Int(min(r, g, b)) }
}

/// A dialog on the Mac's screen: its row of buttons, left to right as on the Mac.
nonisolated struct Popup: Equatable, Sendable {
    let buttons: [PopupButton]
    /// Roughly the whole dialog, for zooming to it.
    let region: CGRect
    /// The dialog mentions a password (an admin or keychain prompt), and has a field for it
    /// (a Touch ID prompt asks for Use Password… first).
    let asksForPassword: Bool
    /// It's macOS asking for this Mac's own password (an admin or keychain prompt), in words
    /// macOS uses for those: the saved Mac password may be typed into it. Not an Apple Account,
    /// server, website, disk or password-manager prompt.
    var asksForMacPassword = false
    /// The dialog's top line of text (its title, usually): a different dialog with the same
    /// buttons in the same place doesn't pass for this one.
    var titleText = ""
    /// Where that line is: clicking it brings the dialog to the front without answering it.
    var titleRect = CGRect.null

    /// Its highlighted button is filled with the accent colour, as it is only while the dialog
    /// is the Mac's active window: typing goes into it, not into the window behind.
    var isActive: Bool { buttons.contains(where: \.isDefault) }
    /// Active, or probably active (a Graphite accent's grey default): enough to offer typing the
    /// user's own password, not the saved one.
    var looksActive: Bool { isActive || buttons.contains(where: \.isGreyDefault) }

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
        "Allow While Using App", "Open System Settings", "Remind Me Tomorrow", "Install Software",
        "Remind Me Later", "Modify Settings", "Update Settings", "Install Helper", "Install Update",
        "Move to Trash", "Show in Finder", "Use Password...", "Always Allow", "Always Trust",
        "Send to Apple", "Show Details", "Hide Details", "Open Anyway", "Don't Allow", "Don't Trust",
        "Install Now", "Restart Now", "Move to Bin", "Allow Once", "Learn More", "Keep Both",
        "Don't Save", "Don't Send", "Force Quit", "Shut Down", "Try Again", "Turn Off", "Turn On",
        "Not Now", "Sign In", "Log Out", "Report...", "Continue", "Download", "Settings", "Options",
        "Restart", "Replace", "Install", "Discard", "Connect", "Update", "Cancel", "Delete", "Unlock",
        "Remove", "Reopen", "Ignore", "Retry", "Allow", "Later", "Close", "Trust", "Erase", "Eject",
        "Deny", "Open", "Quit", "Save", "Stop", "Done", "Skip", "Keep", "OK",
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
        let usable = groups(buttons, lines: lines).filter { $0.count >= 2 || (inRecent($0) && $0[0].isDefault) }
        guard let group = usable.max(by: { a, b in
            let ra = inRecent(a), rb = inRecent(b)
            if ra != rb { return rb }
            return a.count < b.count
        }) else { return nil }
        // Short text in line with these buttons that isn't a label is likely a button misread:
        // offer none rather than some of them. (Text with no words, such as a help button's "?",
        // doesn't count.)
        let unread = lines.contains { line in
            line.text.count <= 20 && line.text.filter(\.isLetter).count >= 2 && labelMatches(in: line.text) == nil
                && group.contains { together($0.rect, line.rect, lines: lines) }
        }
        guard !unread else { return nil }

        let rowRect = group.reduce(CGRect.null) { $0.union($1.rect) }
        let h = group.map(\.rect.height).max() ?? 20
        // The dialog's text: lines above the buttons, in roughly the same column, each close to
        // the one below it. A page behind the dialog is further away, so it doesn't count.
        let column = CGRect(x: rowRect.minX - 14 * h, y: rowRect.minY - 30 * h,
                            width: rowRect.width + 28 * h, height: 30 * h + rowRect.height)
        let candidates = lines
            .filter { column.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) && $0.rect.maxY <= rowRect.minY + 0.5 * h }
            .sorted { $0.rect.maxY > $1.rect.maxY }
        var block = rowRect
        var text: [Line] = []
        for line in candidates where block.minY - line.rect.maxY < 5 * h && !group.contains(where: { line.rect.intersects($0.rect) }) {
            block = block.union(line.rect)
            text.append(line)
        }
        // A little more above, for the dialog's icon.
        let region = CGRect(x: block.minX - 2 * h, y: block.minY - 4 * h, width: block.width + 4 * h, height: block.height + 6 * h)
            .intersection(CGRect(origin: .zero, size: screen))
        let mentionsPassword = text.contains { $0.text.range(of: "password", options: .caseInsensitive) != nil }
        let touchID = group.contains { $0.label == "Use Password..." }
        let asks = mentionsPassword && !touchID
        let top = text.min { $0.rect.minY < $1.rect.minY }
        return Popup(buttons: macOrder(withGreyDefault(group)), region: region, asksForPassword: asks,
                     asksForMacPassword: asks && isMacPasswordPrompt(text.map(\.text).joined(separator: " ")),
                     titleText: top?.text ?? "", titleRect: top?.rect ?? .null)
    }

    /// With a Graphite accent no button has a coloured face, but the highlighted one still
    /// stands out: a grey face far from the dialog's background (dark in light mode, light in
    /// dark mode) where the others sit close to it. An inactive dialog's buttons all look alike,
    /// so none is marked.
    static func withGreyDefault(_ group: [PopupButton]) -> [PopupButton] {
        guard group.count >= 2, !group.contains(where: \.isDefault) else { return group }
        let distances = group.map { b -> Int? in
            guard let face = b.face, let backdrop = b.backdrop else { return nil }
            return abs(face.luma - backdrop.luma)
        }
        guard distances.allSatisfy({ $0 != nil }) else { return group }
        // Every button sits on the same dialog: backdrops that disagree hit a field or text.
        let backdrops = group.compactMap { $0.backdrop?.luma }
        guard let lo = backdrops.min(), let hi = backdrops.max(), hi - lo <= 10 else { return group }
        let d = distances.map { $0! }
        guard let best = d.indices.max(by: { d[$0] < d[$1] }), d[best] >= 50,
              let face = group[best].face, face.chroma < 30,
              d.indices.allSatisfy({ $0 == best || d[$0] <= d[best] - 35 }) else { return group }
        var out = group
        out[best].isGreyDefault = true
        return out
    }

    /// The dialog's title as read now, give or take a misread letter or word: reads of the
    /// same text at different scales don't always agree exactly.
    /// The same words in the same order, with at most one long word misread by one letter: the
    /// app's name is often the only word that differs between two dialogs, so a different word
    /// never passes.
    static func titleMatches(_ title: String, in lines: [String]) -> Bool {
        let wanted = words(title)
        guard !wanted.isEmpty else { return true }
        return lines.contains { line in
            let have = words(line)
            guard have.count == wanted.count else { return false }
            let differing = zip(wanted, have).filter { $0 != $1 }
            guard let (a, b) = differing.first else { return true }
            return differing.count == 1 && a.count >= 4 && editDistance(a, b) <= 1
        }
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var prev = row[0]
            row[0] = i
            for j in 1...b.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[b.count]
    }

    /// Text compared as words, not as read: case, spaces and punctuation vary between reads.
    static func wordsKey(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
    }

    /// Labels that turn a dialog down. Escape presses a dialog's cancel button, so a Mac
    /// that ignored a click on one of these can be answered with Escape instead.
    static func isCancelLike(_ label: String) -> Bool {
        ["Cancel", "Don't Allow", "Deny", "Not Now", "Don't Trust", "Don't Send", "Later", "Remind Me Later",
         "Remind Me Tomorrow", "Ignore", "Close", "Skip"].contains(label)
    }

    /// How macOS words its own password prompts: "Enter your password to allow this", "…in your
    /// keychain", "…wants to make changes". Prompts for some other password (an account, a disk,
    /// a password manager's vault) don't count, even when they borrow a phrase. Nor does one
    /// that asks for a name too ("an administrator's name and password"): its empty name field
    /// has the focus, so the password would be typed there, in plain sight.
    static func isMacPasswordPrompt(_ text: String) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let mac = ["to allow this", "keychain", "wants to make changes"]
        let other = ["apple account", "apple id", "icloud", "server", "website", "internet account", "game center",
                     "passcode", "master password", "vault", "disk image", "encrypted", "1password", "bitwarden",
                     "name and password", "administrator's name", "administrator name"]
        return mac.contains { t.contains($0) } && !other.contains { t.contains($0) }
    }

    /// Where a display's middle might be: the framebuffer spans every display side by side, and
    /// the lock screen centres on one of them.
    static func displayCentres(_ screen: CGSize) -> [CGFloat] {
        let count = max(1, Int((screen.width / max(screen.height, 1) / 1.6).rounded()))
        let each = (0..<count).map { (CGFloat($0) + 0.5) * screen.width / CGFloat(count) }
        return count == 1 ? each : [screen.width / 2] + each
    }

    private static func centredOnADisplay(_ r: CGRect, screen: CGSize) -> Bool {
        let centres = displayCentres(screen)
        let span = screen.width / CGFloat(max(centres.count - 1, 1))
        return centres.contains { abs(r.midX - $0) < 0.12 * span }
    }

    /// The lock screen's big clock: a time alone, tall, centred, in the top half.
    static func showsBigClock(lines: [Line], screen: CGSize) -> Bool {
        lines.contains { line in
            line.text.trimmingCharacters(in: .whitespaces).wholeMatch(of: /\d{1,2}:\d{2}/) != nil
                && line.rect.height >= 0.06 * screen.height && centredOnADisplay(line.rect, screen: screen)
                && line.rect.midY < 0.45 * screen.height
        }
    }

    /// The lock screen's password field: "Enter Password" (or "Touch ID or Enter Password"),
    /// centred, in the lower half of the screen.
    static func showsPasswordField(lines: [Line], screen: CGSize) -> Bool {
        lines.contains { line in
            let t = line.text.trimmingCharacters(in: .whitespaces).lowercased()
            return (t == "enter password" || t == "touch id or enter password")
                && centredOnADisplay(line.rect, screen: screen) && line.rect.midY > 0.5 * screen.height
        }
    }

    /// Whether the whole screen read is the Mac's lock screen: its big clock above and its
    /// password field ("Enter Password") below, on an otherwise nearly empty screen. Either one
    /// alone can't tell (a screen saver shows a clock; a web page can ask to "Enter password"),
    /// nor can a dark screen (the display asleep). nil = can't tell.
    static func lockScreen(lines: [Line], area: CGRect, screen: CGSize) -> Bool? {
        guard area.width >= 0.95 * screen.width, area.height >= 0.95 * screen.height, !lines.isEmpty else { return nil }
        let field = showsPasswordField(lines: lines, screen: screen)
        let clock = showsBigClock(lines: lines, screen: screen)
        if field, clock, lines.count <= 16 { return true }
        return field || clock ? nil : false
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
    static func groups(_ buttons: [PopupButton], lines: [Line] = []) -> [[PopupButton]] {
        var parent = Array(buttons.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { i = parent[i] }; return i }
        for i in buttons.indices {
            for j in buttons.indices where j > i && together(buttons[i].rect, buttons[j].rect, lines: lines) {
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

    /// - Parameter lines: all the text read, so buttons far apart on one baseline (a keychain
    ///   prompt's Always Allow at the left, Deny and Allow at the right) join when nothing lies
    ///   between them.
    static func together(_ a: CGRect, _ b: CGRect, lines: [Line] = []) -> Bool {
        let lo = min(a.height, b.height), h = max(a.height, b.height)
        guard lo > 0, h <= 1.6 * lo else { return false }
        let (l, r) = a.minX <= b.minX ? (a, b) : (b, a)
        let gap = r.minX - l.maxX
        let sameLine = abs(a.midY - b.midY) < 0.6 * h && gap > -0.5 * h
        let between = CGRect(x: l.maxX, y: min(a.minY, b.minY), width: max(gap, 0), height: h)
        let clear = !lines.contains { line in
            !line.rect.intersects(a) && !line.rect.intersects(b) && line.rect.intersects(between)
        }
        let sideBySide = sameLine && (gap < 9 * h || (gap < 32 * h && clear))
        let (t, u) = a.minY <= b.minY ? (a, b) : (b, a)
        let leftAligned = abs(a.minX - b.minX) < 0.25 * h && abs(a.width - b.width) > 0.25 * h
        let stacked = abs(a.midX - b.midX) < 0.5 * h && !leftAligned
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
    /// What changed recently, as clusters of nearby rects, each with when it began and last
    /// changed: a caret blinking in one place and a dialog in another are two changes, and the
    /// dialog settles while the caret keeps blinking.
    private var clusters: [(rect: CGRect, first: TimeInterval, last: TimeInterval)] = []
    private var columns = 0, rows = 0
    private var changedAt: [TimeInterval] = []

    /// A new framebuffer size: forget everything (it all redraws).
    func reset(size: CGSize) {
        lock.lock(); defer { lock.unlock() }
        columns = max(Int((size.width / Self.cell).rounded(.up)), 1)
        rows = max(Int((size.height / Self.cell).rounded(.up)), 1)
        changedAt = Array(repeating: 0, count: columns * rows)
        clusters = []
    }

    func record(_ rect: CGRect, at t: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        if let i = clusters.firstIndex(where: { $0.rect.insetBy(dx: -48, dy: -48).intersects(rect) }) {
            clusters[i].rect = clusters[i].rect.union(rect)
            clusters[i].last = t
        } else if clusters.count < 32 {
            clusters.append((rect, t, t))
        } else {
            let all = clusters.reduce(rect) { $0.union($1.rect) }
            clusters = [(all, clusters.map(\.first).min() ?? t, t)]
        }
        forCells(in: rect) { changedAt[$0] = t }
    }

    /// The areas that changed and have since gone quiet (a dialog finished drawing), each on its
    /// own, so a caret blinking elsewhere doesn't hold them back. Reported once; small ones (a
    /// caret, the clock) are dropped.
    /// - Parameter busyToo: also report big areas still changing (a dialog sliding in, a video):
    ///   for a look that can't wait.
    func settledAreas(at t: TimeInterval, quiet: TimeInterval = 0.35, minSize: CGSize = CGSize(width: 150, height: 60),
                      busyToo: Bool = false) -> [CGRect] {
        lock.lock(); defer { lock.unlock() }
        func big(_ r: CGRect) -> Bool { r.width >= minSize.width && r.height >= minSize.height }
        var taken: [CGRect] = []
        var kept: [(rect: CGRect, first: TimeInterval, last: TimeInterval)] = []
        for c in clusters {
            if t - c.last >= quiet || (busyToo && big(c.rect)) { taken.append(c.rect) } else { kept.append(c) }
        }
        clusters = kept
        var merged: [CGRect] = []
        for c in taken {
            var c = c
            // Clusters that grew into each other are one area.
            while let i = merged.firstIndex(where: { $0.insetBy(dx: -48, dy: -48).intersects(c) }) {
                c = c.union(merged.remove(at: i))
            }
            merged.append(c)
        }
        return merged.filter(big)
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
    struct Result: @unchecked Sendable {
        let popup: Popup?
        /// The dialog as it looked, for the card. Kept in memory only, while it's offered.
        let picture: CGImage?
        /// The Mac's lock screen is showing (nil: this part of the screen can't tell).
        let locked: Bool?
        /// Every line of text read, for checking a dialog is still the one read before.
        var lines: [String] = []
    }

    /// - Parameters:
    ///   - image: the part of the framebuffer at `origin` (pixels).
    ///   - recent: where the screen just changed, in framebuffer pixels.
    static func read(_ image: CGImage, origin: CGPoint, screen: CGSize, recent: CGRect?) -> Result? {
        guard let results = recognize(image) else { return nil }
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
                var button = PopupButton(label: m.label, rect: rect, isDefault: isDefault(rect, in: image, origin: origin))
                button.signature = signature(of: button.faceRect, in: image, origin: origin)
                (button.face, button.backdrop) = colours(around: rect, in: image, origin: origin)
                buttons.append(button)
            }
        }
        let area = CGRect(origin: origin, size: CGSize(width: w, height: h))
        let locked = PopupScout.lockScreen(lines: lines, area: area, screen: screen)
        guard let popup = PopupScout.popup(buttons: buttons, lines: lines, recent: recent, screen: screen) else {
            return Result(popup: nil, picture: nil, locked: locked, lines: lines.map(\.text))
        }
        return Result(popup: popup, picture: copy(of: popup.region, in: image, origin: origin), locked: locked,
                      lines: lines.map(\.text))
    }

    /// The lines of text in an image of part of the framebuffer at `origin`, in framebuffer
    /// pixels. nil if recognition failed.
    static func lines(in image: CGImage, origin: CGPoint) -> [PopupScout.Line]? {
        guard let results = recognize(image) else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return results.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox
            return .init(text: text, rect: CGRect(x: origin.x + box.minX * w, y: origin.y + (1 - box.maxY) * h,
                                                  width: box.width * w, height: box.height * h))
        }
    }

    private static func recognize(_ image: CGImage) -> [VNRecognizedTextObservation]? {
        // Big areas (a whole 5K screen) are read at half size: dialog text stays legible.
        let factor: CGFloat = image.width * image.height > 6_000_000 ? 0.5 : 1
        let source = factor < 1 ? scaled(image, by: factor) ?? image : image
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: source, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        return request.results
    }

    /// A hash of the pixels in `rect` (framebuffer pixels), from an image of the framebuffer at
    /// `origin`. 0 if the rect isn't in the image.
    static func signature(of rect: CGRect, in image: CGImage, origin: CGPoint) -> UInt64 {
        let r = rect.offsetBy(dx: -origin.x, dy: -origin.y).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isNull, r.width >= 1, r.height >= 1, let crop = image.cropping(to: r) else { return 0 }
        let cw = crop.width, ch = crop.height
        var px = [UInt8](repeating: 0, count: cw * ch * 4)
        let drawn = px.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: cw, height: ch))
            return true
        }
        guard drawn else { return 0 }
        var hash: UInt64 = 0xcbf29ce484222325   // FNV-1a
        for byte in px { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash == 0 ? 1 : hash
    }

    /// `rect` (framebuffer pixels) copied out, so the big image it came from can go.
    private static func copy(of rect: CGRect, in image: CGImage, origin: CGPoint) -> CGImage? {
        let r = rect.offsetBy(dx: -origin.x, dy: -origin.y).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !r.isNull, r.width >= 1, r.height >= 1, let crop = image.cropping(to: r),
              let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return ctx.makeImage()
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

    /// The face beside the label (both sides alike, or nil) and the dialog above the button.
    private static func colours(around rect: CGRect, in image: CGImage, origin: CGPoint) -> (RGB?, RGB?) {
        func at(_ p: CGPoint) -> RGB? {
            pixel(at: CGPoint(x: p.x - origin.x, y: p.y - origin.y), in: image).map { RGB(r: $0.0, g: $0.1, b: $0.2) }
        }
        let gap = max(rect.height * 0.5, 3)
        let left = at(CGPoint(x: rect.minX - gap, y: rect.midY)), right = at(CGPoint(x: rect.maxX + gap, y: rect.midY))
        let face: RGB? = if let left, let right, abs(left.luma - right.luma) <= 12 { left } else { nil }
        // A strip, not one pixel: the median ignores a stray border or letter.
        let y = rect.minY - 1.6 * rect.height
        let strip = (0..<5).compactMap { i in at(CGPoint(x: rect.minX + rect.width * CGFloat(i) / 4, y: y)) }
        let backdrop = strip.count == 5 ? strip.sorted { $0.luma < $1.luma }[2] : nil
        return (face, backdrop)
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
