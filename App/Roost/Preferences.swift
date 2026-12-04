import Foundation

/// App-wide settings, stored in UserDefaults. Views bind with `@AppStorage(Preferences.…)`; the session reads
/// the current values when it needs them.
enum Preferences {
    static let defaultTouchMode = "defaultTouchMode"
    static let pointerSpeed = "pointerSpeed"
    static let naturalScrolling = "naturalScrolling"
    static let scrollSpeed = "scrollSpeed"
    static let fillWhenOpen = "fillWhenOpen"
    static let matchMacShape = "matchMacShape"
    static let syncClipboard = "syncClipboard"
    static let playAudio = "playAudio"
    static let pipAutomatically = "pipAutomatically"
    static let haptics = "haptics"
    static let showBadge = "showConnectionBadge"
    static let showLatency = "showLatency"

    static func register() {
        UserDefaults.standard.register(defaults: [
            defaultTouchMode: SessionView.Mode.control.rawValue,
            pointerSpeed: 1.0,
            naturalScrolling: true,
            scrollSpeed: 1,
            fillWhenOpen: true,
            matchMacShape: true,
            syncClipboard: true,
            playAudio: true,
            pipAutomatically: true,
            haptics: true,
            showBadge: true,
            showLatency: true,
        ])
    }

    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }
    static func int(_ key: String) -> Int { UserDefaults.standard.integer(forKey: key) }
}
