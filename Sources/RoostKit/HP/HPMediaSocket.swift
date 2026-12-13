import Foundation
import Network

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
    public var failure: String? { lock.withLock { error } }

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

    public func send(_ bytes: [UInt8]) {
        outbound.yield(bytes)
    }

    public func close() {
        let tasks = lock.withLock {
            defer {
                self.tasks = []
                connection = nil
            }
            return self.tasks
        }
        for task in tasks { task.cancel() }
        outbound.finish()
        continuation.finish()
    }
}
