import Foundation

public struct HPAccessUnit: Sendable, Equatable {
    public var tile: Int
    public var ssrc: UInt32
    public var timestamp: UInt32
    public var donl: UInt16
    public var nals: [HPNALUnit]
    public var firstSequence: UInt16
    public var lastSequence: UInt16

    public var isIRAP: Bool { nals.contains { $0.isIRAP } }

    public static func precedes(_ a: HPAccessUnit, _ b: HPAccessUnit) -> Bool {
        if a.donl != b.donl { return Int16(bitPattern: a.donl &- b.donl) < 0 }
        return a.tile < b.tile
    }
}

public enum HPLossReason: Sendable, Equatable {
    case incompleteUnit
    case discontinuity
}

public struct HPLossEvent: Sendable, Equatable {
    public var tile: Int
    public var ssrc: UInt32
    public var reason: HPLossReason
}

public struct HPAccessUnitBatch: Sendable, Equatable {
    public var units: [HPAccessUnit] = []
    public var losses: [HPLossEvent] = []
}

public struct HPAccessUnitAssembler: Sendable {
    private struct Pending: Sendable {
        var packets: [UInt16: HPVideoPacket] = [:]
        var lastArrival: Double
        var gapSince: Double?
        var lowest: UInt16
        var highest: UInt16
        var marker: UInt16?

        init(_ packet: HPVideoPacket) {
            lastArrival = packet.arrival
            lowest = packet.sequence
            highest = packet.sequence
        }

        mutating func insert(_ packet: HPVideoPacket) {
            lastArrival = max(lastArrival, packet.arrival)
            if Int16(bitPattern: packet.sequence &- lowest) < 0 { lowest = packet.sequence }
            if Int16(bitPattern: packet.sequence &- highest) > 0 { highest = packet.sequence }
            if packet.marker { marker = packet.sequence }
            if packets[packet.sequence] == nil { packets[packet.sequence] = packet }
        }

        func hasGap(after end: UInt16?) -> Bool {
            if packets.count != Int(highest &- lowest) + 1 { return true }
            guard let head = packets[lowest]?.payload, HPHEVCDepacketizer.canStartUnit(head) else { return true }
            guard let end, lowest != end &+ 1 else { return false }
            return !HPHEVCDepacketizer.startsKeyframe(head)
        }
    }

    private struct Run {
        var first: UInt16
        var last: UInt16
        var packets: [HPVideoPacket]
    }

    private struct Stream: Sendable {
        var pending: [UInt32: Pending] = [:]
        var lastEnd: UInt16?
        var abandoned: UInt32?
    }

    public var tileIndexes: [UInt32: Int]
    public var hold: Double
    public var silence: Double

    private var streams: [UInt32: Stream] = [:]
    private var ready: [HPAccessUnit] = []
    private var losses: [HPLossEvent] = []

    public init(tileIndexes: [UInt32: Int] = [:], hold: Double = 0.075, silence: Double = 0.075) {
        self.tileIndexes = tileIndexes
        self.hold = hold
        self.silence = silence
    }

    public mutating func reset() {
        streams.removeAll()
        ready.removeAll()
        losses.removeAll()
    }

    public mutating func ingest(_ packet: HPVideoPacket) {
        guard tileIndexes[packet.ssrc] != nil else { return }
        guard streams[packet.ssrc]?.abandoned != packet.timestamp else { return }
        streams[packet.ssrc, default: Stream()].pending[packet.timestamp, default: Pending(packet)].insert(packet)
        complete(ssrc: packet.ssrc)
        noteGaps(ssrc: packet.ssrc, at: packet.arrival)
    }

    private mutating func noteGaps(ssrc: UInt32, at now: Double) {
        guard let stream = streams[ssrc],
            let newest = stream.pending.keys.max(by: { Int32(bitPattern: $0 &- $1) < 0 })
        else { return }
        for (ts, pending) in stream.pending {
            let gap = ts != newest || pending.hasGap(after: stream.lastEnd)
            if gap, pending.gapSince == nil {
                streams[ssrc]?.pending[ts]?.gapSince = now
            } else if !gap, pending.gapSince != nil {
                streams[ssrc]?.pending[ts]?.gapSince = nil
            }
        }
    }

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
        for _ in 0..<length {
            packets.append(pending.packets[s]!)
            s = s &+ 1
        }
        guard HPHEVCDepacketizer.canStartUnit(packets[0].payload) else { return nil }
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
                    ready.append(
                        HPAccessUnit(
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
        let expired = stream.pending.filter { _, pending in
            if let gapSince = pending.gapSince { return now - gapSince >= hold }
            return now - pending.lastArrival >= silence
        }
        guard !expired.isEmpty else { return }
        for (ts, pending) in expired {
            let reason: HPLossReason = run(of: pending) != nil ? .discontinuity : .incompleteUnit
            losses.append(HPLossEvent(tile: tile, ssrc: ssrc, reason: reason))
            stream.pending[ts] = nil
        }
        stream.lastEnd = nil
        stream.abandoned = expired.keys.max { Int32(bitPattern: $0 &- $1) < 0 }
        streams[ssrc] = stream
    }
}

public enum HPKeyframeReason: String, Sendable, Equatable {
    case incompleteUnit
    case decoderRejected
    case missingReferences
    case groupAdopted
    case reoffer
    case missingParameterSets
    case stall
    case retry
}

public struct HPRecovery: Sendable, Equatable {
    public var requests: [Int] = []
    public var restartsDecoder = false
}

public struct HPKeyframeRecovery: Sendable, Equatable {
    public let duration: Double
    public let requests: Int
    public let reason: HPKeyframeReason
    public let restartedDecoder: Bool
}

struct HPRecoveryClock: Sendable {
    private var start: Double?
    private var reason = HPKeyframeReason.retry
    private var requests = 0
    private var restartedDecoder = false

