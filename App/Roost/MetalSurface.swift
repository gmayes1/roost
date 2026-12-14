import QuartzCore
import RoostKit
import SwiftUI
import Synchronization
import UIKit

struct MetalSurface: UIViewRepresentable {
    let display: RemoteDisplay
    let viewport: Viewport

    func makeUIView(context: Context) -> SurfaceView {
        SurfaceView(display: display, viewport: viewport)
    }

    func updateUIView(_ view: SurfaceView, context: Context) {}

    static func dismantleUIView(_ view: SurfaceView, coordinator: ()) {
        view.stop()
    }

    final class SurfaceView: UIView {
        override static var layerClass: AnyClass { CAMetalLayer.self }
        private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
        private let display: RemoteDisplay
        private let viewport: Viewport
        private var loop: RenderLoop?

        init(display: RemoteDisplay, viewport: Viewport) {
            self.display = display
            self.viewport = viewport
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("SurfaceView is created in code.") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                stop()
            } else if loop == nil {
                if BenchMode.current != nil, let screen = window?.windowScene?.screen {
                    BenchMode.trace("screen max fps \(screen.maximumFramesPerSecond)")
                }
                display.attach(metalLayer)
                loop = RenderLoop(layer: metalLayer, display: display, viewport: viewport)
                loop?.resize(drawableSize, scale: traitCollection.displayScale)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            metalLayer.contentsScale = traitCollection.displayScale
            loop?.resize(drawableSize, scale: traitCollection.displayScale)
        }

        private var drawableSize: CGSize {
            let scale = traitCollection.displayScale
            return CGSize(width: bounds.width * scale, height: bounds.height * scale)
        }

        func stop() {
            guard let loop else { return }
            loop.stop()
            self.loop = nil
        }
    }
}

