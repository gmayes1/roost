import Foundation

/// Failures raised while building the media offer.
public enum HPOfferError: Error, Equatable {
    case badKeyLength
    case badUUIDLength
    case offerTooLarge
}

/// Inputs for the 0x1c MediaStreamOptions offer.
public struct HPOfferConfiguration: Sendable {
    public var videoSSRC: UInt32
    public var audioSSRC: UInt32
    public var audioViewerKey: [UInt8]
    public var audioHostKey: [UInt8]
    public var videoViewerKey: [UInt8]
    public var videoHostKey: [UInt8]
    public var longTermReference: Bool
    public var receiveAudio: Bool
    public var altSession: Bool
    public var sixtyFPS: Bool
    public var clientString: String
    public var endpointModel: String
    public var endpointVersion: String
    public var endpointBuild: String
    public var uuid: [UInt8]?
    public var videoCallID: String?
    public var audioCallID: String?
    public var timestampNanoseconds: UInt64?

    public init(
        videoSSRC: UInt32,
        audioSSRC: UInt32,
        audioViewerKey: [UInt8],
        audioHostKey: [UInt8],
        videoViewerKey: [UInt8],
        videoHostKey: [UInt8],
        longTermReference: Bool = true,
        receiveAudio: Bool = true,
        altSession: Bool = false,
        sixtyFPS: Bool = true,
        clientString: String = "Roost",
        endpointModel: String = "iOS-arm64",
        endpointVersion: String = "1.0.0",
        endpointBuild: String = "27.1",
        uuid: [UInt8]? = nil,
        videoCallID: String? = nil,
        audioCallID: String? = nil,
        timestampNanoseconds: UInt64? = nil
    ) {
        self.videoSSRC = videoSSRC
        self.audioSSRC = audioSSRC
        self.audioViewerKey = audioViewerKey
        self.audioHostKey = audioHostKey
        self.videoViewerKey = videoViewerKey
        self.videoHostKey = videoHostKey
        self.longTermReference = longTermReference
        self.receiveAudio = receiveAudio
        self.altSession = altSession
        self.sixtyFPS = sixtyFPS
        self.clientString = clientString
        self.endpointModel = endpointModel
        self.endpointVersion = endpointVersion
        self.endpointBuild = endpointBuild
        self.uuid = uuid
        self.videoCallID = videoCallID
        self.audioCallID = audioCallID
        self.timestampNanoseconds = timestampNanoseconds
    }
}

/// The video answer fields read from the host's reply to the offer.
public struct HPAnswer: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var tiles: Int
    public var longTermReference: Bool

    /// True while the host encoder has not settled and reports a zero canvas.
    public var isDegenerate: Bool { width == 0 || height == 0 }
}

/// Builder for the media offer and parser for the host's answer.
public enum HPOffer {
    static let blobKey = "avcMediaStreamNegotiatorMediaBlob"

    /// The message flags word: bit 2 always, bit 0 for 60 fps, bit 1 for 60 fps on a second stream outside alt sessions.
    public static func flags(altSession: Bool, sixtyFPS: Bool) -> UInt32 {
        var value: UInt32 = 4
        if sixtyFPS {
            value |= 1
            if !altSession { value |= 2 }
        }
        return value
    }

    static let tierList: [(UInt64, UInt64, UInt64?)] = [
        (0, 40_000_000, 12288), (0, 6_000_000, 131_072), (4074, 0, 16384), (16, 4100, nil), (0, 75_000_000, 524_288),
        (0, 20_000_000, 98304), (4, 6500, nil), (0, 60_000_000, 262_144), (1, 299, nil), (0, 100_000_000, 1_048_576),
    ]

    /// The ten audio bitrate tier entries as field 9 records.
    public static func audioTierList() -> [UInt8] {
        var writer = HPProtobufWriter()
        for tier in tierList {
            writer.appendMessage(field: 9) { entry in
                entry.appendVarint(field: 1, tier.0)
                entry.appendVarint(field: 2, tier.1)
                if let third = tier.2 { entry.appendVarint(field: 3, third) }
            }
        }
        return writer.bytes
    }

