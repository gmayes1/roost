import CoreVideo
import Foundation
import Testing

@testable import RoostKit

private func hpHex(_ s: String) -> [UInt8] {
    let clean = s.replacingOccurrences(of: " ", with: "")
    var out: [UInt8] = []
    var i = clean.startIndex
    while i < clean.endIndex {
        let j = clean.index(i, offsetBy: 2)
        out.append(UInt8(clean[i..<j], radix: 16)!)
        i = j
    }
    return out
}

private func packet(
    ssrc: UInt32 = 1, seq: UInt16, ts: UInt32 = 1000, marker: Bool = false, payload: [UInt8], at t: Double = 0
) -> HPVideoPacket {
    HPVideoPacket(ssrc: ssrc, sequence: seq, timestamp: ts, marker: marker, payload: payload, arrival: t)
}

private func single(type: UInt8, donl: UInt16, body: [UInt8] = [0xaa]) -> [UInt8] {
    [type << 1, 0x01, UInt8(donl >> 8), UInt8(donl & 0xff)] + body
}

@Suite("HEVC depacketizer")
struct HPDepacketizerTests {
    @Test func `Aggregation splits VPS and SPS`() {
        var d = HPHEVCDepacketizer()
        let nals = d.depacketize(packet(seq: 1, payload: hpHex("6001 0007 0003 4001aa 0003 4201bb")))
        #expect(nals.map(\.bytes) == [hpHex("4001aa"), hpHex("4201bb")])
        #expect(nals.map(\.donl) == [7, 7])
        #expect(nals.map(\.type) == [32, 33])
    }

    @Test func `Aggregation stops on zero size or overrun`() {
        var d = HPHEVCDepacketizer()
        #expect(d.depacketize(packet(seq: 1, payload: hpHex("6001 0007 0003 4001aa 0000 0003 4201bb"))).count == 1)
        #expect(d.depacketize(packet(seq: 2, payload: hpHex("6001 0007 0003 4001aa 0009 4201bb"))).count == 1)
    }

    @Test func `Three fragments join to IDR`() {
        var d = HPHEVCDepacketizer()
        #expect(d.depacketize(packet(seq: 10, payload: hpHex("62019300070102"))).isEmpty)
        #expect(d.depacketize(packet(seq: 11, payload: hpHex("620113000703"))).isEmpty)
        let out = d.depacketize(packet(seq: 12, payload: hpHex("620153000704")))
        #expect(out.count == 1)
        #expect(out[0].bytes == hpHex("260101020304"))
        #expect(out[0].donl == 7)
        #expect(out[0].isIRAP)
    }

    @Test func `Missing middle fragment drops NAL`() {
        var d = HPHEVCDepacketizer()
        _ = d.depacketize(packet(seq: 10, payload: hpHex("62019300070102")))
        #expect(d.depacketize(packet(seq: 12, payload: hpHex("620153000704"))).isEmpty)
    }

    @Test func `Fragments across sequence gap are not joined`() {
        var d = HPHEVCDepacketizer()
        _ = d.depacketize(packet(seq: 10, payload: hpHex("62019300070102")))
        _ = d.depacketize(packet(seq: 11, payload: hpHex("620113000703")))
        #expect(d.depacketize(packet(seq: 13, payload: hpHex("620153000704"))).isEmpty)
    }

    @Test func `Single NAL drops DONL`() {
        var d = HPHEVCDepacketizer()
        let out = d.depacketize(packet(seq: 1, payload: hpHex("020100080909")))
        #expect(out == [HPNALUnit(bytes: hpHex("02010909"), donl: 8)])
    }

    @Test func `First DONL of a unit is 7`() {
        var d = HPHEVCDepacketizer()
        let nals =
            d.depacketize(packet(seq: 1, payload: hpHex("62019300070102")))
            + d.depacketize(packet(seq: 2, payload: hpHex("6001 0007 0003 4001aa")))
        #expect(nals.first?.donl == 7)
    }
}

@Suite("Parameter sets")
struct HPParameterSetTests {
    @Test func `PPS ID Exp-Golomb`() {
        #expect(HPParameterSets.ppsID(of: [0x44, 0x01, 0x80]) == 0)
        #expect(HPParameterSets.ppsID(of: [0x44, 0x01, 0x40]) == 1)
        #expect(HPParameterSets.ppsID(of: [0x44, 0x01, 0x38]) == 6)
        #expect(HPParameterSets.ppsID(of: hpHex("440 1c1 7286 0c46 24".replacingOccurrences(of: " ", with: ""))) == 0)
    }

