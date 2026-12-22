import Foundation

nonisolated struct MacRecord: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let highPerformance: Bool
}

nonisolated enum MacDirectory {
    static let appGroup = "group.com.maderastudios.roost"
    private static let key = "macs"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static func load() -> [MacRecord] {
        guard let data = defaults?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MacRecord].self, from: data)) ?? []
    }

    static func save(_ macs: [MacRecord]) -> Bool {
        guard macs != load(), let defaults, let data = try? JSONEncoder().encode(macs) else { return false }
        defaults.set(data, forKey: key)
        return true
    }
}
