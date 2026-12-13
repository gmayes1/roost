import Foundation
import Testing

@testable import RoostKit

private func hpHex(_ string: String) -> [UInt8] {
    let clean = string.filter { !$0.isWhitespace }
    var out = [UInt8]()
    var index = clean.startIndex
    while index < clean.endIndex {
        let next = clean.index(index, offsetBy: 2)
        out.append(UInt8(clean[index..<next], radix: 16)!)
        index = next
    }
    return out
}

private func hpHexString(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

private let srtpBlob = (0..<46).map { UInt8($0) }
private let srtcpBlob = (0..<46).map { UInt8((7 * $0 + 3) % 256) }

@Suite struct HPSRTPTests {
    @Test func `Derived keys for both label sets`() throws {
        let rtp = try HPSRTPSessionKeys(masterBlob: srtpBlob, rtcp: false)
        #expect(hpHexString(rtp.cipherKey) == "0e674e2db90fd074b7d117ff27482569aa7704a12a1a9bda69d33fcc7f96db40")
        #expect(hpHexString(rtp.authKey) == "db98d1dedda0ab3e59c2048a813e92d6061c78c2")
        #expect(hpHexString(rtp.salt) == "2b6df10e137f6004526eda8495d9")
        let rtcp = try HPSRTPSessionKeys(masterBlob: srtpBlob, rtcp: true)
        #expect(hpHexString(rtcp.cipherKey) == "9004e1799c7d6328215061142f155dbb404094381cd0399cf80eb78d123cad36")
        #expect(hpHexString(rtcp.authKey) == "446c8d87910691569dc87926cc4ba447c91473d9")
        #expect(hpHexString(rtcp.salt) == "75df1762c998d13b9fd183f442bf")
    }

    @Test func `SRTCP blob derivation`() throws {
        #expect(
            hpHexString(srtcpBlob)
                == "030a11181f262d343b424950575e656c737a81888f969da4abb2b9c0c7ced5dce3eaf1f8ff060d141b222930373e")
        let keys = try HPSRTPSessionKeys(masterBlob: srtcpBlob, rtcp: true)
        #expect(hpHexString(keys.cipherKey) == "8270752381d441b000c6ce9b45ca301be1688fcc1f079fb4a555dce5f76e393e")
        #expect(hpHexString(keys.authKey) == "c9fcfa530efa1d049d8340ff7e0ebcf9c3788783")
        #expect(hpHexString(keys.salt) == "000535d5938ff3104b1772f2565f")
    }

    @Test func `Protected audio keepalives and decryption`() throws {
        var sender = try HPSRTPSender(
            masterBlob: srtpBlob, ssrc: 0x1122_3344, payloadType: 101, timestampIncrement: 480)
        let payload: [UInt8] = [0x00, 0x68, 0x34, 0x00]
        let first = sender.protect(payload: payload)
        let second = sender.protect(payload: payload)
        #expect(hpHexString(first) == "806500000000000011223344e61ff78171622103f46bf9f375ef")
        #expect(hpHexString(second) == "80650001000001e0112233442472631bdd1dc1bd4d9cf1d365d5")

        var receiver = try HPSRTPReceiver(masterBlob: srtpBlob)
        let decoded = receiver.unprotect(second)
        let packet = try #require(decoded)
        #expect(packet.ssrc == 0x1122_3344)
        #expect(packet.sequence == 1)
        #expect(packet.payloadType == 101)
        #expect(packet.payload == payload)
    }

    @Test func `Tampered packet is rejected`() throws {
        var sender = try HPSRTPSender(masterBlob: srtpBlob, ssrc: 1, payloadType: 100)
        var bytes = sender.protect(payload: [1, 2, 3, 4, 5])
        bytes[13] ^= 1
        var receiver = try HPSRTPReceiver(masterBlob: srtpBlob)
        let rejected = receiver.unprotect(bytes)
        let short = receiver.unprotect([1, 2, 3])
        #expect(rejected == nil)
        #expect(short == nil)
    }

    @Test func `Rollover across sequence wrap`() throws {
        var sender = try HPSRTPSender(masterBlob: srtpBlob, ssrc: 0x1122_3344, payloadType: 101, sequence: 0xfffe)
        var receiver = try HPSRTPReceiver(masterBlob: srtpBlob)
        var sequences: [UInt16] = []
        for i in 0..<4 {
            let wire = sender.protect(payload: [UInt8(i), 9])
            let decoded = receiver.unprotect(wire)
            let packet = try #require(decoded)
            sequences.append(packet.sequence)
            #expect(packet.payload == [UInt8(i), 9])
        }
        #expect(sequences == [0xfffe, 0xffff, 0, 1])
        #expect(receiver.extendedSequence(ssrc: 0x1122_3344) == 0x0001_0001)
    }

    @Test func `Rollover is tracked per SSRC`() throws {
        var a = try HPSRTPSender(masterBlob: srtpBlob, ssrc: 10, payloadType: 100, sequence: 0xffff)
        var b = try HPSRTPSender(masterBlob: srtpBlob, ssrc: 20, payloadType: 100)
        var receiver = try HPSRTPReceiver(masterBlob: srtpBlob)
        for _ in 0..<3 {
            let wa = a.protect(payload: [1])
            let wb = b.protect(payload: [2])
            let ra = receiver.unprotect(wa)
            let rb = receiver.unprotect(wb)
            #expect(ra != nil)
            #expect(rb != nil)
        }
        #expect(receiver.extendedSequence(ssrc: 10) == 0x0001_0001)
        #expect(receiver.extendedSequence(ssrc: 20) == 2)
    }
}