    @Test func `PPS probes`() {
        let wavefront = hpHex("4401c172860c4624")
        let plain = hpHex("4401c172860c4224")
        #expect(HPParameterSets.ppsID(of: wavefront) == 0)
        #expect(HPParameterSets.ppsID(of: plain) == 0)
        #expect(
            HPParameterSets.parsePPS(wavefront)
                == HPPPSInfo(id: 0, spsID: 0, tilesEnabled: false, entropyCodingSyncEnabled: true))
        #expect(
            HPParameterSets.parsePPS(plain)
                == HPPPSInfo(id: 0, spsID: 0, tilesEnabled: false, entropyCodingSyncEnabled: false))
    }

    @Test func `Caches and detects SPS change`() {
        var sets = HPParameterSets()
        #expect(!sets.isComplete)
        #expect(sets.ingest(hpHex("4001aa")) == .init(changed: true, spsChanged: false))
        #expect(sets.ingest(hpHex("4201bb")) == .init(changed: true, spsChanged: false))
        #expect(sets.ingest(hpHex("4401 40")) == .init(changed: true, spsChanged: false))
        #expect(sets.ingest(hpHex("4401 38")) == .init(changed: true, spsChanged: false))
        #expect(sets.isComplete)
        #expect(sets.pps.keys.sorted() == [1, 6])
        #expect(sets.ingest(hpHex("4201bb")) == .init(changed: false, spsChanged: false))
        #expect(sets.ingest(hpHex("4201cc")) == .init(changed: true, spsChanged: true))
        #expect(sets.orderedSets == [hpHex("4001aa"), hpHex("4201cc"), hpHex("440140"), hpHex("440138")])
    }

    @Test(arguments: 0...40) func `IRAP types`(nalType: Int) {
        #expect(HPParameterSets.isIRAP(nalType: nalType) == (16...21).contains(nalType))
    }
}

@Suite("Tile groups")
struct HPTileGroupTests {
    private func feed(_ tracker: inout HPTileGroupTracker, base: UInt32, count: Int = 4, packets: Int = 5, at t: Double)
    {
        for i in 0..<count {
            for _ in 0..<packets { tracker.observe(ssrc: base + UInt32(i), at: t) }
        }
    }

