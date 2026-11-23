import CoreGraphics
import Foundation

/// Turns raw multi-touch samples on the deck into Mac trackpad actions.
///
/// One finger moves the pointer, a quick tap clicks, two fingers scroll, a quick two-finger tap right-clicks,
/// and a tap followed by touching down again within `dragWindow` holds the button for a drag.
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
    }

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
            if maxFingers >= 2, live.count >= 2 {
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
}
