import CommonCrypto
import Foundation
import Testing

@testable import RoostKit

private func bytes(hex: String) -> [UInt8] {
    var result: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        result.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return result
}

private func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

private func ecbEncrypt(key: [UInt8]) -> HPBlockEncrypt {
    { block in
        var output = [UInt8](repeating: 0, count: 32)
        var produced = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
            key, key.count, nil, block, block.count, &output, output.count, &produced
        )
        precondition(status == kCCSuccess)
        return Array(output[0..<16])
    }
}

private func ecbDecrypt(key: [UInt8], _ block: [UInt8]) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: 32)
    var produced = 0
    let status = CCCrypt(
        CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
        key, key.count, nil, block, block.count, &output, output.count, &produced
    )
    precondition(status == kCCSuccess)
    return Array(output[0..<16])
}

@Suite struct HPProtobufTests {
    @Test func `Round trip`() throws {
        var writer = HPProtobufWriter()
        writer.appendVarint(field: 1, 300)
        writer.appendVarint(field: 2, 0)
        writer.appendString(field: 3, "héllo")
        writer.appendMessage(field: 4) { inner in
            inner.appendVarint(field: 1, UInt64.max)
            inner.appendBytes(field: 2, [1, 2, 3])
        }
        let fields = try HPProtobufReader.fields(writer.bytes)
        #expect(fields.count == 4)
        #expect(fields.firstVarint(1) == 300)
        #expect(fields.firstVarint(2) == 0)
        #expect(fields.firstBytes(3) == Array("héllo".utf8))
        let inner = try HPProtobufReader.fields(try #require(fields.firstBytes(4)))
        #expect(inner.firstVarint(1) == UInt64.max)
        #expect(inner.firstBytes(2) == [1, 2, 3])
    }

    @Test func `Known encodings`() {
        var writer = HPProtobufWriter()
        writer.appendVarint(field: 1, 150)
        #expect(writer.bytes == [0x08, 0x96, 0x01])
    }

    @Test func `Truncated input throws`() {
        #expect(throws: HPProtobufError.truncated) { try HPProtobufReader.fields([0x12, 0x05, 0x01]) }
        #expect(throws: HPProtobufError.truncated) { try HPProtobufReader.fields([0x08, 0x80]) }
    }
}

@Suite struct HPZlibTests {
    @Test(arguments: [0, 1, 17, 1000, 300_000]) func `Round trip`(size: Int) throws {
        let data = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
        let compressed = try HPZlib.compress(data)
        #expect(compressed[0] == 0x78 && compressed[1] == 0x9c)
        #expect(
            Array(compressed.suffix(4))
                == {
                    var t: [UInt8] = []
                    HPWire.append32(&t, HPZlib.adler32(data))
                    return t
                }())
        #expect(try HPZlib.inflate(compressed) == data)
    }

    @Test func `Adler known value`() {
        #expect(HPZlib.adler32(Array("Wikipedia".utf8)) == 0x11E6_0398)
    }

    @Test func `Incremental inflate`() throws {
        let data = (0..<50_000).map { UInt8(truncatingIfNeeded: $0 / 7) }
        let compressed = try HPZlib.compress(data)
        let inflater = HPInflater()
        var output: [UInt8] = []
        for start in stride(from: 0, to: compressed.count, by: 97) {
            output.append(
                contentsOf: try inflater.inflate(Array(compressed[start..<min(start + 97, compressed.count)])))
        }
        #expect(output == data)
    }

    @Test func `Sync flushed stream without end marker`() throws {
        let message = bytes(
            hex:
                "1f000000000000000000003600000036789c62606060646060102b284dcac94cd62b2d49b3d02dc849ccccd32d49ad286140009e8cc32b7372f2b9caf38b725200000000ffff"
        )
        let body = Array(message[16...])
        #expect(Array(body.suffix(4)) == [0, 0, 0xff, 0xff])
        let inflated = try HPZlib.inflate(body)
        #expect(inflated.count == 54)
        let split = HPInflater()
        var pieces: [UInt8] = []
        pieces.append(contentsOf: try split.inflate(Array(body[0..<1])))
        pieces.append(contentsOf: try split.inflate(Array(body[1..<20])))
        pieces.append(contentsOf: try split.inflate(Array(body[20...])))
        #expect(pieces == inflated)
    }
}

