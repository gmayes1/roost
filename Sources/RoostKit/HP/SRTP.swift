import CommonCrypto
import CryptoKit
import Foundation
import Synchronization

/// Errors from SRTP key setup.
public enum HPSRTPError: Error, Sendable, Equatable {
    case invalidMasterBlob(Int)
}

/// Session keys derived from a 46-byte master key and salt blob (RFC 3711 section 4.3).
public struct HPSRTPSessionKeys: Sendable, Equatable {
    /// 32-byte AES-256 cipher key.
    public let cipherKey: [UInt8]
    /// 20-byte HMAC-SHA1 key.
    public let authKey: [UInt8]
    /// 14-byte session salt.
    public let salt: [UInt8]
    fileprivate let cipher: HPSRTPCipher

    /// Derives the SRTP (labels 0 to 2) or SRTCP (labels 3 to 5) key set.
    public init(masterBlob: [UInt8], rtcp: Bool) throws {
        guard masterBlob.count == 46 else { throw HPSRTPError.invalidMasterBlob(masterBlob.count) }
        let masterKey = Array(masterBlob[..<32])
        let masterSalt = Array(masterBlob[32...])
        let base: UInt8 = rtcp ? 3 : 0
        func derive(label: UInt8, length: Int) -> [UInt8] {
            var x = masterSalt
            x[7] ^= label
            var out = [UInt8]()
            var counter: UInt16 = 0
            while out.count < length {
                out += HPCrypto.aes256ECBEncrypt(key: masterKey, blocks: x + hpBigEndian(counter))
                counter += 1
            }
            return Array(out.prefix(length))
        }
        cipherKey = derive(label: base, length: 32)
        authKey = derive(label: base + 1, length: 20)
        salt = derive(label: base + 2, length: 14)
        cipher = HPSRTPCipher(cipherKey: cipherKey, authKey: authKey)
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.cipherKey == b.cipherKey && a.authKey == b.authKey && a.salt == b.salt
    }

    fileprivate func iv(ssrc: UInt32, indexOffset: Int, index: UInt64, indexBytes: Int) -> [UInt8] {
        var iv = salt + [0, 0]
        for i in 0..<4 { iv[4 + i] ^= UInt8(truncatingIfNeeded: ssrc >> UInt32(24 - 8 * i)) }
        for i in 0..<indexBytes { iv[indexOffset + i] ^= UInt8(truncatingIfNeeded: index >> UInt64(8 * (indexBytes - 1 - i))) }
        return iv
    }
}

/// The AES-256 key schedule and keyed HMAC-SHA1 of one session key set, built once and reused for every packet.
/// AES-CTR runs as one ECB pass over the counter blocks followed by an XOR; the lock covers the shared cryptor
/// and its scratch space, so copies of the keys on different threads stay safe.
final class HPSRTPCipher: @unchecked Sendable {
    private struct State {
        let cryptor: CCCryptorRef
        var counters: [UInt8] = []
        var keystream: [UInt8] = []
    }

    private let state: Mutex<State>
    private let mac: HMAC<Insecure.SHA1>

    init(cipherKey: [UInt8], authKey: [UInt8]) {
        precondition(cipherKey.count == 32)
        var cryptor: CCCryptorRef?
        let status = cipherKey.withUnsafeBytes {
            CCCryptorCreate(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                $0.baseAddress, $0.count, nil, &cryptor)
        }
        precondition(status == kCCSuccess, "CCCryptorCreate failed: \(status)")
        state = Mutex(State(cryptor: cryptor!))
        mac = HMAC<Insecure.SHA1>(key: SymmetricKey(data: authKey))
    }

    deinit {
        state.withLock { _ = CCCryptorRelease($0.cryptor) }
    }

    /// Truncated HMAC-SHA1 tag over `parts`, in order.
    func tag(_ parts: UnsafeRawBufferPointer...) -> [UInt8] {
        var mac = mac
        for part in parts { mac.update(data: part) }
        return Array(mac.finalize()).prefix(hpTagLength).map { $0 }
    }

    /// Checks a received tag in constant time.
    func verify(_ parts: UnsafeRawBufferPointer..., against tag: UnsafeRawBufferPointer) -> Bool {
        var mac = mac
        for part in parts { mac.update(data: part) }
        var diff: UInt8 = 0
        mac.finalize().withUnsafeBytes { digest in
            for i in 0..<hpTagLength { diff |= digest[i] ^ tag[i] }
        }
        return diff == 0
    }