    mutating func requested(_ count: Int, reason: HPKeyframeReason, at now: Double) {
        guard count > 0 else { return }
        if start == nil {
            start = now
            self.reason = reason
        }
        requests += count
    }

    mutating func noteRestart() {
        if start != nil { restartedDecoder = true }
    }

    mutating func keyframe(at now: Double) -> HPKeyframeRecovery? {
        guard let start else { return nil }
        defer { self = HPRecoveryClock() }
        return HPKeyframeRecovery(
            duration: now - start, requests: requests, reason: reason, restartedDecoder: restartedDecoder)
    }
}

public struct HPKeyframePolicy: Sendable {
    public var perTileInterval: Double
    public var quietThreshold: Double
    public var stallThreshold: Double
    public var stallRepeat: Double
    public var decoderResetThreshold: Double

    private var lastRequest: [Int: Double] = [:]
    private var lastPacket: Double?
    private var lastStallRequest: Double?
    private var lastDecoderReset: Double?
    private var flowStart: Double?
    private var throttled: Set<Int> = []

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

    public mutating func noteVideoPacket(at now: Double) {
        if isQuiet(at: now) { flowStart = now }
        lastPacket = now
    }

    public mutating func noteKeyframe() {
        throttled.removeAll()
    }

    public mutating func poll(
        now: Double, lastPicture: Double, tileCount: Int, awaitingKeyframe: Bool
    ) -> HPRecovery {
        var recovery = HPRecovery()
        if lastPicture > 0 {
            recovery.requests = pollStall(now: now, lastPicture: lastPicture, tileCount: tileCount)
            recovery.restartsDecoder = shouldResetDecoder(now: now, lastPicture: lastPicture)
        }
        let overdue = awaitingKeyframe ? throttled.union([0]) : throttled
        recovery.requests += request(tiles: overdue.sorted(), reason: .retry, at: now)
        return recovery
    }

    private func stalledFor(now: Double, lastPicture: Double) -> Double {
        now - max(lastPicture, flowStart ?? lastPicture)
    }

    public func isQuiet(at now: Double) -> Bool {
        guard let lastPacket else { return true }
        return now - lastPacket >= quietThreshold
    }

    public mutating func request(tiles: [Int], reason: HPKeyframeReason, at now: Double) -> [Int] {
        guard !isQuiet(at: now) else { return [] }
        var granted: [Int] = []
        for tile in tiles where !granted.contains(tile) {
            if let last = lastRequest[tile], now - last < perTileInterval {
                throttled.insert(tile)
                continue
            }
            lastRequest[tile] = now
            throttled.remove(tile)
            granted.append(tile)
        }
        return granted
    }

    public mutating func pollStall(now: Double, lastPicture: Double, tileCount: Int) -> [Int] {
        guard stalledFor(now: now, lastPicture: lastPicture) >= stallThreshold, !isQuiet(at: now) else { return [] }
        if let lastStallRequest, now - lastStallRequest < stallRepeat { return [] }
        lastStallRequest = now
        return request(tiles: Array(0..<tileCount), reason: .stall, at: now)
    }

    public mutating func shouldResetDecoder(now: Double, lastPicture: Double) -> Bool {
        guard stalledFor(now: now, lastPicture: lastPicture) >= decoderResetThreshold, !isQuiet(at: now) else {
            return false
        }
        if let lastDecoderReset, now - lastDecoderReset < decoderResetThreshold { return false }
        lastDecoderReset = now
        return true
    }

    public mutating func reset() {
        lastRequest.removeAll()
        lastPacket = nil
        lastStallRequest = nil
        lastDecoderReset = nil
        flowStart = nil
        throttled.removeAll()
    }
}
