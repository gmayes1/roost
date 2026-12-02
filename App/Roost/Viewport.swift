import QuartzCore
import RoostKit
import SwiftUI
import Synchronization

/// Maps between view coordinates and remote framebuffer pixels for an aspect-fit, zoomed, panned display.
nonisolated struct DisplayLayout: Sendable {
    let container: CGSize
    let remote: CGSize
    let zoom: CGFloat
    let offset: CGSize
    var fill = false

    static let maximumZoom: CGFloat = 6

    var fitScale: CGFloat {
        guard remote.width > 0, remote.height > 0 else { return 1 }
        let x = container.width / remote.width, y = container.height / remote.height
        return fill ? max(x, y) : min(x, y)
    }

    var scale: CGFloat { fitScale * zoom }

    /// Zooming out stops when the whole remote screen fits; in fill mode that is below 1.
    var minimumZoom: CGFloat {
        guard fill, remote.width > 0, remote.height > 0 else { return 1 }
        let x = container.width / remote.width, y = container.height / remote.height
        return min(x, y) / max(x, y)
    }

    var displaySize: CGSize { CGSize(width: remote.width * scale, height: remote.height * scale) }

    var center: CGPoint {
        CGPoint(x: container.width / 2 + offset.width, y: container.height / 2 + offset.height)
    }

    var origin: CGPoint {
        CGPoint(x: center.x - displaySize.width / 2, y: center.y - displaySize.height / 2)
    }

    func remotePoint(for viewPoint: CGPoint) -> CGPoint {
        CGPoint(x: (viewPoint.x - origin.x) / scale, y: (viewPoint.y - origin.y) / scale)
    }

    func viewPoint(for remotePoint: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + remotePoint.x * scale, y: origin.y + remotePoint.y * scale)
    }

    func with(zoom: CGFloat) -> DisplayLayout {
        DisplayLayout(container: container, remote: remote, zoom: zoom, offset: offset, fill: fill)
    }

    func with(offset: CGSize) -> DisplayLayout {
        DisplayLayout(container: container, remote: remote, zoom: zoom, offset: offset, fill: fill)
    }

    /// How far the screen can pan from centred at this zoom.
    var panLimit: CGSize {
        CGSize(width: max(0, (displaySize.width - container.width) / 2), height: max(0, (displaySize.height - container.height) / 2))
    }

    func clampedOffset(_ proposed: CGSize) -> CGSize {
        let limit = panLimit
        return CGSize(width: min(max(-limit.width, proposed.width), limit.width), height: min(max(-limit.height, proposed.height), limit.height))
    }

    func clampedZoom(_ proposed: CGFloat) -> CGFloat {
        min(max(minimumZoom, proposed), Self.maximumZoom)
    }
}

