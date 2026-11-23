import RoostKit
import SwiftUI
import UIKit

/// Reports the Duo's hinge state. SwiftUI has no hinge API, so this reads UIHingeInteraction from a zero-size view.
struct HingeObserver: UIViewRepresentable {
    let report: (DuoPosture) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        let report = report
        view.addInteraction(UIHingeInteraction { _, update in
            guard let hinge = update.hinge else {
                report(.unknown)
                return
            }
            switch hinge.status {
            case .closed: report(.closed)
            case .partiallyOpen: report(.partiallyOpen)
            case .fullyOpen: report(.fullyOpen)
            default: report(.unknown)
            }
        })
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
