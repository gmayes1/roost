import Foundation

public struct HPTileGroup: Sendable, Equatable {
    public var base: UInt32
    public var count: Int

    public init(base: UInt32, count: Int) {
        self.base = base
        self.count = count
    }

    public func tileIndex(for ssrc: UInt32) -> Int? {
        let d = ssrc &- base
        return d < UInt32(count) ? Int(d) : nil
    }

    public var ssrcs: [UInt32] { (0 ..< count).map { base &+ UInt32($0) } }
}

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

    public mutating func observe(ssrc: UInt32, at now: Double) {
        guard !blacklist.contains(ssrc), !excluded.contains(ssrc) else { return }
        if settleStart == nil { settleStart = now }
        counts[ssrc, default: 0] += 1
    }

    public mutating func noteDecodedFrame(at now: Double) {
        lastDecodedFrame = now
    }

    public mutating func noteReoffer(at now: Double) {
        reofferAt = now
        counts.removeAll()
        settleStart = now
    }

    public func tileIndex(for ssrc: UInt32) -> Int? {
        current?.tileIndex(for: ssrc)
    }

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