    @Test func `Adopts after settle`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        feed(&tracker, base: 100, at: 0)
        #expect(tracker.evaluate(now: 0.2) == nil)
        #expect(tracker.evaluate(now: 0.3) == HPTileGroup(base: 100, count: 4))
        #expect(tracker.tileIndex(for: 102) == 2)
        #expect(tracker.tileIndex(for: 104) == nil)
        #expect(tracker.tileIndex(for: 99) == nil)
    }

    @Test func `Needs 5 packets on every SSRC`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        feed(&tracker, base: 100, count: 3, at: 0)
        for _ in 0..<4 { tracker.observe(ssrc: 103, at: 0) }
        #expect(tracker.evaluate(now: 0.5) == nil)
        tracker.observe(ssrc: 103, at: 0.5)
        #expect(tracker.evaluate(now: 0.6) == HPTileGroup(base: 100, count: 4))
    }

    @Test func `Run must be consecutive`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        for s: UInt32 in [100, 101, 103, 104] { for _ in 0..<5 { tracker.observe(ssrc: s, at: 0) } }
        #expect(tracker.evaluate(now: 1) == nil)
    }

    @Test func `Picks group with most packets`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        feed(&tracker, base: 100, packets: 5, at: 0)
        feed(&tracker, base: 200, packets: 9, at: 0)
        #expect(tracker.evaluate(now: 0.4)?.base == 200)
    }

    @Test func `Evaluation is rate limited`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        feed(&tracker, base: 100, count: 3, at: 0)
        #expect(tracker.evaluate(now: 0.5) == nil)
        feed(&tracker, base: 103, count: 1, at: 0.51)
        #expect(tracker.evaluate(now: 0.53) == nil)
        #expect(tracker.evaluate(now: 0.55) != nil)
    }

    @Test func `Replacement waits for stall and blacklists old group`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        feed(&tracker, base: 100, at: 0)
        #expect(tracker.evaluate(now: 0.5)?.base == 100)
        feed(&tracker, base: 200, at: 0.6)
        #expect(tracker.evaluate(now: 2.0) == nil)
        tracker.noteDecodedFrame(at: 1.0)
        #expect(tracker.evaluate(now: 2.9) == nil)
        #expect(tracker.evaluate(now: 3.1)?.base == 200)
        #expect(tracker.blacklist == [100, 101, 102, 103])
        feed(&tracker, base: 100, at: 3.2)
        #expect(tracker.evaluate(now: 9) == nil)
        #expect(tracker.current?.base == 200)
    }

    @Test func `Reoffer allows quick replacement within window`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        feed(&tracker, base: 100, at: 0)
        _ = tracker.evaluate(now: 0.5)
        tracker.noteDecodedFrame(at: 2.0)
        tracker.noteReoffer(at: 2.0)
        feed(&tracker, base: 300, at: 2.1)
        #expect(tracker.evaluate(now: 2.2) == nil)
        #expect(tracker.evaluate(now: 2.4)?.base == 300)
    }

    @Test func `Cooldown blocks back-to-back adoptions`() {
        var tracker = HPTileGroupTracker(tileCount: 4)
        feed(&tracker, base: 100, at: 0)
        _ = tracker.evaluate(now: 0.5)
        tracker.noteReoffer(at: 0.6)
        feed(&tracker, base: 300, at: 0.7)
        #expect(tracker.evaluate(now: 1.5) == nil)
        #expect(tracker.evaluate(now: 2.1)?.base == 300)
    }

    @Test func `Differing group size allows replacement`() {
        var tracker = HPTileGroupTracker(tileCount: 2)
        feed(&tracker, base: 100, count: 2, at: 0)
        _ = tracker.evaluate(now: 0.5)
        tracker.noteDecodedFrame(at: 1.0)
        tracker.tileCount = 4
        feed(&tracker, base: 400, at: 1.0)
        #expect(tracker.evaluate(now: 2.1)?.count == 4)
    }

    @Test func `Ignores excluded SSRCs`() {
        var tracker = HPTileGroupTracker(tileCount: 2, excluded: [101])
        feed(&tracker, base: 100, count: 2, at: 0)
        #expect(tracker.evaluate(now: 1) == nil)
    }
}

@Suite("Access units")
struct HPAccessUnitTests {
    private func assembler() -> HPAccessUnitAssembler {
        HPAccessUnitAssembler(tileIndexes: [1: 0, 2: 1, 3: 2])
    }

    private func unit(
        ssrc: UInt32 = 1, from seq: UInt16, ts: UInt32, donl: UInt16, type: UInt8 = 1, count: Int = 1, at t: Double = 0
    ) -> [HPVideoPacket] {
        (0..<count).map { i in
            let s = seq &+ UInt16(i)
            let payload: [UInt8]
            if count == 1 {
                payload = single(type: type, donl: donl)
            } else {
                let fu: UInt8 = (i == 0 ? 0x80 : 0) | (i == count - 1 ? 0x40 : 0) | type
                payload = [0x62, 0x01, fu, UInt8(donl >> 8), UInt8(donl & 0xff), UInt8(i)]
            }
            return packet(ssrc: ssrc, seq: s, ts: ts, marker: i == count - 1, payload: payload, at: t)
        }
    }

    @Test func `Complete unit is emitted when marker arrives`() {
        var a = assembler()
        for p in unit(from: 10, ts: 1000, donl: 3, count: 3) { a.ingest(p) }
        let b = a.collect(now: 0)
        #expect(b.units.count == 1)
        #expect(b.units[0].nals.count == 1)
        #expect(b.units[0].donl == 3)
        #expect(b.units[0].tile == 0)
        #expect(b.losses.isEmpty)
    }

    @Test func `Reordered packets still complete`() {
        var a = assembler()
        let p = unit(from: 10, ts: 1000, donl: 3, count: 3)
        a.ingest(p[2])
        a.ingest(p[0])
        #expect(a.collect(now: 0).units.isEmpty)
        a.ingest(p[1])
        #expect(a.collect(now: 0).units.count == 1)
    }

