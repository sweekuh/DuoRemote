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
    /// A hidden password went in with Return: the screen closes the box (the dialog is answered)
    /// and keeps hidden entry and the automatic opening ready for a retry.
    var onPasswordSent: () -> Void = {}
    @FocusState private var focused: Bool
    @State private var hiddenFocused = false
    @State private var token = UUID()
    @State private var checkingTarget = false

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
                    HiddenField(text: $text, focused: $hiddenFocused,
                                placeholder: session.canSendInput ? "Typing hidden · Show to see it" : "Observing · tap Control to send") {
                        send(pressReturn: true)
                    }
                    .privacySensitive()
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
                DispatchQueue.main.async { focus() }   // the field was replaced
            } label: {
                Label(secure ? "Show" : "Hide", systemImage: secure ? "eye" : "eye.slash")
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
        .onAppear {
            focus()
            // The key bar's Return sends what's waiting here, rather than an empty Return.
            session.composeReturn = (token, {
                guard !text.isEmpty else { return false }
                send(pressReturn: true)
                return true
            })
        }
        .onDisappear { if session.composeReturn?.owner == token { session.composeReturn = nil } }
        .onChange(of: session.composePastes) { _, _ in clear() }
    }

    private func focus() {
        if secure { hiddenFocused = true } else { focused = true }
    }

    private func send(pressReturn: Bool) {
        // A password goes exactly as typed or filled; anything else as a Mac keyboard types it.
        let out = secure ? text : ComposeInput.straightened(text)
        // Any line break (\n, \r or both) makes it several lines; breaks at the ends are dropped.
        let lines = KeyMapping.pasteLines(out)
        if lines.count > 1 {
            // Several lines: confirmed first, typed with Shift-Return between them, and Return is
            // never pressed. The box clears once the paste is confirmed.
            guard session.canSendInput else { session.noteBlockedInput(); return }
            session.requestComposePaste(out)
            return
        }
        let line = lines.first ?? ""
        guard !line.isEmpty || pressReturn else { return }
        if !line.isEmpty, let target = session.passwordEntryTarget {
            // Opened for a dialog (or the lock screen): only into that, still there and in front.
            guard !checkingTarget else { return }
            checkingTarget = true
            let sent = text
            Task {
                let problem = await session.passwordEntryProblem()
                checkingTarget = false
                if let problem {
                    session.showToast(problem, symbol: "xmark.circle")
                    return
                }
                // Closed, retargeted or edited meanwhile: nothing goes.
                guard isShown, session.passwordEntryTarget == target, text == sent else { return }
                type(line, pressReturn: pressReturn)
            }
            return
        }
        type(line, pressReturn: pressReturn)
    }

    private func type(_ line: String, pressReturn: Bool) {
        // Not sent (observing): keep the text so it can be sent once controlling.
        guard session.typeRaw(pressReturn ? line + "\n" : line) else { return }
        if secure && pressReturn {
            text = ""
            onPasswordSent()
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
            focus()
        }
    }
}

/// Hidden entry on a UIKit field that applies every edit itself. A plain secure field empties
/// itself on the first keystroke after it regains focus (after Show/Hide, a fold, another app),
/// which would wipe a half-typed password. It offers iOS Passwords (the key above the keyboard),
/// so the Mac's password is one tap, without leaving the app and the session. No autocorrect,
/// prediction or smart punctuation: nothing typed here is learned.
private struct HiddenField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let onReturn: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.isSecureTextEntry = true
        field.textContentType = .password
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.returnKeyType = .send
        field.enablesReturnKeyAutomatically = true
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        // Passwords AutoFill may set the text without asking the delegate.
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
        field.placeholder = placeholder
        if focused, !field.isFirstResponder {
            DispatchQueue.main.async { field.becomeFirstResponder() }
        } else if !focused, field.isFirstResponder {
            DispatchQueue.main.async { field.resignFirstResponder() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: HiddenField
        init(parent: HiddenField) { self.parent = parent }

        func textField(_ field: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            let current = field.text ?? ""
            guard let r = Range(range, in: current) else { return false }
            let new = current.replacingCharacters(in: r, with: string)
            field.text = new
            parent.text = new
            return false
        }

        @objc func changed(_ field: UITextField) {
            let new = field.text ?? ""
            if parent.text != new { parent.text = new }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onReturn()
            // Sent: clear what's shown now, not on the next update.
            if parent.text.isEmpty { field.text = "" }
            return false
        }

        func textFieldDidBeginEditing(_ field: UITextField) { if !parent.focused { parent.focused = true } }
        func textFieldDidEndEditing(_ field: UITextField) { if parent.focused { parent.focused = false } }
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