@Suite struct HPRecordLayerTests {
    private let wrapKey = (0x10..<0x20).map { UInt8($0) }
    private let contentKey = (100..<116).map { UInt8($0) }
    private let contentIV = (200..<216).map { UInt8($0) }
    private let first = "0020b9240a240eb5b5e0533f37f46b64c974776d981fda19bff1e3e47a46836f8a17"
    private let second =
        "0040a4a57000855917519acce2d6c5af24776e85c012b42cffa32c4b73e3c6285fe202c9d74dd4309368957046c26e34e31a698f6d0db2b49bd8c9a3f8123f470d6d"

    @Test func `Rekey unwrap`() throws {
        let payload = hpHex("00000001f39ebcb1c9015b786c0d98dccd780bd82903f3e55692697a3b10bbaeaab20ac1")
        let (key, iv) = try HPRekey.unwrap(payload36: payload, wrapKey: wrapKey)
        #expect(hpHexString(key) == "6465666768696a6b6c6d6e6f70717273")
        #expect(hpHexString(iv) == "c8c9cacbcccdcecfd0d1d2d3d4d5d6d7")
        #expect(throws: HPRecordError.self) { try HPRekey.unwrap(payload36: [1, 2], wrapKey: wrapKey) }
    }

    @Test func `Sealed records match vectors`() throws {
        var sealer = try HPRecordSealer(contentKey: contentKey, contentIV: contentIV)
        let one = try sealer.seal(hpHex("0400000100000061"))
        let two = try sealer.seal([UInt8](repeating: 0x78, count: 40))
        #expect(hpHexString(one) == first)
        #expect(hpHexString(two) == second)
        #expect(sealer.sequence == 2)
    }

    @Test func `Opener decodes both records in order`() throws {
        var opener = try HPRecordOpener(contentKey: contentKey, contentIV: contentIV)
        let bodies = try opener.feed(hpHex(first) + hpHex(second))
        #expect(bodies == [hpHex("0400000100000061"), [UInt8](repeating: 0x78, count: 40)])
        #expect(opener.expected == 2)
    }

    @Test func `Opener is incremental`() throws {
        var opener = try HPRecordOpener(contentKey: contentKey, contentIV: contentIV)
        var bodies: [[UInt8]] = []
        for byte in hpHex(first) + hpHex(second) {
            let out = try opener.feed([byte])
            bodies += out
        }
        #expect(bodies.count == 2)
        #expect(bodies[0] == hpHex("0400000100000061"))
    }

    @Test func `Opener accepts counter ahead of expected`() throws {
        var sealer = try HPRecordSealer(contentKey: contentKey, contentIV: contentIV, sequence: 3)
        var opener = try HPRecordOpener(contentKey: contentKey, contentIV: contentIV)
        let body: [UInt8] = [1, 2, 3, 4, 5]
        let wire = try sealer.seal(body) + sealer.seal(body)
        let bodies = try opener.feed(wire)
        #expect(bodies == [body, body])
        #expect(opener.expected == 5)
    }

    @Test func `Opener drops corrupt record and stays in sync`() throws {
        var sealer = try HPRecordSealer(contentKey: contentKey, contentIV: contentIV)
        var opener = try HPRecordOpener(contentKey: contentKey, contentIV: contentIV)
        var bad = try sealer.seal([9, 9])
        bad[2] ^= 0x01
        let good = try sealer.seal([7])
        let dropped = try opener.feed(bad)
        #expect(dropped.isEmpty)
        #expect(opener.expected == 1)
        let kept = try opener.feed(good)
        #expect(kept == [[7]])
        #expect(opener.expected == 2)
    }

