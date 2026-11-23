import CoreGraphics

/// Converts continuous scroll translation in points into whole wheel ticks, carrying the remainder.
/// Content moving up (negative translation) scrolls the Mac down, matching the trackpad deck.
public struct ScrollAccumulator: Sendable {
    public var step: CGFloat
    private var last = CGPoint.zero
    private var remainder = CGSize.zero

    public init(step: CGFloat = 12) {
        self.step = step
    }

    public mutating func begin() {
        last = .zero
        remainder = .zero
    }

    /// `translation` is the cumulative translation since the gesture began. Returns ticks for `RFBSession.scroll`.
    public mutating func ticks(for translation: CGPoint) -> (dx: Int, dy: Int) {
        let total = CGSize(
            width: translation.x - last.x + remainder.width,
            height: translation.y - last.y + remainder.height
        )
        last = translation
        let x = Int(total.width / step), y = Int(total.height / step)
        remainder = CGSize(width: total.width - CGFloat(x) * step, height: total.height - CGFloat(y) * step)
        return (-x, -y)
    }
}
