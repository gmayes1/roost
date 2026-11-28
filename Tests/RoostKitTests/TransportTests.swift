import Foundation
import Testing
@testable import RoostKit

@Suite struct TransportTests {
    @Test(.timeLimit(.minutes(1))) func refusedPortFailsQuickly() async throws {
        let start = Date.now
        let transport = Transport(host: "127.0.0.1", port: 1)
        await #expect(throws: (any Error).self) { try await transport.open() }
        #expect(Date.now.timeIntervalSince(start) < 15)
    }

    @Test(.timeLimit(.minutes(1))) func unknownHostFailsQuickly() async throws {
        let start = Date.now
        let transport = Transport(host: "no-such-mac.invalid", port: 5900)
        await #expect(throws: (any Error).self) { try await transport.open() }
        #expect(Date.now.timeIntervalSince(start) < 15)
    }

    @Test(.timeLimit(.minutes(1))) func lookupFailureCountsAsNetworkUnavailable() async throws {
        let transport = Transport(host: "no-such-mac.invalid", port: 5900)
        do {
            try await transport.open()
            Issue.record("expected the lookup to fail")
        } catch {
            #expect(isNetworkUnavailable(error))
        }
    }

    @Test(.timeLimit(.minutes(1))) func refusedPortIsNotNetworkUnavailable() async throws {
        let transport = Transport(host: "127.0.0.1", port: 1)
        do {
            try await transport.open()
            Issue.record("expected the connection to be refused")
        } catch {
            #expect(!isNetworkUnavailable(error))
        }
    }
}
