import SwiftUI

/// A real iOS text field above the key bar: dictation, emoji, editing.
/// The keyboard's Return key types the text into the Mac and presses Return; the ↑ button types
/// it without Return. The box clears once the text is sent; while observing nothing is sent and
/// the text stays (the session screen says why). Hide switches to hidden entry for passwords.
/// Text with line breaks is never run: it goes through Paste to Mac's confirmation.
struct ComposeBox: View {
    let session: VNCSession
    @Binding var isShown: Bool
    /// Owned by the session screen, so a fold that swaps layouts mid-password keeps both.
    @Binding var text: String
    @Binding var secure: Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Button("Close", systemImage: "xmark") {
                withAnimation(.snappy) { isShown = false }
            }
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .contentShape(.rect)

            Group {
                if secure {
                    // No autocorrect, prediction, smart punctuation or Passwords autofill: nothing
                    // typed here is learned or suggested later.
                    SecureField(session.canSendInput ? "Password (hidden)" : "Observing · tap Control to send", text: $text)
                        .textContentType(nil)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .onSubmit { send(pressReturn: true) }
                } else {
                    TextField(session.canSendInput ? "Type or dictate…" : "Observing · tap Control to send",
                              text: $text, axis: .vertical)
                        .lineLimit(1...5)
                        // What goes to a Mac is mostly commands, names and passwords: type it as
                        // written, with no capital or correction added.
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: text) { old, new in
                            // The multi-line field inserts "\n" for the Return key: send + Return.
                            guard let kept = ComposeInput.withoutTypedReturn(old: old, new: new) else { return }
                            text = kept
                            send(pressReturn: true)
                        }
                }
            }
            .focused($focused)
            .submitLabel(.send)
            .padding(.vertical, 8)

            Button {
                secure.toggle()
                DispatchQueue.main.async { focused = true }   // the field was replaced
            } label: {
                Label(secure ? "Hidden" : "Hide", systemImage: secure ? "lock.fill" : "lock.open")
                    .labelStyle(.titleAndIcon)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Capsule().fill(secure ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .frame(height: 44)
            .contentShape(.rect)
            .accessibilityLabel(secure ? "Show typing" : "Hide typing, for passwords")

            Button("Send without Return", systemImage: "arrow.up.circle.fill") { send(pressReturn: false) }
                .labelStyle(.iconOnly)
                .font(.title2)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .disabled(text.isEmpty)
        }
        .padding(.horizontal, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 8)
        .onAppear { focused = true }
        .onChange(of: session.composePastes) { _, _ in clear() }
    }

    private func send(pressReturn: Bool) {
        let out = ComposeInput.straightened(text)
        guard !out.isEmpty || pressReturn else { return }
        if out.contains("\n") {
            // Several lines: confirmed first, typed with Shift-Return between them, and Return is
            // never pressed. The box clears once the paste is confirmed.
            guard session.canSendInput else { session.noteBlockedInput(); return }
            session.requestComposePaste(out)
            return
        }
        // Not sent (observing): keep the text so it can be sent once controlling.
        guard session.typeRaw(pressReturn ? out + "\n" : out) else { return }
        if secure && pressReturn {
            // A password went in with Return: the Mac's dialog is answered. Get out of its way.
            text = ""
            withAnimation(.snappy) { isShown = false }
            return
        }
        clear()
    }

    private func clear() {
        // Dictation keeps its own copy of the text and writes it back if the box is cleared
        // while it's still running. End it by dropping focus, clear, then refocus and clear again.
        focused = false
        text = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            text = ""
            focused = true
        }
    }
}

enum ComposeInput {
    /// The keyboard's Return key in the multi-line field adds one line break and nothing else:
    /// the text without it. nil for any other change (typing, pasting lines).
    static func withoutTypedReturn(old: String, new: String) -> String? {
        new.count == old.count + 1 && inserted(old: old, new: new) == "\n" ? old : nil
    }

    /// What an edit added between the unchanged start and end.
    static func inserted(old: String, new: String) -> String {
        let head = zip(old, new).prefix { $0 == $1 }.count
        let tail = zip(old.dropFirst(head).reversed(), new.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        return String(new.dropFirst(head).dropLast(tail))
    }

    /// Smart punctuation a keyboard or a paste may bring, as a Mac keyboard would type it:
    /// a password or a command with curly quotes or an em dash is wrong on the Mac.
    static func straightened(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "\u{201C}", "\u{201D}", "\u{201E}": out.append("\"")
            case "\u{2018}", "\u{2019}", "\u{201A}": out.append("'")
            case "\u{2014}": out.append("--")
            case "\u{2026}": out.append("...")
            default: out.append(c)
            }
        }
        return out
    }
}
