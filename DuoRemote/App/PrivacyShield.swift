import SwiftUI
import UIKit

/// Covers every window of a scene whenever it isn't active, or `AppLock` is locked, so the app switcher snapshot shows
/// neither the Mac's screen nor any sheet above it (Copy text from screen, the hosts list).
/// A window of its own above everything; driven by UIKit's scene notifications, which arrive
/// before the snapshot is taken.
final class PrivacyShield: NSObject {
    static let shared = PrivacyShield()

    private var covers: [ObjectIdentifier: UIWindow] = [:]
    /// The window that had the keyboard before a locked cover took it.
    private var keyWindows: [ObjectIdentifier: UIWindow] = [:]
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        AppLock.shared.onUnlock = { [weak self] in
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.activationState == .foregroundActive {
                self?.uncover(scene)
            }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(willConnect), name: UIScene.willConnectNotification, object: nil)
        center.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(willDeactivate), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(didActivate), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(didDisconnect), name: UIScene.didDisconnectNotification, object: nil)
    }

    @objc private func willDeactivate(_ note: Notification) { cover(note.object as? UIWindowScene) }
    @objc private func didEnterBackground() { AppLock.shared.enteredBackground() }

    @objc private func willConnect(_ note: Notification) {
        if AppLock.shared.isLocked { cover(note.object as? UIWindowScene) }
    }

    @objc private func didActivate(_ note: Notification) {
        guard let scene = note.object as? UIWindowScene else { return }
        guard AppLock.shared.isLocked else { uncover(scene); return }
        cover(scene)
        // Takes the keyboard too, so keys typed on the cover can't reach the Mac behind it.
        let key = ObjectIdentifier(scene)
        if let window = covers[key], !window.isKeyWindow {
            keyWindows[key] = scene.keyWindow
            window.makeKey()
        }
        Task { await AppLock.shared.becameActive() }
    }
    @objc private func didDisconnect(_ note: Notification) { forget(note.object as? UIWindowScene) }

    private func cover(_ scene: UIWindowScene?) {
        guard let scene else { return }
        let key = ObjectIdentifier(scene)
        let window = covers[key] ?? {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            let host = UIHostingController(rootView: PrivacyCover())
            host.view.backgroundColor = .clear
            window.rootViewController = host
            covers[key] = window
            return window
        }()
        window.isHidden = false
    }

    private func uncover(_ scene: UIWindowScene?) {
        guard let scene else { return }
        let key = ObjectIdentifier(scene)
        covers[key]?.isHidden = true
        keyWindows.removeValue(forKey: key)?.makeKey()
    }

    private func forget(_ scene: UIWindowScene?) {
        guard let scene else { return }
        covers[ObjectIdentifier(scene)] = nil
        keyWindows[ObjectIdentifier(scene)] = nil
    }
}

/// Opaque cover shown whenever the scene isn't active or the app is locked.
private struct PrivacyCover: View {
    private let owner = OwnerCheck.current()

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.10)
            VStack(spacing: 14) {
                TapMark(size: 72)
                Text(AppInfo.name)
                    .font(.system(.title, design: .rounded, weight: .bold))
                if AppLock.shared.isLocked {
                    Button("Unlock", systemImage: owner.symbol) { Task { await AppLock.shared.unlock() } }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .disabled(AppLock.shared.isAsking)
                        .padding(.top, 10)
                }
            }
            .foregroundStyle(.white.opacity(0.85))
        }
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
    }
}