    @Test func `Missing packet is lost after hold`() {
        var a = assembler()
        let p = unit(from: 20, ts: 2000, donl: 4, count: 3)
        a.ingest(p[0])
        a.ingest(p[2])
        #expect(a.collect(now: 0.05) == HPAccessUnitBatch())
        let b = a.collect(now: 0.08)
        #expect(b.units.isEmpty)
        #expect(b.losses == [HPLossEvent(tile: 0, ssrc: 1, reason: .incompleteUnit)])
    }

    @Test func `Gap before inter unit is a discontinuity`() {
        var a = assembler()
        for p in unit(from: 10, ts: 1000, donl: 1) { a.ingest(p) }
        #expect(a.collect(now: 0).units.count == 1)
        for p in unit(from: 12, ts: 2000, donl: 2, at: 1) { a.ingest(p) }
        #expect(a.collect(now: 1.01).units.isEmpty)
        let b = a.collect(now: 1.1)
        #expect(b.losses == [HPLossEvent(tile: 0, ssrc: 1, reason: .discontinuity)])
    }

    @Test func `Late missing unit rescues follower`() {
        var a = assembler()
        for p in unit(from: 10, ts: 1000, donl: 1) { a.ingest(p) }
        _ = a.collect(now: 0)
        for p in unit(from: 12, ts: 3000, donl: 3, at: 1) { a.ingest(p) }
        #expect(a.collect(now: 1.01).units.isEmpty)
        for p in unit(from: 11, ts: 2000, donl: 2, at: 1.02) { a.ingest(p) }
        let b = a.collect(now: 1.03)
        #expect(b.units.map(\.donl) == [2, 3])
    }

    @Test func `Whole IRAP accepted across gap`() {
        var a = assembler()
        for p in unit(from: 10, ts: 1000, donl: 1) { a.ingest(p) }
        _ = a.collect(now: 0)
        for p in unit(from: 500, ts: 9000, donl: 9, type: 19, count: 3, at: 1) { a.ingest(p) }
        let b = a.collect(now: 1)
        #expect(b.units.count == 1)
        #expect(b.units[0].isIRAP)
        #expect(b.losses.isEmpty)
    }

    @Test func `IRAP missing its start is not whole`() {
        var a = assembler()
        let p = unit(from: 500, ts: 9000, donl: 9, type: 19, count: 3)
        a.ingest(p[1])
        a.ingest(p[2])
        #expect(a.collect(now: 0).units.isEmpty)
        #expect(a.collect(now: 0.1).losses.count == 1)
    }

    @Test func `Units after loss resynchronise`() {
        var a = assembler()
        let p = unit(from: 20, ts: 2000, donl: 4, count: 3)
        a.ingest(p[0])
        a.ingest(p[2])
        _ = a.collect(now: 0.1)
        for q in unit(from: 30, ts: 3000, donl: 5, at: 0.2) { a.ingest(q) }
        #expect(a.collect(now: 0.2).units.count == 1)
    }

    @Test func `Units ordered across tiles by DONL then tile`() {
        var a = assembler()
        for p in unit(ssrc: 2, from: 1, ts: 10, donl: 5) { a.ingest(p) }
        for p in unit(ssrc: 3, from: 1, ts: 10, donl: 5) { a.ingest(p) }
        for p in unit(ssrc: 1, from: 1, ts: 10, donl: 5) { a.ingest(p) }
        for p in unit(ssrc: 2, from: 2, ts: 11, donl: 4) { a.ingest(p) }
        let b = a.collect(now: 0)
        #expect(b.units.map { [Int($0.donl), $0.tile] } == [[4, 1], [5, 0], [5, 1], [5, 2]])
    }

    @Test func `DONL ordering wraps around`() {
        var a = assembler()
        for p in unit(ssrc: 1, from: 1, ts: 10, donl: 0) { a.ingest(p) }
        for p in unit(ssrc: 2, from: 1, ts: 10, donl: 65535) { a.ingest(p) }
        #expect(a.collect(now: 0).units.map(\.donl) == [65535, 0])
    }

    @Test(arguments: [0.02, 0.04, 0.2]) func `Slow but whole keyframe is not a loss`(spread: Double) {
        var a = HPAccessUnitAssembler(tileIndexes: [1: 0], hold: 0.015)
        for p in unit(from: 1, ts: 100, donl: 1) { a.ingest(p) }
        _ = a.collect(now: 0)
        var units = 0
        var losses = 0
        for (i, var p) in unit(from: 9, ts: 200, donl: 2, type: 19, count: 80).enumerated() {
            p.arrival = 1 + spread * Double(i) / 80
            a.ingest(p)
            let batch = a.collect(now: p.arrival)
            units += batch.units.count
            losses += batch.losses.count
        }
        #expect(units == 1)
        #expect(losses == 0)
    }

