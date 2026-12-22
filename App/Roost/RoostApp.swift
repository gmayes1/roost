import SwiftData
import SwiftUI
import TipKit
import WidgetKit

#if DEBUG
    import VisualizeTouches
#endif

@main
struct RoostApp: App {
    static let container: ModelContainer = {
        do { return try ModelContainer(for: SavedHost.self) } catch { fatalError("Can't open saved Macs: \(error)") }
    }()

    init() {
        Preferences.register()
        try? Tips.configure([.displayFrequency(.immediate)])
        SessionPresence.endOrphans()
        Self.publishMacs()
        Task(priority: .utility) { await FieldReports.shared.collect() }
    }

    static func publishMacs() {
        let hosts =
            (try? container.mainContext.fetch(FetchDescriptor<SavedHost>(sortBy: [SortDescriptor(\.name)]))) ?? []
        let changed = MacDirectory.save(
            hosts.map { MacRecord(id: $0.keychainAccount, name: $0.name, highPerformance: $0.highPerformance) })
        guard changed else { return }
        RoostShortcuts.updateAppShortcutParameters()
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }

    var body: some Scene {
        WindowGroup {
            HostListView()
                .tint(Palette.yolk)
                .tipViewStyle(BoardTipStyle())
                .preferredColorScheme(.dark)
                #if DEBUG
                    .visualizeTouches()
                #endif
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

    var keychainAccount: String { Self.keychainAccount(username: username, address: address, port: port) }

    static func keychainAccount(username: String, address: String, port: Int) -> String {
        "\(username)@\(address):\(port)"
    }
}
