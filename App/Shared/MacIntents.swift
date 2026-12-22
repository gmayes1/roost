import ActivityKit
import AppIntents
import Observation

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
    func entities(for identifiers: [MacEntity.ID]) async throws -> [MacEntity] {
        allMacs().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MacEntity] {
        allMacs()
    }

    func defaultResult() async -> MacEntity? {
        allMacs().first
    }

    private func allMacs() -> [MacEntity] {
        MacDirectory.load().map { MacEntity(id: $0.id, name: $0.name) }
    }
}

struct ConnectToMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to Mac"
    static let description = IntentDescription("Opens Roost and connects to one of your Macs.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Mac")
    var mac: MacEntity

    init() {}

    init(mac: MacEntity) {
        self.mac = mac
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        ConnectionRequests.shared.pending = mac.id
        return .result()
    }
}

struct DisconnectIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Disconnect from Mac"
    static let description = IntentDescription("Ends the current Screen Sharing session.")
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        ConnectionRequests.shared.disconnect?()
        for activity in Activity<SessionAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}

@Observable
@MainActor
final class ConnectionRequests {
    static let shared = ConnectionRequests()
    var pending: String?
    @ObservationIgnored var disconnect: (() -> Void)?
}
