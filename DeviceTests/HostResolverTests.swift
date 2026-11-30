import Foundation
import Testing
@testable import Roost

@Suite struct HostResolverTests {
    @Test func ipLiteralsPassThrough() async {
        #expect(await HostResolver.address(for: "100.64.0.1") == "100.64.0.1")
    }

    @Test func resolvesAndRemembersLocalhost() async {
        UserDefaults.standard.removeObject(forKey: "lastAddress.localhost")
        #expect(await HostResolver.address(for: "localhost") == "127.0.0.1")
        #expect(UserDefaults.standard.string(forKey: "lastAddress.localhost") == "127.0.0.1")
    }

    @Test func unknownNameFallsBackWithinTheTimeout() async {
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await HostResolver.address(for: "no-such-mac.invalid") == "no-such-mac.invalid")
        #expect(clock.now - start < .seconds(6))
    }
}
