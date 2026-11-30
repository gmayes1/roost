import CoreGraphics
import Foundation
import Testing
@testable import RoostKit

@Suite struct BigUIntTests {
    @Test func `Small modPow`() {
        let r = BigUInt(4).power(BigUInt(13), modulus: BigUInt(497))
        #expect(r == BigUInt(445))
    }

    @Test func `Multi-limb modPow`() {
        let p = BigUInt(bigEndian: [UInt8](repeating: 0xFF, count: 15) + [0xC5])
        let r = BigUInt(5).power(BigUInt(bigEndian: [UInt8](repeating: 0xAB, count: 16)), modulus: p)
        #expect(r.bigEndianBytes(count: 16) == hex("1e588ab68dffd5d7dbdb6a8ee3e121e9"))
        let p2 = BigUInt(bigEndian: [UInt8](repeating: 0xFF, count: 31) + [0x43])
        let r2 = BigUInt(7).power(BigUInt(bigEndian: [UInt8](repeating: 0x5A, count: 24)), modulus: p2)
        #expect(r2.bigEndianBytes(count: 32) == hex("d73d4c35146f8aa077bbca603263fa959af161265fa963faf9f04d19b249c0f0"))
    }

    @Test func `Round trip bytes`() {
        let bytes: [UInt8] = [0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
        #expect(BigUInt(bigEndian: bytes).bigEndianBytes(count: bytes.count) == bytes)
    }

    @Test func `Diffie-Hellman agrees`() {
        let prime = BigUInt(bigEndian: [UInt8](repeating: 0xFF, count: 31) + [0x43])
        let g = BigUInt(5)
        let a = BigUInt(bigEndian: [UInt8](repeating: 0x5A, count: 24))
        let b = BigUInt(bigEndian: [UInt8](repeating: 0xA5, count: 24))
        let ga = g.power(a, modulus: prime)
        let gb = g.power(b, modulus: prime)
        #expect(gb.power(a, modulus: prime) == ga.power(b, modulus: prime))
    }
}

func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

@Suite struct ZRLETests {
    @Test func `Solid and palette tiles`() throws {
        let fb = Framebuffer(width: 8, height: 2)
        var data: [UInt8] = [2, 1, 2, 3, 9, 8, 7]
        data += [0b1010_1010, 0b0101_0101]
        try ZRLE.decode(data, into: fb, x: 0, y: 0, w: 8, h: 2)
        #expect(Array(fb.pixels[0..<4]) == [9, 8, 7, 255])
        #expect(Array(fb.pixels[4..<8]) == [1, 2, 3, 255])
        #expect(Array(fb.pixels[32..<36]) == [1, 2, 3, 255])
    }

    @Test func `Plain RLE`() throws {
        let fb = Framebuffer(width: 4, height: 1)
        try ZRLE.decode([128, 10, 20, 30, 2, 40, 50, 60, 0], into: fb, x: 0, y: 0, w: 4, h: 1)
        #expect(Array(fb.pixels[8..<12]) == [10, 20, 30, 255])
        #expect(Array(fb.pixels[12..<16]) == [40, 50, 60, 255])
    }
}

/// End-to-end against tools/rfb_test_server.py. Run the server first:
/// `python3 tools/rfb_test_server.py 5999`, then `ROOST_TEST_SERVER=1 swift test`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ROOST_TEST_SERVER"] != nil))
struct TestServerTests {
    struct Credentials: Decodable { let username: String; let password: String }

    func loadCredentials() throws -> RFBCredentials {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../tools/test-credentials.json").standardized
        let c = try JSONDecoder().decode(Credentials.self, from: Data(contentsOf: url))
        return RFBCredentials(username: c.username, password: c.password)
    }

