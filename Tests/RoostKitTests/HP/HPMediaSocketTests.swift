import Foundation
import Network
import Testing
@testable import RoostKit

@Suite struct HPMediaSocketTests {
    @Test(.timeLimit(.minutes(1)))
    func `Two fixed port sockets exchange datagrams`() async throws {
        let a = HPMediaSocket(host: "127.0.0.1", port: 45_901, serviceClass: .interactiveVideo)
        try await a.start()
        a.send([0])
        a.send([1, 2, 3])
        var received: [[UInt8]] = []
        for await datagram in a.datagrams {
            received.append(datagram)
            if received.count == 2 { break }
        }
        #expect(received == [[0], [1, 2, 3]])
        a.close()
    }
}

