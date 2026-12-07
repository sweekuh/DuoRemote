import Foundation
import Network
import dnssd

/// Macs on this network with Screen Sharing on (Bonjour `_rfb._tcp`), for Add Mac. Looks only
/// while asked to, so iOS asks about local network access only then. Nothing is connected to:
/// each Mac's local hostname is looked up with Bonjour.
@Observable
final class NearbyMacs {
    struct Mac: Identifiable, Hashable {
        /// The name the Mac advertises (its Sharing name).
        let name: String
        /// Its local hostname, such as "Studio-Mac.local", once looked up.
        var hostname: String?
        var id: String { name }
    }

    private(set) var macs: [Mac] = []
    private(set) var looking = false
    /// Local network access is off for the app.
    private(set) var blocked = false

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var lookups: [String: HostLookup] = [:]

    func start() {
        guard browser == nil else { return }
        looking = true
        blocked = false
        let browser = NWBrowser(for: .bonjour(type: "_rfb._tcp", domain: nil), using: .tcp)
        // Started on the main queue, so these run there.
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.update(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        lookups.values.forEach { $0.cancel() }
        lookups = [:]
        looking = false
    }

    private func update(_ state: NWBrowser.State) {
        switch state {
        case .waiting(let error), .failed(let error):
            if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) { blocked = true }
        case .ready:
            blocked = false
        default:
            break
        }
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [Mac] = []
        for result in results {
            guard case .service(let name, let type, let domain, let interface) = result.endpoint else { continue }
            let known = macs.first { $0.name == name }
            found.append(Mac(name: name, hostname: known?.hostname))
            guard known?.hostname == nil, lookups[name] == nil else { continue }
            lookups[name] = HostLookup(name: name, type: type, domain: domain, interface: UInt32(interface?.index ?? 0)) { [weak self] host in
                self?.found(Self.hostname(fromTarget: host), for: name)
            }
        }
        macs = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func found(_ hostname: String, for name: String) {
        lookups[name]?.cancel()
        lookups[name] = nil
        guard !hostname.isEmpty, let i = macs.firstIndex(where: { $0.name == name }) else { return }
        macs[i].hostname = hostname
    }

    /// "Studio-Mac.local." → "Studio-Mac.local".
    nonisolated static func hostname(fromTarget target: String) -> String {
        target.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}

/// One Bonjour lookup of a service's hostname, answered on the main queue.
nonisolated private final class HostLookup: @unchecked Sendable {
    private var ref: DNSServiceRef?
    private let done: @MainActor (String) -> Void

    init?(name: String, type: String, domain: String, interface: UInt32, done: @escaping @MainActor (String) -> Void) {
        self.done = done
        var ref: DNSServiceRef?
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = DNSServiceResolve(&ref, 0, interface, name, type, domain, { _, _, _, error, _, target, _, _, _, context in
            guard error == kDNSServiceErr_NoError, let target, let context else { return }
            let lookup = Unmanaged<HostLookup>.fromOpaque(context).takeUnretainedValue()
            let host = String(cString: target)
            MainActor.assumeIsolated { lookup.done(host) }
        }, context)
        guard error == kDNSServiceErr_NoError, let ref else { return nil }
        DNSServiceSetDispatchQueue(ref, .main)
        self.ref = ref
    }

    func cancel() {
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
    }

    deinit { cancel() }
}