    @Test func `Gap inside an arriving unit is reported once after the hold`() {
        var a = HPAccessUnitAssembler(tileIndexes: [1: 0], hold: 0.015)
        var reported: [Double] = []
        for (i, var p) in unit(from: 9, ts: 200, donl: 2, type: 19, count: 80).enumerated() where i != 10 {
            p.arrival = Double(i) * 0.001
            a.ingest(p)
            if !a.collect(now: p.arrival).losses.isEmpty { reported.append(p.arrival) }
        }
        #expect(a.collect(now: 1).losses.isEmpty)
        #expect(reported.count == 1)
        #expect(reported.allSatisfy { $0 < 0.03 })
    }

    @Test func `Lost tail is reported once the next unit starts`() {
        var a = HPAccessUnitAssembler(tileIndexes: [1: 0], hold: 0.015)
        for p in unit(from: 1, ts: 100, donl: 1, count: 4).dropLast() { a.ingest(p) }
        for p in unit(from: 5, ts: 200, donl: 2, at: 0.016) { a.ingest(p) }
        #expect(a.collect(now: 0.02).losses.isEmpty)
        #expect(a.collect(now: 0.032).losses.first?.reason == .incompleteUnit)
    }

    @Test func `Unknown SSRC is ignored`() {
        var a = assembler()
        for p in unit(ssrc: 99, from: 1, ts: 10, donl: 1) { a.ingest(p) }
        #expect(a.collect(now: 1) == HPAccessUnitBatch())
    }
}

@Suite("Keyframe policy")
struct HPKeyframePolicyTests {
    private func flow(_ policy: inout HPKeyframePolicy, from start: Double, to end: Double) {
        for t in stride(from: start, through: end, by: 0.25) { policy.noteVideoPacket(at: t) }
    }

    private func requestTimes(
        _ policy: inout HPKeyframePolicy, from start: Double, to end: Double, lastPicture: Double, awaiting: Bool
    ) -> [Double] {
        stride(from: start, through: end, by: 0.05).compactMap { now in
            policy.noteVideoPacket(at: now)
            let recovery = policy.poll(
                now: now, lastPicture: lastPicture, tileCount: 4, awaitingKeyframe: awaiting)
            return recovery.requests.contains(0) ? now : nil
        }
    }

    @Test func `A throttled request is sent as soon as the limit allows`() {
        var p = HPKeyframePolicy()
        p.noteVideoPacket(at: 1)
        #expect(p.request(tiles: [0, 2], reason: .incompleteUnit, at: 1) == [0, 2])
        #expect(p.request(tiles: [2], reason: .incompleteUnit, at: 1.1).isEmpty)
        let early = p.poll(now: 1.4, lastPicture: 1, tileCount: 4, awaitingKeyframe: false)
        let due = p.poll(now: 1.55, lastPicture: 1, tileCount: 4, awaitingKeyframe: false)
        p.noteVideoPacket(at: 2.5)
        let after = p.poll(now: 2.5, lastPicture: 1, tileCount: 4, awaitingKeyframe: false)
        #expect(early.requests.isEmpty)
        #expect(due.requests == [2])
        #expect(after.requests.isEmpty)
    }

    @Test func `Keyframe is requested again until one decodes`() {
        var p = HPKeyframePolicy()
        p.noteVideoPacket(at: 1)
        #expect(p.request(tiles: [0], reason: .incompleteUnit, at: 1) == [0])
        let times = requestTimes(&p, from: 1.05, to: 2.6, lastPicture: 1, awaiting: true)
        #expect(times.count == 3)
        #expect((times.first ?? .infinity) < 1.6)
    }

    @Test func `A decoded keyframe clears throttled requests`() {
        var p = HPKeyframePolicy()
        p.noteVideoPacket(at: 1)
        _ = p.request(tiles: [1], reason: .incompleteUnit, at: 1)
        _ = p.request(tiles: [1], reason: .incompleteUnit, at: 1.1)
        p.noteKeyframe()
        #expect(requestTimes(&p, from: 1.15, to: 2, lastPicture: 1.9, awaiting: false).isEmpty)
    }