@Suite struct HPPreludeVectorTests {
    @Test func `Viewer info`() {
        #expect(
            hex(HPMessages.viewerInfo())
                == "2100003e0001000000020000000600000001000000000000000f0000000300000000b0000c0390000000000040000000000000000000000000000000000000000000"
        )
        #expect(hex(HPMessages.viewerInfoFollowUp) == "120000010001000100000001")
        #expect(HPMessages.viewerInfoWithFollowUp().count == 78)
    }

    @Test func `Set encodings`() {
        #expect(
            hex(HPMessages.setEncodings())
                == "0200000d000003f2000003f3000003ea0000000600000010000004500000044cffffff210000044d00000451000004530000045500000456"
        )
        #expect(HPMessages.setEncodings().count == 56)
    }

    @Test func `Small messages`() {
        #expect(hex(HPMessages.setEncryptionToggle) == "1200000200010000")
        #expect(hex(HPMessages.fullFramebufferUpdateRequest()) == "030000000000ffffffff")
        #expect(hex(HPMessages.cursorPollRequest()) == "03010000000000010001")
        #expect(hex(HPMessages.keyEvent(down: true, keysym: 0xffe3)) == "040100000000ffe3")
        #expect(hex(HPMessages.keyEvent(down: false, keysym: 0x1000041)) == "0400000001000041")
        #expect(hex(HPMessages.autoPasteboard()) == "1500000100000000")
        #expect(hex(HPMessages.clipboardRequest()) == "0b00000000000000")
        #expect(HPMessages.clipboardRequest().count == 8)
        #expect(HPMessages.clipboardRequest(metadataOnly: true)[1] == 1)
    }
}

@Suite struct HPDisplayConfigurationTests {
    @Test func `1600 by 900 at scale 2`() {
        let message = HPMessages.setDisplayConfiguration(
            logicalWidth: 1600, logicalHeight: 900, scale: 2, name: "pippin Virtual Display")
        #expect(message.count == 308)
        #expect(
            hex(message)
                == "1d0001300001000100000000012870697070696e205669727475616c20446973706c61790000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000010000000443b8ba2f434fd17400000f00000008700000000000000007000500000c80000007080000064000000384404e0000000000000000000000000960000005dc000004b0000002ee404e0000000000000000000000000c80000007080000064000000384404e000000000000000000000000096000000546000004b0000002a3404e000000000000000000000000088a0000058600000445000002c3404e00000000000000000000"
        )
    }

    @Test func `Modes of worked example`() {
        let modes = HPMessages.displayModes(logicalWidth: 1600, logicalHeight: 900, scale: 2)
        #expect(
            modes.map { [$0.pixelWidth, $0.pixelHeight, $0.logicalWidth, $0.logicalHeight] } == [
                [3200, 1800, 1600, 900], [2400, 1500, 1200, 750], [3200, 1800, 1600, 900], [2400, 1350, 1200, 675],
                [2186, 1414, 1093, 707],
            ])
    }

    @Test func `Full HD first mode`() {
        let modes = HPMessages.displayModes(logicalWidth: 1920, logicalHeight: 1080, scale: 2)
        #expect(modes[0] == HPDisplayMode(pixelWidth: 3840, pixelHeight: 2160, logicalWidth: 1920, logicalHeight: 1080))
        let message = HPMessages.setDisplayConfiguration(logicalWidth: 1920, logicalHeight: 1080, scale: 2, name: "x")
        #expect(HPWire.u32(message, 12 + 0x9c) == 3840)
        #expect(HPWire.u32(message, 12 + 0x9c + 4) == 2160)
        #expect(HPWire.u32(message, 12 + 0x9c + 8) == 1920)
        #expect(HPWire.u32(message, 12 + 0x9c + 12) == 1080)
    }

    @Test func `HDR flag sets mode flags`() {
        let message = HPMessages.setDisplayConfiguration(
            logicalWidth: 1600, logicalHeight: 900, scale: 1, name: "x", hdr: true)
        #expect(HPWire.u32(message, 12 + 0x9c + 24) == 1)
    }
}

@Suite struct HPOfferTests {
    private func configuration(alt: Bool = false, sixty: Bool = true, ltr: Bool = true) -> HPOfferConfiguration {
        func key(_ seed: UInt8) -> [UInt8] { (0..<46).map { seed &+ UInt8($0) } }
        return HPOfferConfiguration(
            videoSSRC: 5, audioSSRC: 7,
            audioViewerKey: key(10), audioHostKey: key(60), videoViewerKey: key(110), videoHostKey: key(160),
            longTermReference: ltr, altSession: alt, sixtyFPS: sixty,
            uuid: Array(repeating: 0xab, count: 16),
            videoCallID: "11111111-2222-3333-4444-555555555555", audioCallID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
            timestampNanoseconds: 1_700_000_000_000_000_000
        )
    }

