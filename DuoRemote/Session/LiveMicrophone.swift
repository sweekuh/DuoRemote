@preconcurrency import AVFAudio
import Foundation
import Observation

nonisolated struct LiveMicDestination: Codable, Equatable, Sendable {
    static let path = "/v1/live-mic"
    let endpoint: URL
    let token: String

    static func receiverURL(_ address: String) -> URL? {
        guard let c = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "wss", c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, c.percentEncodedPath == Self.path,
              let host = c.host?.lowercased(), Tailnet.isMagicDNSName(host),
              !host.hasSuffix("."), host.utf8.allSatisfy({
                  (97...122).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 45
              }),
              host.split(separator: ".").count >= 4,
              c.port.map({ (1...65_535).contains($0) }) ?? true else { return nil }
        return c.url
    }

    static func suggestedAddress(hostname: String, configuredHost: String?) -> String {
        let host = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let configured = configuredHost?.lowercased()
        let candidate = configured?.split(separator: ".").first.map(String.init) == host ? configured ?? host : host
        return receiverURL("wss://\(candidate):9451\(path)")?.absoluteString ?? ""
    }

    init?(address: String, token: String) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoint = Self.receiverURL(address),
              (32...128).contains(token.utf8.count),
              token.utf8.allSatisfy({
                  (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                    || $0 == 45 || $0 == 95
              }) else { return nil }
        self.endpoint = endpoint
        self.token = token
    }

    func request() -> URLRequest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func key(for id: UUID) -> String { "live-mic:" + id.uuidString }
}

/// No certificate exceptions or redirects. A relay must not forward our bearer to another URL.
nonisolated private final class MicSocketDelegate: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate, Sendable {
    private let opened: AsyncStream<Bool>.Continuation
    init(opened: AsyncStream<Bool>.Continuation) { self.opened = opened }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) { opened.yield(true); opened.finish() }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) { end() }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) { end() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func end() {
        opened.finish()
    }
}

/// Groups converted mono PCM as 20 ms messages. The remainder never exceeds a single frame.
nonisolated struct LiveMicFramer {
    static let bytesPerFrame = 640
    private var remainder = Data()

    mutating func feed(_ data: Data, frame: (Data) -> Void) {
        remainder.append(data)
        var offset = 0
        while remainder.count - offset >= Self.bytesPerFrame {
            frame(remainder.subdata(in: offset..<(offset + Self.bytesPerFrame)))
            offset += Self.bytesPerFrame
        }
        remainder = remainder.subdata(in: offset..<remainder.count)
    }
}

/// Anchor to the audio clock so small scheduling delays don't compound. After a
/// stall, restart the cadence instead of flushing queued audio into the Mac's short buffer.
nonisolated struct LiveMicPacer {
    private var next: ContinuousClock.Instant?

    mutating func deadline(after send: ContinuousClock.Instant) -> ContinuousClock.Instant {
        let interval = Duration.milliseconds(20)
        let target = (next ?? send) + interval
        // Compensate for timer jitter by at most half a frame. Never send back-to-back.
        let deadline = target <= send ? send + interval : max(target, send + .milliseconds(10))
        next = deadline
        return deadline
    }
}

nonisolated private struct TimedMicFrame: Sendable {
    let bytes: Data
    let capturedAt = DispatchTime.now().uptimeNanoseconds

    var isFresh: Bool { DispatchTime.now().uptimeNanoseconds - capturedAt < 120_000_000 }
}

/// Only invoked by the engine's single audio tap, not the UI or network sender.
nonisolated private final class MicConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private var framer = LiveMicFramer()

    init?(from input: AVAudioFormat) {
        guard input.sampleRate > 0, input.channelCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: format) else { return nil }
        self.format = format
        self.converter = converter
    }

    func receive(_ input: AVAudioPCMBuffer, feeding sink: AsyncStream<TimedMicFrame>.Continuation) {
        let samples = ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate) + 32
        guard samples > 0, samples <= 16_384,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples)) else { return }
        // AVAudioConverter calls this synchronously on this audio tap.
        let supply = InputSupply(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in supply.next(status) }
        guard status != .error, error == nil, output.frameLength > 0,
              let pcm = output.int16ChannelData?[0] else { return }
        let bytes = Data(bytes: pcm, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
        framer.feed(bytes) { sink.yield(TimedMicFrame(bytes: $0)) }
    }

    private final class InputSupply: @unchecked Sendable {
        private var input: AVAudioPCMBuffer?
        init(_ input: AVAudioPCMBuffer) { self.input = input }
        func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            guard let input else { status.pointee = .noDataNow; return nil }
            self.input = nil
            status.pointee = .haveData
            return input
        }
    }
}

