import Foundation

/// A decrypted RTP packet as delivered to the video layer; `arrival` is seconds on any monotonic clock.
public struct HPVideoPacket: Sendable, Equatable {
    public var ssrc: UInt32
    public var sequence: UInt16
    public var timestamp: UInt32
    public var marker: Bool
    public var payload: [UInt8]
    public var arrival: Double

    /// Creates a packet from its RTP header fields and decrypted payload.
    public init(ssrc: UInt32, sequence: UInt16, timestamp: UInt32, marker: Bool, payload: [UInt8], arrival: Double) {
        self.ssrc = ssrc
        self.sequence = sequence
        self.timestamp = timestamp
        self.marker = marker
        self.payload = payload
        self.arrival = arrival
    }
}

/// One HEVC NAL unit (2-byte header plus payload, no start code) with its decoding-order number.
public struct HPNALUnit: Sendable, Equatable {
    public var bytes: [UInt8]
    public var donl: UInt16

    /// Creates a NAL unit from its bytes and DONL.
    public init(bytes: [UInt8], donl: UInt16) {
        self.bytes = bytes
        self.donl = donl
    }

    /// The HEVC NAL unit type (0...63), or -1 when the NAL is too short.
    public var type: Int { bytes.count < 2 ? -1 : Int((bytes[0] >> 1) & 0x3f) }

    /// True for IRAP pictures (NAL types 16 through 21).
    public var isIRAP: Bool { HPParameterSets.isIRAP(nalType: type) }

    /// True for video coding layer NAL units (types 0 through 31).
    public var isVCL: Bool { type >= 0 && type <= 31 }
}

/// Apple's RFC 7798 HEVC payload variant with DONL in every packet and fragment.
public struct HPHEVCDepacketizer: Sendable {
    private struct Fragment: Sendable {
        var bytes: [UInt8]
        var donl: UInt16
        var lastSequence: UInt16
        var type: UInt8
    }

    private var fragments: [UInt32: Fragment] = [:]

    /// Creates an empty depacketizer.
    public init() {}

    /// Discards any unfinished fragmentation unit for one SSRC, or for all when nil.
    public mutating func reset(ssrc: UInt32? = nil) {
        if let ssrc { fragments[ssrc] = nil } else { fragments.removeAll() }
    }

    /// Consumes one packet and returns the NAL units it completes, in order.
    public mutating func depacketize(_ packet: HPVideoPacket) -> [HPNALUnit] {
        let p = packet.payload
        guard p.count >= 4 else {
            fragments[packet.ssrc] = nil
            return []
        }
        let type = Int((p[0] >> 1) & 0x3f)
        switch type {
        case 49:
            return fragment(packet)
        case 48:
            fragments[packet.ssrc] = nil
            let donl = UInt16(p[2]) << 8 | UInt16(p[3])
            var out: [HPNALUnit] = []
            var i = 4
            while i + 2 <= p.count {
                let size = Int(p[i]) << 8 | Int(p[i + 1])
                i += 2
                if size == 0 || i + size > p.count { break }
                out.append(HPNALUnit(bytes: Array(p[i ..< i + size]), donl: donl))
                i += size
            }
            return out
        case 0 ... 47:
            fragments[packet.ssrc] = nil
            let donl = UInt16(p[2]) << 8 | UInt16(p[3])
            return [HPNALUnit(bytes: [p[0], p[1]] + p[4...], donl: donl)]
        default:
            fragments[packet.ssrc] = nil
            return []
        }
    }

    private mutating func fragment(_ packet: HPVideoPacket) -> [HPNALUnit] {
        let p = packet.payload
        guard p.count >= 5 else {
            fragments[packet.ssrc] = nil
            return []
        }
        let fu = p[2]
        let start = fu & 0x80 != 0
        let end = fu & 0x40 != 0
        let type = fu & 0x3f
        let donl = UInt16(p[3]) << 8 | UInt16(p[4])
        let body = p[5...]
        if start {
            let header0 = (p[0] & 0x81) | (type << 1)
            var frag = Fragment(bytes: [header0, p[1]], donl: donl, lastSequence: packet.sequence, type: type)
            frag.bytes.append(contentsOf: body)
            if end {
                fragments[packet.ssrc] = nil
                return [HPNALUnit(bytes: frag.bytes, donl: frag.donl)]
            }
            fragments[packet.ssrc] = frag
            return []
        }
        guard var frag = fragments[packet.ssrc], frag.type == type, packet.sequence == frag.lastSequence &+ 1 else {
            fragments[packet.ssrc] = nil
            return []
        }
        frag.bytes.append(contentsOf: body)
        frag.lastSequence = packet.sequence
        if end {
            fragments[packet.ssrc] = nil
            return [HPNALUnit(bytes: frag.bytes, donl: frag.donl)]
        }
        fragments[packet.ssrc] = frag
        return []
    }
}

extension HPVideoPacket {
    /// Wraps a decrypted SRTP packet with its arrival time.
    public init(_ packet: HPRTPPacket, arrival: Double) {
        self.init(ssrc: packet.ssrc, sequence: packet.sequence, timestamp: packet.timestamp, marker: packet.marker, payload: packet.payload, arrival: arrival)
    }
}