    @Test func `Video description matches vector`() {
        let description = HPOffer.videoDescription(ssrc: 5, longTermReference: true)
        #expect(description.count == 239)
        #expect(
            hex(description)
                == "080510011a7f087b120a0801100118c387032000120a0801100218c387032000120a0801100118c387032000120a0801100218c3870320001a49464c533b4d533a2d313b4c463a2d313b4c54523b43414241433b504f533a303b454f443a313b4854533a323b52523a333b41523a31362f392c352f383b58523a31362f392c352f383b20011a5e0864120a0801100118c387032000120a0801100218c3870320001a40464c533b4c463a2d313b504f533a353b454f443a313b4854533a323b52523a333b504f53453a343b41523a31362f392c352f383b58523a31362f392c352f383b200e30043801403f48016001"
        )
    }

    @Test func `Video description without LTR`() throws {
        let description = HPOffer.videoDescription(ssrc: 5, longTermReference: false)
        let text = String(decoding: description, as: UTF8.self)
        #expect(!text.contains("LTR;"))
        #expect(text.contains("FLS;MS:-1;LF:-1;CABAC;"))
        let fields = try HPProtobufReader.fields(description)
        #expect(fields.firstVarint(7) == 0)
    }

    @Test func `Audio description matches vector`() {
        #expect(hex(HPOffer.audioDescription(ssrc: 5, receiveAudio: true)) == "08051000180020ffbc0128003000")
        let silent = HPOffer.audioDescription(ssrc: 5, receiveAudio: false)
        #expect(hex(silent) == "08051000180020e807" + "28003000")
    }

    @Test func `Tier list matches vector`() {
        #expect(
            hex(HPOffer.audioTierList())
                == "4a0a08001080b489131880604a0b080010809bee02188080084a0908ea1f1000188080014a0508101084204a0b080010c0d1e123188080204a0b08001080dac409188080064a05080410e4324a0b080010808ece1c188080104a05080110ab024a0b08001080c2d72f18808040"
        )
    }

    @Test func flags() {
        #expect(HPOffer.flags(altSession: false, sixtyFPS: true) == 7)
        #expect(HPOffer.flags(altSession: true, sixtyFPS: true) == 5)
        #expect(HPOffer.flags(altSession: false, sixtyFPS: false) == 4)
        #expect(HPOffer.flags(altSession: true, sixtyFPS: false) == 4)
    }

    @Test func `Offer layout`() throws {
        let config = configuration()
        let offer = try HPOffer.build(config)
        let audioLength = HPWire.u16(offer, 10)
        let videoLength = HPWire.u16(offer, 12)
        #expect(offer[0] == 0x1c && offer[1] == 0)
        #expect(HPWire.u16(offer, 2) == audioLength + videoLength + 0xd8)
        #expect(offer.count == audioLength + videoLength + 0xd8 + 4)
        #expect(HPWire.u16(offer, 4) == 3)
        #expect(Array(offer[6..<10]) == [0, 0, 0, 7])
        #expect(HPWire.u16(offer, 14) == 0)
        #expect(Array(offer[16..<20]) == [0, 0, 0, 0])
        #expect(Array(offer[20..<36]) == Array(repeating: 0xab, count: 16))
        #expect(Array(offer[36..<82]) == config.audioViewerKey)
        #expect(Array(offer[82..<128]) == config.audioHostKey)
        #expect(Array(offer[0x80..<0x88]) == Array("bplist00".utf8))
        #expect(Array(offer[0x80 + audioLength..<0x80 + audioLength + 46]) == config.videoViewerKey)
        #expect(Array(offer[0x80 + audioLength + 46..<0x80 + audioLength + 92]) == config.videoHostKey)
        #expect(Array(offer[0x80 + audioLength + 0x5c..<0x80 + audioLength + 0x5c + 8]) == Array("bplist00".utf8))
        #expect(0x80 + audioLength + 0x5c + videoLength == offer.count)
    }

    @Test func `Offer flags variants`() throws {
        #expect(Array(try HPOffer.build(configuration(alt: true))[6..<10]) == [0, 0, 0, 5])
        #expect(Array(try HPOffer.build(configuration(sixty: false))[6..<10]) == [0, 0, 0, 4])
        #expect(Array(try HPOffer.build(configuration(alt: true, sixty: false))[6..<10]) == [0, 0, 0, 4])
    }

    @Test(arguments: [(7, "11111111-2222-3333-4444-555555555555"), (8, "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")])
    func `Plists carry the four keys`(mode: Int, callID: String) throws {
        let (audio, video) = try HPOffer.plists(configuration())
        let data = mode == 7 ? video : audio
        var format = PropertyListSerialization.PropertyListFormat.xml
        let object = try PropertyListSerialization.propertyList(from: Data(data), options: [], format: &format)
        #expect(format.rawValue == PropertyListSerialization.PropertyListFormat.binary.rawValue)
        let dictionary = try #require(object as? [String: Any])
        #expect(
            Set(dictionary.keys) == [
                "avcMediaStreamOptionRemoteEndpointInfo", "avcMediaStreamNegotiatorMode",
                "avcMediaStreamNegotiatorMediaBlob", "avcMediaStreamOptionCallID",
            ])
        #expect(dictionary["avcMediaStreamNegotiatorMode"] as? Int == mode)
        #expect(dictionary["avcMediaStreamOptionCallID"] as? String == callID)
        let info = try HPProtobufReader.fields(
            Array(try #require(dictionary["avcMediaStreamOptionRemoteEndpointInfo"] as? Data)))
        #expect(info.firstVarint(1) == 0 && info.firstVarint(2) == 1)
        #expect(info.firstBytes(4) == Array("1.0.0".utf8))
        let blob = try HPZlib.inflate(Array(try #require(dictionary["avcMediaStreamNegotiatorMediaBlob"] as? Data)))
        let fields = try HPProtobufReader.fields(blob)
        #expect(
            fields.map(\.number) == [1, 2, mode == 7 ? 5 : 3, 6, 8] + Array(repeating: 9, count: 10) + [13, 14, 16, 18])
        #expect(fields.firstVarint(13) == 1_700_000_000_000_000_000)
        #expect(fields.firstVarint(14) == 2)
        #expect(fields.firstVarint(18) == 1)
        if mode == 7 {
            #expect(fields.firstBytes(5) == HPOffer.videoDescription(ssrc: 5, longTermReference: true))
        } else {
            #expect(fields.firstBytes(3) == HPOffer.audioDescription(ssrc: 7, receiveAudio: true))
        }
    }

    @Test func `Rejects bad key length`() {
        var config = configuration()
        config.videoHostKey = [1, 2, 3]
        #expect(throws: HPOfferError.badKeyLength) { try HPOffer.build(config) }
    }

    private func answerPlist(blob: [UInt8]) throws -> [UInt8] {
        let dictionary: [String: Any] = [
            "avcMediaStreamNegotiatorMediaBlob": Data(try HPZlib.compress(blob)),
            "avcMediaStreamOptionCallID": "ANSWER",
        ]
        return Array(try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0))
    }

    @Test func `Answer parse`() throws {
        let protobuf = bytes(hex: "08012a0c080520801428a00b30043800")
        let plist = try answerPlist(blob: protobuf)
        let junkBefore: [UInt8] =
            Array("xx bplist junk bplist00 garbage".utf8) + [0x00, 0x62, 0x70]
            + (0..<40).map { UInt8(truncatingIfNeeded: $0 &* 7) }
        let junkAfter: [UInt8] = (0..<57).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) }
        var payload = junkBefore + plist + junkAfter
        let answer = try #require(HPOffer.parseAnswer(payload))
        #expect(answer == HPAnswer(width: 2560, height: 1440, tiles: 4, longTermReference: false))
        #expect(!answer.isDegenerate)

        payload = plist
        #expect(HPOffer.parseAnswer(payload) == answer)
        payload = Array("noise".utf8)
        #expect(HPOffer.parseAnswer(payload) == nil)
    }

    @Test func `Answer parse degenerate and LTR`() throws {
        var writer = HPProtobufWriter()
        writer.appendVarint(field: 1, 1)
        writer.appendMessage(field: 5) { video in
            video.appendVarint(field: 1, 5)
            video.appendVarint(field: 4, 0)
            video.appendVarint(field: 5, 0)
            video.appendVarint(field: 6, 4)
            video.appendVarint(field: 7, 1)
        }
        let answer = try #require(HPOffer.parseAnswer([1, 2, 3] + (try answerPlist(blob: writer.bytes))))
        #expect(answer.isDegenerate)
        #expect(answer.longTermReference)
    }

    @Test func `Own offer reads as degenerate answer`() throws {
        let (audio, video) = try HPOffer.plists(configuration())
        #expect(HPOffer.parseAnswer(audio) == nil)
        #expect(HPOffer.parseAnswer(video)?.isDegenerate == true)
    }
}

