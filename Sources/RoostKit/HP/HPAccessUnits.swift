import Foundation

/// One tile's access unit: the NAL units of one (SSRC, RTP timestamp) group.
public struct HPAccessUnit: Sendable, Equatable {
    public var tile: Int
    public var ssrc: UInt32
    public var timestamp: UInt32
    public var donl: UInt16
    public var nals: [HPNALUnit]
    public var firstSequence: UInt16
    public var lastSequence: UInt16

    /// True when the unit contains an IRAP picture.
    public var isIRAP: Bool { nals.contains { $0.isIRAP } }

    /// Decode order across tiles: DONL in serial arithmetic, ties broken by tile index.
    public static func precedes(_ a: HPAccessUnit, _ b: HPAccessUnit) -> Bool {
        if a.donl != b.donl { return Int16(bitPattern: a.donl &- b.donl) < 0 }
        return a.tile < b.tile
    }
}

/// Why an access unit was given up.
public enum HPLossReason: Sendable, Equatable {
    case incompleteUnit
    case discontinuity
}

/// A loss on one tile that the caller should answer with a keyframe request.
public struct HPLossEvent: Sendable, Equatable {
    public var tile: Int
    public var ssrc: UInt32
    public var reason: HPLossReason
}

/// Ready access units in decode order plus the losses found since the last collection.
public struct HPAccessUnitBatch: Sendable, Equatable {
    public var units: [HPAccessUnit] = []
    public var losses: [HPLossEvent] = []
}

/// Groups packets into access units per SSRC, checks completeness and orders units across tiles.
public struct HPAccessUnitAssembler: Sendable {
    private struct Pending: Sendable {
        var packets: [UInt16: HPVideoPacket] = [:]
        var firstArrival: Double
        var marker: UInt16?
    }

    private struct Run {
        var first: UInt16
        var last: UInt16
        var packets: [HPVideoPacket]
    }

    private struct Stream: Sendable {
        var pending: [UInt32: Pending] = [:]
        var lastEnd: UInt16?
    }

    public var tileIndexes: [UInt32: Int]
    public var hold: Double

    private var streams: [UInt32: Stream] = [:]
    private var ready: [HPAccessUnit] = []
    private var losses: [HPLossEvent] = []

    /// Creates an assembler; `hold` is how long an incomplete unit waits for late packets.
    public init(tileIndexes: [UInt32: Int] = [:], hold: Double = 0.075) {
        self.tileIndexes = tileIndexes
        self.hold = hold
    }

    /// Forgets all buffered packets and sequence state.
    public mutating func reset() {
        streams.removeAll()
        ready.removeAll()
        losses.removeAll()
    }

    /// Adds one packet; packets from SSRCs without a tile index are ignored.
    public mutating func ingest(_ packet: HPVideoPacket) {
        guard tileIndexes[packet.ssrc] != nil else { return }
        var stream = streams[packet.ssrc] ?? Stream()
        var pending = stream.pending[packet.timestamp] ?? Pending(firstArrival: packet.arrival)
        if pending.packets[packet.sequence] == nil {
            pending.packets[packet.sequence] = packet
        }
        if packet.marker { pending.marker = packet.sequence }
        stream.pending[packet.timestamp] = pending
        streams[packet.ssrc] = stream
        complete(ssrc: packet.ssrc)
    }

    /// Expires held units and returns completed units in decode order with any losses.
    public mutating func collect(now: Double) -> HPAccessUnitBatch {
        for ssrc in streams.keys.sorted() {
            expire(ssrc: ssrc, now: now)
        }
        var batch = HPAccessUnitBatch()
        batch.units = ready.sorted(by: HPAccessUnit.precedes)
        batch.losses = losses
        ready.removeAll()
        losses.removeAll()
        return batch
    }

    private func run(of pending: Pending) -> Run? {
        guard let marker = pending.marker else { return nil }
        var first = marker
        var length = 1
        while length < pending.packets.count, pending.packets[first &- 1] != nil {
            first = first &- 1
            length += 1
        }
        guard length == pending.packets.count else { return nil }
        var packets: [HPVideoPacket] = []
        var s = first
        for _ in 0 ..< length {
            packets.append(pending.packets[s]!)
            s = s &+ 1
        }
        let head = packets[0].payload
        if head.count >= 3, (head[0] >> 1) & 0x3f == 49, head[2] & 0x80 == 0 { return nil }
        return Run(first: first, last: marker, packets: packets)
    }

