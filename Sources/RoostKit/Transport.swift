import Foundation
import Network

/// True when a connection failed because the network or name lookup was briefly unavailable, as happens
/// while the iPhone changes networks or Tailscale reconnects.
public func isNetworkUnavailable(_ error: any Error) -> Bool {
    if case Transport.Failure.unreachable = error { return true }
    return false
}

/// Buffered, ordered byte stream over a TCP `NetworkConnection`.
actor Transport {
    enum Failure: Error, LocalizedError {
        case closed
        case connectionFailed(String)
        /// The network or the name lookup isn't available right now; worth retrying once it comes back.
        case unreachable(String)

        var errorDescription: String? {
            switch self {
            case .closed: "The connection was closed."
            case .connectionFailed(let reason), .unreachable(let reason): reason
            }
        }
    }

    nonisolated static func failure(_ error: NWError) -> Failure {
        switch error {
        case .dns, .posix(.ETIMEDOUT), .posix(.EHOSTUNREACH), .posix(.ENETUNREACH), .posix(.EHOSTDOWN), .posix(.ENETDOWN):
            .unreachable(describe(error))
        default:
            .connectionFailed(describe(error))
        }
    }

    private var connection: NetworkConnection<TCP>?
    private var buffer: [UInt8] = []
    private var cursor = 0

    init(host: String, port: UInt16) {
        connection = NetworkConnection(
            to: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 5900),
            using: .parameters {
                TCP()
                    .noDelay(true)
                    .connectionTimeout(15)
                    .keepalive(idleTimeInSeconds: 30, count: 4, intervalInSeconds: 10)
            }
            .serviceClass(.responsiveData)
        )
    }

    /// Starts the connection by waiting for the host's first bytes (RFB hosts speak first). A connection that
    /// can't be made (refused, no route, unknown name) fails here with a readable reason instead of waiting.
    func open() async throws {
        guard let connection else { throw Failure.closed }
        let (states, stateSink) = AsyncStream.makeStream(of: NetworkConnection<TCP>.State.self)
        connection.onStateUpdate { _, state in stateSink.yield(state) }
        defer { stateSink.finish() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.fill() }
            group.addTask {
                for await state in states {
                    switch state {
                    case .waiting(let error), .failed(let error):
                        throw Self.failure(error)
                    case .cancelled:
                        throw Failure.closed
                    default:
                        continue
                    }
                }
                try await Task.sleep(for: .seconds(3600))
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    nonisolated static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(.ECONNREFUSED):
            "The Mac refused the connection. Check that Screen Sharing is on and the port is right."
        case .posix(.ETIMEDOUT), .posix(.EHOSTUNREACH), .posix(.ENETUNREACH), .posix(.EHOSTDOWN), .posix(.ENETDOWN):
            "Can't reach the Mac. Check that it's awake and that Tailscale is connected on this iPhone."
        case .dns:
            "Can't find that address. Check the Mac's name, and that Tailscale is connected on this iPhone."
        default:
            error.localizedDescription
        }
    }

    /// Returns whatever bytes are buffered, or waits for the next chunk.
    func readSome() async throws -> [UInt8] {
        if buffer.count - cursor == 0 { try await fill() }
        let out = Array(buffer[cursor...])
        buffer.removeAll(keepingCapacity: true)
        cursor = 0
        return out
    }

    /// Drops the connection at once, so the host tears its session down.
    func abort() {
        connection = nil
    }

    func close() {
        connection = nil
    }

    func read(_ count: Int) async throws -> [UInt8] {
        while buffer.count - cursor < count {
            try await fill()
        }
        let out = Array(buffer[cursor..<(cursor + count)])
        cursor += count
        if cursor > 1 << 20 {
            buffer.removeFirst(cursor)
            cursor = 0
        }
        return out
    }

    func readUInt8() async throws -> UInt8 { try await read(1)[0] }

    func readUInt16() async throws -> UInt16 {
        let b = try await read(2)
        return UInt16(b[0]) << 8 | UInt16(b[1])
    }

    func readUInt32() async throws -> UInt32 {
        let b = try await read(4)
        return UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
    }

    func readInt32() async throws -> Int32 { Int32(bitPattern: try await readUInt32()) }

    func write(_ bytes: [UInt8]) async throws {
        guard let connection else { throw Failure.closed }
        do {
            try await connection.send(bytes)
        } catch let error as NWError {
            throw Self.failure(error)
        }
    }

    private func fill() async throws {
        guard let connection else { throw Failure.closed }
        let message: (content: Data, metadata: TCP.Metadata)
        do {
            message = try await connection.receive(atLeast: 1, atMost: 1 << 20)
        } catch let error as NWError {
            throw Self.failure(error)
        }
        if message.content.isEmpty, message.metadata.endOfStream { throw Failure.closed }
        if cursor > 0, cursor == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            cursor = 0
        }
        buffer.append(contentsOf: message.content)
    }
}
