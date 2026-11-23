import QuartzCore
import RoostKit
import SwiftUI
import UIKit

/// Hosts the CAMetalLayer that RemoteDisplay draws into. SwiftUI has no native Metal surface, so this is a thin UIView.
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

    final class SurfaceView: UIView {
        override static var layerClass: AnyClass { CAMetalLayer.self }
        var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
        var display: RemoteDisplay?
        var placement = RemoteDisplay.Placement(screen: .zero, cursor: nil, nearest: false)
        private var redrawScheduled = false

        override func layoutSubviews() {
            super.layoutSubviews()
            let scale = traitCollection.displayScale
            metalLayer.contentsScale = scale
            metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            setNeedsRedraw()
        }

        func setNeedsRedraw() {
            guard !redrawScheduled else { return }
            redrawScheduled = true
            Task { @MainActor in
                redrawScheduled = false
                display?.draw(in: metalLayer, placement: placement)
            }
        }
    }
}
