import ActivityKit
import Foundation

nonisolated struct SessionAttributes: ActivityAttributes {
    enum Status: String, Codable, Hashable, Sendable {
        case connected
        case reconnecting
        case paused

        var label: LocalizedStringResource {
            switch self {
            case .connected: "Connected"
            case .reconnecting: "Reconnecting"
            case .paused: "Open Roost to resume"
            }
        }
    }

    struct ContentState: Codable, Hashable, Sendable {
        var status: Status
        var highPerformance: Bool
        var since: Date
    }

    let macName: String
}
