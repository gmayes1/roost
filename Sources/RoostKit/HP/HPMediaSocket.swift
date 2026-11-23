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
    private let connection: NWConnection
    private let queue: DispatchQueue

    /// Binds local `port` and targets `host:port`.
    public init(host: String, port: UInt16) {
        let udp = NWProtocolUDP.Options()
        let parameters = NWParameters(dtls: nil, udp: udp)
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.any), port: NWEndpoint.Port(rawValue: port)!)
        let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options
        ip?.version = .v4
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        queue = DispatchQueue(label: "roost.media.\(port)", qos: .userInteractive)
        (datagrams, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(4096))
    }

    public func start() async throws {
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { resume.resume() }
                case .failed(let error), .waiting(let error):
                    once.run { resume.resume(throwing: Failure.failed(error.localizedDescription)) }
                case .cancelled:
                    once.run { resume.resume(throwing: Failure.failed("cancelled")) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
        receiveNext()
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.continuation.yield([UInt8](data)) }
            if error == nil { self.receiveNext() } else { self.continuation.finish() }
        }
    }

    public func send(_ bytes: [UInt8]) {
        connection.send(content: Data(bytes), completion: .idempotent)
    }

    public func close() {
        connection.cancel()
        continuation.finish()
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}