@Suite struct HPInputMessageTests {
    private let wrapKey = Array(UInt8(0x10)...UInt8(0x1f))

    @Test func `Pointer event vector`() {
        let contentKey = Array(UInt8(100)...UInt8(115))
        let message = HPMessages.pointerEvent(buttons: .left, x: 1234, y: 567, encrypt: ecbEncrypt(key: contentKey))
        #expect(hex(message) == "10005a8e07a1cd34c75988f2edfd55ccc3b4")
        #expect(hex(ecbDecrypt(key: contentKey, Array(message[2...]))) == "00000000000000000000ff0104d20237")
    }

    @Test func `Pointer button bits`() {
        let identity: HPBlockEncrypt = { $0 }
        let message = HPMessages.pointerEvent(
            buttons: [.right, .middle, .scrollDown], x: 0, y: 0xffff, encrypt: identity)
        #expect(message[0] == 0x10 && message[1] == 0)
        #expect(message[12] == 0xff)
        #expect(message[13] == 2 | 4 | 16)
        #expect(Array(message[14...]) == [0, 0, 0xff, 0xff])
    }

    @Test func `Session select share`() {
        let message = HPMessages.sessionSelectShare(consoleUser: "alice")
        #expect(HPWire.u16(message, 0) == 72)
        #expect(message.count == 74)
        let body = Array(message[2...])
        #expect(body[0] == 0 && body[1] == 2 && body[6] == 0)
        #expect(Array(body[8..<13]) == Array("alice".utf8))
        #expect(body[13...].allSatisfy { $0 == 0 })
    }