    /// The video description protobuf (MediaBlob field 5).
    public static func videoDescription(ssrc: UInt32, longTermReference: Bool) -> [UInt8] {
        let bankAParameters = longTermReference
            ? "FLS;MS:-1;LF:-1;LTR;CABAC;POS:0;EOD:1;HTS:2;RR:3;AR:16/9,5/8;XR:16/9,5/8;"
            : "FLS;MS:-1;LF:-1;CABAC;POS:0;EOD:1;HTS:2;RR:3;AR:16/9,5/8;XR:16/9,5/8;"
        let bankBParameters = "FLS;LF:-1;POS:5;EOD:1;HTS:2;RR:3;POSE:4;AR:16/9,5/8;XR:16/9,5/8;"
        func resolution(_ writer: inout HPProtobufWriter, _ index: UInt64) {
            writer.appendMessage(field: 2) { entry in
                entry.appendVarint(field: 1, 1)
                entry.appendVarint(field: 2, index)
                entry.appendVarint(field: 3, 50115)
                entry.appendVarint(field: 4, 0)
            }
        }
        var writer = HPProtobufWriter()
        writer.appendVarint(field: 1, UInt64(ssrc))
        writer.appendVarint(field: 2, 1)
        writer.appendMessage(field: 3) { bank in
            bank.appendVarint(field: 1, 123)
            for index: UInt64 in [1, 2, 1, 2] { resolution(&bank, index) }
            bank.appendString(field: 3, bankAParameters)
            bank.appendVarint(field: 4, 1)
        }
        writer.appendMessage(field: 3) { bank in
            bank.appendVarint(field: 1, 100)
            for index: UInt64 in [1, 2] { resolution(&bank, index) }
            bank.appendString(field: 3, bankBParameters)
            bank.appendVarint(field: 4, 14)
        }
        writer.appendVarint(field: 6, 4)
        writer.appendVarint(field: 7, longTermReference ? 1 : 0)
        writer.appendVarint(field: 8, 63)
        writer.appendVarint(field: 9, 1)
        writer.appendVarint(field: 12, 1)
        return writer.bytes
    }

    /// The audio description protobuf (MediaBlob field 3).
    public static func audioDescription(ssrc: UInt32, receiveAudio: Bool) -> [UInt8] {
        var writer = HPProtobufWriter()
        writer.appendVarint(field: 1, UInt64(ssrc))
        writer.appendVarint(field: 2, 0)
        writer.appendVarint(field: 3, 0)
        writer.appendVarint(field: 4, receiveAudio ? 24191 : 1000)
        writer.appendVarint(field: 5, 0)
        writer.appendVarint(field: 6, 0)
        return writer.bytes
    }

    /// The endpoint-info protobuf; each string is capped at 127 bytes.
    public static func endpointInfo(model: String, version: String, build: String) -> [UInt8] {
        var writer = HPProtobufWriter()
        writer.appendVarint(field: 1, 0)
        writer.appendVarint(field: 2, 1)
        writer.appendBytes(field: 3, Array(model.utf8.prefix(127)))
        writer.appendBytes(field: 4, Array(version.utf8.prefix(127)))
        writer.appendBytes(field: 5, Array(build.utf8.prefix(127)))
        return writer.bytes
    }

    /// The MediaBlob protobuf; `isVideo` selects field 5 (mode 7) or field 3 (mode 8).
    public static func mediaBlob(description: [UInt8], isVideo: Bool, clientString: String, timestampNanoseconds: UInt64) -> [UInt8] {
        var writer = HPProtobufWriter()
        writer.appendVarint(field: 1, 1)
        writer.appendVarint(field: 2, 1)
        writer.appendBytes(field: isVideo ? 5 : 3, description)
        writer.appendString(field: 6, clientString)
        writer.appendVarint(field: 8, 0)
        writer.appendRaw(audioTierList())
        writer.appendVarint(field: 13, timestampNanoseconds)
        writer.appendVarint(field: 14, 2)
        writer.appendVarint(field: 16, 0)
        writer.appendVarint(field: 18, 1)
        return writer.bytes
    }