    @Test func `Opener rejects bad length`() throws {
        var opener = try HPRecordOpener(contentKey: contentKey, contentIV: contentIV)
        #expect(throws: HPRecordError.self) { try opener.feed([0x00, 0x11, 0x00]) }
    }
}

@Suite struct HPRTCPTests {
    @Test func `Round trip from a host receiver report echoing our sender report`() {
        let ours: UInt32 = 0xaabb_ccdd
        let lsr: UInt32 = 0x1234_8000
        let dlsr: UInt32 = 0x0000_4000
        let block = HPRTCPReportBlock(
            ssrc: ours, fractionLost: 0, cumulativeLost: 0, extendedHighestSequence: 0, jitter: 0,
            lastSenderReport: lsr, delaySinceLastSenderReport: dlsr)
        let other = HPRTCPReportBlock(
            ssrc: 7, fractionLost: 0, cumulativeLost: 0, extendedHighestSequence: 0, jitter: 0, lastSenderReport: 1,
            delaySinceLastSenderReport: 1)
        let rr = HPRTCP.receiverReport(senderSSRC: 42, blocks: [other, block])
        let sr = HPRTCP.emptySenderReport(senderSSRC: 42, ntpSeconds: 1, ntpFraction: 2, rtpTimestamp: 3)
        let now = lsr &+ dlsr &+ 0x0000_0ccc
        let rtt = HPRTCP.roundTrip(in: sr + rr, about: ours, receivedAt: now)
        #expect(rtt.map { abs($0 - 0.05) < 0.001 } == true)
        #expect(HPRTCP.roundTrip(in: rr, about: 99, receivedAt: now) == nil)
        #expect(HPRTCP.roundTrip(in: rr, about: ours, receivedAt: lsr &+ dlsr &+ 0x0002_0000) == nil)
    }

    private let sender: UInt32 = 0xaabb_ccdd
    private let target: UInt32 = 0x0102_0304
    private let keyframe =
        "80c90001aabbccdd 84ce0004aabbccdd0000000001020304 07000000 81ce0002aabbccdd01020304 80c0000101020304"

    @Test func plaintexts() {
        #expect(HPRTCP.keyframeRequest(senderSSRC: sender, targetSSRC: target, firSequence: 7) == hpHex(keyframe))
        #expect(
            HPRTCP.nackCompound(senderSSRC: sender, mediaSSRC: target, lost: [100, 101, 103, 117, 140])
                == hpHex("80c90001aabbccdd81cd0005aabbccdd010203040064000500750000008c0000"))
        #expect(HPRTCP.ltrAck(senderSSRC: sender, donl: 0x1234) == hpHex("80cc0003aabbccdd0000000500001234"))
        #expect(HPRTCP.emptyReceiverReport(senderSSRC: sender) == hpHex("80c90001aabbccdd"))
        #expect(
            HPRTCP.pictureLossIndication(senderSSRC: sender, targetSSRC: target) == hpHex("81ce0002aabbccdd01020304"))
        #expect(HPRTCP.legacyFIR(targetSSRC: target) == hpHex("80c0000101020304"))
        #expect(
            HPRTCP.fullIntraRequest(senderSSRC: sender, targetSSRC: target, sequence: 7)
                == hpHex("84ce0004aabbccdd000000000102030407000000"))
    }

    @Test func `Sender report layout`() {
        let sr = HPRTCP.emptySenderReport(senderSSRC: 9, ntpSeconds: 1, ntpFraction: 2, rtpTimestamp: 3)
        #expect(sr == hpHex("80c8000600000009 00000001 00000002 00000003 00000000 00000000"))
        let live = HPRTCP.emptySenderReport(senderSSRC: 9)
        #expect(live.count == 28)
        #expect(live[0..<8] == sr[0..<8])
    }

    @Test func `Receiver report block layout`() {
        let block = HPRTCPReportBlock(
            ssrc: 0x1122_3344, fractionLost: 0x40, cumulativeLost: 0x010203, extendedHighestSequence: 0x0001_fffe,
            jitter: 0x384, lastSenderReport: 0xaabb_ccdd, delaySinceLastSenderReport: 0x0001_8000)
        #expect(
            HPRTCP.receiverReport(senderSSRC: 9, blocks: [block])
                == hpHex("81c900070000000911223344400102030001fffe00000384aabbccdd00018000"))
        #expect(HPRTCP.receiverReport(senderSSRC: 9, blocks: []) == hpHex("80c900010000 0009"))
    }

    @Test func `NACK wrap around`() {
        let nack = HPRTCP.genericNACK(senderSSRC: 1, mediaSSRC: 2, lost: [0xfffe, 0xffff, 1, 0xfffe])
        #expect(nack == hpHex("81cd0003 00000001 00000002 fffe0005"))
    }

    @Test func `SRTCP outputs and round trip`() throws {
        var sender = try HPSRTCPSender(masterBlob: srtcpBlob)
        let first = sender.protect(hpHex(keyframe))
        #expect(
            hpHexString(first)
                == "80c90001aabbccddf102c7a6d44d18b02b9e3ac6e4b100a82a0168497c4928ae84bfc52534aae5a266442f1eb3e99331800000006d09dc31795b00fa968e"
        )
        let ltr = HPRTCP.ltrAck(senderSSRC: self.sender, donl: 0x1234)
        let second = sender.protect(ltr)
        #expect(hpHexString(second) == "80cc0003aabbccdd73321f1bfe80620d80000001fac37922258b4f79bafb")

        let receiver = try HPSRTCPReceiver(masterBlob: srtcpBlob)
        #expect(receiver.unprotect(first) == hpHex(keyframe))
        #expect(receiver.unprotect(second) == ltr)
        var tampered = second
        tampered[10] ^= 1
        #expect(receiver.unprotect(tampered) == nil)
    }

    @Test func classification() {
        #expect(HPRTCP.classify(hpHex("80c90001aabbccdd")) == .rtcp)
        #expect(HPRTCP.classify(hpHex("80c8000600000009")) == .rtcp)
        #expect(HPRTCP.classify(hpHex("806500000000000011223344e61ff78171622103")) == .rtp)
        #expect(HPRTCP.classify(hpHex("80e400000000000011223344aa")) == .rtp)
        #expect(HPRTCP.classify([0]) == .invalid)
    }
}

