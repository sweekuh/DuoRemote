import AppIntents
import SwiftUI

/// Hosts list ↔ session screen, cross-faded.
struct RootView: View {
    @State var coordinator: SessionCoordinator
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if let session = coordinator.active {
                SessionScreen(session: session, coordinator: coordinator)
                    .transition(.opacity)
            } else {
                HostsListView(coordinator: coordinator)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: coordinator.active == nil)
        .sheet(item: $coordinator.credentialPrompt) { host in
            CredentialSheet(host: host, coordinator: coordinator)
        }
        .sheet(item: $coordinator.liveMicSetupHost) { host in
            LiveMicSheet(coordinator: coordinator, host: host)
        }
        .onChange(of: scenePhase) { _, phase in
            coordinator.scenePhaseChanged(phase)
            if phase == .active { SkyTheme.shared.refresh() }
        }
        .onChange(of: AppLock.shared.isLocked ? nil : ConnectRequests.shared.hostID, initial: true) { _, id in
            guard let id else { return }
            ConnectRequests.shared.hostID = nil
            if let host = coordinator.store.host(withID: id) { coordinator.connect(host) }
        }
        // Siri knows the Macs by name.
        .onChange(of: coordinator.store.hosts.map(\.name), initial: true) { DistantTapShortcuts.updateAppShortcutParameters() }
        .onAppear { SkyTheme.shared.start() }
    }
}
