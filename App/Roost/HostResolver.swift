import Darwin
import Foundation
import Network

nonisolated enum HostResolver {
    private static let prefix = "lastAddress."

    static func address(for host: String, named name: String) async -> String {
        let remote = await tailnetOrResolved(host)
        guard isTailnet(remote) else { return remote }
        return await localAddress(matching: [name, String(host.split(separator: ".").first ?? "")]) ?? remote
    }

    private static func tailnetOrResolved(_ host: String) async -> String {
        if IPv4Address(host) != nil || IPv6Address(host) != nil { return host }
        let key = prefix + host.lowercased()
        if let found = await lookUp(host) {
            UserDefaults.standard.set(found, forKey: key)
            return found
        }
        return UserDefaults.standard.string(forKey: key) ?? host
    }

    static func isTailnet(_ address: String) -> Bool {
        if address.lowercased().hasSuffix(".ts.net") { return true }
        guard let ip = IPv4Address(address) else { return false }
        let bytes = [UInt8](ip.rawValue)
        return bytes[0] == 100 && (64...127).contains(bytes[1])
    }

    private static func normalized(_ name: String) -> String {
        name.lowercased().replacing("-", with: " ").replacing("_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    static func localAddress(matching names: [String]) async -> String? {
        let wanted = Set(names.map(normalized).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let browser = NetworkBrowser(for: .bonjour("_rfb._tcp"))
                let endpoint = try? await browser.run { endpoints -> NetworkBrowser<Bonjour>.RunResult<NWEndpoint> in
                    guard let match = endpoints.first(where: { wanted.contains(normalized($0.name)) }) else {
                        return .continue
                    }
                    return .finish(match.nwEndpoint)
                }
                guard let endpoint else { return nil }
                let connection = NetworkConnection(to: endpoint) { TCP { IP().version(.v4) } }
                _ = try? await connection.receive(atLeast: 1, atMost: 12)
                guard case .hostPort(.ipv4(let address), _) = connection.remoteEndpoint else { return nil }
                return "\(address)"
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(1500))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func lookUp(_ host: String) async -> String? {
        let answers = AsyncStream<String?> { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.yield(resolve(host))
                continuation.finish()
            }
            Task {
                try? await Task.sleep(for: .seconds(4))
                continuation.yield(nil)
                continuation.finish()
            }
        }
        for await answer in answers { return answer }
        return nil
    }

    private static func resolve(_ host: String) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return nil }
        defer { freeaddrinfo(list) }
        var name = [UInt8](repeating: 0, count: Int(NI_MAXHOST))
        let status = name.withUnsafeMutableBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) {
                getnameinfo(
                    first.pointee.ai_addr, first.pointee.ai_addrlen, $0.baseAddress, socklen_t($0.count), nil, 0,
                    NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return nil }
        return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
    }
}