    @Test func `Stall poll hands back requests to send`() {
        var p = HPKeyframePolicy()
        flow(&p, from: 0.25, to: 3.25)
        let recovery = p.poll(now: 3.25, lastPicture: 0.25, tileCount: 4, awaitingKeyframe: false)
        #expect(recovery == HPRecovery(requests: [0, 1, 2, 3]))
    }

    @Test func `Waking from a still screen is not a stall`() {
        var p = HPKeyframePolicy()
        p.noteVideoPacket(at: 1)
        p.noteVideoPacket(at: 60)
        let recovery = p.poll(now: 60.01, lastPicture: 1, tileCount: 4, awaitingKeyframe: false)
        #expect(recovery == HPRecovery())
    }

    @Test func `Decoder restarts once per threshold`() {
        var p = HPKeyframePolicy()
        var restarts = 0
        for now in stride(from: 1.0, through: 16.0, by: 0.05) {
            p.noteVideoPacket(at: now)
            if p.poll(now: now, lastPicture: 1, tileCount: 4, awaitingKeyframe: true).restartsDecoder { restarts += 1 }
        }
        #expect(restarts == 1)
    }

    @Test func `Rate limits per tile`() {
        var p = HPKeyframePolicy()
        p.noteVideoPacket(at: 0.5)
        #expect(p.request(tiles: [0, 1], reason: .incompleteUnit, at: 0.5) == [0, 1])
        p.noteVideoPacket(at: 0.75)
        #expect(p.request(tiles: [0], reason: .incompleteUnit, at: 0.75).isEmpty)
        #expect(p.request(tiles: [0, 2], reason: .incompleteUnit, at: 0.75) == [2])
        p.noteVideoPacket(at: 1.0)
        #expect(p.request(tiles: [0, 1], reason: .incompleteUnit, at: 1.0) == [0, 1])
    }

    @Test func `Suppresses when quiet for 1.5 seconds`() {
        var p = HPKeyframePolicy()
        #expect(p.request(tiles: [0], reason: .stall, at: 0).isEmpty)
        p.noteVideoPacket(at: 1)
        #expect(p.request(tiles: [0], reason: .stall, at: 2.25) == [0])
        #expect(p.request(tiles: [1], reason: .stall, at: 2.5).isEmpty)
        #expect(p.isQuiet(at: 2.5))
        #expect(!p.isQuiet(at: 2.25))
    }

    @Test func `Suppressed requests do not consume rate limit`() {
        var p = HPKeyframePolicy()
        p.noteVideoPacket(at: 0)
        #expect(p.request(tiles: [0], reason: .decoderRejected, at: 2).isEmpty)
        p.noteVideoPacket(at: 2)
        #expect(p.request(tiles: [0], reason: .decoderRejected, at: 2) == [0])
    }

    @Test func `Stall requests every tile and repeats`() {
        var p = HPKeyframePolicy()
        flow(&p, from: 0, to: 3)
        #expect(p.pollStall(now: 2.5, lastPicture: 0, tileCount: 4).isEmpty)
        #expect(p.pollStall(now: 3, lastPicture: 0, tileCount: 4) == [0, 1, 2, 3])
        p.noteVideoPacket(at: 4)
        #expect(p.pollStall(now: 4, lastPicture: 0, tileCount: 4).isEmpty)
        p.noteVideoPacket(at: 4.5)
        #expect(p.pollStall(now: 4.5, lastPicture: 0, tileCount: 4) == [0, 1, 2, 3])
    }

    @Test func `Decoder resets after 8 seconds`() {
        var p = HPKeyframePolicy()
        flow(&p, from: 0, to: 8)
        let early = p.shouldResetDecoder(now: 7.5, lastPicture: 0)
        let late = p.shouldResetDecoder(now: 8, lastPicture: 0)
        #expect(!early)
        #expect(late)
    }
}

@Suite("Tile stacking")
struct HPTileStackingTests {
    @Test func `Last tile clipped at canvas height`() {
        let slots = HPTileStacking.slots(tileCount: 4, slotHeight: 544, canvasHeight: 2160)
        #expect(slots.map(\.originY) == [0, 544, 1088, 1632])
        #expect(slots.map(\.height) == [544, 544, 544, 528])
    }

