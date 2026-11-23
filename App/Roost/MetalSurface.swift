import QuartzCore
import RoostKit
import SwiftUI
import UIKit

/// Hosts the CAMetalLayer that RemoteDisplay draws into, paced by a CAMetalDisplayLink so frames land on the
/// display's refresh (up to 120 Hz ProMotion). The link pauses whenever nothing has changed.
struct MetalSurface: UIViewRepresentable {
    let display: RemoteDisplay
    let placement: RemoteDisplay.Placement
    let revision: Int

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        view.display = display
        display.attach(view.metalLayer)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: SurfaceView, context: Context) {
        view.placement = placement
        view.setNeedsRedraw()
    }

    static func dismantleUIView(_ view: SurfaceView, coordinator: ()) {
        view.stop()
    }

    final class SurfaceView: UIView, CAMetalDisplayLinkDelegate {
        override static var layerClass: AnyClass { CAMetalLayer.self }
        var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
        var display: RemoteDisplay?
        var placement = RemoteDisplay.Placement(screen: .zero, cursor: nil, nearest: false)
        private var link: CAMetalDisplayLink?
        private var dirty = true

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return stop() }
            guard link == nil else { return }
            let link = CAMetalDisplayLink(metalLayer: metalLayer)
            link.delegate = self
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
            link.preferredFrameLatency = 1
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let scale = traitCollection.displayScale
            metalLayer.contentsScale = scale
            metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            setNeedsRedraw()
        }

        func setNeedsRedraw() {
            dirty = true
            link?.isPaused = false
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
            guard dirty, let display, display.hasScreen else {
                link.isPaused = true
                return
            }
            dirty = false
            display.draw(to: update.drawable, scale: metalLayer.contentsScale, placement: placement)
        }
    }
}
