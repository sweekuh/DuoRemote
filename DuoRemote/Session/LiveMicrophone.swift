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

    init?(ports: [Port]) {
        guard !ports.isEmpty, ports.allSatisfy({ !$0.uid.isEmpty && !$0.kind.isEmpty }),
              Set(ports.map(\.uid)).count == ports.count else { return nil }
        self.ports = ports.sorted { $0.uid < $1.uid }
    }
}

nonisolated enum LiveMicAudioPolicy {
    static func routeStopReason(captured: LiveMicInputIdentity?, before: LiveMicInputIdentity?,
                                after: LiveMicInputIdentity?) -> LiveMicLifecycle.StopReason? {
        guard let captured, let before, let after else { return .audioRouteUnverified }
        return captured == after && before == after ? nil : .audioRouteChanged
    }

    static func configurationStopReason(captured: LiveMicInputIdentity?, after: LiveMicInputIdentity?,
                                        captureStarted: Bool, engineRunning: Bool) -> LiveMicLifecycle.StopReason? {
        if let reason = routeStopReason(captured: captured, before: captured, after: after) { return reason }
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

    enum StopReason: Equatable, Sendable {
        case explicitStop, audioInterruption, audioRouteChanged, audioRouteUnverified, audioConfigurationChanged
        case sessionEnded, controlLost, appInactive, appBackgrounded, macLocked, screenClosed
        case pairingRemoved, dictationStarted, eligibilityLost, permissionDenied, audioUnavailable
        case receiverNotReady, receiverMessageUnexpected, receiverHandshakeTimedOut
        case remoteSocketClosed(code: Int), networkError(code: Int), unknown

        static func transport(closeCode: URLSessionWebSocketTask.CloseCode, error: (any Error)?) -> Self {
            if closeCode != .invalid { return .remoteSocketClosed(code: closeCode.rawValue) }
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
            case .audioRouteUnverified: detail = "The iPhone microphone input could not be verified."
            case .audioConfigurationChanged: detail = "The iPhone audio engine stopped."
            case .sessionEnded: detail = "The remote session ended."
            case .controlLost: detail = "Control was turned off."
            case .appInactive, .appBackgrounded: detail = "DuoComputer left the active screen."
            case .macLocked: detail = "The Mac was locked."
            case .screenClosed: detail = "The remote screen was closed."
            case .pairingRemoved: detail = "The saved receiver was removed."
            case .dictationStarted: detail = "Dictation was selected."
            case .eligibilityLost: detail = "This session is no longer eligible for Live Mic."
            case .permissionDenied: detail = "Microphone permission was not granted."
            case .audioUnavailable: detail = "The iPhone microphone could not start."
            case .receiverNotReady: detail = "The receiver did not report ready."
            case .receiverMessageUnexpected: detail = "The receiver sent an unexpected response."
            case .receiverHandshakeTimedOut: detail = "The receiver did not answer in time."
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

@Observable final class LiveMicrophone {
    typealias State = LiveMicLifecycle.State
    typealias StopReason = LiveMicLifecycle.StopReason

    private var lifecycle = LiveMicLifecycle()
    var state: State { lifecycle.state }
    var isOn: Bool { lifecycle.isOn }
    var hasSession: Bool { isOn || state == .muted }
    private(set) var intentGeneration = 0
    var lastStopReason: StopReason? { lifecycle.lastStopReason }
    private var stopNoticeDismissed = false
    var stopNotice: String? {
        guard !hasSession, !stopNoticeDismissed else { return nil }
        if let notice = lastStopReason?.notice { return notice }
        if case let .failed(message) = state { return message }
        return nil
    }

    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var closed: Task<Void, Never>?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var sink: AsyncStream<TimedMicFrame>.Continuation?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var audioSessionActive = false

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
        run = Task { [weak self] in await self?.run(destination, current: current, stillAllowed: stillAllowed, mayCapture: mayCapture) }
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
        guard allowed else { end(.failed("The microphone link must reach this Mac over Tailscale."), reason: .eligibilityLost, current: current); return }

        guard await recordingPermission() else {
            if isCurrent(current) { end(.failed("Allow microphone access in iPhone Settings."), reason: .permissionDenied, current: current) }
            return
        }
        guard isCurrent(current) else { return }
        let routeStillAllowed = await stillAllowed()
        guard isCurrent(current) else { return }
        guard routeStillAllowed else { end(.failed("The microphone link must reach this Mac over Tailscale."), reason: .eligibilityLost, current: current); return }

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
                                        reason: .transport(closeCode: socket.closeCode, error: socket.error), current: current) }
            return
        }

        do {
            // Upgrade is not readiness: a renderer without a working input sink must not turn on our mic.
            guard case .string("ready") = try await socket.receive(), isCurrent(current) else {
                if isCurrent(current) { end(.failed("The Mac’s live microphone receiver isn’t ready."), reason: .receiverNotReady, current: current) }
                return
            }
            guard mayCapture() else { end(.off, reason: .eligibilityLost, current: current); return }
            // A hardware tap may deliver several frames in one callback. Keep one short burst,
            // never a growing queue when the socket cannot keep up.
            let (frames, sink) = AsyncStream.makeStream(of: TimedMicFrame.self, bufferingPolicy: .bufferingNewest(6))
            self.sink = sink
            do {
                try startAudio(feeding: sink, current: current)
            } catch {
                let reason = (error as? CaptureError)?.stopReason ?? .audioUnavailable
                end(.failed("Live microphone stopped. Tap to start again."), reason: reason, current: current)
                return
            }
            watchdog?.cancel()
            watchdog = nil
            guard isCurrent(current), lifecycle.markLive(current) else { return }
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
            for await frame in frames {
                guard isCurrent(current) else { return }
                if frame.isFresh { try await socket.send(.data(frame.bytes)) }
            }
        } catch {
            if isCurrent(current) { end(.failed("Live microphone stopped. Tap to start again."),
                                        reason: .transport(closeCode: socket.closeCode, error: error), current: current) }
        }
    }

    private func isCurrent(_ current: Int) -> Bool { lifecycle.isCurrent(current) && !Task.isCancelled }

    nonisolated private static func inputIdentity(_ route: AVAudioSessionRouteDescription) -> LiveMicInputIdentity? {
        LiveMicInputIdentity(ports: route.inputs.map {
            .init(uid: $0.uid, kind: $0.portType.rawValue, dataSourceID: $0.selectedDataSource?.dataSourceID.intValue)
        })
    }

    private func startAudio(feeding sink: AsyncStream<TimedMicFrame>.Continuation, current: Int) throws {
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
        try audio.setCategory(.record, mode: .measurement)
        try audio.setPreferredIOBufferDuration(0.02)
        try audio.setActive(true)
        audioSessionActive = true
        guard let capturedInput = Self.inputIdentity(audio.currentRoute) else {
            throw CaptureError.route(.audioRouteUnverified)
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let from = node.outputFormat(forBus: 0)
        guard let converter = MicConverter(from: from) else { throw CaptureError.unavailable }
        node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(max(1, min(4096, from.sampleRate / 50))),
                        format: from) { @Sendable buffer, _ in converter.receive(buffer, feeding: sink) }
        self.engine = engine
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: audio, queue: .main) { [weak self] notification in
                let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                MainActor.assumeIsolated {
                    guard let self, self.lifecycle.isCurrent(current),
                          let reason = LiveMicAudioPolicy.interruptionStopReason(type: type) else { return }
                    self.end(.off, reason: reason, current: current)
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: audio, queue: .main) { [weak self] notification in
                let previous = (notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)
                    .flatMap(Self.inputIdentity)
                MainActor.assumeIsolated {
                    guard let self, self.lifecycle.isCurrent(current),
                          let reason = LiveMicAudioPolicy.routeStopReason(
                        captured: capturedInput, before: previous,
                        after: Self.inputIdentity(audio.currentRoute)
                    ) else { return }
                    self.end(.off, reason: reason, current: current)
                }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self, weak engine] _ in
                MainActor.assumeIsolated {
                    guard let self, self.lifecycle.isCurrent(current),
                          let reason = LiveMicAudioPolicy.configurationStopReason(
                        captured: capturedInput, after: Self.inputIdentity(audio.currentRoute),
                        captureStarted: self.state == .live,
                        engineRunning: engine?.isRunning == true
                    ) else { return }
                    self.end(.off, reason: reason, current: current)
                }
            },
        ]
        engine.prepare()
        try engine.start()
        guard engine.isRunning else { throw CaptureError.unavailable }
        if let reason = LiveMicAudioPolicy.routeStopReason(
            captured: capturedInput, before: capturedInput, after: Self.inputIdentity(audio.currentRoute)
        ) { throw CaptureError.route(reason) }
    }

    private func end(_ next: State, reason: StopReason, current: Int? = nil) {
        guard lifecycle.end(next, reason: reason, attempt: current) else { return }
        stopNoticeDismissed = false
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
        if audioSessionActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        audioSessionActive = false
    }

    private enum CaptureError: Error {
        case unavailable, route(StopReason)

        var stopReason: StopReason {
            switch self {
            case .unavailable: .audioUnavailable
            case let .route(reason): reason
            }
        }
    }
}
