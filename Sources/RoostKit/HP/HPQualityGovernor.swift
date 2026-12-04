/// Chooses the High Performance stream's backing scale from how the link is doing.
///
/// Fewer pixels per frame means less to encode on the Mac and fewer packets on the air, so on a busy or lossy Wi-Fi
/// link a lower scale cuts both delay and loss. On a clean link it steps back up for sharpness. Each change resizes the
/// Mac's virtual display and costs a fresh keyframe, so changes need a sustained reason and are spaced apart.
public struct HPQualityGovernor: Sendable, Equatable {
    /// Backing scales from sharpest to lightest.
    public static let scales: [Double] = [2, 1.5, 1]

    public private(set) var scale: Double = 2
    private var poorSeconds = 0
    private var goodSeconds = 0
    private var secondsSinceChange = Int.max / 2

    /// Seconds of a poor link before stepping down.
    public var degradeAfter = 3
    /// Seconds of a clean link before stepping up.
    public var recoverAfter = 10
    /// Minimum seconds between changes.
    public var cooldown = 15

    public init() {}

    /// Feeds one second of stats. Returns the new scale when it should change, else nil.
    public mutating func observe(_ stats: HPLinkStats) -> Double? {
        secondsSinceChange += 1
        let rtt = stats.roundTrip.map { $0 / .seconds(1) }
        let poor = (rtt ?? 0) > 0.080 || stats.loss > 0.03
        let good = (rtt.map { $0 < 0.040 } ?? true) && stats.loss < 0.005
        poorSeconds = poor ? poorSeconds + 1 : 0
        goodSeconds = good ? goodSeconds + 1 : 0
        guard secondsSinceChange >= cooldown, let index = Self.scales.firstIndex(of: scale) else { return nil }
        if poorSeconds >= degradeAfter, index + 1 < Self.scales.count {
            return change(to: Self.scales[index + 1])
        }
        if goodSeconds >= recoverAfter, index > 0 {
            return change(to: Self.scales[index - 1])
        }
        return nil
    }

    private mutating func change(to newScale: Double) -> Double {
        scale = newScale
        poorSeconds = 0
        goodSeconds = 0
        secondsSinceChange = 0
        return newScale
    }
}