    @Test func `Session select alt`() {
        let message = HPMessages.sessionSelectAlt(
            username: "bob", password: "hunter2", encrypt: ecbEncrypt(key: wrapKey))
        #expect(HPWire.u16(message, 0) == 200)
        #expect(message.count == 202)
        let body = Array(message[2...])
        #expect(body[0] == 0 && body[1] == 2 && body[6] == 2)
        #expect(body[8..<0x48].allSatisfy { $0 == 0 })
        var user: [UInt8] = []
        var pass: [UInt8] = []
        for offset in stride(from: 0, to: 64, by: 16) {
            user += ecbDecrypt(key: wrapKey, Array(body[0x48 + offset..<0x48 + offset + 16]))
            pass += ecbDecrypt(key: wrapKey, Array(body[0x88 + offset..<0x88 + offset + 16]))
        }
        #expect(Array(user.prefix(3)) == Array("bob".utf8) && user.dropFirst(3).allSatisfy { $0 == 0 })
        #expect(Array(pass.prefix(7)) == Array("hunter2".utf8) && pass.dropFirst(7).allSatisfy { $0 == 0 })
    }

    @Test func `Session select prompt`() throws {
        var prompt: [UInt8] = [0x00, 0x4a, 0x00, 0x01, 0, 0, 0, 0b101, 9, 9, 9, 9]
        prompt += Array("mayes".utf8) + [UInt8](repeating: 0, count: 59)
        #expect(prompt.count == 76)
        #expect(HPSessionSelectPrompt.isPrompt(prefix: Array(prompt[0..<4])))
        #expect(!HPSessionSelectPrompt.isPrompt(prefix: [0, 0, 0, 0]))
        let parsed = try #require(HPSessionSelectPrompt.parse(prompt))
        #expect(parsed.consoleUser == "mayes")
        #expect(parsed.isAvailable(command: 0))
        #expect(!parsed.isAvailable(command: 1))
        #expect(parsed.isAvailable(command: 2))
        #expect(HPSessionSelectPrompt.parse(Array(prompt[0..<75])) == nil)
    }

    @Test func `Server init`() throws {
        var bytes: [UInt8] = [0x05, 0x00, 0x03, 0x20] + [UInt8](repeating: 0, count: 16)
        HPWire.append32(&bytes, 4)
        bytes += Array("Mac!".utf8) + [0xee]
        let parsed = try #require(HPServerInit.parse(bytes))
        #expect(parsed.value == HPServerInit(width: 1280, height: 800, name: "Mac!"))
        #expect(parsed.consumed == 28)
        #expect(HPServerInit.parse(Array(bytes[0..<27])) == nil)
    }
}

@Suite struct HPClipboardTests {
    @Test func `Build text message`() throws {
        let message = try HPClipboard.textMessage("héllo\nworld")
        #expect(Array(message[0..<4]) == [0x1f, 0, 0, 0])
        #expect(HPWire.u32(message, 4) == 0)
        #expect(HPWire.u32(message, 8) == 54)
        #expect(Int(HPWire.u32(message, 12)) == message.count - 16)
        let inflated = try HPZlib.inflate(Array(message[16...]))
        let reference = bytes(
            hex:
                "1f000000000000000000003600000036789c62606060646060102b284dcac94cd62b2d49b3d02dc849ccccd32d49ad286140009e8cc32b7372f2b9caf38b725200000000ffff"
        )
        let expected = try HPZlib.inflate(Array(reference[16...]))
        #expect(inflated.count == 54)
        #expect(inflated == expected)
        let archive =
            "00000001" + "00000016" + hex(Array("public.utf8-plain-text".utf8)) + "00000000" + "00000000" + "0000000c"
            + "68c3a96c6c6f0a776f726c64"
        #expect(hex(inflated) == archive)
    }

    @Test func `Decode given message`() throws {
        let parsed = try HPClipboard.parse(
            bytes(
                hex:
                    "1f000000000000000000003600000036789c62606060646060102b284dcac94cd62b2d49b3d02dc849ccccd32d49ad286140009e8cc32b7372f2b9caf38b725200000000ffff"
            ))
        #expect(!parsed.promiseOnly)
        #expect(parsed.uncompressedSize == 54)
        #expect(parsed.items == [HPClipboardItem(uti: "public.utf8-plain-text", data: Array("héllo\nworld".utf8))])
        #expect(HPClipboard.choose(from: parsed.items) == .text("héllo\nworld"))
    }

    @Test func `CRLF is normalised both ways`() throws {
        let message = try HPClipboard.textMessage("a\r\nb")
        let parsed = try HPClipboard.parse(message)
        #expect(parsed.items.first?.data == Array("a\nb".utf8))
        let item = HPClipboardItem(uti: "public.utf8-plain-text", data: Array("x\r\ny".utf8))
        #expect(HPClipboard.choose(from: [item]) == .text("x\ny"))
    }