/// Where the remote screen sits: its zoom and pan, and the motion that settles them after a gesture.
///
/// Gestures write it on the main thread; the render thread reads it at each frame's presentation time, so a fling or
/// a spring back keeps moving at the display's full rate even while the main thread is busy. While a finger is down
/// the screen follows it exactly. When it lifts, a spring seeded with the finger's speed carries the screen to rest
/// inside its bounds, and a new touch catches it wherever it is.
nonisolated final class Viewport: Sendable {
    /// Zoom is kept as its logarithm so a spring between 1× and 6× moves evenly through every level.
    @Animatable
    struct Pose: Equatable, Sendable {
        var logZoom: CGFloat
        var x: CGFloat
        var y: CGFloat

        static let identity = Pose(logZoom: 0, x: 0, y: 0)

        init(logZoom: CGFloat, x: CGFloat, y: CGFloat) {
            self.logZoom = logZoom
            self.x = x
            self.y = y
        }

        init(zoom: CGFloat, offset: CGSize) {
            self.init(logZoom: log(zoom), x: offset.width, y: offset.height)
        }

        var zoom: CGFloat { exp(logZoom) }
        var offset: CGSize { CGSize(width: x, height: y) }
    }

    struct CursorShape: Sendable {
        var size: CGSize
        var hotspot: CGPoint
    }

    private struct Settle {
        var from: Pose
        var to: Pose
        var velocity: Pose
        var start: CFTimeInterval
        var spring: Spring
    }

    private struct State {
        var container = CGSize.zero
        var remote = CGSize(width: 1, height: 1)
        var fill = false
        var pose = Pose.identity
        var settle: Settle?
        var grab: (pose: Pose, layout: DisplayLayout)?
        var pointer = CGPoint.zero
        var cursor: CursorShape?

        func layout(_ pose: Pose, remote override: CGSize? = nil) -> DisplayLayout {
            DisplayLayout(container: container, remote: override ?? remote, zoom: pose.zoom, offset: pose.offset, fill: fill)
        }

        /// The pose at `time`, and whether it is still moving.
        func pose(at time: CFTimeInterval) -> (Pose, Bool) {
            guard let settle else { return (pose, false) }
            let elapsed = max(0, time - settle.start)
            if elapsed >= settle.spring.settlingDuration { return (pose, false) }
            return (settle.spring.value(fromValue: settle.from, toValue: settle.to, initialVelocity: settle.velocity, time: elapsed), true)
        }

        /// The nearest pose inside the zoom and pan limits.
        func resting(_ pose: Pose) -> Pose {
            let base = layout(pose)
            let zoomed = base.with(zoom: base.clampedZoom(pose.zoom))
            return Pose(zoom: zoomed.zoom, offset: zoomed.clampedOffset(pose.offset))
        }
    }

    private let state = Mutex(State())
    private let changed = Mutex<(owner: ObjectIdentifier, handler: @Sendable () -> Void)?>(nil)

    /// The spring that carries the screen home after a fling or an overscroll; slightly lively, because a finger
    /// threw it.
    private static let release = Spring(duration: 0.55, bounce: 0.12)
    /// Moves the app makes on its own, such as Reset Zoom, settle without bounce.
    private static let programmatic = Spring(duration: 0.45, bounce: 0)

    /// Calls `handler` after every change, from the thread that made it. The display surface sets it to wake its link.
    /// A new owner replaces the last one.
    func onChange(owner: AnyObject, _ handler: @escaping @Sendable () -> Void) {
        changed.withLock { $0 = (ObjectIdentifier(owner), handler) }
    }

    /// Removes the handler, but only if `owner` still holds it.
    func removeOnChange(owner: AnyObject) {
        changed.withLock { if $0?.owner == ObjectIdentifier(owner) { $0 = nil } }
    }

    private func update<R>(_ body: (inout State) -> R) -> R {
        let result = state.withLock { body(&$0) }
        changed.withLock { $0?.handler }?()
        return result
    }

    private static var now: CFTimeInterval { CACurrentMediaTime() }

    // MARK: Reading

    /// The layout on screen right now, for hit testing and pointer mapping.
    var layout: DisplayLayout {
        state.withLock { state in state.layout(state.pose(at: Self.now).0) }
    }

    var pointer: CGPoint { state.withLock { $0.pointer } }

    /// Whether a fling or spring is still moving the view at `time`.
    func isMoving(at time: CFTimeInterval) -> Bool {
        state.withLock { $0.pose(at: time).1 }
    }

    /// Where to draw the screen and cursor for a frame presented at `time`. `canvas` is the size of the picture that
    /// frame draws, which can be ahead of the size the main actor has seen during a resize.
    func placement(at time: CFTimeInterval, canvas: CGSize) -> RemoteDisplay.Placement {
        state.withLock { state in
            let (pose, _) = state.pose(at: time)
            let layout = state.layout(pose, remote: canvas.width > 0 && canvas.height > 0 ? canvas : nil)
            let screen = CGRect(origin: layout.origin, size: layout.displaySize)
            let tip = layout.viewPoint(for: state.pointer)
            let cursor: CGRect
            if let shape = state.cursor {
                let scale = max(layout.scale, 0.5)
                cursor = CGRect(x: tip.x - shape.hotspot.x * scale, y: tip.y - shape.hotspot.y * scale, width: shape.size.width * scale, height: shape.size.height * scale)
            } else {
                cursor = CGRect(x: tip.x - 6, y: tip.y - 6, width: 12, height: 12)
            }
            return RemoteDisplay.Placement(screen: screen, cursor: cursor)
        }
    }

    // MARK: Inputs

    func setFrame(container: CGSize, fill: Bool) {
        update { state in
            guard state.container != container || state.fill != fill else { return }
            state.container = container
            state.fill = fill
            state.pose = state.resting(state.pose)
            state.settle = nil
        }
    }

    func setRemote(_ size: CGSize) {
        update { state in
            guard state.remote != size else { return }
            state.remote = size
            state.pose = state.resting(state.pose)
            state.settle = nil
        }
    }

    func setPointer(_ point: CGPoint) {
        update { $0.pointer = point }
    }

    /// The cursor image's size and hotspot in remote pixels, or `nil` to draw a fixed-size dot.
    func setCursor(_ shape: CursorShape?) {
        update { $0.cursor = shape }
    }

    // MARK: Gestures

    /// A finger lands: whatever is moving stops where it is, under the finger.
    func beginGesture() {
        update { state in
            let (pose, _) = state.pose(at: Self.now)
            state.pose = pose
            state.settle = nil
            state.grab = (pose, state.layout(pose))
        }
    }

    /// One-finger pan, following the finger exactly and resisting past the edges.
    func pan(by translation: CGSize) {
        update { state in
            if state.grab == nil { state.grab = (state.pose, state.layout(state.pose)) }
            guard let grab = state.grab else { return }
            let limit = grab.layout.panLimit
            state.pose.x = Self.rubberBand(grab.pose.x + translation.width, limit: limit.width, dimension: state.container.width)
            state.pose.y = Self.rubberBand(grab.pose.y + translation.height, limit: limit.height, dimension: state.container.height)
        }
    }

    /// Pinch around `anchor`: the remote point under the fingers when the pinch began stays under them. Past the zoom
    /// limits the pinch meets growing resistance instead of a wall.
    func pinch(magnification: CGFloat, anchor: CGPoint) {
        update { state in
            if state.grab == nil { state.grab = (state.pose, state.layout(state.pose)) }
            guard let grab = state.grab else { return }
            let proposed = grab.pose.logZoom + log(max(magnification, 0.01))
            let low = log(grab.layout.minimumZoom), high = log(DisplayLayout.maximumZoom)
            let logZoom: CGFloat
            if proposed > high {
                logZoom = high + Self.rubberBand(proposed - high, limit: 0, dimension: 0.6)
            } else if proposed < low {
                logZoom = low + Self.rubberBand(proposed - low, limit: 0, dimension: 0.6)
            } else {
                logZoom = proposed
            }
            let pinned = grab.layout.remotePoint(for: anchor)
            let zoomed = grab.layout.with(zoom: exp(logZoom))
            let drift = zoomed.viewPoint(for: pinned)
            state.pose = Pose(logZoom: logZoom, x: grab.pose.x + anchor.x - drift.x, y: grab.pose.y + anchor.y - drift.y)
        }
    }

    /// The finger lifts. The screen keeps the finger's speed, decelerates the way a scroll view does, and springs back
    /// inside its bounds if the fling or the drag carried it past an edge.
    func endGesture(velocity: CGSize = .zero, zoomVelocity: CGFloat = 0) {
        update { state in
            state.grab = nil
            let pose = state.pose
            let rate: CGFloat = 0.998
            let projection = rate / (1 - rate) / 1000
            let target = state.resting(Pose(
                logZoom: pose.logZoom,
                x: pose.x + velocity.width * projection,
                y: pose.y + velocity.height * projection
            ))
            let speed = Pose(logZoom: zoomVelocity, x: velocity.width, y: velocity.height)
            guard target != pose || speed != .identity else { return }
            state.settle = Settle(from: pose, to: target, velocity: speed, start: Self.now, spring: Self.release)
            state.pose = target
        }
    }

    /// Zooms by `factor` around the view's centre, as the trackpad's pinch does. Small steps, no resistance.
    func zoom(by factor: CGFloat) {
        update { state in
            let (pose, _) = state.pose(at: Self.now)
            state.settle = nil
            let layout = state.layout(pose)
            let zoom = layout.clampedZoom(pose.zoom * factor)
            state.pose = Pose(zoom: zoom, offset: layout.with(zoom: zoom).clampedOffset(pose.offset))
        }
    }

    /// Pans just enough to keep the pointer inside the middle of the view when zoomed in.
    func follow() {
        update { state in
            let (pose, moving) = state.pose(at: Self.now)
            guard !moving, state.grab == nil else { return }
            let layout = state.layout(pose)
            guard layout.displaySize.width > layout.container.width + 1 || layout.displaySize.height > layout.container.height + 1 else { return }
            let point = layout.viewPoint(for: state.pointer)
            let margin = min(layout.container.width, layout.container.height) * 0.2
            var shift = CGSize.zero
            if point.x < margin { shift.width = margin - point.x }
            if point.x > layout.container.width - margin { shift.width = layout.container.width - margin - point.x }
            if point.y < margin { shift.height = margin - point.y }
            if point.y > layout.container.height - margin { shift.height = layout.container.height - margin - point.y }
            guard shift != .zero else { return }
            state.pose = Pose(zoom: pose.zoom, offset: layout.clampedOffset(CGSize(width: pose.x + shift.width, height: pose.y + shift.height)))
        }
    }

    /// Back to the whole screen, fitted.
    func reset(animated: Bool) {
        update { state in
            let (pose, _) = state.pose(at: Self.now)
            state.grab = nil
            let target = state.resting(.identity)
            if animated, pose != target {
                state.settle = Settle(from: pose, to: target, velocity: .identity, start: Self.now, spring: Self.programmatic)
            } else {
                state.settle = nil
            }
            state.pose = target
        }
    }

    /// UIScrollView's rubber band: within the limit the value passes through; past it, each extra point moves less.
    private static func rubberBand(_ value: CGFloat, limit: CGFloat, dimension: CGFloat) -> CGFloat {
        let excess = abs(value) - limit
        guard excess > 0, dimension > 0 else { return value }
        let resisted = (1 - 1 / (excess * 0.55 / dimension + 1)) * dimension
        return (limit + resisted) * (value < 0 ? -1 : 1)
    }
}
