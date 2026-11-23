import Network
import Observation

/// Macs advertising Screen Sharing on the local network (Bonjour `_rfb._tcp`), found with `NetworkBrowser`.
@Observable
@MainActor
final class NearbyMacs {
    struct Mac: Identifiable, Hashable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    private(set) var macs: [Mac] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            let browser = NetworkBrowser(for: .bonjour("_rfb._tcp"))
            try? await browser.run { endpoints in
                let found = endpoints.map { Mac(id: $0.id, name: $0.name, endpoint: $0.nwEndpoint) }
                await MainActor.run { self?.macs = found.sorted { $0.name < $1.name } }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// The Mac's IPv4 address, found by opening a short connection to the advertised service.
    static func address(of mac: Mac) async -> String? {
        let connection = NetworkConnection(to: mac.endpoint) { TCP { IP().version(.v4) } }
        _ = try? await connection.receive(atLeast: 1, atMost: 12)
        guard case .hostPort(let host, _) = connection.remoteEndpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return "\(address)"
        case .name(let name, _): return name
        @unknown default: return nil
        }
    }
}
