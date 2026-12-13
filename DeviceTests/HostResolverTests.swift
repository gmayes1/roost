import Foundation
import Testing

@testable import Roost

@Suite struct HostResolverTests {
    @Test func `IP literals pass through`() async {
        #expect(await HostResolver.address(for: "100.64.0.1") == "100.64.0.1")
    }

    @Test func `Resolves and remembers localhost`() async {
        UserDefaults.standard.removeObject(forKey: "lastAddress.localhost")
        #expect(await HostResolver.address(for: "localhost") == "127.0.0.1")
        #expect(UserDefaults.standard.string(forKey: "lastAddress.localhost") == "127.0.0.1")
    }

    @Test func `Unknown name falls back within the timeout`() async {
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await HostResolver.address(for: "no-such-mac.invalid") == "no-such-mac.invalid")
        #expect(clock.now - start < .seconds(6))
    }
}