    @Test func `PNG message round trip`() throws {
        let png: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]
        let parsed = try HPClipboard.parse(try HPClipboard.pngMessage(png))
        #expect(parsed.items == [HPClipboardItem(uti: "public.png", data: png)])
        #expect(HPClipboard.choose(from: parsed.items) == .png(png))
    }

    @Test func `Archive with aliases round trips`() throws {
        let item = HPClipboardItem(
            uti: "public.utf8-plain-text",
            aliases: [
                HPClipboardAlias(name: "com.apple.ostype", value: Array("utf8".utf8)),
                HPClipboardAlias(name: "public.mime-type", value: Array("text/plain;charset=utf-8".utf8)),
            ],
            data: Array("hi".utf8)
        )
        #expect(
            try HPClipboard.decodeArchive(
                HPClipboard.encodeArchive([item, HPClipboardItem(uti: "public.png", data: [1])])
            ).first == item)
        #expect(throws: HPClipboardError.truncated) { try HPClipboard.decodeArchive([0, 0, 0, 1, 0, 0]) }
    }

    @Test func `Empty pasteboard`() throws {
        var message: [UInt8] = [0x1f, 0, 0, 0]
        HPWire.append32(&message, 0)
        HPWire.append32(&message, 0)
        let body: [UInt8] = [0x78, 0x9c, 0x03, 0x00, 0, 0, 0, 1]
        HPWire.append32(&message, UInt32(body.count))
        let parsed = try HPClipboard.parse(message + body)
        #expect(parsed.items.isEmpty)
        #expect(HPClipboard.choose(from: parsed.items) == nil)
    }

    @Test func `Flavor preference`() {
        let utf16le = HPClipboardItem(
            uti: "public.utf16-plain-text", data: Array("héy".utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }))
        let utf16be = HPClipboardItem(
            uti: "public.utf16-external-plain-text", data: [0xfe, 0xff, 0x00, 0x41, 0x00, 0x42])
        let mac = HPClipboardItem(uti: "com.apple.traditional-mac-plain-text", data: [0x68, 0x8e])
        let png = HPClipboardItem(uti: "public.png", data: [9])
        let utf8 = HPClipboardItem(uti: "public.utf8-plain-text", data: Array("top".utf8))
        #expect(HPClipboard.choose(from: [png, utf16le, utf8]) == .text("top"))
        #expect(HPClipboard.choose(from: [png, utf16le]) == .text("héy"))
        #expect(HPClipboard.choose(from: [png, utf16be]) == .text("AB"))
        #expect(HPClipboard.choose(from: [png, mac]) == .text("hé"))
        #expect(HPClipboard.choose(from: [png]) == .png([9]))
        #expect(HPClipboard.choose(from: [HPClipboardItem(uti: "public.html", data: [1])]) == nil)
    }

    private func incompressibleMessage() throws -> (message: [UInt8], png: [UInt8]) {
        var state: UInt32 = 12345
        let png: [UInt8] = (0..<3000).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        }
        return (try HPClipboard.pngMessage(png), png)
    }

    @Test func `Reassembly across split records`() throws {
        let (message, png) = try incompressibleMessage()
        #expect(message.count > 2800)
        let pieces = stride(from: 0, to: message.count, by: 700).map {
            Array(message[$0..<min($0 + 700, message.count)])
        }
        #expect(pieces.count >= 4)
        var stream = HPHostStream()
        for piece in pieces.dropLast() {
            stream.appendRecord(piece)
            #expect(try stream.next() == nil)
        }
        stream.appendRecord(pieces[pieces.count - 1])
        let clipboard = try #require(try stream.next()?.clipboard)
        #expect(HPClipboard.choose(from: clipboard.items) == .png(png))
        #expect(stream.pendingCount == 0)
    }

    @Test func `Continuation excess is truncated`() throws {
        let (message, png) = try incompressibleMessage()
        var stream = HPHostStream()
        stream.appendRecord(Array(message[0..<700]))
        stream.appendRecord(Array(message[700...]) + [0x77, 0x77, 0x77])
        let clipboard = try #require(try stream.next()?.clipboard)
        #expect(HPClipboard.choose(from: clipboard.items) == .png(png))
        #expect(stream.pendingCount == 0)
        #expect(try stream.next() == nil)
    }

    @Test func `Bad archive does not poison the stream`() throws {
        var bad: [UInt8] = [0x1f, 0, 0, 0]
        HPWire.append32(&bad, 0)
        HPWire.append32(&bad, 9)
        HPWire.append32(&bad, 4)
        bad += [0x78, 0x9c, 0xff, 0xff]
        var stream = HPHostStream()
        stream.append(bad + [0x14, 0, 0, 4, 0, 1, 0, 2])
        _ = try? stream.next()
        #expect(try stream.next() == .miscStatus(HPMiscStatus(length: 4, version: 1, command: 2)))
    }
}

@Suite struct HPFramebufferWalkTests {
    private var vector: [UInt8] {
        bytes(
            hex:
                "000000030000000000000000000003f30002aabb000000000000000000000451004c0000050002d00a0005a000000000000000000001000000000000000000000000000000000000000000000000000000000000000005a00a0000000000000000000000000000000000000000000004000500100010000004500000000900000000"
        )
    }