    @Test func `Connects and decodes screen`() async throws {
        let session = RFBSession(host: "127.0.0.1", port: 5999, credentials: try loadCredentials())
        try await session.start()
        var mirror: [UInt8] = []
        var width = 0
        var updates = 0
        var name = ""
        var sawCursor = false
        for await event in session.events {
            switch event {
            case .connected(let n, _, _): name = n
            case .update(let update):
                if update.width != width || mirror.isEmpty {
                    width = update.width
                    mirror = [UInt8](repeating: 0, count: update.width * update.height * 4)
                }
                for rect in update.rects {
                    for row in 0..<rect.height {
                        let src = row * rect.width * 4
                        let dst = ((rect.y + row) * width + rect.x) * 4
                        mirror.replaceSubrange(dst..<(dst + rect.width * 4), with: rect.pixels[src..<(src + rect.width * 4)])
                    }
                }
                updates += 1
            case .cursor(let c): sawCursor = c != nil
            case .disconnected(let r): print("DISCONNECTED", r ?? "nil")
            default: break
            }
            if updates == 2 { break }
        }
        #expect(name == "Roost Test Server")
        #expect(sawCursor)
        #expect(width == 640 && mirror.count == 640 * 400 * 4)
        func px(_ x: Int, _ y: Int) -> [UInt8] { Array(mirror[((y * 640 + x) * 4)..<((y * 640 + x) * 4 + 3)]) }
        #expect(px(50, 50) == [0x20, 0x40, 0xE0])
        #expect(px(305, 205) == [0x00, 0xFF, 0x00])
        #expect(px(410, 50) == [0x20, 0x40, 0xE0])
        #expect(px(10, 395) == [0x30, 0x30, 0x30])
        await session.click(.left, at: CGPoint(x: 12, y: 34))
        await session.type("Hi")
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func `Resize triggers full refresh`() async throws {
        let session = RFBSession(host: "127.0.0.1", port: 5999, credentials: try loadCredentials())
        try await session.start()
        var mirror: [UInt8] = []
        var width = 0
        var updates = 0
        for await event in session.events {
            guard case .update(let update) = event else { continue }
            if update.width != width || mirror.isEmpty {
                width = update.width
                mirror = [UInt8](repeating: 0, count: update.width * update.height * 4)
            }
            for rect in update.rects {
                for row in 0..<rect.height {
                    let src = row * rect.width * 4
                    let dst = ((rect.y + row) * width + rect.x) * 4
                    mirror.replaceSubrange(dst..<(dst + rect.width * 4), with: rect.pixels[src..<(src + rect.width * 4)])
                }
            }
            updates += 1
            if updates == 4 { break }
        }
        func px(_ x: Int, _ y: Int) -> [UInt8] { Array(mirror[((y * 640 + x) * 4)..<((y * 640 + x) * 4 + 3)]) }
        #expect(updates == 4)
        #expect(px(50, 50) == [0x20, 0x40, 0xE0])
        #expect(px(10, 395) == [0x30, 0x30, 0x30])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func `Client resize is honoured`() async throws {
        let session = RFBSession(host: "127.0.0.1", port: 5999, credentials: try loadCredentials())
        try await session.start()
        var sizes: [(Int, Int)] = []
        var red = false
        for await event in session.events {
            switch event {
            case .resizeSupported:
                await session.requestDesktopSize(width: 800, height: 600)
            case .update(let update):
                sizes.append((update.width, update.height))
                if update.width == 800, let full = update.rects.first(where: { $0.width == 800 && $0.height == 600 }) {
                    let i = (50 * 800 + 50) * 4
                    red = Array(full.pixels[i..<(i + 3)]) == [0x20, 0x40, 0xE0]
                }
            default: break
            }
            if red { break }
        }
        #expect(sizes.first.map { $0 == (640, 400) } == true)
        #expect(red)
        await session.stop()
    }

    @Test func `Rejects wrong password`() async throws {
        let session = RFBSession(host: "127.0.0.1", port: 5999,
                                 credentials: RFBCredentials(username: "roost-test", password: "wrong"))
        await #expect(throws: RFBError.self) { try await session.start() }
    }
}
