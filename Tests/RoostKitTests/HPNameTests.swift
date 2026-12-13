import Testing

@testable import RoostKit

@Suite struct HPNameTests {
    @Test func `Drops binary prefix`() {
        let bytes: [UInt8] = [0x52, 0xFF, 0xFE, 0xFD, 0x2F, 0x81] + Array("nest studio".utf8)
        #expect(HPSession.displayName(bytes) == "nest studio")
    }

    @Test func `Keeps plain name`() {
        #expect(HPSession.displayName(Array("Mayes’s Mac Studio".utf8)) == "Mayes’s Mac Studio")
    }

    @Test func `Empty when nothing readable`() {
        #expect(HPSession.displayName([0x00, 0x01, 0xFF]) == "")
    }
}
