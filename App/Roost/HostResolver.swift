import Darwin
import Foundation
import Network

/// Looks up a Mac's name before connecting and remembers the address it found, so a session can still start
/// when the name lookup fails (Tailscale's DNS reconnecting, or a network change mid-lookup).
nonisolated enum HostResolver {
    private static let prefix = "lastAddress."

    /// The address to dial: a fresh lookup, else the last address that worked for this name, else the name.
    static func address(for host: String) async -> String {
        if IPv4Address(host) != nil || IPv6Address(host) != nil { return host }
        let key = prefix + host.lowercased()
        if let found = await lookUp(host) {
            UserDefaults.standard.set(found, forKey: key)
            return found
        }
        return UserDefaults.standard.string(forKey: key) ?? host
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
                getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, $0.baseAddress, socklen_t($0.count), nil, 0, NI_NUMERICHOST)
            }
        }
        guard status == 0 else { return nil }
        return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
    }
}