    /// XORs `data` with the AES-256-CTR keystream that starts at the 16-byte counter block `iv`,
    /// incrementing its low 64 bits as a big-endian integer, as CommonCrypto's CTR mode does.
    func ctr(iv: [UInt8], data: UnsafeRawBufferPointer) -> [UInt8] {
        guard !data.isEmpty else { return [] }
        precondition(iv.count == 16)
        let blocks = (data.count + 15) / 16
        let length = blocks * 16
        return state.withLock { state in
            if state.counters.count < length {
                state.counters = [UInt8](repeating: 0, count: length)
                state.keystream = [UInt8](repeating: 0, count: length)
            }
            let high = iv.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: 0, as: UInt64.self)) }
            var low = iv.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) }
            state.counters.withUnsafeMutableBytes { counters in
                for block in 0..<blocks {
                    counters.storeBytes(of: high.bigEndian, toByteOffset: block * 16, as: UInt64.self)
                    counters.storeBytes(of: low.bigEndian, toByteOffset: block * 16 + 8, as: UInt64.self)
                    low &+= 1
                }
            }
            let cryptor = state.cryptor
            var moved = 0
            let status = state.counters.withUnsafeBytes { input in
                state.keystream.withUnsafeMutableBytes { output in
                    CCCryptorUpdate(cryptor, input.baseAddress, length, output.baseAddress, output.count, &moved)
                }
            }
            precondition(status == kCCSuccess && moved == length, "CCCryptorUpdate failed: \(status)")
            return state.keystream.withUnsafeBytes { keystream in
                [UInt8](unsafeUninitializedCapacity: data.count) { out, count in
                    let words = data.count / 8
                    let target = UnsafeMutableRawBufferPointer(out)
                    for w in 0..<words {
                        let a = data.loadUnaligned(fromByteOffset: w * 8, as: UInt64.self)
                        let b = keystream.loadUnaligned(fromByteOffset: w * 8, as: UInt64.self)
                        target.storeBytes(of: a ^ b, toByteOffset: w * 8, as: UInt64.self)
                    }
                    for i in (words * 8)..<data.count { out[i] = data[i] ^ keystream[i] }
                    count = data.count
                }
            }
        }
    }
}

/// A decrypted RTP packet.
public struct HPRTPPacket: Sendable, Equatable {
    /// Marker bit.
    public var marker: Bool
    /// Payload type.
    public var payloadType: UInt8
    /// Sequence number.
    public var sequence: UInt16
    /// RTP timestamp.
    public var timestamp: UInt32
    /// Synchronisation source.
    public var ssrc: UInt32
    /// Rollover counter the packet authenticated under.
    public var rollover: UInt32
    /// Header bytes in clear, including any CSRC list and extension.
    public var header: [UInt8]
    /// Decrypted payload.
    public var payload: [UInt8]

    /// Rollover counter and sequence number as one 48-bit index.
    public var extendedSequence: UInt64 { UInt64(rollover) << 16 | UInt64(sequence) }
}

private let hpTagLength = 10

private func hpRTPHeaderLength(_ packet: [UInt8]) -> Int? {
    guard packet.count >= 12, packet[0] >> 6 == 2 else { return nil }
    var length = 12 + Int(packet[0] & 0x0f) * 4
    if packet[0] & 0x10 != 0 {
        guard packet.count >= length + 4 else { return nil }
        length += 4 + (Int(packet[length + 2]) << 8 | Int(packet[length + 3])) * 4
    }
    return length <= packet.count ? length : nil
}

private func hpSRTPCrypt(keys: HPSRTPSessionKeys, ssrc: UInt32, index: UInt64, payload: UnsafeRawBufferPointer) -> [UInt8] {
    keys.cipher.ctr(iv: keys.iv(ssrc: ssrc, indexOffset: 8, index: index, indexBytes: 6), data: payload)
}

/// Protects outgoing RTP packets with AES_256_CM_HMAC_SHA1_80.
public struct HPSRTPSender: Sendable {
    private let keys: HPSRTPSessionKeys
    /// Synchronisation source written into every packet.
    public let ssrc: UInt32
    /// Payload type written into every packet.
    public let payloadType: UInt8
    /// Sequence number of the next packet.
    public private(set) var sequence: UInt16
    /// Rollover counter of the next packet.
    public private(set) var rollover: UInt32
    /// RTP timestamp of the next packet.
    public private(set) var timestamp: UInt32
    /// Amount added to the timestamp after each packet.
    public let timestampIncrement: UInt32