private nonisolated final class RenderLoop: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    private struct State {
        var dirty = true
        var paused = false
        var drawableSize = CGSize.zero
        var scale: CGFloat = 1
        var applied = CGSize.zero
        var lastDraw: CFTimeInterval = 0
        var scheduled = false
        var previousTarget: CFTimeInterval = 0
        var ticks: [Double] = []
        var leads: [Double] = []
        var runLoop: CFRunLoop?
    }

    private static let idleGrace: CFTimeInterval = 0.25
    private static let direct = UserDefaults.standard.bool(forKey: "RoostDirectPresent")
    private static let minimumRate = UserDefaults.standard.float(forKey: "RoostLinkMinimum")
    private static let measuring = BenchMode.current != nil

    private let layer: CAMetalLayer
    private let display: RemoteDisplay
    private let viewport: Viewport
    private let state = Mutex(State())
    private var link: CAMetalDisplayLink?

    init(layer: CAMetalLayer, display: RemoteDisplay, viewport: Viewport) {
        self.layer = layer
        self.display = display
        self.viewport = viewport
        super.init()
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            if !Self.direct {
                let link = CAMetalDisplayLink(metalLayer: self.layer)
                link.delegate = self
                link.preferredFrameRateRange = CAFrameRateRange(
                    minimum: Self.minimumRate > 0 ? Self.minimumRate : 60, maximum: 120, preferred: 120)
                link.preferredFrameLatency = 1
                link.add(to: .current, forMode: .default)
                self.link = link
            }
            if Self.direct { RunLoop.current.add(NSMachPort(), forMode: .default) }
            state.withLock { $0.runLoop = CFRunLoopGetCurrent() }
            started.signal()
            CFRunLoopRun()
        }
        thread.name = "Roost render"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()
        display.onChange(owner: self) { [weak self] in self?.setNeedsDraw() }
        viewport.onChange(owner: self) { [weak self] in self?.setNeedsDraw() }
    }

    func setNeedsDraw() {
        guard !Self.direct else {
            scheduleDirectDraw()
            return
        }
        let wake = state.withLock { state -> Bool in
            state.dirty = true
            guard state.paused else { return false }
            state.paused = false
            return true
        }
        if wake { perform { $0.link?.isPaused = false } }
    }

    func resize(_ size: CGSize, scale: CGFloat) {
        if Self.direct {
            state.withLock { state in
                state.drawableSize = size
                state.scale = scale
            }
            scheduleDirectDraw()
            return
        }
        let wake = state.withLock { state -> Bool in
            state.drawableSize = size
            state.scale = scale
            state.dirty = true
            guard state.paused else { return false }
            state.paused = false
            return true
        }
        if wake { perform { $0.link?.isPaused = false } }
    }

    func stop() {
        display.removeOnChange(owner: self)
        viewport.removeOnChange(owner: self)
        perform { loop in
            loop.link?.invalidate()
            loop.link = nil
            loop.state.withLock { $0.runLoop = nil }
            loop.display.detach(loop.layer)
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }

    private func scheduleDirectDraw() {
        let schedule = state.withLock { state -> Bool in
            state.dirty = true
            guard !state.scheduled else { return false }
            state.scheduled = true
            return true
        }
        if schedule { perform { $0.drawDirect() } }
    }

    private func drawDirect() {
        let now = CACurrentMediaTime()
        let frame = state.withLock { state -> (scale: CGFloat, size: CGSize?) in
            state.scheduled = false
            state.dirty = false
            let resize = state.drawableSize != state.applied && state.drawableSize != .zero ? state.drawableSize : nil
            if let resize { state.applied = resize }
            return (state.scale, resize)
        }
        if let size = frame.size { layer.drawableSize = size }
        if display.hasScreen, let drawable = layer.nextDrawable() {
            display.draw(to: drawable, scale: frame.scale) { [viewport] canvas in
                viewport.placement(at: now, canvas: canvas)
            }
        }
        if frame.size != nil || viewport.isMoving(at: now) { scheduleDirectDraw() }
    }

    @discardableResult
    private func perform(_ body: @escaping @Sendable (RenderLoop) -> Void) -> Bool {
        state.withLock { state in
            guard let runLoop = state.runLoop else { return false }
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in body(self) }
            CFRunLoopWakeUp(runLoop)
            return true
        }
    }

    private func measure(_ link: CAMetalDisplayLink, target: CFTimeInterval) {
        let now = CACurrentMediaTime()
        let report = state.withLock { state -> (ticks: [Double], leads: [Double])? in
            if state.previousTarget > 0 { state.ticks.append((target - state.previousTarget) * 1000) }
            state.previousTarget = target
            state.leads.append((target - now) * 1000)
            guard state.leads.count >= 600 else { return nil }
            defer {
                state.ticks.removeAll(keepingCapacity: true)
                state.leads.removeAll(keepingCapacity: true)
            }
            return (state.ticks, state.leads)
        }
        guard let report else { return }
        func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
        let info = ProcessInfo.processInfo
        BenchMode.trace(
            "link tick p50 \(median(report.ticks).formatted(.number.precision(.fractionLength(2)))) ms"
                + " lead p50 \(median(report.leads).formatted(.number.precision(.fractionLength(2)))) ms"
                + " latency \(link.preferredFrameLatency) range \(link.preferredFrameRateRange.minimum)"
                + " lowPower \(info.isLowPowerModeEnabled) thermal \(info.thermalState.rawValue)")
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let time = update.targetPresentationTimestamp
        if Self.measuring { measure(link, target: time) }
        let moving = viewport.isMoving(at: time)
        let frame = state.withLock { state -> (draw: Bool, pause: Bool, scale: CGFloat, size: CGSize?) in
            let draw = state.dirty || moving
            state.dirty = false
            guard draw else {
                let pause = time - state.lastDraw > Self.idleGrace
                if pause { state.paused = true }
                return (false, pause, state.scale, nil)
            }
            state.lastDraw = time
            let resize = state.drawableSize != state.applied && state.drawableSize != .zero ? state.drawableSize : nil
            if let resize {
                state.applied = resize
                state.dirty = true
            }
            return (true, false, state.scale, resize)
        }
        guard frame.draw else {
            if frame.pause { link.isPaused = true }
            return
        }
        if display.hasScreen {
            display.draw(to: update.drawable, scale: frame.scale, target: time) { [viewport] canvas in
                viewport.placement(at: time, canvas: canvas)
            }
        }
        if let size = frame.size { layer.drawableSize = size }
    }
}
