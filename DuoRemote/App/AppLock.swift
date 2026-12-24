import Foundation
import LocalAuthentication
import Observation

/// Optional: ask for Face ID, Touch ID or the passcode when the app opens and each time it comes
/// back from the background. `PrivacyShield` keeps its cover up while this is locked.
@Observable
final class AppLock {
    enum Answer { case confirmed, refused, noPasscode }

    static let shared = AppLock()

    private(set) var isOn: Bool
    private(set) var isLocked: Bool
    private(set) var isAsking = false
    @ObservationIgnored var onUnlock: (() -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let ask: (String) async -> Answer
    /// Asked by itself once per lock; after a cancel, only the button asks again.
    @ObservationIgnored private var askedByItself = false
    /// A yes that arrives after the app went away again doesn't open it.
    @ObservationIgnored private var generation = 0
    private static let key = "lockApp"

    init(defaults: UserDefaults = .standard, ask: @escaping (String) async -> Answer = AppLock.askOwner) {
        self.defaults = defaults
        self.ask = ask
        let on = defaults.bool(forKey: Self.key)
        isOn = on
        isLocked = on
    }

    func enteredBackground() {
        generation += 1
        askedByItself = false
        if isOn { isLocked = true }
    }

    func becameActive() async {
        guard isLocked, !askedByItself else { return }
        askedByItself = true
        await unlock()
    }

    func unlock() async {
        guard isLocked, !isAsking else { return }
        isAsking = true
        let current = generation
        let answer = await ask("Unlock \(AppInfo.name)")
        isAsking = false
        guard current == generation, isLocked else { return }
        // Without a passcode there's nothing to check against, and no other way in.
        guard answer != .refused else { return }
        isLocked = false
        onUnlock?()
    }

    /// Turning it on or off takes the same check. False: not changed.
    @discardableResult
    func setOn(_ on: Bool) async -> Bool {
        guard on != isOn, !isAsking else { return on == isOn }
        isAsking = true
        let answer = await ask(on ? "Turn on the lock" : "Turn off the lock")
        isAsking = false
        guard answer == .confirmed || (!on && answer == .noPasscode) else { return false }
        isOn = on
        defaults.set(on, forKey: Self.key)
        return true
    }

    nonisolated static func askOwner(_ reason: String) async -> Answer {
        do {
            return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? .confirmed : .refused
        } catch let error as LAError where error.code == .passcodeNotSet {
            return .noPasscode
        } catch {
            return .refused
        }
    }
}
