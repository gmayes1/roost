import Foundation
import Network

/// One UDP flow bound to a fixed local port and connected to the same port on the host (spec §4.1).
public final class HPMediaSocket: @unchecked Sendable {
    public enum Failure: Error, LocalizedError {
        case failed(String)
        public var errorDescription: String? {
            if case .failed(let reason) = self { return reason }
            return nil
        }
    }

    public let datagrams: AsyncStream<[UInt8]>
    private let continuation: AsyncStream<[UInt8]>.Continuation
    private let outbound: AsyncStream<[UInt8]>.Continuation
    private let outboundQueue: AsyncStream<[UInt8]>
    private let lock = NSLock()
    private var connection: NetworkConnection<UDP>?
    private var tasks: [Task<Void, Never>] = []
    private var error: String?
    /// Why the socket stopped receiving, if it failed rather than being closed.
    public var failure: String? { lock.withLock { error } }

    /// Binds local `port` and targets `host:port`. `serviceClass` puts the flow in Wi-Fi's matching WMM queue, so
    /// interactive media isn't queued behind bulk traffic and the radio keeps its low-latency schedule.
    public init(host: String, port: UInt16, serviceClass: NWParameters.ServiceClass) {
        let nwPort = NWEndpoint.Port(rawValue: port)!
        connection = NetworkConnection(
            to: .hostPort(host: NWEndpoint.Host(host), port: nwPort),
            using: .parameters { UDP { IP().version(.v4) } }
                .localPort(nwPort)
                .localEndpointReuseAllowed(true)
                .serviceClass(serviceClass)
        )
        (datagrams, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(4096))
        (outboundQueue, outbound) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    /// Starts receiving and sending. The connection itself starts with the first send or receive.
    public func start() async throws {
        guard let connection = lock.withLock({ self.connection }) else { throw Failure.failed("closed") }
        let continuation = continuation
        let receiver = Task {
            while !Task.isCancelled {
                do {
                    let message = try await connection.receive()
                    if !message.content.isEmpty { continuation.yield([UInt8](message.content)) }
                } catch {
                    if !Task.isCancelled { self.lock.withLock { self.error = "\(error)" } }
                    break
                }
            }
            continuation.finish()
        }
        let sender = Task { [outboundQueue] in
            for await bytes in outboundQueue {
                do {
                    try await connection.send(bytes)
                } catch {
                    self.lock.withLock { self.error = "\(error)" }
                    continuation.finish()
                    return
                }
            }
        }
        lock.withLock { tasks = [receiver, sender] }
    }

    /// Queues a datagram; sends stay in order.
    public func send(_ bytes: [UInt8]) {
        outbound.yield(bytes)
    }

    public func close() {
        let tasks = lock.withLock {
            defer { self.tasks = []; connection = nil }
            return self.tasks
        }
        tasks.forEach { $0.cancel() }
        outbound.finish()
        continuation.finish()
    }
}