/// Compared only in memory during the explicit capture attempt; never logged or persisted.
nonisolated struct LiveMicInputIdentity: Equatable, Sendable {
    struct Port: Equatable, Sendable {
        let uid: String
        let kind: String
        let dataSourceID: Int?
    }

    let ports: [Port]

    var isSingleBuiltInMic: Bool {
        ports.count == 1 && ports[0].kind == AVAudioSession.Port.builtInMic.rawValue
    }

    init?(ports: [Port]) {
        guard !ports.isEmpty, ports.allSatisfy({ !$0.uid.isEmpty && !$0.kind.isEmpty }),
              Set(ports.map(\.uid)).count == ports.count else { return nil }
        self.ports = ports.sorted { $0.uid < $1.uid }
    }
}

/// Decides whether captured audio may leave the phone. iOS can report a route change without saying
/// what came before, and a running engine doesn't prove the microphone stayed the same. So each
/// batch is sent only after the input is read again, and audio around such a report is dropped.
nonisolated struct LiveMicInputGuard {
    enum Verdict: Equatable { case send, drop, stop(LiveMicLifecycle.StopReason) }

    /// Covers a whole tap buffer that may have started before the report, in nanoseconds.
    static let hold: UInt64 = 150_000_000
    /// How long iOS may name no input while it reconfigures. Below the receiver's 1.5 s cutoff.
    static let patience: UInt64 = 500_000_000

    let captured: LiveMicInputIdentity
    private var checkedAt: UInt64?
    private var heldUntil: UInt64 = 0
    private var unknownSince: UInt64?

    init(captured: LiveMicInputIdentity) { self.captured = captured }

    mutating func routeUnexplained(at now: UInt64) { heldUntil = max(heldUntil, now + Self.hold) }

    /// Frames from one tap buffer share a check; `current` is read only for audio newer than it.
    mutating func verdict(capturedAt: UInt64, now: UInt64, current: () -> LiveMicInputIdentity?) -> Verdict {
        if checkedAt.map({ capturedAt > $0 }) ?? true {
            guard let input = current() else {
                let since = unknownSince ?? now
                unknownSince = since
                return now - since >= Self.patience ? .stop(.audioRouteUnverified(.running)) : .drop
            }
            guard input == captured else { return .stop(.audioRouteChanged) }
            if unknownSince != nil {
                unknownSince = nil
                routeUnexplained(at: now)
            }
            checkedAt = now
        }
        return capturedAt < heldUntil ? .drop : .send
    }
}

nonisolated enum LiveMicAudioPolicy {
    typealias StopReason = LiveMicLifecycle.StopReason

    static func startupInput(activated: [LiveMicInputIdentity.Port], atNode: [LiveMicInputIdentity.Port])
        throws(StopReason) -> LiveMicInputIdentity {
        // An empty activation snapshot can settle as the engine opens its input node.
        if activated.isEmpty {
            guard !atNode.isEmpty else { throw .audioRouteUnverified(.noInput) }
            guard let input = LiveMicInputIdentity(ports: atNode), input.isSingleBuiltInMic else {
                throw .audioRouteUnverified(.activation)
            }
            return input
        }
        guard let input = LiveMicInputIdentity(ports: activated) else { throw .audioRouteUnverified(.activation) }
        if let reason = inputStopReason(captured: input, after: LiveMicInputIdentity(ports: atNode), check: .activation) {
            throw reason
        }
        return input
    }

    /// A reopened link may only carry the microphone this start began with.
    static func resumeStopReason(began: LiveMicInputIdentity?, now: LiveMicInputIdentity) -> StopReason? {
        began == nil || began == now ? nil : .audioRouteChanged
    }

    static func inputStopReason(captured: LiveMicInputIdentity, after: LiveMicInputIdentity?,
                                check: LiveMicLifecycle.InputCheck) -> StopReason? {
        guard let after else { return .audioRouteUnverified(check) }
        return captured == after ? nil : .audioRouteChanged
    }

    static func routeStopReason(captured: LiveMicInputIdentity?, before: [LiveMicInputIdentity.Port]?,
                                after: LiveMicInputIdentity?, event: AVAudioSession.RouteChangeReason? = nil,
                                settlingBeforeStart: Bool = false, engineRunning: Bool = false) -> StopReason? {
        guard let captured else { return .audioRouteUnverified(.activation) }
        if let reason = inputStopReason(captured: captured, after: after, check: .current) { return reason }
        // Activating .record can report a prior output-only route. Before the engine starts,
        // verify the built-in input again at both engine boundaries instead of inferring a switch.
        // Later, iOS can still send these two events without history. Carry on, but only because
        // LiveMicInputGuard drops the audio around them and checks the input before each send.
        if settlingBeforeStart || engineRunning, captured.isSingleBuiltInMic, before?.isEmpty != false,
           event == .categoryChange || event == .routeConfigurationChange { return nil }
        // The current input can match after a switch away and back. A reason alone cannot prove continuity.
        guard let before else { return .audioRouteUnverified(.previous(.unavailable, event)) }
        guard let previous = LiveMicInputIdentity(ports: before) else {
            return .audioRouteUnverified(.previous(before.isEmpty ? .empty : .ambiguous, event))
        }
        return previous == captured ? nil : .audioRouteChanged
    }

    static func configurationStopReason(captured: LiveMicInputIdentity, ports: [LiveMicInputIdentity.Port],
                                        captureStarted: Bool, engineRunning: Bool) -> StopReason? {
        // Only defer an empty preparation snapshot. Both engine boundaries still require a match.
        if !captureStarted && !engineRunning && ports.isEmpty && captured.isSingleBuiltInMic { return nil }
        if let reason = inputStopReason(captured: captured, after: LiveMicInputIdentity(ports: ports),
                                        check: captureStarted ? .running : .preparing) { return reason }
        return captureStarted && !engineRunning ? .audioConfigurationChanged : nil
    }

    static func interruptionStopReason(type: UInt?) -> LiveMicLifecycle.StopReason? {
        switch type {
        case AVAudioSession.InterruptionType.ended.rawValue: nil
        case AVAudioSession.InterruptionType.began.rawValue: .audioInterruption
        default: .unknown
        }
    }
}

