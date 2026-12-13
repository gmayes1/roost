import Foundation
import Testing

@testable import RoostKit

@Suite struct TransportTests {
    @Test(.timeLimit(.minutes(1))) func `Refused port fails quickly`() async throws {
        let start = Date.now
        let transport = Transport(host: "127.0.0.1", port: 1)
        await #expect(throws: (any Error).self) { try await transport.open() }
        #expect(Date.now.timeIntervalSince(start) < 15)
    }

    @Test(.timeLimit(.minutes(1))) func `Unknown host fails quickly`() async throws {
        let start = Date.now
        let transport = Transport(host: "no-such-mac.invalid", port: 5900)
        await #expect(throws: (any Error).self) { try await transport.open() }
        #expect(Date.now.timeIntervalSince(start) < 15)
    }

    @Test(.timeLimit(.minutes(1))) func `Lookup failure counts as network unavailable`() async throws {
        let transport = Transport(host: "no-such-mac.invalid", port: 5900)
        let error = try await #require(throws: (any Error).self) { try await transport.open() }
        #expect(isNetworkUnavailable(error))
    }

    @Test(.timeLimit(.minutes(1))) func `Refused port is not network unavailable`() async throws {
        let transport = Transport(host: "127.0.0.1", port: 1)
        let error = try await #require(throws: (any Error).self) { try await transport.open() }
        #expect(!isNetworkUnavailable(error))
    }
}
