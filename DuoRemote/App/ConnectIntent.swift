import AppIntents
import Foundation
import Observation

/// A saved Mac, as Siri and Shortcuts see it: its name and nothing else.
nonisolated struct MacEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = MacQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

nonisolated struct MacQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [MacEntity] {
        await saved().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MacEntity] { await saved() }

    private func saved() async -> [MacEntity] {
        await MainActor.run { HostStore().hosts.map { MacEntity(id: $0.id, name: $0.name) } }
    }
}

/// Opens the app and connects, exactly as tapping the Mac in the list does: same route check,
/// same sign-in, observing first.
struct ConnectToMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to Mac"
    static let description = IntentDescription("Opens the app and connects to one of your saved Macs.")
    static let openAppWhenRun = true

    @Parameter(title: "Mac") var mac: MacEntity

    static var parameterSummary: some ParameterSummary { Summary("Connect to \(\.$mac)") }

    @MainActor func perform() async throws -> some IntentResult {
        ConnectRequests.shared.hostID = mac.id
        return .result()
    }
}

nonisolated struct DistantTapShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectToMacIntent(),
                    phrases: ["Connect to \(\.$mac) with \(.applicationName)", "Connect to my Mac with \(.applicationName)"],
                    shortTitle: "Connect to Mac", systemImageName: "desktopcomputer")
    }
}

/// The Mac Siri or a shortcut asked for, until the shell takes it (after the app lock, if it's on).
@Observable
final class ConnectRequests {
    static let shared = ConnectRequests()
    var hostID: UUID?
}