/// Attempt-scoped metadata only; never audio, endpoints, or remote error text.
nonisolated struct LiveMicLifecycle {
    enum State: Equatable {
        case off, connecting, live, muted, failed(String)
    }

    private(set) var state: State = .off
    var isOn: Bool { state == .connecting || state == .live }
    private(set) var lastStopReason: StopReason?
    private(set) var generation = 0

    enum PreviousInputIssue: String, Sendable {
        case unavailable = "The previous audio route was unavailable."
        case empty = "The previous audio route listed no inputs."
        case ambiguous = "The previous microphone identity was ambiguous."

        func detail(for event: AVAudioSession.RouteChangeReason?) -> String {
            let label: String
            switch event {
            case .categoryChange: label = "Audio category changed"
            case .routeConfigurationChange: label = "Route configuration changed"
            case .newDeviceAvailable: label = "New audio device available"
            case .oldDeviceUnavailable: label = "Prior audio device unavailable"
            case .override: label = "Audio route overridden"
            case .wakeFromSleep: label = "Phone woke from sleep"
            case .noSuitableRouteForCategory: label = "No suitable audio route"
            case .unknown: label = "Route cause unknown"
            case nil: label = "Route reason unavailable"
            @unknown default: label = "Route cause unknown"
            }
            return rawValue + " " + label + "."
        }
    }

    enum InputCheck: Equatable, Sendable {
        case noInput, activation, preparing, prepared, started, current, running
        case previous(PreviousInputIssue, AVAudioSession.RouteChangeReason?)
    }

    enum StopReason: Error, Equatable, Sendable {
        case explicitStop, audioInterruption, audioRouteChanged, audioRouteUnverified(InputCheck), audioConfigurationChanged
        case sessionEnded, controlLost, appInactive, appBackgrounded, macLocked, screenClosed
        case pairingRemoved, dictationStarted, eligibilityLost, permissionDenied, audioUnavailable
        case receiverNotReady, receiverMessageUnexpected, receiverHandshakeTimedOut
        case receiverUnauthorized, receiverBusy, receiverUnreachable, peerUnverified
        case activationFailed, invalidFormat, engineStartFailed
        case remoteSocketClosed(code: Int), networkError(code: Int), unknown

        static func openingFailure(status: Int?, closeCode: URLSessionWebSocketTask.CloseCode, error: (any Error)?) -> Self {
            switch status {
            case 401, 403: return .receiverUnauthorized
            case 409: return .receiverBusy
            default:
                let cause = transport(closeCode: closeCode, error: error)
                return cause == .unknown ? .receiverUnreachable : cause
            }
        }

        static func transport(closeCode: URLSessionWebSocketTask.CloseCode, error: (any Error)?) -> Self {
            if closeCode != .invalid { return .remoteSocketClosed(code: closeCode.rawValue) }
            // A socket that dies while in use often reports a plain POSIX error.
            if let error = error as NSError?, error.domain == NSPOSIXErrorDomain { return .networkError(code: error.code) }
            if let error = error as? URLError {
                switch error.code {
                case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                     .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed:
                    return .networkError(code: error.code.rawValue)
                default: break
                }
            }
            return .unknown
        }

        var notice: String? {
            let detail: String
            switch self {
            case .explicitStop: return nil
            case .audioInterruption: detail = "iPhone audio was interrupted."
            case .audioRouteChanged: detail = "The iPhone microphone input changed."
            case .audioRouteUnverified(.noInput): detail = "The iPhone reported no microphone input at startup."
            case .audioRouteUnverified(.activation): detail = "The iPhone couldn’t identify a stable microphone input at startup."
            case .audioRouteUnverified(.preparing): detail = "The iPhone couldn’t identify the mic while preparing audio."
            case .audioRouteUnverified(.prepared): detail = "The iPhone couldn’t identify the mic before the engine started."
            case .audioRouteUnverified(.started): detail = "The iPhone couldn’t identify the mic after the engine started."
            case let .audioRouteUnverified(.previous(issue, event)): detail = issue.detail(for: event)
            case .audioRouteUnverified(.current): detail = "The iPhone didn’t identify the current microphone input."
            case .audioRouteUnverified(.running): detail = "The iPhone couldn’t identify the mic during audio reconfiguration."
            case .audioConfigurationChanged: detail = "The iPhone audio engine stopped."
            case .sessionEnded: detail = "The remote session ended."
            case .controlLost: detail = "Control was turned off."
            case .appInactive, .appBackgrounded: detail = "\(AppInfo.name) is no longer active."
            case .macLocked: detail = "The Mac was locked."
            case .screenClosed: detail = "The remote screen was closed."
            case .pairingRemoved: detail = "The saved receiver was removed."
            case .dictationStarted: detail = "Dictation was selected."
            case .eligibilityLost: detail = "This session is no longer eligible for Live Mic."
            case .permissionDenied: detail = "Microphone permission was not granted."
            case .audioUnavailable: detail = "The iPhone microphone could not start."
            case .receiverUnauthorized: detail = "The receiver rejected access. Check the saved pairing token."
            case .receiverBusy: detail = "Another microphone connection is already using the receiver."
            case .receiverUnreachable: detail = "Couldn’t open the private microphone link. Check the receiver address and Tailscale."
            case .peerUnverified: detail = "The receiver couldn’t be verified as this Mac on Tailscale."
            case .activationFailed: detail = "iPhone audio couldn’t activate. End any call or other microphone use first."
            case .invalidFormat: detail = "The iPhone microphone didn’t supply a usable audio format."
            case .engineStartFailed: detail = "The iPhone audio engine couldn’t start."
            case .receiverNotReady: detail = "The receiver did not report ready."
            case .receiverMessageUnexpected: detail = "The receiver sent an unexpected response."
            case .receiverHandshakeTimedOut: detail = "The receiver did not answer in time."
            case .remoteSocketClosed(code: 1008): detail = "The receiver timed out waiting for audio or Mac output, or reached its session limit."
            case .remoteSocketClosed(code: 1011): detail = "The Mac’s audio output was unavailable."
            case .remoteSocketClosed(code: 1003): detail = "The receiver rejected the audio format."
            case .remoteSocketClosed(code: 1013): detail = "The receiver is busy."
            case .remoteSocketClosed: detail = "The receiver connection closed."
            case .networkError: detail = "The microphone link reported a network error."
            case .unknown: detail = "The cause is unknown."
            }
            return "Live Mic stopped. " + detail + " Open Voice to start again."
        }
    }

    mutating func begin() -> Int? {
        guard !isOn else { return nil }
        generation += 1
        lastStopReason = nil
        state = .connecting
        return generation
    }

    func isCurrent(_ attempt: Int) -> Bool { isOn && attempt == generation }

    @discardableResult
    mutating func markLive(_ attempt: Int) -> Bool {
        guard isCurrent(attempt) else { return false }
        state = .live
        return true
    }

    /// Replaces a dropped attempt with a fresh one, so late callbacks from the old one are ignored.
    mutating func resume(from attempt: Int) -> Int? {
        guard isCurrent(attempt) else { return nil }
        generation += 1
        state = .connecting
        return generation
    }

    /// The first stop wins. Repeated teardown may dismiss an error, but keeps its cause.
    mutating func end(_ next: State, reason: StopReason, attempt: Int? = nil) -> Bool {
        if let attempt, !isCurrent(attempt) { return false }
        guard isOn else {
            if next == .off { state = .off }
            return false
        }
        generation += 1
        lastStopReason = reason
        state = next
        return true
    }
}

