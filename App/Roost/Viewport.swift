import QuartzCore
import RoostKit
import SwiftUI
import Synchronization

nonisolated struct DisplayLayout: Sendable {
    let container: CGSize
    let remote: CGSize
    let zoom: CGFloat
    let offset: CGSize
    var fill = false

    static let maximumZoom: CGFloat = 6

    var fitScale: CGFloat {
        guard remote.width > 0, remote.height > 0 else { return 1 }
        let x = container.width / remote.width
        let y = container.height / remote.height
        return fill ? max(x, y) : min(x, y)
    }

    var scale: CGFloat { fitScale * zoom }

    var minimumZoom: CGFloat {
        guard fill, remote.width > 0, remote.height > 0 else { return 1 }
        let x = container.width / remote.width
        let y = container.height / remote.height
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

    var panLimit: CGSize {
        CGSize(
            width: max(0, (displaySize.width - container.width) / 2),
            height: max(0, (displaySize.height - container.height) / 2))
    }

    func clampedOffset(_ proposed: CGSize) -> CGSize {
        let limit = panLimit
        return CGSize(
            width: min(max(-limit.width, proposed.width), limit.width),
            height: min(max(-limit.height, proposed.height), limit.height))
    }

    func clampedZoom(_ proposed: CGFloat) -> CGFloat {
        min(max(minimumZoom, proposed), Self.maximumZoom)
    }
}

nonisolated final class Viewport: Sendable {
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
            DisplayLayout(
                container: container, remote: override ?? remote, zoom: pose.zoom, offset: pose.offset, fill: fill)
        }

        func pose(at time: CFTimeInterval) -> (Pose, Bool) {
            guard let settle else { return (pose, false) }
            let elapsed = max(0, time - settle.start)
            if elapsed >= settle.spring.settlingDuration { return (pose, false) }
            return (
                settle.spring.value(
                    fromValue: settle.from, toValue: settle.to, initialVelocity: settle.velocity, time: elapsed), true
            )
        }

        func resting(_ pose: Pose) -> Pose {
            let base = layout(pose)
            let zoomed = base.with(zoom: base.clampedZoom(pose.zoom))
            return Pose(zoom: zoomed.zoom, offset: zoomed.clampedOffset(pose.offset))
        }
    }

    private let state = Mutex(State())
    private let changed = Mutex<ChangeHandler?>(nil)

    private static let release = Spring(duration: 0.55, bounce: 0.12)
    private static let programmatic = Spring(duration: 0.45, bounce: 0)

    func onChange(owner: AnyObject, _ handler: @escaping @Sendable () -> Void) {
        let box = ChangeHandler(owner: owner, call: handler)
        changed.withLock { $0 = box }
    }

    func removeOnChange(owner: AnyObject) {
        changed.withLock { if $0?.isOwned(by: owner) == true { $0 = nil } }
    }

    private func update<R>(_ body: (inout State) -> R) -> R {
        let result = state.withLock { body(&$0) }
        changed.withLock { $0 }?.call()
        return result
    }

    private static var now: CFTimeInterval { CACurrentMediaTime() }

    var layout: DisplayLayout {
        state.withLock { state in state.layout(state.pose(at: Self.now).0) }
    }

    var pointer: CGPoint { state.withLock { $0.pointer } }

    func isMoving(at time: CFTimeInterval) -> Bool {
        state.withLock { $0.pose(at: time).1 }
    }

    func placement(at time: CFTimeInterval, canvas: CGSize) -> RemoteDisplay.Placement {
        state.withLock { state in
            let (pose, _) = state.pose(at: time)
            let layout = state.layout(pose, remote: canvas.width > 0 && canvas.height > 0 ? canvas : nil)
            let screen = CGRect(origin: layout.origin, size: layout.displaySize)
            let tip = layout.viewPoint(for: state.pointer)
            let cursor: CGRect
            if let shape = state.cursor {
                let scale = max(layout.scale, 0.5)
                cursor = CGRect(
                    x: tip.x - shape.hotspot.x * scale, y: tip.y - shape.hotspot.y * scale,
                    width: shape.size.width * scale, height: shape.size.height * scale)
            } else {
                cursor = CGRect(x: tip.x - 6, y: tip.y - 6, width: 12, height: 12)
            }
            return RemoteDisplay.Placement(screen: screen, cursor: cursor)
        }
    }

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

    func setCursor(_ shape: CursorShape?) {
        update { $0.cursor = shape }
    }

    func beginGesture() {
        update { state in
            let (pose, _) = state.pose(at: Self.now)
            state.pose = pose
            state.settle = nil
            state.grab = (pose, state.layout(pose))
        }
    }

    func pan(by translation: CGSize) {
        update { state in
            if state.grab == nil { state.grab = (state.pose, state.layout(state.pose)) }
            guard let grab = state.grab else { return }
            let limit = grab.layout.panLimit
            state.pose.x = Self.rubberBand(
                grab.pose.x + translation.width, limit: limit.width, dimension: state.container.width)
            state.pose.y = Self.rubberBand(
                grab.pose.y + translation.height, limit: limit.height, dimension: state.container.height)
        }
    }

    func pinch(magnification: CGFloat, anchor: CGPoint) {
        update { state in
            if state.grab == nil { state.grab = (state.pose, state.layout(state.pose)) }
            guard let grab = state.grab else { return }
            let proposed = grab.pose.logZoom + log(max(magnification, 0.01))
            let low = log(grab.layout.minimumZoom)
            let high = log(DisplayLayout.maximumZoom)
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
            state.pose = Pose(
                logZoom: logZoom, x: grab.pose.x + anchor.x - drift.x, y: grab.pose.y + anchor.y - drift.y)
        }
    }

    func endGesture(velocity: CGSize = .zero, zoomVelocity: CGFloat = 0) {
        update { state in
            state.grab = nil
            let pose = state.pose
            let rate: CGFloat = 0.998
            let projection = rate / (1 - rate) / 1000
            let target = state.resting(
                Pose(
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

    func zoom(by factor: CGFloat) {
        update { state in
            let (pose, _) = state.pose(at: Self.now)
            state.settle = nil
            let layout = state.layout(pose)
            let zoom = layout.clampedZoom(pose.zoom * factor)
            state.pose = Pose(zoom: zoom, offset: layout.with(zoom: zoom).clampedOffset(pose.offset))
        }
    }

    func follow() {
        update { state in
            let (pose, moving) = state.pose(at: Self.now)
            guard !moving, state.grab == nil else { return }
            let layout = state.layout(pose)
            guard
                layout.displaySize.width > layout.container.width + 1
                    || layout.displaySize.height > layout.container.height + 1
            else { return }
            let point = layout.viewPoint(for: state.pointer)
            let margin = min(layout.container.width, layout.container.height) * 0.2
            var shift = CGSize.zero
            if point.x < margin { shift.width = margin - point.x }
            if point.x > layout.container.width - margin { shift.width = layout.container.width - margin - point.x }
            if point.y < margin { shift.height = margin - point.y }
            if point.y > layout.container.height - margin { shift.height = layout.container.height - margin - point.y }
            guard shift != .zero else { return }
            state.pose = Pose(
                zoom: pose.zoom,
                offset: layout.clampedOffset(CGSize(width: pose.x + shift.width, height: pose.y + shift.height)))
        }
    }

    func reset(animated: Bool) {
        update { state in
            let (pose, _) = state.pose(at: Self.now)
            state.grab = nil
            let target = state.resting(.identity)
            if animated, pose != target {
                state.settle = Settle(
                    from: pose, to: target, velocity: .identity, start: Self.now, spring: Self.programmatic)
            } else {
                state.settle = nil
            }
            state.pose = target
        }
    }

    private static func rubberBand(_ value: CGFloat, limit: CGFloat, dimension: CGFloat) -> CGFloat {
        let excess = abs(value) - limit
        guard excess > 0, dimension > 0 else { return value }
        let resisted = (1 - 1 / (excess * 0.55 / dimension + 1)) * dimension
        return (limit + resisted) * (value < 0 ? -1 : 1)
    }
}