    /// Creates a sender from a 46-byte master blob and initial packet state.
    public init(
        masterBlob: [UInt8], ssrc: UInt32, payloadType: UInt8, sequence: UInt16 = 0,
        rollover: UInt32 = 0, timestamp: UInt32 = 0, timestampIncrement: UInt32 = 0
    ) throws {
        keys = try HPSRTPSessionKeys(masterBlob: masterBlob, rtcp: false)
        self.ssrc = ssrc
        self.payloadType = payloadType
        self.sequence = sequence
        self.rollover = rollover
        self.timestamp = timestamp
        self.timestampIncrement = timestampIncrement
    }

    /// Builds and protects the next packet, then advances sequence, rollover and timestamp.
    public mutating func protect(payload: [UInt8], marker: Bool = false) -> [UInt8] {
        var header: [UInt8] = [0x80, (marker ? 0x80 : 0) | (payloadType & 0x7f)]
        header += hpBigEndian(sequence)
        header += hpBigEndian(timestamp)
        header += hpBigEndian(ssrc)
        let index = UInt64(rollover) << 16 | UInt64(sequence)
        let encrypted = payload.withUnsafeBytes { hpSRTPCrypt(keys: keys, ssrc: ssrc, index: index, payload: $0) }
        let roc = hpBigEndian(rollover)
        let tag = header.withUnsafeBytes { h in
            encrypted.withUnsafeBytes { e in roc.withUnsafeBytes { keys.cipher.tag(h, e, $0) } }
        }
        if sequence == .max { rollover &+= 1 }
        sequence &+= 1
        timestamp &+= timestampIncrement
        return header + encrypted + tag
    }
}

/// Authenticates and decrypts incoming SRTP packets with per-SSRC rollover tracking.
public struct HPSRTPReceiver: Sendable {
    private struct Stream: Sendable {
        var rollover: UInt32
        var highest: UInt16
    }

    private let keys: HPSRTPSessionKeys
    private var streams: [UInt32: Stream] = [:]

    /// Creates a receiver from a 46-byte master blob.
    public init(masterBlob: [UInt8]) throws {
        keys = try HPSRTPSessionKeys(masterBlob: masterBlob, rtcp: false)
    }

    /// Extended sequence (rollover and sequence) of the highest packet accepted for `ssrc`.
    public func extendedSequence(ssrc: UInt32) -> UInt64? {
        streams[ssrc].map { UInt64($0.rollover) << 16 | UInt64($0.highest) }
    }

    /// Returns the decrypted packet, or nil when the packet is malformed or fails authentication.
    public mutating func unprotect(_ packet: [UInt8]) -> HPRTPPacket? {
        guard let headerLength = hpRTPHeaderLength(packet), packet.count >= headerLength + hpTagLength else { return nil }
        let sequence = UInt16(packet[2]) << 8 | UInt16(packet[3])
        let timestamp = packet[4...7].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let ssrc = packet[8...11].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }

        let state = streams[ssrc]
        var guess = state?.rollover ?? 0
        if let state {
            if sequence < state.highest, state.highest - sequence > 0x7fff {
                guess &+= 1
            } else if sequence >= state.highest, sequence - state.highest > 0x7fff, guess > 0 {
                guess -= 1
            }
        }
        let keys = keys
        return packet.withUnsafeBytes { bytes -> HPRTPPacket? in
            let bodyEnd = bytes.count - hpTagLength
            let authenticated = UnsafeRawBufferPointer(rebasing: bytes[..<bodyEnd])
            let encrypted = UnsafeRawBufferPointer(rebasing: bytes[headerLength..<bodyEnd])
            let tag = UnsafeRawBufferPointer(rebasing: bytes[bodyEnd...])
            func authenticates(_ rollover: UInt32) -> Bool {
                withUnsafeBytes(of: rollover.bigEndian) { keys.cipher.verify(authenticated, $0, against: tag) }
            }
            let rollover: UInt32
            if authenticates(guess) {
                rollover = guess
            } else if guess < .max, authenticates(guess + 1) {
                rollover = guess + 1
            } else if guess > 0, authenticates(guess - 1) {
                rollover = guess - 1
            } else {
                return nil
            }
            let index = UInt64(rollover) << 16 | UInt64(sequence)
            let current = state.map { UInt64($0.rollover) << 16 | UInt64($0.highest) }
            if current == nil || index > current! {
                streams[ssrc] = Stream(rollover: rollover, highest: sequence)
            }
            return HPRTPPacket(
                marker: packet[1] & 0x80 != 0, payloadType: packet[1] & 0x7f, sequence: sequence,
                timestamp: timestamp, ssrc: ssrc, rollover: rollover, header: Array(packet[..<headerLength]),
                payload: hpSRTPCrypt(keys: keys, ssrc: ssrc, index: index, payload: encrypted))
        }
    }
}

