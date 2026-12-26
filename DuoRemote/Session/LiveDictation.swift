import AVFAudio
import Speech
import UIKit

/// Types on the Mac as you speak. Speech becomes text on this device with Apple's on-device
/// model; each phrase is typed once it's final, and words still being worked out show only on
/// the phone. Audio isn't recorded or kept, and line breaks are typed as spaces, so dictation
/// never presses Return.
@Observable
final class LiveDictation {
    enum State: Equatable {
        case off
        /// Asking for the microphone, or getting the speech model ready.
        case starting
        case listening
        case failed(String)
    }

    private(set) var state: State = .off
    /// Heard but not final yet: shown on the phone, not typed.
    private(set) var hearing = ""

    var isOn: Bool { state == .starting || state == .listening }

    @ObservationIgnored private var permissionRequest: Int?
    var requestingPermission: Bool { isOn && permissionRequest == generation }

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var lastTyped: Character?
    /// Which start the running listener belongs to: an older one finishing never touches a newer one.
    @ObservationIgnored private var generation = 0
    /// The finishing run may still type what was said (Stop), or not (cancel).
    @ObservationIgnored private var finishingTypes = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// - Parameters:
    ///   - clear: looks at the Mac's screen before each phrase. False (a pop-up appeared) ends
    ///     dictation without typing more.
    ///   - type: types one phrase on the Mac. False (observing, a pop-up, disconnected) ends
    ///     dictation without typing more.
    func start(checking clear: @escaping () async -> Bool, typing type: @escaping (String) -> Bool) {
        guard !isOn else { return }
        run?.cancel()
        generation += 1
        finishingTypes = false
        state = .starting
        hearing = ""
        lastTyped = nil
        let current = generation
        run = Task { await listen(checking: clear, typing: type, generation: current) }
    }

    /// Stops listening. What was already said is still typed once it's final.
    func stop() {
        end(typingWhatWasSaid: true)
    }

    /// Stops listening and drops anything not typed yet (a pop-up appeared, control ended,
    /// the connection went).
    func cancel() {
        end(typingWhatWasSaid: false)
    }

    /// After `stop()`: waits for the last phrase, but not for long.
    func waitUntilTyped() async {
        for _ in 0..<40 where run != nil { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func clearFailure() {
        if case .failed = state { state = .off }
    }

    private func end(typingWhatWasSaid: Bool, notice: String? = nil) {
        // Stop can leave a final transcript in flight even though capture is off.
        // A later cancellation must revoke that pending text as well.
        guard isOn || (finishingTypes && !typingWhatWasSaid) else { return }
        // When only the last phrase was pending, a notice already showing stays up.
        if isOn {
            stopAudio()
            state = notice.map(State.failed) ?? .off
        }
        hearing = ""
        let analyzer = self.analyzer
        self.analyzer = nil
        if typingWhatWasSaid, let analyzer {
            finishingTypes = true
            Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        } else {
            finishingTypes = false
            generation += 1
            run?.cancel()
            if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        }
    }

    private func listen(checking clear: @escaping () async -> Bool, typing type: @escaping (String) -> Bool,
                        generation current: Int) async {
        func live() -> Bool { generation == current }
        defer {
            if live() {
                if isOn { fail("Dictation stopped.") }
                finishingTypes = false
                run = nil
            }
        }
        guard live(), state == .starting else { return }
        if AVAudioApplication.shared.recordPermission == .undetermined { permissionRequest = current }
        let permitted = await AVAudioApplication.requestRecordPermission()
        if permissionRequest == current { permissionRequest = nil }
        guard permitted else {
            if live() { fail("Turn on the microphone for \(AppInfo.name) in Settings to dictate.") }
            return
        }
        guard live(), state == .starting else { return }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: DictationLanguage.current) else {
            if live() { fail("Dictation isn't available in your language.") }
            return
        }
        guard live(), state == .starting else { return }
        let transcriber = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                               reportingOptions: [.volatileResults, .frequentFinalization],
                                               attributeOptions: [])
        do {
            // The first time, iOS downloads the speech model for this language.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                guard live(), state == .starting else { return }
                try await request.downloadAndInstall()
            }
            guard live(), state == .starting else { return }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                if live() { fail("Dictation couldn't start.") }
                return
            }
            guard live(), state == .starting else { return }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            try await analyzer.prepareToAnalyze(in: format)
            guard live(), state == .starting else { return }
            guard UIApplication.shared.applicationState == .active else { cancel(); return }
            try await Microphone.activate()
            // Cancellation already queued deactivation. A second one could stop Live Mic.
            guard live(), state == .starting else { return }
            let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
            let engine = AVAudioEngine()
            try Microphone.start(engine, into: format, feeding: continuation)
            self.engine = engine
            self.input = continuation
            self.analyzer = analyzer
            watchForInterruptions(engine)
            try await analyzer.start(inputSequence: stream)
            // Stopped meanwhile: the loop below still types what was said, then ends.
            if live(), state == .starting { state = .listening }
            for try await result in transcriber.results {
                // Cancelled, or a newer start: nothing more from this run.
                guard live() else { break }
                let text = String(result.text.characters)
                guard result.isFinal else {
                    if isOn { hearing = text }
                    continue
                }
                if isOn { hearing = "" }
                guard isOn || finishingTypes else { break }
                let phrase = DictationText.phrase(text, after: lastTyped)
                guard !phrase.isEmpty else { continue }
                let safeToType = await clear()
                // A stale screen check must neither type nor cancel a newer session.
                guard live(), isOn || finishingTypes else { break }
                guard safeToType, type(phrase) else { cancel(); break }
                lastTyped = phrase.last
            }
        } catch {
            if live(), isOn { fail("Dictation stopped.") }
        }
    }

    /// Live Mic shares the iOS audio session. Drain any queued Dictate teardown first.
    static func waitForAudioRelease() async { await Microphone.drain() }

    /// A call, Siri, or a change of microphone (AirPods) stops the engine: end and say why, instead
    /// of showing "Listening" over a dead microphone. What was already said is still typed.
    private func watchForInterruptions(_ engine: AVAudioEngine) {
        let centre = NotificationCenter.default
        let current = generation
        observers = [
            centre.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
                let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                MainActor.assumeIsolated {
                    guard let self, self.generation == current,
                          let notice = DictationAudioPolicy.interruptionNotice(type: type) else { return }
                    self.end(typingWhatWasSaid: true, notice: notice)
                }
            },
            centre.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self, weak engine] _ in
                MainActor.assumeIsolated {
                    guard let self, self.generation == current,
                          let notice = DictationAudioPolicy.configurationNotice(engineRunning: engine?.isRunning == true)
                    else { return }
                    self.end(typingWhatWasSaid: true, notice: notice)
                }
            },
        ]
    }

    private func fail(_ message: String) {
        stopAudio()
        analyzer = nil
        hearing = ""
        state = .failed(message)
    }

    private func stopAudio() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        input?.finish()
        input = nil
        Microphone.deactivate()
    }
}

