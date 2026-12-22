import AppIntents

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
