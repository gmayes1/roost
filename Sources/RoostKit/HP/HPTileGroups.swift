import Foundation

/// A run of consecutive SSRCs carrying the tiles of one quality group; the lowest SSRC is tile 0.
public struct HPTileGroup: Sendable, Equatable {
    public var base: UInt32
    public var count: Int

    /// Creates a group of `count` SSRCs starting at `base`.
    public init(base: UInt32, count: Int) {
        self.base = base
        self.count = count
    }

    /// Tile index of an SSRC in this group, or nil when it is outside it.
    public func tileIndex(for ssrc: UInt32) -> Int? {
        let d = ssrc &- base
        return d < UInt32(count) ? Int(d) : nil
    }

    /// The SSRCs of the group in tile order.
    public var ssrcs: [UInt32] { (0 ..< count).map { base &+ UInt32($0) } }
}

/// Learns host video SSRCs from traffic and adopts, replaces and blacklists tile groups.
public struct HPTileGroupTracker: Sendable {
    public var tileCount: Int
    public var settle: Double
    public var evaluationInterval: Double
    public var cooldown: Double
    public var minimumPackets: Int
    public var stallLimit: Double
    public var reofferWindow: Double
    public var excluded: Set<UInt32>

    public private(set) var current: HPTileGroup?
    public private(set) var blacklist: Set<UInt32> = []

    private var counts: [UInt32: Int] = [:]
    private var settleStart: Double?
    private var lastEvaluation: Double?
    private var lastAdoption: Double?
    private var adoptedAt: Double?
    private var lastDecodedFrame: Double?
    private var reofferAt: Double?

    /// Creates a tracker for groups of `tileCount` SSRCs with the spec's default timings.
    public init(
        tileCount: Int,
        settle: Double = 0.3,
        evaluationInterval: Double = 0.05,
        cooldown: Double = 1.5,
        minimumPackets: Int = 5,
        stallLimit: Double = 2,
        reofferWindow: Double = 5,
        excluded: Set<UInt32> = []
    ) {
        self.tileCount = tileCount
        self.settle = settle
        self.evaluationInterval = evaluationInterval
        self.cooldown = cooldown
        self.minimumPackets = minimumPackets
        self.stallLimit = stallLimit
        self.reofferWindow = reofferWindow
        self.excluded = excluded
    }

    /// Records one video packet from `ssrc`; blacklisted and excluded SSRCs are ignored.
    public mutating func observe(ssrc: UInt32, at now: Double) {
        guard !blacklist.contains(ssrc), !excluded.contains(ssrc) else { return }
        if settleStart == nil { settleStart = now }
        counts[ssrc, default: 0] += 1
    }

    /// Records that a picture was decoded, which resets the stall timer.
    public mutating func noteDecodedFrame(at now: Double) {
        lastDecodedFrame = now
    }

    /// Records a media re-offer: counting restarts and replacement is allowed for the re-offer window.
    public mutating func noteReoffer(at now: Double) {
        reofferAt = now
        counts.removeAll()
        settleStart = now
    }

    /// Tile index of an SSRC in the adopted group.
    public func tileIndex(for ssrc: UInt32) -> Int? {
        current?.tileIndex(for: ssrc)
    }

    /// Re-evaluates the candidates; returns the group when one is newly adopted.
    public mutating func evaluate(now: Double) -> HPTileGroup? {
        guard let settleStart, now - settleStart >= settle else { return nil }
        if let last = lastEvaluation, now - last < evaluationInterval { return nil }
        lastEvaluation = now
        if let lastAdoption, now - lastAdoption < cooldown { return nil }
        guard let candidate = bestCandidate() else { return nil }
        if let current {
            guard candidate != current, replacementAllowed(now: now) else { return nil }
            blacklist.formUnion(current.ssrcs)
        }
        current = candidate
        lastAdoption = now
        adoptedAt = now
        lastDecodedFrame = nil
        counts.removeAll()
        return candidate
    }

    private func replacementAllowed(now: Double) -> Bool {
        guard let current else { return true }
        if current.count != tileCount { return true }
        if let reofferAt, now - reofferAt <= reofferWindow { return true }
        let reference = lastDecodedFrame ?? adoptedAt ?? now
        return now - reference > stallLimit
    }

    private func bestCandidate() -> HPTileGroup? {
        guard tileCount > 0 else { return nil }
        let currentSet = Set(current?.ssrcs ?? [])
        var best: (group: HPTileGroup, total: Int)?
        for base in counts.keys.sorted() {
            var total = 0
            var ok = true
            for i in 0 ..< tileCount {
                let s = base &+ UInt32(i)
                let c = counts[s] ?? 0
                if c < minimumPackets || currentSet.contains(s) || blacklist.contains(s) {
                    ok = false
                    break
                }
                total += c
            }
            if ok, total > (best?.total ?? -1) {
                best = (HPTileGroup(base: base, count: tileCount), total)
            }
        }
        return best?.group
    }
}