/// Which audio events end dictation, and what the phone says when they do.
nonisolated enum DictationAudioPolicy {
    static func interruptionNotice(type: UInt?) -> String? {
        // The end of a call or Siri says nothing about a session started since.
        type == AVAudioSession.InterruptionType.ended.rawValue
            ? nil : "Another app or a call took the microphone. Tap Dictate to go on."
    }

    static func configurationNotice(engineRunning: Bool) -> String? {
        engineRunning ? nil : "The iPhone's audio changed, so dictation stopped. Tap Dictate to go on."
    }
}

/// Dictate's language: the phone's, or a second one chosen in Settings.
enum DictationLanguage {
    static let secondKey = "secondDictationLanguage"
    static let usesSecondKey = "usesSecondDictationLanguage"

    /// Empty = none.
    static var second: String { UserDefaults.standard.string(forKey: secondKey) ?? "" }
    static var usesSecond: Bool {
        get { !second.isEmpty && UserDefaults.standard.bool(forKey: usesSecondKey) }
        set { UserDefaults.standard.set(newValue, forKey: usesSecondKey) }
    }
    static var current: Locale { usesSecond ? Locale(identifier: second) : .current }

    /// "EN", for a small button.
    static func code(_ locale: Locale) -> String { (locale.language.languageCode?.identifier ?? "?").uppercased() }

    static func name(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}

/// What dictation types for one final phrase.
enum DictationText {
    /// Line breaks and tabs become spaces (dictation never presses Return), and a phrase that
    /// follows another gets a space before it, unless it starts with closing punctuation.
    static func phrase(_ text: String, after last: Character?) -> String {
        let flat = KeyMapping.normalizingLineBreaks(text)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return "" }
        guard let last, !last.isWhitespace, let first = flat.first, !".,!?;:)]}\u{2019}\u{201D}".contains(first) else { return flat }
        return " " + flat
    }
}

/// The microphone, off the main actor: the tap runs on the audio thread.
nonisolated private enum Microphone {
    struct Unavailable: Error {}

    /// The audio session can block for a moment, so it's switched on and off here, never on the
    /// main actor, one at a time and in order: a Stop's switch-off can't land after the next
    /// Start's switch-on.
    private static let queue = DispatchQueue(label: "Microphone", qos: .userInitiated)

    static func drain() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }

    // Submit activation before a main-actor Stop can enqueue deactivation.
    @MainActor static func activate() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async {
                done.resume(with: Result {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.record, mode: .measurement, options: .duckOthers)
                    try session.setActive(true, options: .notifyOthersOnDeactivation)
                })
            }
        }
    }

    static func deactivate() {
        queue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    static func start(_ engine: AVAudioEngine, into format: AVAudioFormat,
                      feeding input: AsyncStream<AnalyzerInput>.Continuation) throws {
        let node = engine.inputNode
        let natural = node.outputFormat(forBus: 0)
        guard natural.channelCount > 0, let converter = Converter(from: natural, to: format) else { throw Unavailable() }
        node.installTap(onBus: 0, bufferSize: 4096, format: natural) { buffer, _ in
            if let converted = converter.convert(buffer) { input.yield(AnalyzerInput(buffer: converted)) }
        }
        engine.prepare()
        try engine.start()
    }

    /// Only ever used from the audio thread's tap.
    final class Converter: @unchecked Sendable {
        private let converter: AVAudioConverter
        private let format: AVAudioFormat

        init?(from natural: AVAudioFormat, to format: AVAudioFormat) {
            guard let converter = AVAudioConverter(from: natural, to: format) else { return nil }
            self.converter = converter
            self.format = format
        }

        func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
            let fed = Fed()
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, outStatus in
                if fed.done {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed.done = true
                outStatus.pointee = .haveData
                return buffer
            }
            return status == .error || out.frameLength == 0 ? nil : out
        }

        private final class Fed: @unchecked Sendable { var done = false }
    }
}