/// Protects outgoing RTCP with one shared SRTCP index counter and the E bit set.
public struct HPSRTCPSender: Sendable {
    private let keys: HPSRTPSessionKeys
    /// Index assigned to the next packet.
    public private(set) var index: UInt32

    /// Creates a sender from a 46-byte master blob.
    public init(masterBlob: [UInt8], index: UInt32 = 0) throws {
        keys = try HPSRTPSessionKeys(masterBlob: masterBlob, rtcp: true)
        self.index = index & 0x7fff_ffff
    }

    /// Protects one RTCP packet or compound packet whose sender SSRC is at offset 4.
    public mutating func protect(_ rtcp: [UInt8]) -> [UInt8] {
        precondition(rtcp.count >= 8, "RTCP packet shorter than its header")
        let ssrc = rtcp[4...7].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let iv = keys.iv(ssrc: ssrc, indexOffset: 10, index: UInt64(index), indexBytes: 4)
        let encrypted = rtcp.withUnsafeBytes { keys.cipher.ctr(iv: iv, data: UnsafeRawBufferPointer(rebasing: $0[8...])) }
        let signed = Array(rtcp[..<8]) + encrypted + hpBigEndian(0x8000_0000 | index)
        index = (index + 1) & 0x7fff_ffff
        return signed + signed.withUnsafeBytes { keys.cipher.tag($0) }
    }
}

/// Authenticates and decrypts incoming SRTCP.
public struct HPSRTCPReceiver: Sendable {
    private let keys: HPSRTPSessionKeys

    /// Creates a receiver from a 46-byte master blob.
    public init(masterBlob: [UInt8]) throws {
        keys = try HPSRTPSessionKeys(masterBlob: masterBlob, rtcp: true)
    }

    /// Returns the plaintext RTCP, or nil when the packet is malformed or fails authentication.
    public func unprotect(_ packet: [UInt8]) -> [UInt8]? {
        guard packet.count >= 8 + 4 + hpTagLength else { return nil }
        let authentic = packet.withUnsafeBytes { bytes in
            keys.cipher.verify(
                UnsafeRawBufferPointer(rebasing: bytes[..<(bytes.count - hpTagLength)]),
                against: UnsafeRawBufferPointer(rebasing: bytes[(bytes.count - hpTagLength)...]))
        }
        guard authentic else { return nil }
        let signed = Array(packet[..<(packet.count - hpTagLength)])
        let trailer = signed.suffix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let body = Array(signed[8..<(signed.count - 4)])
        guard trailer & 0x8000_0000 != 0 else { return Array(signed[..<8]) + body }
        let ssrc = signed[4...7].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let iv = keys.iv(ssrc: ssrc, indexOffset: 10, index: UInt64(trailer & 0x7fff_ffff), indexBytes: 4)
        return Array(signed[..<8]) + body.withUnsafeBytes { keys.cipher.ctr(iv: iv, data: $0) }
    }
}

/// What a UDP datagram on the media ports contains.
public enum HPDatagramKind: Sendable, Equatable {
    case rtcp
    case rtp
    case invalid
}

/// One report block of an RTCP receiver report.
public struct HPRTCPReportBlock: Sendable, Equatable {
    public var ssrc: UInt32
    public var fractionLost: UInt8
    public var cumulativeLost: UInt32
    public var extendedHighestSequence: UInt32
    public var jitter: UInt32
    public var lastSenderReport: UInt32
    public var delaySinceLastSenderReport: UInt32

