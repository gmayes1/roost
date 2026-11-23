import AppIntents
import SwiftData

/// A saved Mac, as Siri, Spotlight and Shortcuts see it.
struct MacEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = MacQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: "macstudio"))
    }
}

struct MacQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [MacEntity.ID]) async throws -> [MacEntity] {
        try allMacs().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [MacEntity] {
        try allMacs()
    }

    @MainActor
    private func allMacs() throws -> [MacEntity] {
        let hosts = try RoostApp.container.mainContext.fetch(FetchDescriptor<SavedHost>(sortBy: [SortDescriptor(\.name)]))
        return hosts.map { MacEntity(id: $0.keychainAccount, name: $0.name) }
    }
}

/// Opens Roost and connects to a saved Mac.
struct ConnectToMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to Mac"
    static let description = IntentDescription("Opens Roost and connects to one of your Macs.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Mac")
    var mac: MacEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        ConnectionRequests.shared.pending = mac.id
        return .result()
    }
}

struct RoostShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ConnectToMacIntent(),
            phrases: [
                "Connect to \(\.$mac) with \(.applicationName)",
                "Open \(\.$mac) in \(.applicationName)",
            ],
            shortTitle: "Connect to Mac",
            systemImageName: "macstudio"
        )
    }
}

/// Hands a Mac picked by an intent to the host list, which owns connecting.
@Observable
@MainActor
final class ConnectionRequests {
    static let shared = ConnectionRequests()
    var pending: String?
}