/// Whether a link that dropped by itself should be opened again. Only after it has carried this
/// start's audio, only for causes that can pass, and only for a while.
nonisolated struct LiveMicRecovery {
    typealias StopReason = LiveMicLifecycle.StopReason

    static let patience = Duration.seconds(60)
    /// A link that keeps dropping sooner than this counts as one failure, so it can't flap forever.
    static let settled = Duration.seconds(10)

    private var liveSince: ContinuousClock.Instant?
    private var failingSince: ContinuousClock.Instant?
    private var tries = 0

    mutating func wentLive(at now: ContinuousClock.Instant) { liveSince = now }

    mutating func delay(after reason: StopReason, at now: ContinuousClock.Instant) -> Duration? {
        guard Self.canPass(reason), liveSince != nil || failingSince != nil else { return nil }
        if let liveSince, now - liveSince >= Self.settled {
            failingSince = nil
            tries = 0
        }
        liveSince = nil
        let since = failingSince ?? now
        failingSince = since
        guard now - since < Self.patience else { return nil }
        tries += 1
        return tries == 1 ? .milliseconds(300) : .seconds(min(tries - 1, 5))
    }

    /// Anything the user, the Mac's lock or iOS decided stays stopped.
    static func canPass(_ reason: StopReason) -> Bool {
        switch reason {
        case .remoteSocketClosed(code: 1003): false
        case .remoteSocketClosed, .networkError, .receiverBusy, .receiverUnreachable, .receiverNotReady,
             .receiverHandshakeTimedOut, .peerUnverified: true
        default: false
        }
    }
}

