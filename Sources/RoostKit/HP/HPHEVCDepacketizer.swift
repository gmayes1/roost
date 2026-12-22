import Foundation

public struct HPVideoPacket: Sendable, Equatable {
    public var ssrc: UInt32
    public var sequence: UInt16
    public var timestamp: UInt32
    public var marker: Bool
    public var payload: [UInt8]
    public var arrival: Double

    public init(ssrc: UInt32, sequence: UInt16, timestamp: UInt32, marker: Bool, payload: [UInt8], arrival: Double) {
        self.ssrc = ssrc
        self.sequence = sequence
        self.timestamp = timestamp
        self.marker = marker
        self.payload = payload
        self.arrival = arrival
    }
}

public struct HPNALUnit: Sendable, Equatable {
    public var bytes: [UInt8]
    public var donl: UInt16

    public init(bytes: [UInt8], donl: UInt16) {
        self.bytes = bytes
        self.donl = donl
    }

    public var type: Int { bytes.count < 2 ? -1 : Int((bytes[0] >> 1) & 0x3f) }

    public var isIRAP: Bool { HPParameterSets.isIRAP(nalType: type) }

    public var isVCL: Bool { type >= 0 && type <= 31 }
}

public struct HPHEVCDepacketizer: Sendable {
    private struct Fragment: Sendable {
        var bytes: [UInt8]
        var donl: UInt16
        var lastSequence: UInt16
        var type: UInt8
    }

    private var fragments: [UInt32: Fragment] = [:]

    public init() {}

    static func canStartUnit(_ payload: [UInt8]) -> Bool {
        guard payload.count >= 3, (payload[0] >> 1) & 0x3f == 49 else { return true }
        return payload[2] & 0x80 != 0
    }

    static func startsKeyframe(_ payload: [UInt8]) -> Bool {
        guard payload.count >= 3 else { return false }
        let type: Int
        switch (payload[0] >> 1) & 0x3f {
        case 49: type = Int(payload[2] & 0x3f)
        case 48: type = payload.count > 6 ? Int((payload[6] >> 1) & 0x3f) : -1
        case let single: type = Int(single)
        }
        return (32...34).contains(type) || HPParameterSets.isIRAP(nalType: type)
    }

    public mutating func reset(ssrc: UInt32? = nil) {
        if let ssrc { fragments[ssrc] = nil } else { fragments.removeAll() }
    }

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
                out.append(HPNALUnit(bytes: Array(p[i..<i + size]), donl: donl))
                i += size
            }
            return out
        case 0...47:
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
        guard var frag = fragments.removeValue(forKey: packet.ssrc), frag.type == type,
            packet.sequence == frag.lastSequence &+ 1
        else { return [] }
        frag.bytes.append(contentsOf: body)
        frag.lastSequence = packet.sequence
        if end { return [HPNALUnit(bytes: frag.bytes, donl: frag.donl)] }
        fragments[packet.ssrc] = frag
        return []
    }
}

extension HPVideoPacket {
    public init(_ packet: HPRTPPacket, arrival: Double) {
        self.init(
            ssrc: packet.ssrc, sequence: packet.sequence, timestamp: packet.timestamp, marker: packet.marker,
            payload: packet.payload, arrival: arrival)
    }
}