    /// Creates a report block; `cumulativeLost` keeps its low 24 bits.
    public init(
        ssrc: UInt32, fractionLost: UInt8, cumulativeLost: UInt32, extendedHighestSequence: UInt32,
        jitter: UInt32, lastSenderReport: UInt32, delaySinceLastSenderReport: UInt32
    ) {
        self.ssrc = ssrc
        self.fractionLost = fractionLost
        self.cumulativeLost = cumulativeLost
        self.extendedHighestSequence = extendedHighestSequence
        self.jitter = jitter
        self.lastSenderReport = lastSenderReport
        self.delaySinceLastSenderReport = delaySinceLastSenderReport
    }
}

/// Builders for the RTCP packets the viewer sends.
public enum HPRTCP {
    /// Classifies a datagram: RTCP when the second byte is 200 to 207, otherwise RTP when it parses as a version 2 header.
    public static func classify(_ datagram: [UInt8]) -> HPDatagramKind {
        guard datagram.count >= 2 else { return .invalid }
        if (200...207).contains(datagram[1]) { return .rtcp }
        return datagram.count >= 12 && datagram[0] >> 6 == 2 ? .rtp : .invalid
    }

    /// Receiver report with no blocks.
    public static func emptyReceiverReport(senderSSRC: UInt32) -> [UInt8] {
        [0x80, 0xc9, 0x00, 0x01] + hpBigEndian(senderSSRC)
    }

    /// Receiver report carrying up to 31 report blocks.
    public static func receiverReport(senderSSRC: UInt32, blocks: [HPRTCPReportBlock]) -> [UInt8] {
        precondition(blocks.count <= 31, "RC is a 5-bit field")
        var out: [UInt8] = [0x80 | UInt8(blocks.count), 0xc9]
        out += hpBigEndian(UInt16(1 + 6 * blocks.count))
        out += hpBigEndian(senderSSRC)
        for block in blocks {
            out += hpBigEndian(block.ssrc)
            out.append(block.fractionLost)
            out += hpBigEndian(block.cumulativeLost & 0x00ff_ffff).dropFirst()
            out += hpBigEndian(block.extendedHighestSequence)
            out += hpBigEndian(block.jitter)
            out += hpBigEndian(block.lastSenderReport)
            out += hpBigEndian(block.delaySinceLastSenderReport)
        }
        return out
    }

    /// Sender report with no blocks and the given NTP and RTP timestamps.
    public static func emptySenderReport(senderSSRC: UInt32, ntpSeconds: UInt32, ntpFraction: UInt32, rtpTimestamp: UInt32) -> [UInt8] {
        [0x80, 0xc8, 0x00, 0x06] + hpBigEndian(senderSSRC) + hpBigEndian(ntpSeconds) + hpBigEndian(ntpFraction)
            + hpBigEndian(rtpTimestamp) + [UInt8](repeating: 0, count: 8)
    }

    /// The middle 32 bits of an NTP timestamp (16.16 seconds), the unit RTCP uses for LSR and DLSR.
    public static func ntpMiddle(_ date: Date) -> UInt32 {
        let unix = date.timeIntervalSince1970
        let seconds = UInt64(Int64(unix.rounded(.down)) + 2_208_988_800)
        let fraction = UInt64((unix - unix.rounded(.down)) * 65536)
        return UInt32(truncatingIfNeeded: (seconds & 0xffff) << 16 | fraction)
    }

