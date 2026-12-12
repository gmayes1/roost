import SwiftData
import SwiftUI
import TipKit

@main
struct RoostApp: App {
    static let container: ModelContainer = {
        do { return try ModelContainer(for: SavedHost.self) } catch { fatalError("Can't open saved Macs: \(error)") }
    }()

    init() {
        Preferences.register()
        try? Tips.configure([.displayFrequency(.immediate)])
        RoostShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("-SessionLab") {
                SessionLabHarness()
            } else {
                HostListView()
            }
        }
        .modelContainer(Self.container)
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
