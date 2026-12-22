import Network
import Observation

@Observable
@MainActor
final class HostWatch {
    struct Target: Hashable, Sendable {
        let id: String
        let address: String
        let port: Int
    }

    private var states: [String: Presence] = [:]

    func presence(of id: String) -> Presence { states[id] ?? .looking }

    func check(_ targets: [Target]) async {
        await withTaskGroup(of: (String, Bool).self) { group in
            for target in targets {
                group.addTask { (target.id, await Self.answers(target)) }
            }
            for await (id, awake) in group where !Task.isCancelled {
                states[id] = awake ? .awake : .asleep
            }
        }
    }

    @concurrent
    private static func answers(_ target: Target) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: target.port)) else { return false }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                let connection = NetworkConnection(to: .hostPort(host: .init(target.address), port: port)) { TCP() }
                return (try? await connection.receive(atLeast: 1, atMost: 12)) != nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(4))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}
