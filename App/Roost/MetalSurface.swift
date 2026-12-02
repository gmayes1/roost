import QuartzCore
import RoostKit
import SwiftUI
import Synchronization
import UIKit

/// Hosts the CAMetalLayer that RemoteDisplay draws into. SwiftUI has no view that hosts a Metal layer directly, so a
/// small UIView owns it.
///
/// Nothing per frame passes through SwiftUI: new tiles, pointer moves and gestures wake the surface's own render
/// thread, which draws at the display's rate (up to 120 Hz) and sleeps when nothing changes.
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

        /// The layer's drawables are kept resident and the render thread runs only while the view is in a window.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                stop()
            } else if loop == nil {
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
            display.detach(metalLayer)
        }
    }
}

/// A render thread with its own run loop and `CAMetalDisplayLink`. Frames are drawn and presented here, so a busy
/// main thread (SwiftUI layout, input handling) never delays one.
///
/// `link` is created on the render thread and only touched there. Everything other threads share, the run loop
/// included, goes through `state`. The running thread keeps the loop alive until `stop()` ends its run loop.
private nonisolated final class RenderLoop: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    private struct State {
        var dirty = true
        var paused = false
        var drawableSize = CGSize.zero
        var scale: CGFloat = 1
        var applied = CGSize.zero
        var runLoop: CFRunLoop?
    }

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
            let link = CAMetalDisplayLink(metalLayer: self.layer)
            link.delegate = self
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.preferredFrameLatency = 1
            link.add(to: .current, forMode: .default)
            self.link = link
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

    /// Wakes the link for at least one more frame. Safe from any thread.
    func setNeedsDraw() {
        let wake = state.withLock { state -> Bool in
            state.dirty = true
            guard state.paused else { return false }
            state.paused = false
            return true
        }
        if wake { perform { $0.link?.isPaused = false } }
    }

    /// The layer takes a new drawable size between frames, after the frame in flight has been presented.
    func resize(_ size: CGSize, scale: CGFloat) {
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

    /// Invalidates the link on its own thread and waits for the thread to finish, so no frame touches the layer after
    /// the view lets it go.
    func stop() {
        display.removeOnChange(owner: self)
        viewport.removeOnChange(owner: self)
        let finished = DispatchSemaphore(value: 0)
        let queued = perform { loop in
            loop.link?.invalidate()
            loop.link = nil
            loop.state.withLock { $0.runLoop = nil }
            CFRunLoopStop(CFRunLoopGetCurrent())
            finished.signal()
        }
        if queued { finished.wait() }
        display.waitUntilIdle()
    }

    /// Runs `body` on the render thread. Returns false once the loop has stopped.
    @discardableResult
    private func perform(_ body: @escaping @Sendable (RenderLoop) -> Void) -> Bool {
        state.withLock { state in
            guard let runLoop = state.runLoop else { return false }
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in body(self) }
            CFRunLoopWakeUp(runLoop)
            return true
        }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let time = update.targetPresentationTimestamp
        let moving = viewport.isMoving(at: time)
        let frame = state.withLock { state -> (draw: Bool, scale: CGFloat, size: CGSize?) in
            let draw = state.dirty || moving
            state.dirty = false
            guard draw else {
                state.paused = true
                return (false, state.scale, nil)
            }
            let resize = state.drawableSize != state.applied && state.drawableSize != .zero ? state.drawableSize : nil
            if let resize {
                state.applied = resize
                state.dirty = true
            }
            return (true, state.scale, resize)
        }
        guard frame.draw else {
            link.isPaused = true
            return
        }
        if display.hasScreen {
            display.draw(to: update.drawable, scale: frame.scale) { [viewport] canvas in
                viewport.placement(at: time, canvas: canvas)
            }
        }
        if let size = frame.size { layer.drawableSize = size }
    }
}