    /// The round trip from a host RTCP packet (SR or RR, alone or compound) that carries a report block about
    /// `ssrc`: now − LSR − DLSR (RFC 3550 §6.4.1). Nil when no block echoes one of our sender reports, or when the
    /// result is not between 0 and 1 second.
    public static func roundTrip(in packet: [UInt8], about ssrc: UInt32, receivedAt now: UInt32) -> Double? {
        var offset = 0
        while offset + 8 <= packet.count {
            let count = Int(packet[offset] & 0x1f)
            let type = packet[offset + 1]
            let words = Int(packet[offset + 2]) << 8 | Int(packet[offset + 3])
            let end = offset + 4 + words * 4
            guard end <= packet.count else { return nil }
            let first = type == 200 ? offset + 28 : type == 201 ? offset + 8 : end
            for block in 0..<count where type == 200 || type == 201 {
                let start = first + block * 24
                guard start + 24 <= end else { break }
                func word(_ at: Int) -> UInt32 { packet[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
                guard word(start) == ssrc else { continue }
                let lsr = word(start + 16), dlsr = word(start + 20)
                guard lsr != 0 else { continue }
                let units = now &- lsr &- dlsr
                let seconds = Double(units) / 65536
                return seconds < 1 ? seconds : nil
            }
            offset = end
        }
        return nil
    }

    /// Sender report stamped from the wall clock, with the RTP timestamp at 90 kHz.
    public static func emptySenderReport(senderSSRC: UInt32, now: Date = Date()) -> [UInt8] {
        let unix = now.timeIntervalSince1970
        let seconds = unix.rounded(.down)
        return emptySenderReport(
            senderSSRC: senderSSRC,
            ntpSeconds: UInt32(truncatingIfNeeded: Int64(seconds) + 2_208_988_800),
            ntpFraction: UInt32((unix - seconds) * 4_294_967_296.0),
            rtpTimestamp: UInt32(truncatingIfNeeded: Int64(seconds) * 90_000))
    }

    /// AVPF Full Intra Request (PT 206, FMT 4).
    public static func fullIntraRequest(senderSSRC: UInt32, targetSSRC: UInt32, sequence: UInt8) -> [UInt8] {
        [0x84, 0xce, 0x00, 0x04] + hpBigEndian(senderSSRC) + [0, 0, 0, 0] + hpBigEndian(targetSSRC) + [sequence, 0, 0, 0]
    }

    /// Picture Loss Indication (PT 206, FMT 1).
    public static func pictureLossIndication(senderSSRC: UInt32, targetSSRC: UInt32) -> [UInt8] {
        [0x81, 0xce, 0x00, 0x02] + hpBigEndian(senderSSRC) + hpBigEndian(targetSSRC)
    }

    /// Legacy RFC 2032 FIR (PT 192).
    public static func legacyFIR(targetSSRC: UInt32) -> [UInt8] {
        [0x80, 0xc0, 0x00, 0x01] + hpBigEndian(targetSSRC)
    }

    /// Generic NACK for the lost sequence numbers, packed into pid and bitmask entries.
    public static func genericNACK(senderSSRC: UInt32, mediaSSRC: UInt32, lost: [UInt16]) -> [UInt8] {
        guard let first = lost.first else { return [] }
        var entries: [(pid: UInt16, blp: UInt16)] = []
        for sequence in Set(lost).sorted(by: { $0 &- first < $1 &- first }) {
            if let last = entries.last, sequence != last.pid, sequence &- last.pid <= 16 {
                entries[entries.count - 1].blp |= 1 << (sequence &- last.pid - 1)
            } else {
                entries.append((sequence, 0))
            }
        }
        var out: [UInt8] = [0x81, 0xcd]
        out += hpBigEndian(UInt16(2 + entries.count))
        out += hpBigEndian(senderSSRC) + hpBigEndian(mediaSSRC)
        for entry in entries { out += hpBigEndian(entry.pid) + hpBigEndian(entry.blp) }
        return out
    }

    /// Compound packet: empty receiver report followed by a generic NACK.
    public static func nackCompound(senderSSRC: UInt32, mediaSSRC: UInt32, lost: [UInt16]) -> [UInt8] {
        emptyReceiverReport(senderSSRC: senderSSRC) + genericNACK(senderSSRC: senderSSRC, mediaSSRC: mediaSSRC, lost: lost)
    }

    /// Long-term-reference acknowledgement APP packet (PT 204, name word 5) carrying the DONL.
    public static func ltrAck(senderSSRC: UInt32, donl: UInt32) -> [UInt8] {
        [0x80, 0xcc, 0x00, 0x03] + hpBigEndian(senderSSRC) + hpBigEndian(5 as UInt32) + hpBigEndian(donl)
    }

    /// Default keyframe request: empty RR, AVPF FIR, PLI and legacy FIR for one target.
    public static func keyframeRequest(senderSSRC: UInt32, targetSSRC: UInt32, firSequence: UInt8) -> [UInt8] {
        emptyReceiverReport(senderSSRC: senderSSRC)
            + fullIntraRequest(senderSSRC: senderSSRC, targetSSRC: targetSSRC, sequence: firSequence)
            + pictureLossIndication(senderSSRC: senderSSRC, targetSSRC: targetSSRC)
            + legacyFIR(targetSSRC: targetSSRC)
    }
}