    /// One offer plist (binary format) wrapping the zlib-compressed MediaBlob.
    public static func offerPlist(mode: Int, blob: [UInt8], endpointInfo: [UInt8], callID: String) throws -> [UInt8] {
        let dictionary: [String: Any] = [
            "avcMediaStreamOptionRemoteEndpointInfo": Data(endpointInfo),
            "avcMediaStreamNegotiatorMode": mode,
            blobKey: Data(try HPZlib.compress(blob)),
            "avcMediaStreamOptionCallID": callID,
        ]
        return Array(try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0))
    }

    /// The audio and video offer plists for `configuration`.
    public static func plists(_ configuration: HPOfferConfiguration) throws -> (audio: [UInt8], video: [UInt8]) {
        let timestamp = configuration.timestampNanoseconds ?? UInt64(Date().timeIntervalSince1970 * 1_000_000_000)
        let info = endpointInfo(model: configuration.endpointModel, version: configuration.endpointVersion, build: configuration.endpointBuild)
        let videoBlob = mediaBlob(
            description: videoDescription(ssrc: configuration.videoSSRC, longTermReference: configuration.longTermReference),
            isVideo: true, clientString: configuration.clientString, timestampNanoseconds: timestamp
        )
        let audioBlob = mediaBlob(
            description: audioDescription(ssrc: configuration.audioSSRC, receiveAudio: configuration.receiveAudio),
            isVideo: false, clientString: configuration.clientString, timestampNanoseconds: timestamp
        )
        let video = try offerPlist(mode: 7, blob: videoBlob, endpointInfo: info, callID: configuration.videoCallID ?? UUID().uuidString)
        let audio = try offerPlist(mode: 8, blob: audioBlob, endpointInfo: info, callID: configuration.audioCallID ?? UUID().uuidString)
        return (audio, video)
    }

    /// The complete 0x1c MediaStreamOptions message.
    public static func build(_ configuration: HPOfferConfiguration) throws -> [UInt8] {
        for key in [configuration.audioViewerKey, configuration.audioHostKey, configuration.videoViewerKey, configuration.videoHostKey] {
            guard key.count == 46 else { throw HPOfferError.badKeyLength }
        }
        let uuid = configuration.uuid ?? withUnsafeBytes(of: UUID().uuid) { Array($0) }
        guard uuid.count == 16 else { throw HPOfferError.badUUIDLength }
        let (audio, video) = try plists(configuration)
        guard audio.count <= 0xffff, video.count <= 0xffff, audio.count + video.count + 0xd8 <= 0xffff else {
            throw HPOfferError.offerTooLarge
        }
        var bytes: [UInt8] = [0x1c, 0x00]
        HPWire.append16(&bytes, audio.count + video.count + 0xd8)
        HPWire.append16(&bytes, 3)
        HPWire.append32(&bytes, flags(altSession: configuration.altSession, sixtyFPS: configuration.sixtyFPS))
        HPWire.append16(&bytes, audio.count)
        HPWire.append16(&bytes, video.count)
        HPWire.append16(&bytes, 0)
        HPWire.append32(&bytes, 0)
        bytes.append(contentsOf: uuid)
        bytes.append(contentsOf: configuration.audioViewerKey)
        bytes.append(contentsOf: configuration.audioHostKey)
        bytes.append(contentsOf: audio)
        bytes.append(contentsOf: configuration.videoViewerKey)
        bytes.append(contentsOf: configuration.videoHostKey)
        bytes.append(contentsOf: video)
        return bytes
    }

    /// Finds the embedded binary plist in a 1010 payload and reads the video answer from it.
    public static func parseAnswer(_ payload: [UInt8]) -> HPAnswer? {
        let magic: [UInt8] = Array("bplist00".utf8)
        guard payload.count >= magic.count else { return nil }
        for start in 0...(payload.count - magic.count) where payload[start] == magic[0] {
            guard Array(payload[start..<start + magic.count]) == magic else { continue }
            for length in candidateLengths(payload, start: start) {
                let data = Data(payload[start..<start + length])
                guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                      let dictionary = object as? [String: Any],
                      let blob = dictionary[blobKey] as? Data,
                      let answer = answer(fromBlob: Array(blob)) else { continue }
                return answer
            }
        }
        return nil
    }

    private static func candidateLengths(_ payload: [UInt8], start: Int) -> [Int] {
        var lengths: [Int] = []
        let remaining = payload.count - start
        guard remaining >= 40 else { return lengths }
        for length in 40...remaining {
            let trailer = start + length - 32
            let offsetSize = Int(payload[trailer + 6])
            let referenceSize = Int(payload[trailer + 7])
            guard (1...8).contains(offsetSize), (1...8).contains(referenceSize) else { continue }
            var objectCount: UInt64 = 0
            var tableOffset: UInt64 = 0
            for index in 0..<8 {
                objectCount = objectCount << 8 | UInt64(payload[trailer + 8 + index])
                tableOffset = tableOffset << 8 | UInt64(payload[trailer + 24 + index])
            }
            guard objectCount > 0, objectCount < 0x1_0000_0000, tableOffset < UInt64(length) else { continue }
            if tableOffset + objectCount * UInt64(offsetSize) + 32 == UInt64(length) { lengths.append(length) }
        }
        return lengths
    }

    private static func answer(fromBlob compressed: [UInt8]) -> HPAnswer? {
        guard let inflated = try? HPZlib.inflate(compressed),
              let top = try? HPProtobufReader.fields(inflated),
              let video = top.firstBytes(5),
              let fields = try? HPProtobufReader.fields(video) else { return nil }
        return HPAnswer(
            width: Int(fields.firstVarint(4) ?? 0),
            height: Int(fields.firstVarint(5) ?? 0),
            tiles: Int(fields.firstVarint(6) ?? 0),
            longTermReference: (fields.firstVarint(7) ?? 0) != 0
        )
    }
}