@Observable final class LiveMicrophone {
    typealias State = LiveMicLifecycle.State
    typealias StopReason = LiveMicLifecycle.StopReason

    private var lifecycle = LiveMicLifecycle()
    var state: State { lifecycle.state }
    var isOn: Bool { lifecycle.isOn }
    var hasSession: Bool { isOn || state == .muted }
    private(set) var hasSentAudio = false
    /// The link dropped and is being opened again; the phone's microphone is off meanwhile.
    private(set) var isResuming = false
    private(set) var intentGeneration = 0
    var lastStopReason: StopReason? { lifecycle.lastStopReason }
    private var stopNoticeDismissed = false
    var stopNotice: String? {
        guard !hasSession, !stopNoticeDismissed else { return nil }
        if let notice = lastStopReason?.notice { return notice }
        if case let .failed(message) = state { return message }
        return nil
    }

    private struct Request {
        let destination: LiveMicDestination
        let stillAllowed: () async -> Bool
        let mayCapture: () -> Bool
    }
    @ObservationIgnored private var request: Request?
    @ObservationIgnored private var recovery = LiveMicRecovery()
    @ObservationIgnored private var beganWith: LiveMicInputIdentity?
    @ObservationIgnored private var interruption: NSObjectProtocol?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var closed: Task<Void, Never>?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var sink: AsyncStream<TimedMicFrame>.Continuation?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var audioSessionActive = false
    @ObservationIgnored private var settlingAttempt: Int?
    @ObservationIgnored private var inputGuard: LiveMicInputGuard?

    init() {}

    #if DEBUG
    /// A loopback-only synthetic source for tests. Never compiled into an archive candidate.
    private struct SyntheticFixture {
        let endpoint: URL
        let start: (@escaping @MainActor (Data) -> Void) -> @MainActor () -> Void
    }
    @ObservationIgnored private var syntheticFixture: SyntheticFixture?
    @ObservationIgnored private var stopSyntheticCapture: (@MainActor () -> Void)?

    init?(syntheticEndpointForTesting endpoint: URL,
          capture: @escaping (@escaping @MainActor (Data) -> Void) -> @MainActor () -> Void) {
        guard let parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              parts.scheme == "ws", parts.host == "127.0.0.1", parts.path == LiveMicDestination.path,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let port = parts.port, (1...65_535).contains(port) else { return nil }
        syntheticFixture = SyntheticFixture(endpoint: endpoint, start: capture)
    }
    #endif

