import SwiftUI
import UIKit

/// A right-click from a connected mouse or trackpad. SwiftUI has no secondary-button gesture on iOS,
/// so this bridges UITapGestureRecognizer with a secondary button mask.
struct SecondaryClickGesture: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.buttonMaskRequired = .secondary
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        action(context.converter.localLocation)
    }
}

/// Scroll-wheel and two-finger trackpad scrolling from a connected pointing device; touches are ignored.
struct ScrollWheelGesture: UIGestureRecognizerRepresentable {
    let began: () -> Void
    let changed: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.allowedScrollTypesMask = .all
        recognizer.allowedTouchTypes = []
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            began()
        case .changed:
            changed(context.converter.localTranslation ?? .zero)
        default:
            break
        }
    }
}
