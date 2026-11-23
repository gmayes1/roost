import SwiftData
import SwiftUI
import TipKit

@main
struct RoostApp: App {
    init() {
        try? Tips.configure([.displayFrequency(.immediate)])
    }

    var body: some Scene {
        WindowGroup {
            HostListView()
        }
        .modelContainer(for: SavedHost.self)
    }
}

@Model
final class SavedHost {
    var name: String
    var address: String
    var port: Int
    var username: String
    var lastConnected: Date?
    var highPerformance: Bool = true

    init(name: String, address: String, port: Int = 5900, username: String) {
        self.name = name
        self.address = address
        self.port = port
        self.username = username
    }

    var keychainAccount: String { "\(username)@\(address):\(port)" }
}