    @Test func `Inferred slot height`() {
        #expect(HPTileStacking.inferredSlotHeight(canvasHeight: 2160, tileCount: 4) == 544)
        #expect(HPTileStacking.inferredSlotHeight(canvasHeight: 1200, tileCount: 4) == 304)
    }

    @Test func `Fully off-canvas tile has zero height`() {
        let slots = HPTileStacking.slots(tileCount: 4, slotHeight: 544, canvasHeight: 1000)
        #expect(slots.map(\.height) == [544, 456, 0, 0])
    }
}

private final class FrameLog {
    private(set) var frames: [(tile: Int, format: OSType, width: Int, height: Int, reported: Int)] = []
    private(set) var problems: [HPDecoderProblem] = []

    func record(_ outputs: [HPDecoderOutput]) {
        for output in outputs {
            switch output {
            case .frame(let f):
                f.pixelBuffer.withUnsafeBuffer { buffer in
                    frames.append(
                        (
                            f.tile, CVPixelBufferGetPixelFormatType(buffer), CVPixelBufferGetWidth(buffer),
                            CVPixelBufferGetHeight(buffer), f.height
                        ))
                }
            case .problem(let p):
                problems.append(p)
            }
        }
    }

    var snapshot:
        (frames: [(tile: Int, format: OSType, width: Int, height: Int, reported: Int)], problems: [HPDecoderProblem])
    {
        (frames, problems)
    }
}

private func annexBNALs(_ data: [UInt8]) -> [[UInt8]] {
    var starts: [(start: Int, payload: Int)] = []
    var i = 0
    while i + 3 <= data.count {
        if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1 {
            starts.append((i, i + 3))
            i += 3
        } else {
            i += 1
        }
    }
    var out: [[UInt8]] = []
    for (k, s) in starts.enumerated() {
        var end = k + 1 < starts.count ? starts[k + 1].start : data.count
        while end > s.payload, data[end - 1] == 0 { end -= 1 }
        out.append(Array(data[s.payload..<end]))
    }
    return out
}

private let ffmpeg = "/opt/homebrew/bin/ffmpeg"

private func encodeHEVC444() throws -> [UInt8]? {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hp-video-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appendingPathComponent("s.hevc")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = [
        "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=128x96:rate=10", "-frames:v", "5",
        "-c:v", "libx265", "-pix_fmt", "yuv444p", "-profile:v", "main444-8",
        "-x265-params", "log-level=error:bframes=0", out.path,
    ]
    process.standardError = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return [UInt8](try Data(contentsOf: out))
}

@Suite(
    "Video decoder",
    .enabled(
        if: FileManager.default.isExecutableFile(atPath: ffmpeg), "needs ffmpeg with libx265 to encode test streams"))
struct HPVideoDecoderTests {
    @Test func `Decodes generated HEVC 4:4:4 to 444f`() throws {
        let stream = try #require(try encodeHEVC444())
        let nals = annexBNALs(stream).map { HPNALUnit(bytes: $0, donl: 0) }
        let types = nals.map(\.type)
        #expect(Set(types).isSuperset(of: [32, 33, 34]))
        let vcl = nals.filter(\.isVCL)
        #expect(vcl.count == 5)
        #expect(vcl[0].isIRAP)

        let log = FrameLog()
        let decoder = HPVideoDecoder()
        log.record(decoder.submit(nals: [vcl[1]], tile: 0))
        #expect(log.snapshot.frames.isEmpty)
        #expect(decoder.isWaitingForIRAP)

        for nal in nals { log.record(decoder.submit(nals: [nal], tile: 0)) }
        let snap = log.snapshot
        #expect(snap.problems.isEmpty)
        #expect(snap.frames.count == 5)
        #expect(!decoder.isWaitingForIRAP)
        for f in snap.frames {
            #expect(f.format == kCVPixelFormatType_444YpCbCr8BiPlanarFullRange)
            #expect(f.width == 128)
            #expect(f.height == 96)
            #expect(f.reported == f.height)
        }
    }