    @Test func `Walks the PP acceptance vector`() throws {
        let (update, consumed) = try #require(try HPFramebufferUpdate.parse(vector))
        #expect(consumed == vector.count)
        #expect(update.rectangles.count == 3)
        #expect(update.rectangles[0] == .skipped(encoding: 1011, length: 2))
        let layout = try #require(update.rectangles[1].layout)
        #expect(layout.scaledWidth == 1280 && layout.scaledHeight == 720)
        #expect(layout.backingWidth == 2560 && layout.backingHeight == 1440)
        #expect(layout.displays.count == 1)
        #expect(layout.displays[0].pixel.bottom == 1440)
        #expect(layout.displays[0].pixel.right == 2560)
        #expect(layout.displays[0].pixel.top == 0 && layout.displays[0].pixel.left == 0)
        let cursor = try #require(update.rectangles[2].cursor)
        #expect(
            cursor == HPCursorRectangle(hotspotX: 4, hotspotY: 5, width: 16, height: 16, cacheId: 9, compressed: []))
    }

    @Test func `Every prefix is incomplete`() throws {
        let full = vector
        for length in 0..<full.count {
            #expect(try HPFramebufferUpdate.parse(Array(full[0..<length])) == nil, "prefix \(length)")
        }
    }

    @Test func `Trailing bytes are not consumed`() throws {
        let (_, consumed) = try #require(try HPFramebufferUpdate.parse(vector + [0x14, 0x00]))
        #expect(consumed == vector.count)
    }

    @Test func `Rekey and answer rectangles`() throws {
        var message: [UInt8] = [0, 0]
        HPWire.append16(&message, 2)
        message += [UInt8](repeating: 0, count: 8)
        HPWire.append32(&message, 1103)
        HPWire.append32(&message, 1)
        message += (0..<32).map { UInt8($0) }
        message += [UInt8](repeating: 0, count: 8)
        HPWire.append32(&message, 1010)
        HPWire.append16(&message, 3)
        message += [7, 8, 9]
        let (update, consumed) = try #require(try HPFramebufferUpdate.parse(message))
        #expect(consumed == message.count)
        #expect(
            update.rectangles[0]
                == .rekey(
                    HPRekeyRectangle(
                        generation: 1, wrappedKey: (0..<16).map { UInt8($0) }, wrappedIV: (16..<32).map { UInt8($0) })))
        #expect(update.rectangles[1] == .answer([7, 8, 9]))
    }

    @Test func `Skipped encodings`() throws {
        var message: [UInt8] = [0, 0]
        HPWire.append16(&message, 5)
        for (encoding, length) in [(1011, 1), (1002, 2), (1107, 3), (1109, 4), (1110, 5)] {
            message += [UInt8](repeating: 0, count: 8)
            HPWire.append32(&message, UInt32(encoding))
            HPWire.append16(&message, length)
            message += [UInt8](repeating: 0xcc, count: length)
        }
        let (update, _) = try #require(try HPFramebufferUpdate.parse(message))
        #expect(
            update.rectangles == [
                .skipped(encoding: 1011, length: 1), .skipped(encoding: 1002, length: 2),
                .skipped(encoding: 1107, length: 3),
                .skipped(encoding: 1109, length: 4), .skipped(encoding: 1110, length: 5),
            ])
    }

    @Test func `Unknown encoding throws`() {
        var message: [UInt8] = [0, 0, 0, 1] + [UInt8](repeating: 0, count: 8)
        HPWire.append32(&message, 7)
        #expect(throws: HPParseError.unknownEncoding(7)) { try HPFramebufferUpdate.parse(message) }
    }

    @Test func `Layout skips empty records`() throws {
        var data: [UInt8] = [0, 5]
        for value in [1280, 720, 2560, 1440] { HPWire.append16(&data, value) }
        data += [0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0]
        HPWire.append16(&data, 2)
        for pixelRight in [0, 2560] {
            data += [0x3f, 0xf0, 0, 0, 0, 0, 0, 0, 0x3f, 0xf0, 0, 0, 0, 0, 0, 0]
            HPWire.append32(&data, 77)
            for value in [0, 0, 720, pixelRight / 2, 0, 0, 1440, pixelRight] { HPWire.append16(&data, value) }
            data += [UInt8](repeating: 0, count: 20)
        }
        let layout = try #require(HPDisplayLayout.parse(data))
        #expect(layout.displays.count == 1)
        #expect(layout.displays[0].displayID == 77)
        #expect(layout.displays[0].pixel.width == 2560 && layout.displays[0].pixel.height == 1440)
    }

    @Test func `Host stream mixed messages`() throws {
        var stream = HPHostStream()
        let status: [UInt8] = [0x14, 0, 0, 4, 0, 1, 0, 2]
        let tick: [UInt8] = [0x14, 0, 0, 4, 0, 1, 0, 12]
        stream.append(status + tick + vector.prefix(10))
        #expect(try stream.next() == .miscStatus(HPMiscStatus(length: 4, version: 1, command: 2)))
        let tickStatus = try #require(try stream.next()?.miscStatus)
        #expect(tickStatus.isTick)
        #expect(try stream.next() == nil)
        stream.append(Array(vector[10...]))
        let update = try #require(try stream.next()?.framebufferUpdate)
        #expect(update.rectangles.count == 3)
        #expect(try stream.next() == nil)
        stream.append([0x77])
        #expect(throws: HPParseError.unknownMessage(0x77)) { try stream.next() }
    }
}

