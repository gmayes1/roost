import Foundation

/// Reads bits and Exp-Golomb codes from a byte array, most significant bit first.
public struct HPBitReader: Sendable {
    private let bytes: [UInt8]
    private var position: Int

    /// Creates a reader over `bytes` starting at a byte offset.
    public init(_ bytes: [UInt8], byteOffset: Int = 0) {
        self.bytes = bytes
        self.position = byteOffset * 8
    }

    /// Bits left to read.
    public var remaining: Int { bytes.count * 8 - position }

    /// Reads one bit, or nil past the end.
    public mutating func readBit() -> Int? {
        guard position < bytes.count * 8 else { return nil }
        let bit = Int(bytes[position >> 3] >> (7 - UInt8(position & 7))) & 1
        position += 1
        return bit
    }

    /// Reads `count` bits as an unsigned integer.
    public mutating func readBits(_ count: Int) -> Int? {
        var value = 0
        for _ in 0 ..< count {
            guard let b = readBit() else { return nil }
            value = value << 1 | b
        }
        return value
    }

    /// Reads an unsigned Exp-Golomb code ue(v).
    public mutating func readUE() -> Int? {
        var zeros = 0
        while true {
            guard let b = readBit() else { return nil }
            if b == 1 { break }
            zeros += 1
            if zeros > 31 { return nil }
        }
        guard let info = readBits(zeros) else { return nil }
        return (1 << zeros) - 1 + info
    }

    /// Reads a signed Exp-Golomb code se(v).
    public mutating func readSE() -> Int? {
        guard let k = readUE() else { return nil }
        return k & 1 == 1 ? (k + 1) / 2 : -(k / 2)
    }
}

/// The few PPS fields the viewer inspects.
public struct HPPPSInfo: Sendable, Equatable {
    public var id: Int
    public var spsID: Int
    public var tilesEnabled: Bool
    public var entropyCodingSyncEnabled: Bool
}

/// Cache of the latest VPS, SPS and every PPS, with SPS change detection.
public struct HPParameterSets: Sendable, Equatable {
    /// What a call to `ingest` changed.
    public struct Update: Sendable, Equatable {
        public var changed: Bool
        public var spsChanged: Bool
    }

    public private(set) var vps: [UInt8]?
    public private(set) var sps: [UInt8]?
    public private(set) var pps: [Int: [UInt8]] = [:]

    /// Creates an empty cache.
    public init() {}

    /// NAL unit type of raw NAL bytes, or -1 when too short.
    public static func nalType(of nal: [UInt8]) -> Int {
        nal.count < 2 ? -1 : Int((nal[0] >> 1) & 0x3f)
    }

    /// True for IRAP NAL unit types 16 through 21.
    public static func isIRAP(nalType: Int) -> Bool {
        (16 ... 21).contains(nalType)
    }

    /// Parses the PPS id, the first ue(v) after the 2-byte NAL header.
    public static func ppsID(of nal: [UInt8]) -> Int? {
        guard nal.count > 2 else { return nil }
        var reader = HPBitReader(nal, byteOffset: 2)
        return reader.readUE()
    }

    /// Parses the PPS fields up to the tiles and wavefront flags.
    public static func parsePPS(_ nal: [UInt8]) -> HPPPSInfo? {
        guard nalType(of: nal) == 34, nal.count > 2 else { return nil }
        var rbsp: [UInt8] = []
        var zeros = 0
        for b in nal[2...] {
            if zeros >= 2 && b == 3 {
                zeros = 0
                continue
            }
            rbsp.append(b)
            zeros = b == 0 ? zeros + 1 : 0
        }
        var r = HPBitReader(rbsp)
        guard let id = r.readUE(), let spsID = r.readUE() else { return nil }
        guard r.readBits(1) != nil, r.readBits(1) != nil, r.readBits(3) != nil,
              r.readBits(1) != nil, r.readBits(1) != nil,
              r.readUE() != nil, r.readUE() != nil, r.readSE() != nil,
              r.readBits(1) != nil, r.readBits(1) != nil,
              let cuQpDelta = r.readBits(1) else { return nil }
        if cuQpDelta == 1, r.readUE() == nil { return nil }
        guard r.readSE() != nil, r.readSE() != nil,
              r.readBits(1) != nil, r.readBits(1) != nil, r.readBits(1) != nil, r.readBits(1) != nil,
              let tiles = r.readBits(1), let sync = r.readBits(1) else { return nil }
        return HPPPSInfo(id: id, spsID: spsID, tilesEnabled: tiles == 1, entropyCodingSyncEnabled: sync == 1)
    }

    /// True once a VPS, an SPS and at least one PPS are cached.
    public var isComplete: Bool { vps != nil && sps != nil && !pps.isEmpty }

    /// VPS, SPS and all PPS in id order, as expected by the decoder format description.
    public var orderedSets: [[UInt8]] {
        guard let vps, let sps else { return [] }
        return [vps, sps] + pps.keys.sorted().compactMap { pps[$0] }
    }

    /// Caches a VPS, SPS or PPS NAL unit and reports whether anything changed.
    @discardableResult
    public mutating func ingest(_ nal: [UInt8]) -> Update {
        switch Self.nalType(of: nal) {
        case 32:
            let changed = vps != nal
            vps = nal
            return Update(changed: changed, spsChanged: false)
        case 33:
            let changed = sps != nal
            let replaced = changed && sps != nil
            sps = nal
            return Update(changed: changed, spsChanged: replaced)
        case 34:
            guard let id = Self.ppsID(of: nal) else { return Update(changed: false, spsChanged: false) }
            let changed = pps[id] != nal
            pps[id] = nal
            return Update(changed: changed, spsChanged: false)
        default:
            return Update(changed: false, spsChanged: false)
        }
    }
}
