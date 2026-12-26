#if DEBUG
import Foundation

/// Screenshot states for design reviews: `-demoState <name>` opens one screen offline. The Macs
/// are made up and use the reserved `.invalid` domain, so nothing is ever looked up or sent.
enum DemoState: String, CaseIterable {
    case hosts, empty, addMac, settings
    case signIn, signInRefused, outside
    case tailscaleOff, notFound, authFailed, network
    case observing, controlling, blocked

    static let current: DemoState? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demoState"), i + 1 < args.count else { return nil }
        return DemoState(rawValue: args[i + 1])
    }()

    static let sampleHosts: [Host] = [
        Host(name: "Studio Mac", hostname: "studio-mac.invalid", username: "alex", symbol: "macstudio",
             lastConnected: Date(timeIntervalSinceNow: -3 * 3600)),
        Host(name: "Office iMac", hostname: "office-imac.invalid", username: "alex", symbol: "display"),
        Host(name: "MacBook Air", hostname: "air.invalid", username: "alex", symbol: "laptopcomputer",
             lastConnected: Date(timeIntervalSinceNow: -2 * 86400)),
    ]

    /// A throwaway store for the demo, so the real saved Macs are never touched.
    static func store() -> HostStore? {
        guard let state = current else { return nil }
        let url = FileManager.default.temporaryDirectory.appending(path: "demo-hosts-\(UUID().uuidString).json")
        let store = HostStore(fileURL: url)
        if state != .empty { sampleHosts.forEach(store.add) }
        UserDefaults.standard.set(state != .empty, forKey: "hasSeenWelcome")
        return store
    }

    @MainActor
    func apply(to coordinator: SessionCoordinator) {
        let mac = Self.sampleHosts[0]
        switch self {
        case .hosts, .empty, .addMac, .settings: break
        case .signIn: coordinator.demoPrompt(mac)
        case .signInRefused: coordinator.demoPrompt(mac, refusedUsername: mac.username)
        case .outside: coordinator.demoPrompt(mac, outsideAddress: "192.168.1.24")
        case .tailscaleOff: coordinator.demoFailure(.tailscaleOff, on: mac)
        case .notFound: coordinator.demoFailure(.notFound(mac.hostname), on: mac)
        case .authFailed: coordinator.demoFailure(.authenticationFailed, on: mac)
        case .network: coordinator.demoFailure(.network("The network connection was lost."), on: mac)
        case .observing: coordinator.openDemo()
        case .controlling:
            coordinator.openDemo()
            coordinator.active?.requestControl()
        case .blocked:
            coordinator.openDemo()
            coordinator.active?.noteBlockedInput()
        }
    }
}
#endif
