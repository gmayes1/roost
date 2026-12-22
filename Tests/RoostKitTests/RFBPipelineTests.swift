import Foundation
import Testing

@testable import RoostKit

private final class LoopbackServer: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32

    init(_ serve: @escaping @Sendable (Int32) -> Void) throws {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let descriptor = listener
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 1) == 0
                    && getsockname(descriptor, $0, &length) == 0
            }
        }
        try #require(bound)
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread {
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else { return }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            serve(client)
            close(client)
        }
    }

    deinit { close(listener) }

    static func write(_ bytes: [UInt8], to client: Int32) {
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { send(client, $0.baseAddress! + sent, bytes.count - sent, 0) }
            guard n > 0 else { return }
            sent += n
        }
    }

    static func read(_ count: Int, from client: Int32, timeout: Int = 5) -> [UInt8]? {
        var limit = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var bytes = [UInt8](repeating: 0, count: count)
        let n = recv(client, &bytes, count, MSG_WAITALL)
        return n == count ? bytes : nil
    }

    static func handshake(_ client: Int32, width: UInt8, height: UInt8) {
        write(Array("RFB 003.889\n".utf8), to: client)
        _ = read(12, from: client)
        write([1, 30], to: client)
        _ = read(1, from: client)
        let prime = [UInt8](repeating: 0xFF, count: 15) + [0xC5]
        write([0, 5, 0, 16] + prime + [UInt8](repeating: 3, count: 16), to: client)
        _ = read(128 + 16, from: client)
        write([0, 0, 0, 0], to: client)
        _ = read(1, from: client)
        write([0, width, 0, height] + [UInt8](repeating: 0, count: 16) + [0, 0, 0, 1, 65], to: client)
        _ = read(20 + 4 + 6 * 4, from: client)
    }
}

@Suite struct RFBPipelineTests {
    @Test(.timeLimit(.minutes(1))) func `Next update is requested before the current one finishes`() async throws {
        let (requests, sink) = AsyncStream.makeStream(of: [UInt8]?.self)
        let server = try LoopbackServer { client in
            LoopbackServer.handshake(client, width: 8, height: 8)
            sink.yield(LoopbackServer.read(10, from: client))
            LoopbackServer.write([0, 0, 0, 1, 0, 0, 0, 0, 0, 8, 0, 8, 0, 0, 0, 0], to: client)
            sink.yield(LoopbackServer.read(10, from: client, timeout: 2))
            LoopbackServer.write([UInt8](repeating: 7, count: 8 * 8 * 4), to: client)
            sink.finish()
        }
        let session = RFBSession(
            host: "127.0.0.1", port: server.port, credentials: RFBCredentials(username: "a", password: "b"))
        try await session.start()
        var seen: [[UInt8]?] = []
        for await request in requests { seen.append(request) }
        await session.stop()
        #expect(seen == [[3, 0, 0, 0, 0, 0, 0, 8, 0, 8], [3, 1, 0, 0, 0, 0, 0, 8, 0, 8]])
    }
}