    private mutating func complete(ssrc: UInt32) {
        guard var stream = streams[ssrc], let tile = tileIndexes[ssrc] else { return }
        var progressed = true
        while progressed {
            progressed = false
            let order = stream.pending.keys.sorted { Int32(bitPattern: $0 &- $1) < 0 }
            for ts in order {
                guard let pending = stream.pending[ts], let run = run(of: pending) else { continue }
                var depacketizer = HPHEVCDepacketizer()
                let nals = run.packets.flatMap { depacketizer.depacketize($0) }
                let irap = nals.contains { $0.isIRAP }
                let contiguous = stream.lastEnd.map { run.first == $0 &+ 1 } ?? true
                guard contiguous || irap else { continue }
                stream.pending[ts] = nil
                stream.lastEnd = run.last
                if irap {
                    for other in stream.pending.keys where Int32(bitPattern: other &- ts) < 0 {
                        stream.pending[other] = nil
                    }
                }
                if let first = nals.first {
                    ready.append(HPAccessUnit(
                        tile: tile, ssrc: ssrc, timestamp: ts, donl: first.donl, nals: nals,
                        firstSequence: run.first, lastSequence: run.last))
                }
                progressed = true
                break
            }
        }
        streams[ssrc] = stream
    }

    private mutating func expire(ssrc: UInt32, now: Double) {
        guard var stream = streams[ssrc], let tile = tileIndexes[ssrc] else { return }
        for (ts, pending) in stream.pending where now - pending.firstArrival >= hold {
            let reason: HPLossReason = run(of: pending) != nil ? .discontinuity : .incompleteUnit
            losses.append(HPLossEvent(tile: tile, ssrc: ssrc, reason: reason))
            stream.pending[ts] = nil
            stream.lastEnd = nil
        }
        streams[ssrc] = stream
    }
}

/// Why a keyframe is being requested.
public enum HPKeyframeReason: Sendable, Equatable {
    case incompleteUnit
    case decoderRejected
    case missingReferences
    case groupAdopted
    case reoffer
    case missingParameterSets
    case stall
}

/// Rate limits and quiet suppression for keyframe requests, with time supplied by the caller.
public struct HPKeyframePolicy: Sendable {
    public var perTileInterval: Double
    public var quietThreshold: Double
    public var stallThreshold: Double
    public var stallRepeat: Double
    public var decoderResetThreshold: Double

    private var lastRequest: [Int: Double] = [:]
    private var lastPacket: Double?
    private var lastStallRequest: Double?

    /// Creates a policy with the spec's defaults (500 ms per tile, 1.5 s quiet, 3 s stall, 8 s reset).
    public init(
        perTileInterval: Double = 0.5,
        quietThreshold: Double = 1.5,
        stallThreshold: Double = 3,
        stallRepeat: Double = 1.5,
        decoderResetThreshold: Double = 8
    ) {
        self.perTileInterval = perTileInterval
        self.quietThreshold = quietThreshold
        self.stallThreshold = stallThreshold
        self.stallRepeat = stallRepeat
        self.decoderResetThreshold = decoderResetThreshold
    }

    /// Records that a video packet arrived.
    public mutating func noteVideoPacket(at now: Double) {
        lastPacket = now
    }

    /// True when no video packet has arrived for the quiet threshold, so requests are pointless.
    public func isQuiet(at now: Double) -> Bool {
        guard let lastPacket else { return true }
        return now - lastPacket >= quietThreshold
    }

    /// Returns the tiles that may be asked for a keyframe now; empty when quiet or rate limited.
    public mutating func request(tiles: [Int], reason: HPKeyframeReason, at now: Double) -> [Int] {
        guard !isQuiet(at: now) else { return [] }
        var granted: [Int] = []
        for tile in tiles where !granted.contains(tile) {
            if let last = lastRequest[tile], now - last < perTileInterval { continue }
            lastRequest[tile] = now
            granted.append(tile)
        }
        return granted
    }

    /// Requests every tile when no picture has been shown for the stall threshold while packets still flow.
    public mutating func pollStall(now: Double, lastPicture: Double, tileCount: Int) -> [Int] {
        guard now - lastPicture >= stallThreshold, !isQuiet(at: now) else { return [] }
        if let lastStallRequest, now - lastStallRequest < stallRepeat { return [] }
        lastStallRequest = now
        return request(tiles: Array(0 ..< tileCount), reason: .stall, at: now)
    }

    /// True when the decoder should be reset because no picture appeared for the reset threshold.
    public func shouldResetDecoder(now: Double, lastPicture: Double) -> Bool {
        now - lastPicture >= decoderResetThreshold && !isQuiet(at: now)
    }

    /// Forgets all rate-limit and activity state.
    public mutating func reset() {
        lastRequest.removeAll()
        lastPacket = nil
        lastStallRequest = nil
    }
}
