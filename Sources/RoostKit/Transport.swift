import Foundation
import Network

/// Buffered, ordered byte stream over a TCP connection.
actor Transport {
    enum Failure: Error, LocalizedError {
        case closed
        case connectionFailed(String)

        var errorDescription: String? {
            switch self {
            case .closed: "The connection was closed."
            case .connectionFailed(let reason): reason
            }
        }
    }

    private let connection: NWConnection
    private var buffer: [UInt8] = []
    private var cursor = 0

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 5900,
            using: parameters
        )
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    once.run { continuation.resume(throwing: Failure.connectionFailed(Transport.describe(error))) }
                case .cancelled:
                    once.run { continuation.resume(throwing: Failure.closed) }
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    nonisolated static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(.ECONNREFUSED):
            "The Mac refused the connection. Check that Screen Sharing is on and the port is right."
        case .posix(.ETIMEDOUT), .posix(.EHOSTUNREACH), .posix(.ENETUNREACH), .posix(.EHOSTDOWN):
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

    /// Closes with a reset instead of a FIN, so the host tears its session down at once.
    func abort() {
        connection.forceCancel()
    }

    func close() {
        connection.cancel()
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
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: Failure.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func fill() async throws {
        let chunk: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: Failure.connectionFailed(error.localizedDescription))
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: Failure.closed)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
        if cursor > 0, cursor == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            cursor = 0
        }
        buffer.append(contentsOf: chunk)
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}