@Suite struct HPPointerBlockTests {
    @Test func `Encrypted pointer block`() {
        let key = (100..<116).map { UInt8($0) }
        let block = hpHex("00000000000000000000ff0104d20237")
        let sealed = HPCrypto.aes128ECBEncrypt(key: key, blocks: block)
        #expect(hpHexString(sealed) == "5a8e07a1cd34c75988f2edfd55ccc3b4")
        #expect(HPCrypto.aes128ECBDecrypt(key: key, blocks: sealed) == block)
    }

    @Test func `Digests and HMAC`() {
        #expect(hpHexString(HPCrypto.sha1(Array("abc".utf8))) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(hpHexString(HPCrypto.sha256(Array("abc".utf8))).hasPrefix("ba7816bf8f01cfea"))
        #expect(hpHexString(HPCrypto.sha512(Array("abc".utf8))).hasPrefix("ddaf35a193617aba"))
        #expect(
            hpHexString(
                HPCrypto.hmacSHA1(
                    key: Array("key".utf8), data: Array("The quick brown fox jumps over the lazy dog".utf8)))
                == "de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9")
    }

    @Test func `CBC chaining matches one shot`() {
        let key = (0..<16).map { UInt8($0) }
        let data = (0..<64).map { UInt8($0 &* 3) }
        var whole = [UInt8](repeating: 7, count: 16)
        let all = HPCrypto.aes128CBCEncrypt(key: key, iv: &whole, plaintext: data)
        var split = [UInt8](repeating: 7, count: 16)
        let parts =
            HPCrypto.aes128CBCEncrypt(key: key, iv: &split, plaintext: Array(data[..<32]))
            + HPCrypto.aes128CBCEncrypt(key: key, iv: &split, plaintext: Array(data[32...]))
        #expect(all == parts)
        #expect(whole == split)
        var back = [UInt8](repeating: 7, count: 16)
        #expect(HPCrypto.aes128CBCDecrypt(key: key, iv: &back, ciphertext: all) == data)
    }

    @Test(arguments: [1, 15, 16, 17, 100, 1188, 1500, 4096])
    func `Reused ECB keystream matches CommonCrypto CTR`(size: Int) {
        let key = (0..<32).map { UInt8($0 &* 7 &+ 1) }
        let cipher = HPSRTPCipher(cipherKey: key, authKey: [UInt8](repeating: 9, count: 20))
        let data = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 5) }
        let carrying: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 0xff] + [UInt8](repeating: 0xff, count: 7) + [0xfa]
        for iv in [[UInt8](repeating: 0, count: 16), (0..<16).map { UInt8($0) }, carrying] {
            let mine = data.withUnsafeBytes { cipher.ctr(iv: iv, data: $0) }
            #expect(mine == HPCrypto.aes256CTRXor(key: key, iv: iv, data: data))
        }
    }
}
