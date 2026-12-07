import AVFAudio
import Speech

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

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var lastTyped: Character?

    /// - Parameter type: types one phrase on the Mac. False (observing, disconnected) stops dictation.
    func start(typing type: @escaping (String) -> Bool) {
        guard !isOn else { return }
        run?.cancel()
        state = .starting
        hearing = ""
        lastTyped = nil
        run = Task { await listen(typing: type) }
    }

    /// Stops listening. What was already said is still typed once it's final.
    func stop() {
        guard isOn else { return }
        stopAudio()
        state = .off
        hearing = ""
        let analyzer = self.analyzer
        self.analyzer = nil
        if let analyzer {
            Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        } else {
            run?.cancel()
        }
    }

    func clearFailure() {
        if case .failed = state { state = .off }
    }

    private func listen(typing type: @escaping (String) -> Bool) async {
        guard await AVAudioApplication.requestRecordPermission() else {
            return fail("Turn on the microphone for \(AppInfo.name) in Settings to dictate.")
        }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: .current) else {
            return fail("Dictation isn't available in your language.")
        }
        let transcriber = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                               reportingOptions: [.volatileResults, .frequentFinalization],
                                               attributeOptions: [])
        do {
            // The first time, iOS downloads the speech model for this language.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            guard !Task.isCancelled, state == .starting else { return }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                return fail("Dictation couldn't start.")
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            try await analyzer.prepareToAnalyze(in: format)
            guard !Task.isCancelled, state == .starting else { return }
            let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
            let engine = AVAudioEngine()
            try Microphone.start(engine, into: format, feeding: continuation)
            self.engine = engine
            self.input = continuation
            self.analyzer = analyzer
            try await analyzer.start(inputSequence: stream)
            // Stopped meanwhile: the loop below still types what was said, then ends.
            if state == .starting { state = .listening }
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                guard result.isFinal else {
                    if isOn { hearing = text }
                    continue
                }
                hearing = ""
                let phrase = DictationText.phrase(text, after: lastTyped)
                guard !phrase.isEmpty else { continue }
                guard type(phrase) else { stop(); break }
                lastTyped = phrase.last
            }
        } catch {
            if !Task.isCancelled, isOn { fail("Dictation stopped.") }
        }
    }

    private func fail(_ message: String) {
        stopAudio()
        analyzer = nil
        hearing = ""
        state = .failed(message)
    }

    private func stopAudio() {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        input?.finish()
        input = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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

    static func start(_ engine: AVAudioEngine, into format: AVAudioFormat,
                      feeding input: AsyncStream<AnalyzerInput>.Continuation) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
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
