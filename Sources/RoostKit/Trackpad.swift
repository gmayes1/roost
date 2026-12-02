import CoreGraphics
import Foundation

/// Turns raw multi-touch samples on the deck into Mac trackpad actions.
///
/// One finger moves the pointer, a quick tap clicks, two fingers scroll or pinch to zoom, a quick two-finger tap
/// right-clicks, and a tap followed by touching down again within `dragWindow` holds the button for a drag.
public struct Trackpad: Sendable {
    public struct Touch: Sendable, Equatable {
        public var id: Int
        public var location: CGPoint
        public var ended: Bool

        public init(id: Int, location: CGPoint, ended: Bool = false) {
            self.id = id
            self.location = location
            self.ended = ended
        }
    }

    public enum Action: Sendable, Equatable {
        case move(dx: CGFloat, dy: CGFloat)
        case click(right: Bool)
        case press
        case release
        case scroll(dx: Int, dy: Int)
        /// Multiply the view's zoom by `scale`.
        case zoom(scale: CGFloat)
    }

    private enum TwoFinger { case undecided, scroll, pinch }

    public var tapDistance: CGFloat = 8
    public var tapDuration: TimeInterval = 0.3
    public var dragWindow: TimeInterval = 0.35
    public var scrollStep: CGFloat = 10

    private var last: [Int: CGPoint] = [:]
    private var gestureStart: TimeInterval?
    private var maxFingers = 0
    private var travel: CGFloat = 0
    private var scrollRemainder = CGSize.zero
    private var lastTapEnd: TimeInterval?
    private var dragging = false
    private var twoFinger = TwoFinger.undecided
    private var spreadChange: CGFloat = 0
    private var parallelTravel: CGFloat = 0
    /// Two-finger motion made while deciding between scroll and pinch, so it scrolls once the gesture is a scroll.
    private var undecidedMotion = CGSize.zero
    public var pinchThreshold: CGFloat = 12

    public init() {}

    /// Feed the full set of touches seen at `time`. Touches marked `ended` are removed after this sample.
    public mutating func update(_ touches: [Touch], at time: TimeInterval) -> [Action] {
        var actions: [Action] = []
        let live = touches.filter { !$0.ended }

        if gestureStart == nil, !touches.isEmpty {
            gestureStart = time
            maxFingers = 0
            travel = 0
            scrollRemainder = .zero
            twoFinger = .undecided
            spreadChange = 0
            parallelTravel = 0
            undecidedMotion = .zero
            if let tapEnd = lastTapEnd, time - tapEnd < dragWindow, live.count == 1 {
                dragging = true
                actions.append(.press)
            }
            lastTapEnd = nil
        }
        maxFingers = max(maxFingers, live.count)

        let deltas = touches.compactMap { touch -> CGSize? in
            guard let previous = last[touch.id] else { return nil }
            return CGSize(width: touch.location.x - previous.x, height: touch.location.y - previous.y)
        }
        if !deltas.isEmpty {
            let mean = CGSize(
                width: deltas.map(\.width).reduce(0, +) / CGFloat(deltas.count),
                height: deltas.map(\.height).reduce(0, +) / CGFloat(deltas.count)
            )
            travel += hypot(mean.width, mean.height)
            if maxFingers >= 2, live.count >= 2, let spread = spreadRatio(touches) {
                if twoFinger == .undecided {
                    spreadChange += abs(spread.now - spread.before)
                    parallelTravel += hypot(mean.width, mean.height)
                    undecidedMotion.width += mean.width
                    undecidedMotion.height += mean.height
                    if spreadChange >= pinchThreshold, spreadChange > parallelTravel {
                        twoFinger = .pinch
                    } else if parallelTravel >= pinchThreshold {
                        twoFinger = .scroll
                        scrollRemainder = CGSize(width: undecidedMotion.width - mean.width, height: undecidedMotion.height - mean.height)
                    }
                }
            }
            if maxFingers >= 2, live.count >= 2, twoFinger == .pinch {
                if let spread = spreadRatio(touches), spread.before > 0, spread.now != spread.before {
                    actions.append(.zoom(scale: spread.now / spread.before))
                }
            } else if maxFingers >= 2, live.count >= 2, twoFinger == .scroll {
                let total = CGSize(width: mean.width + scrollRemainder.width, height: mean.height + scrollRemainder.height)
                let ticksX = Int(total.width / scrollStep), ticksY = Int(total.height / scrollStep)
                scrollRemainder = CGSize(
                    width: total.width - CGFloat(ticksX) * scrollStep,
                    height: total.height - CGFloat(ticksY) * scrollStep
                )
                if ticksX != 0 || ticksY != 0 {
                    actions.append(.scroll(dx: -ticksX, dy: -ticksY))
                }
            } else if maxFingers == 1, mean != .zero {
                actions.append(.move(dx: mean.width, dy: mean.height))
            }
        }

        for touch in touches {
            if touch.ended { last[touch.id] = nil } else { last[touch.id] = touch.location }
        }

        if live.isEmpty, let start = gestureStart {
            let quick = time - start < tapDuration && travel < tapDistance
            if dragging {
                actions.append(.release)
                dragging = false
            } else if quick {
                actions.append(.click(right: maxFingers >= 2))
                if maxFingers == 1 { lastTapEnd = time }
            }
            gestureStart = nil
            last.removeAll()
        }
        return actions
    }

    /// Distance between the first two touches before and after this sample, when both were seen before.
    private func spreadRatio(_ touches: [Touch]) -> (before: CGFloat, now: CGFloat)? {
        let pair = touches.filter { !$0.ended }.prefix(2)
        guard pair.count == 2 else { return nil }
        let a = pair[pair.startIndex], b = pair[pair.startIndex + 1]
        guard let pa = last[a.id], let pb = last[b.id] else { return nil }
        return (hypot(pa.x - pb.x, pa.y - pb.y), hypot(a.location.x - b.location.x, a.location.y - b.location.y))
    }
}