    func start(destination: LiveMicDestination, stillAllowed: @escaping () async -> Bool,
               mayCapture: @escaping () -> Bool) {
        guard let current = lifecycle.begin() else { return }
        stopNoticeDismissed = false
        recovery = LiveMicRecovery()
        let request = Request(destination: destination, stillAllowed: stillAllowed, mayCapture: mayCapture)
        self.request = request
        open(request, current: current)
    }

    private func open(_ request: Request, current: Int, after delay: Duration = .zero) {
        run = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.run(request.destination, current: current, stillAllowed: request.stillAllowed,
                            mayCapture: request.mayCapture)
        }
    }

    /// True if the drop is being recovered. Opening again repeats every route and token check.
    private func resume(after reason: StopReason, attempt: Int) -> Bool {
        guard let request, lifecycle.isCurrent(attempt),
              let delay = recovery.delay(after: reason, at: .now),
              let next = lifecycle.resume(from: attempt) else { return false }
        closeLink()
        isResuming = true
        open(request, current: next, after: delay)
        return true
    }

    func stop() { stop(reason: .explicitStop) }

    func stop(reason: StopReason) {
        intentGeneration += 1
        end(.off, reason: reason)
    }

    func mute() {
        guard state == .live else { return }
        intentGeneration += 1
        end(.muted, reason: .explicitStop)
    }

    func dismissStopNotice() {
        guard !isOn else { return }
        stop()
        stopNoticeDismissed = true
    }

    func preparePermissionForExplicitStart() async -> Bool { await recordingPermission() }

    private func recordingPermission() async -> Bool {
        #if DEBUG
        if syntheticFixture != nil { return true }
        #endif
        return await AVAudioApplication.requestRecordPermission()
    }

    private func socketRequest(_ destination: LiveMicDestination) -> URLRequest {
        var request = destination.request()
        #if DEBUG
        if let syntheticFixture { request.url = syntheticFixture.endpoint }
        #endif
        return request
    }

    private func run(_ destination: LiveMicDestination, current: Int, stillAllowed: () async -> Bool,
                     mayCapture: () -> Bool) async {
        guard isCurrent(current) else { return }
        let allowed = await stillAllowed()
        guard isCurrent(current) else { return }
        guard allowed else { endUnverified(current, mayCapture: mayCapture); return }

        guard await recordingPermission() else {
            if isCurrent(current) { end(.failed("Allow microphone access in iPhone Settings."), reason: .permissionDenied, current: current) }
            return
        }
        guard isCurrent(current) else { return }
        let routeStillAllowed = await stillAllowed()
        guard isCurrent(current) else { return }
        guard routeStillAllowed else { endUnverified(current, mayCapture: mayCapture); return }

        let (opening, openSignal) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        let delegate = MicSocketDelegate(opened: openSignal)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let socket = session.webSocketTask(with: socketRequest(destination))
        socket.maximumMessageSize = 640
        self.session = session
        self.socket = socket
        socket.resume()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, self.isCurrent(current) else { return }
            self.end(.failed("The Mac’s live microphone receiver didn’t answer."), reason: .receiverHandshakeTimedOut, current: current)
        }
        var connection = opening.makeAsyncIterator()
        guard await connection.next() == true, isCurrent(current) else {
            if isCurrent(current) { end(.failed("Couldn’t connect to the Mac’s microphone receiver."),
                                        reason: .openingFailure(status: (socket.response as? HTTPURLResponse)?.statusCode,
                                                                closeCode: socket.closeCode, error: socket.error), current: current) }
            return
        }

        do {
            // Upgrade is not readiness: a renderer without a working input sink must not turn on our mic.
            guard case .string("ready") = try await socket.receive(), isCurrent(current) else {
                if isCurrent(current) { end(.failed("The Mac’s live microphone receiver isn’t ready."), reason: .receiverNotReady, current: current) }
                return
            }
            guard mayCapture() else { end(.off, reason: .eligibilityLost, current: current); return }
            watchdog?.cancel()
            watchdog = nil
            closed = Task { [weak self] in
                // No application messages after ready. An unexpected message or an ended
                // receive both terminate the local mic, even if the sender is idle.
                let reason: StopReason
                do {
                    _ = try await socket.receive()
                    reason = .receiverMessageUnexpected
                } catch {
                    reason = .transport(closeCode: socket.closeCode, error: error)
                }
                guard !Task.isCancelled, let self, self.isCurrent(current) else { return }
                self.end(.failed("Live microphone disconnected. Tap to start again."), reason: reason, current: current)
            }
            // A hardware tap may deliver several frames in one callback. Keep one short burst,
            // never a growing queue when the socket cannot keep up.
            let (frames, sink) = AsyncStream.makeStream(of: TimedMicFrame.self, bufferingPolicy: .bufferingNewest(6))
            self.sink = sink
            do {
                try await startAudio(feeding: sink, current: current, mayCapture: mayCapture)
            } catch {
                let reason = (error as? StopReason) ?? .audioUnavailable
                end(.failed("Live microphone stopped. Tap to start again."), reason: reason, current: current)
                return
            }
            guard isCurrent(current), lifecycle.markLive(current) else { return }
            recovery.wentLive(at: .now)
            isResuming = false
            var pacer = LiveMicPacer()
            for await frame in frames {
                guard isCurrent(current) else { return }
                guard mayCapture() else { end(.off, reason: .eligibilityLost, current: current); return }
                guard frame.isFresh else { continue }
                switch inputVerdict(for: frame) {
                case .send: break
                case .drop: continue
                case let .stop(reason): end(.off, reason: reason, current: current); return
                }
                let next = pacer.deadline(after: .now)
                try await socket.send(.data(frame.bytes))
                guard isCurrent(current) else { return }
                if !hasSentAudio { hasSentAudio = true }
                try await Task.sleep(until: next, tolerance: .zero, clock: .continuous)
            }
        } catch {
            if isCurrent(current) { end(.failed("Live microphone stopped. Tap to start again."),
                                        reason: .transport(closeCode: socket.closeCode, error: error), current: current) }
        }
    }

    /// A lost route can come back; lost control or a locked Mac must not turn the mic on later.
    private func endUnverified(_ current: Int, mayCapture: () -> Bool) {
        end(.failed("The microphone link must reach this Mac over Tailscale."),
            reason: mayCapture() ? .peerUnverified : .eligibilityLost, current: current)
    }

    private func inputVerdict(for frame: TimedMicFrame) -> LiveMicInputGuard.Verdict {
        #if DEBUG
        if syntheticFixture != nil { return .send }
        #endif
        return inputGuard?.verdict(capturedAt: frame.capturedAt, now: DispatchTime.now().uptimeNanoseconds) {
            Self.inputIdentity(AVAudioSession.sharedInstance().currentRoute)
        } ?? .stop(.audioRouteUnverified(.running))
    }

    private func isCurrent(_ current: Int) -> Bool { lifecycle.isCurrent(current) && !Task.isCancelled }

    nonisolated private static func inputPorts(_ route: AVAudioSessionRouteDescription) -> [LiveMicInputIdentity.Port] {
        route.inputs.map {
            .init(uid: $0.uid, kind: $0.portType.rawValue, dataSourceID: $0.selectedDataSource?.dataSourceID.intValue)
        }
    }

    nonisolated private static func inputIdentity(_ route: AVAudioSessionRouteDescription) -> LiveMicInputIdentity? {
        LiveMicInputIdentity(ports: inputPorts(route))
    }

    private func startAudio(feeding sink: AsyncStream<TimedMicFrame>.Continuation, current: Int,
                            mayCapture: () -> Bool) async throws {
        #if DEBUG
        if let syntheticFixture {
            var framer = LiveMicFramer()
            stopSyntheticCapture = syntheticFixture.start { bytes in
                framer.feed(bytes) { sink.yield(TimedMicFrame(bytes: $0)) }
            }
            return
        }
        #endif
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.record, mode: .measurement)
            try audio.setPreferredIOBufferDuration(0.02)
            try audio.setActive(true)
        } catch { throw StopReason.activationFailed }
        audioSessionActive = true
        let center = NotificationCenter.default
        if interruption == nil {
            let intent = intentGeneration
            interruption = center.addObserver(forName: AVAudioSession.interruptionNotification, object: audio, queue: .main) { [weak self] notification in
                let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                MainActor.assumeIsolated {
                    guard let self, self.isOn, self.intentGeneration == intent,
                          let reason = LiveMicAudioPolicy.interruptionStopReason(type: type) else { return }
                    self.end(.off, reason: reason)
                }
            }
        }
        let activated = Self.inputPorts(audio.currentRoute)
        let engine = AVAudioEngine()
        let node = engine.inputNode
        var from = node.outputFormat(forBus: 0)
        var atNode = Self.inputPorts(audio.currentRoute)
        if activated.isEmpty && atNode.isEmpty {
            // There is no baseline yet. Allow one bounded read before installing any tap.
            try await Task.sleep(for: .milliseconds(150))
            guard isCurrent(current) else { throw CancellationError() }
            guard mayCapture() else { throw StopReason.eligibilityLost }
            from = node.outputFormat(forBus: 0)
            atNode = Self.inputPorts(audio.currentRoute)
        }
        let capturedInput = try LiveMicAudioPolicy.startupInput(activated: activated, atNode: atNode)
        if let reason = LiveMicAudioPolicy.resumeStopReason(began: beganWith, now: capturedInput) { throw reason }
        beganWith = capturedInput
        guard let converter = MicConverter(from: from) else { throw StopReason.invalidFormat }
        inputGuard = LiveMicInputGuard(captured: capturedInput)
        // AVAudioNode supports 100–400 ms taps. One minimum-size tap spans five wire frames.
        node.installTap(onBus: 0, bufferSize: AVAudioFrameCount((from.sampleRate / 10).rounded(.up)),
                        format: from) { @Sendable buffer, _ in converter.receive(buffer, feeding: sink) }
        self.engine = engine
        observers += [
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: audio, queue: .main) { [weak self] notification in
                let rawPrevious = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                let previous = (rawPrevious as? AVAudioSessionRouteDescription).map(Self.inputPorts)
                let malformed = rawPrevious != nil && previous == nil
                let event = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)
                    .flatMap { AVAudioSession.RouteChangeReason(rawValue: $0.uintValue) }
                MainActor.assumeIsolated {
                    guard let self, self.lifecycle.isCurrent(current) else { return }
                    let running = self.engine?.isRunning == true
                    guard let reason = LiveMicAudioPolicy.routeStopReason(
                        captured: capturedInput, before: previous,
                        after: Self.inputIdentity(audio.currentRoute), event: event,
                        settlingBeforeStart: !malformed && self.settlingAttempt == current && !running,
                        engineRunning: !malformed && running
                    ) else {
                        if previous?.isEmpty != false {
                            self.inputGuard?.routeUnexplained(at: DispatchTime.now().uptimeNanoseconds)
                        }
                        return
                    }
                    self.end(.off, reason: reason, current: current)
                }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self, weak engine] _ in
                MainActor.assumeIsolated {
                    guard let self, self.lifecycle.isCurrent(current),
                          let reason = LiveMicAudioPolicy.configurationStopReason(
                        captured: capturedInput, ports: Self.inputPorts(audio.currentRoute),
                        captureStarted: self.state == .live,
                        engineRunning: engine?.isRunning == true
                    ) else { return }
                    self.end(.off, reason: reason, current: current)
                }
            },
        ]
        if capturedInput.isSingleBuiltInMic { settlingAttempt = current }
        engine.prepare()
        guard isCurrent(current) else { throw CancellationError() }
        if settlingAttempt == current {
            // Drain activation callbacks on the main actor with the engine stopped. Keep this
            // well inside the receiver's 1.5 s first-frame deadline. No frames are sent here.
            try await Task.sleep(for: .milliseconds(250))
            guard isCurrent(current) else { throw CancellationError() }
            settlingAttempt = nil
        }
        guard mayCapture() else { throw StopReason.eligibilityLost }
        if let reason = LiveMicAudioPolicy.inputStopReason(
            captured: capturedInput, after: Self.inputIdentity(audio.currentRoute), check: .prepared
        ) { throw reason }
        do { try engine.start() } catch { throw StopReason.engineStartFailed }
        guard isCurrent(current) else {
            engine.stop()
            throw CancellationError()
        }
        guard engine.isRunning else { throw StopReason.engineStartFailed }
        if let reason = LiveMicAudioPolicy.inputStopReason(
            captured: capturedInput, after: Self.inputIdentity(audio.currentRoute), check: .started
        ) { throw reason }
    }

    private func end(_ next: State, reason: StopReason, current: Int? = nil) {
        if let current, resume(after: reason, attempt: current) { return }
        guard lifecycle.end(next, reason: reason, attempt: current) else { return }
        stopNoticeDismissed = false
        request = nil
        isResuming = false
        beganWith = nil
        closeLink()
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        if audioSessionActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        audioSessionActive = false
    }

    /// Stops capture and closes the socket. The audio session stays active for a reconnect, because
    /// iOS reports a call only to an active session, and a call must end this start.
    private func closeLink() {
        settlingAttempt = nil
        inputGuard = nil
        hasSentAudio = false
        run?.cancel(); run = nil
        watchdog?.cancel(); watchdog = nil
        closed?.cancel(); closed = nil
        sink?.finish(); sink = nil
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        session?.invalidateAndCancel(); session = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        #if DEBUG
        stopSyntheticCapture?()
        stopSyntheticCapture = nil
        #endif
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
    }
}