    @Test func `Non-base tile IRAP does not start decoding`() throws {
        let stream = try #require(try encodeHEVC444())
        let nals = annexBNALs(stream).map { HPNALUnit(bytes: $0, donl: 0) }
        let log = FrameLog()
        let decoder = HPVideoDecoder()
        log.record(decoder.submit(nals: nals, tile: 1))
        #expect(log.snapshot.frames.isEmpty)
        log.record(decoder.submit(nals: nals, tile: 0))
        #expect(log.snapshot.frames.count == 5)
        decoder.noteGap()
        log.record(decoder.submit(nals: [nals.filter(\.isVCL)[1]], tile: 0))
        #expect(log.snapshot.frames.count == 5)
    }

    @Test func `Restart keeps parameter sets`() throws {
        let stream = try #require(try encodeHEVC444())
        let nals = annexBNALs(stream).map { HPNALUnit(bytes: $0, donl: 0) }
        let log = FrameLog()
        let decoder = HPVideoDecoder()
        log.record(decoder.submit(nals: nals, tile: 0))
        decoder.restart()
        #expect(decoder.isWaitingForIRAP)
        log.record(decoder.submit(nals: nals.filter(\.isVCL), tile: 0))
        #expect(log.snapshot.frames.count == 10)
        #expect(log.snapshot.problems.isEmpty)
    }

    @Test func `Reports missing parameter sets`() throws {
        let stream = try #require(try encodeHEVC444())
        let nals = annexBNALs(stream).map { HPNALUnit(bytes: $0, donl: 0) }
        let log = FrameLog()
        let decoder = HPVideoDecoder()
        log.record(decoder.submit(nals: nals.filter(\.isVCL), tile: 0))
        #expect(log.snapshot.problems == [.missingParameterSets(tile: 0)])
    }
}

@Suite struct HPQualityGovernorTests {
    let poor = HPLinkStats(roundTrip: .milliseconds(120), loss: 0, picturesPerSecond: 60)
    let lossy = HPLinkStats(roundTrip: .milliseconds(20), loss: 0.05, picturesPerSecond: 60)
    let clean = HPLinkStats(roundTrip: .milliseconds(12), loss: 0, picturesPerSecond: 60)

    @Test func `Steps down after a sustained poor link, not a blip`() {
        var governor = HPQualityGovernor()
        #expect(governor.observe(poor) == nil)
        #expect(governor.observe(clean) == nil)
        #expect(governor.observe(poor) == nil)
        #expect(governor.observe(poor) == nil)
        #expect(governor.observe(lossy) == 1.5)
        #expect(governor.scale == 1.5)
    }

    @Test func `Waits out the cooldown, then steps further and back up`() {
        var governor = HPQualityGovernor()
        for _ in 0..<3 { _ = governor.observe(poor) }
        #expect(governor.scale == 1.5)
        var changes: [Double] = []
        for _ in 0..<14 { if let s = governor.observe(poor) { changes.append(s) } }
        #expect(changes.isEmpty)
        if let s = governor.observe(poor) { changes.append(s) }
        #expect(changes == [1])
        for _ in 0..<14 { _ = governor.observe(clean) }
        #expect(governor.scale == 1)
        #expect(governor.observe(clean) == 1.5)
    }

    @Test func `Never goes past the ends`() {
        var governor = HPQualityGovernor()
        governor.cooldown = 0
        for _ in 0..<100 { _ = governor.observe(clean) }
        #expect(governor.scale == 2)
        for _ in 0..<100 { _ = governor.observe(poor) }
        #expect(governor.scale == 1)
    }
}

@Suite struct HPRecoveryClockTests {
    @Test func `Times a recovery from the first request to the keyframe`() {
        var clock = HPRecoveryClock()
        clock.requested(1, reason: .incompleteUnit, at: 10)
        clock.requested(4, reason: .stall, at: 10.5)
        clock.noteRestart()
        let recovery = clock.keyframe(at: 10.75)
        #expect(
            recovery
                == HPKeyframeRecovery(duration: 0.75, requests: 5, reason: .incompleteUnit, restartedDecoder: true))
        #expect(clock.keyframe(at: 11) == nil)
    }

    @Test func `Ignores throttled requests and unrequested keyframes`() {
        var clock = HPRecoveryClock()
        clock.requested(0, reason: .stall, at: 1)
        clock.noteRestart()
        #expect(clock.keyframe(at: 2) == nil)
        clock.requested(1, reason: .retry, at: 3)
        #expect(clock.keyframe(at: 3.25)?.restartedDecoder == false)
    }
}