@Suite struct HPCursorTests {
    private func store(width: Int, height: Int, pixels: [UInt8], alpha: [UInt8]) throws -> [UInt8] {
        try HPZlib.compress(pixels + alpha)
    }

    @Test func `Decode premultiplies with separate alpha plane`() throws {
        let pixels: [UInt8] = [
            10, 20, 30, 0x99, 200, 100, 50, 0x99,
            255, 255, 255, 0x99, 80, 160, 240, 0x99,
        ]
        let alpha: [UInt8] = [255, 128, 0, 64]
        let image = try HPCursorDecoder.decode(
            width: 2, height: 2, hotspotX: 1, hotspotY: 0,
            compressed: try store(width: 2, height: 2, pixels: pixels, alpha: alpha))
        #expect(image.width == 2 && image.height == 2 && image.hotspotX == 1 && image.hotspotY == 0)
        #expect(Array(image.bgra[0..<4]) == [10, 20, 30, 255])
        #expect(Array(image.bgra[8..<12]) == [0, 0, 0, 0])
        for (index, value) in [200, 100, 50].enumerated() {
            let expected = Double(value) * 128 / 255
            #expect(abs(Double(image.bgra[4 + index]) - expected) <= 1)
        }
        #expect(image.bgra[7] == 128)
        for (index, value) in [80, 160, 240].enumerated() {
            let expected = Double(value) * 64 / 255
            #expect(abs(Double(image.bgra[12 + index]) - expected) <= 1)
        }
        #expect(image.bgra[15] == 64)
    }

    @Test func `Short data throws`() throws {
        let compressed = try HPZlib.compress([UInt8](repeating: 1, count: 10))
        #expect(throws: HPCursorError.shortData) {
            try HPCursorDecoder.decode(width: 2, height: 2, hotspotX: 0, hotspotY: 0, compressed: compressed)
        }
        #expect(throws: HPCursorError.badSize) {
            try HPCursorDecoder.decode(width: 0, height: 2, hotspotX: 0, hotspotY: 0, compressed: compressed)
        }
    }

    @Test func `Cache store select and miss`() throws {
        var cache = HPCursorCache()
        let compressed = try store(width: 1, height: 1, pixels: [1, 2, 3, 0], alpha: [255])
        let storeRect = HPCursorRectangle(
            hotspotX: 0, hotspotY: 0, width: 1, height: 1, cacheId: 1000, compressed: compressed)
        let stored = try #require(try cache.apply(storeRect).shape)
        #expect(stored.bgra == [1, 2, 3, 255])
        let select = HPCursorRectangle(hotspotX: 4, hotspotY: 5, width: 16, height: 16, cacheId: 1000, compressed: [])
        #expect(try cache.apply(select) == .shape(stored))
        let miss = HPCursorRectangle(hotspotX: 0, hotspotY: 0, width: 0, height: 0, cacheId: 9, compressed: [])
        #expect(try cache.apply(miss) == .miss(cacheId: 9))
    }

    @Test func `Cache caps at 64 with least-recently-used eviction`() {
        var cache = HPCursorCache()
        func image(_ value: UInt8) -> HPCursorImage {
            HPCursorImage(width: 1, height: 1, hotspotX: 0, hotspotY: 0, bgra: [value, 0, 0, 255])
        }
        for id in 0..<64 { cache.store(image(UInt8(id)), for: UInt32(id)) }
        #expect(cache.count == 64)
        _ = try? cache.apply(
            HPCursorRectangle(hotspotX: 0, hotspotY: 0, width: 0, height: 0, cacheId: 0, compressed: []))
        for id in 64..<70 { cache.store(image(UInt8(id)), for: UInt32(id)) }
        #expect(cache.count == 64)
        #expect(cache.image(for: 0) != nil)
        for id in 1...6 { #expect(cache.image(for: UInt32(id)) == nil) }
        #expect(cache.image(for: 7) != nil)
        #expect(cache.image(for: 69) != nil)
    }
}

extension HPHostMessage {
    fileprivate var clipboard: HPClipboardMessage? {
        if case .clipboard(let message) = self { return message }
        return nil
    }

    fileprivate var miscStatus: HPMiscStatus? {
        if case .miscStatus(let status) = self { return status }
        return nil
    }

    fileprivate var framebufferUpdate: HPFramebufferUpdate? {
        if case .framebufferUpdate(let update) = self { return update }
        return nil
    }
}

extension HPCursorUpdate {
    fileprivate var shape: HPCursorImage? {
        if case .shape(let image) = self { return image }
        return nil
    }
}

extension HPRectangle {
    fileprivate var layout: HPDisplayLayout? {
        if case .layout(let layout) = self { return layout }
        return nil
    }

    fileprivate var cursor: HPCursorRectangle? {
        if case .cursor(let cursor) = self { return cursor }
        return nil
    }
}
